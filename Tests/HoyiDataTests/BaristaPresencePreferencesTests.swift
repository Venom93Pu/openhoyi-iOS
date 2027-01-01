import Foundation
import Testing
@testable import HoyiData

@Suite("v0.11.0 Device-Local Barista Presence Preferences & 3-Zone Preheat Slope Store")
struct BaristaPresencePreferencesTests {
    private func makeTempDir(prefix: String = "v011-barista-presence") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    @Test("defaultSettingsMatchApprovedSpec")
    func defaultSettingsMatchApprovedSpec() async throws {
        let base = try makeTempDir(prefix: "v011-defaults")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let store = BaristaPresencePreferencesStore(preferences: PreferencesStore(sandbox: sandbox))
        let settings = await store.loadSettings()

        #expect(settings == BaristaPresenceSettings())
        #expect(settings.preheatSoakMinutes == 0)
        #expect(settings.preheatReadyAlertMode == .chime)
        #expect(settings.brewAcousticRadarMode == .keyEvents)
        #expect(settings.barStandbyDimAfterMinutes == 5)
        #expect(settings.barStandbyCupWakeEnabled == true)
        #expect(settings.barStandbyCupWakeDestination == .home)

        let slope = await store.loadSlopeProfile()
        #expect(slope == PreheatSlopeProfile.defaultPrior)
        #expect(slope.lowZoneRateCPerMin == 12.0)
        #expect(slope.midZoneRateCPerMin == 15.0)
        #expect(slope.highZoneRateCPerMin == 8.0)
        #expect(slope.lowSamples == 0)
        #expect(slope.midSamples == 0)
        #expect(slope.highSamples == 0)
        #expect(PreheatSlopeProfile.rateBounds == 2.0...40.0)

        #expect(PreheatReadyAlertMode.off.rawValue == "off")
        #expect(PreheatReadyAlertMode.chime.rawValue == "chime")
        #expect(PreheatReadyAlertMode.chimeVoice.rawValue == "chime_voice")
        #expect(BrewAcousticRadarMode.off.rawValue == "off")
        #expect(BrewAcousticRadarMode.keyEvents.rawValue == "key_events")
        #expect(BrewAcousticRadarMode.full.rawValue == "full")
        #expect(CupWakeDestination.home.rawValue == "home")
        #expect(CupWakeDestination.extraction.rawValue == "extraction")
    }

    @Test("roundTripSettingsAndInvalidValueFallback")
    func roundTripSettingsAndInvalidValueFallback() async throws {
        let base = try makeTempDir(prefix: "v011-settings-rt")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let preferences = PreferencesStore(sandbox: sandbox)
        let store = BaristaPresencePreferencesStore(preferences: preferences)

        // Valid custom settings round-trip cleanly.
        let custom = BaristaPresenceSettings(
            preheatSoakMinutes: 8,
            preheatReadyAlertMode: .chimeVoice,
            brewAcousticRadarMode: .full,
            barStandbyDimAfterMinutes: 10,
            barStandbyCupWakeEnabled: false,
            barStandbyCupWakeDestination: .extraction
        )
        try await store.saveSettings(custom)
        #expect(await store.loadSettings() == custom)

        // Every allowlisted soak and dim option persists intact.
        for soak in [0, 5, 8, 10] {
            for dim in [0, 3, 5, 10, 15] {
                let candidate = BaristaPresenceSettings(
                    preheatSoakMinutes: soak,
                    preheatReadyAlertMode: .off,
                    brewAcousticRadarMode: .off,
                    barStandbyDimAfterMinutes: dim,
                    barStandbyCupWakeEnabled: true,
                    barStandbyCupWakeDestination: .home
                )
                try await store.saveSettings(candidate)
                #expect(await store.loadSettings() == candidate)
            }
        }

        // Mutated out-of-allowlist values are sanitized on save as well.
        var mutated = custom
        mutated.preheatSoakMinutes = 99
        mutated.barStandbyDimAfterMinutes = 7
        try await store.saveSettings(mutated)
        let afterSanitizedSave = await store.loadSettings()
        #expect(afterSanitizedSave.preheatSoakMinutes == 0)
        #expect(afterSanitizedSave.barStandbyDimAfterMinutes == 5)
        #expect(afterSanitizedSave.preheatReadyAlertMode == .chimeVoice)
        #expect(afterSanitizedSave.brewAcousticRadarMode == .full)
        #expect(afterSanitizedSave.barStandbyCupWakeEnabled == false)
        #expect(afterSanitizedSave.barStandbyCupWakeDestination == .extraction)

        // Corrupt / out-of-allowlist raw entries fall back gracefully to defaults without throwing.
        try await preferences.writeEntries([
            "preheat_soak_minutes": .int(99),
            "preheat_ready_alert_mode": .string("unknown_alert"),
            "brew_acoustic_radar_mode": .string("ultra_radar"),
            "bar_standby_dim_after_minutes": .int(7),
            "bar_standby_cup_wake_enabled": .string("not_a_bool"),
            "bar_standby_cup_wake_destination": .string("invalid_screen"),
        ], group: BaristaPresencePreferencesStore.settingsGroupName)

        let fallback = await store.loadSettings()
        #expect(fallback == BaristaPresenceSettings())

        // Corrupt JSON file on disk also falls back cleanly to defaults without throwing.
        let rawURL = sandbox.preferencesDirectory
            .appendingPathComponent("\(BaristaPresencePreferencesStore.settingsGroupName).json")
        try Data("{corrupt-json".utf8).write(to: rawURL, options: .atomic)
        #expect(await store.loadSettings() == BaristaPresenceSettings())
    }

