import CoreAudio
import Foundation
import Testing
@testable import EQCore

private let fs = 48000.0

@Suite struct FilterResponse {
    @Test func peakingHitsGainAtCentre() {
        for gain in [-12.0, -6, 3, 6, 12] {
            let c = BiquadCoefficients.make(.peaking, frequency: 1000, gainDB: gain, q: 1.41, sampleRate: fs)
            #expect(abs(c.magnitudeDB(at: 1000, sampleRate: fs) - gain) < 0.05)
            #expect(abs(c.magnitudeDB(at: 20, sampleRate: fs)) < 0.1)
        }
    }

    @Test func lowShelfBoostsBassOnly() {
        let c = BiquadCoefficients.make(.lowShelf, frequency: 100, gainDB: 8, q: 0.7071, sampleRate: fs)
        #expect(abs(c.magnitudeDB(at: 10, sampleRate: fs) - 8) < 0.2)
        #expect(abs(c.magnitudeDB(at: 100, sampleRate: fs) - 4) < 0.2) // half gain at the corner
        #expect(abs(c.magnitudeDB(at: 5000, sampleRate: fs)) < 0.1)
    }

    @Test func highShelfBoostsTrebleOnly() {
        let c = BiquadCoefficients.make(.highShelf, frequency: 8000, gainDB: -6, q: 0.7071, sampleRate: fs)
        #expect(abs(c.magnitudeDB(at: 22000, sampleRate: fs) + 6) < 0.3)
        #expect(abs(c.magnitudeDB(at: 200, sampleRate: fs)) < 0.1)
    }

    @Test func zeroGainIsIdentity() {
        #expect(BiquadCoefficients.make(.peaking, frequency: 1000, gainDB: 0, q: 1, sampleRate: fs) == .identity)
        #expect(EQSettings.flat.filters(sampleRate: fs).allSatisfy { $0 == .identity })
    }

    @Test func settingsPadsAndTrimsBands() {
        #expect(EQSettings(bands: [1, 2]).bands.count == 10)
        #expect(EQSettings(bands: Array(repeating: 1, count: 20)).bands.count == 10)
    }

    @Test func presetResponseIncludesPreamp() {
        let s = EQSettings(preamp: -5, bands: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0])
        #expect(abs(s.responseDB(at: 1000) - 1) < 0.2)
    }
}

/// Owns a heap AudioBufferList holding `channels` interleaved Float32 channels.
final class TestBuffer {
    let list: UnsafeMutableAudioBufferListPointer
    let samples: UnsafeMutablePointer<Float>
    let frames: Int
    let channels: Int

    init(frames: Int, channels: Int, interleaved: Bool) {
        self.frames = frames
        self.channels = channels
        samples = .allocate(capacity: frames * channels)
        samples.initialize(repeating: 0, count: frames * channels)
        if interleaved {
            list = AudioBufferList.allocate(maximumBuffers: 1)
            list[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: samples)
        } else {
            list = AudioBufferList.allocate(maximumBuffers: channels)
            for c in 0..<channels {
                list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: samples + c * frames)
            }
        }
    }

    var interleaved: Bool { list.count == 1 && channels > 1 }

    subscript(frame: Int, channel: Int) -> Float {
        get { interleaved ? samples[frame * channels + channel] : samples[channel * frames + frame] }
        set { if interleaved { samples[frame * channels + channel] = newValue } else { samples[channel * frames + frame] = newValue } }
    }

    deinit {
        samples.deallocate()
        free(list.unsafeMutablePointer)
    }
}

private func rms(_ b: TestBuffer, channel: Int, from start: Int) -> Double {
    var sum = 0.0
    for f in start..<b.frames { sum += Double(b[f, channel] * b[f, channel]) }
    return sqrt(sum / Double(b.frames - start))
}

@Suite struct Processing {
    func run(_ settings: EQSettings, inputInterleaved: Bool, outputInterleaved: Bool, outChannels: Int = 2,
             frequency: Double = 1000, amplitude: Float = 0.1) -> (TestBuffer, TestBuffer) {
        let frames = 9600
        let input = TestBuffer(frames: frames, channels: 2, interleaved: inputInterleaved)
        let output = TestBuffer(frames: frames, channels: outChannels, interleaved: outputInterleaved)
        for f in 0..<frames {
            let v = amplitude * Float(sin(2 * Double.pi * frequency * Double(f) / fs))
            input[f, 0] = v
            input[f, 1] = -v
        }
        let processor = EQProcessor()
        processor.update(settings: settings, sampleRate: fs)
        processor.process(input: UnsafePointer(input.list.unsafePointer), output: output.list.unsafeMutablePointer)
        return (input, output)
    }

    @Test(arguments: [(true, true), (false, false), (true, false), (false, true)])
    func flatIsBitExact(inInterleaved: Bool, outInterleaved: Bool) {
        let (input, output) = run(.flat, inputInterleaved: inInterleaved, outputInterleaved: outInterleaved)
        for f in 0..<input.frames {
            #expect(output[f, 0] == input[f, 0])
            #expect(output[f, 1] == input[f, 1])
        }
    }

    @Test func boostRaisesLevel() {
        let s = EQSettings(bands: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0])
        let (input, output) = run(s, inputInterleaved: true, outputInterleaved: true)
        let ratioDB = 20 * log10(rms(output, channel: 0, from: 4800) / rms(input, channel: 0, from: 4800))
        #expect(abs(ratioDB - 6) < 0.2)
    }

    @Test func bassKnobLeavesMidsAlone() {
        let s = EQSettings(bass: 10)
        let (input, output) = run(s, inputInterleaved: true, outputInterleaved: true, frequency: 3000)
        let ratioDB = 20 * log10(rms(output, channel: 1, from: 4800) / rms(input, channel: 1, from: 4800))
        #expect(abs(ratioDB) < 0.2)
    }

    @Test func extraOutputChannelsAreSilent() {
        let (_, output) = run(.flat, inputInterleaved: true, outputInterleaved: true, outChannels: 4)
        #expect((0..<output.frames).allSatisfy { output[$0, 2] == 0 && output[$0, 3] == 0 })
        #expect(rms(output, channel: 0, from: 0) > 0.05)
    }

    @Test func limiterKeepsOutputBelowFullScale() {
        let s = EQSettings(preamp: 12)
        let (_, output) = run(s, inputInterleaved: true, outputInterleaved: true, amplitude: 0.9)
        #expect((0..<output.frames).allSatisfy { abs(output[$0, 0]) <= 1.0 })
    }
}
