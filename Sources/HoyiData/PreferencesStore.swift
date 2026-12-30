import CoreFoundation
import Foundation
import HoyiSession

public enum PreferenceValue: Equatable, Sendable {
    case string(String)
    case int(Int32)
    case long(Int64)
    case float(Float)
    case bool(Bool)
    case stringSet(Set<String>)
}

public enum PreferencesCodecError: Error, Equatable, Sendable {
    case malformedJSON
    case missingEntries
    case invalidKey(String)
    case duplicateKey(String)
    case invalidType(key: String, type: String)
    case invalidValue(key: String)
    case nonFiniteFloat(key: String)
    case outOfRange(key: String)
    case invalidGroupName(String)
    case persistenceFailed(String)
}

/// Wire-compatible JSON codec matching Android `AppBackupPreferencesCodec`:
/// `{"entries":[{"key":"...","type":"STRING|INT|LONG|FLOAT|BOOLEAN|STRING_SET","value":...}]}`.
public enum PreferencesCodec {
    private static let typeString = "STRING"
    private static let typeInt = "INT"
    private static let typeLong = "LONG"
    private static let typeFloat = "FLOAT"
    private static let typeBoolean = "BOOLEAN"
    private static let typeStringSet = "STRING_SET"

    public static func encode(_ entries: [String: PreferenceValue]) throws -> Data {
        var items: [[String: Any]] = []
        items.reserveCapacity(entries.count)

        for key in entries.keys.sorted() {
            guard !key.isEmpty else {
                throw PreferencesCodecError.invalidKey(key)
            }
            guard let raw = entries[key] else { continue }
            var row: [String: Any] = ["key": key]
            switch raw {
            case .string(let value):
                row["type"] = typeString
                row["value"] = value
            case .int(let value):
                row["type"] = typeInt
                row["value"] = NSNumber(value: value)
            case .long(let value):
                row["type"] = typeLong
                row["value"] = NSNumber(value: value)
            case .float(let value):
                guard value.isFinite else {
                    throw PreferencesCodecError.nonFiniteFloat(key: key)
                }
                row["type"] = typeFloat
                row["value"] = NSNumber(value: Double(value))
            case .bool(let value):
                row["type"] = typeBoolean
                row["value"] = value
            case .stringSet(let values):
                row["type"] = typeStringSet
                row["value"] = values.sorted()
            }
            items.append(row)
        }

        let root: [String: Any] = ["entries": items]
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    public static func decode(_ data: Data) throws -> [String: PreferenceValue] {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw PreferencesCodecError.malformedJSON
        }
        guard let root = parsed as? [String: Any] else {
            throw PreferencesCodecError.malformedJSON
        }
        guard let items = root["entries"] as? [Any] else {
            throw PreferencesCodecError.missingEntries
        }

        var result: [String: PreferenceValue] = [:]
        result.reserveCapacity(items.count)

        for item in items {
            guard let row = item as? [String: Any] else {
                throw PreferencesCodecError.malformedJSON
            }
            guard let key = row["key"] as? String, !key.isEmpty else {
                throw PreferencesCodecError.invalidKey((row["key"] as? String) ?? "")
            }
            guard result[key] == nil else {
                throw PreferencesCodecError.duplicateKey(key)
            }
            guard let type = row["type"] as? String else {
                throw PreferencesCodecError.invalidType(key: key, type: "")
            }
            guard let rawValue = row["value"] else {
                throw PreferencesCodecError.invalidValue(key: key)
            }

            switch type {
            case typeString:
                guard let value = rawValue as? String else {
                    throw PreferencesCodecError.invalidValue(key: key)
                }
                result[key] = .string(value)

            case typeInt:
                let number = try requireNumber(rawValue, key: key)
                let asInt64 = try exactInt64(number, key: key)
                guard let asInt32 = Int32(exactly: asInt64) else {
                    throw PreferencesCodecError.outOfRange(key: key)
                }
                result[key] = .int(asInt32)

            case typeLong:
                let number = try requireNumber(rawValue, key: key)
                let asInt64 = try exactInt64(number, key: key)
                result[key] = .long(asInt64)

            case typeFloat:
                let number = try requireNumber(rawValue, key: key)
                let asFloat = number.floatValue
                guard asFloat.isFinite else {
                    throw PreferencesCodecError.nonFiniteFloat(key: key)
                }
                result[key] = .float(asFloat)

            case typeBoolean:
                guard let number = rawValue as? NSNumber,
                      CFGetTypeID(number) == CFBooleanGetTypeID() else {
                    throw PreferencesCodecError.invalidValue(key: key)
                }
                result[key] = .bool(number.boolValue)

            case typeStringSet:
                guard let array = rawValue as? [Any] else {
                    throw PreferencesCodecError.invalidValue(key: key)
                }
                var set = Set<String>()
                set.reserveCapacity(array.count)
                for element in array {
                    guard let string = element as? String else {
                        throw PreferencesCodecError.invalidValue(key: key)
                    }
                    set.insert(string)
                }
                result[key] = .stringSet(set)

            default:
                throw PreferencesCodecError.invalidType(key: key, type: type)
            }
        }
        return result
    }

