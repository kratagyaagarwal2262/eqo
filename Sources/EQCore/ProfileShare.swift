import Foundation

public enum ProfileShareError: LocalizedError, Equatable, Sendable {
    case invalidFormat
    case unsupportedVersion(Int)
    case payloadTooLarge
    case corruptedData

    public var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "Not a valid eqo profile or share link."
        case .unsupportedVersion(let version):
            return "This profile requires a newer version of eqo (format v\(version))."
        case .payloadTooLarge:
            return "This profile data is too large to import."
        case .corruptedData:
            return "The shared profile data appears corrupted."
        }
    }
}

public struct SharedProfile: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let fileExtension = "eqo"
    public static let urlScheme = "eqo"
    public static let urlHost = "profile"
    public static let uti = "local.equaliser.profile"

    private static let maxCompressedBytes = 65_536
    private static let maxJSONBytes = 131_072
    private static let correctionPreampRange: ClosedRange<Double> = -30...30

    public var version: Int
    public var name: String
    public var headphone: String?
    public var settings: EQSettings
    public var correction: HeadphoneCorrection?
    public var correctionEnabled: Bool
    public var note: String?

    public init(
        version: Int = SharedProfile.currentVersion,
        name: String,
        headphone: String? = nil,
        settings: EQSettings = .flat,
        correction: HeadphoneCorrection? = nil,
        correctionEnabled: Bool = false,
        note: String? = nil
    ) {
        self.version = version

        let trimmedHeadphone = headphone?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.headphone = (trimmedHeadphone?.isEmpty == false) ? trimmedHeadphone : nil

        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = (trimmedNote?.isEmpty == false) ? trimmedNote : nil

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmedName.isEmpty ? (self.headphone ?? "Shared Profile") : trimmedName

        self.settings = Self.sanitizeSettings(settings)
        self.correction = correction.map(Self.sanitizeCorrection)
        self.correctionEnabled = self.correction != nil ? correctionEnabled : false
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        let version = try c.decode(Int.self, forKey: .version)
        if version < 1 {
            throw ProfileShareError.invalidFormat
        }
        if version > Self.currentVersion {
            throw ProfileShareError.unsupportedVersion(version)
        }

        let name = try c.decode(String.self, forKey: .name)
        let headphone = try c.decodeIfPresent(String.self, forKey: .headphone)
        let settings = try c.decode(EQSettings.self, forKey: .settings)
        let correction = try c.decodeIfPresent(HeadphoneCorrection.self, forKey: .correction)
        let correctionEnabled = try c.decodeIfPresent(Bool.self, forKey: .correctionEnabled) ?? false
        let note = try c.decodeIfPresent(String.self, forKey: .note)

        guard settings.preamp.isFinite,
              settings.bass.isFinite,
              settings.treble.isFinite,
              settings.bands.allSatisfy(\.isFinite) else {
            throw ProfileShareError.corruptedData
        }

        if let correction {
            guard correction.preamp.isFinite,
                  correction.filters.allSatisfy({
                      $0.frequency.isFinite && $0.frequency > 0 &&
                      $0.gain.isFinite &&
                      $0.q.isFinite && $0.q > 0
                  }) else {
                throw ProfileShareError.corruptedData
            }
        }

        self.init(
            version: version,
            name: name,
            headphone: headphone,
            settings: settings,
            correction: correction,
            correctionEnabled: correctionEnabled,
            note: note
        )
    }

    public var previewChain: EQChain {
        EQChain(profile: settings, correction: correctionEnabled ? correction : nil)
    }

    public var suggestedFilename: String {
        let rawBase: String
        if let headphone, !headphone.isEmpty,
           name.range(of: headphone, options: .caseInsensitive) == nil {
            rawBase = "\(name) - \(headphone)"
        } else {
            rawBase = name
        }

        var replaced = ""
        replaced.reserveCapacity(rawBase.count)
        for scalar in rawBase.unicodeScalars {
            if scalar == "/" || scalar == ":" || scalar == "\\" {
                replaced.append("-")
            } else if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                replaced.append(" ")
            } else {
                replaced.unicodeScalars.append(scalar)
            }
        }

        var collapsed = replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while collapsed.hasPrefix(".") {
            collapsed.removeFirst()
        }
        collapsed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)

        let safeBase = collapsed.isEmpty ? "eqo-profile" : collapsed
        return "\(safeBase).\(Self.fileExtension)"
    }

    public static func cleanHeadphoneName(_ deviceName: String) -> String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [
            trimmed.range(of: "'s ", options: .caseInsensitive),
            trimmed.range(of: "’s ", options: .caseInsensitive),
        ].compactMap { $0 }

        if let earliest = candidates.min(by: { $0.lowerBound < $1.lowerBound }) {
            let cleaned = String(trimmed[earliest.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return trimmed
    }

    public func encodeFileData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decodeFileData(_ data: Data) throws -> SharedProfile {
        guard data.count <= maxJSONBytes else {
            throw ProfileShareError.payloadTooLarge
        }
        do {
            return try JSONDecoder().decode(SharedProfile.self, from: data)
        } catch let error as ProfileShareError {
            throw error
        } catch is DecodingError {
            throw ProfileShareError.invalidFormat
        }
    }

    public func encodeShareLink() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData = try encoder.encode(self)
        let compressed = try (jsonData as NSData).compressed(using: .zlib) as Data
        let base64url = compressed.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(Self.urlScheme)://\(Self.urlHost)/v\(version).\(base64url)"
    }

    public func encodeURL() throws -> URL {
        let link = try encodeShareLink()
        guard let url = URL(string: link) else {
            throw ProfileShareError.invalidFormat
        }
        return url
    }

    public static func decode(url: URL) throws -> SharedProfile {
        if url.isFileURL {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > maxJSONBytes {
                throw ProfileShareError.payloadTooLarge
            }
            let data = try Data(contentsOf: url)
            return try decodeFileData(data)
        }

        guard url.scheme?.lowercased() == urlScheme,
              url.host?.lowercased() == urlHost else {
            throw ProfileShareError.invalidFormat
        }

        let pathPayload = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let payload: String
        if !pathPayload.isEmpty {
            payload = pathPayload
        } else if let queryValue = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "d" })?.value,
                  !queryValue.isEmpty {
            payload = queryValue
        } else {
            throw ProfileShareError.invalidFormat
        }

        return try decodeSharePayload(payload)
    }

    public static func parse(_ text: String) throws -> SharedProfile {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ProfileShareError.invalidFormat
        }

        if trimmed.hasPrefix("{") {
            return try decodeFileData(Data(trimmed.utf8))
        }

        if let range = trimmed.range(of: "\(urlScheme)://\(urlHost)", options: .caseInsensitive) {
            let afterHost = trimmed[range.upperBound...]
            if afterHost.first == "/" || afterHost.first == "?" {
                let afterStart = trimmed[range.lowerBound...]
                let rawToken = afterStart.prefix(while: { !$0.isWhitespace && !$0.isNewline })
                let trailingPunctuation = CharacterSet(charactersIn: ".,)]>\"';!?")
                let cleaned = String(rawToken).trimmingCharacters(in: trailingPunctuation)
                guard let url = URL(string: cleaned) else {
                    throw ProfileShareError.invalidFormat
                }
                return try decode(url: url)
            }
        }

        if let dotIndex = trimmed.firstIndex(of: "."),
           trimmed.first?.lowercased() == "v",
           Int(trimmed[trimmed.index(after: trimmed.startIndex)..<dotIndex]) != nil,
           !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) {
            guard let url = URL(string: "\(urlScheme)://\(urlHost)/\(trimmed)") else {
                throw ProfileShareError.invalidFormat
            }
            return try decode(url: url)
        }

        throw ProfileShareError.invalidFormat
    }

    private static func decodeSharePayload(_ payload: String) throws -> SharedProfile {
        guard let dotIndex = payload.firstIndex(of: "."),
              payload.first?.lowercased() == "v" else {
            throw ProfileShareError.invalidFormat
        }

        let versionStart = payload.index(after: payload.startIndex)
        let versionString = String(payload[versionStart..<dotIndex])
        guard let linkVersion = Int(versionString) else {
            throw ProfileShareError.invalidFormat
        }
        if linkVersion < 1 {
            throw ProfileShareError.invalidFormat
        }
        if linkVersion > currentVersion {
            throw ProfileShareError.unsupportedVersion(linkVersion)
        }

        let encoded = String(payload[payload.index(after: dotIndex)...])
        guard !encoded.isEmpty else {
            throw ProfileShareError.invalidFormat
        }

        // 65,536 bytes base64-encoded is at most 87,384 characters.
        let maxBase64Chars = ((maxCompressedBytes + 2) / 3) * 4
        guard encoded.utf8.count <= maxBase64Chars else {
            throw ProfileShareError.payloadTooLarge
        }

        var base64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }

        guard let compressed = Data(base64Encoded: base64) else {
            throw ProfileShareError.corruptedData
        }
        guard compressed.count <= maxCompressedBytes else {
            throw ProfileShareError.payloadTooLarge
        }

        let decompressed: Data
        do {
            decompressed = try (compressed as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw ProfileShareError.corruptedData
        }
        guard decompressed.count <= maxJSONBytes else {
            throw ProfileShareError.payloadTooLarge
        }

        return try decodeFileData(decompressed)
    }

    private static func sanitizeSettings(_ settings: EQSettings) -> EQSettings {
        func clampGain(_ value: Double) -> Double {
            guard value.isFinite else { return 0 }
            return min(max(value, EQSettings.gainRange.lowerBound), EQSettings.gainRange.upperBound)
        }

        return EQSettings(
            preamp: clampGain(settings.preamp),
            bass: clampGain(settings.bass),
            treble: clampGain(settings.treble),
            bands: settings.bands.map(clampGain)
        )
    }

    private static func sanitizeCorrection(_ correction: HeadphoneCorrection) -> HeadphoneCorrection {
        let preamp: Double = correction.preamp.isFinite
            ? min(max(correction.preamp, correctionPreampRange.lowerBound), correctionPreampRange.upperBound)
            : 0
        let validFilters = correction.filters.filter {
            $0.frequency.isFinite && $0.frequency > 0 &&
            $0.gain.isFinite &&
            $0.q.isFinite && $0.q > 0
        }
        return HeadphoneCorrection(
            name: correction.name.trimmingCharacters(in: .whitespacesAndNewlines),
            source: correction.source.trimmingCharacters(in: .whitespacesAndNewlines),
            preamp: preamp,
            filters: Array(validFilters.prefix(EQChain.correctionSlots))
        )
    }
}
