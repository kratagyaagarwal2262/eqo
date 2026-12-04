import Foundation
import Testing
@testable import EQCore

private func makeSampleCorrection(filterCount: Int = 10, name: String = "Sony WH-1000XM4") -> HeadphoneCorrection {
    let filters = (0..<filterCount).map { i in
        ParametricFilter(
            type: i == 0 ? .lowShelf : (i == filterCount - 1 ? .highShelf : .peaking),
            frequency: Double(60 + i * 250),
            gain: Double(i % 5) - 2.0,
            q: 1.4
        )
    }
    return HeadphoneCorrection(name: name, source: "oratory1990", preamp: -4.2, filters: filters)
}

@Suite struct ProfileShareTests {
    @Test func eqoFileRoundTripWithAndWithoutCorrection() throws {
        let settings = EQSettings(preamp: -3.5, bass: 2.0, treble: 1.5, bands: [3, 2, 1, 0, -1, -1, 0, 1, 2, 3])
        let correction = makeSampleCorrection(filterCount: 10)

        let withCorrection = SharedProfile(
            name: "Warm Sony",
            headphone: "Sony WH-1000XM4",
            settings: settings,
            correction: correction,
            correctionEnabled: true,
            note: "Great for late-night listening"
        )
        let encodedWith = try withCorrection.encodeFileData()
        let decodedWith = try SharedProfile.decodeFileData(encodedWith)
        #expect(decodedWith == withCorrection)
        #expect(decodedWith.previewChain.correction == correction)

        let withDisabledCorrection = SharedProfile(
            name: "Raw Curve",
            headphone: "Sony WH-1000XM4",
            settings: settings,
            correction: correction,
            correctionEnabled: false,
            note: "Correction included but off"
        )
        let decodedDisabled = try SharedProfile.decodeFileData(try withDisabledCorrection.encodeFileData())
        #expect(decodedDisabled == withDisabledCorrection)
        #expect(decodedDisabled.previewChain.correction == nil)

        let withoutCorrection = SharedProfile(
            name: "Clean",
            settings: settings,
            correction: nil,
            correctionEnabled: true,
            note: "   "
        )
        #expect(withoutCorrection.correctionEnabled == false)
        #expect(withoutCorrection.note == nil)
        let decodedWithout = try SharedProfile.decodeFileData(try withoutCorrection.encodeFileData())
        #expect(decodedWithout == withoutCorrection)
    }

    @Test func urlShareLinkRoundTripAndCompactness() throws {
        let correction = makeSampleCorrection(filterCount: 10)
        let shared = SharedProfile(
            name: "Harman XM4",
            headphone: "Sony WH-1000XM4",
            settings: EQSettings(preamp: -4, bass: 1.5, treble: -0.5, bands: [2, 1, 0, -1, 0, 1, 2, 1, 0, -1]),
            correction: correction,
            correctionEnabled: true,
            note: "Balanced"
        )

        let link = try shared.encodeShareLink()
        #expect(link.hasPrefix("eqo://profile/v1."))
        #expect(link.count < 600)

        let url = try shared.encodeURL()
        let decoded = try SharedProfile.decode(url: url)
        #expect(decoded == shared)

        // Also decode from query item fallback `eqo://profile?d=...`
        let payload = String(link.dropFirst("eqo://profile/".count))
        let queryURL = try #require(URL(string: "eqo://profile?d=\(payload)"))
        #expect(try SharedProfile.decode(url: queryURL) == shared)
    }

    @Test func fileURLDecodeRoundTrip() throws {
        let shared = SharedProfile(name: "Studio", settings: EQSettings(bass: 2))
        let data = try shared.encodeFileData()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-\(UUID().uuidString).eqo")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try data.write(to: tempURL)

        let decoded = try SharedProfile.decode(url: tempURL)
        #expect(decoded == shared)
    }