    @Test("roundTripSlopeProfileClampsToValidBounds")
    func roundTripSlopeProfileClampsToValidBounds() async throws {
        let base = try makeTempDir(prefix: "v011-slope-rt")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()

        let preferences = PreferencesStore(sandbox: sandbox)
        let store = BaristaPresencePreferencesStore(preferences: preferences)

        // Valid 3-zone EMA slopes + sample counts round-trip with exact Double precision.
        let learned = PreheatSlopeProfile(
            lowZoneRateCPerMin: 13.4,
            midZoneRateCPerMin: 16.25,
            highZoneRateCPerMin: 9.8,
            lowSamples: 3,
            midSamples: 7,
            highSamples: 2
        )
        try await store.saveSlopeProfile(learned)
        #expect(await store.loadSlopeProfile() == learned)

        // Out-of-range rates and NaN clamp/fallback safely on save (including post-init mutations).
        var dirty = learned
        dirty.lowZoneRateCPerMin = 0.1
        dirty.midZoneRateCPerMin = 99.0
        dirty.highZoneRateCPerMin = .nan
        dirty.lowSamples = -4
        dirty.midSamples = -1
        dirty.highSamples = 5
        try await store.saveSlopeProfile(dirty)

        let clampedAfterSave = await store.loadSlopeProfile()
        #expect(clampedAfterSave.lowZoneRateCPerMin == 2.0)
        #expect(clampedAfterSave.midZoneRateCPerMin == 40.0)
        #expect(clampedAfterSave.highZoneRateCPerMin == PreheatSlopeProfile.defaultPrior.highZoneRateCPerMin)
        #expect(PreheatSlopeProfile.rateBounds.contains(clampedAfterSave.lowZoneRateCPerMin))
        #expect(PreheatSlopeProfile.rateBounds.contains(clampedAfterSave.midZoneRateCPerMin))
        #expect(PreheatSlopeProfile.rateBounds.contains(clampedAfterSave.highZoneRateCPerMin))
        #expect(clampedAfterSave.lowSamples == 0)
        #expect(clampedAfterSave.midSamples == 0)
        #expect(clampedAfterSave.highSamples == 5)

        // Out-of-range raw entries on disk (including float bounds, string NaN, infinity) clamp/fallback on load.
        try await preferences.writeEntries([
            "low_zone_rate_c_per_min": .float(0.1),
            "mid_zone_rate_c_per_min": .float(99.0),
            "high_zone_rate_c_per_min": .string("NaN"),
            "low_samples": .int(-10),
            "mid_samples": .int(4),
            "high_samples": .string("bad"),
        ], group: BaristaPresencePreferencesStore.slopeGroupName)

        let clampedAfterRawLoad = await store.loadSlopeProfile()
        #expect(clampedAfterRawLoad.lowZoneRateCPerMin == 2.0)
        #expect(clampedAfterRawLoad.midZoneRateCPerMin == 40.0)
        #expect(clampedAfterRawLoad.highZoneRateCPerMin == PreheatSlopeProfile.defaultPrior.highZoneRateCPerMin)
        #expect(clampedAfterRawLoad.lowSamples == 0)
        #expect(clampedAfterRawLoad.midSamples == 4)
        #expect(clampedAfterRawLoad.highSamples == 0)

        // Non-finite infinities also fall back safely within bounds.
        try await preferences.writeEntries([
            "low_zone_rate_c_per_min": .string("inf"),
            "mid_zone_rate_c_per_min": .string("-inf"),
            "high_zone_rate_c_per_min": .string("not-a-number"),
        ], group: BaristaPresencePreferencesStore.slopeGroupName)
        let nonFiniteFallback = await store.loadSlopeProfile()
        #expect(nonFiniteFallback == PreheatSlopeProfile.defaultPrior)

        // Corrupt JSON file on disk falls back cleanly to defaultPrior.
        let rawURL = sandbox.preferencesDirectory
            .appendingPathComponent("\(BaristaPresencePreferencesStore.slopeGroupName).json")
        try Data("not-json".utf8).write(to: rawURL, options: .atomic)
        #expect(await store.loadSlopeProfile() == PreheatSlopeProfile.defaultPrior)
    }

