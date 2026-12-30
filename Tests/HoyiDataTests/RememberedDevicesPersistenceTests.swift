import Foundation
import Testing
@testable import HoyiData

@Suite("M4 Remembered Devices Local Persistence & Backup Exclusion")
struct RememberedDevicesPersistenceTests {
    private func makeTempDir(prefix: String = "hoyi-m4-devices") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("rememberedDevicesDefaultsAndRoundTrip")
    func rememberedDevicesDefaultsAndRoundTrip() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PreferencesStore(preferencesDirectory: dir)

        // Empty store defaults to nil identities and auto-connect enabled for both roles.
        let initial = try await store.readRememberedDevices()
        #expect(initial == RememberedDevicePreferences())
        #expect(initial.coffeeAddress == nil)
        #expect(initial.coffeeName == nil)
        #expect(initial.coffeeAutoConnect == true)
        #expect(initial.scaleAddress == nil)
        #expect(initial.scaleName == nil)
        #expect(initial.scaleProtocolId == nil)
        #expect(initial.scaleAutoConnect == true)

        // Full round-trip with synthetic fixture UUIDs.
        let sample = RememberedDevicePreferences(
            coffeeAddress: "00000000-0000-4000-8000-000000000001",
            coffeeName: "HOYI-Fixture",
            coffeeAutoConnect: true,
            scaleAddress: "00000000-0000-4000-8000-000000000002",
            scaleName: "Bookoo Mini Fixture",
            scaleProtocolId: "bookoo",
            scaleAutoConnect: false
        )
        try await store.writeRememberedDevices(sample)

        let restored = try await store.readRememberedDevices()
        #expect(restored == sample)

        // Confirm raw JSON stays under local "devices" group and never stores any password key.
        let rawEntries = try await store.readEntries(group: PreferencesStore.localDevicesGroup)
        #expect(rawEntries["coffee_address"] == .string("00000000-0000-4000-8000-000000000001"))
        #expect(rawEntries["scale_protocol"] == .string("bookoo"))
        #expect(rawEntries["password"] == nil)
        #expect(rawEntries["coffee_password"] == nil)
    }

    @Test("clearingIndividualDevicesAndNormalizingWhitespace")
    func clearingIndividualDevicesAndNormalizingWhitespace() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PreferencesStore(preferencesDirectory: dir)

        let initial = RememberedDevicePreferences(
            coffeeAddress: "  00000000-0000-4000-8000-000000000011  ",
            coffeeName: "  HOYI-Bar  ",
            coffeeAutoConnect: false,
            scaleAddress: "00000000-0000-4000-8000-000000000022",
            scaleName: "Acaia Fixture",
            scaleProtocolId: "acaia_pyxis",
            scaleAutoConnect: true
        )
        try await store.writeRememberedDevices(initial)

        // Clear coffee device via empty/whitespace strings while keeping scale intact.
        var forgetCoffee = try await store.readRememberedDevices()
        forgetCoffee.coffeeAddress = "   "
        forgetCoffee.coffeeName = ""
        try await store.writeRememberedDevices(forgetCoffee)

        let afterCoffeeCleared = try await store.readRememberedDevices()
        #expect(afterCoffeeCleared.coffeeAddress == nil)
        #expect(afterCoffeeCleared.coffeeName == nil)
        #expect(afterCoffeeCleared.coffeeAutoConnect == false)
        #expect(afterCoffeeCleared.scaleAddress == "00000000-0000-4000-8000-000000000022")
        #expect(afterCoffeeCleared.scaleName == "Acaia Fixture")
        #expect(afterCoffeeCleared.scaleProtocolId == "acaia_pyxis")
        #expect(afterCoffeeCleared.scaleAutoConnect == true)

        // Clear scale device as well.
        var forgetScale = afterCoffeeCleared
        forgetScale.scaleAddress = nil
        forgetScale.scaleName = " "
        forgetScale.scaleProtocolId = ""
        try await store.writeRememberedDevices(forgetScale)

        let afterBothCleared = try await store.readRememberedDevices()
        #expect(afterBothCleared.scaleAddress == nil)
        #expect(afterBothCleared.scaleName == nil)
        #expect(afterBothCleared.scaleProtocolId == nil)
        #expect(afterBothCleared.scaleAutoConnect == true)
    }

    @Test("localDevicesGroupIsExcludedFromBackupSpecAndPreferenceGroupRemains23")
    func localDevicesGroupIsExcludedFromBackupSpecAndPreferenceGroupRemains23() {
        #expect(PreferenceGroup.allCases.count == 23)
        #expect(AppBackupSpec.allPreferences.count == 23)
        #expect(!AppBackupSpec.allPreferences.contains(PreferencesStore.localDevicesGroup))
        #expect(!AppBackupSpec.allPreferences.contains("devices"))
        #expect(AppBackupSpec.excludedArtifacts.contains("devices"))
    }
}
