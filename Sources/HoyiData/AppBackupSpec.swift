import Foundation

public enum AppBackupKind: String, Codable, Equatable, Sendable {
    case manual = "manual"
    case auto = "auto"

    public static func fromWire(_ value: String?) -> AppBackupKind {
        value == AppBackupKind.auto.rawValue ? .auto : .manual
    }
}

public struct AppBackupAppInfo: Codable, Equatable, Sendable {
    public let versionName: String
    public let versionCode: Int64
    public let buildType: String

    public init(versionName: String, versionCode: Int64, buildType: String) {
        self.versionName = versionName
        self.versionCode = versionCode
        self.buildType = buildType
    }
}

public struct AppBackupSummary: Codable, Equatable, Sendable {
    public let customCurves: Int
    public let curveSequences: Int
    public let beans: Int
    public let shots: Int
    public let shotSamples: Int
    public let hasCustomWallpaper: Bool
    public let preferenceGroups: Int

    public init(
        customCurves: Int,
        curveSequences: Int,
        beans: Int,
        shots: Int,
        shotSamples: Int,
        hasCustomWallpaper: Bool,
        preferenceGroups: Int
    ) {
        self.customCurves = customCurves
        self.curveSequences = curveSequences
        self.beans = beans
        self.shots = shots
        self.shotSamples = shotSamples
        self.hasCustomWallpaper = hasCustomWallpaper
        self.preferenceGroups = preferenceGroups
    }
}

public struct AppBackupManifestEntry: Codable, Equatable, Sendable {
    public let path: String
    public let size: Int64
    public let sha256: String

    public init(path: String, size: Int64, sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}

public struct AppBackupManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let createdAtMs: Int64
    public let appInfo: AppBackupAppInfo
    public let kind: AppBackupKind
    public let summary: AppBackupSummary
    public let entries: [AppBackupManifestEntry]

    public init(
        schemaVersion: Int,
        createdAtMs: Int64,
        appInfo: AppBackupAppInfo,
        kind: AppBackupKind,
        summary: AppBackupSummary,
        entries: [AppBackupManifestEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.createdAtMs = createdAtMs
        self.appInfo = appInfo
        self.kind = kind
        self.summary = summary
        self.entries = entries
    }
}

public enum AppBackupError: Error, Equatable, Sendable {
    case deviceOperationActive
    case invalidArchive(String)
    case unsupportedVersion(Int)
    case checksumMismatch(path: String)
    case sizeMismatch(path: String)
    case entryTooLarge(path: String)
    case archiveTooLarge
    case tooManyEntries
    case disallowedPath(String)
    case symlinkDetected(String)
    case duplicateEntry(String)
    case multipleWallpapers
    case invalidPreferences(path: String, detail: String)
    case invalidPassthroughDocument(fileName: String, detail: String)
    case invalidShotHistory(String)
    case permissionLost(String)
    case restoreFailed(String)
    case ioError(String)
}

public enum AppBackupInterval: String, Codable, CaseIterable, Equatable, Sendable {
    case daily = "daily"
    case every3Days = "every_3_days"
    case weekly = "weekly"

    public var intervalMs: Int64 {
        switch self {
        case .daily: return 24 * 60 * 60 * 1_000
        case .every3Days: return 3 * 24 * 60 * 60 * 1_000
        case .weekly: return 7 * 24 * 60 * 60 * 1_000
        }
    }

    public static func fromKey(_ key: String?) -> AppBackupInterval {
        allCases.first(where: { $0.rawValue == key }) ?? .daily
    }
}

public enum AppBackupOutcome: String, Codable, CaseIterable, Equatable, Sendable {
    case none = "none"
    case success = "success"
    case failed = "failed"
    case permissionLost = "permission_lost"

    public static func fromKey(_ key: String?) -> AppBackupOutcome {
        allCases.first(where: { $0.rawValue == key }) ?? .none
    }
}

public struct AutoBackupFileEntry: Equatable, Sendable {
    public let id: String
    public let name: String
    public let lastModifiedMs: Int64

