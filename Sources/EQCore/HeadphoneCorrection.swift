import Foundation

/// One parametric filter as published by AutoEQ (`PK`, `LSC`, `HSC`).
public struct ParametricFilter: Codable, Equatable, Sendable {
    public enum FilterType: String, Codable, Sendable {
        case peaking = "PK"
        case lowShelf = "LSC"
        case highShelf = "HSC"

        var biquadKind: BiquadCoefficients.Kind {
            switch self {
            case .peaking: .peaking
            case .lowShelf: .lowShelf
            case .highShelf: .highShelf
            }
        }
    }

    public var type: FilterType
    public var frequency: Double
    public var gain: Double
    public var q: Double

    public init(type: FilterType, frequency: Double, gain: Double, q: Double) {
        self.type = type; self.frequency = frequency; self.gain = gain; self.q = q
    }

    public func coefficients(sampleRate: Double) -> BiquadCoefficients {
        .make(type.biquadKind, frequency: frequency, gainDB: gain, q: q, sampleRate: sampleRate)
    }

    // Stored compactly as ["PK", 105, 6.5, 0.7] to keep the bundled database small.
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        type = try c.decode(FilterType.self)
        frequency = try c.decode(Double.self)
        gain = try c.decode(Double.self)
        q = try c.decode(Double.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(type); try c.encode(frequency); try c.encode(gain); try c.encode(q)
    }
}

/// A measured correction for one headphone model, from the AutoEQ project.
public struct HeadphoneCorrection: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    /// Who measured it, e.g. "oratory1990".
    public var source: String
    public var preamp: Double
    public var filters: [ParametricFilter]

    public var id: String { name }

    public init(name: String, source: String, preamp: Double, filters: [ParametricFilter]) {
        self.name = name; self.source = source; self.preamp = preamp; self.filters = filters
    }

    enum CodingKeys: String, CodingKey {
        case name = "n", source = "s", preamp = "p", filters = "f"
    }
}

/// Matches an output device's name (e.g. "Alex's AirPods Pro") to AutoEQ model names.
public enum HeadphoneMatcher {
    /// Words that say nothing about the model.
    static let genericWords: Set<String> = [
        "headphones", "headphone", "headset", "earbuds", "earphones", "earphone",
        "wireless", "bluetooth", "stereo", "audio", "the", "my", "le",
    ]

    /// Lower-cased model tokens, with any "Owner's " prefix and "(variant)" suffix removed.
    /// Hyphens inside a token are dropped so "WH-1000XM4" and "WH1000XM4" compare equal.
    public static func tokens(_ name: String) -> [String] {
        var text = name.lowercased().replacingOccurrences(of: "’", with: "'")
        if let range = text.range(of: "'s ") { text = String(text[range.upperBound...]) }
        if let paren = text.firstIndex(of: "(") { text = String(text[..<paren]) }
        return text
            .split(whereSeparator: { $0.isWhitespace || $0 == "_" || $0 == "/" })
            .map { String($0.filter { $0.isLetter || $0.isNumber }) }
            .filter { !$0.isEmpty }
    }

    /// 0…1: how well `candidate` (an AutoEQ name like "Sony WH-1000XM4") describes `device`.
    public static func score(device: String, candidate: String) -> Double {
        let deviceTokens = Set(tokens(device)).subtracting(genericWords)
        var candidateTokens = tokens(candidate).filter { !genericWords.contains($0) }
        // Device names usually omit the brand ("AirPods Pro", not "Apple AirPods Pro").
        if let brand = candidateTokens.first, !deviceTokens.contains(brand), candidateTokens.count > 1 {
            candidateTokens.removeFirst()
        }
        let candidateSet = Set(candidateTokens)
        guard !deviceTokens.isEmpty, !candidateSet.isEmpty else { return 0 }
        let matched = Double(candidateSet.intersection(deviceTokens).count)
        var dice = 2 * matched / Double(candidateSet.count + deviceTokens.count)
        // Prefer the plain model over measurement variants like "(ANC on)" when otherwise equal.
        if candidate.contains("(") { dice *= 0.98 }
        return dice
    }

    /// The best match if it is confident enough to suggest, else nil.
    public static func bestMatch(
        for deviceName: String,
        in database: [HeadphoneCorrection],
        threshold: Double = 0.8
    ) -> HeadphoneCorrection? {
        var best: (HeadphoneCorrection, Double)?
        for entry in database {
            let s = score(device: deviceName, candidate: entry.name)
            if s > (best?.1 ?? 0) || (s == best?.1 && entry.name.count < best!.0.name.count) {
                best = (entry, s)
            }
        }
        guard let best, best.1 >= threshold else { return nil }
        return best.0
    }

    /// Entries whose names contain every word of `query`, closest first.
    public static func search(_ query: String, in database: [HeadphoneCorrection], limit: Int = 40) -> [HeadphoneCorrection] {
        let words = query.lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map { String($0.filter { $0.isLetter || $0.isNumber }) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let hits = database.filter { entry in
            let haystack = entry.name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
            return words.allSatisfy { haystack.contains($0) }
        }
        return hits
            .sorted { ($0.name.count, $0.name) < ($1.name.count, $1.name) }
            .prefix(limit)
            .map { $0 }
    }
}