    private static func requireNumber(_ rawValue: Any, key: String) throws -> NSNumber {
        guard let number = rawValue as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw PreferencesCodecError.invalidValue(key: key)
        }
        return number
    }

    private static func exactInt64(_ number: NSNumber, key: String) throws -> Int64 {
        if CFNumberIsFloatType(number) {
            let asDouble = number.doubleValue
            guard asDouble.isFinite, let exact = Int64(exactly: asDouble) else {
                throw PreferencesCodecError.outOfRange(key: key)
            }
            return exact
        }
        return number.int64Value
    }
}

// MARK: - Typed Preference Models

public enum AppThemePalette: String, CaseIterable, Equatable, Sendable {
    case classic = "classic"
    case seaSalt = "sea-salt"
    case coffee = "coffee"
    case graphite = "graphite"

    public static func restore(_ key: String?) -> AppThemePalette {
        allCases.first(where: { $0.rawValue == key }) ?? .classic
    }
}

public enum AppInterfaceStyle: String, CaseIterable, Equatable, Sendable {
    case studio = "studio"
    case classic = "classic"

    public static func restore(_ key: String?) -> AppInterfaceStyle {
        allCases.first(where: { $0.rawValue == key }) ?? .studio
    }
}

public struct AppAppearance: Equatable, Sendable {
    public var dark: Bool
    public var palette: AppThemePalette
    public var interfaceStyle: AppInterfaceStyle

    public init(
        dark: Bool = false,
        palette: AppThemePalette = .classic,
        interfaceStyle: AppInterfaceStyle = .studio
    ) {
        self.dark = dark
        self.palette = palette
        self.interfaceStyle = interfaceStyle
    }
}

public enum AppFontSize: String, CaseIterable, Equatable, Sendable {
    case small = "small"
    case medium = "medium"
    case large = "large"

    public var scale: Float {
        switch self {
        case .small: return 0.9
        case .medium: return 1.0
        case .large: return 1.1
        }
    }

    public static func restore(_ key: String?) -> AppFontSize {
        allCases.first(where: { $0.rawValue == key }) ?? .medium
    }
}

public enum AppLanguage: String, CaseIterable, Equatable, Sendable {
    case chinese = "zh-Hans"
    case english = "en"

    public var legacyIndex: Int {
        switch self {
        case .chinese: return 0
        case .english: return 1
        }
    }

    public static func restore(_ tag: String?) -> AppLanguage {
        allCases.first(where: { $0.rawValue == tag }) ?? .chinese
    }
}

public enum TaskDestination: String, CaseIterable, Equatable, Sendable {
    case brew
    case curves
    case history
    case settings
    case beans
    case scale
}

public struct NavigationVisibility: Equatable, Sendable {
    public var showBeans: Bool
    public var showScale: Bool

    public init(showBeans: Bool = true, showScale: Bool = true) {
        self.showBeans = showBeans
        self.showScale = showScale
    }