    public init(id: String, name: String, lastModifiedMs: Int64) {
        self.id = id
        self.name = name
        self.lastModifiedMs = lastModifiedMs
    }
}

/// Persistent external auto-backup schedule state aligned with Android `AppBackupSettings`.
/// Halts scheduling whenever `lastAutoOutcome == .permissionLost` until re-authorized.
public struct AutoBackupScheduleState: Codable, Equatable, Sendable {
    public var autoEnabled: Bool
    public var folderBookmarkData: Data?
    public var folderLabel: String?
    public var interval: AppBackupInterval
    public var lastAutoBackupAtMs: Int64?
    public var lastAutoOutcome: AppBackupOutcome
    public var lastAutoError: String?
    public var lastManualBackupAtMs: Int64?

    public init(
        autoEnabled: Bool = false,
        folderBookmarkData: Data? = nil,
        folderLabel: String? = nil,
        interval: AppBackupInterval = .daily,
        lastAutoBackupAtMs: Int64? = nil,
        lastAutoOutcome: AppBackupOutcome = .none,
        lastAutoError: String? = nil,
        lastManualBackupAtMs: Int64? = nil
    ) {
        self.autoEnabled = autoEnabled
        self.folderBookmarkData = folderBookmarkData
        self.folderLabel = folderLabel
        self.interval = interval
        self.lastAutoBackupAtMs = lastAutoBackupAtMs
        self.lastAutoOutcome = lastAutoOutcome
        self.lastAutoError = lastAutoError
        self.lastManualBackupAtMs = lastManualBackupAtMs
    }

    public var latestSuccessfulBackupAtMs: Int64? {
        let candidates: [Int64] = [
            lastManualBackupAtMs,
            lastAutoBackupAtMs.flatMap { ts in
                (lastAutoOutcome == .success || ts > 0) ? ts : nil
            },
        ].compactMap { $0 }
        return candidates.max()
    }

    public func isDue(nowMs: Int64, hasFolderAccess: Bool? = nil) -> Bool {
        guard autoEnabled else { return false }
        guard lastAutoOutcome != .permissionLost else { return false }
        if let hasFolderAccess {
            guard hasFolderAccess else { return false }
        } else {
            let hasLabel = folderLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let hasBookmark = folderBookmarkData?.isEmpty == false
            guard hasLabel || hasBookmark else { return false }
        }
        guard let last = lastAutoBackupAtMs else { return true }
        guard last <= nowMs else { return false }
        return nowMs - last >= interval.intervalMs
    }

    public mutating func markPermissionLost(error: String? = nil) {
        lastAutoOutcome = .permissionLost
        lastAutoError = error
    }

    public mutating func markAuthorized(folderLabel: String?, bookmarkData: Data? = nil) {
        self.folderLabel = folderLabel
        if let bookmarkData {
            self.folderBookmarkData = bookmarkData
        }
        if lastAutoOutcome == .permissionLost {
            lastAutoOutcome = .none
        }
        lastAutoError = nil
    }

    public mutating func recordAutoSuccess(atMs: Int64) {
        lastAutoBackupAtMs = atMs
        lastAutoOutcome = .success
        lastAutoError = nil
    }

    public mutating func recordAutoFailure(error: String) {
        lastAutoOutcome = .failed
        lastAutoError = error
    }

    public mutating func recordManualSuccess(atMs: Int64) {
        lastManualBackupAtMs = atMs
    }
}

/// Canonical bidirectional Android-compatible `openhoyi-app-backup` (`schemaVersion = 1`)
/// specification mirroring upstream `AppBackupSpec`.
public enum AppBackupSpec {
    public static let format = "openhoyi-app-backup"
    public static let schemaVersion = 1
    public static let manifestPath = "manifest.json"
    public static let filesPrefix = "files/"
    public static let shotSamplesDir = "shot_samples"
    public static let shotSamplesPrefix = "files/shot_samples/"
    public static let backgroundsDir = "page-backgrounds"
    public static let backgroundsPrefix = "backgrounds/"
    public static let prefsPrefix = "prefs/"
    public static let autoBackupPrefix = "openhoyi-auto-backup-"
    public static let manualBackupPrefix = "openhoyi-backup-"
    public static let backupExtension = ".zip"
    public static let autoBackupRetention = 5
    public static let backgroundPointerKey = "applied"

    public static let maxEntryCount = 10_000
    public static let maxEntryBytes: Int64 = 32 * 1024 * 1024
    public static let maxArchiveUncompressedBytes: Int64 = 256 * 1024 * 1024

