import CryptoKit
import Foundation
import HoyiSession
import Testing
@testable import HoyiData

@Suite("Bean Inventory, Metadata & Today Bean Menu")
struct BeanInventoryAndMetadataTests {

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-bean-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeBE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private func writeBE(_ value: Int32, to data: inout Data) {
        let u = UInt32(bitPattern: value)
        data.append(UInt8((u >> 24) & 0xFF))
        data.append(UInt8((u >> 16) & 0xFF))
        data.append(UInt8((u >> 8) & 0xFF))
        data.append(UInt8(u & 0xFF))
    }

    private func writeBE(_ value: Int64, to data: inout Data) {
        let u = UInt64(bitPattern: value)
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((u >> shift) & 0xFF))
        }
    }

    private func writeMUTF8(_ string: String, to data: inout Data) throws {
        let encoded = try ModifiedUTF8.encode(string)
        writeBE(UInt16(encoded.count), to: &data)
        data.append(encoded)
    }

    private func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    // MARK: - BeanQuantity

    @Test("BeanQuantity parses exact milligrams without floating point")
    func beanQuantityParsesExactMg() throws {
        #expect(try BeanQuantity.parseGrams("18.125") == 18_125)
        #expect(try BeanQuantity.parseGrams("  18.5  ") == 18_500)
        #expect(try BeanQuantity.parseGrams(".5") == 500)
        #expect(try BeanQuantity.parseGrams(".005") == 5)
        #expect(try BeanQuantity.parseGrams("0") == 0)
        #expect(try BeanQuantity.parseGrams("00000000000000000018.25") == 18_250)
        #expect(try BeanQuantity.parseGrams("9223372036854775.807") == Int64.max)
    }

    @Test("BeanQuantity rejects precision loss, overflow, and ambiguous input")
    func beanQuantityRejectsInvalidInput() {
        let invalid = [
            "18.0001",
            "9223372036854775.808",
            "-1",
            "+1",
            "1e3",
            "NaN",
            "",
            "   ",
            "1,5",
            "18.",
            ".",
        ]
        for raw in invalid {
            #expect(throws: (any Error).self) {
                _ = try BeanQuantity.parseGrams(raw)
            }
        }
    }

    @Test("BeanQuantity formats grams with trailing zeros trimmed")
    func beanQuantityFormatsExactBoundaries() throws {
        #expect(BeanQuantity.formatGrams(18_125) == "18.125")
        #expect(BeanQuantity.formatGrams(18_100) == "18.1")
        #expect(BeanQuantity.formatGrams(18_000) == "18")
        #expect(BeanQuantity.formatGrams(0) == "0")
        #expect(BeanQuantity.formatGrams(-1) == "-0.001")
        #expect(BeanQuantity.formatGrams(Int64.max) == "9223372036854775.807")
        #expect(BeanQuantity.formatGrams(Int64.min) == "-9223372036854775.808")
        #expect(try BeanQuantity.parseGrams(BeanQuantity.formatGrams(Int64.max)) == Int64.max)
    }

    // MARK: - BeanCalendarDay

    @Test("BeanCalendarDay converts ISO dates and epoch days accurately")
    func calendarDayRoundTrips() {
        #expect(BeanCalendarDay.parseISO("1970-01-01") == 0)
        #expect(BeanCalendarDay.formatISO(epochDay: 0) == "1970-01-01")
        #expect(BeanCalendarDay.parseISO("2024-02-29") != nil)
        #expect(BeanCalendarDay.parseISO("2026-02-29") == nil)
        #expect(BeanCalendarDay.parseISO("2026-13-01") == nil)
        #expect(BeanCalendarDay.parseISO("2026-12-1") == nil)
        let d1 = BeanCalendarDay.parseISO("2026-12-01")!
        let d2 = BeanCalendarDay.parseISO("2026-12-31")!
        #expect(d2 - d1 == 30)
        #expect(BeanCalendarDay.formatISO(epochDay: d1) == "2026-12-01")
    }

    @Test("epochDay bounds match Java LocalDate, reject out-of-range dates in ledger/metadata, and prevent civilFromDays overflow")
    func epochDayBoundsAndOverflowGuards() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let minDay: Int64 = -365_243_219_162
        let maxDay: Int64 = 365_241_780_471
        let outOfRange: [Int64] = [Int64.min, minDay - 1, maxDay + 1, Int64.max]

        // Legal boundary checks.
        #expect(BeanCalendarDay.isValidEpochDay(minDay))
        #expect(BeanCalendarDay.isValidEpochDay(maxDay))
        #expect(BeanCalendarDay.checkedCivilFromDays(minDay).map { "\($0.year)-\($0.month)-\($0.day)" } == "-999999999-1-1")
        #expect(BeanCalendarDay.checkedCivilFromDays(maxDay).map { "\($0.year)-\($0.month)-\($0.day)" } == "999999999-12-31")
        #expect(BeanCalendarDay.formatISO(epochDay: minDay) == "-999999999-01-01")
        #expect(BeanCalendarDay.formatISO(epochDay: maxDay) == "999999999-12-31")

        // Out-of-range checks must never trap in civilFromDays / formatISO.
        for badDay in outOfRange {
            #expect(!BeanCalendarDay.isValidEpochDay(badDay))
            #expect(BeanCalendarDay.checkedCivilFromDays(badDay) == nil)
            let clampedISO = BeanCalendarDay.formatISO(epochDay: badDay)
            #expect(clampedISO == "-999999999-01-01" || clampedISO == "999999999-12-31")
        }

        // Legal boundaries round-trip through BeanInventoryStore.
        let validURL = dir.appendingPathComponent("boundary-valid.bin")
        let validStore = try BeanInventoryStore(fileURL: validURL, clock: { 1_765_000_000_000 })
        let boundaryBatch = BeanBatch(
            id: "boundary-b",
            bean: Bean(id: "boundary-bean", name: "Boundary"),
            initialMg: 250_000,
            purchasedOnEpochDay: minDay,
            roastedOnEpochDay: maxDay,
            openedOnEpochDay: nil
        )
        _ = try await validStore.addBatch(eventId: "ev-boundary", batch: boundaryBatch)
        let reopenedValid = try BeanInventoryStore(fileURL: validURL)
        #expect(await reopenedValid.batches().first?.batch == boundaryBatch)

        // addBatch rejects out-of-range epochDay without writing file.
        let rejectedURL = dir.appendingPathComponent("boundary-rejected.bin")
        let rejectedStore = try BeanInventoryStore(fileURL: rejectedURL, clock: { 1_765_000_000_000 })
        for (idx, badDay) in outOfRange.enumerated() {
            await #expect(throws: BeanInventoryError.self) {
                _ = try await rejectedStore.addBatch(
                    eventId: "bad-\(idx)",
                    batch: BeanBatch(
                        id: "b-\(idx)",
                        bean: Bean(id: "bean-\(idx)", name: "Bad"),
                        initialMg: 100_000,
                        purchasedOnEpochDay: badDay
                    )
                )
            }
        }
        #expect(!FileManager.default.fileExists(atPath: rejectedURL.path))

        // Valid-SHA-256 binary ledger with out-of-range epochDay in any date slot throws InventoryCorruptionError and preserves disk bytes.
        for (idx, badDay) in outOfRange.enumerated() {
            for slot in 0..<3 {
                var payload = Data()
                writeBE(Int32(bitPattern: 0x484F5949), to: &payload)
                writeBE(Int32(2), to: &payload)
                writeBE(Int32(1), to: &payload)
                payload.append(0) // ADD
                try writeMUTF8("ev-corrupt", to: &payload)
                try writeMUTF8("batch-corrupt", to: &payload)
                writeBE(Int64(100_000), to: &payload)
                writeBE(Int64(100_000), to: &payload)
                try writeMUTF8("bean-corrupt", to: &payload)
                try writeMUTF8("Corrupt Date", to: &payload)
                for currentSlot in 0..<3 {
                    if currentSlot == slot {
                        payload.append(1)
                        writeBE(badDay, to: &payload)
                    } else {
                        payload.append(0)
                    }
                }
                payload.append(0) // occurredAtEpochMs = nil
                let signed = payload + sha256(payload)
                let corruptURL = dir.appendingPathComponent("bad-date-\(idx)-\(slot).bin")
                try signed.write(to: corruptURL)

                #expect(throws: InventoryCorruptionError.self) {
                    _ = try BeanInventoryStore(fileURL: corruptURL)
                }
                #expect(try Data(contentsOf: corruptURL) == signed)
            }
        }

        // BeanMetadataStore setters reject out-of-range epochDay.
        let metaURL = dir.appendingPathComponent("meta-boundary.json")
        let metaStore = try BeanMetadataStore(fileURL: metaURL, clock: { 1_766_210_000_000 })
        for badDay in outOfRange {
            await #expect(throws: BeanMetadataError.self) {
                try await metaStore.setOpenedOn(batchId: "b1", epochDay: badDay)
            }
            await #expect(throws: BeanMetadataError.self) {
                try await metaStore.setRoastedOnOverride(batchId: "b1", epochDay: badDay, updatedAtMs: 1_766_210_000_000)
            }
        }
    }

    // MARK: - BeanInventoryStore Binary Parity (Review Focus #1)

    @Test("Binary v2 ledger encodes exact BE magic, MUTF-8 6-byte emoji surrogate, embedded NUL, and trailing SHA-256")
    func inventoryBinaryV2ByteParity() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bean_inventory_v1.bin")

        let purchased = BeanCalendarDay.parseISO("2026-10-01")!
        let roasted = BeanCalendarDay.parseISO("2026-09-28")!
        let beanName = "耶加雪菲 🫘"
        let batch = BeanBatch(
            id: "batch-emoji",
            bean: Bean(id: "bean-emoji", name: beanName),
            initialMg: 250_000,
            purchasedOnEpochDay: purchased,
            roastedOnEpochDay: roasted,
            openedOnEpochDay: nil
        )

        let nowMs = LockedBox<Int64>(1_765_000_000_000)
        let store = try BeanInventoryStore(fileURL: fileURL, clock: { nowMs.value })
        let added = try await store.addBatch(eventId: "ev-add", batch: batch)
        #expect(added.balanceMg == 250_000)
        #expect(added.occurredAtEpochMs == 1_765_000_000_000)

        nowMs.value += 60_000
        let consumed = try await store.consume(eventId: "ev-consume", batchId: "batch-emoji", amountMg: 18_000)
        #expect(consumed.balanceMg == 232_000)
        #expect(consumed.occurredAtEpochMs == 1_765_000_060_000)

        nowMs.value += 120_000
        let adjusted = try await store.adjust(
            eventId: "ev-adjust",
            batchId: "batch-emoji",
            deltaMg: -2_000,
            reason: "复秤损耗\u{0000}1"
        )
        #expect(adjusted.balanceMg == 230_000)
        #expect(adjusted.occurredAtEpochMs == 1_765_000_180_000)

        // Manually build expected Android DataOutputStream v2 payload + trailing 32B SHA-256.
        var expectedPayload = Data()
        writeBE(Int32(bitPattern: 0x484F5949), to: &expectedPayload) // MAGIC
        writeBE(Int32(2), to: &expectedPayload)                       // VERSION v2
        writeBE(Int32(3), to: &expectedPayload)                       // count = 3

        // Record 0: ADD
        expectedPayload.append(0)
        try writeMUTF8("ev-add", to: &expectedPayload)
        try writeMUTF8("batch-emoji", to: &expectedPayload)
        writeBE(Int64(250_000), to: &expectedPayload)
        writeBE(Int64(250_000), to: &expectedPayload)
        try writeMUTF8("bean-emoji", to: &expectedPayload)
        try writeMUTF8(beanName, to: &expectedPayload)
        expectedPayload.append(1); writeBE(purchased, to: &expectedPayload)
        expectedPayload.append(1); writeBE(roasted, to: &expectedPayload)
        expectedPayload.append(0)
        expectedPayload.append(1); writeBE(Int64(1_765_000_000_000), to: &expectedPayload)

        // Record 1: CONSUME
        expectedPayload.append(1)
        try writeMUTF8("ev-consume", to: &expectedPayload)
        try writeMUTF8("batch-emoji", to: &expectedPayload)
        writeBE(Int64(-18_000), to: &expectedPayload)
        writeBE(Int64(232_000), to: &expectedPayload)
        expectedPayload.append(1); writeBE(Int64(1_765_000_060_000), to: &expectedPayload)

        // Record 2: ADJUST
        expectedPayload.append(2)
        try writeMUTF8("ev-adjust", to: &expectedPayload)
        try writeMUTF8("batch-emoji", to: &expectedPayload)
        writeBE(Int64(-2_000), to: &expectedPayload)
        writeBE(Int64(230_000), to: &expectedPayload)
        try writeMUTF8("复秤损耗\u{0000}1", to: &expectedPayload)
        expectedPayload.append(1); writeBE(Int64(1_765_000_180_000), to: &expectedPayload)

        let expectedBytes = expectedPayload + sha256(expectedPayload)
        let actualBytes = try Data(contentsOf: fileURL)

        #expect(actualBytes.prefix(4) == Data([0x48, 0x4F, 0x59, 0x49]))
        #expect(actualBytes.subdata(in: 4..<8) == Data([0x00, 0x00, 0x00, 0x02]))
        // Verify exact 6-byte CESU-8 surrogate pair for U+1FAD8 ("🫘").
        let beanEmojiMUTF8 = Data([0xED, 0xA0, 0xBE, 0xED, 0xBB, 0x98])
        #expect(actualBytes.range(of: beanEmojiMUTF8) != nil)
        // Verify exact 2-byte MUTF-8 NUL encoding [0xC0, 0x80].
        #expect(actualBytes.range(of: Data([0xC0, 0x80])) != nil)
        #expect(actualBytes.count == expectedBytes.count)
        #expect(actualBytes == expectedBytes)

        // Reload and verify round-trip.
        let reloaded = try BeanInventoryStore(fileURL: fileURL, clock: { 9_999_999 })
        #expect(await reloaded.batches() == [BatchBalance(batch: batch, balanceMg: 230_000)])
        #expect(await reloaded.events() == [added, consumed, adjusted])
    }

    @Test("Decodes Android v1 ledger without timestamps and upgrades to v2 on subsequent write")
    func inventoryDecodesV1AndUpgradesToV2() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bean_inventory_v1.bin")

        var v1Payload = Data()
        writeBE(Int32(bitPattern: 0x484F5949), to: &v1Payload)
        writeBE(Int32(1), to: &v1Payload)
        writeBE(Int32(2), to: &v1Payload)
        v1Payload.append(0) // ADD
        try writeMUTF8("v1-add", to: &v1Payload)
        try writeMUTF8("v1-batch", to: &v1Payload)
        writeBE(Int64(200_000), to: &v1Payload)
        writeBE(Int64(200_000), to: &v1Payload)
        try writeMUTF8("v1-bean", to: &v1Payload)
        try writeMUTF8("耶加雪菲 🫘", to: &v1Payload)
        v1Payload.append(0); v1Payload.append(0); v1Payload.append(0)
        v1Payload.append(1) // CONSUME
        try writeMUTF8("v1-consume", to: &v1Payload)
        try writeMUTF8("v1-batch", to: &v1Payload)
        writeBE(Int64(-18_000), to: &v1Payload)
        writeBE(Int64(182_000), to: &v1Payload)
        try (v1Payload + sha256(v1Payload)).write(to: fileURL)

        let migrated = try BeanInventoryStore(fileURL: fileURL, clock: { 1_765_100_000_000 })
        #expect(await migrated.batches().first?.balanceMg == 182_000)
        #expect(await migrated.events().map(\.occurredAtEpochMs) == [nil, nil])

        // Replaying v1 eventId idempotently returns nil timestamp.
        let replayed = try await migrated.consume(eventId: "v1-consume", batchId: "v1-batch", amountMg: 18_000)
        #expect(replayed.occurredAtEpochMs == nil)

        // Appending a new event writes v2 with explicit nil timestamp supported too.
        let postUpgrade = try await migrated.consume(eventId: "v2-consume", batchId: "v1-batch", amountMg: 15_000)
        #expect(postUpgrade.occurredAtEpochMs == 1_765_100_000_000)
        #expect(postUpgrade.balanceMg == 167_000)

        let explicitNil = try await migrated.consume(
            eventId: "v2-nil-ts",
            batchId: "v1-batch",
            amountMg: 5_000,
            occurredAtEpochMs: nil
        )
        #expect(explicitNil.occurredAtEpochMs == nil)
        #expect(explicitNil.balanceMg == 162_000)

        let disk = try Data(contentsOf: fileURL)
        #expect(disk.subdata(in: 4..<8) == Data([0x00, 0x00, 0x00, 0x02]))

        let reopened = try BeanInventoryStore(fileURL: fileURL)
        #expect(await reopened.events().map(\.occurredAtEpochMs) == [nil, nil, 1_765_100_000_000, nil])
    }

    @Test("Idempotency, conflict rejection, underflow/overflow, and write-failure rollback")
    func inventoryIdempotencyAndSafetyGuards() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bean_inventory_v1.bin")

        let failFlag = LockedBox<Bool>(false)
        let now = LockedBox<Int64>(1_765_000_000_000)
        let batch = BeanBatch(
            id: "b1",
            bean: Bean(id: "bean1", name: "Ethiopia"),
            initialMg: 100_000
        )
        let store = try BeanInventoryStore(
            fileURL: fileURL,
            clock: { now.value },
            writer: { data, url in
                if failFlag.value {
                    return false
                }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            }
        )
        let added = try await store.addBatch(eventId: "add-1", batch: batch)
        now.value += 10_000
        let used = try await store.consume(eventId: "use-1", batchId: "b1", amountMg: 18_000)
        let revBeforeReplay = await store.revision

        // Idempotent replay with different timestamp keeps original occurredAtEpochMs.
        now.value += 50_000
        #expect(try await store.consume(eventId: "use-1", batchId: "b1", amountMg: 18_000, occurredAtEpochMs: now.value) == used)
        #expect(try await store.addBatch(eventId: "add-1", batch: batch, occurredAtEpochMs: now.value) == added)
        #expect(await store.revision == revBeforeReplay)

        // Mismatched parameters with same eventId MUST throw.
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.consume(eventId: "use-1", batchId: "b1", amountMg: 19_000)
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.adjust(eventId: "use-1", batchId: "b1", deltaMg: -18_000, reason: "Different kind")
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.addBatch(
                eventId: "add-1",
                batch: BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Ethiopia"), initialMg: 50_000)
            )
        }
        // Same bean ID with different bean name rejected.
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.addBatch(
                eventId: "add-2",
                batch: BeanBatch(id: "b2", bean: Bean(id: "bean1", name: "Other"), initialMg: 50_000)
            )
        }
        // Duplicate batch ID, missing batch, zero/negative consume, Int64.min, negative timestamp, blank reason, underflow.
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.addBatch(eventId: "add-dup", batch: batch)
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.consume(eventId: "missing", batchId: "no-such", amountMg: 1_000)
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.consume(eventId: "zero", batchId: "b1", amountMg: 0)
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.consume(eventId: "min", batchId: "b1", amountMg: Int64.min)
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.consume(eventId: "neg-ts", batchId: "b1", amountMg: 1_000, occurredAtEpochMs: -1)
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.consume(eventId: "underflow", batchId: "b1", amountMg: 999_999)
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.adjust(eventId: "zero-adj", batchId: "b1", deltaMg: 0, reason: "noop")
        }
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.adjust(eventId: "blank-adj", batchId: "b1", deltaMg: 1_000, reason: "   ")
        }
        let adjusted = try await store.adjust(eventId: "adj-1", batchId: "b1", deltaMg: -2_000, reason: "Loss")
        #expect(try await store.adjust(eventId: "adj-1", batchId: "b1", deltaMg: -2_000, reason: "Loss", occurredAtEpochMs: now.value + 99) == adjusted)
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.adjust(eventId: "adj-1", batchId: "b1", deltaMg: -2_000, reason: "Other")
        }

        // Write failure MUST NOT mutate in-memory state.
        failFlag.value = true
        let revBeforeFail = await store.revision
        await #expect(throws: BeanInventoryError.self) {
            _ = try await store.consume(eventId: "fail-write", batchId: "b1", amountMg: 5_000)
        }
        #expect(await store.revision == revBeforeFail)
        #expect(await store.batches().first?.balanceMg == 80_000)
        #expect(await store.events().contains(where: { $0.eventId == "fail-write" }) == false)

        // Int64 overflow check.
        let overflowURL = dir.appendingPathComponent("overflow.bin")
        let overflowStore = try BeanInventoryStore(fileURL: overflowURL)
        _ = try await overflowStore.addBatch(
            eventId: "max",
            batch: BeanBatch(id: "max-b", bean: Bean(id: "max-bean", name: "Max"), initialMg: Int64.max)
        )
        await #expect(throws: BeanInventoryError.self) {
            _ = try await overflowStore.adjust(eventId: "ov", batchId: "max-b", deltaMg: 1, reason: "Overflow")
        }
        #expect(await overflowStore.batches().first?.balanceMg == Int64.max)
    }

    @Test("Corrupted binary ledger throws InventoryCorruptionError and preserves original disk bytes")
    func inventoryCorruptionPreservesFile() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let goodURL = dir.appendingPathComponent("good.bin")
        let goodStore = try BeanInventoryStore(fileURL: goodURL, clock: { 1_765_000_000_000 })
        _ = try await goodStore.addBatch(
            eventId: "add",
            batch: BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Kenya"), initialMg: 250_000)
        )
        let goodBytes = try Data(contentsOf: goodURL)
        let goodPayload = goodBytes.prefix(goodBytes.count - 32)

        func resign(_ mutate: (inout [UInt8]) -> Void) -> Data {
            var copy = Array(goodPayload)
            mutate(&copy)
            let payloadData = Data(copy)
            return payloadData + sha256(payloadData)
        }

        var flippedPayloadBit = Array(goodBytes)
        flippedPayloadBit[15] ^= 0x01
        var flippedChecksumBit = Array(goodBytes)
        flippedChecksumBit[flippedChecksumBit.count - 1] ^= 0x01

        let corruptSamples: [Data] = [
            Data(),
            Data([1, 2, 3]),
            goodBytes.dropLast(1),
            goodBytes + Data([0x00]),
            Data(flippedPayloadBit),
            Data(flippedChecksumBit),
            resign { $0[7] = 3 },   // Unknown version
            resign { $0[12] = 99 }, // Unknown event kind
            resign { $0[11] = 100 }, // Event count exceeds payload capacity
            resign { bytes in
                // Flip recorded balance LSB after header(12) + kind(1) + eventId(2+3) + batchId(2+2) + delta(8) = 30
                bytes[37] ^= 0x01
            },
            resign { bytes in
                // Invalid timestamp marker on last byte of payload
                bytes[bytes.count - 9] = 2
            },
        ]

        for (index, badBytes) in corruptSamples.enumerated() {
            let corruptURL = dir.appendingPathComponent("corrupt-\(index).bin")
            try badBytes.write(to: corruptURL)
            #expect(throws: InventoryCorruptionError.self) {
                _ = try BeanInventoryStore(fileURL: corruptURL)
            }
            #expect(try Data(contentsOf: corruptURL) == badBytes)
        }
    }

    // MARK: - BeanMetadataStore (Schema v1 / v2 / v3)

    @Test("BeanMetadataStore selects minimal schema 1, 2, 3 with UTF-16 canonical SHA-256")
    func metadataMinimalSchemaAndChecksum() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bean_metadata_v1.json")

        let store = try BeanMetadataStore(fileURL: fileURL, clock: { 1_766_210_000_000 })
        try await store.setFlavor(beanId: "bean-1", rawFlavor: "  白桃、茉莉 \n 柑橘 🫘  ")
        let v1Raw = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(v1Raw.contains("\"schema\":1"))
        #expect(!v1Raw.contains("\"batches\""))

        // Independently verify UTF-16 canonical SHA-256 over beans only.
        let v1Obj = try JSONSerialization.jsonObject(with: Data(v1Raw.utf8)) as! [String: Any]
        #expect(try CanonicalJSONChecksum.sha256Hex(v1Obj["beans"]!) == (v1Obj["checksum"] as? String))

        // Adding v2 fields without updatedAtMs upgrades to schema 2.
        try await store.setDisplayName(beanId: "bean-1", rawName: "  瑰夏村  水洗  ")
        try await store.setDefaultCurveId(beanId: "bean-1", rawCurveId: "factory-v3-001")
        try await store.setDefaultDoseMg(beanId: "bean-1", doseMg: 18_500)
        try await store.setLastGrind(beanId: "bean-1", rawGrind: "2.4")
        let openedDay = BeanCalendarDay.parseISO("2026-12-14")!
        try await store.setOpenedOn(batchId: "batch-1", epochDay: openedDay)
        try await store.setArchived(batchId: "batch-2", archived: true)

        let v2Raw = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(v2Raw.contains("\"schema\":2"))
        let v2Obj = try JSONSerialization.jsonObject(with: Data(v2Raw.utf8)) as! [String: Any]
        let v2Payload: [String: Any] = ["beans": v2Obj["beans"]!, "batches": v2Obj["batches"]!]
        #expect(try CanonicalJSONChecksum.sha256Hex(v2Payload) == (v2Obj["checksum"] as? String))
        // Without updatedAtMs, setArchived keeps storageStatus empty so document stays v2.
        #expect(await store.batchMetadataOf("batch-2").storageStatus == "")
        #expect(await store.isArchived("batch-2") == true)

        // Adding v3 field upgrades to schema 3.
        try await store.setDisplayName(beanId: "bean-1", rawName: "瑰夏村 日晒", updatedAtMs: 1_766_210_005_000)
        let v3Raw = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(v3Raw.contains("\"schema\":3"))
        let meta = await store.metadataOf("bean-1")
        #expect(meta.updatedAt["name"] == 1_766_210_005_000)
        #expect(meta.updatedAt["displayName"] == nil)

        // Reopen validates checksum and preserves all values.
        let reopened = try BeanMetadataStore(fileURL: fileURL)
        #expect(await reopened.flavorOf("bean-1") == "白桃、茉莉 · 柑橘 🫘")
        #expect(await reopened.displayNameOf("bean-1") == "瑰夏村 日晒")
        #expect(await reopened.defaultCurveIdOf("bean-1") == "factory-v3-001")
        #expect(await reopened.defaultDoseMgOf("bean-1") == 18_500)
        #expect(await reopened.lastGrindOf("bean-1") == "2.4")
        #expect(await reopened.openedOnOf("batch-1") == openedDay)
        #expect(await reopened.isArchived("batch-2") == true)
    }

    @Test("BeanMetadataStore LWW keys, storageStatus linkage, beanPhase from roast date, and beanCost")
    func metadataLWWPhaseAndCost() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bean_metadata_v1.json")

        let now: Int64 = 1_766_210_000_000
        let store = try BeanMetadataStore(fileURL: fileURL, clock: { now })

        try await store.editBeanProfile(beanId: "bean-1", updatedAtMs: now) { meta in
            var m = meta
            m.displayName = "埃塞\u{0007} 班莎 日晒"
            m.flavorNotes = "草莓\n柑橘"
            m.roaster = "治光师"
            m.restDays = 7
            m.peakDays = 30
            m.brewStyle = "esp"
            m.rating = 5
            m.pinned = true
            m.defaultDoseMg = 18_000
            m.defaultCurveId = "factory-v3-035"
            return m
        }
        // Rebinding only defaultCurveId does not bump unrelated LWW updatedAt keys.
        try await store.editBeanProfile(beanId: "bean-1", updatedAtMs: now + 99_000) { meta in
            var m = meta
            m.defaultCurveId = "draft-11111111-1111-1111-1111-111111111111"
            return m
        }
        let m1 = await store.metadataOf("bean-1")
        #expect(m1.displayName == "埃塞 班莎 日晒")
        #expect(m1.flavorNotes == "草莓 · 柑橘")
        #expect(m1.brewStyle == "ESP")
        #expect(m1.updatedAt["name"] == now)
        #expect(m1.updatedAt["roaster"] == now)
        #expect(m1.updatedAt["defaultCurveId"] == nil)

        try await store.editBatchProfile(batchId: "batch-1", updatedAtMs: now) { batchMeta in
            var bm = batchMeta
            bm.lotCode = "2026-B04"
            bm.roastedOnOverride = "2026-12-01"
            bm.priceCents = 12_800
            bm.currency = "CNY"
            bm.storageStatus = "stock"
            bm.remark = "双十二活动价"
            return bm
        }
        let bm1 = await store.batchMetadataOf("batch-1")
        #expect(bm1.updatedAt["roastDateIso"] == now)
        #expect(bm1.updatedAt["roastedOnOverride"] == nil)
        #expect(bm1.storageStatus == "STOCK")

        let batch = BeanBatch(
            id: "batch-1",
            bean: Bean(id: "bean-1", name: "Original"),
            initialMg: 250_000,
            roastedOnEpochDay: BeanCalendarDay.parseISO("2026-11-20")
        )
        #expect(await store.effectiveRoastedOn(batch: batch) == BeanCalendarDay.parseISO("2026-12-01"))

        // peakDays is measured from roast date (NOT restDays + peakDays).
        let resting = await store.beanPhase(batch: batch, todayEpochDay: BeanCalendarDay.parseISO("2026-12-06")!)
        #expect(resting.phase == .resting)
        #expect(resting.daysSinceRoast == 5)
        #expect(resting.daysRemainingInPhase == 2)

        let peakStart = await store.beanPhase(batch: batch, todayEpochDay: BeanCalendarDay.parseISO("2026-12-08")!)
        #expect(peakStart.phase == .peak)
        #expect(peakStart.daysSinceRoast == 7)
        #expect(peakStart.daysRemainingInPhase == 23)

        let peakEnd = await store.beanPhase(batch: batch, todayEpochDay: BeanCalendarDay.parseISO("2026-12-31")!)
        #expect(peakEnd.phase == .peak)
        #expect(peakEnd.daysSinceRoast == 30)
        #expect(peakEnd.daysRemainingInPhase == 0)

        let decline = await store.beanPhase(batch: batch, todayEpochDay: BeanCalendarDay.parseISO("2027-01-01")!)
        #expect(decline.phase == .decline)
        #expect(decline.daysSinceRoast == 31)
        #expect(decline.daysPastPeak == 1)

        // Cost calculation: ¥128 / 250g = ¥0.512/g; 18g cup = ¥9.216.
        let cost = await store.beanCost(batch: batch)!
        #expect(abs(cost.pricePerGramCents - 51.2) < 0.001)
        #expect(abs((cost.costPerCupYuan ?? 0) - 9.216) < 0.0001)
        let customDoseCost = await store.beanCost(batch: batch, doseMg: 20_000)!
        #expect(abs((customDoseCost.costPerCupYuan ?? 0) - 10.24) < 0.0001)

        // storageStatus <-> archived linkage.
        try await store.setStorageStatus(batchId: "batch-1", rawStatus: "frozen", updatedAtMs: now + 10)
        #expect(await store.isArchived("batch-1") == true)
        #expect(await store.beanPhase(batch: batch, todayEpochDay: BeanCalendarDay.parseISO("2026-12-10")!).phase == .frozen)

        try await store.setStorageStatus(batchId: "batch-1", rawStatus: "done", updatedAtMs: now + 20)
        #expect(await store.isArchived("batch-1") == true)
        #expect(await store.beanPhase(batch: batch, todayEpochDay: BeanCalendarDay.parseISO("2026-12-10")!).phase == .done)

        try await store.setArchived(batchId: "batch-1", archived: false, updatedAtMs: now + 30)
        #expect(await store.batchMetadataOf("batch-1").storageStatus == "STOCK")
        #expect(await store.isArchived("batch-1") == false)

        // Clearing roastedOnOverride hides ledger roastedOnEpochDay.
        try await store.setRoastedOnOverride(batchId: "batch-1", epochDay: nil, updatedAtMs: now + 40)
        #expect(await store.effectiveRoastedOn(batch: batch) == nil)
        #expect(await store.batchMetadataOf("batch-1").updatedAt["roastDateIso"] == now + 40)
    }

    @Test("BeanMetadataStore rejects tampered or unknown-key JSON without touching disk")
    func metadataCorruptionPreservesFile() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bean_metadata_v1.json")

        let store = try BeanMetadataStore(fileURL: fileURL, clock: { 1_766_210_000_000 })
        try await store.editBeanProfile(beanId: "bean-1") { meta in
            var m = meta
            m.pinned = true
            m.flavorNotes = "花香"
            return m
        }
        let validRaw = try String(contentsOf: fileURL, encoding: .utf8)

        let badSamples = [
            validRaw.replacingOccurrences(of: "花香", with: "焦苦"),
            validRaw.replacingOccurrences(of: "\"schema\":3", with: "\"schema\":3.0"),
            validRaw.replacingOccurrences(of: "\"pinned\":true", with: "\"pinned\":true,\"unknownField\":1"),
            validRaw + "{}",
        ]
        for (i, sample) in badSamples.enumerated() {
            let badURL = dir.appendingPathComponent("bad-\(i).json")
            let badData = Data(sample.utf8)
            try badData.write(to: badURL)
            #expect(throws: BeanMetadataError.self) {
                _ = try BeanMetadataStore(fileURL: badURL)
            }
            #expect(try Data(contentsOf: badURL) == badData)
        }
    }

    @Test("BeanInventoryStore handles concurrent idempotent and unique deductions")
    func inventoryConcurrency() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try BeanInventoryStore(fileURL: dir.appendingPathComponent("concurrent.bin"))
        _ = try await store.addBatch(
            eventId: "add",
            batch: BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Blend"), initialMg: 250_000)
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    _ = try await store.consume(eventId: "same", batchId: "b1", amountMg: 18_000)
                }
            }
            try await group.waitForAll()
        }
        #expect(await store.batches().first?.balanceMg == 232_000)
        #expect(await store.events().count == 2)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<24 {
                group.addTask {
                    _ = try await store.consume(eventId: "unique-\(index)", batchId: "b1", amountMg: 1_000)
                }
            }
            try await group.waitForAll()
        }
        #expect(await store.batches().first?.balanceMg == 208_000)
        #expect(await store.events().reduce(Int64(0)) { $0 + $1.deltaMg } == 208_000)
    }

    @Test("BeanMetadataStore write failure preserves memory, downgrades schema cleanly, and sorts UTF-16 keys")
    func metadataWriteFailureDowngradeAndUTF16Order() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bean_metadata_v1.json")

        let failFlag = LockedBox<Bool>(false)
        let store = try BeanMetadataStore(
            fileURL: fileURL,
            clock: { 1_766_210_000_000 },
            writer: { data, url in
                if failFlag.value { return false }
                return DurableFileStore.writeAtomicDurable(data: data, to: url)
            }
        )
        // Supplementary plane U+1FAD8 (high surrogate 0xD83E) sorts BEFORE BMP U+E000 in UTF-16,
        // opposite of UTF-8 byte order — validates Android canonical checksum parity.
        try await store.setFlavor(beanId: "\u{1FAD8}-bean", rawFlavor: "豆香")
        try await store.setFlavor(beanId: "\u{E000}-bean", rawFlavor: "花香")
        let v1Raw = try String(contentsOf: fileURL, encoding: .utf8)
        let v1Obj = try JSONSerialization.jsonObject(with: Data(v1Raw.utf8)) as! [String: Any]
        let expectedCanonical = "{s7:\u{1FAD8}-bean{s11:flavorNotess2:豆香}s6:\u{E000}-bean{s11:flavorNotess2:花香}}"
        let expectedHash = Data(SHA256.hash(data: Data(expectedCanonical.utf8)))
            .map { String(format: "%02x", $0) }
            .joined()
        #expect((v1Obj["checksum"] as? String) == expectedHash)

        let revBeforeFail = await store.revision
        failFlag.value = true
        await #expect(throws: BeanMetadataError.self) {
            try await store.setFlavor(beanId: "\u{E000}-bean", rawFlavor: "焦苦")
        }
        #expect(await store.revision == revBeforeFail)
        #expect(await store.flavorOf("\u{E000}-bean") == "花香")

        // Upgrade to v3 then clear back to v1 and verify dynamic minimal downgrade.
        failFlag.value = false
        try await store.editBeanProfile(beanId: "\u{E000}-bean") { meta in
            var m = meta
            m.pinned = true
            return m
        }
        #expect((try String(contentsOf: fileURL, encoding: .utf8)).contains("\"schema\":3"))

        var cleared = await store.metadataOf("\u{E000}-bean")
        cleared.pinned = false
        cleared.updatedAt = [:]
        try await store.putBeanMetadata(beanId: "\u{E000}-bean", metadata: cleared)
        #expect((try String(contentsOf: fileURL, encoding: .utf8)).contains("\"schema\":1"))
    }

    // MARK: - TodayBeanMenuStore

    @Test("TodayBeanMenuStore manages signature priority, hidden/hold sets, and preserves unknown keys")
    func todayBeanMenuStoreRoundTrip() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefs = PreferencesStore(preferencesDirectory: dir)
        let menuStore = TodayBeanMenuStore(preferences: prefs)

        #expect(try await menuStore.barSignature() == "HOYI BAR")
        #expect(try await menuStore.customBarSignature() == nil)

        try await prefs.writeEntries(["shop_signature": .string("  Shared Roastery  ")], group: .shotPrintPreferences)
        #expect(try await menuStore.barSignature() == "Shared Roastery")

        let saved = try await menuStore.setBarSignature("  Morning\tBar\u{0007}  Lab  ")
        #expect(saved == "Morning Bar Lab")
        #expect(try await menuStore.barSignature() == "Morning Bar Lab")

        // Clearing custom signature falls back to shared shop_signature.
        let cleared = try await menuStore.setBarSignature("   ")
        #expect(cleared == "Shared Roastery")

        // Seed an unknown pref key to verify preservation.
        var existing = try await prefs.readEntries(group: .todayBeanMenu)
        existing["future_flag"] = .bool(true)
        try await prefs.writeEntries(existing, group: .todayBeanMenu)

        #expect(try await menuStore.setBatchHidden(" b1 ", hidden: true) == ["b1"])
        #expect(try await menuStore.setHoldBatchShown(" h1 ", shown: true) == ["h1"])
        #expect(try await menuStore.isBatchHidden("b1") == true)
        #expect(try await menuStore.isHoldBatchShown("h1") == true)
        #expect(try await menuStore.setBatchHidden("b1", hidden: false).isEmpty)
        #expect(try await menuStore.clearShownHoldBatches().isEmpty)

        let rawEntries = try await prefs.readEntries(group: .todayBeanMenu)
        #expect(rawEntries["future_flag"] == .bool(true))
    }
}

private final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ initial: T) {
        self.storage = initial
    }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}
