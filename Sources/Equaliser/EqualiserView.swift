import CoreAudio
import EQCore
import SwiftUI
import UniformTypeIdentifiers

/// The drop-down panel: Control Center–style glass tiles on a glass sheet.
struct EqualiserView: View {
    @Bindable var model: EqualiserModel
    @State private var isDropTargeted = false

    var body: some View {
        GlassGroup(spacing: 10) {
            VStack(spacing: 10) {
                PowerTile(model: model)

                if let banner = model.statusBanner, model.panelMode == .equaliser {
                    statusBannerPill(banner)
                }

                switch model.panelMode {
                case .equaliser:
                    Tile {
                        ProfileBar(model: model)
                        ResponseCurve(chain: model.chain)
                            .frame(height: 56)
                            .opacity(model.isEnabled ? 1 : 0.4)
                    }

                    Tile { bands }

                    Tile {
                        ToneSlider(title: "Bass", value: $model.settings.bass)
                        ToneSlider(title: "Treble", value: $model.settings.treble)
                        ToneSlider(title: "Preamp", value: $model.settings.preamp)
                        BalanceSlider(value: $model.balance)
                            .disabled(model.currentDevice == nil)
                    }

                    Tile { CorrectionSection(model: model) }
                    Tile { LoudnessSection(model: model) }

                case .share:
                    if let banner = model.statusBanner {
                        statusBannerPill(banner)
                    }
                    Tile { ShareProfileView(model: model) }

                case .importProfile:
                    Tile { ImportProfileView(model: model) }
                }

                footer
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)
            }
        }
        .padding(12)
        .frame(width: 400)
        .glassPanel(cornerRadius: 26)
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(isDropTargeted ? 0.8 : 0), lineWidth: 2)
        )
        .onDrop(of: [.fileURL, .plainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private func statusBannerPill(_ banner: String) -> some View {
        HStack(spacing: 8) {
            Label(banner, systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                model.dismissStatusBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassTile(cornerRadius: 12)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let direct = item as? URL {
                        url = direct
                    } else if let nsurl = item as? NSURL {
                        url = nsurl as URL
                    } else if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                            ?? String(data: data, encoding: .utf8).flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    } else if let str = item as? String {
                        url = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else {
                        url = nil
                    }
                    guard let url else { return }
                    Task { @MainActor in
                        model.stageImport(from: url)
                    }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let text: String?
                    if let str = item as? String {
                        text = str
                    } else if let nsstr = item as? NSString {
                        text = nsstr as String
                    } else if let data = item as? Data {
                        text = String(data: data, encoding: .utf8)
                    } else {
                        text = nil
                    }
                    guard let text else { return }
                    Task { @MainActor in
                        model.stageImport(fromText: text)
                    }
                }
                return true
            }
        }
        return false
    }

    private var bands: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(EQSettings.bandFrequencies.enumerated()), id: \.offset) { index, frequency in
                VStack(spacing: 4) {
                    Text(dB(model.settings.bands[index]))
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.secondary)
                    VerticalSlider(value: $model.settings.bands[index], range: EQSettings.gainRange)
                        .frame(height: 110)
                        .accessibilityLabel("\(hz(frequency)) band")
                    Text(hz(frequency))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Launch at login", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox)
                .font(.caption)
            Spacer()
            Button("Quit", action: model.quit)
                .buttonStyle(.borderless)
                .font(.caption)
                .keyboardShortcut("q")
        }
    }
}

// MARK: - Glass

extension View {
    /// The outer sheet of the panel.
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        }
    }

    /// One Control Center–style module.
    @ViewBuilder
    func glassTile(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.thinMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        }
    }
}

/// Lets neighbouring glass tiles blend and refract together on macOS 26+.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

struct Tile<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassTile(cornerRadius: 18)
    }
}

/// Title tile: a round power button like Control Center's Wi-Fi / Bluetooth tiles,
/// the current state, and the output device.
struct PowerTile: View {
    @Bindable var model: EqualiserModel

