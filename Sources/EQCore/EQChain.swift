import Foundation

/// Raises bass and treble as the volume goes down, because ears lose sensitivity to both
/// at low listening levels (equal-loudness contours).
public enum LoudnessCompensation {
    public static let maxBassDB = 10.0
    public static let maxTrebleDB = 4.0
    public static let bassFrequency = 120.0
    public static let trebleFrequency = 10000.0

    /// - Parameters:
    ///   - volume: the device's volume slider, 0…1.
    ///   - amount: user strength, 0…1.
    /// - Returns: shelf gains in dB, rounded to 0.5 dB so small volume nudges don't retune filters.
    public static func gains(volume: Double, amount: Double) -> (bass: Double, treble: Double) {
        let quietness = min(max(1 - volume, 0), 1) * min(max(amount, 0), 1)
        func half(_ x: Double) -> Double { (x * 2).rounded() / 2 }
        return (half(maxBassDB * quietness), half(maxTrebleDB * quietness))
    }
}

/// Everything the processor applies, in fixed filter slots:
///
///     0‥11   the profile (bass shelf, treble shelf, 10 bands)
///     12‥13  loudness compensation (bass shelf, treble shelf)
///     14‥29  headphone correction
///
/// Slots never move, so turning a layer on or off doesn't reshuffle filter memory,
/// and the processor can glide each slot from its old to its new coefficients.
public struct EQChain: Equatable, Sendable {
    public static let correctionSlots = 16
    public static let slotCount = 12 + 2 + correctionSlots

    public var profile: EQSettings
    public var correction: HeadphoneCorrection?
    public var loudnessBass: Double
    public var loudnessTreble: Double
    /// −1 (left only) … 0 (centre) … +1 (right only). Only the opposite side is turned down,
    /// so centre leaves both channels untouched.
    public var balance: Double

    public init(
        profile: EQSettings = .flat,
        correction: HeadphoneCorrection? = nil,
        loudnessBass: Double = 0,
        loudnessTreble: Double = 0,
        balance: Double = 0
    ) {
        self.profile = profile
        self.correction = correction
        self.loudnessBass = loudnessBass
        self.loudnessTreble = loudnessTreble
        self.balance = balance
    }

    /// Linear gain multiplier from balance: channel 0 is left, 1 is right, others are unaffected.
    public static func balanceFactor(_ balance: Double, channel: Int) -> Float {
        let b = min(max(balance, -1), 1)
        switch channel {
        case 0: return Float(b > 0 ? 1 - b : 1)
        case 1: return Float(b < 0 ? 1 + b : 1)
        default: return 1
        }
    }

    /// Preamp and balance combined, for one output channel.
    public func gain(forChannel channel: Int) -> Float {
        preampLinear * Self.balanceFactor(balance, channel: channel)
    }

    /// Total gain before the filters. Loudness boosts take their own headroom so they don't clip.
    public var preampDB: Double {
        profile.preamp + (correction?.preamp ?? 0) - max(0, loudnessBass, loudnessTreble)
    }

    public var preampLinear: Float { Float(pow(10, preampDB / 20)) }

    public func filters(sampleRate: Double) -> [BiquadCoefficients] {
        var slots = profile.filters(sampleRate: sampleRate)
        slots.append(.make(.lowShelf, frequency: LoudnessCompensation.bassFrequency, gainDB: loudnessBass,
                           q: EQSettings.shelfQ, sampleRate: sampleRate))
        slots.append(.make(.highShelf, frequency: LoudnessCompensation.trebleFrequency, gainDB: loudnessTreble,
                           q: EQSettings.shelfQ, sampleRate: sampleRate))
        let correctionFilters = (correction?.filters ?? []).prefix(Self.correctionSlots)
        slots += correctionFilters.map { $0.coefficients(sampleRate: sampleRate) }
        slots += Array(repeating: .identity, count: Self.slotCount - slots.count)
        return slots
    }

    public func responseDB(at frequency: Double, sampleRate: Double = 48000) -> Double {
        filters(sampleRate: sampleRate).reduce(preampDB) { $0 + $1.magnitudeDB(at: frequency, sampleRate: sampleRate) }
    }
}
