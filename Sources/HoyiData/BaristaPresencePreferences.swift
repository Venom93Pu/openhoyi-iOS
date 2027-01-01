import Foundation

public enum PreheatReadyAlertMode: String, CaseIterable, Equatable, Hashable, Sendable {
    case off = "off"
    case chime = "chime"
    case chimeVoice = "chime_voice"

    public static func restore(_ rawValue: String?) -> PreheatReadyAlertMode {
        guard let rawValue else { return .chime }
        return Self(rawValue: rawValue) ?? .chime
    }
}

public enum BrewAcousticRadarMode: String, CaseIterable, Equatable, Hashable, Sendable {
    case off = "off"
    case keyEvents = "key_events"
    case full = "full"

    public static func restore(_ rawValue: String?) -> BrewAcousticRadarMode {
        guard let rawValue else { return .keyEvents }
        return Self(rawValue: rawValue) ?? .keyEvents
    }
}

public enum CupWakeDestination: String, CaseIterable, Equatable, Hashable, Sendable {
    case home = "home"
    case extraction = "extraction"

    public static func restore(_ rawValue: String?) -> CupWakeDestination {
        guard let rawValue else { return .home }
        return Self(rawValue: rawValue) ?? .home
    }
}

/// Device-local barista presence, preheat alert, acoustic radar, and OLED standby settings.
/// Persisted outside the 23-group cross-device backup schema under `"barista_presence_v1"`.
public struct BaristaPresenceSettings: Equatable, Hashable, Sendable {
    public static let allowedPreheatSoakMinutes: [Int] = [0, 5, 8, 10]
    public static let allowedBarStandbyDimAfterMinutes: [Int] = [0, 3, 5, 10, 15]

    public var preheatSoakMinutes: Int
    public var preheatReadyAlertMode: PreheatReadyAlertMode
    public var brewAcousticRadarMode: BrewAcousticRadarMode
    public var barStandbyDimAfterMinutes: Int
    public var barStandbyCupWakeEnabled: Bool
    public var barStandbyCupWakeDestination: CupWakeDestination

    public init(
        preheatSoakMinutes: Int = 0,
        preheatReadyAlertMode: PreheatReadyAlertMode = .chime,
        brewAcousticRadarMode: BrewAcousticRadarMode = .keyEvents,
        barStandbyDimAfterMinutes: Int = 5,
        barStandbyCupWakeEnabled: Bool = true,
        barStandbyCupWakeDestination: CupWakeDestination = .home
    ) {
        self.preheatSoakMinutes = Self.sanitizePreheatSoakMinutes(preheatSoakMinutes)
        self.preheatReadyAlertMode = preheatReadyAlertMode
        self.brewAcousticRadarMode = brewAcousticRadarMode
        self.barStandbyDimAfterMinutes = Self.sanitizeBarStandbyDimAfterMinutes(barStandbyDimAfterMinutes)
        self.barStandbyCupWakeEnabled = barStandbyCupWakeEnabled
        self.barStandbyCupWakeDestination = barStandbyCupWakeDestination
    }

    public static func sanitizePreheatSoakMinutes(_ value: Int) -> Int {
        allowedPreheatSoakMinutes.contains(value) ? value : 0
    }

    public static func sanitizeBarStandbyDimAfterMinutes(_ value: Int) -> Int {
        allowedBarStandbyDimAfterMinutes.contains(value) ? value : 5
    }

    public func sanitized() -> BaristaPresenceSettings {
        BaristaPresenceSettings(
            preheatSoakMinutes: Self.sanitizePreheatSoakMinutes(preheatSoakMinutes),
            preheatReadyAlertMode: preheatReadyAlertMode,
            brewAcousticRadarMode: brewAcousticRadarMode,
            barStandbyDimAfterMinutes: Self.sanitizeBarStandbyDimAfterMinutes(barStandbyDimAfterMinutes),
            barStandbyCupWakeEnabled: barStandbyCupWakeEnabled,
            barStandbyCupWakeDestination: barStandbyCupWakeDestination
        )
    }
}

/// Device-local 3-zone EMA boiler heating slope profile (`<55°C`, `55..<80°C`, `>=80°C`).
/// Persisted outside the 23-group cross-device backup schema under `"preheat_slope_v1"`.
public struct PreheatSlopeProfile: Equatable, Hashable, Sendable {
    public static let defaultLowZoneRateCPerMin: Double = 12.0
    public static let defaultMidZoneRateCPerMin: Double = 15.0
    public static let defaultHighZoneRateCPerMin: Double = 8.0
    public static let rateBounds: ClosedRange<Double> = 2.0...40.0
    public static let defaultPrior = PreheatSlopeProfile()

