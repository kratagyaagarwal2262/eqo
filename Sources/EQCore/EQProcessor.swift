import CoreAudio
import Foundation
import os

/// Applies an `EQChain` to Float32 audio inside a Core Audio IO callback.
///
/// `process` runs on the real-time audio thread, so it never allocates or blocks:
/// new coefficients are staged by `update` under a lock, and the audio thread only
/// picks them up when `trylock` succeeds (otherwise it keeps the previous ones).
///
/// When settings change, the next buffer glides every changed filter and the preamp
/// from the old values to the new ones, so dragging a slider doesn't click or zipper.
public final class EQProcessor: @unchecked Sendable {
    public static let maxChannels = 8
    public static let maxFilters = EQChain.slotCount

    /// Output above this level is soft-clipped instead of hard-clipping.
    public static let limiterThreshold: Float = 0.89 // about -1 dBFS

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let pendingCoefficients: UnsafeMutablePointer<BiquadCoefficients>
    private let activeCoefficients: UnsafeMutablePointer<BiquadCoefficients>
    private let previousCoefficients: UnsafeMutablePointer<BiquadCoefficients>
    private let states: UnsafeMutablePointer<BiquadState>

    /// Per-channel gain (preamp × balance), staged / current / before the last change.
    private let pendingGains: UnsafeMutablePointer<Float>
    private let activeGains: UnsafeMutablePointer<Float>
    private let previousGains: UnsafeMutablePointer<Float>

    // Written under the lock by `update`/`reset`.
    private var pendingReset = true // the first buffer starts clean, with no glide
    private var dirty = true

    // Owned by the audio thread.
    private var gliding = false

    /// Input buffers to skip before the audio to process. An aggregate device lists its
    /// sub-device's own inputs (e.g. a headset microphone) before the system-audio tap.
    /// Set only while the stream is stopped.
    public var inputBufferOffset = 0

    public init() {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        pendingCoefficients = .allocate(capacity: Self.maxFilters)
        pendingCoefficients.initialize(repeating: .identity, count: Self.maxFilters)
        activeCoefficients = .allocate(capacity: Self.maxFilters)
        activeCoefficients.initialize(repeating: .identity, count: Self.maxFilters)
        previousCoefficients = .allocate(capacity: Self.maxFilters)
        previousCoefficients.initialize(repeating: .identity, count: Self.maxFilters)
        states = .allocate(capacity: Self.maxChannels * Self.maxFilters)
        states.initialize(repeating: BiquadState(), count: Self.maxChannels * Self.maxFilters)
        pendingGains = .allocate(capacity: Self.maxChannels)
        pendingGains.initialize(repeating: 1, count: Self.maxChannels)
        activeGains = .allocate(capacity: Self.maxChannels)
        activeGains.initialize(repeating: 1, count: Self.maxChannels)
        previousGains = .allocate(capacity: Self.maxChannels)
        previousGains.initialize(repeating: 1, count: Self.maxChannels)
    }

    deinit {
        lock.deallocate()
        pendingCoefficients.deallocate()
        activeCoefficients.deallocate()
        previousCoefficients.deallocate()
        states.deallocate()
        pendingGains.deallocate()
        activeGains.deallocate()
        previousGains.deallocate()
    }

    /// Stage a new chain. Safe to call from any thread.
    public func update(chain: EQChain, sampleRate: Double) {
        let slots = chain.filters(sampleRate: sampleRate)
        let gains = (0..<Self.maxChannels).map { chain.gain(forChannel: $0) }
        os_unfair_lock_lock(lock)
        for i in 0..<Self.maxFilters { pendingCoefficients[i] = i < slots.count ? slots[i] : .identity }
        for c in 0..<Self.maxChannels { pendingGains[c] = gains[c] }
        dirty = true
        os_unfair_lock_unlock(lock)
    }

    public func update(settings: EQSettings, sampleRate: Double) {
        update(chain: EQChain(profile: settings), sampleRate: sampleRate)
    }

    /// Clear filter memory and skip the glide, e.g. before the audio stream (re)starts.
    public func reset() {
        os_unfair_lock_lock(lock)
        pendingReset = true
        dirty = true
        os_unfair_lock_unlock(lock)
    }

    /// Filter `input` into `output`. Channels are matched by index across all buffers;
    /// output channels without a matching input channel are silenced.
    public func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        gliding = false
        if os_unfair_lock_trylock(lock) {
            if dirty {
                if pendingReset {
                    states.update(repeating: BiquadState(), count: Self.maxChannels * Self.maxFilters)
                    activeCoefficients.update(from: pendingCoefficients, count: Self.maxFilters)
                    activeGains.update(from: pendingGains, count: Self.maxChannels)
                    pendingReset = false
                } else {
                    previousCoefficients.update(from: activeCoefficients, count: Self.maxFilters)
                    previousGains.update(from: activeGains, count: Self.maxChannels)
                    activeCoefficients.update(from: pendingCoefficients, count: Self.maxFilters)
                    activeGains.update(from: pendingGains, count: Self.maxChannels)
                    gliding = true
                }
                dirty = false
            }
            os_unfair_lock_unlock(lock)
        }

