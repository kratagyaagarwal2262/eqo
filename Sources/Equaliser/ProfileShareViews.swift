import AppKit
import EQCore
import ObjectiveC
import SwiftUI

struct ShareProfileView: View {
    @Bindable var model: EqualiserModel

    @State private var selectedProfileID: UUID
    @State private var headphoneName: String
    @State private var selectedCorrection: HeadphoneCorrection?
    @State private var includeCorrection: Bool
    @State private var note = ""
    @State private var copiedLink = false
    @State private var copiedResetTask: Task<Void, Never>?

    init(model: EqualiserModel) {
        self.model = model
        let currentUID = model.currentDevice?.uid
        _selectedProfileID = State(initialValue: model.activeProfileID)
        _headphoneName = State(initialValue: model.defaultHeadphoneName(forDeviceUID: currentUID))
        _selectedCorrection = State(initialValue: model.currentMemory?.correction)
        _includeCorrection = State(initialValue: model.currentMemory?.activeCorrection != nil)
    }

    private var currentSharedProfile: SharedProfile {
        model.makeSharedProfile(
            profileID: selectedProfileID,
            headphone: headphoneName,
            correction: selectedCorrection,
            includeCorrection: includeCorrection,
            note: note
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Share profile")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Done") {
                    model.closeShareOrImport()
                }
            }

            HStack(spacing: 8) {
                Text("Profile")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)
                Picker("Profile", selection: $selectedProfileID) {
                    ForEach(model.profiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            HStack(spacing: 6) {
                Text("For headphone")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)
                TextField("e.g. Sony WH-1000XM4 (optional)", text: $headphoneName)
                    .textFieldStyle(.roundedBorder)

                if !model.rememberedDevices.isEmpty {
                    Menu("From device") {
                        ForEach(model.rememberedDevices) { device in
                            Button {
                                selectedProfileID = device.memory.profileID
                                headphoneName = model.defaultHeadphoneName(forDeviceUID: device.uid)
                                selectedCorrection = device.memory.correction
                                includeCorrection = (device.memory.activeCorrection != nil)
                            } label: {
                                Text(device.isCurrent ? "\(device.name) (current)" : device.name)
                            }
                        }
                    }
                    .fixedSize()
                    .help("Fill profile, headphone and correction from a remembered device")
                }
            }

            if let correction = selectedCorrection {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Include \(correction.name) correction", isOn: $includeCorrection)
                        .toggleStyle(.checkbox)
                    Text("Measured by \(correction.source)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 18)
                }
            }

            HStack(spacing: 8) {
                Text("Note")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)
                TextField("Optional note (e.g. warm vocal tuning)", text: $note)
                    .textFieldStyle(.roundedBorder)
            }

            ResponseCurve(chain: currentSharedProfile.previewChain)
                .frame(height: 52)

            if let error = model.importError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
            }

            HStack(spacing: 8) {
                Button {
                    if model.copyShareLink(for: currentSharedProfile) {
                        copiedLink = true
                        copiedResetTask?.cancel()
                        copiedResetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(2))
                            guard !Task.isCancelled else { return }
                            copiedLink = false
                        }
                    }
                } label: {
                    Label(copiedLink ? "Copied!" : "Copy Link", systemImage: copiedLink ? "checkmark" : "link")
                }

                Button {
                    model.exportFile(for: currentSharedProfile)
                } label: {
                    Label("Save .eqo…", systemImage: "doc.badge.arrow.up")
                }

                Spacer(minLength: 0)

                ShareSheetButton(model: model, sharedProfile: currentSharedProfile)
            }
        }
        .controlSize(.small)
        .onDisappear {
            copiedResetTask?.cancel()
        }
    }
}

struct ImportProfileView: View {
    @Bindable var model: EqualiserModel

    @State private var pasteText = ""
    @State private var clipboardProfile: SharedProfile?
    @State private var importName: String
    @State private var selectedTarget: ImportTarget

    init(model: EqualiserModel) {
        self.model = model
        if let shared = model.stagedImport {
            _importName = State(initialValue: shared.name)
            _selectedTarget = State(initialValue: model.recommendedImportTarget(for: shared))
        } else {
            _importName = State(initialValue: "")
            _selectedTarget = State(initialValue: .libraryOnly)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Import profile")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Cancel") {
                    model.closeShareOrImport()
                }
            }