    @Test("sandboxIsolationAndBackupGroupInvariant")
    func sandboxIsolationAndBackupGroupInvariant() async throws {
        // 23-group Android-compatible PreferenceGroup and AppBackupSpec contract must remain untouched.
        #expect(PreferenceGroup.allCases.count == 23)
        #expect(AppBackupSpec.allPreferences.count == 23)
        #expect(Set(AppBackupSpec.allPreferences) == Set(PreferenceGroup.allCases.map(\.rawValue)))
        #expect(BaristaPresencePreferencesStore.settingsGroupName == "barista_presence_v1")
        #expect(BaristaPresencePreferencesStore.slopeGroupName == "preheat_slope_v1")
        #expect(!AppBackupSpec.allPreferences.contains(BaristaPresencePreferencesStore.settingsGroupName))
        #expect(!AppBackupSpec.allPreferences.contains(BaristaPresencePreferencesStore.slopeGroupName))
        #expect(!AppBackupSpec.isAllowedArchivePath("prefs/\(BaristaPresencePreferencesStore.settingsGroupName).json"))
        #expect(!AppBackupSpec.isAllowedArchivePath("prefs/\(BaristaPresencePreferencesStore.slopeGroupName).json"))

        // Live and Mock sandboxes remain strictly isolated.
        let base = try makeTempDir(prefix: "v011-sandbox-iso")
        defer { try? FileManager.default.removeItem(at: base) }

        let liveSandbox = StorageSandbox(mode: .live, baseDirectory: base)
        let mockSandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try liveSandbox.prepareDirectories()
        try mockSandbox.prepareDirectories()

        let liveStore = BaristaPresencePreferencesStore(preferences: PreferencesStore(sandbox: liveSandbox))
        let mockStore = BaristaPresencePreferencesStore(preferences: PreferencesStore(sandbox: mockSandbox))

        let liveSettings = BaristaPresenceSettings(
            preheatSoakMinutes: 10,
            preheatReadyAlertMode: .chimeVoice,
            brewAcousticRadarMode: .full,
            barStandbyDimAfterMinutes: 3,
            barStandbyCupWakeEnabled: true,
            barStandbyCupWakeDestination: .extraction
        )
        let liveSlope = PreheatSlopeProfile(
            lowZoneRateCPerMin: 14.5,
            midZoneRateCPerMin: 17.2,
            highZoneRateCPerMin: 9.1,
            lowSamples: 5,
            midSamples: 6,
            highSamples: 4
        )
        try await liveStore.saveSettings(liveSettings)
        try await liveStore.saveSlopeProfile(liveSlope)

        // Mock sandbox must not see live data.
        #expect(await mockStore.loadSettings() == BaristaPresenceSettings())
        #expect(await mockStore.loadSlopeProfile() == PreheatSlopeProfile.defaultPrior)

        // Writing mock data must not affect live data.
        let mockSettings = BaristaPresenceSettings(
            preheatSoakMinutes: 5,
            preheatReadyAlertMode: .off,
            brewAcousticRadarMode: .off,
            barStandbyDimAfterMinutes: 15,
            barStandbyCupWakeEnabled: false,
            barStandbyCupWakeDestination: .home
        )
        let mockSlope = PreheatSlopeProfile(
            lowZoneRateCPerMin: 10.2,
            midZoneRateCPerMin: 11.8,
            highZoneRateCPerMin: 6.4,
            lowSamples: 1,
            midSamples: 2,
            highSamples: 3
        )
        try await mockStore.saveSettings(mockSettings)
        try await mockStore.saveSlopeProfile(mockSlope)

        #expect(await liveStore.loadSettings() == liveSettings)
        #expect(await liveStore.loadSlopeProfile() == liveSlope)
        #expect(await mockStore.loadSettings() == mockSettings)
        #expect(await mockStore.loadSlopeProfile() == mockSlope)

        // Verify backup archive export excludes both device-local groups.
        let archiveURL = liveSandbox.exportsDirectory.appendingPathComponent("v011-local-exclusion.zip")
        let backupEngine = AppBackupEngine(sandbox: liveSandbox)
        let manifest = try await backupEngine.exportBackup(
            kind: .manual,
            appInfo: AppBackupAppInfo(versionName: "0.11.0", versionCode: 11, buildType: "live"),
            to: archiveURL
        )
        let exportedPaths = Set(manifest.entries.map(\.path))
        #expect(!exportedPaths.contains("prefs/\(BaristaPresencePreferencesStore.settingsGroupName).json"))
        #expect(!exportedPaths.contains("prefs/\(BaristaPresencePreferencesStore.slopeGroupName).json"))
    }
}
