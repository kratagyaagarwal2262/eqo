import AppKit
import CoreAudio
import EQCore
import Observation
import ServiceManagement

@MainActor
@Observable
final class EqualiserModel {
    private enum Key {
        static let library = "library"
        static let legacySettings = "settings" // single-profile saves from the first version
        static let enabled = "enabled"
    }

    // MARK: Stored state

    /// Profiles, per-device memory and loudness preferences. Saved on every change.
    private(set) var library: Library {
        didSet {
            guard library != oldValue else { return }
            if let data = try? JSONEncoder().encode(library) { defaults.set(data, forKey: Key.library) }
            pushChain()
        }
    }

    private(set) var activeProfileID: UUID {
        didSet {
            guard activeProfileID != oldValue else { return }
            if let uid = currentDevice?.uid { library.devices[uid]?.profileID = activeProfileID }
            pushChain()
        }
    }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Key.enabled)
            restartEngine()
        }
    }

    var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            guard launchAtLogin != oldValue else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                errorMessage = "Couldn't change Launch at Login: \(error.localizedDescription)"
            }
        }
    }

    private(set) var devices: [AudioOutputDevice] = []
    private(set) var defaultDeviceID = AudioObjectID(kAudioObjectUnknown)
    private(set) var runningDevice: AudioOutputDevice?
    private(set) var sampleRate: Double = 0
    private(set) var errorMessage: String?
    /// The current device's volume slider, 0…1; nil if it has none.
    private(set) var volume: Double? { didSet { if volume != oldValue { pushChain() } } }
    /// AutoEQ models, loaded in the background at launch.
    private(set) var database: [HeadphoneCorrection] = []
    /// A model that probably matches the current device's name, for the user to confirm.
    private(set) var suggestion: HeadphoneCorrection?

    // MARK: Derived state

    var currentDevice: AudioOutputDevice? { devices.first { $0.id == defaultDeviceID } }
    var currentMemory: DeviceMemory? { currentDevice.flatMap { library.devices[$0.uid] } }
    var profiles: [Profile] { library.profiles }
    var activeProfile: Profile { library.profile(activeProfileID) ?? library.profiles[0] }

    /// The active profile's sliders; editing them edits the profile.
    var settings: EQSettings {
        get { activeProfile.settings }
        set {
            guard let index = library.profileIndex(activeProfileID) else { return }
            library.profiles[index].settings = newValue
        }
    }

    var matchingPresetName: String? { EQPreset.all.first { $0.settings == settings }?.name }

    /// Left/right balance, remembered per device.
    var balance: Double {
        get { currentMemory?.balance ?? 0 }
        set { updateCurrentMemory { $0.balance = min(max(newValue, -1), 1) } }
    }

    var loudnessEnabled: Bool {
        get { library.loudnessEnabled }
        set { library.loudnessEnabled = newValue }
    }

    var loudnessAmount: Double {
        get { library.loudnessAmount }
        set { library.loudnessAmount = newValue }
    }

    var loudnessGains: (bass: Double, treble: Double) {
        guard loudnessEnabled, let volume else { return (0, 0) }
        return LoudnessCompensation.gains(volume: volume, amount: loudnessAmount)
    }

    /// Everything the engine applies right now.
    var chain: EQChain {
        let loudness = loudnessGains
        return EQChain(
            profile: settings,
            correction: currentMemory?.activeCorrection,
            loudnessBass: loudness.bass,
            loudnessTreble: loudness.treble,
            balance: balance
        )
    }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let engine = TapEngine()
    @ObservationIgnored private var hardwareListeners: [PropertyListener] = []
    @ObservationIgnored private var sampleRateListener: PropertyListener?
    @ObservationIgnored private var volumeListener: PropertyListener?
    @ObservationIgnored private var activatedDeviceUID: String?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    init() {
        let saved = defaults.data(forKey: Key.library).flatMap { try? JSONDecoder().decode(Library.self, from: $0) }
        let initial: Library
        if let saved {
            initial = saved
        } else if let data = defaults.data(forKey: Key.legacySettings),
                  let legacy = try? JSONDecoder().decode(EQSettings.self, from: data) {
            initial = Library(profiles: [Profile(name: "Default", settings: legacy)])
        } else {
            initial = Library()
        }
        library = initial
        activeProfileID = initial.profiles[0].id
        isEnabled = defaults.object(forKey: Key.enabled) as? Bool ?? true

        hardwareListeners = [
            PropertyListener(object: HAL.system, selector: kAudioHardwarePropertyDevices) { [weak self] in
                MainActor.assumeIsolated { self?.hardwareChanged() }
            },
            PropertyListener(object: HAL.system, selector: kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
                MainActor.assumeIsolated { self?.hardwareChanged() }
            },
        ].compactMap { $0 }

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.engine.stop() }
        }

        refreshDevices()
        activateCurrentDevice()
        pushChain()
        restartEngine()

        Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) { HeadphoneDatabase.load() }.value
            self?.database = loaded
            self?.refreshSuggestion()
        }
    }

    // MARK: Profiles

    func selectProfile(_ id: UUID) { activeProfileID = id }

    /// Creates a flat profile, switches to it and returns its id.
    @discardableResult
    func newProfile() -> UUID {
        let profile = library.addProfile(named: "New Profile", settings: .flat)
        activeProfileID = profile.id
        return profile.id
    }

    @discardableResult
    func duplicateProfile() -> UUID {
        let profile = library.addProfile(named: activeProfile.name, settings: settings)
        activeProfileID = profile.id
        return profile.id
    }

    func renameProfile(_ id: UUID, to name: String) {
        guard let index = library.profileIndex(id) else { return }
        library.profiles[index].name = library.uniqueName(name, excluding: id)
    }

    func deleteActiveProfile() {
        if let replacement = library.deleteProfile(activeProfileID) { activeProfileID = replacement }
    }

    func apply(_ preset: EQPreset) { settings = preset.settings }

    func resetToFlat() { settings = .flat }

    // MARK: Headphone correction

    func useCorrection(_ correction: HeadphoneCorrection) {
        updateCurrentMemory {
            $0.correction = correction
            $0.correctionEnabled = true
        }
        suggestion = nil
    }

    func setCorrectionEnabled(_ enabled: Bool) {
        updateCurrentMemory { $0.correctionEnabled = enabled }
    }

    func removeCorrection() {
        updateCurrentMemory {
            $0.correction = nil
            $0.correctionEnabled = false
            $0.suggestionDismissed = true
        }
        suggestion = nil
    }

    func dismissSuggestion() {
        updateCurrentMemory { $0.suggestionDismissed = true }
        suggestion = nil
    }

    private func updateCurrentMemory(_ change: (inout DeviceMemory) -> Void) {
        guard let uid = currentDevice?.uid, var memory = library.devices[uid] else { return }
        change(&memory)
        library.devices[uid] = memory
    }

    private func refreshSuggestion() {
        guard let device = currentDevice,
              let memory = library.devices[device.uid],
              memory.correction == nil, !memory.suggestionDismissed,
              device.kind != .builtIn, !database.isEmpty else {
            suggestion = nil
            return
        }
        suggestion = HeadphoneMatcher.bestMatch(for: device.name, in: database)
    }

    // MARK: Devices

    func selectOutput(_ id: AudioObjectID) {
        do {
            try HAL.setDefaultOutputDevice(id) // the default-device listener does the rest
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func quit() {
        engine.stop()
        NSApplication.shared.terminate(nil)
    }

    private func refreshDevices() {
        devices = HAL.outputDevices()
        defaultDeviceID = HAL.defaultOutputDevice()
    }

    /// Follows the system output: when it changes (headphones plugged in, AirPods connect, …)
    /// load that device's profile and correction, then move the EQ to it.
    private func hardwareChanged() {
        refreshDevices()
        activateCurrentDevice()
        guard isEnabled else { return }
        if runningDevice?.id != defaultDeviceID || !devices.contains(where: { $0.id == runningDevice?.id }) {
            restartEngine()
        }
    }

    private func activateCurrentDevice() {
        guard let device = currentDevice else {
            activatedDeviceUID = nil
            volumeListener = nil
            volume = nil
            return
        }
        guard device.uid != activatedDeviceUID else { return }
        activatedDeviceUID = device.uid

        activeProfileID = library.activate(
            deviceUID: device.uid, name: device.name, kind: device.kind, fallback: activeProfileID
        )
        refreshSuggestion()

        volume = HAL.volume(device.id)
        volumeListener = PropertyListener(
            object: device.id, selector: HAL.volumeSelector, scope: kAudioObjectPropertyScopeOutput
        ) { [weak self] in
            MainActor.assumeIsolated { self?.volume = HAL.volume(device.id) }
        }
    }

    // MARK: Engine

    private func pushChain() {
        engine.chain = chain
    }

    private func restartEngine() {
        sampleRateListener = nil
        engine.stop()
        runningDevice = nil
        sampleRate = 0
        errorMessage = nil

        guard isEnabled else { return }
        guard let device = currentDevice else {
            errorMessage = "No output device found."
            return
        }

        do {
            pushChain()
            try engine.start(output: device)
            runningDevice = device
            sampleRate = engine.sampleRate
            sampleRateListener = PropertyListener(object: device.id, selector: kAudioDevicePropertyNominalSampleRate) {
                [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let rate = HAL.nominalSampleRate(device.id), rate != self.engine.sampleRate else { return }
                    self.restartEngine()
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

enum HeadphoneDatabase {
    /// AutoEQ corrections bundled in Contents/Resources by build.sh.
    static func load() -> [HeadphoneCorrection] {
        guard let url = Bundle.main.url(forResource: "autoeq", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([HeadphoneCorrection].self, from: data)) ?? []
    }
}
