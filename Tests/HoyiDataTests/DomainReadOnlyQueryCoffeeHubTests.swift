import Foundation
import Testing
@testable import HoyiData

@Suite("Task 3.2: DomainReadOnlyQuery CoffeeHub Lab, Roast & Freeze-Paused Serialization")
struct DomainReadOnlyQueryCoffeeHubTests {
    private func parseJSON(_ raw: String) throws -> [String: Any] {
        let data = try #require(raw.data(using: .utf8))
        let obj = try JSONSerialization.jsonObject(with: data, options: [])
        return try #require(obj as? [String: Any])
    }

    private func makeTempDir(prefix: String = "droq-coffeehub") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    @Test("beanDetailAndBeansSerializeExactLabRoastAndFreezeKeysWithAgtronBackfill")
    func beanDetailAndBeansSerializeExactLabRoastAndFreezeKeysWithAgtronBackfill() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: tempDir)
        try sandbox.prepareDirectories()

        let roastDay = try #require(BeanCalendarDay.parseISO("2027-01-01"))
        let jan25 = try #require(BeanCalendarDay.parseISO("2027-01-25"))

        let batch1 = BeanBatch(
            id: "lot-eth-yirg",
            bean: Bean(id: "bean-eth-yirg", name: "埃塞俄比亚 耶加雪菲"),
            initialMg: 200_000,
            roastedOnEpochDay: roastDay
        )
        let batch2 = BeanBatch(
            id: "lot-frozen-02",
            bean: Bean(id: "bean-frozen-02", name: "哥伦比亚 粉红波旁"),
            initialMg: 104_400,
            roastedOnEpochDay: roastDay
        )
        let balances = [
            BatchBalance(batch: batch1, balanceMg: 164_000),
            BatchBalance(batch: batch2, balanceMg: 90_000),
        ]

        // batch1 has NO local agtron -> must backfill 78 from RoastSee groundAgtron 77.9.
        // batch2 has explicit local agtron 65 -> must preserve local agtron 65 while still exposing labMeasurement if present.
        let beanMeta: [String: BeanMetadata] = [
            "bean-eth-yirg": BeanMetadata(roaster: "Seesaw", restDays: 5, peakDays: 30),
            "bean-frozen-02": BeanMetadata(roaster: "Home Roast", agtron: 65, restDays: 4, peakDays: 25),
        ]
        let batchMeta: [String: BatchMetadata] = [
            "lot-eth-yirg": BatchMetadata(
                storageStatus: BeanMetadataStore.statusStock,
                frozenSinceISO: nil,
                accumulatedFrozenDays: 9
            ),
            "lot-frozen-02": BatchMetadata(
                archived: true,
                storageStatus: BeanMetadataStore.statusFrozen,
                frozenSinceISO: "2027-01-11",
                accumulatedFrozenDays: 3
            ),
        ]

        let meas = CoffeeHubBeanLabMeasurement(
            id: "meas-roastsee-01",
            beanLotId: "lot-eth-yirg",
            measuredAtMs: 1_798_805_000_000,
            deviceModel: "LEBREW RoastSee Fusion",
            captureSource: "photo_ai",
            wholeBeanAgtron: 68.4,
            groundAgtron: 77.9,
            moisturePct: 10.8,
            densityGramsPerLiter: 712.0,
            waterActivity: 0.54,
            ambientTempC: 23.2,
            ambientHumidityPct: 48.0,
            altitudeMeters: 42.0,
            updatedAtMs: 1_798_805_000_000
        )
        let deletedMeas = CoffeeHubBeanLabMeasurement(
            id: "meas-deleted",
            beanLotId: "lot-eth-yirg",
            measuredAtMs: 1_799_999_000_000,
            groundAgtron: 50.0,
            updatedAtMs: 1_799_999_000_000,
            deletedAtMs: 1_799_999_500_000
        )
        let roast = CoffeeHubRoastRecord(
            id: "roast-nano7-01",
            beanLotId: "lot-frozen-02",
            roasterModel: "Kaffelogic Nano 7",
            profileName: "Col-PinkBourbon-Light",
            roastedAtMs: 1_798_780_000_000,
            greenWeightMg: 120_000,
            roastedWeightMg: 104_400,
            totalDurationSec: 540,
            firstCrackSec: 459,
            developmentTimeSec: 81,
            dropTempC: 204.2,
            updatedAtMs: 1_798_785_000_000
        )

        let cacheStore = try CoffeeHubLabRoastCacheStore(sandbox: sandbox)
        try await cacheStore.replaceSnapshot(CoffeeHubLabRoastCacheSnapshot(
            updatedAtMs: 1_799_600_000_000,
            lotsByBatchId: [
                "lot-eth-yirg": CoffeeHubSyncedLotMetadata(lotId: "lot-eth-yirg", openHoyiBeanId: "bean-eth-yirg"),
                "lot-frozen-02": CoffeeHubSyncedLotMetadata(lotId: "lot-frozen-02", openHoyiBeanId: "bean-frozen-02"),
            ],
            measurementsById: [meas.id: meas, deletedMeas.id: deletedMeas],
            roastsById: [roast.id: roast]
        ))

        let defaultBean = DefaultBeanConfig(beanId: "bean-eth-yirg", preferredBatchId: "lot-eth-yirg", doseMg: 18_000)

        // 1. Async beanDetail overload backed by CoffeeHubLabRoastCacheStore (batch1: lab + agtron backfill + accumulatedFrozenDays + defaultBean).
        let detail1JSON = await DomainReadOnlyQuery.beanDetail(
            batchId: "lot-eth-yirg",
            batches: balances,
            beanMetadata: beanMeta,
            batchMetadata: batchMeta,
            todayEpochDay: jan25,
            defaultBean: defaultBean,
            coffeeHubLabRoastCacheStore: cacheStore
        )
        let detail1Root = try parseJSON(detail1JSON)
        let bean1Obj = try #require(detail1Root["bean"] as? [String: Any])
        #expect(bean1Obj["agtron"] as? Int == 78) // Backfilled from RoastSee groundAgtron 77.9!

        let k = DomainReadOnlyQuery.CoffeeHubJSONKey.self
        let labObj = try #require(bean1Obj[k.labMeasurement] as? [String: Any])
        #expect(labObj[k.wholeBeanAgtron] as? Double == 68.4)
        #expect(labObj[k.groundAgtron] as? Double == 77.9)
        #expect(labObj[k.deltaAgtron] as? Double == 9.5)
        #expect(labObj[k.moisturePct] as? Double == 10.8)
        #expect(labObj[k.densityGramsPerLiter] as? Double == 712.0)
        #expect(labObj[k.waterActivity] as? Double == 0.54)
        #expect(labObj[k.ambientTempC] as? Double == 23.2)
        #expect(labObj[k.ambientHumidityPct] as? Double == 48.0)
        #expect(labObj[k.altitudeMeters] as? Double == 42.0)
        #expect(labObj[k.deviceModel] as? String == "LEBREW RoastSee Fusion")
        #expect((labObj[k.measuredAtMs] as? NSNumber)?.int64Value == 1_798_805_000_000)

        let phase1 = try #require(bean1Obj["phase"] as? [String: Any])
        #expect(phase1["state"] as? String == "PEAK")
        #expect(phase1["daysSinceRoast"] as? Int == 15)
        #expect(phase1[k.accumulatedFrozenDays] as? Int == 9)
        #expect(phase1[k.isFreezePaused] == nil)

        // DefaultBean object also includes synced labMeasurement!
        let defaultBeanObj = try #require(detail1Root["defaultBean"] as? [String: Any])
        let defaultLab = try #require(defaultBeanObj[k.labMeasurement] as? [String: Any])
        #expect(defaultLab[k.groundAgtron] as? Double == 77.9)

        // 2. Async beanDetail for frozen home-roast batch2 (roastRecord + freeze-paused phase + local agtron preserved).
        let detail2JSON = await DomainReadOnlyQuery.beanDetail(
            batchId: "lot-frozen-02",
            batches: balances,
            beanMetadata: beanMeta,
            batchMetadata: batchMeta,
            todayEpochDay: jan25,
            coffeeHubLabRoastCacheStore: cacheStore
        )
        let detail2Root = try parseJSON(detail2JSON)
        let bean2Obj = try #require(detail2Root["bean"] as? [String: Any])
        #expect(bean2Obj["agtron"] as? Int == 65) // Local agtron preserved.

        let roastObj = try #require(bean2Obj[k.roastRecord] as? [String: Any])
        #expect(roastObj[k.roasterModel] as? String == "Kaffelogic Nano 7")
        #expect(roastObj[k.profileName] as? String == "Col-PinkBourbon-Light")
        #expect((roastObj[k.greenWeightMg] as? NSNumber)?.int64Value == 120_000)
        #expect((roastObj[k.roastedWeightMg] as? NSNumber)?.int64Value == 104_400)
        #expect(roastObj[k.weightLossPct] as? Double == 13.0)
        #expect(roastObj[k.totalDurationSec] as? Int == 540)
        #expect(roastObj[k.firstCrackSec] as? Int == 459)
        #expect(roastObj[k.developmentTimeSec] as? Int == 81)
        #expect(roastObj[k.dtrPct] as? Double == 15.0)
        #expect(roastObj[k.dropTempC] as? Double == 204.2)
        #expect((roastObj[k.roastedAtMs] as? NSNumber)?.int64Value == 1_798_780_000_000)

        let phase2 = try #require(bean2Obj["phase"] as? [String: Any])
        #expect(phase2["state"] as? String == "FROZEN")
        #expect(phase2["daysSinceRoast"] as? Int == 7) // (Jan 11 - Jan 1 = 10) - 3 = 7
        #expect(phase2[k.isFreezePaused] as? Bool == true)
        #expect(phase2[k.frozenSinceISO] as? String == "2027-01-11")
        #expect(phase2[k.accumulatedFrozenDays] as? Int == 3)

        // 3. Async beans(...) list query supports searching by roast profileName & projects lab/roast objects.
        let listJSON = await DomainReadOnlyQuery.beans(
            batches: balances,
            beanMetadata: beanMeta,
            batchMetadata: batchMeta,
            query: "Col-PinkBourbon-Light",
            includeEmpty: true,
            todayEpochDay: jan25,
            coffeeHubLabRoastCacheStore: cacheStore
        )
        let listRoot = try parseJSON(listJSON)
        let items = try #require(listRoot["items"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items[0]["batchId"] as? String == "lot-frozen-02")
        #expect(items[0][k.roastRecord] != nil)

        // 4. Backward compatibility: omitting coffeeHubCache produces clean legacy output with zero lab/roast keys.
        let legacyJSON = DomainReadOnlyQuery.beanDetail(
            batchId: "lot-eth-yirg",
            batches: balances,
            beanMetadata: beanMeta,
            batchMetadata: [:],
            todayEpochDay: jan25
        )
        let legacyRoot = try parseJSON(legacyJSON)
        let legacyBean = try #require(legacyRoot["bean"] as? [String: Any])
        #expect(legacyBean[k.labMeasurement] == nil)
        #expect(legacyBean[k.roastRecord] == nil)
        #expect(legacyBean["agtron"] == nil)
    }
}