    public var lowZoneRateCPerMin: Double
    public var midZoneRateCPerMin: Double
    public var highZoneRateCPerMin: Double
    public var lowSamples: Int
    public var midSamples: Int
    public var highSamples: Int

    public init(
        lowZoneRateCPerMin: Double = 12.0,
        midZoneRateCPerMin: Double = 15.0,
        highZoneRateCPerMin: Double = 8.0,
        lowSamples: Int = 0,
        midSamples: Int = 0,
        highSamples: Int = 0
    ) {
        self.lowZoneRateCPerMin = Self.clampRate(lowZoneRateCPerMin, fallback: Self.defaultLowZoneRateCPerMin)
        self.midZoneRateCPerMin = Self.clampRate(midZoneRateCPerMin, fallback: Self.defaultMidZoneRateCPerMin)
        self.highZoneRateCPerMin = Self.clampRate(highZoneRateCPerMin, fallback: Self.defaultHighZoneRateCPerMin)
        self.lowSamples = max(0, lowSamples)
        self.midSamples = max(0, midSamples)
        self.highSamples = max(0, highSamples)
    }

    public static func clampRate(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, rateBounds.lowerBound), rateBounds.upperBound)
    }

    public func sanitized() -> PreheatSlopeProfile {
        PreheatSlopeProfile(
            lowZoneRateCPerMin: Self.clampRate(lowZoneRateCPerMin, fallback: Self.defaultLowZoneRateCPerMin),
            midZoneRateCPerMin: Self.clampRate(midZoneRateCPerMin, fallback: Self.defaultMidZoneRateCPerMin),
            highZoneRateCPerMin: Self.clampRate(highZoneRateCPerMin, fallback: Self.defaultHighZoneRateCPerMin),
            lowSamples: max(0, lowSamples),
            midSamples: max(0, midSamples),
            highSamples: max(0, highSamples)
        )
    }
}

/// Sandbox-isolated, device-local preference store for v0.11.0 barista presence settings
/// (`"barista_presence_v1"`) and 3-zone preheat slope learning (`"preheat_slope_v1"`).
///
/// Neither group is included in `PreferenceGroup` (23 Android-compatible groups) or `AppBackupSpec.allPreferences`.
public final class BaristaPresencePreferencesStore: Sendable {
    public static let settingsGroupName = "barista_presence_v1"
    public static let slopeGroupName = "preheat_slope_v1"

    public static let keyPreheatSoakMinutes = "preheat_soak_minutes"
    public static let keyPreheatReadyAlertMode = "preheat_ready_alert_mode"
    public static let keyBrewAcousticRadarMode = "brew_acoustic_radar_mode"
    public static let keyBarStandbyDimAfterMinutes = "bar_standby_dim_after_minutes"
    public static let keyBarStandbyCupWakeEnabled = "bar_standby_cup_wake_enabled"
    public static let keyBarStandbyCupWakeDestination = "bar_standby_cup_wake_destination"

    public static let keyLowZoneRateCPerMin = "low_zone_rate_c_per_min"
    public static let keyMidZoneRateCPerMin = "mid_zone_rate_c_per_min"
    public static let keyHighZoneRateCPerMin = "high_zone_rate_c_per_min"
    public static let keyLowSamples = "low_samples"
    public static let keyMidSamples = "mid_samples"
    public static let keyHighSamples = "high_samples"

    private let preferences: PreferencesStore

    public init(preferences: PreferencesStore) {
        self.preferences = preferences
    }

    public convenience init(sandbox: StorageSandbox) {
        self.init(preferences: PreferencesStore(sandbox: sandbox))
    }

    public func loadSettings() async -> BaristaPresenceSettings {
        let entries: [String: PreferenceValue]
        do {
            entries = try await preferences.readEntries(group: Self.settingsGroupName)
        } catch {
            return BaristaPresenceSettings()
        }

        let soakMinutes = Self.decodeInt(entries[Self.keyPreheatSoakMinutes])
            .map(BaristaPresenceSettings.sanitizePreheatSoakMinutes) ?? 0
        let readyAlertMode = PreheatReadyAlertMode.restore(Self.decodeString(entries[Self.keyPreheatReadyAlertMode]))
        let radarMode = BrewAcousticRadarMode.restore(Self.decodeString(entries[Self.keyBrewAcousticRadarMode]))
        let dimAfterMinutes = Self.decodeInt(entries[Self.keyBarStandbyDimAfterMinutes])
            .map(BaristaPresenceSettings.sanitizeBarStandbyDimAfterMinutes) ?? 5
        let cupWakeEnabled = Self.decodeBool(entries[Self.keyBarStandbyCupWakeEnabled]) ?? true
        let cupWakeDestination = CupWakeDestination.restore(
            Self.decodeString(entries[Self.keyBarStandbyCupWakeDestination])
        )

        return BaristaPresenceSettings(
            preheatSoakMinutes: soakMinutes,
            preheatReadyAlertMode: readyAlertMode,
            brewAcousticRadarMode: radarMode,
            barStandbyDimAfterMinutes: dimAfterMinutes,
            barStandbyCupWakeEnabled: cupWakeEnabled,
            barStandbyCupWakeDestination: cupWakeDestination
        )
    }

