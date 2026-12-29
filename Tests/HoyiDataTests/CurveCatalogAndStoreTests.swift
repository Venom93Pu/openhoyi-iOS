import Foundation
import Testing
@testable import HoyiData
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("Curve Catalog, Codecs & M2 Foundation")
struct CurveCatalogAndStoreTests {
    private static let expectedBackupPreferences: [String] = [
        // 4 core
        "presets",
        "curves",
        "shot_history",
        "machine_lever_recipes",
        // 18 app
        "appearance",
        "app_language",
        "app_typography",
        "navigation_visibility",
        "page_background",
        "shortcut_start",
        "extraction_dock",
        "chart_display",
        "chart_series",
        "brew_feedback",
        "scale_tool",
        "shot_print_preferences",
        "shot_share_workbench",
        "curve_share_workbench",
        "label_printer_preferences",
        "ai_reasoning",
        "beanshelf_sync_prefs",
        "today_bean_menu",
    ]

    private func makeTempDir(prefix: String = "hoyi-m2-t1") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Review Focus #1: ModifiedUTF8 (Java DataOutputStream.writeUTF / readUTF)

    @Test("modifiedUTF8RoundtripsAsciiCjkNulAndSupplementaryEmoji")
    func modifiedUTF8RoundtripsAsciiCjkNulAndSupplementaryEmoji() throws {
        // Empty string
        let empty = try ModifiedUTF8.encode("")
        #expect(empty.isEmpty)
        #expect(try ModifiedUTF8.decode(empty) == "")

        // ASCII
        let ascii = "Hello, OpenHOYI 123!"
        let asciiBytes = try ModifiedUTF8.encode(ascii)
        #expect(asciiBytes == Data(ascii.utf8))
        #expect(try ModifiedUTF8.decode(asciiBytes) == ascii)

        // CJK (3-byte BMP)
        let cjk = "耶加雪菲·浅烘"
        let cjkBytes = try ModifiedUTF8.encode(cjk)
        #expect(cjkBytes == Data(cjk.utf8))
        #expect(try ModifiedUTF8.decode(cjkBytes) == cjk)

        // U+0000 must encode as [0xC0, 0x80]
        let nulBytes = try ModifiedUTF8.encode("\u{0000}")
        #expect(Array(nulBytes) == [0xC0, 0x80])
        #expect(try ModifiedUTF8.decode(nulBytes) == "\u{0000}")

        // Supplementary emoji U+1FAD8 ("🫘") must encode as 6-byte CESU-8 surrogate pair
        let beanEmoji = "\u{1FAD8}"
        let emojiBytes = try ModifiedUTF8.encode(beanEmoji)
        #expect(Array(emojiBytes) == [0xED, 0xA0, 0xBE, 0xED, 0xBB, 0x98])
        #expect(try ModifiedUTF8.decode(emojiBytes) == beanEmoji)

        // Mixed string roundtrip including NUL, CJK, ASCII, 2-byte Latin, and emoji
        let mixed = "A\u{0000}é耶加🫘Z"
        let mixedBytes = try ModifiedUTF8.encode(mixed)
        #expect(try ModifiedUTF8.decode(mixedBytes) == mixed)
    }

