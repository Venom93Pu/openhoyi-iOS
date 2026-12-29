import Foundation
import Security
import Testing
@testable import HoyiData
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("HoyiData M1")
struct HoyiDataM1Tests {
    private func makeTempDir(prefix: String = "hoyi-data") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func listRelativeFiles(under root: URL) throws -> [String] {
        let fm = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        guard fm.fileExists(atPath: resolvedRoot.path) else { return [] }
        let prefix = resolvedRoot.path + "/"
        var files: [String] = []
        if let enumerator = fm.enumerator(at: resolvedRoot, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in enumerator {
                let isFile = try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                if isFile {
                    let path = url.resolvingSymlinksInPath().standardizedFileURL.path
                    if path.hasPrefix(prefix) {
                        files.append(String(path.dropFirst(prefix.count)))
                    }
                }
            }
        }
        return files.sorted()
    }

    @Test("sandboxLiveAndMockCompleteIsolation")
    func sandboxLiveAndMockCompleteIsolation() async throws {
        let base = try makeTempDir(prefix: "hoyi-sandbox")
        defer { try? FileManager.default.removeItem(at: base) }

        let liveSandbox = StorageSandbox(mode: .live, baseDirectory: base)
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try liveSandbox.prepareDirectories()
        try mockSandbox.prepareDirectories()

        #expect(liveSandbox.rootDirectory.lastPathComponent == "live")
        #expect(mockSandbox.rootDirectory.lastPathComponent == "mock-sandbox")
        #expect(!liveSandbox.contains(mockSandbox.rootDirectory))
        #expect(!mockSandbox.contains(liveSandbox.rootDirectory))
        #expect(try listRelativeFiles(under: liveSandbox.rootDirectory).isEmpty)

        // Write shots, samples, preferences, and credentials inside the .mock sandbox.
        let mockHistory = try ShotHistoryStore(sandbox: mockSandbox, nowMs: { 1_760_000_000_000 })
        let shotId = try await mockHistory.begin(curveId: "factory-v3-001", atMs: 1_760_000_000_000, slot: 7)
        try await mockHistory.transition(status: .running, atMs: 1_760_000_001_000)
        try await mockHistory.saveSamples(
            id: shotId,
            points: [
                ShotPoint(
                    elapsedMs: 100,
                    pressureTenthsBar: 90,
                    machineFlowTenthsMlPerSecond: 20,
                    waterTenthsMl: 5,
                    temperatureHundredthsC: 9250,
                    weightHundredthsGram: 120,
                    scaleFlowHundredths: 180,
                    brewing: true,
                    statusBits: 0x51
                ),
            ]
        )

        let mockPrefs = PreferencesStore(sandbox: mockSandbox)
        try await mockPrefs.writeAppearance(AppAppearance(dark: true, palette: .coffee, interfaceStyle: .classic))
        try await mockPrefs.writeFontSize(.large)
        try await mockPrefs.writeLanguage(.english)
        try await mockPrefs.writeNavigationVisibility(NavigationVisibility(showBeans: false, showScale: false))

        let mockVault = mockSandbox.makeCredentialVault()
        #expect(mockVault is InMemoryCredentialVault)
        try mockVault.write(Data("mock-secret-key".utf8), forKey: "ai_api_key")

        // Verify mock sandbox actually persisted files.
        let mockFiles = try listRelativeFiles(under: mockSandbox.rootDirectory)
        #expect(!mockFiles.isEmpty)

        // Review Focus #5: live/ must remain 100% untouched (0 files created or modified).
        let liveFiles = try listRelativeFiles(under: liveSandbox.rootDirectory)
        #expect(liveFiles.isEmpty, "Expected 0 files in live/, found: \(liveFiles)")
        let liveVault = InMemoryCredentialVault()
        #expect(try liveVault.read(key: "ai_api_key") == nil)
    }