    /// Only optional Beans and Scale destinations may be hidden; core 4 destinations stay visible.
    public func isVisible(_ destination: TaskDestination) -> Bool {
        switch destination {
        case .beans: return showBeans
        case .scale: return showScale
        case .brew, .curves, .history, .settings: return true
        }
    }
}

/// Device-local remembered Bluetooth identities and auto-connect preferences.
/// Persisted under the non-backed-up `"devices"` group; passwords remain exclusively in Keychain.
public struct RememberedDevicePreferences: Equatable, Sendable {
    public var coffeeAddress: String?
    public var coffeeName: String?
    public var coffeeAutoConnect: Bool
    public var scaleAddress: String?
    public var scaleName: String?
    public var scaleProtocolId: String?
    public var scaleAutoConnect: Bool

    public init(
        coffeeAddress: String? = nil,
        coffeeName: String? = nil,
        coffeeAutoConnect: Bool = true,
        scaleAddress: String? = nil,
        scaleName: String? = nil,
        scaleProtocolId: String? = nil,
        scaleAutoConnect: Bool = true
    ) {
        self.coffeeAddress = Self.normalized(coffeeAddress)
        self.coffeeName = Self.normalized(coffeeName)
        self.coffeeAutoConnect = coffeeAutoConnect
        self.scaleAddress = Self.normalized(scaleAddress)
        self.scaleName = Self.normalized(scaleName)
        self.scaleProtocolId = Self.normalized(scaleProtocolId)
        self.scaleAutoConnect = scaleAutoConnect
    }