    @Test("modifiedUTF8RejectsMalformedTruncatedAndOversizedPayloads")
    func modifiedUTF8RejectsMalformedTruncatedAndOversizedPayloads() throws {
        // Truncated 2-byte and 3-byte sequences
        #expect(throws: ModifiedUTF8Error.self) {
            _ = try ModifiedUTF8.decode(Data([0xC0]))
        }
        #expect(throws: ModifiedUTF8Error.self) {
            _ = try ModifiedUTF8.decode(Data([0xED, 0xA0]))
        }
        // Raw 0x00 byte is invalid in Modified UTF-8
        #expect(throws: ModifiedUTF8Error.self) {
            _ = try ModifiedUTF8.decode(Data([0x00]))
        }
        // Standard 4-byte UTF-8 emoji sequence must be rejected (must be 6-byte CESU-8)
        #expect(throws: ModifiedUTF8Error.self) {
            _ = try ModifiedUTF8.decode(Data("\u{1FAD8}".utf8))
        }
        // Unpaired high surrogate (0xD83E)
        #expect(throws: ModifiedUTF8Error.self) {
            _ = try ModifiedUTF8.decode(Data([0xED, 0xA0, 0xBE]))
        }
        // Overlong 2-byte encoding of 'A' (0x41 -> 0xC1 0x81)
        #expect(throws: ModifiedUTF8Error.self) {
            _ = try ModifiedUTF8.decode(Data([0xC1, 0x81]))
        }
        // Boundary: 65535 bytes accepted, 65536 bytes rejected
        let exactLimit = String(repeating: "a", count: 65_535)
        let exactBytes = try ModifiedUTF8.encode(exactLimit)
        #expect(exactBytes.count == 65_535)
        #expect(try ModifiedUTF8.decode(exactBytes) == exactLimit)

        let overLimit = String(repeating: "a", count: 65_536)
        #expect(throws: ModifiedUTF8Error.payloadTooLong(65_536)) {
            _ = try ModifiedUTF8.encode(overLimit)
        }
        #expect(throws: ModifiedUTF8Error.payloadTooLong(65_536)) {
            _ = try ModifiedUTF8.decode(Data(repeating: 0x61, count: 65_536))
        }
        // CJK chars are 3 bytes each: 21845 * 3 = 65535 ok, 21846 * 3 = 65538 rejected
        #expect((try ModifiedUTF8.encode(String(repeating: "豆", count: 21_845))).count == 65_535)
        #expect(throws: ModifiedUTF8Error.payloadTooLong(65_538)) {
            _ = try ModifiedUTF8.encode(String(repeating: "豆", count: 21_846))
        }
    }

    // MARK: - Review Focus #1: CanonicalJSONChecksum (UTF-16 length & sort)

    @Test("canonicalJSONChecksumMatchesUpstreamUTF16Vectors")
    func canonicalJSONChecksumMatchesUpstreamUTF16Vectors() throws {
        let emoji = "\u{1FAD8}"
        let pua = "\u{E000}"

        // Proves UTF-16 length is 2 for "🫘" (not 1 grapheme or 4 UTF-8 bytes)
        #expect(try CanonicalJSONChecksum.canonical(emoji) == "s2:\(emoji)")
        #expect(try CanonicalJSONChecksum.canonical("\u{0000}") == "s1:\u{0000}")

        // Proves UTF-16 lexicographical key sort puts "🫘" (0xD83E...) BEFORE U+E000 (0xE000)
        let dict: [String: Any] = ["b": 1, "a": true, emoji: NSNull(), pua: 2]
        #expect(try CanonicalJSONChecksum.canonical(dict) == "{s1:ats1:bn1;s2:\(emoji)zs1:\(pua)n2;}")
        #expect(
            try CanonicalJSONChecksum.sha256Hex(dict)
                == "f90c20847117d616250e288203e7390250e4e8c5ca963e5c5f2f87283c6cdf6d"
        )

        let array: [Any] = [["name": "耶加雪菲 \(emoji)", "n": 42, "ok": false, "x": NSNull()]]
        #expect(try CanonicalJSONChecksum.canonical(array) == "[{s1:nn42;s4:names7:耶加雪菲 \(emoji)s2:okfs1:xz}]")
        #expect(
            try CanonicalJSONChecksum.sha256Hex(array)
                == "e61d268ab4f5a0fd58ec625faa95cf29f9fdb9d3e359fa9c2db8469600569b13"
        )

        // Also verify JSONSerialization roundtripped objects & boxed Optionals
        let optionalNil: String? = nil
        #expect(try CanonicalJSONChecksum.canonical(optionalNil as Any) == "z")
        let jsonData = try JSONSerialization.data(withJSONObject: array, options: [])
        let parsed = try JSONSerialization.jsonObject(with: jsonData, options: [])
        #expect(
            try CanonicalJSONChecksum.sha256Hex(parsed)
                == "e61d268ab4f5a0fd58ec625faa95cf29f9fdb9d3e359fa9c2db8469600569b13"
        )

        // Regression: Darwin __NSCFNumber from JSONSerialization must NOT bridge 0/1/1.0/-0.0 to Bool or truncate 1.0 to Int
        let mixedJSON = Data(#"{"b":1,"z":0,"t":true,"f":false,"d":1.0,"neg":-0.0}"#.utf8)
        let mixedParsed = try JSONSerialization.jsonObject(with: mixedJSON, options: [])
        #expect(
            try CanonicalJSONChecksum.canonical(mixedParsed)
                == "{s1:bn1;s1:dn1.0;s1:ffs3:negn-0.0;s1:tts1:zn0;}"
        )
        #expect(
            try CanonicalJSONChecksum.sha256Hex(mixedParsed)
                == "6c977e71356769999a30ff6b362f302cb5835e3e10864352fe9bf9e4d9888d5d"
        )
        // Explicit NSNumber & Decimal / NSDecimalNumber checks
        #expect(try CanonicalJSONChecksum.canonical(NSNumber(value: 0)) == "n0;")
        #expect(try CanonicalJSONChecksum.canonical(NSNumber(value: 1)) == "n1;")
        #expect(try CanonicalJSONChecksum.canonical(NSNumber(value: 1.0)) == "n1.0;")
        #expect(try CanonicalJSONChecksum.canonical(NSNumber(value: -0.0)) == "n-0.0;")
        #expect(try CanonicalJSONChecksum.canonical(NSNumber(value: true)) == "t")
        #expect(try CanonicalJSONChecksum.canonical(NSNumber(value: false)) == "f")
        #expect(try CanonicalJSONChecksum.canonical(NSDecimalNumber(string: "12.5")) == "n12.5;")
        #expect(try CanonicalJSONChecksum.canonical(Decimal(string: "3.25")!) == "n3.25;")
        #expect(throws: CanonicalJSONChecksumError.nonFiniteNumber) {
            _ = try CanonicalJSONChecksum.canonical(NSDecimalNumber.notANumber)
        }

        // Rejects non-finite float numbers
        #expect(throws: CanonicalJSONChecksumError.self) {
            _ = try CanonicalJSONChecksum.canonical(Double.nan)
        }
        #expect(throws: CanonicalJSONChecksumError.self) {
            _ = try CanonicalJSONChecksum.canonical(Double.infinity)
        }
    }

    // MARK: - CurveSequenceCatalog (10 Read-Only Presets)

    @Test("curveSequenceCatalogProvidesExactTenValidPresets")
    func curveSequenceCatalogProvidesExactTenValidPresets() throws {
        let presets = CurveSequenceCatalog.allPresets
        #expect(presets.count == 10)
        #expect(presets.filter { $0.mode == .autoPour }.count == 5)
        #expect(presets.filter { $0.mode == .customGroup }.count == 5)

        let expectedIds: [String] = [
            "seq-preset-light-five-pour",
            "seq-preset-hybrid-temp-drop",
            "seq-preset-kasuya-ten-pour",
            "seq-preset-dark-four-pour",
            "seq-preset-fast-three-pour",
            "seq-preset-xbloom-light-roast",
            "seq-preset-xbloom-medium-roast",
            "seq-preset-xbloom-dark-roast",
            "seq-preset-xbloom-omni-dripper",
            "seq-preset-xbloom-iced-brew",
        ]
        #expect(presets.map(\.id) == expectedIds)

        for preset in presets {
            #expect(preset.isPreset)
            #expect(!preset.isUserEditable)
            try preset.validate()
            let roundtripped = try CurveSequenceDocument.decode(preset.encode())
            #expect(roundtripped == preset)

            let runs = preset.buildRuns()
            #expect((2...20).contains(runs.count))
            for run in runs {
                #expect(run.parameters.slot == 7)
                #expect(CustomCurveStartPolicy.permits(run.parameters))
            }
        }

        // Deterministic UUIDv3 step curve IDs for xBloom presets
        let firstXBloom = try #require(CurveSequenceCatalog.find(id: "seq-preset-xbloom-light-roast"))
        let stepIds = try #require(firstXBloom.customGroup?.steps.map(\.curve.id))
        #expect(stepIds.count == 4)
        #expect(stepIds.first == "draft-37097f4c-ff7b-3b6f-adc8-f6d6159ab14e")
        #expect(stepIds.allSatisfy { $0.hasPrefix("draft-") })
        // Repeat lookup yields identical deterministic UUIDv3 IDs
        #expect(CurveSequenceCatalog.find(id: "seq-preset-xbloom-light-roast")?.customGroup?.steps.map(\.curve.id) == stepIds)
        // Step temperatures stay >= 80°C and span <= 5°C
        for preset in presets where preset.mode == .customGroup {
            let temps = preset.customGroup?.steps.map(\.curve.temperatureC) ?? []
            #expect(temps.allSatisfy { $0 >= 80 && $0 <= 105 })
            if let minT = temps.min(), let maxT = temps.max() {
                #expect(maxT - minT <= 5)
            }
        }

        // Preparation note resolves by preset ID and by matching autoPour config
        let kasuya = try #require(CurveSequenceCatalog.find(id: "seq-preset-kasuya-ten-pour"))
        #expect(CurveSequenceCatalog.preparationNote(for: kasuya) != nil)
        let clonedKasuya = CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "Copy",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: kasuya.autoPour
        )
        #expect(CurveSequenceCatalog.preparationNote(for: clonedKasuya) == CurveSequenceCatalog.preparationNote(for: kasuya))

        // Upstream SHA-256 fingerprint match for seq-preset-light-five-pour
        let lightFive = try #require(CurveSequenceCatalog.find(id: "seq-preset-light-five-pour"))
        #expect(
            try CurveSequenceDocument.fingerprint(lightFive)
                == "7fc57ed67786a94ddeadded4e3824f070a54291d5186e6640aee578d55874c61"
        )
    }

    // MARK: - CustomCurveAdapter / CustomPressureCurveAdapter / CustomCurveFingerprint

    @Test("customCurveAdaptersAndFingerprintMatchUpstreamFormula")
    func customCurveAdaptersAndFingerprintMatchUpstreamFormula() throws {
        let pressureCurve = CustomCurveDocument(
            id: "draft-11111111-1111-4111-8111-111111111111",
            name: "Original Pressure",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 300),
            ]
        )
        let renamedPressure = CustomCurveDocument(
            id: "draft-22222222-2222-4222-8222-222222222222",
            name: "Renamed Pressure 🫘",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 300),
            ]
        )
        let pressureFP = try CustomCurveFingerprint.of(pressureCurve)
        #expect(pressureFP == "6a23833694e64d7967601fd3a8ba171841236f079d1831f8a51aa8ad811cac72")
        #expect(try CustomCurveFingerprint.of(renamedPressure) == pressureFP)

        // CustomCurveAdapter delegates schema-1/2 pressure curves to CustomPressureCurveAdapter
        let pressureProfile = try #require(CustomCurveAdapter.profile(pressureCurve, scaleConnected: true, slot: 7))
        #expect(pressureProfile == CustomPressureCurveAdapter.profile(pressureCurve, scaleConnected: true, slot: 7))
        #expect(pressureProfile.targetHundredthsGram == 3600)
        #expect(pressureProfile.parameters.maximumWaterMl == max(45, (3600 + 24) / 25))
        #expect(CustomPressureStartPolicy.permits(pressureProfile.parameters))
        // CustomPressureCurveAdapter supports slots 1..5 and 7
        #expect(CustomPressureCurveAdapter.profile(pressureCurve, scaleConnected: false, slot: 3)?.parameters.slot == 3)
        #expect(CustomPressureCurveAdapter.profile(pressureCurve, scaleConnected: false, slot: 6) == nil)

        // Schema-3 flow curve fingerprint matches Kotlin enum name "FLOW"
        let flowCurve = CustomCurveDocument(
            id: "draft-33333333-3333-4333-8333-333333333333",
            name: "Flow Step",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .flow,
            stages: [
                CustomCurveDocument.Stage(target: 40, waterTenthsMl: 220),
                CustomCurveDocument.Stage(target: 40, waterTenthsMl: 230),
            ],
            totalWaterLimitMl: 45,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: true,
                preinfusionSeconds: 0,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: [
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                ]
            )
        )
        #expect(
            try CustomCurveFingerprint.of(flowCurve)
                == "3bc74ef464e4f304ac5c853b4d1342d13716863fed2e27b32ecc520ee2130353"
        )
        let flowProfile = try #require(CustomCurveAdapter.profile(flowCurve, scaleConnected: false, slot: 7))
        #expect(CustomCurveStartPolicy.permits(flowProfile.parameters))
        // Schema-3 curves only allow slot 7
        #expect(CustomCurveAdapter.profile(flowCurve, scaleConnected: false, slot: 2) == nil)

        // FLOW_RAW uses uppercase Kotlin enum name "FLOW_RAW"
        let flowRaw = CustomCurveDocument(
            id: "draft-44444444-4444-4444-8444-444444444444",
            name: "Raw",
            temperatureC: 90,
            targetHundredthsGram: 0,
            controlMode: .flowRaw,
            stages: [CustomCurveDocument.Stage(target: 180, waterTenthsMl: 200)]
        )
        #expect(
            try CustomCurveFingerprint.of(flowRaw)
                == "dfd83b401281a344e0168cb1aa31f3e096b06a0b5f5c22a41fbaf37ac02ef3ad"
        )
        #expect(CustomCurveAdapter.profile(flowRaw, scaleConnected: false, slot: 7) == nil)
    }

    // MARK: - StorageSandbox, 22 PreferenceGroup Cases & Migration Helper

    @Test("storageSandboxCreatesFilesAndBackgroundsStrictlyInsideModeRoot")
    func storageSandboxCreatesFilesAndBackgroundsStrictlyInsideModeRoot() throws {
        let base = try makeTempDir(prefix: "hoyi-sandbox-m2")
        defer { try? FileManager.default.removeItem(at: base) }

        let live = StorageSandbox(mode: .live, baseDirectory: base)
        let mock = StorageSandbox(mode: .mock, baseDirectory: base)
        try live.prepareDirectories()
        try mock.prepareDirectories()

        #expect(live.filesDirectory.lastPathComponent == "files")
        #expect(live.backgroundsDirectory.lastPathComponent == "page-backgrounds")
        #expect(live.contains(live.filesDirectory))
        #expect(live.contains(live.backgroundsDirectory))
        #expect(!mock.contains(live.filesDirectory))
        #expect(!mock.contains(live.backgroundsDirectory))

        #expect(mock.filesDirectory.lastPathComponent == "files")
        #expect(mock.backgroundsDirectory.lastPathComponent == "page-backgrounds")
        #expect(mock.contains(mock.filesDirectory))
        #expect(mock.contains(mock.backgroundsDirectory))

        let fm = FileManager.default
        for dir in [live.filesDirectory, live.backgroundsDirectory, mock.filesDirectory, mock.backgroundsDirectory] {
            var isDir: ObjCBool = false
            #expect(fm.fileExists(atPath: dir.path, isDirectory: &isDir))
            #expect(isDir.boolValue)
        }
    }

    @Test("preferenceGroupsMatchAll22UpstreamBackupGroupsAndMigrateLegacyCurveOneWay")
    func preferenceGroupsMatchAll22UpstreamBackupGroupsAndMigrateLegacyCurveOneWay() async throws {
        #expect(PreferenceGroup.allCases.count == 22)
        #expect(Set(PreferenceGroup.allCases.map(\.rawValue)) == Set(Self.expectedBackupPreferences))

        let base = try makeTempDir(prefix: "hoyi-prefs-m2")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let prefs = PreferencesStore(sandbox: sandbox)

        // Seed legacy presets.active_curve_id
        try await prefs.writeEntries(["active_curve_id": .string("factory-v3-012")], group: .presets)
        let migrated = try await prefs.migrateLegacyActiveCurveIfNeeded()
        #expect(migrated == "factory-v3-012")
        #expect(try await prefs.readEntries(group: .curves)["selected"] == .string("factory-v3-012"))
        #expect(try await prefs.readEntries(group: .presets)["active_curve_id"] == nil)

        // One-way: subsequent curves.selected stays untouched even if legacy key reappears
        try await prefs.writeEntries(["selected": .string("factory-v3-099")], group: .curves)
        try await prefs.writeEntries(["active_curve_id": .string("factory-v3-001")], group: .presets)
        #expect(try await prefs.migrateLegacyActiveCurveIfNeeded() == "factory-v3-099")
        #expect(try await prefs.readEntries(group: .curves)["selected"] == .string("factory-v3-099"))
    }

    // MARK: - ShotHistoryStore Widened Sample ID Regex & TSV Bridge

    @Test("shotHistoryStoreAcceptsAndroidSampleIdsAndBridgesBackupTSV")
    func shotHistoryStoreAcceptsAndroidSampleIdsAndBridgesBackupTSV() async throws {
        let base = try makeTempDir(prefix: "hoyi-history-m2")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let androidId = "shot_2026_12_29-" + String(repeating: "a", count: 64) // exactly 80 chars with '_'
        #expect(androidId.count == 80)
        let store = try ShotHistoryStore(
            sandbox: sandbox,
            nowMs: { 1_760_000_000_000 },
            idGenerator: { androidId }
        )
        let begun = try await store.begin(curveId: "factory-v3-001", atMs: 1_760_000_000_000, slot: 7)
        #expect(begun == androidId)
        try await store.transition(
            status: .ended,
            reason: "完成",
            atMs: 1_760_000_025_000,
            timing: ShotTimingEvidence(shotId: androidId, seconds: 25, sampleCoverageMs: 25_000, interrupted: false)
        )

        let points = [
            ShotPoint(
                elapsedMs: 100,
                pressureTenthsBar: 85,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: 4,
                temperatureHundredthsC: 9250,
                weightHundredthsGram: 50
            ),
        ]
        try await store.saveSamples(id: androidId, points: points)
        #expect(try await store.loadSamples(id: androidId) == points)

        // 81 chars must still be rejected
        let tooLong = String(repeating: "a", count: 81)
        await #expect(throws: ShotHistoryError.invalidShotId(tooLong)) {
            try await store.saveSamples(id: tooLong, points: points)
        }

        // Export & import TSV bridge into a fresh sandbox
        let exported = try await store.exportBackupTSV()
        #expect(!exported.entriesTSV.isEmpty)
        #expect(exported.timingEvidenceTSV != nil)

        let restoreBase = try makeTempDir(prefix: "hoyi-history-restore")
        defer { try? FileManager.default.removeItem(at: restoreBase) }
        let restoreSandbox = StorageSandbox(mode: .mock, baseDirectory: restoreBase)
        try restoreSandbox.prepareDirectories()
        let restoredStore = try ShotHistoryStore(sandbox: restoreSandbox, nowMs: { 1_760_000_030_000 })
        try await restoredStore.importBackupTSV(exported)
        let originalEntries = await store.entries()
        let restoredEntries = await restoredStore.entries()
        #expect(restoredEntries == originalEntries)
        #expect(try await restoredStore.exportBackupTSV() == exported)
    }

    @Test("shotHistoryImportBackupTSVRollsBackTimingAndEnforcesIdAndRecoveryInvariants")
    func shotHistoryImportBackupTSVRollsBackTimingAndEnforcesIdAndRecoveryInvariants() async throws {
        func b64url(_ s: String) -> String {
            Data(s.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        func makeRow(id: String, curveId: String = "factory-v3-001", startedAtMs: Int64 = 1_760_000_000_000, status: String = "ENDED", slot: Int = 7) -> String {
            [b64url(id), b64url(curveId), String(startedAtMs), status == "ENDED" ? String(startedAtMs + 25_000) : "", status == "ENDED" ? "25000" : "", status, b64url(""), "", String(slot), "false", "", "1", ""].joined(separator: "\t")
        }

        let base = try makeTempDir(prefix: "hoyi-history-rollback")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let target = try ShotHistoryStore(sandbox: sandbox, nowMs: { 1_760_000_050_000 }, idGenerator: { "orig-shot-1" })
        _ = try await target.begin(curveId: "factory-v3-001", atMs: 1_760_000_000_000, slot: 7)
        try await target.transition(
            status: .ended,
            reason: "完成",
            atMs: 1_760_000_025_000,
            timing: ShotTimingEvidence(shotId: "orig-shot-1", seconds: 25, sampleCoverageMs: 25_000, interrupted: false)
        )
        let originalSnapshot = try await target.exportBackupTSV()
        let originalEntries = await target.entries()
        #expect(originalSnapshot.timingEvidenceTSV != nil)

        // 1. Invalid shot ID in TSV rejected without altering disk or memory
        let invalidIdSnapshot = ShotHistoryStore.BackupTSVSnapshot(
            entriesTSV: makeRow(id: "../bad") + "\n",
            timingEvidenceTSV: nil
        )
        await #expect(throws: ShotHistoryError.invalidShotId("../bad")) {
            try await target.importBackupTSV(invalidIdSnapshot)
        }
        #expect(await target.entries() == originalEntries)
        #expect(try await target.exportBackupTSV() == originalSnapshot)

        // 2. Duplicate shot IDs rejected without altering disk or memory
        let dupSnapshot = ShotHistoryStore.BackupTSVSnapshot(
            entriesTSV: makeRow(id: "dup-shot") + "\n" + makeRow(id: "dup-shot", startedAtMs: 1_760_000_010_000) + "\n",
            timingEvidenceTSV: nil
        )
        await #expect(throws: ShotHistoryError.invalidSampleData("duplicate shot id: dup-shot")) {
            try await target.importBackupTSV(dupSnapshot)
        }
        #expect(await target.entries() == originalEntries)
        #expect(try await target.exportBackupTSV() == originalSnapshot)

        // 3. Failure writing entries_v1.tsv rolls back overwritten timing sidecar AND nil-removal sidecar
        let replacementSnapshot = ShotHistoryStore.BackupTSVSnapshot(
            entriesTSV: makeRow(id: "new-shot-2", startedAtMs: 1_760_000_030_000) + "\n",
            timingEvidenceTSV: nil
        )
        await #expect(throws: ShotHistoryError.persistenceFailed("failed to write shot history")) {
            try await target.importBackupTSV(
                replacementSnapshot,
                writeFile: { data, url in
                    if url.lastPathComponent == "entries_v1.tsv" { return false }
                    return DurableFileStore.writeAtomicDurable(data: data, to: url)
                },
                removeFile: { url in DurableFileStore.removeDurable(at: url) }
            )
        }
        #expect(await target.entries() == originalEntries)
        #expect(try await target.exportBackupTSV() == originalSnapshot)

        // 3b. Also test overwrite-then-rollback when incoming snapshot carries a new timing sidecar
        let srcBase = try makeTempDir(prefix: "hoyi-history-src")
        defer { try? FileManager.default.removeItem(at: srcBase) }
        let srcSandbox = StorageSandbox(mode: .mock, baseDirectory: srcBase)
        try srcSandbox.prepareDirectories()
        let src = try ShotHistoryStore(sandbox: srcSandbox, nowMs: { 1_760_000_060_000 }, idGenerator: { "new-shot-3" })
        _ = try await src.begin(curveId: "factory-v3-002", atMs: 1_760_000_030_000, slot: 7)
        try await src.transition(
            status: .ended,
            reason: "完成",
            atMs: 1_760_000_055_000,
            timing: ShotTimingEvidence(shotId: "new-shot-3", seconds: 25, sampleCoverageMs: 25_000, interrupted: false)
        )
        let incomingWithTiming = try await src.exportBackupTSV()
        await #expect(throws: ShotHistoryError.persistenceFailed("failed to write shot history")) {
            try await target.importBackupTSV(
                incomingWithTiming,
                writeFile: { data, url in
                    if url.lastPathComponent == "entries_v1.tsv" { return false }
                    return DurableFileStore.writeAtomicDurable(data: data, to: url)
                },
                removeFile: { url in DurableFileStore.removeDurable(at: url) }
            )
        }
        #expect(await target.entries() == originalEntries)
        #expect(try await target.exportBackupTSV() == originalSnapshot)

        // 4. Unsettled RUNNING shot in backup is downgraded to UNKNOWN with interrupted timing evidence on disk & memory
        let unsettledSnapshot = ShotHistoryStore.BackupTSVSnapshot(
            entriesTSV: makeRow(id: "unsettled-shot", startedAtMs: 1_760_000_040_000, status: "RUNNING") + "\n",
            timingEvidenceTSV: nil
        )
        try await target.importBackupTSV(unsettledSnapshot)
        let downgraded = await target.entries()
        #expect(downgraded.count == 1)
        #expect(downgraded[0].id == "unsettled-shot")
        #expect(downgraded[0].status == .unknown)
        #expect(downgraded[0].reason == "进程中断")
        #expect(downgraded[0].machineTimingInterrupted == true)
        let persistedAfterDowngrade = try await target.exportBackupTSV()
        #expect(persistedAfterDowngrade.timingEvidenceTSV != nil)
        #expect(persistedAfterDowngrade.entriesTSV.contains("\tUNKNOWN\t"))
    }
}
