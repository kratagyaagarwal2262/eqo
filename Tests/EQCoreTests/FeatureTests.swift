import CoreAudio
import Foundation
import Testing
@testable import EQCore

private let database: [HeadphoneCorrection] = {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/autoeq.json")
    let data = try! Data(contentsOf: url)
    return try! JSONDecoder().decode([HeadphoneCorrection].self, from: data)
}()

@Suite struct HeadphoneMatching {
    @Test func bundledDatabaseDecodes() {
        #expect(database.count > 5000)
        #expect(database.allSatisfy { !$0.filters.isEmpty && $0.filters.count <= EQChain.correctionSlots })
    }

    @Test(arguments: [
        ("Alex’s AirPods Pro", "Apple AirPods Pro"),
        ("WH-1000XM4", "Sony WH-1000XM4"),
        ("Sony WH-1000XM4", "Sony WH-1000XM4"),
        ("HD 650", "Sennheiser HD 650"),
    ])
    func suggestsTheRightModel(device: String, expected: String) {
        #expect(HeadphoneMatcher.bestMatch(for: device, in: database)?.name == expected)
    }

    @Test(arguments: ["External Headphones", "MacBook Pro Speakers", "LG HDR 4K", "BlackHole 2ch"])
    func doesNotGuessForGenericDevices(device: String) {
        #expect(HeadphoneMatcher.bestMatch(for: device, in: database) == nil)
    }

    @Test func searchFindsByAnyWords() {
        let hits = HeadphoneMatcher.search("1000xm4", in: database)
        #expect(Set(hits.prefix(2).map(\.name)) == ["Sony WF-1000XM4", "Sony WH-1000XM4"])
        #expect(HeadphoneMatcher.search("airpods pro", in: database).contains { $0.name == "Apple AirPods Pro" })
        #expect(HeadphoneMatcher.search("   ", in: database).isEmpty)
    }

    @Test func compactFilterEncodingRoundTrips() throws {
        let c = HeadphoneCorrection(name: "X", source: "Y", preamp: -3,
                                    filters: [ParametricFilter(type: .lowShelf, frequency: 105, gain: 4, q: 0.7)])
        let json = String(decoding: try JSONEncoder().encode(c), as: UTF8.self)
        #expect(json.contains("[\"LSC\",105,4,0.7]"))
        #expect(try JSONDecoder().decode(HeadphoneCorrection.self, from: Data(json.utf8)) == c)
    }
}

@Suite struct Loudness {
    @Test func nothingAtFullVolume() {
        let g = LoudnessCompensation.gains(volume: 1, amount: 1)
        #expect(g.bass == 0 && g.treble == 0)
    }

    @Test func moreBoostWhenQuieterAndStronger() {
        let quiet = LoudnessCompensation.gains(volume: 0.2, amount: 0.6)
        let louder = LoudnessCompensation.gains(volume: 0.6, amount: 0.6)
        #expect(quiet.bass > louder.bass && quiet.treble >= louder.treble)
        #expect(LoudnessCompensation.gains(volume: 0, amount: 1).bass == LoudnessCompensation.maxBassDB)
        #expect(quiet.bass.truncatingRemainder(dividingBy: 0.5) == 0)
    }

    @Test func chainReservesHeadroomForLoudness() {
        let chain = EQChain(profile: EQSettings(preamp: -2), loudnessBass: 6, loudnessTreble: 2)
        #expect(chain.preampDB == -8)
        #expect(abs(chain.responseDB(at: 20) - (-2)) < 0.3)   // bass boost cancels the headroom
        #expect(abs(chain.responseDB(at: 1000) - (-8)) < 0.3)
    }
}

@Suite struct Chains {
    @Test func slotsAreFixed() {
        let correction = database.first { $0.name == "Sony WH-1000XM4" }!
        let without = EQChain(profile: EQSettings(bass: 3)).filters(sampleRate: 48000)
        let with = EQChain(profile: EQSettings(bass: 3), correction: correction).filters(sampleRate: 48000)
        #expect(without.count == EQChain.slotCount && with.count == EQChain.slotCount)
        #expect(Array(without[0..<14]) == Array(with[0..<14]))
        #expect(without[14...].allSatisfy { $0 == .identity })
        #expect(with[14..<24].allSatisfy { $0 != .identity })
    }