        let outputs = UnsafeMutableAudioBufferListPointer(output)
        for buffer in outputs {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }

        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let skip = min(max(inputBufferOffset, 0), inputs.count)
        let channels = min(Self.channelCount(inputs, skipping: skip), Self.channelCount(outputs, skipping: 0), Self.maxChannels)

        for channel in 0..<channels {
            guard let source = Self.locate(channel: channel, in: inputs, skipping: skip),
                  let destination = Self.locate(channel: channel, in: outputs, skipping: 0) else { continue }
            let frames = min(source.frames, destination.frames)
            guard frames > 0 else { continue }
            let out = destination.pointer
            let outStride = destination.stride

            let previousGain = previousGains[channel]
            let activeGain = activeGains[channel]
            if gliding && previousGain != activeGain {
                let step = (activeGain - previousGain) / Float(frames)
                var g = previousGain
                for frame in 0..<frames {
                    g += step
                    out[frame * outStride] = source.pointer[frame * source.stride] * g
                }
            } else {
                let g = activeGain
                for frame in 0..<frames {
                    out[frame * outStride] = source.pointer[frame * source.stride] * g
                }
            }

            let channelStates = states + channel * Self.maxFilters
            for f in 0..<Self.maxFilters {
                let target = activeCoefficients[f]
                let from = gliding ? previousCoefficients[f] : target
                if target == .identity && from == .identity {
                    channelStates[f] = BiquadState() // so a filter re-enabled later starts clean
                    continue
                }
                var z1 = channelStates[f].z1
                var z2 = channelStates[f].z2
                if from == target {
                    let c = target
                    for frame in 0..<frames {
                        let x = out[frame * outStride]
                        let y = c.b0 * x + z1
                        z1 = c.b1 * x - c.a1 * y + z2
                        z2 = c.b2 * x - c.a2 * y
                        out[frame * outStride] = y
                    }
                } else {
                    // Linear glide between two stable filters stays stable
                    // (the biquad stability region is convex in a1, a2).
                    let n = Float(frames)
                    let d0 = (target.b0 - from.b0) / n, d1 = (target.b1 - from.b1) / n
                    let d2 = (target.b2 - from.b2) / n, da1 = (target.a1 - from.a1) / n
                    let da2 = (target.a2 - from.a2) / n
                    var b0 = from.b0, b1 = from.b1, b2 = from.b2, a1 = from.a1, a2 = from.a2
                    for frame in 0..<frames {
                        b0 += d0; b1 += d1; b2 += d2; a1 += da1; a2 += da2
                        let x = out[frame * outStride]
                        let y = b0 * x + z1
                        z1 = b1 * x - a1 * y + z2
                        z2 = b2 * x - a2 * y
                        out[frame * outStride] = y
                    }
                }
                channelStates[f].z1 = z1
                channelStates[f].z2 = z2
            }

            for frame in 0..<frames {
                out[frame * outStride] = Self.softClip(out[frame * outStride])
            }
        }
    }

    @inline(__always)
    static func softClip(_ x: Float) -> Float {
        let t = limiterThreshold
        let magnitude = abs(x)
        if magnitude <= t { return x }
        let y = t + (1 - t) * tanhf((magnitude - t) / (1 - t))
        return x < 0 ? -y : y
    }

    private struct ChannelRef {
        let pointer: UnsafeMutablePointer<Float>
        let stride: Int
        let frames: Int
    }

    private static func channelCount(_ list: UnsafeMutableAudioBufferListPointer, skipping: Int) -> Int {
        var total = 0
        for index in skipping..<list.count { total += Int(list[index].mNumberChannels) }
        return total
    }

    /// Finds channel `channel` whether buffers are interleaved, non-interleaved, or a mix.
    private static func locate(channel: Int, in list: UnsafeMutableAudioBufferListPointer, skipping: Int) -> ChannelRef? {
        var remaining = channel
        for index in skipping..<list.count {
            let buffer = list[index]
            let count = Int(buffer.mNumberChannels)
            if remaining < count {
                guard let data = buffer.mData else { return nil }
                let samples = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                return ChannelRef(
                    pointer: data.assumingMemoryBound(to: Float.self) + remaining,
                    stride: count,
                    frames: samples / count
                )
            }
            remaining -= count
        }
        return nil
    }
}