    public func saveSettings(_ settings: BaristaPresenceSettings) async throws {
        let clean = settings.sanitized()
        let entries: [String: PreferenceValue] = [
            Self.keyPreheatSoakMinutes: .int(Int32(clamping: clean.preheatSoakMinutes)),
            Self.keyPreheatReadyAlertMode: .string(clean.preheatReadyAlertMode.rawValue),
            Self.keyBrewAcousticRadarMode: .string(clean.brewAcousticRadarMode.rawValue),
            Self.keyBarStandbyDimAfterMinutes: .int(Int32(clamping: clean.barStandbyDimAfterMinutes)),
            Self.keyBarStandbyCupWakeEnabled: .bool(clean.barStandbyCupWakeEnabled),
            Self.keyBarStandbyCupWakeDestination: .string(clean.barStandbyCupWakeDestination.rawValue),
        ]
        try await preferences.writeEntries(entries, group: Self.settingsGroupName)
    }

    public func loadSlopeProfile() async -> PreheatSlopeProfile {
        let entries: [String: PreferenceValue]
        do {
            entries = try await preferences.readEntries(group: Self.slopeGroupName)
        } catch {
            return .defaultPrior
        }

        let lowRate = Self.decodeRate(
            entries[Self.keyLowZoneRateCPerMin],
            fallback: PreheatSlopeProfile.defaultLowZoneRateCPerMin
        )
        let midRate = Self.decodeRate(
            entries[Self.keyMidZoneRateCPerMin],
            fallback: PreheatSlopeProfile.defaultMidZoneRateCPerMin
        )
        let highRate = Self.decodeRate(
            entries[Self.keyHighZoneRateCPerMin],
            fallback: PreheatSlopeProfile.defaultHighZoneRateCPerMin
        )
        let lowSamples = max(0, Self.decodeInt(entries[Self.keyLowSamples]) ?? 0)
        let midSamples = max(0, Self.decodeInt(entries[Self.keyMidSamples]) ?? 0)
        let highSamples = max(0, Self.decodeInt(entries[Self.keyHighSamples]) ?? 0)

        return PreheatSlopeProfile(
            lowZoneRateCPerMin: lowRate,
            midZoneRateCPerMin: midRate,
            highZoneRateCPerMin: highRate,
            lowSamples: lowSamples,
            midSamples: midSamples,
            highSamples: highSamples
        )
    }

    public func saveSlopeProfile(_ profile: PreheatSlopeProfile) async throws {
        let clean = profile.sanitized()
        let entries: [String: PreferenceValue] = [
            Self.keyLowZoneRateCPerMin: .string(String(clean.lowZoneRateCPerMin)),
            Self.keyMidZoneRateCPerMin: .string(String(clean.midZoneRateCPerMin)),
            Self.keyHighZoneRateCPerMin: .string(String(clean.highZoneRateCPerMin)),
            Self.keyLowSamples: .int(Int32(clamping: clean.lowSamples)),
            Self.keyMidSamples: .int(Int32(clamping: clean.midSamples)),
            Self.keyHighSamples: .int(Int32(clamping: clean.highSamples)),
        ]
        try await preferences.writeEntries(entries, group: Self.slopeGroupName)
    }

    // MARK: - Private Decoders

    private static func decodeString(_ value: PreferenceValue?) -> String? {
        if case .string(let raw) = value {
            return raw
        }
        return nil
    }

    private static func decodeBool(_ value: PreferenceValue?) -> Bool? {
        if case .bool(let flag) = value {
            return flag
        }
        return nil
    }

    private static func decodeInt(_ value: PreferenceValue?) -> Int? {
        switch value {
        case .int(let raw):
            return Int(raw)
        case .long(let raw):
            return Int(exactly: raw)
        default:
            return nil
        }
    }

    private static func decodeRate(_ value: PreferenceValue?, fallback: Double) -> Double {
        let parsed: Double?
        switch value {
        case .string(let raw):
            parsed = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        case .float(let raw):
            parsed = Double(raw)
        case .int(let raw):
            parsed = Double(raw)
        case .long(let raw):
            parsed = Double(raw)
        default:
            parsed = nil
        }
        guard let parsed else { return fallback }
        return PreheatSlopeProfile.clampRate(parsed, fallback: fallback)
    }
}