            if let shared = model.stagedImport {
                stagedContent(shared)
            } else {
                inputContent
            }
        }
        .controlSize(.small)
        .onAppear {
            clipboardProfile = model.clipboardSharedProfile()
            if let shared = model.stagedImport {
                syncStaged(shared)
            }
        }
        .onChange(of: model.stagedImport) { _, newValue in
            if let shared = newValue {
                syncStaged(shared)
            } else {
                clipboardProfile = model.clipboardSharedProfile()
            }
        }
    }

    @ViewBuilder
    private var inputContent: some View {
        if let clip = clipboardProfile {
            Button {
                model.stageImport(clip)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                    Text("Paste “\(clip.name)”\(clip.headphone.map { " for \($0)" } ?? "") from Clipboard")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
        }

        HStack {
            Button {
                model.chooseImportFile()
            } label: {
                Label("Choose .eqo File…", systemImage: "folder")
            }
            Spacer()
        }

        HStack(spacing: 6) {
            TextField("Paste eqo:// link or JSON", text: $pasteText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    loadPastedText()
                }
            Button("Load") {
                loadPastedText()
            }
            .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        if let error = model.importError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(3)
        }

        Text("You can also open .eqo files, click eqo:// links, or drop them here.")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func stagedContent(_ shared: SharedProfile) -> some View {
        HStack(spacing: 8) {
            Text("Name")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            TextField("Profile name", text: $importName)
                .textFieldStyle(.roundedBorder)
        }

        if shared.headphone != nil || shared.note != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let headphone = shared.headphone {
                    Label("For \(headphone)", systemImage: "headphones")
                        .font(.caption)
                }
                if let note = shared.note {
                    Text(note)
                        .font(.caption2)
                        .italic()
                        .foregroundStyle(.secondary)
                }
            }
        }

        ResponseCurve(chain: shared.previewChain)
            .frame(height: 56)

        VStack(alignment: .leading, spacing: 3) {
            Text(eqSummary(shared.settings))
                .font(.caption2)
                .foregroundStyle(.secondary)

            if let correction = shared.correction {
                Label(
                    shared.correctionEnabled
                        ? "Includes \(correction.name) correction (\(correction.source))"
                        : "\(correction.name) correction (off)",
                    systemImage: "waveform.path"
                )
                .font(.caption2)
                .foregroundStyle(shared.correctionEnabled ? .primary : .secondary)
            } else {
                Text("No headphone correction — plays EQ as is")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }

        let matchedUID = shared.headphone.flatMap { model.library.matchingDeviceUID(forHeadphone: $0) }
        HStack(spacing: 8) {
            Text("Apply to")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Picker("Apply to", selection: $selectedTarget) {
                ForEach(model.rememberedDevices) { device in
                    let suffix = device.uid == matchedUID ? " (matched)" : (device.isCurrent ? " (current)" : "")
                    Text("\(device.name)\(suffix)")
                        .tag(ImportTarget.device(uid: device.uid))
                }
                if let headphone = shared.headphone {
                    Text("When “\(headphone)” connects")
                        .tag(ImportTarget.whenHeadphoneConnects(headphone: headphone))
                }
                Text("Save to library only")
                    .tag(ImportTarget.libraryOnly)
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }

        HStack {
            Button("Back") {
                model.openImport()
            }
            Spacer()
            let appliesNow = model.currentDevice.map { selectedTarget == .device(uid: $0.uid) } ?? false
            Button(appliesNow ? "Import & Apply" : "Import Profile") {
                model.performImport(shared, name: importName, target: selectedTarget)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func loadPastedText() {
        let trimmed = pasteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.stageImport(fromText: trimmed)
    }

    private func syncStaged(_ shared: SharedProfile) {
        importName = shared.name
        selectedTarget = model.recommendedImportTarget(for: shared)
    }

    private func eqSummary(_ settings: EQSettings) -> String {
        var parts: [String] = []
        if settings.preamp != 0 { parts.append("Preamp \(dB(settings.preamp)) dB") }
        if settings.bass != 0 { parts.append("Bass \(dB(settings.bass)) dB") }
        if settings.treble != 0 { parts.append("Treble \(dB(settings.treble)) dB") }
        let adjustedBands = settings.bands.filter { $0 != 0 }.count
        if adjustedBands > 0 {
            parts.append("\(adjustedBands) \(adjustedBands == 1 ? "band" : "bands") adjusted")
        }
        return parts.isEmpty ? "Flat EQ" : parts.joined(separator: " · ")
    }
}

private struct ShareSheetButton: View {
    @Bindable var model: EqualiserModel
    let sharedProfile: SharedProfile
    @State private var anchorHolder = AnchorHolder()

    var body: some View {
        Button {
            presentPicker()
        } label: {
            Label("Share…", systemImage: "square.and.arrow.up")
        }
        .background(AnchorView(holder: anchorHolder))
    }

    private func presentPicker() {
        guard let anchorView = anchorHolder.view else { return }
        do {
            let fileURL = try model.writeTempShareFile(for: sharedProfile)
            model.importError = nil
            let picker = NSSharingServicePicker(items: [fileURL])
            let coordinator = SharePickerCoordinator(model: model)
            picker.delegate = coordinator
            objc_setAssociatedObject(
                picker,
                &SharePickerCoordinator.assocKey,
                coordinator,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
            model.isPresentingExternalUI = true
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        } catch {
            model.importError = error.localizedDescription
        }
    }
}

@MainActor
private final class AnchorHolder {
    weak var view: NSView?
}

private struct AnchorView: NSViewRepresentable {
    let holder: AnchorHolder

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        holder.view = nsView
    }
}

@MainActor
private final class SharePickerCoordinator: NSObject, NSSharingServicePickerDelegate {
    static var assocKey: UInt8 = 0
    private let model: EqualiserModel

    init(model: EqualiserModel) {
        self.model = model
    }

    nonisolated func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        didChoose service: NSSharingService?
    ) {
        Task { @MainActor in
            self.model.isPresentingExternalUI = false
        }
    }
}