    fileprivate static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

public enum PreferenceGroup: String, CaseIterable, Equatable, Sendable {
    // Core (4) — matching upstream AppBackupSpec.CORE_PREFERENCES
    case presets = "presets"
    case curves = "curves"
    case shotHistory = "shot_history"
    case machineLeverRecipes = "machine_lever_recipes"
    // App (19) — matching upstream AppBackupSpec.APP_PREFERENCES
    case appearance = "appearance"
    case appLanguage = "app_language"
    case appTypography = "app_typography"
    case navigationVisibility = "navigation_visibility"
    case pageBackground = "page_background"
    case shortcutStart = "shortcut_start"
    case extractionDock = "extraction_dock"
    case chartDisplay = "chart_display"
    case chartSeries = "chart_series"
    case brewFeedback = "brew_feedback"
    case scaleTool = "scale_tool"
    case shotPrintPreferences = "shot_print_preferences"
    case shotShareWorkbench = "shot_share_workbench"
    case curveShareWorkbench = "curve_share_workbench"
    case labelPrinterPreferences = "label_printer_preferences"
    case aiReasoning = "ai_reasoning"
    case beanshelfSyncPrefs = "beanshelf_sync_prefs"
    case todayBeanMenu = "today_bean_menu"
    case defaultBean = "default_bean"
}

/// Atomic typed-JSON preference store aligned with Android `AppBackupPreferencesCodec`.
public actor PreferencesStore {
    private static let groupNameRegex = try! NSRegularExpression(pattern: #"\A[a-z0-9_]+\z"#)

    public let preferencesDirectory: URL

    public init(sandbox: StorageSandbox) {
        self.preferencesDirectory = sandbox.preferencesDirectory.standardizedFileURL
    }

    public init(preferencesDirectory: URL) {
        self.preferencesDirectory = preferencesDirectory.standardizedFileURL
    }

    public func readEntries(group: PreferenceGroup) throws -> [String: PreferenceValue] {
        try readEntries(group: group.rawValue)
    }

    public func writeEntries(_ entries: [String: PreferenceValue], group: PreferenceGroup) throws {
        try writeEntries(entries, group: group.rawValue)
    }

    public func readEntries(group: String) throws -> [String: PreferenceValue] {
        let url = try fileURL(for: group)
        guard let data = try DurableFileStore.readData(at: url) else {
            return [:]
        }
        return try PreferencesCodec.decode(data)
    }

    public func writeEntries(_ entries: [String: PreferenceValue], group: String) throws {
        let url = try fileURL(for: group)
        let data = try PreferencesCodec.encode(entries)
        guard DurableFileStore.writeAtomicDurable(data: data, to: url) else {
            throw PreferencesCodecError.persistenceFailed("failed to write \(url.lastPathComponent)")
        }
    }

    // MARK: - Appearance (3-axis)

    public func readAppearance() throws -> AppAppearance {
        let entries = try readEntries(group: .appearance)
        let dark: Bool
        if case .bool(let flag) = entries["dark"] { dark = flag } else { dark = false }
        let paletteKey: String?
        if case .string(let key) = entries["palette"] { paletteKey = key } else { paletteKey = nil }
        let styleKey: String?
        if case .string(let key) = entries["interface_style"] { styleKey = key } else { styleKey = nil }
        return AppAppearance(
            dark: dark,
            palette: AppThemePalette.restore(paletteKey),
            interfaceStyle: AppInterfaceStyle.restore(styleKey)
        )
    }

    public func writeAppearance(_ value: AppAppearance) throws {
        try writeEntries([
            "dark": .bool(value.dark),
            "palette": .string(value.palette.rawValue),
            "interface_style": .string(value.interfaceStyle.rawValue),
        ], group: .appearance)
    }

    // MARK: - Font Size

    public func readFontSize() throws -> AppFontSize {
        let entries = try readEntries(group: .appTypography)
        if case .string(let key) = entries["size"] {
            return AppFontSize.restore(key)
        }
        return .medium
    }

    public func writeFontSize(_ value: AppFontSize) throws {
        try writeEntries(["size": .string(value.rawValue)], group: .appTypography)
    }

    // MARK: - Language

    public func readLanguage() throws -> AppLanguage {
        let entries = try readEntries(group: .appLanguage)
        if case .string(let tag) = entries["tag"] {
            return AppLanguage.restore(tag)
        }
        return .chinese
    }

    public func writeLanguage(_ value: AppLanguage) throws {
        try writeEntries(["tag": .string(value.rawValue)], group: .appLanguage)
    }

    // MARK: - Chart Display Adaptive Smoothing (PR #378 Pure-Display Toggle)

    public static let chartAdaptiveSmoothingKey = "adaptive_smoothing"

    public func readChartAdaptiveSmoothing() throws -> Bool {
        let entries = try readEntries(group: .chartDisplay)
        if case .bool(let flag) = entries[Self.chartAdaptiveSmoothingKey] {
            return flag
        }
        return true
    }

    public func writeChartAdaptiveSmoothing(_ enabled: Bool) throws {
        var entries = try readEntries(group: .chartDisplay)
        entries[Self.chartAdaptiveSmoothingKey] = .bool(enabled)
        try writeEntries(entries, group: .chartDisplay)
    }

    // MARK: - AI Reasoning Effort (Backed-Up PreferenceGroup.aiReasoning)

    public static let aiReasoningEffortKey = "effort"

    public func readAiReasoningEffortRaw() throws -> String? {
        let entries = try readEntries(group: .aiReasoning)
        if case .string(let raw) = entries[Self.aiReasoningEffortKey] {
            return raw
        }
        return nil
    }

    public func writeAiReasoningEffortRaw(_ raw: String) throws {
        var entries = try readEntries(group: .aiReasoning)
        entries[Self.aiReasoningEffortKey] = .string(raw)
        try writeEntries(entries, group: .aiReasoning)
    }

    // MARK: - Navigation Visibility

    public static let localDevicesGroup = "devices"

    public func readNavigationVisibility() throws -> NavigationVisibility {
        let entries = try readEntries(group: .navigationVisibility)
        let showBeans: Bool
        if case .bool(let flag) = entries["show_beans"] { showBeans = flag } else { showBeans = true }
        let showScale: Bool
        if case .bool(let flag) = entries["show_scale"] { showScale = flag } else { showScale = true }
        return NavigationVisibility(showBeans: showBeans, showScale: showScale)
    }

    public func writeNavigationVisibility(_ value: NavigationVisibility) throws {
        try writeEntries([
            "show_beans": .bool(value.showBeans),
            "show_scale": .bool(value.showScale),
        ], group: .navigationVisibility)
    }

    // MARK: - Remembered Local Devices (Excluded from Cross-Device Backup)

    public func readRememberedDevices() throws -> RememberedDevicePreferences {
        let entries = try readEntries(group: Self.localDevicesGroup)
        let coffeeAddress: String?
        if case .string(let raw) = entries["coffee_address"] { coffeeAddress = raw } else { coffeeAddress = nil }
        let coffeeName: String?
        if case .string(let raw) = entries["coffee_name"] { coffeeName = raw } else { coffeeName = nil }
        let coffeeAutoConnect: Bool
        if case .bool(let flag) = entries["coffee_auto_connect"] { coffeeAutoConnect = flag } else { coffeeAutoConnect = true }
        let scaleAddress: String?
        if case .string(let raw) = entries["scale_address"] { scaleAddress = raw } else { scaleAddress = nil }
        let scaleName: String?
        if case .string(let raw) = entries["scale_name"] { scaleName = raw } else { scaleName = nil }
        let scaleProtocolId: String?
        if case .string(let raw) = entries["scale_protocol"] { scaleProtocolId = raw } else { scaleProtocolId = nil }
        let scaleAutoConnect: Bool
        if case .bool(let flag) = entries["scale_auto_connect"] { scaleAutoConnect = flag } else { scaleAutoConnect = true }

        return RememberedDevicePreferences(
            coffeeAddress: coffeeAddress,
            coffeeName: coffeeName,
            coffeeAutoConnect: coffeeAutoConnect,
            scaleAddress: scaleAddress,
            scaleName: scaleName,
            scaleProtocolId: scaleProtocolId,
            scaleAutoConnect: scaleAutoConnect
        )
    }

    public func writeRememberedDevices(_ prefs: RememberedDevicePreferences) throws {
        var entries: [String: PreferenceValue] = [
            "coffee_auto_connect": .bool(prefs.coffeeAutoConnect),
            "scale_auto_connect": .bool(prefs.scaleAutoConnect),
        ]
        if let coffeeAddress = RememberedDevicePreferences.normalized(prefs.coffeeAddress) {
            entries["coffee_address"] = .string(coffeeAddress)
        }
        if let coffeeName = RememberedDevicePreferences.normalized(prefs.coffeeName) {
            entries["coffee_name"] = .string(coffeeName)
        }
        if let scaleAddress = RememberedDevicePreferences.normalized(prefs.scaleAddress) {
            entries["scale_address"] = .string(scaleAddress)
        }
        if let scaleName = RememberedDevicePreferences.normalized(prefs.scaleName) {
            entries["scale_name"] = .string(scaleName)
        }
        if let scaleProtocolId = RememberedDevicePreferences.normalized(prefs.scaleProtocolId) {
            entries["scale_protocol"] = .string(scaleProtocolId)
        }
        try writeEntries(entries, group: Self.localDevicesGroup)
    }

    // MARK: - Curve Selection Migration

    /// One-way migration from legacy `presets.active_curve_id` to `curves.selected`.
    /// Never overwrites an existing non-empty `curves.selected`, and removes the legacy key
    /// only after `curves.selected` has been durably persisted.
    @discardableResult
    public func migrateLegacyActiveCurveIfNeeded() throws -> String? {
        var curvesEntries = try readEntries(group: .curves)
        if case .string(let existing) = curvesEntries["selected"],
           !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existing
        }
        var presetsEntries = try readEntries(group: .presets)
        guard case .string(let legacy) = presetsEntries["active_curve_id"] else {
            return nil
        }
        let trimmed = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        curvesEntries["selected"] = .string(trimmed)
        try writeEntries(curvesEntries, group: .curves)
        presetsEntries.removeValue(forKey: "active_curve_id")
        try writeEntries(presetsEntries, group: .presets)
        return trimmed
    }

    private func fileURL(for group: String) throws -> URL {
        let range = NSRange(group.startIndex..<group.endIndex, in: group)
        guard !group.isEmpty,
              Self.groupNameRegex.firstMatch(in: group, options: [], range: range) != nil else {
            throw PreferencesCodecError.invalidGroupName(group)
        }
        return preferencesDirectory.appendingPathComponent("\(group).json")
    }
}
