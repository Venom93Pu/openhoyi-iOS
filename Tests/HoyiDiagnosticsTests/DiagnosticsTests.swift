import Foundation
import Testing
@testable import HoyiDiagnostics

@Suite("HoyiDiagnostics")
struct DiagnosticsTests {
    private func makeTempDir(prefix: String = "hoyi-diag") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func readZipEntries(at zipURL: URL) throws -> [String: Data] {
        // Use system python3 zipfile module to independently validate ZIP CRC32, headers, and DEFLATE decoding.
        let outputDir = try makeTempDir(prefix: "hoyi-unzip").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            """
            import sys, zipfile, os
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

    @Test("crashSanitizerRedactsAllSixSecretClasses")
    func crashSanitizerRedactsAllSixSecretClasses() {
        let samples: [(input: String, forbidden: [String], mustContain: [String])] = [
            // 1. Authorization & Proxy-Authorization headers
            (
                "Authorization: Bearer abcdef1234567890\nProxy-Authorization=Basic ZHVtbXk6cGFzcw==",
                ["abcdef1234567890", "ZHVtbXk6cGFzcw=="],
                ["Authorization: [REDACTED]", "Proxy-Authorization=[REDACTED]"]
            ),
            // 2. Standalone Bearer / Basic tokens
            (
                "header was Bearer eyJhbGciOiJIUzI1NiJ9.payload and Basic dXNlcjpwYXNzMTIz",
                ["eyJhbGciOiJIUzI1NiJ9.payload", "dXNlcjpwYXNzMTIz"],
                ["Bearer [REDACTED]", "Basic [REDACTED]"]
            ),
            // 3. URL basic auth credentials
            (
                "connecting to https://alice:supersecret@api.example.com:8443/v1/brew",
                ["alice:supersecret", "supersecret"],
                ["https://[REDACTED]@api.example.com:8443/v1/brew"]
            ),
            // 4. Known secret token prefixes (sk-, sk-ant-, sk-proj-, AIza, gh*, xox*)
            (
                "keys: sk-1234567890abcdef sk-ant-abcdefghijklmnop sk-proj-0123456789abcdef AIzaSyA1234567890abcdefghij ghp_1234567890abcdef1234 xoxb-1234567890ab",
                [
                    "sk-1234567890abcdef",
                    "sk-ant-abcdefghijklmnop",
                    "sk-proj-0123456789abcdef",
                    "AIzaSyA1234567890abcdefghij",
                    "ghp_1234567890abcdef1234",
                    "xoxb-1234567890ab",
                ],
                ["[REDACTED]"]
            ),
            // 5. JSON secret fields
            (
                #"{"password":"my-password-1","apiKey":"key-999","client_secret":"sec-42","note":"espresso"}"#,
                ["my-password-1", "key-999", "sec-42"],
                [#""password":"[REDACTED]""#, #""apiKey":"[REDACTED]""#, #""client_secret":"[REDACTED]""#, #""note":"espresso""#]
            ),
            // 6. Key-value secret fields (quoted and unquoted)
            (
                "password=hunter2 token='secretvalue123' api_key:xyz987&temperature=93",
                ["hunter2", "secretvalue123", "xyz987"],
                ["password=[REDACTED]", "token='[REDACTED]'", "api_key:[REDACTED]&temperature=93"]
            ),
        ]

        for sample in samples {
            let output = CrashSanitizer.redact(sample.input)
            for secret in sample.forbidden {
                #expect(!output.contains(secret), "Secret leaked: \(secret) in \(output)")
            }
            for expected in sample.mustContain {
                #expect(output.contains(expected), "Missing \(expected) in \(output)")
            }
        }

        // Non-sensitive diagnostic text remains intact.
        let clean = "machine=HOYI-1 temp=93.2C pressure=9.0bar"
        #expect(CrashSanitizer.redact(clean) == clean)
        #expect(CrashSanitizer.redact("") == "")
    }

    @Test("traceStoreBoundedQueueDropsSilently")
    func traceStoreBoundedQueueDropsSilently() async throws {
        let dir = try makeTempDir(prefix: "hoyi-trace-queue")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TraceStore(
            directory: dir,
            queueCapacity: 512,
            maxFileBytes: 256 * 1024,
            maxTotalBytes: 8 * 1024 * 1024,
            nowMs: { 1_760_000_000_000 }
        )

        // Synchronously burst 900 events; excess over the bounded 512 queue must drop silently.
        for index in 0..<900 {
            store.record(kind: "burst", fields: ["i": "\(index)"])
        }
        await store.flush()

        let dropped = await store.droppedCount()
        let snapshot = try await store.exportSnapshot()
        let lines = snapshot.segments
            .flatMap { String(decoding: $0.data, as: UTF8.self).split(separator: "\n") }

        #expect(dropped > 0)
        #expect(lines.count + Int(dropped) == 900)
        #expect(snapshot.lastSequence == Int64(lines.count))
    }

    @Test("traceStoreRotationGzipVerifyAndZipExport")
    func traceStoreRotationGzipVerifyAndZipExport() async throws {
        let root = try makeTempDir(prefix: "hoyi-trace-export")
        defer { try? FileManager.default.removeItem(at: root) }
        let traceDir = root.appendingPathComponent("traces", isDirectory: true)
        let crashDir = root.appendingPathComponent("crashes", isDirectory: true)
        let zipURL = root.appendingPathComponent("diagnostics.zip")

        final class MutableClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Int64
            init(_ start: Int64) { self.value = start }
            func now() -> Int64 { lock.withLock { value } }
            func set(_ next: Int64) { lock.withLock { value = next } }
        }

        let startMs: Int64 = 1_760_000_000_000
        let clock = MutableClock(startMs)
        let appInfo = TraceAppInfo(versionName: "1.0.0", versionCode: 42, buildType: "mock")
        let traceStore = TraceStore(
            directory: traceDir,
            queueCapacity: 512,
            maxFileBytes: 256 * 1024,
            appInfo: appInfo,
            maxTotalBytes: 8 * 1024 * 1024,
            maxAgeMs: 7 * 24 * 60 * 60 * 1000,
            nowMs: { clock.now() }
        )
        let crashStore = CrashReportStore(directory: crashDir, nowMs: { clock.now() })

        // Write > 300 KiB of deterministic JSONL records to trigger rotation & gzip compression.
        let payloadChunk = String(repeating: "a", count: 4_000)
        for index in 0..<85 {
            traceStore.record(kind: "telemetry", fields: ["idx": "\(index)", "payload": payloadChunk])
            if index == 40 {
                // Advance 1 day while appending so we verify birth mtime stays pinned to startMs.
                clock.set(startMs + 86_400_000)
            }
        }
        await traceStore.flush()

        let files = try FileManager.default.contentsOfDirectory(at: traceDir, includingPropertiesForKeys: [.contentModificationDateKey])
        let gzFiles = files.filter { $0.lastPathComponent.hasSuffix(".jsonl.gz") }
        let rawFiles = files.filter { $0.lastPathComponent.hasSuffix(".jsonl") }
        #expect(!gzFiles.isEmpty, "Expected rotated segment compressed as .jsonl.gz")
        #expect(rawFiles.count == 1, "Expected exactly one active uncompressed segment")

        // Verify rotated archive birth mtime was pinned to segment creation time (startMs).
        if let firstGz = gzFiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first {
            let mtime = try firstGz.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            #expect(mtime != nil)
            let mtimeMs = Int64((mtime?.timeIntervalSince1970 ?? 0) * 1000.0)
            #expect(abs(mtimeMs - startMs) <= 2)
        }

        // Record a crash containing a secret and verify it is redacted in the export.
        let crashURL = await crashStore.recordCrash(
            CrashReportInput(
                threadName: "ble-worker",
                threadId: 9,
                isMainThread: false,
                errorType: "SessionError",
                message: "Bearer secretToken1234567890 failed",
                causes: [CrashCauseSummary(type: "UnderlyingError", message: "password=topsecret")],
                stackTrace: "frame 0 sk-1234567890abcdef",
                context: CrashContext(appInfo: appInfo, sessionId: "sess-1", processName: "HoyiApp")
            )
        )
        #expect(crashURL != nil)

        let exitReasons = [
            ExitReasonRecord(
                timestampMs: clock.now(),
                reason: "watchdog",
                detail: "token=secretExitValue",
                processName: "HoyiApp"
            ),
        ]

        let exported = try await DiagnosticsExporter.exportZip(
            traceStore: traceStore,
            crashStore: crashStore,
            exitReasons: exitReasons,
            to: zipURL
        )
        #expect(exported == zipURL)

        let entries = try readZipEntries(at: zipURL)
        #expect(entries["metadata.json"] != nil)
        #expect(entries["exit-reasons.json"] != nil)

        let exportedTraces = entries.keys.filter { $0.hasPrefix("trace-") && $0.hasSuffix(".jsonl") }.sorted()
        #expect(exportedTraces.count >= 2, "Expected plain uncompressed trace-*.jsonl entries inside ZIP")
        #expect(entries.keys.allSatisfy { !$0.hasSuffix(".gz") })

        // Verify exact record count 0..84 across all decompressed trace entries.
        var combinedLines: [String] = []
        for name in exportedTraces {
            let entryData = try #require(entries[name])
            let text = String(decoding: entryData, as: UTF8.self)
            combinedLines.append(contentsOf: text.split(separator: "\n").map(String.init))
        }
        #expect(combinedLines.count == 85)
        for (idx, line) in combinedLines.enumerated() {
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let fields = obj?["fields"] as? [String: String]
            #expect(fields?["idx"] == "\(idx)")
        }

        // Verify metadata.json shape.
        let metadataData = try #require(entries["metadata.json"])
        let metadata = try JSONSerialization.jsonObject(with: metadataData) as? [String: Any]
        #expect(metadata?["schema"] as? Int == 1)
        #expect(metadata?["lastSequence"] as? Int == 85)
        #expect(metadata?["dropped"] as? Int == 0)

        // Verify crash report entry is present and redacted.
        let crashNames = entries.keys.filter { $0.hasPrefix("crashes/") && $0.hasSuffix(".json") }
        #expect(crashNames.count == 1)
        let crashName = try #require(crashNames.first)
        let crashData = try #require(entries[crashName])
        let crashText = String(decoding: crashData, as: UTF8.self)
        #expect(!crashText.contains("secretToken1234567890"))
        #expect(!crashText.contains("topsecret"))
        #expect(!crashText.contains("sk-1234567890abcdef"))
        #expect(crashText.contains("[REDACTED]"))

        // Verify exit reasons entry is present and redacted.
        let exitData = try #require(entries["exit-reasons.json"])
        let exitText = String(decoding: exitData, as: UTF8.self)
        #expect(!exitText.contains("secretExitValue"))
        #expect(exitText.contains("[REDACTED]"))

        // Advance past 7-day retention from segment birth (startMs) and verify eviction.
        clock.set(startMs + 7 * 24 * 60 * 60 * 1000)
        traceStore.record(kind: "after-week", fields: ["ok": "true"])
        await traceStore.flush()
        let evicted = await traceStore.retentionEvictedFilesCount()
        #expect(evicted >= 1)
    }

    @Test("crashReportStoreBoundsAndRedaction")
    func crashReportStoreBoundsAndRedaction() async throws {
        let dir = try makeTempDir(prefix: "hoyi-crash-bounds")
        defer { try? FileManager.default.removeItem(at: dir) }

        final class IncrementingClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Int64
            init(_ start: Int64) { self.value = start }
            func next() -> Int64 {
                lock.withLock {
                    value += 1
                    return value
                }
            }
        }

        let clock = IncrementingClock(1_760_000_000_000)
        let store = CrashReportStore(
            directory: dir,
            maxFiles: 20,
            maxTotalBytes: 512 * 1024,
            maxReportBytes: 64 * 1024,
            nowMs: { clock.next() }
        )

        // Record a huge stack trace (> 100 KiB); report must stay <= 64 KiB and mark truncated.
        let hugeStack = String(repeating: "frame https://user:pw@example.com/path\n", count: 4_000)
        let hugeURL = try #require(await store.recordCrash(
            CrashReportInput(
                threadName: "main",
                threadId: 1,
                isMainThread: true,
                errorType: "Fatal",
                message: "overflow",
                stackTrace: hugeStack
            )
        ))
        let hugeData = try Data(contentsOf: hugeURL)
        #expect(hugeData.count <= CrashReportStore.defaultMaxReportBytes)
        let parsed = try JSONSerialization.jsonObject(with: hugeData) as? [String: Any]
        let exception = parsed?["exception"] as? [String: Any]
        #expect(exception?["truncated"] as? Bool == true)
        #expect(!String(decoding: hugeData, as: UTF8.self).contains("user:pw"))

        // Write 24 additional crashes; total retained files must be capped at 20.
        for i in 0..<24 {
            _ = await store.recordCrash(
                CrashReportInput(
                    threadName: "t-\(i)",
                    threadId: UInt64(i),
                    isMainThread: false,
                    errorType: "Err\(i)",
                    message: "m-\(i)",
                    stackTrace: String(repeating: "s", count: 32_000)
                )
            )
        }
        let retained = await store.listCrashFiles()
        #expect(retained.count <= CrashReportStore.defaultMaxFiles)
        #expect(await store.storageBytes() <= CrashReportStore.defaultMaxTotalBytes)
    }

    @Test("traceStoreRecoversInterruptedCompressionTransaction")
    func traceStoreRecoversInterruptedCompressionTransaction() async throws {
        let dir = try makeTempDir(prefix: "hoyi-trace-recover")
        defer { try? FileManager.default.removeItem(at: dir) }

        let nowMs: Int64 = 1_760_000_000_000
        let rawURL = dir.appendingPathComponent("trace-00000000000000000001.jsonl")
        let badGzURL = dir.appendingPathComponent("trace-00000000000000000001.jsonl.gz")
        let staleTmpURL = dir.appendingPathComponent("trace-00000000000000000002.jsonl.gz.tmp")

        let rawContent = Data("{\"seq\":1,\"kind\":\"kept\"}\n".utf8)
        try rawContent.write(to: rawURL)
        try Data("not-valid-gzip".utf8).write(to: badGzURL)
        try Data("scratch".utf8).write(to: staleTmpURL)

        let store = TraceStore(directory: dir, nowMs: { nowMs })
        let snapshot = try await store.exportSnapshot()

        // Stale temp removed, corrupted gz discarded in favor of raw authoritative copy, then compressed cleanly.
        #expect(!FileManager.default.fileExists(atPath: staleTmpURL.path))
        #expect(snapshot.segments.count == 1)
        #expect(snapshot.segments[0].data == rawContent)
    }

    @Test("traceStorePreparePreservesValidGzWhenRawReadFails")
    func traceStorePreparePreservesValidGzWhenRawReadFails() async throws {
        let dir = try makeTempDir(prefix: "hoyi-trace-raw-fail")
        defer { try? FileManager.default.removeItem(at: dir) }

        let nowMs: Int64 = 1_760_000_000_000
        let rawName = "trace-00000000000000000001.jsonl"
        let rawURL = dir.appendingPathComponent(rawName)
        let gzURL = dir.appendingPathComponent(rawName + ".gz")

        // Create a valid gzip archive using a small maxFileBytes store first.
        let validPayload = Data("{\"seq\":1,\"kind\":\"ok\"}\n".utf8)
        let compressed = try GzipCodec.compress(validPayload, maxOutputBytes: 4_096)
        try compressed.write(to: gzURL)

        // Write an oversized raw .jsonl exceeding maxFileBytes so readBounded(at: raw) fails.
        let oversizedRaw = Data(repeating: 0x41, count: 2_048)
        try oversizedRaw.write(to: rawURL)

        let store = TraceStore(
            directory: dir,
            maxFileBytes: 1_024,
            maxTotalBytes: 64 * 1_024,
            nowMs: { nowMs }
        )
        _ = try await store.storageInfo()

        // Valid .jsonl.gz must survive a raw read failure.
        #expect(FileManager.default.fileExists(atPath: gzURL.path))
        #expect(FileManager.default.fileExists(atPath: rawURL.path))
        #expect(await store.errorsCount() >= 1)
    }

    @Test("crashReportStoreCleansDotUuidTempFiles")
    func crashReportStoreCleansDotUuidTempFiles() async throws {
        let dir = try makeTempDir(prefix: "hoyi-crash-tmp")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dotUuidTmp = dir.appendingPathComponent(
            ".crash-00000017600000000000-0001.json.\(UUID().uuidString).tmp"
        )
        let legacyTmp = dir.appendingPathComponent("crash-00000017600000000000-0002.json.tmp")
        let payload = Data("partial".utf8)
        try payload.write(to: dotUuidTmp)
        try payload.write(to: legacyTmp)

        let store = CrashReportStore(directory: dir, nowMs: { 1_760_000_000_000 })
        #expect(await store.storageBytes() == Int64(payload.count * 2))

        // Recording a crash invokes prune(), removing both dot-UUID and legacy temp files.
        let saved = await store.recordCrash(
            CrashReportInput(threadName: "main", threadId: 1, isMainThread: true, errorType: "Err", stackTrace: "s")
        )
        #expect(saved != nil)
        #expect(!FileManager.default.fileExists(atPath: dotUuidTmp.path))
        #expect(!FileManager.default.fileExists(atPath: legacyTmp.path))

        // clear() must also clean up a newly written dot-UUID temp file.
        try payload.write(to: dotUuidTmp)
        #expect(await store.storageBytes() > Int64(payload.count))
        #expect(await store.clear())
        #expect(!FileManager.default.fileExists(atPath: dotUuidTmp.path))
        #expect(await store.storageBytes() == 0)
    }

    @Test("traceStoreAndCrashStoreRejectTrailingNewlineFilenames")
    func traceStoreAndCrashStoreRejectTrailingNewlineFilenames() async throws {
        let root = try makeTempDir(prefix: "hoyi-newline-diag")
        defer { try? FileManager.default.removeItem(at: root) }
        let traceDir = root.appendingPathComponent("traces", isDirectory: true)
        let crashDir = root.appendingPathComponent("crashes", isDirectory: true)
        try FileManager.default.createDirectory(at: traceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: crashDir, withIntermediateDirectories: true)

        let badTraceURL = traceDir.appendingPathComponent("trace-00000000000000000001.jsonl\n")
        let badCrashURL = crashDir.appendingPathComponent("crash-00000000000000000001-0001.json\n")
        try Data("{\"seq\":1}\n".utf8).write(to: badTraceURL)
        try Data("{\"schema\":1}\n".utf8).write(to: badCrashURL)

        let traceStore = TraceStore(directory: traceDir, nowMs: { 1_760_000_000_000 })
        let snapshot = try await traceStore.exportSnapshot()
        #expect(snapshot.segments.isEmpty)

        let crashStore = CrashReportStore(directory: crashDir, nowMs: { 1_760_000_000_000 })
        #expect(await crashStore.listCrashFiles().isEmpty)
        #expect(await crashStore.storageBytes() == 0)
    }

    @Test("diagnosticsExporterStreamsMultipleSegmentsViaPlan")
    func diagnosticsExporterStreamsMultipleSegmentsViaPlan() async throws {
        let root = try makeTempDir(prefix: "hoyi-stream-zip")
        defer { try? FileManager.default.removeItem(at: root) }
        let traceDir = root.appendingPathComponent("traces", isDirectory: true)
        let crashDir = root.appendingPathComponent("crashes", isDirectory: true)
        let zipURL = root.appendingPathComponent("streamed.zip")

        let traceStore = TraceStore(
            directory: traceDir,
            queueCapacity: 512,
            maxFileBytes: 16 * 1024,
            maxTotalBytes: 2 * 1024 * 1024,
            nowMs: { 1_760_000_000_000 }
        )
        let crashStore = CrashReportStore(directory: crashDir, nowMs: { 1_760_000_000_000 })

        let chunk = String(repeating: "z", count: 3_000)
        for index in 0..<24 {
            traceStore.record(kind: "stream", fields: ["idx": "\(index)", "p": chunk])
        }
        await traceStore.flush()

        let plan = try await traceStore.prepareExport()
        #expect(plan.segmentURLs.count >= 4)
        #expect(plan.segmentURLs.contains(where: { $0.url.lastPathComponent.hasSuffix(".jsonl.gz") }))

        let exported = try await DiagnosticsExporter.exportZip(
            traceStore: traceStore,
            crashStore: crashStore,
            exitReasons: [ExitReasonRecord(timestampMs: 1_760_000_000_000, reason: "normal")],
            to: zipURL
        )
        #expect(exported == zipURL)

        let entries = try readZipEntries(at: zipURL)
        let traceNames = entries.keys.filter { $0.hasPrefix("trace-") && $0.hasSuffix(".jsonl") }.sorted()
        #expect(traceNames.count == plan.segmentURLs.count)

        var lines: [String] = []
        for name in traceNames {
            let data = try #require(entries[name])
            lines.append(contentsOf: String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
        }
        #expect(lines.count == 24)
        for (idx, line) in lines.enumerated() {
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let fields = obj?["fields"] as? [String: String]
            #expect(fields?["idx"] == "\(idx)")
        }
    }
}