    public static let coreFiles: [String] = [
        "custom_curves_v1.json",
        "curve_sequences_v1.json",
        "curve_usage_v1.tsv",
        "bean_inventory_v1.bin",
        "bean_metadata_v1.json",
        "bean_preparation_v1.json",
        "bean_sync_links_v1.json",
        "brew_journal_v1.json",
        "legacy_history.json",
        "legacy_curves.json",
        "ai_automatic_shot_review_attempts_v1.json",
        "ai_analysis_reports_v1.json",
    ]

    public static let corePreferences: [String] = [
        "presets",
        "curves",
        "shot_history",
        "machine_lever_recipes",
    ]

    public static let appPreferences: [String] = [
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

    public static let allPreferences: [String] = corePreferences + appPreferences

    public static let excludedArtifacts: [String] = [
        "coffee_credentials",
        "coffee_credential_failures",
        "ai_credentials_v1",
        "ai_automatic_shot_review_setting_v1",
        "ai_consent",
        "beanshelf_sync_secrets",
        "beanshelf_sync_secrets_v1.bin",
        "devices",
        "device_auto_connect_session",
        "machine_write_safety",
        "app_backup",
        "pending_shot.json",
        "ai-usage-v1.json",
        "ai_sessions_v1.enc",
        "recovery/",
        "crashes/",
        "traces/",
        "logs/",
        "draft-*.jpg",
        "ai/",
        "network/",
        "beanshelf_sync_secrets_v1.json",
        "open_mcp_clients_v1.json",
        "open_mcp_proposals_v1.json",
        "open_mcp_audit_v1.json",
        "open_mcp_events_v1.json",
        "open_mcp_service",
        "lan_device_identity",
        "visualizer_credentials_v1",
        "coffeehub_cache/",
    ]

    static let coreFileSet: Set<String> = Set(coreFiles)
    static let preferenceSet: Set<String> = Set(allPreferences)
    static let appPreferenceSet: Set<String> = Set(appPreferences)
    static let passthroughFileSet: Set<String> = [
        PassthroughDocumentValidator.legacyHistoryFileName,
        PassthroughDocumentValidator.legacyCurvesFileName,
        PassthroughDocumentValidator.beanSyncLinksFileName,
        PassthroughDocumentValidator.shotReviewAttemptsFileName,
    ]

    private static let rawSampleFileRegex = try! NSRegularExpression(pattern: #"\Asamples-[A-Za-z0-9_-]{1,80}\.tsv\z"#)
    private static let beverageSampleFileRegex = try! NSRegularExpression(pattern: #"\Abeverage-samples-[A-Za-z0-9_-]{1,80}\.tsv\z"#)
    private static let compensationSampleFileRegex = try! NSRegularExpression(pattern: #"\Acompensation-samples-[A-Za-z0-9_-]{1,80}\.tsv\z"#)
    private static let stageMarkersSampleFileRegex = try! NSRegularExpression(pattern: #"\Astage-markers-[A-Za-z0-9_-]{1,80}\.tsv\z"#)
    private static let wallpaperIdRegex = try! NSRegularExpression(pattern: #"\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z"#)
    private static let wallpaperFileRegex = try! NSRegularExpression(pattern: #"\Aimage-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jpg\z"#)
    private static let sha256Regex = try! NSRegularExpression(pattern: #"\A[0-9a-fA-F]{64}\z"#)

    public static func isAllowedShotSampleFileName(_ name: String) -> Bool {
        guard !name.contains("\n"), !name.contains("\r") else { return false }
        return StrictJSON.matches(rawSampleFileRegex, name)
            || StrictJSON.matches(beverageSampleFileRegex, name)
            || StrictJSON.matches(compensationSampleFileRegex, name)
            || StrictJSON.matches(stageMarkersSampleFileRegex, name)
    }

    public static func isValidWallpaperId(_ id: String?) -> Bool {
        guard let id, !id.contains("\n"), !id.contains("\r") else { return false }
        return StrictJSON.matches(wallpaperIdRegex, id)
    }

    public static func extractWallpaperId(fromFileName fileName: String) -> String? {
        guard !fileName.contains("\n"), !fileName.contains("\r") else { return nil }
        let range = NSRange(fileName.startIndex..<fileName.endIndex, in: fileName)
        guard let match = wallpaperFileRegex.firstMatch(in: fileName, options: [], range: range),
              match.numberOfRanges == 2,
              let idRange = Range(match.range(at: 1), in: fileName) else {
            return nil
        }
        let candidate = String(fileName[idRange])
        return isValidWallpaperId(candidate) ? candidate : nil
    }

    public static func wallpaperFileName(id: String) throws -> String {
        guard isValidWallpaperId(id) else {
            throw AppBackupError.disallowedPath("invalid wallpaper id: \(id)")
        }
        return "image-\(id).jpg"
    }

    /// Parses Android `AppBackgroundConfig` pointer strings (`photo:<uuid>|<strength>`).
    public static func extractActivePhotoId(fromPageBackgroundPointer raw: String?) -> String? {
        guard let raw else { return nil }
        let choiceKey: Substring
        if let pipeIndex = raw.firstIndex(of: "|") {
            choiceKey = raw[..<pipeIndex]
        } else {
            choiceKey = raw[...]
        }
        guard choiceKey.hasPrefix("photo:") else { return nil }
        let id = String(choiceKey.dropFirst("photo:".count))
        return isValidWallpaperId(id) ? id : nil
    }

    public static func isAllowedArchivePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              !path.contains(".."),
              !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        if path.hasPrefix(shotSamplesPrefix) {
            let fileName = String(path.dropFirst(shotSamplesPrefix.count))
            return !fileName.contains("/") && isAllowedShotSampleFileName(fileName)
        }
        if path.hasPrefix(filesPrefix) {
            let fileName = String(path.dropFirst(filesPrefix.count))
            return !fileName.contains("/") && coreFileSet.contains(fileName)
        }
        if path.hasPrefix(backgroundsPrefix) {
            let fileName = String(path.dropFirst(backgroundsPrefix.count))
            return !fileName.contains("/") && extractWallpaperId(fromFileName: fileName) != nil
        }
        if path.hasPrefix(prefsPrefix) && path.hasSuffix(".json") {
            let trimmed = path.dropFirst(prefsPrefix.count)
            let prefName = String(trimmed.dropLast(".json".count))
            return !prefName.contains("/") && preferenceSet.contains(prefName)
        }
        return false
    }

    public static func manualFileName(createdAtMs: Int64, timeZone: TimeZone = .current) -> String {
        "\(manualBackupPrefix)\(formatTimestamp(createdAtMs, timeZone: timeZone))\(backupExtension)"
    }

    public static func autoFileName(createdAtMs: Int64, timeZone: TimeZone = .current) -> String {
        "\(autoBackupPrefix)\(formatTimestamp(createdAtMs, timeZone: timeZone))\(backupExtension)"
    }

    public static func isAutoBackupFileName(_ name: String) -> Bool {
        name.hasPrefix(autoBackupPrefix)
            && name.hasSuffix(backupExtension)
            && !name.contains("/")
            && !name.contains("\\")
    }

    public static func filesToPrune(
        _ entries: [AutoBackupFileEntry],
        keepCount: Int = autoBackupRetention
    ) -> [AutoBackupFileEntry] {
        guard keepCount >= 0 else { return [] }
        let managed = entries.filter { isAutoBackupFileName($0.name) }
        guard managed.count > keepCount else { return [] }
        let sortedNewestFirst = managed.sorted { lhs, rhs in
            if lhs.name != rhs.name {
                return rhs.name.utf16.lexicographicallyPrecedes(lhs.name.utf16)
            }
            if lhs.lastModifiedMs != rhs.lastModifiedMs {
                return lhs.lastModifiedMs > rhs.lastModifiedMs
            }
            return rhs.id.utf16.lexicographicallyPrecedes(lhs.id.utf16)
        }
        return Array(sortedNewestFirst.dropFirst(keepCount))
    }

    public static func encodeManifest(_ manifest: AppBackupManifest) throws -> Data {
        let entryRows: [[String: Any]] = manifest.entries.map { entry in
            [
                "path": entry.path,
                "size": NSNumber(value: entry.size),
                "sha256": entry.sha256.lowercased(),
            ]
        }
        let summaryDict: [String: Any] = [
            "customCurves": NSNumber(value: max(0, manifest.summary.customCurves)),
            "curveSequences": NSNumber(value: max(0, manifest.summary.curveSequences)),
            "beans": NSNumber(value: max(0, manifest.summary.beans)),
            "shots": NSNumber(value: max(0, manifest.summary.shots)),
            "shotSamples": NSNumber(value: max(0, manifest.summary.shotSamples)),
            "hasCustomWallpaper": manifest.summary.hasCustomWallpaper,
            "preferenceGroups": NSNumber(value: max(0, manifest.summary.preferenceGroups)),
        ]
        let root: [String: Any] = [
            "format": format,
            "schemaVersion": NSNumber(value: manifest.schemaVersion),
            "createdAtMs": NSNumber(value: manifest.createdAtMs),
            "appVersionName": manifest.appInfo.versionName,
            "appVersionCode": NSNumber(value: manifest.appInfo.versionCode),
            "appBuildType": manifest.appInfo.buildType,
            "backupKind": manifest.kind.rawValue,
            "summary": summaryDict,
            "entries": entryRows,
        ]
        do {
            return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        } catch {
            throw AppBackupError.invalidArchive("failed to encode manifest.json")
        }
    }

    public static func decodeManifest(_ data: Data) throws -> AppBackupManifest {
        guard let text = String(data: data, encoding: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: []),
              let root = parsed as? [String: Any] else {
            throw AppBackupError.invalidArchive("malformed manifest.json")
        }
        guard let docFormat = root["format"] as? String, docFormat == format else {
            throw AppBackupError.invalidArchive("not an OpenHOYI app backup file")
        }
        guard let version64 = try? StrictJSON.requireExactInt64(root["schemaVersion"], label: "schemaVersion"),
              let version = Int(exactly: version64),
              version > 0 else {
            throw AppBackupError.invalidArchive("invalid schemaVersion")
        }
        if version > schemaVersion {
            throw AppBackupError.unsupportedVersion(version)
        }
        guard let createdAtMs = try? StrictJSON.requireExactInt64(root["createdAtMs"], label: "createdAtMs"),
              createdAtMs >= 0 else {
            throw AppBackupError.invalidArchive("invalid createdAtMs")
        }
        let versionName = (root["appVersionName"] as? String) ?? ""
        let versionCode = (try? StrictJSON.optionalExactInt64(root["appVersionCode"], label: "appVersionCode")) ?? 0
        let buildType = (root["appBuildType"] as? String) ?? ""
        let kind = AppBackupKind.fromWire(root["backupKind"] as? String)

        guard let summaryObj = root["summary"] as? [String: Any] else {
            throw AppBackupError.invalidArchive("missing manifest summary")
        }
        let summary = AppBackupSummary(
            customCurves: nonNegativeInt(summaryObj["customCurves"]),
            curveSequences: nonNegativeInt(summaryObj["curveSequences"]),
            beans: nonNegativeInt(summaryObj["beans"]),
            shots: nonNegativeInt(summaryObj["shots"]),
            shotSamples: nonNegativeInt(summaryObj["shotSamples"]),
            hasCustomWallpaper: (try? StrictJSON.optionalExactBool(summaryObj["hasCustomWallpaper"], label: "hasCustomWallpaper")) ?? false,
            preferenceGroups: nonNegativeInt(summaryObj["preferenceGroups"])
        )

        guard let entryItems = root["entries"] as? [Any] else {
            throw AppBackupError.invalidArchive("missing manifest entries")
        }
        var entries: [AppBackupManifestEntry] = []
        entries.reserveCapacity(entryItems.count)
        for (index, item) in entryItems.enumerated() {
            guard let row = item as? [String: Any],
                  let path = row["path"] as? String, !path.isEmpty,
                  let size = try? StrictJSON.requireExactInt64(row["size"], label: "size"), size >= 0,
                  let digest = row["sha256"] as? String,
                  !digest.contains("\n"), !digest.contains("\r"),
                  StrictJSON.matches(sha256Regex, digest) else {
                throw AppBackupError.invalidArchive("malformed manifest entry at index \(index)")
            }
            entries.append(AppBackupManifestEntry(path: path, size: size, sha256: digest.lowercased()))
        }

        return AppBackupManifest(
            schemaVersion: version,
            createdAtMs: createdAtMs,
            appInfo: AppBackupAppInfo(
                versionName: versionName,
                versionCode: versionCode,
                buildType: buildType
            ),
            kind: kind,
            summary: summary,
            entries: entries
        )
    }

    private static func nonNegativeInt(_ raw: Any?) -> Int {
        guard let value = try? StrictJSON.optionalExactInt64(raw, label: "summary"),
              value >= 0,
              let intVal = Int(exactly: value) else {
            return 0
        }
        return intVal
    }

    private static func formatTimestamp(_ epochMs: Int64, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date(timeIntervalSince1970: Double(epochMs) / 1_000.0))
    }
}