    var body: some View {
        Tile {
            HStack(spacing: 10) {
                Button {
                    model.isEnabled.toggle()
                } label: {
                    Image(systemName: "slider.vertical.3")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(model.isEnabled ? Color.white : Color.primary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(model.isEnabled ? Color.accentColor : Color.primary.opacity(0.12)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(model.isEnabled ? "Turn the equaliser off" : "Turn the equaliser on")
                .accessibilityLabel("eqo")
                .accessibilityValue(model.isEnabled ? "On" : "Off")

                VStack(alignment: .leading, spacing: 1) {
                    Text("eqo").font(.system(size: 13, weight: .semibold))
                    Text(statusText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Image(systemName: outputSymbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Picker("Output", selection: Binding(
                    get: { model.defaultDeviceID },
                    set: { model.selectOutput($0) }
                )) {
                    ForEach(model.devices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            if let error = model.errorMessage { errorBanner(error) }
        }
    }

    private var statusText: String {
        guard model.isEnabled else { return "Off — audio plays unprocessed" }
        guard model.runningDevice != nil else { return "Not running" }
        var parts = [model.activeProfile.name, "\(Int(model.sampleRate / 1000)) kHz"]
        if let correction = model.currentMemory?.activeCorrection { parts.insert(correction.name, at: 1) }
        return parts.joined(separator: " · ")
    }

    private var outputSymbol: String {
        switch model.currentDevice?.kind {
        case .bluetooth: "headphones"
        case .usb: "headphones"
        case .display: "tv"
        case .airPlay: "airplayaudio"
        default: "hifispeaker"
        }
    }

    private func errorBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
            Text("If you hear silence, allow eqo in System Settings › Privacy & Security › Screen & System Audio Recording, or switch it off.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Profiles

struct ProfileBar: View {
    @Bindable var model: EqualiserModel
    @State private var renamingID: UUID?
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                if renamingID != nil {
                    TextField("Profile name", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .focused($fieldFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { renamingID = nil }
                    Button("Done", action: commitRename)
                } else {
                    profileMenu
                    if let preset = model.matchingPresetName, preset != model.activeProfile.name {
                        Text("= \(preset)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: model.openShare) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderless)
                    .help("Share this profile")
                    Button(action: model.openImport) {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderless)
                    .help("Import a shared profile")
                    Button("Reset", action: model.resetToFlat)
                        .disabled(model.settings == .flat)
                }
            }
            if let device = model.currentDevice {
                Text("Remembered for \(device.name)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var profileMenu: some View {
        Menu {
            ForEach(model.profiles) { profile in
                Button {
                    model.selectProfile(profile.id)
                } label: {
                    if profile.id == model.activeProfileID {
                        Label(profile.name, systemImage: "checkmark")
                    } else {
                        Text(profile.name)
                    }
                }
            }
            Divider()
            Menu("Load Preset") {
                ForEach(EQPreset.all) { preset in
                    Button(preset.name) { model.apply(preset) }
                }
            }
            Divider()
            Button("New Profile") { startRename(model.newProfile()) }
            Button("Duplicate") { startRename(model.duplicateProfile()) }
            Button("Rename…") { startRename(model.activeProfileID) }
            Button("Delete “\(model.activeProfile.name)”", role: .destructive, action: model.deleteActiveProfile)
                .disabled(model.profiles.count < 2)
            Divider()
            Button("Share Profile…", action: model.openShare)
            Button("Import Profile…", action: model.openImport)
        } label: {
            Text(model.activeProfile.name)
        }
        .fixedSize()
        .help("Switch, create or rename profiles")
    }

    private func startRename(_ id: UUID) {
        draft = model.profiles.first { $0.id == id }?.name ?? ""
        renamingID = id
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func commitRename() {
        if let id = renamingID { model.renameProfile(id, to: draft) }
        renamingID = nil
    }
}

// MARK: - Headphone correction

struct CorrectionSection: View {
    @Bindable var model: EqualiserModel
    @State private var searching = false
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Headphone correction").font(.system(size: 13, weight: .semibold))
                Spacer()
                if model.currentMemory?.correction != nil, !searching {
                    Toggle("Headphone correction", isOn: Binding(
                        get: { model.currentMemory?.correctionEnabled ?? false },
                        set: { model.setCorrectionEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                }
            }

            if searching {
                search
            } else if let correction = model.currentMemory?.correction {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(correction.name).lineLimit(1)
                        Text("Measured by \(correction.source)")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Change") { startSearch() }
                    Button("Remove", action: model.removeCorrection)
                }
                .controlSize(.small)
            } else if let suggestion = model.suggestion {
                HStack {
                    Text("Looks like **\(suggestion.name)**").lineLimit(1)
                    Spacer()
                    Button("Use") { model.useCorrection(suggestion) }
                        .keyboardShortcut(.defaultAction)
                    Button("Other…") { startSearch() }
                    Button {
                        model.dismissSuggestion()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Not my headphones")
                }
                .controlSize(.small)
            } else {
                HStack {
                    Text("Tunes measured headphones to a neutral response.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Find headphones…") { startSearch() }
                        .controlSize(.small)
                        .disabled(model.database.isEmpty || model.currentDevice == nil)
                }
            }
        }
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Search \(model.database.count.formatted()) models, e.g. “1000XM4”", text: $query)
                .textFieldStyle(.roundedBorder)
                .onExitCommand { searching = false }
            let results = HeadphoneMatcher.search(query, in: model.database)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(results) { result in
                        Button {
                            model.useCorrection(result)
                            searching = false
                        } label: {
                            HStack {
                                Text(result.name).lineLimit(1)
                                Spacer()
                                Text(result.source).foregroundStyle(.secondary)
                            }
                            .font(.caption)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if results.isEmpty {
                        Text(query.isEmpty ? "Type your headphones' model." : "No matches.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 110)
            HStack {
                Text("Data: AutoEQ by Jaakko Pasanen (MIT)")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { searching = false }
                    .controlSize(.small)
            }
        }
    }

    private func startSearch() {
        query = model.suggestion.map { HeadphoneMatcher.tokens($0.name).dropFirst().joined(separator: " ") } ?? ""
        searching = true
    }
}

// MARK: - Loudness

struct LoudnessSection: View {
    @Bindable var model: EqualiserModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Loudness compensation").font(.system(size: 13, weight: .semibold))
                    Text("Adds bass and treble as you turn the volume down.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Loudness compensation", isOn: $model.loudnessEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            if model.loudnessEnabled {
                HStack {
                    Text("Amount").frame(width: 52, alignment: .leading)
                    Slider(value: $model.loudnessAmount, in: 0...1)
                }
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var detail: String {
        guard let volume = model.volume else {
            return "This device doesn't report a volume level, so there's nothing to follow."
        }
        let gains = model.loudnessGains
        let level = "At \(Int((volume * 100).rounded()))% volume"
        if gains.bass == 0 && gains.treble == 0 { return "\(level): no change." }
        return "\(level): \(dB(gains.bass)) dB bass, \(dB(gains.treble)) dB treble."
    }
}

// MARK: - Controls

func dB(_ value: Double) -> String {
    value == 0 ? "0" : String(format: "%+.1f", value)
}

func hz(_ frequency: Double) -> String {
    frequency >= 1000 ? "\(Int(frequency / 1000))k" : "\(Int(frequency))"
}

/// Horizontal slider with a title and a dB readout. Double-click the readout to zero it.
struct ToneSlider: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        HStack {
            Text(title).frame(width: 52, alignment: .leading)
            Slider(value: $value, in: EQSettings.gainRange, step: 0.5)
            Text(dB(value) + " dB")
                .font(.caption.monospacedDigit())
                .frame(width: 52, alignment: .trailing)
                .onTapGesture(count: 2) { value = 0 }
                .help("Double-click to reset")
        }
    }
}

/// Left/right balance, −1…+1. Snaps to centre near the middle; double-click the readout to centre it.
struct BalanceSlider: View {
    @Binding var value: Double

    var body: some View {
        HStack {
            Text("Balance").frame(width: 52, alignment: .leading)
            Text("L").font(.caption2).foregroundStyle(.secondary)
            Slider(value: Binding(
                get: { value },
                set: { value = abs($0) < 0.03 ? 0 : ($0 * 100).rounded() / 100 }
            ), in: -1...1)
            Text("R").font(.caption2).foregroundStyle(.secondary)
            Text(label)
                .font(.caption.monospacedDigit())
                .frame(width: 52, alignment: .trailing)
                .onTapGesture(count: 2) { value = 0 }
                .help("Turns down the opposite side. Saved for this device. Double-click to centre.")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Balance")
        .accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.05, 1)
            case .decrement: value = max(value - 0.05, -1)
            @unknown default: break
            }
        }
    }

    private var label: String {
        let percent = Int((abs(value) * 100).rounded())
        if percent == 0 { return "Centre" }
        return value < 0 ? "L \(percent)" : "R \(percent)"
    }
}

/// A vertical gain fader centred on 0 dB.
struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.5

    private let knob: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let usable = max(height - knob, 1)
            let span = range.upperBound - range.lowerBound
            let y = knob / 2 + usable * CGFloat(1 - (value - range.lowerBound) / span)
            let zeroY = knob / 2 + usable * CGFloat(1 - (0 - range.lowerBound) / span)

            ZStack(alignment: .top) {
                Capsule()
                    .fill(.quaternary)
                    .frame(width: 4)
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: abs(y - zeroY))
                    .offset(y: min(y, zeroY))
                Rectangle()
                    .fill(.secondary)
                    .frame(width: 10, height: 1)
                    .offset(y: zeroY)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                    .frame(width: knob, height: knob)
                    .offset(y: y - knob / 2)
            }
            .frame(width: geo.size.width, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let fraction = 1 - Double((drag.location.y - knob / 2) / usable)
                    set(range.lowerBound + min(max(fraction, 0), 1) * span)
                }
            )
        }
        .accessibilityElement()
        .accessibilityValue("\(dB(value)) decibels")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(value + 1)
            case .decrement: set(value - 1)
            @unknown default: break
            }
        }
    }

    private func set(_ raw: Double) {
        let snapped = (raw / step).rounded() * step
        let clamped = min(max(snapped, range.lowerBound), range.upperBound)
        if clamped != value { value = clamped }
    }
}

/// The combined frequency response of everything applied (profile, correction, loudness),
/// drawn on a log-frequency axis (20 Hz – 20 kHz, ±15 dB).
struct ResponseCurve: View {
    let chain: EQChain

    var body: some View {
        Canvas { context, size in
            let maxDB = 15.0
            func yFor(_ db: Double) -> CGFloat {
                size.height / 2 - CGFloat(max(min(db, maxDB), -maxDB) / maxDB) * size.height / 2
            }

            var grid = Path()
            grid.move(to: CGPoint(x: 0, y: yFor(0)))
            grid.addLine(to: CGPoint(x: size.width, y: yFor(0)))
            context.stroke(grid, with: .color(.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))

            let filters = chain.filters(sampleRate: 48000).filter { $0 != .identity }
            let preamp = chain.preampDB
            let points = 160
            let logMin = log10(20.0), logMax = log10(20000.0)
            var curve = Path()
            for i in 0...points {
                let t = Double(i) / Double(points)
                let frequency = pow(10, logMin + t * (logMax - logMin))
                let db = filters.reduce(preamp) { $0 + $1.magnitudeDB(at: frequency, sampleRate: 48000) }
                let point = CGPoint(x: CGFloat(t) * size.width, y: yFor(db))
                if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            var fill = curve
            fill.addLine(to: CGPoint(x: size.width, y: yFor(0)))
            fill.addLine(to: CGPoint(x: 0, y: yFor(0)))
            fill.closeSubpath()
            context.fill(fill, with: .color(.accentColor.opacity(0.15)))
            context.stroke(curve, with: .color(.accentColor), lineWidth: 1.5)
        }
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
    }
}
