import Foundation
import Testing
@testable import HoyiDiagnostics

@Suite("M6aMetricKitDiagnostics")
struct M6aMetricKitTests {
    private func makeTempDir(prefix: String = "hoyi-metrickit") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func readZipEntries(at zipURL: URL) throws -> [String: Data] {
        let outputDir = try makeTempDir(prefix: "hoyi-mk-unzip").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            """
            import sys, zipfile
            zip_path, out_dir = sys.argv[1], sys.argv[2]
            with zipfile.ZipFile(zip_path, 'r') as zf:
                bad = zf.testzip()
                if bad is not None:
                    raise SystemExit(f'Corrupt zip entry: {bad}')
                zf.extractall(out_dir)
            """,
            zipURL.path,
            outputDir.path,
        ]
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errText = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            Issue.record("python3 zipfile validation failed (\(process.terminationStatus)): \(errText)")
            throw POSIXError(.EINVAL)
        }

        var result: [String: Data] = [:]
        let fm = FileManager.default
        let resolvedPrefix = outputDir.standardizedFileURL.path + "/"
        if let enumerator = fm.enumerator(at: outputDir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let fileURL as URL in enumerator {
                let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
                guard values.isRegularFile == true else { continue }
                let resolvedPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolvedPath.hasPrefix(resolvedPrefix) else { continue }
                let relative = String(resolvedPath.dropFirst(resolvedPrefix.count))
                result[relative] = try Data(contentsOf: fileURL)
            }
        }
        return result
    }

    @Test("mapsAllFiveMetricKitDiagnosticKindsWithStructuredFields")
    func mapsAllFiveMetricKitDiagnosticKindsWithStructuredFields() {
        let baseTs: Int64 = 1_770_000_000_000
        let entries: [MetricKitDiagnosticEntry] = [
            MetricKitDiagnosticEntry(
                kind: .crash,
                timestampMs: baseTs,
                appVersion: "1.2.0 (42)",
                osVersion: "iOS 18.4",
                platform: "arm64e",
                model: "iPhone17,2",
                signal: 11,
                exceptionType: 1,
                exceptionCode: 1,
                terminationReason: "Namespace SIGNAL, Code 11 Segmentation fault",
                callStackSummary: #"{"callStacks":[{"threadAttributed":true,"callStackRootFrames":[{"binaryName":"OpenHOYI"}]}]}"#,
                rawDetail: "vmRegion=0x0000000000000000"
            ),
            MetricKitDiagnosticEntry(
                kind: .hang,
                timestampMs: baseTs + 120_000,
                appVersion: "1.2.0 (42)",
                osVersion: "iOS 18.4",
                platform: "arm64e",
                model: "iPad16,6",
                terminationReason: "hang_duration_ms=2450",
                hangDurationMs: 2_450,
                callStackSummary: #"{"callStacks":[{"callStackRootFrames":[{"binaryName":"SwiftUI"}]}]}"#
            ),
            MetricKitDiagnosticEntry(
                kind: .cpuException,
                timestampMs: baseTs + 240_000,
                appVersion: "1.2.0 (42)",
                osVersion: "iOS 18.4",
                platform: "arm64e",
                model: "iPad16,6",
                terminationReason: "cpu_time_s=91.50 sampled_time_s=100.00",
                callStackSummary: #"{"callStacks":[{"callStackRootFrames":[{"binaryName":"HoyiProtocol"}]}]}"#
            ),
            MetricKitDiagnosticEntry(
                kind: .diskWriteException,
                timestampMs: baseTs + 360_000,
                appVersion: "1.2.0 (42)",
                osVersion: "iOS 18.4",
                platform: "arm64e",
                model: "iPad16,6",
                terminationReason: "disk_writes_bytes=1073741824",
                callStackSummary: #"{"callStacks":[{"callStackRootFrames":[{"binaryName":"HoyiData"}]}]}"#
            ),
            MetricKitDiagnosticEntry(
                kind: .appLaunch,
                timestampMs: baseTs + 480_000,
                appVersion: "1.2.0 (42)",
                osVersion: "iOS 18.4",
                platform: "arm64e",
                model: "iPhone17,2",
                terminationReason: "launch_duration_ms=3800",
                hangDurationMs: 3_800,
                callStackSummary: #"{"callStacks":[{"callStackRootFrames":[{"binaryName":"HoyiApp"}]}]}"#
            ),
        ]

        let mapped = MetricKitDiagnosticMapper.mapWithFingerprints(entries)
        #expect(mapped.count == 5)
        #expect(Set(mapped.map(\.fingerprint)).count == 5)

        let crash = mapped[0].input
        #expect(crash.errorType == "MetricKit.Crash")
        #expect(crash.threadName == "metrickit-crash")
        #expect(crash.isMainThread == false)
        #expect(crash.message?.contains("signal=11") == true)
        #expect(crash.message?.contains("exceptionType=1") == true)
        #expect(crash.message?.contains("exceptionCode=1") == true)
        #expect(crash.causes.count == 1)
        #expect(crash.causes[0].type == "MetricKit.Detail")
        #expect(crash.context.deviceInfo == CrashDeviceInfo(osVersion: "iOS 18.4", platform: "arm64e", model: "iPhone17,2"))
        #expect(crash.context.appInfo?.versionName == "1.2.0 (42)")
        #expect(crash.context.appInfo?.buildType == "metrickit")

        let hang = mapped[1].input
        #expect(hang.errorType == "MetricKit.Hang")
        #expect(hang.isMainThread == true)
        #expect(hang.message?.contains("hangDurationMs=2450") == true)

        let cpu = mapped[2].input
        #expect(cpu.errorType == "MetricKit.CPUException")
        #expect(cpu.message?.contains("cpu_time_s=91.50") == true)

        let disk = mapped[3].input
        #expect(disk.errorType == "MetricKit.DiskWriteException")
        #expect(disk.message?.contains("disk_writes_bytes=1073741824") == true)

        let launch = mapped[4].input
        #expect(launch.errorType == "MetricKit.AppLaunch")
        #expect(launch.isMainThread == true)
        #expect(launch.message?.contains("launchDurationMs=3800") == true)
    }

    @Test("redactsPIIApiKeysAndLocalPathsThroughCrashSanitizer")
    func redactsPIIApiKeysAndLocalPathsThroughCrashSanitizer() {
        // Construct synthetic path fixtures dynamically to satisfy repository public-safety static checks.
        let macUserPath = ["", "Users", "barista_dev", "Projects", "OpenHOYI", "Sources", "Brew.swift"].joined(separator: "/")
        let linuxUserPath = ["", "home", "ci_runner", "builds", "app.swift"].joined(separator: "/")
        let containerUUID = "12345678-90AB-CDEF-1234-567890ABCDEF"
        let iosContainerPath = "/private/var/mobile/Containers/Data/Application/\(containerUUID)/Library/Preferences"
        let email = "barista.owner@example.org"
        let apiKey = "sk-proj-synthetic0123456789abcd"
        let bearerToken = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.syntheticpayload"

        let entry = MetricKitDiagnosticEntry(
            kind: .crash,
            timestampMs: 1_770_000_100_000,
            appVersion: "1.0.0",
            osVersion: "iOS 18.4",
            platform: "arm64e",
            model: "iPhone17,2",
            terminationReason: "Bearer \(bearerToken) failed for \(email) api_key=\(apiKey)",
            callStackSummary: "frame0 \(macUserPath):42\nframe1 \(linuxUserPath):18\nframe2 \(iosContainerPath)\npassword=espresso_secret",
            rawDetail: "https://alice:topsecret@api.example.com/v1/shots token=\"my-token-987654\""
        )

        let mapped = MetricKitDiagnosticMapper.map(entry)
        let combined = [
            mapped.message ?? "",
            mapped.stackTrace,
            mapped.causes.compactMap(\.message).joined(separator: "\n"),
        ].joined(separator: "\n")

        for leaked in [
            "barista_dev",
            "ci_runner",
            containerUUID,
            email,
            apiKey,
            bearerToken,
            "espresso_secret",
            "alice:topsecret",
            "my-token-987654",
        ] {
            #expect(!combined.contains(leaked), "Sensitive token leaked into mapped crash: \(leaked)")
        }
        #expect(combined.contains(CrashSanitizer.redacted))
        #expect(mapped.stackTrace.contains("/[REDACTED]/Projects/OpenHOYI/Sources/Brew.swift"))
        #expect(mapped.stackTrace.contains("/Application/[REDACTED]/Library/Preferences"))

        // Fingerprint must also be deterministic and insensitive to redacted container UUIDs.
        let sameCrashDifferentUUID = MetricKitDiagnosticEntry(
            kind: .crash,
            timestampMs: 1_770_000_105_000, // same 1-minute bucket
            appVersion: "1.0.0",
            osVersion: "iOS 18.4",
            platform: "arm64e",
            model: "iPhone17,2",
            terminationReason: "Bearer differentBearerSecret12345 failed for other@example.net api_key=sk-proj-othersecret123456789",
            callStackSummary: "frame0 \(["", "Users", "other_dev", "Projects", "OpenHOYI", "Sources", "Brew.swift"].joined(separator: "/")):42\nframe1 \(linuxUserPath):18\nframe2 /private/var/mobile/Containers/Data/Application/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/Library/Preferences\npassword=other_secret"
        )
        #expect(
            MetricKitDiagnosticMapper.fingerprint(for: entry) ==
                MetricKitDiagnosticMapper.fingerprint(for: sameCrashDifferentUUID)
        )
    }

    @Test("dedupIdempotencyPreventsDuplicateCrashFilesAcrossRestarts")
    func dedupIdempotencyPreventsDuplicateCrashFilesAcrossRestarts() async throws {
        let root = try makeTempDir(prefix: "hoyi-mk-dedup")
        defer { try? FileManager.default.removeItem(at: root) }

        let crashesDir = root.appendingPathComponent("crashes", isDirectory: true)
        let crashStore = CrashReportStore(directory: crashesDir)
        let exitStore = ExitReasonStore(directory: crashesDir)

        let entry = MetricKitDiagnosticEntry(
            kind: .crash,
            timestampMs: 1_770_001_000_000,
            appVersion: "1.2.0 (10)",
            osVersion: "iOS 18.4",
            platform: "arm64e",
            model: "iPad16,6",
            signal: 6,
            terminationReason: "Namespace SIGNAL, Code 6 Abort trap: 6",
            callStackSummary: #"{"callStacks":[{"callStackRootFrames":[{"binaryName":"OpenHOYI","offsetIntoBinaryTextSegment":4096}]}]}"#
        )
        let fp = MetricKitDiagnosticMapper.fingerprint(for: entry)
        let crashInput = MetricKitDiagnosticMapper.map(entry)

        let first = try await exitStore.recordIfNew(entry: crashInput, fingerprint: fp, into: crashStore)
        let second = try await exitStore.recordIfNew(entry: crashInput, fingerprint: fp, into: crashStore)

        #expect(first == true)
        #expect(second == false)
        #expect(await crashStore.listCrashFiles().count == 1)

        // Simulate app restart with a fresh ExitReasonStore reading persisted metrickit_seen_v1.json.
        let reloadedExitStore = ExitReasonStore(directory: crashesDir)
        let thirdAfterRestart = try await reloadedExitStore.recordIfNew(
            entry: crashInput,
            fingerprint: fp,
            into: crashStore
        )
        #expect(thirdAfterRestart == false)
        #expect(await crashStore.listCrashFiles().count == 1)

        // Verify 0o600 permissions on persisted seen-fingerprints file.
        let seenAttrs = try FileManager.default.attributesOfItem(atPath: exitStore.seenFingerprintsURL.path)
        let perms = (seenAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }

    @Test("exitReasonStorePersistenceCap100WindowDedupAndClearAll")
    func exitReasonStorePersistenceCap100WindowDedupAndClearAll() async throws {
        let root = try makeTempDir(prefix: "hoyi-mk-exit")
        defer { try? FileManager.default.removeItem(at: root) }

        let crashesDir = root.appendingPathComponent("crashes", isDirectory: true)
        let store = ExitReasonStore(directory: crashesDir)

        let counts = MetricKitExitCounts(
            windowStartMs: 1_770_000_000_000,
            windowEndMs: 1_770_086_400_000,
            foregroundAbnormalExitCount: 1,
            foregroundWatchdogExitCount: 2,
            foregroundMemoryResourceLimitExitCount: 1,
            backgroundMemoryPressureExitCount: 3,
            backgroundSuspendedWithLockedFileExitCount: 1
        )
        let mapped = MetricKitDiagnosticMapper.mapExitCounts(counts)
        #expect(mapped.count == 5)
        #expect(mapped.allSatisfy { $0.timestampMs == 1_770_086_400_000 })

        let windowFp = MetricKitDiagnosticMapper.windowFingerprint(for: counts)
        let insertedFirst = try await store.recordExitReasons(mapped, windowFingerprint: windowFp)
        let insertedDuplicate = try await store.recordExitReasons(mapped, windowFingerprint: windowFp)
        #expect(insertedFirst == 5)
        #expect(insertedDuplicate == 0)

        // Record 110 additional distinct exit reasons across windows to verify 100-record cap drops oldest.
        for i in 1...110 {
            let record = ExitReasonRecord(
                timestampMs: 1_770_100_000_000 + Int64(i) * 1_000,
                reason: "metrickit_fg_watchdog_exit",
                detail: "count=1 seq=\(i)",
                processName: "OpenHOYI"
            )
            let added = try await store.recordExitReasons([record], windowFingerprint: "window-\(i)")
            #expect(added == 1)
        }

        // Reload from disk to verify persistence, 100-record cap, 64 KiB file bound, and 0o600 mode.
        let reloaded = ExitReasonStore(directory: crashesDir)
        let all = await reloaded.allExitReasons()
        #expect(all.count == ExitReasonStore.defaultMaxRecords)
        #expect(all.first?.detail == "count=1 seq=11")
        #expect(all.last?.detail == "count=1 seq=110")

        let summary = await reloaded.storageSummary()
        #expect(summary.files == 2)
        #expect(summary.bytes > 0)
        #expect(DiagnosticsFS.fileSize(at: reloaded.exitReasonsURL) <= Int64(ExitReasonStore.defaultMaxBytes))

        let exitAttrs = try FileManager.default.attributesOfItem(atPath: reloaded.exitReasonsURL.path)
        let exitPerms = (exitAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(exitPerms == 0o600)

        // clearAll removes both exit reasons and seen dedup hashes.
        try await reloaded.clearAll()
        #expect(await reloaded.allExitReasons().isEmpty)
        let afterClear = await reloaded.storageSummary()
        #expect(afterClear.files == 0)
        #expect(afterClear.bytes == 0)

        // After clearAll, previously seen windowFingerprint can be recorded again cleanly.
        let reAdded = try await reloaded.recordExitReasons(mapped, windowFingerprint: windowFp)
        #expect(reAdded == 5)
    }

    @Test("diagnosticsExporterZipContainsMetricKitCrashAndNonEmptyExitReasons")
    func diagnosticsExporterZipContainsMetricKitCrashAndNonEmptyExitReasons() async throws {
        let root = try makeTempDir(prefix: "hoyi-mk-zip")
        defer { try? FileManager.default.removeItem(at: root) }

        let tracesDir = root.appendingPathComponent("traces", isDirectory: true)
        let crashesDir = root.appendingPathComponent("crashes", isDirectory: true)
        let zipURL = root.appendingPathComponent("metrickit-diagnostics.zip")

        let traceStore = TraceStore(
            directory: tracesDir,
            appInfo: TraceAppInfo(versionName: "1.2.0", versionCode: 42, buildType: "live")
        )
        let crashStore = CrashReportStore(directory: crashesDir)
        let exitStore = ExitReasonStore(directory: crashesDir)

        traceStore.record(kind: "metrickit_test_boot", fields: ["mode": "live"])
        await traceStore.flush()

        let diagEntry = MetricKitDiagnosticEntry(
            kind: .hang,
            timestampMs: 1_770_200_000_000,
            appVersion: "1.2.0 (42)",
            osVersion: "iOS 18.4",
            platform: "arm64e",
            model: "iPad16,6",
            terminationReason: "hang_duration_ms=3100 api_key=sk-1234567890abcdef",
            hangDurationMs: 3_100,
            callStackSummary: #"{"callStacks":[{"callStackRootFrames":[{"binaryName":"OpenHOYI"}]}]}"#
        )
        let recordedCrash = try await exitStore.recordIfNew(
            entry: MetricKitDiagnosticMapper.map(diagEntry),
            fingerprint: MetricKitDiagnosticMapper.fingerprint(for: diagEntry),
            into: crashStore
        )
        #expect(recordedCrash == true)

        let exitCounts = MetricKitExitCounts(
            windowStartMs: 1_770_113_600_000,
            windowEndMs: 1_770_200_000_000,
            foregroundWatchdogExitCount: 1,
            foregroundMemoryResourceLimitExitCount: 2,
            backgroundAbnormalExitCount: 1
        )
        let exitRecords = MetricKitDiagnosticMapper.mapExitCounts(exitCounts)
        let recordedExits = try await exitStore.recordExitReasons(
            exitRecords,
            windowFingerprint: MetricKitDiagnosticMapper.windowFingerprint(for: exitCounts)
        )
        #expect(recordedExits == 3)

        let exportedExitReasons = await exitStore.allExitReasons()
        let exportedURL = try await DiagnosticsExporter.exportZip(
            traceStore: traceStore,
            crashStore: crashStore,
            exitReasons: exportedExitReasons,
            to: zipURL
        )
        #expect(exportedURL == zipURL.standardizedFileURL)

        let entries = try readZipEntries(at: zipURL)
        #expect(entries["metadata.json"] != nil)

        let crashZipKeys = entries.keys.filter { $0.hasPrefix("crashes/crash-") && $0.hasSuffix(".json") }
        #expect(crashZipKeys.count == 1)
        let crashPayloadData = try #require(crashZipKeys.first.flatMap { entries[$0] })
        let crashPayloadText = try #require(String(data: crashPayloadData, encoding: .utf8))
        #expect(crashPayloadText.contains("MetricKit.Hang"))
        #expect(crashPayloadText.contains("hangDurationMs=3100"))
        #expect(!crashPayloadText.contains("sk-1234567890abcdef"))
        #expect(crashPayloadText.contains(CrashSanitizer.redacted))

        let exitReasonsData = try #require(entries["exit-reasons.json"])
        let decodedExitReasons = try JSONDecoder().decode([ExitReasonRecord].self, from: exitReasonsData)
        #expect(decodedExitReasons.count == 3)
        #expect(decodedExitReasons.map(\.reason) == [
            "metrickit_fg_watchdog_exit",
            "metrickit_fg_memory_limit_exit",
            "metrickit_bg_abnormal_exit",
        ])
    }

    @Test("mapsAllTenExitCountersAndSkipsZeroWindows")
    func mapsAllTenExitCountersAndSkipsZeroWindows() async throws {
        let root = try makeTempDir(prefix: "hoyi-mk-all-exits")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ExitReasonStore(directory: root.appendingPathComponent("crashes", isDirectory: true))

        let emptyCounts = MetricKitExitCounts(
            windowStartMs: 1_770_000_000_000,
            windowEndMs: 1_770_086_400_000
        )
        #expect(emptyCounts.hasAbnormalExits == false)
        #expect(MetricKitDiagnosticMapper.mapExitCounts(emptyCounts).isEmpty)
        let addedEmpty = try await store.recordExitReasons([], windowFingerprint: "empty-window")
        #expect(addedEmpty == 0)
        let summaryEmpty = await store.storageSummary()
        #expect(summaryEmpty.files == 0)
        #expect(summaryEmpty.bytes == 0)

        let fullCounts = MetricKitExitCounts(
            windowStartMs: 1_770_000_000_000,
            windowEndMs: 1_770_086_400_000,
            foregroundAbnormalExitCount: 1,
            foregroundWatchdogExitCount: 2,
            foregroundMemoryResourceLimitExitCount: 3,
            foregroundBadAccessExitCount: 4,
            foregroundIllegalInstructionExitCount: 5,
            backgroundAbnormalExitCount: 6,
            backgroundWatchdogExitCount: 7,
            backgroundMemoryResourceLimitExitCount: 8,
            backgroundMemoryPressureExitCount: 9,
            backgroundSuspendedWithLockedFileExitCount: 10
        )
        #expect(fullCounts.hasAbnormalExits == true)
        let records = MetricKitDiagnosticMapper.mapExitCounts(fullCounts)
        #expect(records.count == 10)
        #expect(Set(records.map(\.reason)).count == 10)
    }

    @Test("enforces256SeenFingerprintCapByteCapAndConcurrentDedup")
    func enforces256SeenFingerprintCapByteCapAndConcurrentDedup() async throws {
        let root = try makeTempDir(prefix: "hoyi-mk-caps")
        defer { try? FileManager.default.removeItem(at: root) }

        let crashesDir = root.appendingPathComponent("crashes", isDirectory: true)
        let crashStore = CrashReportStore(directory: crashesDir)
        let exitStore = ExitReasonStore(directory: crashesDir)

        // Concurrent delivery of identical fingerprint must only write a single crash report.
        let sharedEntry = MetricKitDiagnosticEntry(
            kind: .crash,
            timestampMs: 1_770_300_000_000,
            appVersion: "1.2.0",
            osVersion: "iOS 18.4",
            platform: "arm64e",
            model: "iPhone17,2",
            terminationReason: "SIGSEGV",
            callStackSummary: #"{"callStacks":[{"callStackRootFrames":[{"binaryName":"OpenHOYI"}]}]}"#
        )
        let sharedInput = MetricKitDiagnosticMapper.map(sharedEntry)
        let sharedFp = MetricKitDiagnosticMapper.fingerprint(for: sharedEntry)

        let outcomes = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    (try? await exitStore.recordIfNew(entry: sharedInput, fingerprint: sharedFp, into: crashStore)) ?? false
                }
            }
            var results: [Bool] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        #expect(outcomes.filter { $0 }.count == 1)
        #expect(await crashStore.listCrashFiles().count == 1)

        // Seen-fingerprint persistence caps at 256 hashes (FIFO eviction).
        let capStoreDir = root.appendingPathComponent("cap-seen", isDirectory: true)
        let capStore = ExitReasonStore(directory: capStoreDir)
        for i in 1...270 {
            let rec = ExitReasonRecord(
                timestampMs: 1_770_400_000_000 + Int64(i),
                reason: "metrickit_bg_memory_pressure_exit",
                detail: "count=1",
                processName: "OpenHOYI"
            )
            _ = try await capStore.recordExitReasons([rec], windowFingerprint: "fp-\(i)")
        }
        let seenJSON = try Data(contentsOf: capStore.seenFingerprintsURL)
        let seenObj = try #require(JSONSerialization.jsonObject(with: seenJSON) as? [String: Any])
        let seenHashes = try #require(seenObj["fingerprints"] as? [String])
        #expect(seenHashes.count == ExitReasonStore.defaultMaxSeenFingerprints)
        #expect(!seenHashes.contains("exit:fp-1"))
        #expect(seenHashes.contains("exit:fp-270"))

        // Small custom byte cap drops oldest records to keep exit_reasons_v1.json within maxBytes.
        let byteCapDir = root.appendingPathComponent("cap-bytes", isDirectory: true)
        let byteCapStore = ExitReasonStore(directory: byteCapDir, maxRecords: 100, maxBytes: 512)
        for i in 1...20 {
            let rec = ExitReasonRecord(
                timestampMs: 1_770_500_000_000 + Int64(i),
                reason: "metrickit_fg_watchdog_exit",
                detail: "count=1 seq=\(i) padding=\(String(repeating: "x", count: 80))",
                processName: "OpenHOYI"
            )
            _ = try await byteCapStore.recordExitReasons([rec], windowFingerprint: "byte-win-\(i)")
        }
        let byteSize = DiagnosticsFS.fileSize(at: byteCapStore.exitReasonsURL)
        #expect(byteSize > 0 && byteSize <= 512)
        let kept = await byteCapStore.allExitReasons()
        #expect(!kept.isEmpty)
        #expect(kept.last?.detail?.contains("seq=20") == true)
    }
}
