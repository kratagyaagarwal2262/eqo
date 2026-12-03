import Foundation

public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var settings: EQSettings

    public init(id: UUID = UUID(), name: String, settings: EQSettings) {
        self.id = id; self.name = name; self.settings = settings
    }
}

/// How a device connects; new devices borrow the profile last used on the same kind.
public enum OutputKind: String, Codable, Sendable {
    case builtIn, bluetooth, usb, display, airPlay, other
}

/// What the app remembers about one output device, keyed by its Core Audio UID.
public struct DeviceMemory: Codable, Equatable, Sendable {
    public var name: String
    public var kind: OutputKind
    public var profileID: UUID
    public var correction: HeadphoneCorrection?
    public var correctionEnabled: Bool
    /// The user said the suggested model isn't theirs; don't suggest again for this device.
    public var suggestionDismissed: Bool
    /// Left/right balance for this device, −1…+1 (see `EQChain.balance`).
    public var balance: Double
    public var lastUsed: Date

    public init(name: String, kind: OutputKind, profileID: UUID, correction: HeadphoneCorrection? = nil,
                correctionEnabled: Bool = false, suggestionDismissed: Bool = false, balance: Double = 0,
                lastUsed: Date = Date()) {
        self.name = name; self.kind = kind; self.profileID = profileID
        self.correction = correction; self.correctionEnabled = correctionEnabled
        self.suggestionDismissed = suggestionDismissed; self.balance = balance; self.lastUsed = lastUsed
    }

    /// Tolerates saves from older versions that lack newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try c.decode(String.self, forKey: .name),
            kind: try c.decodeIfPresent(OutputKind.self, forKey: .kind) ?? .other,
            profileID: try c.decode(UUID.self, forKey: .profileID),
            correction: try c.decodeIfPresent(HeadphoneCorrection.self, forKey: .correction),
            correctionEnabled: try c.decodeIfPresent(Bool.self, forKey: .correctionEnabled) ?? false,
            suggestionDismissed: try c.decodeIfPresent(Bool.self, forKey: .suggestionDismissed) ?? false,
            balance: try c.decodeIfPresent(Double.self, forKey: .balance) ?? 0,
            lastUsed: try c.decodeIfPresent(Date.self, forKey: .lastUsed) ?? .distantPast
        )
    }

    /// The correction to apply right now, if any.
    public var activeCorrection: HeadphoneCorrection? { correctionEnabled ? correction : nil }
}

/// All saved state: profiles, per-device memory and loudness preferences.
public struct Library: Codable, Equatable, Sendable {
    public var profiles: [Profile]
    public var devices: [String: DeviceMemory]
    public var loudnessEnabled: Bool
    public var loudnessAmount: Double

    public init(profiles: [Profile] = [Profile(name: "Default", settings: .flat)],
                devices: [String: DeviceMemory] = [:],
                loudnessEnabled: Bool = false,
                loudnessAmount: Double = 0.6) {
        self.profiles = profiles.isEmpty ? [Profile(name: "Default", settings: .flat)] : profiles
        self.devices = devices
        self.loudnessEnabled = loudnessEnabled
        self.loudnessAmount = loudnessAmount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            profiles: try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? [],
            devices: try c.decodeIfPresent([String: DeviceMemory].self, forKey: .devices) ?? [:],
            loudnessEnabled: try c.decodeIfPresent(Bool.self, forKey: .loudnessEnabled) ?? false,
            loudnessAmount: try c.decodeIfPresent(Double.self, forKey: .loudnessAmount) ?? 0.6
        )
    }

    public func profile(_ id: UUID) -> Profile? { profiles.first { $0.id == id } }

    public func profileIndex(_ id: UUID) -> Int? { profiles.firstIndex { $0.id == id } }

    /// The device's remembered profile; for a new device, the one last used on a device of the
    /// same kind; otherwise `fallback`.
    public func profileID(forDevice uid: String, kind: OutputKind, fallback: UUID) -> UUID {
        if let remembered = devices[uid]?.profileID, profile(remembered) != nil { return remembered }
        let sameKind = devices.values
            .filter { $0.kind == kind && profile($0.profileID) != nil }
            .max { $0.lastUsed < $1.lastUsed }
        return sameKind?.profileID ?? (profile(fallback) != nil ? fallback : profiles[0].id)
    }

    /// Records that `uid` is in use now, creating its memory if needed. Returns the profile to use.
    @discardableResult
    public mutating func activate(deviceUID uid: String, name: String, kind: OutputKind, fallback: UUID,
                                  now: Date = Date()) -> UUID {
        let id = profileID(forDevice: uid, kind: kind, fallback: fallback)
        var memory = devices[uid] ?? DeviceMemory(name: name, kind: kind, profileID: id)
        memory.name = name
        memory.kind = kind
        memory.profileID = id
        memory.lastUsed = now
        devices[uid] = memory
        return id
    }

    /// Adds a profile with a unique name based on `name`.
    public mutating func addProfile(named name: String, settings: EQSettings) -> Profile {
        let profile = Profile(name: uniqueName(name), settings: settings)
        profiles.append(profile)
        return profile
    }

    public func uniqueName(_ base: String, excluding id: UUID? = nil) -> String {
        let taken = Set(profiles.filter { $0.id != id }.map { $0.name.lowercased() })
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = trimmed.isEmpty ? "Profile" : trimmed
        if !taken.contains(root.lowercased()) { return root }
        var n = 2
        while taken.contains("\(root) \(n)".lowercased()) { n += 1 }
        return "\(root) \(n)"
    }

    /// Deletes a profile (never the last one). Devices that used it move to `replacement`.
    public mutating func deleteProfile(_ id: UUID) -> UUID? {
        guard profiles.count > 1, let index = profileIndex(id) else { return nil }
        profiles.remove(at: index)
        let replacement = profiles[min(index, profiles.count - 1)].id
        for (uid, memory) in devices where memory.profileID == id {
            devices[uid]?.profileID = replacement
        }
        return replacement
    }
}
