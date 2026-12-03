import Foundation

/// Normalised biquad coefficients (a0 == 1), per the RBJ Audio EQ Cookbook.
public struct BiquadCoefficients: Equatable, Sendable {
    public var b0: Float
    public var b1: Float
    public var b2: Float
    public var a1: Float
    public var a2: Float

    public init(b0: Float, b1: Float, b2: Float, a1: Float, a2: Float) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    /// Passes audio through unchanged.
    public static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    public enum Kind: Sendable {
        case peaking
        case lowShelf
        case highShelf
    }

    public static func make(
        _ kind: Kind,
        frequency: Double,
        gainDB: Double,
        q: Double,
        sampleRate: Double
    ) -> BiquadCoefficients {
        guard sampleRate > 0, gainDB != 0, q > 0 else { return .identity }

        let f = min(max(frequency, 10), sampleRate * 0.45)
        let A = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * f / sampleRate
        let cosw = cos(w0)
        let alpha = sin(w0) / (2 * q)
        let twoSqrtAAlpha = 2 * sqrt(A) * alpha

        let b0, b1, b2, a0, a1, a2: Double
        switch kind {
        case .peaking:
            b0 = 1 + alpha * A
            b1 = -2 * cosw
            b2 = 1 - alpha * A
            a0 = 1 + alpha / A
            a1 = -2 * cosw
            a2 = 1 - alpha / A
        case .lowShelf:
            b0 = A * ((A + 1) - (A - 1) * cosw + twoSqrtAAlpha)
            b1 = 2 * A * ((A - 1) - (A + 1) * cosw)
            b2 = A * ((A + 1) - (A - 1) * cosw - twoSqrtAAlpha)
            a0 = (A + 1) + (A - 1) * cosw + twoSqrtAAlpha
            a1 = -2 * ((A - 1) + (A + 1) * cosw)
            a2 = (A + 1) + (A - 1) * cosw - twoSqrtAAlpha
        case .highShelf:
            b0 = A * ((A + 1) + (A - 1) * cosw + twoSqrtAAlpha)
            b1 = -2 * A * ((A - 1) + (A + 1) * cosw)
            b2 = A * ((A + 1) + (A - 1) * cosw - twoSqrtAAlpha)
            a0 = (A + 1) - (A - 1) * cosw + twoSqrtAAlpha
            a1 = 2 * ((A - 1) - (A + 1) * cosw)
            a2 = (A + 1) - (A - 1) * cosw - twoSqrtAAlpha
        }

        return BiquadCoefficients(
            b0: Float(b0 / a0),
            b1: Float(b1 / a0),
            b2: Float(b2 / a0),
            a1: Float(a1 / a0),
            a2: Float(a2 / a0)
        )
    }

    /// The filter's gain in dB at `frequency`, evaluated from its transfer function.
    public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let (b0, b1, b2) = (Double(self.b0), Double(self.b1), Double(self.b2))
        let (a1, a2) = (Double(self.a1), Double(self.a2))
        let numRe = b0 + b1 * cos(w) + b2 * cos(2 * w)
        let numIm = -(b1 * sin(w) + b2 * sin(2 * w))
        let denRe = 1 + a1 * cos(w) + a2 * cos(2 * w)
        let denIm = -(a1 * sin(w) + a2 * sin(2 * w))
        return 10 * log10((numRe * numRe + numIm * numIm) / (denRe * denRe + denIm * denIm))
    }
}

/// Per-channel memory for one biquad (transposed direct form II).
public struct BiquadState: Sendable {
    public var z1: Float = 0
    public var z2: Float = 0
    public init() {}
}