    @Test("factoryCatalogLoadsAll100CurvesAndVerifiesWireProof")
    func factoryCatalogLoadsAll100CurvesAndVerifiesWireProof() throws {
        let catalog = try BundledFactoryCurveCatalog.loadBundled()
        #expect(catalog.curves.count == 100)
        for category in ["dark", "medium", "light", "super"] {
            #expect(catalog.curves(in: category).count == 25)
        }

        // Verify every curve across slots 1..5 & 7, both with and without scale.
        for curve in catalog.curves {
            for slot in [1, 2, 3, 4, 5, 7] {
                for scaleConnected in [false, true] {
                    let profile = try catalog.validatedProfile(
                        for: curve.id,
                        scaleConnected: scaleConnected,
                        slot: slot
                    )
                    #expect(catalog.wireProof.validated(profile))
                }
            }
        }

        // Tampered raw TSV bytes must fail SHA-256 verification.
        let tampered = Data("# tampered\n".utf8)
        #expect(throws: BundledFactoryCurveCatalogError.self) {
            _ = try BundledFactoryCurveCatalog.load(
                curvesData: tampered,
                wireData: tampered,
                slotWireData: tampered,
                verifyChecksums: true
            )
        }
    }

    @Test("shotHistoryColdRestartDowngradesUnsettledToUnknown")
    func shotHistoryColdRestartDowngradesUnsettledToUnknown() async throws {
        let base = try makeTempDir(prefix: "hoyi-history")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let nowMs: Int64 = 1_760_000_000_000
        let first = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs })
        let runningShotId = try await first.begin(curveId: "factory-v3-001", atMs: nowMs, slot: 7)
        try await first.transition(status: .running, atMs: nowMs + 500)

        // Persist a 9-column v4 shot with beverage + temperature compensation sidecars.
        let pointsV4: [ShotPoint] = [
            ShotPoint(
                elapsedMs: 0,
                pressureTenthsBar: 20,
                machineFlowTenthsMlPerSecond: 30,
                waterTenthsMl: 4,
                temperatureHundredthsC: 9200,
                weightHundredthsGram: 0,
                scaleFlowHundredths: 0,
                brewing: true,
                statusBits: 0x51,
                beverageHundredthsGram: 0,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: -15
            ),
            ShotPoint(
                elapsedMs: 500,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 18,
                waterTenthsMl: 12,
                temperatureHundredthsC: 9240,
                weightHundredthsGram: 350,
                scaleFlowHundredths: 160,
                brewing: true,
                statusBits: 0x51,
                beverageHundredthsGram: 320,
                beverageSource: .estimated,
                beverageSegmentId: 1,
                brewCompensationTenthsC: -15
            ),
        ]
        try await first.saveSamples(id: runningShotId, points: pointsV4)

        // Cold restart: reopening store must downgrade RUNNING to UNKNOWN with interrupted timing.
        let reopened = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs + 10_000 })
        let entries = await reopened.entries()
        #expect(entries.count == 1)
        #expect(entries[0].id == runningShotId)
        #expect(entries[0].status == .unknown)
        #expect(entries[0].reason == "进程中断")
        #expect(entries[0].machineTimingInterrupted == true)

        // Also test STOP_REQUESTED downgrade on cold restart.
        let stopShotId = try await reopened.begin(curveId: "manual", atMs: nowMs + 20_000, slot: 6)
        try await reopened.transition(status: .stopRequested, atMs: nowMs + 21_000)
        let reopenedAgain = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs + 30_000 })
        let afterStopRestart = await reopenedAgain.entries().first(where: { $0.id == stopShotId })
        #expect(afterStopRestart?.status == .unknown)
        #expect(afterStopRestart?.reason == "进程中断")
        #expect(afterStopRestart?.machineTimingInterrupted == true)

        // Verify v4 (9 cols) exact roundtrip including SHA-256 bound sidecars.
        let loadedV4 = try await reopenedAgain.loadSamples(id: runningShotId)
        #expect(loadedV4 == pointsV4)

        // Verify legacy v1 (6 cols), v2 (7 cols), and v3 (8 cols) TSV roundtrips.
        let samplesDir = sandbox.samplesDirectory
        try Data("# openhoyi-shot-points-v1\n100\t90\t20\t5\t9200\t150\n".utf8)
            .write(to: samplesDir.appendingPathComponent("samples-legacy-v1.tsv"))
        let loadedV1 = try await reopenedAgain.loadSamples(id: "legacy-v1")
        #expect(loadedV1.count == 1)
        #expect(loadedV1[0] == ShotPoint(
            elapsedMs: 100,
            pressureTenthsBar: 90,
            machineFlowTenthsMlPerSecond: 20,
            waterTenthsMl: 5,
            temperatureHundredthsC: 9200,
            weightHundredthsGram: 150
        ))

        try Data("# openhoyi-shot-points-v2\n200\t85\t18\t8\t9210\t200\t110\n".utf8)
            .write(to: samplesDir.appendingPathComponent("samples-legacy-v2.tsv"))
        let loadedV2 = try await reopenedAgain.loadSamples(id: "legacy-v2")
        #expect(loadedV2[0].scaleFlowHundredths == 110)
        #expect(loadedV2[0].brewing == nil)

        try Data("# openhoyi-shot-points-v3\n300\t80\t15\t10\t9220\t250\t95\ttrue\n".utf8)
            .write(to: samplesDir.appendingPathComponent("samples-legacy-v3.tsv"))
        let loadedV3 = try await reopenedAgain.loadSamples(id: "legacy-v3")
        #expect(loadedV3[0].brewing == true)
        #expect(loadedV3[0].statusBits == nil)

        // Tampering raw TSV breaks sidecar SHA-256 binding: sidecars ignored, raw points preserved.
        let rawV4URL = samplesDir.appendingPathComponent("samples-\(runningShotId).tsv")
        var tamperedRaw = try String(contentsOf: rawV4URL, encoding: .utf8)
        tamperedRaw = tamperedRaw.replacingOccurrences(of: "\t9240\t", with: "\t9241\t")
        try Data(tamperedRaw.utf8).write(to: rawV4URL)
        let afterTamper = try await reopenedAgain.loadSamples(id: runningShotId)
        #expect(afterTamper.count == 2)
        #expect(afterTamper[1].temperatureHundredthsC == 9241)
        #expect(afterTamper[1].beverageHundredthsGram == nil)
        #expect(afterTamper[0].brewCompensationTenthsC == nil)
    }

    @Test("shotHistoryEnforces500CapAnd30DayWindow")
    func shotHistoryEnforces500CapAnd30DayWindow() async throws {
        let base = try makeTempDir(prefix: "hoyi-history-cap")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let baseMs: Int64 = 1_760_000_000_000
        let store = try ShotHistoryStore(sandbox: sandbox, nowMs: { baseMs })

        // Insert 1 expired shot (31 days old) and 505 recent shots.
        _ = try await store.begin(curveId: "manual", atMs: baseMs - 31 * 24 * 60 * 60 * 1000, slot: 6)
        try await store.transition(status: .ended, atMs: baseMs - 31 * 24 * 60 * 60 * 1000 + 5_000)

        for i in 0..<505 {
            _ = try await store.begin(curveId: "manual", atMs: baseMs + Int64(i), slot: 6)
            try await store.transition(status: .ended, atMs: baseMs + Int64(i) + 1)
        }
        let entries = await store.entries()
        #expect(entries.count == ShotHistoryStore.maxEntries)
        #expect(entries.first?.startedAtMs == baseMs + 504)
        #expect(entries.last?.startedAtMs == baseMs + 5)
    }

    @Test("preferencesTypedJsonMatchesBackupCodec")
    func preferencesTypedJsonMatchesBackupCodec() async throws {
        let base = try makeTempDir(prefix: "hoyi-prefs")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let store = PreferencesStore(sandbox: sandbox)

        // All 6 Android AppBackupPreferencesCodec value types roundtrip identically.
        let sampleEntries: [String: PreferenceValue] = [
            "s": .string("hello"),
            "i": .int(42),
            "l": .long(9_007_199_254_740_993),
            "f": .float(1.25),
            "b": .bool(true),
            "set": .stringSet(["b", "a"]),
        ]
        try await store.writeEntries(sampleEntries, group: .presets)
        let decoded = try await store.readEntries(group: .presets)
        #expect(decoded == sampleEntries)

        // Inspect exact JSON schema.
        let rawPresetURL = sandbox.preferencesDirectory.appendingPathComponent("presets.json")
        let rawPresetObj = try JSONSerialization.jsonObject(with: Data(contentsOf: rawPresetURL)) as? [String: Any]
        let items = try #require(rawPresetObj?["entries"] as? [[String: Any]])
        let typesByKey = Dictionary(uniqueKeysWithValues: items.compactMap { row -> (String, String)? in
            guard let k = row["key"] as? String, let t = row["type"] as? String else { return nil }
            return (k, t)
        })
        #expect(typesByKey == [
            "b": "BOOLEAN",
            "f": "FLOAT",
            "i": "INT",
            "l": "LONG",
            "s": "STRING",
            "set": "STRING_SET",
        ])

        // Appearance: dark + all 4 palettes + studio/classic.
        for palette in AppThemePalette.allCases {
            for style in AppInterfaceStyle.allCases {
                let expected = AppAppearance(dark: true, palette: palette, interfaceStyle: style)
                try await store.writeAppearance(expected)
                #expect(try await store.readAppearance() == expected)
            }
        }

        // Font size: small/medium/large + unknown fallback to medium.
        for size in AppFontSize.allCases {
            try await store.writeFontSize(size)
            #expect(try await store.readFontSize() == size)
        }
        try await store.writeEntries(["size": .string("giant")], group: .appTypography)
        #expect(try await store.readFontSize() == .medium)

        // Language: zh-Hans/en + unknown fallback to zh-Hans.
        for lang in AppLanguage.allCases {
            try await store.writeLanguage(lang)
            #expect(try await store.readLanguage() == lang)
        }
        try await store.writeEntries(["tag": .string("fr")], group: .appLanguage)
        #expect(try await store.readLanguage() == .chinese)

        // Navigation visibility: only beans & scale hideable; core 4 always visible.
        let hidden = NavigationVisibility(showBeans: false, showScale: false)
        try await store.writeNavigationVisibility(hidden)
        let loadedNav = try await store.readNavigationVisibility()
        #expect(loadedNav == hidden)
        #expect(!loadedNav.isVisible(.beans))
        #expect(!loadedNav.isVisible(.scale))
        #expect(loadedNav.isVisible(.brew))
        #expect(loadedNav.isVisible(.curves))
        #expect(loadedNav.isVisible(.history))
        #expect(loadedNav.isVisible(.settings))

        // Reject invalid non-finite floats and duplicate keys.
        #expect(throws: PreferencesCodecError.self) {
            _ = try PreferencesCodec.encode(["bad": .float(.infinity)])
        }
        let duplicateJSON = Data(#"{"entries":[{"key":"a","type":"STRING","value":"1"},{"key":"a","type":"STRING","value":"2"}]}"#.utf8)
        #expect(throws: PreferencesCodecError.self) {
            _ = try PreferencesCodec.decode(duplicateJSON)
        }
    }

    @Test("credentialVaultInMemoryAndKeychainAttributes")
    func credentialVaultInMemoryAndKeychainAttributes() throws {
        let vault = InMemoryCredentialVault()
        #expect(try vault.read(key: "missing") == nil)
        try vault.write(Data("secret-1".utf8), forKey: "token")
        #expect(try vault.read(key: "token") == Data("secret-1".utf8))
        #expect(try vault.allKeys() == ["token"])
        try vault.delete(key: "token")
        #expect(try vault.read(key: "token") == nil)
        #expect(throws: CredentialVaultError.invalidKey) {
            try vault.write(Data("x".utf8), forKey: "")
        }

        // Verify Keychain queries strictly enforce ThisDeviceOnly + zero iCloud sync.
        let keychain = KeychainCredentialVault(service: "io.openhoyi.ipad.test")
        let addQuery = keychain.addQuery(forKey: "api_key", value: Data("v".utf8))
        #expect(addQuery[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect(addQuery[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(addQuery[kSecAttrService as String] as? String == "io.openhoyi.ipad.test")
        #expect(addQuery[kSecAttrAccount as String] as? String == "api_key")
    }

    @Test("trailingNewlineRejectedInPreferencesAndShotHistory")
    func trailingNewlineRejectedInPreferencesAndShotHistory() async throws {
        let base = try makeTempDir(prefix: "hoyi-newline-data")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let prefs = PreferencesStore(sandbox: sandbox)
        await #expect(throws: PreferencesCodecError.invalidGroupName("appearance\n")) {
            try await prefs.writeEntries(["dark": .bool(true)], group: "appearance\n")
        }

        let history = try ShotHistoryStore(sandbox: sandbox, nowMs: { 1_760_000_000_000 })
        await #expect(throws: ShotHistoryError.invalidCurveId("factory-v3-001\n")) {
            _ = try await history.begin(curveId: "factory-v3-001\n", atMs: 1_760_000_000_000, slot: 7)
        }
        await #expect(throws: ShotHistoryError.invalidShotId("shot-1\n")) {
            try await history.saveSamples(id: "shot-1\n", points: [])
        }
        await #expect(throws: ShotHistoryError.invalidShotId("shot-1\n")) {
            _ = try await history.loadSamples(id: "shot-1\n")
        }

        // Old file with trailing newline in filename must not match rawSampleFileRegex and must remain untouched.
        let badSampleURL = sandbox.samplesDirectory.appendingPathComponent("samples-abc.tsv\n")
        try Data("# openhoyi-shot-points-v1\n".utf8).write(to: badSampleURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)],
            ofItemAtPath: badSampleURL.path
        )
        await history.pruneSamples()
        #expect(FileManager.default.fileExists(atPath: badSampleURL.path))
    }

    @Test("shotHistorySaveSamplesThrowsOnSidecarRemoveAndWriteFailure")
    func shotHistorySaveSamplesThrowsOnSidecarRemoveAndWriteFailure() async throws {
        let base = try makeTempDir(prefix: "hoyi-sidecar-fail")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let points = [
            ShotPoint(
                elapsedMs: 100,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: 5,
                temperatureHundredthsC: 9250,
                weightHundredthsGram: 120,
                scaleFlowHundredths: 180,
                brewing: true,
                statusBits: 0x51,
                beverageHundredthsGram: 100,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: -10
            ),
        ]

        // Seed valid raw + beverage + compensation sidecars first.
        let seedStore = try ShotHistoryStore(sandbox: sandbox, nowMs: { 1_760_000_000_000 })
        try await seedStore.saveSamples(id: "shot-sidecar", points: points)

        // 1. Removing owned beverage sidecar fails -> must throw persistenceFailed.
        let failRemoveStore = try ShotHistoryStore(
            historyDirectory: sandbox.historyDirectory,
            samplesDirectory: sandbox.samplesDirectory,
            nowMs: { 1_760_000_000_000 },
            sampleHooks: ShotHistoryStore.SamplePersistenceHooks(
                writeAtomicDurable: { data, url in DurableFileStore.writeAtomicDurable(data: data, to: url) },
                removeDurable: { url in
                    if url.lastPathComponent.hasPrefix("beverage-samples-") { return false }
                    return DurableFileStore.removeDurable(at: url)
                }
            )
        )
        await #expect(throws: ShotHistoryError.persistenceFailed("failed to remove beverage-samples-shot-sidecar.tsv")) {
            try await failRemoveStore.saveSamples(id: "shot-sidecar", points: points)
        }

        // 2. Writing beverage sidecar fails -> must throw persistenceFailed.
        let failBevWriteStore = try ShotHistoryStore(
            historyDirectory: sandbox.historyDirectory,
            samplesDirectory: sandbox.samplesDirectory,
            nowMs: { 1_760_000_000_000 },
            sampleHooks: ShotHistoryStore.SamplePersistenceHooks(
                writeAtomicDurable: { data, url in
                    if url.lastPathComponent.hasPrefix("beverage-samples-") { return false }
                    return DurableFileStore.writeAtomicDurable(data: data, to: url)
                },
                removeDurable: { url in DurableFileStore.removeDurable(at: url) }
            )
        )
        await #expect(throws: ShotHistoryError.persistenceFailed("failed to persist beverage-samples-shot-sidecar.tsv")) {
            try await failBevWriteStore.saveSamples(id: "shot-sidecar", points: points)
        }

        // 3. Writing compensation sidecar fails -> must throw persistenceFailed.
        let failCompWriteStore = try ShotHistoryStore(
            historyDirectory: sandbox.historyDirectory,
            samplesDirectory: sandbox.samplesDirectory,
            nowMs: { 1_760_000_000_000 },
            sampleHooks: ShotHistoryStore.SamplePersistenceHooks(
                writeAtomicDurable: { data, url in
                    if url.lastPathComponent.hasPrefix("compensation-samples-") { return false }
                    return DurableFileStore.writeAtomicDurable(data: data, to: url)
                },
                removeDurable: { url in DurableFileStore.removeDurable(at: url) }
            )
        )
        await #expect(throws: ShotHistoryError.persistenceFailed("failed to persist compensation-samples-shot-sidecar.tsv")) {
            try await failCompWriteStore.saveSamples(id: "shot-sidecar", points: points)
        }
    }
}