    @Test func parseHandlesAllSupportedTextForms() throws {
        let shared = SharedProfile(
            name: "Podcast",
            headphone: "Apple AirPods Pro",
            settings: EQSettings(preamp: -2, bands: [-3, -2, 0, 1, 3, 3, 2, 0, -1, -2]),
            correction: makeSampleCorrection(filterCount: 4, name: "Apple AirPods Pro"),
            correctionEnabled: true
        )

        let link = try shared.encodeShareLink()
        let payload = String(link.dropFirst("eqo://profile/".count))
        let prettyJSON = String(decoding: try shared.encodeFileData(), as: UTF8.self)
        let compactData = try JSONEncoder().encode(shared)
        let compactJSON = String(decoding: compactData, as: UTF8.self)

        #expect(try SharedProfile.parse(link) == shared)
        #expect(try SharedProfile.parse("Here is my EQ: \(link), enjoy!") == shared)
        #expect(try SharedProfile.parse("Check (\(link)).") == shared)
        #expect(try SharedProfile.parse(payload) == shared)
        #expect(try SharedProfile.parse("  \n\(prettyJSON)\n ") == shared)
        #expect(try SharedProfile.parse(compactJSON) == shared)
    }

    @Test func validationAndErrorCases() throws {
        #expect(throws: ProfileShareError.invalidFormat) {
            try SharedProfile.parse("")
        }
        #expect(throws: ProfileShareError.invalidFormat) {
            try SharedProfile.parse("not a valid share link at all")
        }
        #expect(throws: ProfileShareError.invalidFormat) {
            try SharedProfile.decode(url: URL(string: "https://example.com/v1.abc")!)
        }

        // Future version in JSON
        let futureJSON = Data(#"{"version":99,"name":"Future","settings":{"preamp":0,"bass":0,"treble":0,"bands":[0,0,0,0,0,0,0,0,0,0]},"correctionEnabled":false}"#.utf8)
        #expect(throws: ProfileShareError.unsupportedVersion(99)) {
            try SharedProfile.decodeFileData(futureJSON)
        }

        // Future version in share link
        #expect(throws: ProfileShareError.unsupportedVersion(99)) {
            try SharedProfile.parse("eqo://profile/v99.AAAA")
        }

        // Version 0 invalid
        let zeroVersionJSON = Data(#"{"version":0,"name":"Zero","settings":{"preamp":0,"bass":0,"treble":0,"bands":[0,0,0,0,0,0,0,0,0,0]},"correctionEnabled":false}"#.utf8)
        #expect(throws: ProfileShareError.invalidFormat) {
            try SharedProfile.decodeFileData(zeroVersionJSON)
        }

        // Oversized JSON payload (> 131_072 bytes)
        let oversized = Data(repeating: 0x20, count: 131_073)
        #expect(throws: ProfileShareError.payloadTooLarge) {
            try SharedProfile.decodeFileData(oversized)
        }

        // Invalid filter frequency <= 0 -> .corruptedData
        let badFilterJSON = Data(#"""
        {
          "version": 1,
          "name": "Bad Filter",
          "settings": {"preamp": 0, "bass": 0, "treble": 0, "bands": [0,0,0,0,0,0,0,0,0,0]},
          "correction": {"n": "Test", "s": "test", "p": -2, "f": [["PK", 0, 3, 1.4]]},
          "correctionEnabled": true
        }
        """#.utf8)
        #expect(throws: ProfileShareError.corruptedData) {
            try SharedProfile.decodeFileData(badFilterJSON)
        }

        // NaN decoded via nonConformingFloatDecodingStrategy -> .corruptedData
        let nanJSON = Data(#"{"version":1,"name":"NaN","settings":{"preamp":"NaN","bass":0,"treble":0,"bands":[0,0,0,0,0,0,0,0,0,0]},"correctionEnabled":false}"#.utf8)
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        #expect(throws: ProfileShareError.corruptedData) {
            try decoder.decode(SharedProfile.self, from: nanJSON)
        }

        // Out-of-range band gains clamped to -12...12, short bands padded to 10, correction filters capped to 16
        let clampingJSON = Data(#"""
        {
          "version": 1,
          "name": "   ",
          "headphone": "  HD 650  ",
          "note": "  ",
          "settings": {"preamp": 50, "bass": -30, "treble": 20, "bands": [25, -40, 3]},
          "correctionEnabled": false
        }
        """#.utf8)
        let clamped = try SharedProfile.decodeFileData(clampingJSON)
        #expect(clamped.name == "HD 650")
        #expect(clamped.headphone == "HD 650")
        #expect(clamped.note == nil)
        #expect(clamped.settings.preamp == 12)
        #expect(clamped.settings.bass == -12)
        #expect(clamped.settings.treble == 12)
        #expect(clamped.settings.bands == [12, -12, 3, 0, 0, 0, 0, 0, 0, 0])

        let oversizedCorrection = SharedProfile(
            name: "Many Filters",
            correction: makeSampleCorrection(filterCount: 20),
            correctionEnabled: true
        )
        #expect(oversizedCorrection.correction?.filters.count == EQChain.correctionSlots)
    }

    @Test func cleanHeadphoneNameStripsPossessives() {
        #expect(SharedProfile.cleanHeadphoneName("Alex’s AirPods Pro") == "AirPods Pro")
        #expect(SharedProfile.cleanHeadphoneName("Kratagya's WH-1000XM4") == "WH-1000XM4")
        #expect(SharedProfile.cleanHeadphoneName("Sony WH-1000XM4") == "Sony WH-1000XM4")
        #expect(SharedProfile.cleanHeadphoneName("  John'S   Studio3  ") == "Studio3")
    }

    @Test func suggestedFilenameFormatsAndSanitizes() {
        let normal = SharedProfile(name: "Warm Bass", headphone: "Sony WH-1000XM4")
        #expect(normal.suggestedFilename == "Warm Bass - Sony WH-1000XM4.eqo")

        let alreadyContains = SharedProfile(name: "Sony WH-1000XM4 Harman", headphone: "sony wh-1000xm4")
        #expect(alreadyContains.suggestedFilename == "Sony WH-1000XM4 Harman.eqo")

        let unsafe = SharedProfile(name: "Rock/Pop: Mix\\2026\nLive")
        #expect(unsafe.suggestedFilename == "Rock-Pop- Mix-2026 Live.eqo")
    }

    @Test func libraryMatchingDeviceUID() {
        let t0 = Date(timeIntervalSince1970: 1000)
        var library = Library()
        let defaultID = library.profiles[0].id

        library.devices["bt-sony"] = DeviceMemory(
            name: "Alex's WH-1000XM4",
            kind: .bluetooth,
            profileID: defaultID,
            lastUsed: t0
        )
        library.devices["wired-hd650"] = DeviceMemory(
            name: "External Headphones",
            kind: .builtIn,
            profileID: defaultID,
            correction: makeSampleCorrection(filterCount: 4, name: "Sennheiser HD 650"),
            correctionEnabled: true,
            lastUsed: t0.addingTimeInterval(10)
        )
        library.devices["speakers"] = DeviceMemory(
            name: "MacBook Pro Speakers",
            kind: .builtIn,
            profileID: defaultID,
            lastUsed: t0.addingTimeInterval(20)
        )

        #expect(library.matchingDeviceUID(forHeadphone: "Sony WH-1000XM4") == "bt-sony")
        #expect(library.matchingDeviceUID(forHeadphone: "Sennheiser HD 650") == "wired-hd650")
        #expect(library.matchingDeviceUID(forHeadphone: "Apple MacBook Pro Speakers") == nil)
        #expect(library.matchingDeviceUID(forHeadphone: "   ") == nil)
    }

    @Test func libraryImportTargetsAndPendingActivation() throws {
        let t0 = Date(timeIntervalSince1970: 1000)
        var library = Library()
        let defaultID = library.profiles[0].id
        let existingCorrection = makeSampleCorrection(filterCount: 3, name: "Old Correction")
        library.devices["bt-1"] = DeviceMemory(
            name: "Sony WH-1000XM4",
            kind: .bluetooth,
            profileID: defaultID,
            correction: existingCorrection,
            correctionEnabled: true,
            lastUsed: t0
        )

        // 1. .device(uid) with correction applies correction and marks suggestionDismissed
        let corr = makeSampleCorrection(filterCount: 6, name: "Sony WH-1000XM4")
        let sharedWithCorr = SharedProfile(
            name: "Default",
            headphone: "Sony WH-1000XM4",
            settings: EQSettings(bass: 3),
            correction: corr,
            correctionEnabled: true
        )
        let imported1 = library.importShared(sharedWithCorr, target: .device(uid: "bt-1"))
        #expect(imported1.name == "Default 2") // unique name
        #expect(library.devices["bt-1"]?.profileID == imported1.id)
        #expect(library.devices["bt-1"]?.correction == corr)
        #expect(library.devices["bt-1"]?.correctionEnabled == true)
        #expect(library.devices["bt-1"]?.suggestionDismissed == true)

        // 2. .device(uid) without correction disables existing correction without erasing it
        let sharedNoCorr = SharedProfile(name: "Pure EQ", settings: EQSettings(treble: 2), correction: nil)
        let imported2 = library.importShared(sharedNoCorr, customName: "Custom Pure", target: .device(uid: "bt-1"))
        #expect(imported2.name == "Custom Pure")
        #expect(library.devices["bt-1"]?.profileID == imported2.id)
        #expect(library.devices["bt-1"]?.correction == corr)
        #expect(library.devices["bt-1"]?.correctionEnabled == false)

        // 3. .whenHeadphoneConnects stores pending import; non-matching and builtIn don't consume; matching does
        let airpodsCorr = makeSampleCorrection(filterCount: 5, name: "Apple AirPods Pro")
        let sharedPending = SharedProfile(
            name: "AirPods Tune",
            headphone: "Apple AirPods Pro",
            settings: EQSettings(preamp: -2, bands: [2, 1, 0, 0, 0, 0, 0, 0, 1, 2]),
            correction: airpodsCorr,
            correctionEnabled: true
        )
        let pendingProfile = library.importShared(
            sharedPending,
            target: .whenHeadphoneConnects(headphone: "Apple AirPods Pro"),
            now: t0
        )
        #expect(library.pendingImports.count == 1)

        // Built-in speakers and unrelated USB headphones must NOT consume the pending import
        library.activate(deviceUID: "builtin", name: "MacBook Pro Speakers", kind: .builtIn, fallback: defaultID, now: t0.addingTimeInterval(5))
        library.activate(deviceUID: "usb-other", name: "Logitech G Pro X", kind: .usb, fallback: defaultID, now: t0.addingTimeInterval(6))
        #expect(library.pendingImports.count == 1)

        // Matching AirPods Pro connects and consumes the pending import
        let activatedID = library.activate(
            deviceUID: "bt-airpods",
            name: "Alex’s AirPods Pro",
            kind: .bluetooth,
            fallback: defaultID,
            now: t0.addingTimeInterval(10)
        )
        #expect(activatedID == pendingProfile.id)
        #expect(library.devices["bt-airpods"]?.profileID == pendingProfile.id)
        #expect(library.devices["bt-airpods"]?.correction == airpodsCorr)
        #expect(library.devices["bt-airpods"]?.correctionEnabled == true)
        #expect(library.devices["bt-airpods"]?.suggestionDismissed == true)
        #expect(library.pendingImports.isEmpty)

        // 4. .libraryOnly adds profile without changing devices or pendingImports
        let devicesBefore = library.devices
        let libOnly = library.importShared(sharedNoCorr, target: .libraryOnly)
        #expect(library.profile(libOnly.id) != nil)
        #expect(library.devices == devicesBefore)
        #expect(library.pendingImports.isEmpty)

        // 5. deleteProfile prunes pendingImports referencing that profile
        let toDelete = library.importShared(
            sharedPending,
            target: .whenHeadphoneConnects(headphone: "Sennheiser HD 650"),
            now: t0.addingTimeInterval(20)
        )
        #expect(library.pendingImports.count == 1)
        _ = library.deleteProfile(toDelete.id)
        #expect(library.pendingImports.isEmpty)

        // 6. Older Library JSON without pendingImports still decodes cleanly
        let legacyDecoded = try JSONDecoder().decode(Library.self, from: Data("{}".utf8))
        #expect(legacyDecoded.pendingImports.isEmpty)
        #expect(legacyDecoded.profiles.count == 1)
    }
}