    @Test func correctionAppliesItsPreamp() {
        let correction = HeadphoneCorrection(name: "T", source: "S", preamp: -4, filters: [])
        #expect(EQChain(correction: correction).preampDB == -4)
    }
}

@Suite struct Profiles {
    @Test func newDeviceBorrowsProfileFromSameKind() {
        var library = Library()
        let movies = library.addProfile(named: "Movies", settings: EQSettings(bass: 4))
        let base = Date(timeIntervalSince1970: 1000)
        library.activate(deviceUID: "airpods", name: "AirPods", kind: .bluetooth, fallback: movies.id, now: base)
        library.activate(deviceUID: "speakers", name: "Speakers", kind: .builtIn,
                         fallback: library.profiles[0].id, now: base.addingTimeInterval(10))
        #expect(library.devices["speakers"]?.profileID == library.profiles[0].id)

        let chosen = library.activate(deviceUID: "sony", name: "WH-1000XM4", kind: .bluetooth,
                                      fallback: library.profiles[0].id, now: base.addingTimeInterval(20))
        #expect(chosen == movies.id)
    }

    @Test func rememberedProfileWins() {
        var library = Library()
        let podcasts = library.addProfile(named: "Podcasts", settings: .flat)
        library.activate(deviceUID: "a", name: "A", kind: .usb, fallback: podcasts.id)
        #expect(library.activate(deviceUID: "a", name: "A", kind: .usb, fallback: library.profiles[0].id) == podcasts.id)
    }

    @Test func deletingMovesDevicesToAnotherProfile() {
        var library = Library()
        let gaming = library.addProfile(named: "Gaming", settings: .flat)
        library.activate(deviceUID: "a", name: "A", kind: .usb, fallback: gaming.id)
        let replacement = library.deleteProfile(gaming.id)
        #expect(replacement == library.profiles[0].id)
        #expect(library.devices["a"]?.profileID == replacement)
        #expect(library.deleteProfile(library.profiles[0].id) == nil) // never deletes the last one
    }

    @Test func namesStayUnique() {
        var library = Library()
        #expect(library.addProfile(named: "Default", settings: .flat).name == "Default 2")
        #expect(library.addProfile(named: "  ", settings: .flat).name == "Profile")
    }

    @Test func decodesOlderSavesWithMissingFields() throws {
        let library = try JSONDecoder().decode(Library.self, from: Data("{}".utf8))
        #expect(library.profiles.count == 1 && library.loudnessAmount == 0.6)
    }
}

@Suite struct Gliding {
    @Test func changeGlidesThenSettles() {
        let frames = 4800
        let processor = EQProcessor()
        let input = TestBuffer(frames: frames, channels: 2, interleaved: true)
        let output = TestBuffer(frames: frames, channels: 2, interleaved: true)
        for f in 0..<frames { input[f, 0] = 0.25; input[f, 1] = 0.25 }

        processor.update(chain: EQChain(), sampleRate: 48000)
        processor.process(input: UnsafePointer(input.list.unsafePointer), output: output.list.unsafeMutablePointer)
        #expect(output[frames - 1, 0] == 0.25)

        processor.update(chain: EQChain(profile: EQSettings(preamp: -6.0206)), sampleRate: 48000)
        processor.process(input: UnsafePointer(input.list.unsafePointer), output: output.list.unsafeMutablePointer)
        #expect(output[0, 0] > 0.249)                    // starts where it was…
        #expect(abs(output[frames - 1, 0] - 0.125) < 1e-4) // …and lands on the new gain

        processor.process(input: UnsafePointer(input.list.unsafePointer), output: output.list.unsafeMutablePointer)
        #expect(abs(output[0, 0] - 0.125) < 1e-4)
    }
}

