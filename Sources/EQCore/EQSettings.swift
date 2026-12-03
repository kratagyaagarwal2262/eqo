import Foundation

/// Everything the user can adjust. Gains are in dB.
public struct EQSettings: Codable, Equatable, Sendable {
    public static let bandFrequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let gainRange: ClosedRange<Double> = -12...12
    public static let bassFrequency: Double = 100
    public static let trebleFrequency: Double = 8000

    /// Q for octave-spaced peaking bands.
    static let bandQ: Double = 1.41
    /// Q equivalent to a shelf slope of 1 (no overshoot).
    static let shelfQ: Double = 0.7071

    /// Overall gain applied before the filters; lower it to make room for boosts.
    public var preamp: Double
    /// Low-shelf gain below ~100 Hz.
    public var bass: Double
    /// High-shelf gain above ~8 kHz.
    public var treble: Double
    /// One gain per entry in `bandFrequencies`.
    public var bands: [Double]

    public init(preamp: Double = 0, bass: Double = 0, treble: Double = 0, bands: [Double]? = nil) {
        self.preamp = preamp
        self.bass = bass
        self.treble = treble
        var b = bands ?? []
        b = Array(b.prefix(Self.bandFrequencies.count))
        b += Array(repeating: 0, count: Self.bandFrequencies.count - b.count)
        self.bands = b
    }

    public static let flat = EQSettings()

    /// The filter chain, in processing order.
    public func filters(sampleRate: Double) -> [BiquadCoefficients] {
        var chain: [BiquadCoefficients] = [
            .make(.lowShelf, frequency: Self.bassFrequency, gainDB: bass, q: Self.shelfQ, sampleRate: sampleRate),
            .make(.highShelf, frequency: Self.trebleFrequency, gainDB: treble, q: Self.shelfQ, sampleRate: sampleRate),
        ]
        for (index, frequency) in Self.bandFrequencies.enumerated() {
            let gain = index < bands.count ? bands[index] : 0
            chain.append(.make(.peaking, frequency: frequency, gainDB: gain, q: Self.bandQ, sampleRate: sampleRate))
        }
        return chain
    }

    /// Combined response of the preamp and every filter, in dB. Used to draw the curve.
    public func responseDB(at frequency: Double, sampleRate: Double = 48000) -> Double {
        filters(sampleRate: sampleRate).reduce(preamp) { $0 + $1.magnitudeDB(at: frequency, sampleRate: sampleRate) }
    }
}

public struct EQPreset: Identifiable, Hashable, Sendable {
    public let name: String
    public let settings: EQSettings
    public var id: String { name }

    public static func == (lhs: EQPreset, rhs: EQPreset) -> Bool { lhs.name == rhs.name }
    public func hash(into hasher: inout Hasher) { hasher.combine(name) }

    //                                      32  64  125 250 500 1k  2k  4k  8k  16k
    public static let all: [EQPreset] = [
        EQPreset(name: "Flat", settings: .flat),
        EQPreset(name: "Bass Boost", settings: EQSettings(preamp: -5, bands: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0])),
        EQPreset(name: "Treble Boost", settings: EQSettings(preamp: -5, bands: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6])),
        EQPreset(name: "Vocal / Podcast", settings: EQSettings(preamp: -3, bands: [-3, -2, -1, 0, 2, 3, 3, 2, 0, -1])),
        EQPreset(name: "Loudness", settings: EQSettings(preamp: -4, bands: [5, 4, 2, 0, -1, 0, 0, 1, 3, 4])),
        EQPreset(name: "Acoustic", settings: EQSettings(preamp: -3, bands: [3, 3, 2, 1, 1, 1, 2, 2, 2, 1])),
        EQPreset(name: "Electronic", settings: EQSettings(preamp: -4, bands: [5, 4, 1, 0, -2, 1, 0, 1, 4, 5])),
        EQPreset(name: "Small Speakers", settings: EQSettings(preamp: -3, bands: [-6, -3, 2, 3, 2, 0, 0, 1, 2, 1])),
    ]
}
