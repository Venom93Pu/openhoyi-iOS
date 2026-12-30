import Foundation
import HoyiData
import HoyiDiagnostics
#if canImport(MetricKit)
import MetricKit
#endif

/// Subscribes to Apple native MetricKit payloads (zero network uploads, zero third-party SDKs)
/// and forwards sanitized crash/hang/CPU/disk/launch diagnostics plus abnormal exit counts strictly
/// into the `.live` sandbox `CrashReportStore` and `ExitReasonStore`.
final class MetricKitBridge: NSObject, @unchecked Sendable {
    static let shared = MetricKitBridge()

    private static let maxCallStackJSONBytes = 24 * 1024

    private let lock = NSLock()
    private var liveCrashStore: CrashReportStore?
    private var liveExitReasonStore: ExitReasonStore?
    private var isSubscribed: Bool = false

    private override init() {
        super.init()
    }

    /// Attaches the bridge strictly to Live sandbox stores (`StorageSandbox.live`) and registers once
    /// with `MXMetricManager.shared`. Refuses `mock-sandbox/` directories and skips subscription during
    /// automated UI/unit test runs.
    func attach(
        liveCrashStore: CrashReportStore,
        liveExitReasonStore: ExitReasonStore
    ) async {
        let crashDirectory = await liveCrashStore.directory
        let exitDirectory = liveExitReasonStore.directory
        guard Self.isLiveSandboxDirectory(crashDirectory),
              Self.isLiveSandboxDirectory(exitDirectory) else {
            assertionFailure("MetricKitBridge must only attach to Live sandbox stores, never mock-sandbox.")
            return
        }
        guard !Self.isDisabledForTesting() else {
            return
        }

        let shouldSubscribe: Bool = lock.withLock {
            self.liveCrashStore = liveCrashStore
            self.liveExitReasonStore = liveExitReasonStore
            if isSubscribed {
                return false
            }
            isSubscribed = true
            return true
        }

        guard shouldSubscribe else { return }

        #if canImport(MetricKit)
        let manager = MXMetricManager.shared
        manager.add(self)
        let pastDiagnostics = manager.pastDiagnosticPayloads
        if !pastDiagnostics.isEmpty {
            didReceive(pastDiagnostics)
        }
        let pastMetrics = manager.pastPayloads
        if !pastMetrics.isEmpty {
            didReceive(pastMetrics)
        }
        #endif
    }

    private func currentLiveStores() -> (CrashReportStore, ExitReasonStore)? {
        lock.withLock {
            guard let crashStore = liveCrashStore,
                  let exitReasonStore = liveExitReasonStore else {
                return nil
            }
            return (crashStore, exitReasonStore)
        }
    }

    private func ingest(diagnosticEntries: [MetricKitDiagnosticEntry]) {
        guard !diagnosticEntries.isEmpty,
              let (crashStore, exitReasonStore) = currentLiveStores() else {
            return
        }
        let mapped = MetricKitDiagnosticMapper.mapWithFingerprints(diagnosticEntries)
        Task.detached(priority: .utility) {
            for item in mapped {
                _ = try? await exitReasonStore.recordIfNew(
                    entry: item.input,
                    fingerprint: item.fingerprint,
                    into: crashStore
                )
            }
        }
    }

    private func ingest(exitCountsList: [MetricKitExitCounts]) {
        let nonEmpty = exitCountsList.filter(\.hasAbnormalExits)
        guard !nonEmpty.isEmpty,
              let (_, exitReasonStore) = currentLiveStores() else {
            return
        }
        Task.detached(priority: .utility) {
            for counts in nonEmpty {
                let records = MetricKitDiagnosticMapper.mapExitCounts(counts)
                guard !records.isEmpty else { continue }
                let fingerprint = MetricKitDiagnosticMapper.windowFingerprint(for: counts)
                _ = try? await exitReasonStore.recordExitReasons(records, windowFingerprint: fingerprint)
            }
        }
    }

    private static func isLiveSandboxDirectory(_ directory: URL) -> Bool {
        let components = directory.standardizedFileURL.pathComponents
        return !components.contains(StorageSandbox.mockFolderName)
    }

    private static func isDisabledForTesting() -> Bool {
        let processInfo = ProcessInfo.processInfo
        if processInfo.arguments.contains("-UITEST_DISABLE_ANIMATIONS") {
            return true
        }
        if processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return true
        }
        return false
    }
}