@Suite struct StereoIntegrity {
    /// Noise that is identical on both channels must come out identical on both channels.
    @Test(arguments: EQPreset.all.map(\.name))
    func presetsTreatBothChannelsAlike(presetName: String) {
        let preset = EQPreset.all.first { $0.name == presetName }!
        let correction = database.first { $0.name == "Sony WH-1000XM4" }!
        let chain = EQChain(profile: preset.settings, correction: correction, loudnessBass: 4, loudnessTreble: 1.5)
        let frames = 4096
        let input = TestBuffer(frames: frames, channels: 2, interleaved: true)
        let output = TestBuffer(frames: frames, channels: 2, interleaved: true)
        var seed: UInt32 = 12345
        for f in 0..<frames {
            seed = seed &* 1664525 &+ 1013904223
            let v = (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.8
            input[f, 0] = v
            input[f, 1] = v
        }
        let processor = EQProcessor()
        processor.update(chain: chain, sampleRate: 48000)
        for _ in 0..<3 {
            processor.process(input: UnsafePointer(input.list.unsafePointer), output: output.list.unsafeMutablePointer)
        }
        #expect((0..<frames).allSatisfy { output[$0, 0] == output[$0, 1] })
    }

    /// A headset's aggregate delivers [mic (1 ch), tap (2 ch)]; only the tap must reach the output.
    @Test func skipsDeviceInputsBeforeTheTap() {
        let frames = 512
        let mic = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        mic.initialize(repeating: 0.7, count: frames)
        let tap = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        for f in 0..<frames { tap[2 * f] = 0.1; tap[2 * f + 1] = 0.2 }
        defer { mic.deallocate(); tap.deallocate() }

        let inputs = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(inputs.unsafeMutablePointer) }
        inputs[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: mic)
        inputs[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(frames * 8), mData: tap)
        let output = TestBuffer(frames: frames, channels: 2, interleaved: true)

        let processor = EQProcessor()
        processor.inputBufferOffset = 1
        processor.update(chain: EQChain(), sampleRate: 48000)
        processor.process(input: UnsafePointer(inputs.unsafePointer), output: output.list.unsafeMutablePointer)
        #expect(output[100, 0] == 0.1)
        #expect(output[100, 1] == 0.2)
    }

    @Test func balanceTurnsDownOnlyTheOppositeSide() {
        #expect(EQChain.balanceFactor(0, channel: 0) == 1 && EQChain.balanceFactor(0, channel: 1) == 1)
        #expect(EQChain.balanceFactor(0.25, channel: 0) == 0.75 && EQChain.balanceFactor(0.25, channel: 1) == 1)
        #expect(EQChain.balanceFactor(-1, channel: 1) == 0 && EQChain.balanceFactor(-1, channel: 0) == 1)
        #expect(EQChain.balanceFactor(5, channel: 0) == 0)          // clamped
        #expect(EQChain.balanceFactor(0.5, channel: 2) == 1)        // surround channels untouched

        let frames = 1024
        let input = TestBuffer(frames: frames, channels: 2, interleaved: false)
        let output = TestBuffer(frames: frames, channels: 2, interleaved: true)
        for f in 0..<frames { input[f, 0] = 0.4; input[f, 1] = 0.4 }
        let processor = EQProcessor()
        processor.update(chain: EQChain(balance: -0.5), sampleRate: 48000)
        processor.process(input: UnsafePointer(input.list.unsafePointer), output: output.list.unsafeMutablePointer)
        #expect(output[10, 0] == 0.4)
        #expect(output[10, 1] == 0.2)
    }

    @Test func olderDeviceMemoryDecodesWithCentredBalance() throws {
        let json = #"{"name":"AirPods","kind":"bluetooth","profileID":"6F9619FF-8B86-D011-B42D-00C04FC964FF","correctionEnabled":false,"lastUsed":0}"#
        let memory = try JSONDecoder().decode(DeviceMemory.self, from: Data(json.utf8))
        #expect(memory.balance == 0 && !memory.suggestionDismissed)
    }
}
