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
        // 19 app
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
        "default_bean",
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

    @Test("preferenceGroupsMatchAll23UpstreamBackupGroupsAndMigrateLegacyCurveOneWay")
    func preferenceGroupsMatchAll23UpstreamBackupGroupsAndMigrateLegacyCurveOneWay() async throws {
        #expect(PreferenceGroup.allCases.count == 23)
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

    // MARK: - Task 2: CustomCurveStore, CurveSequenceStore, CurveUsageLedger, PresetSlots & CurveLibrary

    private func makePressureCurve(
        id: String = "draft-11111111-1111-4111-8111-111111111111",
        name: String = "日常意式",
        temperatureC: Int = 92,
        targetHundredthsGram: Int = 3600,
        firstTarget: Int = 30,
        secondTarget: Int = 90
    ) -> CustomCurveDocument {
        CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: temperatureC,
            targetHundredthsGram: targetHundredthsGram,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: firstTarget, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: secondTarget, waterTenthsMl: 300),
            ]
        )
    }

    private func makeUserSequence(
        id: String = "seq-11111111-1111-4111-8111-111111111111",
        name: String = "我的五段手冲",
        pours: Int = 5,
        laterTemperatureC: Int? = 90
    ) -> CurveSequenceDocument {
        CurveSequenceDocument(
            id: id,
            name: name,
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: .init(
                pours: pours,
                waterPerPourMl: 45,
                firstPourMl: 50,
                flowTenthsMlPerSecond: 40,
                cycleEverySeconds: 30,
                firstCycleSeconds: 35,
                startTemperatureC: 95,
                laterTemperatureC: laterTemperatureC,
                changeAtPour: 3,
                doseTenthsGram: 150
            )
        )
    }

    @Test("customCurveStoreDynamicVersionSoftDeleteUndoAndRebindSafety")
    func customCurveStoreDynamicVersionSoftDeleteUndoAndRebindSafety() async throws {
        let base = try makeTempDir(prefix: "hoyi-curve-store")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let fileURL = sandbox.filesDirectory.appendingPathComponent("custom_curves_v1.json")

        let clockBox = ClockBox(nowMs: 1_000)
        let store = try CustomCurveStore(sandbox: sandbox, clock: { clockBox.nowMs })
        let curveA = makePressureCurve(
            id: "draft-11111111-1111-4111-8111-111111111111",
            name: "耶加雪菲 🫘"
        )
        let curveB = makePressureCurve(
            id: "draft-22222222-2222-4222-8222-222222222222",
            name: "哥伦比亚",
            temperatureC: 94
        )

        let initialEpoch = await store.manualEditEpoch
        #expect(!initialEpoch.isEmpty)
        #expect(await store.revision == 0)

        try await store.save(curveA)
        try await store.save(curveB)
        #expect(await store.revision == 2)
        // Saving identical curve is a no-op
        try await store.save(curveA)
        #expect(await store.revision == 2)

        // storeVersion == 1 when archived & clearedBindings are empty
        let v1Root = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        )
        #expect((v1Root["storeVersion"] as? NSNumber)?.intValue == 1)
        #expect(v1Root["archived"] == nil)
        #expect(v1Root["clearedBindings"] == nil)
        let v1Docs = try #require(v1Root["documents"] as? [Any])
        #expect(try v1Root["checksum"] as? String == CanonicalJSONChecksum.sha256Hex(v1Docs))

        // Bind slots 2 and 3 to curveA using PresetSlots UUID suffix
        let slot2A = PresetSlots.bind(id: curveA.id)
        let slot3A = PresetSlots.bind(id: curveA.id)
        #expect(slot2A.hasPrefix("\(curveA.id)#"))
        #expect(slot2A != slot3A)

        // Soft delete curveA atomically upgrades storeVersion to 2
        let deletionA = try await store.delete(
            id: curveA.id,
            bindings: [2: slot2A, 3: slot3A]
        )
        let v2Root = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        )
        #expect((v2Root["storeVersion"] as? NSNumber)?.intValue == 2)
        let v2Docs = try #require(v2Root["documents"] as? [Any])
        let v2Archived = try #require(v2Root["archived"] as? [String: Any])
        let v2Cleared = try #require(v2Root["clearedBindings"] as? [String: Any])
        #expect(
            try v2Root["checksum"] as? String
                == CanonicalJSONChecksum.sha256Hex([v2Docs, v2Archived, v2Cleared])
        )

        // Deleted curve hidden from list/find but historicalName preserved
        #expect(await store.find(id: curveA.id) == nil)
        #expect(await store.list() == [curveB])
        #expect(await store.historicalName(id: curveA.id) == curveA.name)
        #expect(await store.presetBinding(slot: 2, stored: slot2A) == PresetSlots.empty)
        #expect(await store.presetBinding(slot: 3, stored: slot3A) == PresetSlots.empty)

        // Reopen from disk preserves v2 archive state and cleared bindings
        let reopened = try CustomCurveStore(sandbox: sandbox, clock: { clockBox.nowMs })
        #expect(await reopened.find(id: curveA.id) == nil)
        #expect(await reopened.historicalName(id: curveA.id) == curveA.name)
        #expect(await reopened.presetBinding(slot: 2, stored: slot2A) == PresetSlots.empty)

        // Rebind slot 2 to curveB (slot 3 stays bound to slot3A)
        let slot2B = PresetSlots.bind(id: curveB.id)
        #expect(await store.presetBinding(slot: 2, stored: slot2B) == slot2B)

        // Pending 6s monotonic undo window
        #expect(await store.pendingDeletionRemainingMs() == 6_000)
        clockBox.nowMs = 6_999
        #expect(await store.pendingDeletionRemainingMs() == 1)

        // Undo restores curveA and unaffected slot 3 while never overwriting rebound slot 2
        #expect(try await store.undoPending())
        #expect(await store.find(id: curveA.id) == curveA)
        #expect(await store.presetBinding(slot: 3, stored: slot3A) == slot3A)
        #expect(await store.presetBinding(slot: 2, stored: slot2B) == slot2B)

        // storeVersion returns to 1 once archived and clearedBindings are empty
        let restoredRoot = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        )
        #expect((restoredRoot["storeVersion"] as? NSNumber)?.intValue == 1)

        // Standalone PendingCurveDeletionState expires at exactly 6000ms monotonic
        let pending = PendingCurveDeletionState(clock: { clockBox.nowMs })
        pending.recordCurve(deletionA)
        #expect(pending.remainingMs() == 6_000)
        clockBox.nowMs += 6_000
        #expect(pending.remainingMs() == nil)
        #expect(pending.curve == nil)

        // If slot 2 was rebound to curveB and curveB was later deleted, undoing curveA must NOT clear curveB's slot 2 tombstone
        let delA2 = try await store.delete(id: curveA.id, bindings: [2: slot2A, 3: slot3A])
        let delB = try await store.delete(id: curveB.id, bindings: [2: slot2B])
        #expect(try await store.undo(delA2))
        #expect(await store.presetBinding(slot: 3, stored: slot3A) == slot3A)
        #expect(await store.presetBinding(slot: 2, stored: slot2B) == PresetSlots.empty)
        #expect(try await store.undo(delB))
        #expect(await store.presetBinding(slot: 2, stored: slot2B) == slot2B)
    }

    @Test("customCurveStoreReimportConflictAndCorruptionRetainsFile")
    func customCurveStoreReimportConflictAndCorruptionRetainsFile() async throws {
        let base = try makeTempDir(prefix: "hoyi-curve-import")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let fileURL = sandbox.filesDirectory.appendingPathComponent("custom_curves_v1.json")

        let store = try CustomCurveStore(sandbox: sandbox)
        let original = makePressureCurve()
        let slot1Raw = PresetSlots.bind(id: original.id)

        // First import -> saved; second identical import -> alreadyExists
        #expect(try await store.importDocument(original) == .init(status: .saved, document: original))
        #expect(try await store.importDocument(original) == .init(status: .alreadyExists, document: original))

        // Different content same ID -> conflict
        let modified = makePressureCurve(name: "改名版", temperatureC: 95)
        #expect(try await store.importDocument(modified) == .init(status: .conflict, document: original))
        #expect(await store.find(id: original.id) == original)

        // Delete then same-content re-import unarchives WITHOUT restoring clearedBindings
        let deletion = try await store.delete(id: original.id, bindings: [1: slot1Raw])
        #expect(try await store.importDocument(original) == .init(status: .saved, document: original))
        #expect(await store.find(id: original.id) == original)
        #expect(await store.presetBinding(slot: 1, stored: slot1Raw) == PresetSlots.empty)
        #expect(try await store.undo(deletion) == false)

        // storeVersion remains 2 because clearedBindings is non-empty
        let rootAfterReimport = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        )
        #expect((rootAfterReimport["storeVersion"] as? NSNumber)?.intValue == 2)

        // Corrupted JSON throws without overwriting or deleting original disk file
        let corruptPayload = Data("{corrupted-curve-json".utf8)
        try corruptPayload.write(to: fileURL)
        #expect(throws: CustomCurveStoreError.self) {
            _ = try CustomCurveStore(sandbox: sandbox)
        }
        #expect(try Data(contentsOf: fileURL) == corruptPayload)

        // Checksum mismatch also throws without overwriting or deleting original disk file
        let tampered = Data(#"{"storeVersion":1,"documents":[],"checksum":"0000000000000000000000000000000000000000000000000000000000000000"}"#.utf8)
        try tampered.write(to: fileURL)
        #expect(throws: CustomCurveStoreError.self) {
            _ = try CustomCurveStore(sandbox: sandbox)
        }
        #expect(try Data(contentsOf: fileURL) == tampered)
    }

    @Test("customCurveStoreManualEditEpochAndAiRevisionGuard")
    func customCurveStoreManualEditEpochAndAiRevisionGuard() async throws {
        let base = try makeTempDir(prefix: "hoyi-curve-guard")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let store = try CustomCurveStore(sandbox: sandbox)
        let doc = makePressureCurve()
        try await store.save(doc)
        let snap = try #require(await store.manualEditSnapshot(id: doc.id))
        #expect(snap.epoch == (await store.manualEditEpoch))

        // Reopened store has a fresh manualEditEpoch so old snapshot is stale
        let reopened = try CustomCurveStore(sandbox: sandbox)
        let edited = makePressureCurve(name: "编辑后")
        #expect(try await reopened.saveManualEdit(edited, expected: snap) == .stale)

        // In-use guard prevents save
        #expect(try await store.saveManualEdit(edited, expected: snap, permitted: { false }) == .inUse)
        #expect(try await store.saveManualEdit(edited, expected: snap, permitted: { true }) == .saved)

        // AI revision snapshot detects ABA change
        let aiSnap = await store.aiWriteSnapshot(id: doc.id)
        try await store.save(makePressureCurve(name: "中间变更"), expected: edited)
        try await store.save(edited)
        await #expect(throws: CustomCurveStoreError.self) {
            try await store.saveAiConfirmed(
                makePressureCurve(name: "AI 提案"),
                expected: edited,
                expectedRevision: aiSnap.revision
            )
        }
    }

    @Test("curveSequenceStoreRejectsPresetsClonesOnImportAndSupportsSoftDeleteUndo")
    func curveSequenceStoreRejectsPresetsClonesOnImportAndSupportsSoftDeleteUndo() async throws {
        let base = try makeTempDir(prefix: "hoyi-seq-store")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let fileURL = sandbox.filesDirectory.appendingPathComponent("curve_sequences_v1.json")

        let clockBox = ClockBox(nowMs: 10_000)
        let store = try CurveSequenceStore(sandbox: sandbox, clock: { clockBox.nowMs })
        let preset = try #require(CurveSequenceCatalog.find(id: "seq-preset-light-five-pour"))

        // Direct save of preset ID must be rejected
        await #expect(throws: CurveSequenceStoreError.self) {
            try await store.save(preset)
        }

        // importDocument clones preset to a fresh seq-<uuid>
        let imported = try await store.importDocument(preset)
        #expect(imported.status == .saved)
        #expect(CurveSequenceDocument.isUserId(imported.document.id))
        #expect(!imported.document.isPreset)
        #expect(imported.document.name == preset.name)

        // storeVersion is always 1 even with empty archived & clearedBindings
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        )
        #expect((root["storeVersion"] as? NSNumber)?.intValue == 1)
        #expect(root["archived"] is [String: Any])
        #expect(root["clearedBindings"] is [String: Any])

        // Soft delete + 6s undo
        let slot4Raw = PresetSlots.bind(id: imported.document.id)
        #expect(slot4Raw.hasPrefix("\(imported.document.id)#"))
        let deletion = try await store.delete(id: imported.document.id, bindings: [4: slot4Raw])
        #expect(await store.find(id: imported.document.id) == nil)
        #expect(await store.historicalName(id: imported.document.id) == preset.name)
        #expect(await store.presetBinding(slot: 4, stored: slot4Raw) == PresetSlots.empty)
        clockBox.nowMs += 5_999
        #expect(try await store.undoPending())
        #expect(await store.find(id: imported.document.id) == imported.document)
        #expect(await store.presetBinding(slot: 4, stored: slot4Raw) == slot4Raw)

        // Same-content re-import after delete unarchives without restoring clearedBindings
        let del2 = try await store.delete(id: imported.document.id, bindings: [4: slot4Raw])
        #expect(try await store.importDocument(imported.document).status == .saved)
        #expect(await store.presetBinding(slot: 4, stored: slot4Raw) == PresetSlots.empty)
        #expect(try await store.undo(del2) == false)
        _ = deletion

        // Disk file containing seq-preset-* in documents MUST be rejected without overwriting file
        let presetJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(preset.encode().utf8)) as? [String: Any]
        )
        let docsArray: [Any] = [presetJSON]
        let emptyMap: [String: Any] = [:]
        let badChecksum = try CanonicalJSONChecksum.sha256Hex([docsArray, emptyMap, emptyMap])
        let badStoreObj: [String: Any] = [
            "storeVersion": 1,
            "documents": docsArray,
            "archived": emptyMap,
            "clearedBindings": emptyMap,
            "checksum": badChecksum,
        ]
        let badData = try JSONSerialization.data(withJSONObject: badStoreObj, options: [])
        try badData.write(to: fileURL)
        #expect(throws: CurveSequenceStoreError.self) {
            _ = try CurveSequenceStore(sandbox: sandbox)
        }
        #expect(try Data(contentsOf: fileURL) == badData)
    }

    @Test("curveUsageLedgerRoundtripsBase64URLRowsAndRejectsConflictingFingerprint")
    func curveUsageLedgerRoundtripsBase64URLRowsAndRejectsConflictingFingerprint() async throws {
        let base = try makeTempDir(prefix: "hoyi-usage-ledger")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let fileURL = sandbox.filesDirectory.appendingPathComponent("curve_usage_v1.tsv")

        let ledger = try CurveUsageLedger(sandbox: sandbox)
        let curveId = "draft-11111111-1111-4111-8111-111111111111"
        let fp1 = String(repeating: "a", count: 64)
        let fp2 = String(repeating: "b", count: 64)

        #expect(try await ledger.record(shotId: "shot-001", curveId: curveId, startedAtMs: 1_000))
        #expect(try await ledger.record(shotId: "shot-001", curveId: curveId, startedAtMs: 1_000) == false)
        #expect(try await ledger.record(shotId: "shot-002", curveId: "factory-v3-005", startedAtMs: 2_000))
        await #expect(throws: CurveUsageLedgerError.self) {
            try await ledger.record(shotId: "shot-003", curveId: "manual", startedAtMs: 3_000)
        }
        await #expect(throws: CurveUsageLedgerError.self) {
            try await ledger.record(shotId: "shot-001", curveId: "factory-v3-005", startedAtMs: 1_000)
        }

        // Attach immutable fingerprint
        #expect(try await ledger.attachFingerprint(shotId: "shot-001", fingerprint: fp1))
        #expect(try await ledger.attachFingerprint(shotId: "shot-001", fingerprint: fp1) == false)
        await #expect(throws: CurveUsageLedgerError.self) {
            try await ledger.attachFingerprint(shotId: "shot-001", fingerprint: fp2)
        }
        // Factory curve cannot carry fingerprint
        await #expect(throws: CurveUsageLedgerError.self) {
            try await ledger.attachFingerprint(shotId: "shot-002", fingerprint: fp1)
        }

        // Verify wire header & Base64URL no-pad format
        let raw = try String(contentsOf: fileURL, encoding: .utf8)
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.first == "OPENHOYI_CURVE_USES_1")
        #expect(lines.count == 3)
        #expect(!raw.contains("="))

        // Reopen roundtrip
        let reopened = try CurveUsageLedger(sandbox: sandbox)
        let stats = await reopened.stats(curveId: curveId)
        #expect(stats == CurveUsageStats(count: 1, lastUsedAtMs: 1_000))
        #expect(await reopened.latest() == CurveUsage(shotId: "shot-002", curveId: "factory-v3-005", startedAtMs: 2_000))
        let rowWithFp = await reopened.allEntries().first { $0.shotId == "shot-001" }
        #expect(rowWithFp?.fingerprint == fp1)

        // Corruption leaves file untouched
        let corrupt = Data("BAD_HEADER\nfoo\tbar\t1\n".utf8)
        try corrupt.write(to: fileURL)
        #expect(throws: CurveUsageLedgerError.self) {
            _ = try CurveUsageLedger(sandbox: sandbox)
        }
        #expect(try Data(contentsOf: fileURL) == corrupt)
    }

    @Test("presetSlotsAndCurveLibraryUnifyCatalogMigrateLegacySelectionAndPermitSequenceParams")
    func presetSlotsAndCurveLibraryUnifyCatalogMigrateLegacySelectionAndPermitSequenceParams() async throws {
        let base = try makeTempDir(prefix: "hoyi-curve-library")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let bundled = try BundledFactoryCurveCatalog.loadBundled()
        let customStore = try CustomCurveStore(sandbox: sandbox)
        let seqStore = try CurveSequenceStore(sandbox: sandbox)
        let prefs = PreferencesStore(sandbox: sandbox)

        let custom = makePressureCurve()
        let userSeq = makeUserSequence()
        try await customStore.save(custom)
        try await seqStore.save(userSeq)

        // Seed legacy presets.active_curve_id before reading CurveLibrary.selectedCurveId()
        try await prefs.writeEntries(["active_curve_id": .string(custom.id)], group: .presets)

        let library = CurveLibrary(
            factoryCatalog: bundled,
            customCurveStore: customStore,
            sequenceStore: seqStore,
            preferencesStore: prefs,
            enableCustomPressureExecution: true
        )

        // One-way migration delegated to PreferencesStore.migrateLegacyActiveCurveIfNeeded()
        #expect(try await library.selectedCurveId() == custom.id)
        #expect(try await prefs.readEntries(group: .curves)["selected"] == .string(custom.id))
        #expect(try await prefs.readEntries(group: .presets)["active_curve_id"] == nil)

        // Unified items: 100 factory + 4 built-in advanced presets + 1 custom + 10 preset sequences + 1 user sequence = 116
        let allItems = await library.items()
        #expect(allItems.count == 116)
        #expect(await library.find(id: "factory-v3-001") != nil)
        #expect(await library.find(id: custom.id)?.customDocument == custom)
        #expect(await library.find(id: "seq-preset-light-five-pour")?.sequenceDocument != nil)
        #expect(await library.find(id: userSeq.id)?.sequenceDocument == userSeq)

        // PresetSlots binding & routing rules
        #expect(PresetSlots.bind(id: "factory-v3-005") == "factory-v3-005")
        #expect(PresetSlots.bind(id: "seq-preset-light-five-pour") == "seq-preset-light-five-pour")
        let customBound = PresetSlots.bind(id: custom.id)
        let seqBound = PresetSlots.bind(id: userSeq.id)
        #expect(customBound.hasPrefix("\(custom.id)#"))
        #expect(seqBound.hasPrefix("\(userSeq.id)#"))
        #expect(try PresetSlots.curveId(slot: 2, raw: "unknown-legacy") == "factory-v3-002")
        #expect(try PresetSlots.curveId(slot: 2, raw: "draft-00000000-0000-4000-8000-000000000099") == "draft-00000000-0000-4000-8000-000000000099")
        #expect(throws: PresetSlotError.invalidSlot(6)) {
            _ = try PresetSlots.curveId(slot: 6, raw: nil)
        }

        #expect(try await PresetSlots.route(slot: 1, stored: "factory-v3-001", library: library) == .ready(curveId: "factory-v3-001", wireSlot: 1, selectCurve: false))
        #expect(try await PresetSlots.route(slot: 2, stored: customBound, library: library) == .ready(curveId: custom.id, wireSlot: 7, selectCurve: true))
        #expect(try await PresetSlots.route(slot: 3, stored: seqBound, library: library) == .ready(curveId: userSeq.id, wireSlot: 7, selectCurve: true))
        #expect(try await PresetSlots.route(slot: 4, stored: "draft-00000000-0000-4000-8000-000000000099", library: library) == .missing)

        // Deleting custom curve clears slot routing through unified library presetBinding
        _ = try await customStore.delete(id: custom.id, bindings: [2: customBound])
        #expect(try await PresetSlots.route(slot: 2, stored: customBound, library: library) == .missing)

        // permitsSequenceParameters allows step-down temperature within [desired, initial + 2]
        let runs = userSeq.buildRuns()
        let cooledRun = try #require(runs.last)
        #expect(cooledRun.desiredTemperatureC == 90)
        var cooledParams = cooledRun.parameters
        #expect(await library.permitsSequenceParameters(userSeq, parameters: cooledParams))
        cooledParams.temperatureC = 97 // initial 95 + 2
        #expect(await library.permitsSequenceParameters(userSeq, parameters: cooledParams))
        cooledParams.temperatureC = 98 // above initial + 2
        #expect(await library.permitsSequenceParameters(userSeq, parameters: cooledParams) == false)
        cooledParams.temperatureC = 90
        cooledParams.slot = 1
        #expect(await library.permitsSequenceParameters(userSeq, parameters: cooledParams) == false)
        #expect(await library.permitsCustomStart(selectedId: userSeq.id, parameters: cooledRun.parameters))
    }

    @Test("sharedPendingCurveDeletionStateIsMutuallyExclusiveAcrossStores")
    func sharedPendingCurveDeletionStateIsMutuallyExclusiveAcrossStores() async throws {
        let base = try makeTempDir(prefix: "hoyi-shared-undo")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let clockBox = ClockBox(nowMs: 5_000)
        let sharedPending = PendingCurveDeletionState(clock: { clockBox.nowMs })
        let curveStore = try CustomCurveStore(sandbox: sandbox, pendingDeletionState: sharedPending)
        let seqStore = try CurveSequenceStore(sandbox: sandbox, pendingDeletionState: sharedPending)

        let curve = makePressureCurve()
        let sequence = makeUserSequence()
        try await curveStore.save(curve)
        try await seqStore.save(sequence)

        // 1. Delete curve -> curve slot active, sequence slot nil
        _ = try await curveStore.delete(id: curve.id, bindings: [:])
        #expect(sharedPending.curve?.document.id == curve.id)
        #expect(sharedPending.sequence == nil)
        #expect(await curveStore.pendingDeletionRemainingMs() == 6_000)
        #expect(await seqStore.pendingDeletionRemainingMs() == 6_000)

        // 2. Delete sequence -> replaces curve slot mutually exclusively; curveStore.undoPending() must return false
        clockBox.nowMs = 6_000
        _ = try await seqStore.delete(id: sequence.id, bindings: [:])
        #expect(sharedPending.curve == nil)
        #expect(sharedPending.sequence?.document.id == sequence.id)
        #expect(try await curveStore.undoPending() == false)
        #expect(await curveStore.find(id: curve.id) == nil)
        #expect(await seqStore.pendingDeletionRemainingMs() == 6_000)

        // 3. Re-importing the archived sequence clears the shared pending slot even for curveStore view
        #expect(try await seqStore.importDocument(sequence).status == .saved)
        #expect(sharedPending.curve == nil)
        #expect(sharedPending.sequence == nil)
        #expect(await seqStore.pendingDeletionRemainingMs() == nil)
        #expect(await curveStore.pendingDeletionRemainingMs() == nil)
        #expect(try await seqStore.undoPending() == false)

        // 3b. Re-importing an unrelated archived curve does NOT clear an active sequence deletion slot
        _ = try await seqStore.delete(id: sequence.id, bindings: [:])
        #expect(try await curveStore.importDocument(curve).status == .saved)
        #expect(sharedPending.sequence?.document.id == sequence.id)
        #expect(try await seqStore.undoPending())
        #expect(await seqStore.find(id: sequence.id) == sequence)

        // 4. Delete curve again, verify undoPending via curveStore restores curve and clears shared slot
        _ = try await curveStore.delete(id: curve.id, bindings: [:])
        clockBox.nowMs = 11_999
        #expect(try await curveStore.undoPending())
        #expect(await curveStore.find(id: curve.id) == curve)
        #expect(sharedPending.curve == nil)
        #expect(sharedPending.sequence == nil)

        // 5. Delete sequence again; deleting a curve clears sequence slot mutually exclusively
        _ = try await seqStore.delete(id: sequence.id, bindings: [:])
        _ = try await curveStore.delete(id: curve.id, bindings: [:])
        #expect(sharedPending.sequence == nil)
        #expect(sharedPending.curve?.document.id == curve.id)
        #expect(try await seqStore.undoPending() == false)
        #expect(await seqStore.find(id: sequence.id) == nil)

        // 6. Expiry via shared clock clears active deletion cleanly
        clockBox.nowMs += 6_000
        #expect(await curveStore.pendingDeletionRemainingMs() == nil)
        #expect(try await curveStore.undoPending() == false)
    }

    @Test("curveLibraryPermitsDraftStartUsesSingleConsistentSnapshot")
    func curveLibraryPermitsDraftStartUsesSingleConsistentSnapshot() async throws {
        let base = try makeTempDir(prefix: "hoyi-single-snapshot")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let bundled = try BundledFactoryCurveCatalog.loadBundled()
        let customStore = try CustomCurveStore(sandbox: sandbox)

        let sharedId = "draft-99999999-9999-4999-8999-999999999999"
        let pressureV1 = makePressureCurve(id: sharedId, name: "Pressure V1", temperatureC: 92, targetHundredthsGram: 3600)
        let flowV3 = CustomCurveDocument(
            id: sharedId,
            name: "Flow V3",
            temperatureC: 94,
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
        let pressureNoScale = try #require(CustomCurveAdapter.profile(pressureV1, scaleConnected: false, slot: 7)).parameters
        let pressureWithScale = try #require(CustomCurveAdapter.profile(pressureV1, scaleConnected: true, slot: 7)).parameters
        let flowParams = try #require(CustomCurveAdapter.profile(flowV3, scaleConnected: false, slot: 7)).parameters

        let disabledLib = CurveLibrary(
            factoryCatalog: bundled,
            customCurveStore: customStore,
            enableCustomPressureExecution: false
        )
        let enabledLib = CurveLibrary(
            factoryCatalog: bundled,
            customCurveStore: customStore,
            enableCustomPressureExecution: true
        )

        // Missing draft ID is rejected immediately
        #expect(await enabledLib.permitsCustomPressureStart(selectedId: sharedId, parameters: pressureNoScale) == false)
        #expect(await enabledLib.permitsCustomStart(selectedId: sharedId, parameters: pressureNoScale) == false)

        // Feature flag disabled rejects draft starts even when document exists
        try await customStore.save(pressureV1)
        #expect(await disabledLib.permitsCustomPressureStart(selectedId: sharedId, parameters: pressureNoScale) == false)
        #expect(await disabledLib.permitsCustomStart(selectedId: sharedId, parameters: pressureNoScale) == false)

        // Enabled pressure curve permits both scaleConnected = false and true
        #expect(await enabledLib.permitsCustomPressureStart(selectedId: sharedId, parameters: pressureNoScale))
        #expect(await enabledLib.permitsCustomPressureStart(selectedId: sharedId, parameters: pressureWithScale))
        #expect(await enabledLib.permitsCustomStart(selectedId: sharedId, parameters: pressureNoScale))
        #expect(await enabledLib.permitsCustomPressureStart(selectedId: sharedId, parameters: flowParams) == false)

        // Schema-3 flow curve is rejected by permitsCustomPressureStart, permitted by permitsCustomStart
        try await customStore.save(flowV3)
        #expect(await enabledLib.permitsCustomPressureStart(selectedId: sharedId, parameters: flowParams) == false)
        #expect(await enabledLib.permitsCustomStart(selectedId: sharedId, parameters: flowParams))
        #expect(await enabledLib.permitsCustomStart(selectedId: sharedId, parameters: pressureNoScale) == false)

        // Concurrent schema-1 <-> schema-3 swaps must never let permitsCustomPressureStart allow flowV3 params
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for index in 0..<20 {
                    try await customStore.save(index.isMultiple(of: 2) ? pressureV1 : flowV3)
                }
            }
            group.addTask {
                for _ in 0..<40 {
                    #expect(await enabledLib.permitsCustomPressureStart(selectedId: sharedId, parameters: flowParams) == false)
                }
            }
            try await group.waitForAll()
        }
    }
}

private final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64

    init(nowMs: Int64) {
        self.value = nowMs
    }

    var nowMs: Int64 {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }
}