#if canImport(MetricKit)
extension MetricKitBridge: MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard !payloads.isEmpty, currentLiveStores() != nil else { return }
        var entries: [MetricKitDiagnosticEntry] = []
        for payload in payloads {
            entries.append(contentsOf: Self.extractDiagnosticEntries(from: payload))
        }
        ingest(diagnosticEntries: entries)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        guard !payloads.isEmpty, currentLiveStores() != nil else { return }
        let exitCounts = payloads.compactMap(Self.extractExitCounts(from:))
        ingest(exitCountsList: exitCounts)
    }

    private static func extractDiagnosticEntries(from payload: MXDiagnosticPayload) -> [MetricKitDiagnosticEntry] {
        let timestampMs = max(0, Int64((payload.timeStampEnd.timeIntervalSince1970 * 1_000).rounded()))
        var entries: [MetricKitDiagnosticEntry] = []

        if let crashes = payload.crashDiagnostics {
            for diag in crashes {
                var detailParts: [String] = []
                if let vmInfo = diag.virtualMemoryRegionInfo, !vmInfo.isEmpty {
                    detailParts.append("vmRegion=\(vmInfo)")
                }
                if let objcReason = diag.exceptionReason {
                    let parts = [
                        "objcExceptionType=\(objcReason.exceptionType)",
                        "class=\(objcReason.className)",
                        "name=\(objcReason.exceptionName)",
                        "message=\(objcReason.composedMessage)",
                    ]
                    detailParts.append(parts.joined(separator: " "))
                }
                entries.append(
                    makeEntry(
                        kind: .crash,
                        timestampMs: timestampMs,
                        diagnostic: diag,
                        signal: diag.signal?.intValue,
                        exceptionType: diag.exceptionType?.intValue,
                        exceptionCode: diag.exceptionCode?.intValue,
                        terminationReason: diag.terminationReason,
                        hangDurationMs: nil,
                        callStackTree: diag.callStackTree,
                        rawDetail: detailParts.isEmpty ? nil : detailParts.joined(separator: " | ")
                    )
                )
            }
        }

        if let hangs = payload.hangDiagnostics {
            for diag in hangs {
                let durationMs = max(0, Int64(diag.hangDuration.converted(to: .milliseconds).value.rounded()))
                entries.append(
                    makeEntry(
                        kind: .hang,
                        timestampMs: timestampMs,
                        diagnostic: diag,
                        terminationReason: "hang_duration_ms=\(durationMs)",
                        hangDurationMs: durationMs,
                        callStackTree: diag.callStackTree
                    )
                )
            }
        }

        if let cpuExceptions = payload.cpuExceptionDiagnostics {
            for diag in cpuExceptions {
                let cpuSec = diag.totalCPUTime.converted(to: .seconds).value
                let sampledSec = diag.totalSampledTime.converted(to: .seconds).value
                entries.append(
                    makeEntry(
                        kind: .cpuException,
                        timestampMs: timestampMs,
                        diagnostic: diag,
                        terminationReason: String(
                            format: "cpu_time_s=%.2f sampled_time_s=%.2f",
                            max(0, cpuSec),
                            max(0, sampledSec)
                        ),
                        callStackTree: diag.callStackTree
                    )
                )
            }
        }

        if let diskExceptions = payload.diskWriteExceptionDiagnostics {
            for diag in diskExceptions {
                let totalBytes = max(0, Int64(diag.totalWritesCaused.converted(to: .bytes).value.rounded()))
                entries.append(
                    makeEntry(
                        kind: .diskWriteException,
                        timestampMs: timestampMs,
                        diagnostic: diag,
                        terminationReason: "disk_writes_bytes=\(totalBytes)",
                        callStackTree: diag.callStackTree
                    )
                )
            }
        }

        #if os(iOS)
        if let appLaunches = payload.appLaunchDiagnostics {
            for diag in appLaunches {
                let launchMs = max(0, Int64(diag.launchDuration.converted(to: .milliseconds).value.rounded()))
                entries.append(
                    makeEntry(
                        kind: .appLaunch,
                        timestampMs: timestampMs,
                        diagnostic: diag,
                        terminationReason: "launch_duration_ms=\(launchMs)",
                        hangDurationMs: launchMs,
                        callStackTree: diag.callStackTree
                    )
                )
            }
        }
        #endif

        return entries
    }

    private static func makeEntry(
        kind: MetricKitDiagnosticKind,
        timestampMs: Int64,
        diagnostic: MXDiagnostic,
        signal: Int? = nil,
        exceptionType: Int? = nil,
        exceptionCode: Int? = nil,
        terminationReason: String? = nil,
        hangDurationMs: Int64? = nil,
        callStackTree: MXCallStackTree,
        rawDetail: String? = nil
    ) -> MetricKitDiagnosticEntry {
        let meta = diagnostic.metaData
        let buildVersion = meta.applicationBuildVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let appVersion = buildVersion.isEmpty
            ? diagnostic.applicationVersion
            : "\(diagnostic.applicationVersion) (\(buildVersion))"

        return MetricKitDiagnosticEntry(
            kind: kind,
            timestampMs: timestampMs,
            appVersion: MetricKitDiagnosticMapper.sanitize(
                appVersion,
                maxChars: MetricKitDiagnosticMapper.maxAppVersionChars
            ),
            osVersion: MetricKitDiagnosticMapper.sanitize(
                meta.osVersion,
                maxChars: MetricKitDiagnosticMapper.maxShortFieldChars
            ),
            platform: MetricKitDiagnosticMapper.sanitize(
                meta.platformArchitecture,
                maxChars: MetricKitDiagnosticMapper.maxShortFieldChars
            ),
            model: MetricKitDiagnosticMapper.sanitize(
                meta.deviceType,
                maxChars: MetricKitDiagnosticMapper.maxShortFieldChars
            ),
            signal: signal,
            exceptionType: exceptionType,
            exceptionCode: exceptionCode,
            terminationReason: terminationReason.map {
                MetricKitDiagnosticMapper.sanitize($0, maxChars: MetricKitDiagnosticMapper.maxMessageChars)
            },
            hangDurationMs: hangDurationMs,
            callStackSummary: extractBoundedCallStackSummary(from: callStackTree),
            rawDetail: rawDetail.map {
                MetricKitDiagnosticMapper.sanitize($0, maxChars: MetricKitDiagnosticMapper.maxMessageChars)
            }
        )
    }

    private static func extractBoundedCallStackSummary(from tree: MXCallStackTree) -> String {
        let jsonData = tree.jsonRepresentation()
        guard !jsonData.isEmpty else { return "" }
        let wasTruncated = jsonData.count > maxCallStackJSONBytes
        let boundedData = wasTruncated ? jsonData.prefix(maxCallStackJSONBytes) : jsonData[...]
        var decoded = String(decoding: boundedData, as: UTF8.self)
        if wasTruncated {
            decoded.append(CrashSanitizer.truncatedSuffix)
        }
        return MetricKitDiagnosticMapper.sanitize(
            decoded,
            maxChars: MetricKitDiagnosticMapper.maxCallStackChars
        )
    }

    private static func extractExitCounts(from payload: MXMetricPayload) -> MetricKitExitCounts? {
        guard let exitMetrics = payload.applicationExitMetrics else {
            return nil
        }
        let fg = exitMetrics.foregroundExitData
        let bg = exitMetrics.backgroundExitData
        let startMs = max(0, Int64((payload.timeStampBegin.timeIntervalSince1970 * 1_000).rounded()))
        let endMs = max(0, Int64((payload.timeStampEnd.timeIntervalSince1970 * 1_000).rounded()))
        return MetricKitExitCounts(
            windowStartMs: startMs,
            windowEndMs: endMs,
            foregroundAbnormalExitCount: Int(fg.cumulativeAbnormalExitCount),
            foregroundWatchdogExitCount: Int(fg.cumulativeAppWatchdogExitCount),
            foregroundMemoryResourceLimitExitCount: Int(fg.cumulativeMemoryResourceLimitExitCount),
            foregroundBadAccessExitCount: Int(fg.cumulativeBadAccessExitCount),
            foregroundIllegalInstructionExitCount: Int(fg.cumulativeIllegalInstructionExitCount),
            backgroundAbnormalExitCount: Int(bg.cumulativeAbnormalExitCount),
            backgroundWatchdogExitCount: Int(bg.cumulativeAppWatchdogExitCount),
            backgroundMemoryResourceLimitExitCount: Int(bg.cumulativeMemoryResourceLimitExitCount),
            backgroundMemoryPressureExitCount: Int(bg.cumulativeMemoryPressureExitCount),
            backgroundSuspendedWithLockedFileExitCount: Int(bg.cumulativeSuspendedWithLockedFileExitCount)
        )
    }
}
#endif
