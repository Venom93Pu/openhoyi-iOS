import Foundation
import Testing
@testable import HoyiProtocol
@testable import HoyiSession

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowMs: Int64

    init(_ startMs: Int64 = 1_000) {
        self.nowMs = startMs
    }

    func now() -> Int64 {
        lock.withLock { nowMs }
    }

    func set(_ value: Int64) {
        lock.withLock { nowMs = value }
    }

    func advance(by deltaMs: Int64) {
        lock.withLock { nowMs += deltaMs }
    }
}

private enum RecordedDriverCall: Equatable, Sendable {
    case connect(generation: UInt64, token: UInt64, address: String)
    case discover(generation: UInt64, token: UInt64)
    case requestMtu(generation: UInt64, token: UInt64, mtu: Int)
    case subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool)
    case write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool)
    case disconnect(generation: UInt64)
    case close(generation: UInt64)
}

private final class FakeGattDriver: GattTransportDriver, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [RecordedDriverCall] = []
    private var rejectedTokens: Bool = false
    private var throwOnWrite: Bool = false
    private var throwOnClose: Bool = false

    struct TestError: Error {}

    func snapshotCalls() -> [RecordedDriverCall] {
        lock.withLock { calls }
    }

    func writeCalls() -> [(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool)] {
        lock.withLock {
            calls.compactMap {
                if case let .write(g, t, e, f, r) = $0 { return (g, t, e, f, r) }
                return nil
            }
        }
    }

    func resetCalls() {
        lock.withLock { calls.removeAll() }
    }

    func setRejectSubmissions(_ value: Bool) {
        lock.withLock { rejectedTokens = value }
    }

    func setThrowOnWrite(_ value: Bool) {
        lock.withLock { throwOnWrite = value }
    }

    func setThrowOnClose(_ value: Bool) {
        lock.withLock { throwOnClose = value }
    }

    func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        lock.withLock {
            calls.append(.connect(generation: generation, token: token, address: address))
            return rejectedTokens ? .rejected(reason: "injected reject") : .accepted
        }
    }

    func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        lock.withLock {
            calls.append(.discover(generation: generation, token: token))
            return rejectedTokens ? .rejected(reason: "injected reject") : .accepted
        }
    }

    func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        lock.withLock {
            calls.append(.requestMtu(generation: generation, token: token, mtu: mtu))
            return rejectedTokens ? .rejected(reason: "injected reject") : .accepted
        }
    }

    func subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool) throws -> GattDriverSubmission {
        lock.withLock {
            calls.append(.subscribe(generation: generation, token: token, endpoint: endpoint, indication: indication))
            return rejectedTokens ? .rejected(reason: "injected reject") : .accepted
        }
    }

    func write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool) throws -> GattDriverSubmission {
        try lock.withLock {
            calls.append(.write(generation: generation, token: token, endpoint: endpoint, frame: frame, withResponse: withResponse))
            if throwOnWrite { throw TestError() }
            return rejectedTokens ? .rejected(reason: "injected reject") : .accepted
        }
    }

    func disconnect(generation: UInt64) {
        lock.withLock { calls.append(.disconnect(generation: generation)) }
    }

    func close(generation: UInt64) throws {
        try lock.withLock {
            calls.append(.close(generation: generation))
            if throwOnClose { throw TestError() }
        }
    }
}

private final class LockedList<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ value: T) {
        lock.withLock { items.append(value) }
    }

    func snapshot() -> [T] {
        lock.withLock { items }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initial: Bool) {
        self.value = initial
    }

    func get() -> Bool {
        lock.withLock { value }
    }

    func set(_ newValue: Bool) {
        lock.withLock { value = newValue }
    }
}

private func withXorTrailer(_ bytes: [UInt8]) -> [UInt8] {
    var out = bytes
    out.append(ByteFrame.xorChecksum(bytes))
    return out
}

private func makeSettingsFrame(
    major: UInt8 = 1,
    minor: UInt8 = 1,
    patch: UInt8 = 6,
    flags: UInt8 = 0x3C,
    brewTempC: UInt8 = 93,
    brewCompTenths: UInt8 = 20,
    steamTempC: UInt8 = 128,
    standbyMin: UInt8 = 30,
    standbyTempC: UInt8 = 70,
    cupCount: UInt16 = 42,
    filterFlags: UInt8 = 0x02
) -> [UInt8] {
    withXorTrailer([
        0x83,
        major,
        (minor << 4) | (patch & 0x0F),
        flags,
        brewTempC,
        brewCompTenths,
        steamTempC,
        standbyMin,
        standbyTempC,
        UInt8((cupCount >> 8) & 0xFF),
        UInt8(cupCount & 0xFF),
        filterFlags,
    ])
}

private func makeIdleFrame(
    brewTempHundredths: UInt16 = 9300,
    steamTempHundredths: UInt16 = 12800,
    brewPressureTenths: UInt8 = 0,
    steamPressureTenths: UInt8 = 12,
    sleepStateRaw: UInt8 = 0,
    alarmBits: UInt16 = 0,
    cupCount: UInt16 = 42
) -> [UInt8] {
    withXorTrailer([
        0x40,
        0x00,
        UInt8((brewTempHundredths >> 8) & 0xFF),
        UInt8(brewTempHundredths & 0xFF),
        UInt8((steamTempHundredths >> 8) & 0xFF),
        UInt8(steamTempHundredths & 0xFF),
        brewPressureTenths,
        steamPressureTenths,
        sleepStateRaw,
        0x00, 0x00, 0x00,
        UInt8((alarmBits >> 8) & 0xFF),
        UInt8(alarmBits & 0xFF),
        UInt8((cupCount >> 8) & 0xFF),
        UInt8(cupCount & 0xFF),
        0x00, 0x00,
    ])
}

private func makeSleepFirstFrame(enabledBits: UInt8 = 0xFE, sleepHour: UInt8 = 22, wakeHour: UInt8 = 7) -> [UInt8] {
    var payload: [UInt8] = [0x83, 0x40, enabledBits]
    for _ in 0..<4 {
        payload.append(contentsOf: [sleepHour, 0, wakeHour, 0])
    }
    return withXorTrailer(payload)
}

private func makeSleepSecondFrame(sleepHour: UInt8 = 23, wakeHour: UInt8 = 8) -> [UInt8] {
    var payload: [UInt8] = [0x83, 0x80]
    for _ in 0..<3 {
        payload.append(contentsOf: [sleepHour, 30, wakeHour, 15])
    }
    return withXorTrailer(payload)
}

private func coffeeCharacteristics() -> [GattCharacteristicInfo] {
    [
        GattCharacteristicInfo(
            endpoint: KnownGatt.coffeeWrite,
            write: true,
            writeWithoutResponse: false,
            notify: false,
            indicate: false
        ),
        GattCharacteristicInfo(
            endpoint: KnownGatt.coffeeNotify,
            write: false,
            writeWithoutResponse: false,
            notify: true,
            indicate: false
        ),
    ]
}

@Suite("HoyiSession — DeviceIdentity, GattQueue, DeviceSession & Persistence Barriers")
struct DeviceSessionAndBarrierTests {

    @Test("Review Focus #1: UUID and legacy MAC normalization, ShotRecoveryState device lock, and corrupted JSON marker")
    func deviceIdentityUuidAndLegacyMacHandling() throws {
        let lowerUUID = "12345678-abcd-ef01-2345-6789abcdef01"
        let upperUUID = "12345678-ABCD-EF01-2345-6789ABCDEF01"
        let parsedUUID = try #require(DeviceIdentity(parsing: lowerUUID))
        #expect(parsedUUID.canonical == upperUUID)
        #expect(parsedUUID.isLegacyMac == false)

        let lowerMac = "aa:bb:cc:dd:ee:ff"
        let upperMac = "AA:BB:CC:DD:EE:FF"
        let parsedMac = try #require(DeviceIdentity(parsing: lowerMac))
        #expect(parsedMac.canonical == upperMac)
        #expect(parsedMac.isLegacyMac == true)

        for bad in [
            "",
            "   ",
            " \(upperUUID)",
            "\(upperUUID) ",
            "AA-BB-CC-DD-EE-FF",
            "AA:BB:CC:DD:EE",
            "AA:BB:CC:DD:EE:GG",
            "12345678ABCDEF0123456789ABCDEF01",
            "12345678-ABCD-EF01-2345-6789ABCDEF0G",
        ] {
            #expect(DeviceIdentity(parsing: bad) == nil, "Expected rejection for '\(bad)'")
        }

        // Codable round-trip normalizes and rejects corrupt strings.
        let encoded = try JSONEncoder().encode(parsedUUID)
        let decoded = try JSONDecoder().decode(DeviceIdentity.self, from: encoded)
        #expect(decoded == parsedUUID)
        #expect(throws: (any Error).self) {
            _ = try JSONDecoder().decode(DeviceIdentity.self, from: Data("\"not-an-id\"".utf8))
        }

        // ShotRecoveryState armed with iPad UUID refuses clear from a different UUID or legacy MAC.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hoyi-shot-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let recordURL = dir.appendingPathComponent("shot-record.json")
        let markerURL = dir.appendingPathComponent("shot-marker.json")
        let barrier = RecoveryPersistenceBarrier<ShotRecoveryState.Record>(
            recordURL: recordURL,
            markerURL: markerURL,
            defaultRecord: ShotRecoveryState.Record(pending: false, address: nil),
            corruptedFallback: ShotRecoveryState.Record(pending: true, address: nil),
            isPending: { $0.pending || $0.address != nil }
        )
        let storage = ShotRecoveryState.Storage(
            read: { barrier.read() },
            write: { barrier.write($0) }
        )
        let state = ShotRecoveryState(storage: storage)
        #expect(state.arm(lowerUUID) == true)
        #expect(state.pending == true)
        #expect(state.address == upperUUID)

        let owner = try #require(state.captureOwnership())
        let otherUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        #expect(state.matchesDevice(lowerUUID) == true)
        #expect(state.matchesDevice(otherUUID) == false)
        #expect(state.matchesDevice(upperMac) == false)
        #expect(state.clear(owner: owner, matching: otherUUID) == false)
        #expect(state.clear(owner: owner, matching: upperMac) == false)
        #expect(state.pending == true)
        #expect(state.clear(owner: owner, matching: lowerUUID) == true)
        #expect(state.pending == false)

        // Corrupted JSON marker restores UNKNOWN (pending == true, address == nil) and stays locked.
        try Data("{corrupt-json".utf8).write(to: markerURL)
        let restoredShot = ShotRecoveryState(storage: storage)
        #expect(restoredShot.pending == true)
        #expect(restoredShot.address == nil)
        #expect(restoredShot.mayClearAfterPassiveShot(preExisting: true, candidate: upperUUID) == false)

        let mwRecordURL = dir.appendingPathComponent("mw-record.json")
        let mwMarkerURL = dir.appendingPathComponent("mw-marker.json")
        let mwBarrier = RecoveryPersistenceBarrier<MachineWriteRecoveryState.Record>(
            recordURL: mwRecordURL,
            markerURL: mwMarkerURL,
            defaultRecord: MachineWriteRecoveryState.Record(kind: nil, address: nil),
            corruptedFallback: MachineWriteRecoveryState.Record(kind: .unknown, address: nil),
            isPending: { $0.pending || $0.address != nil }
        )
        try Data("<<<not json>>>".utf8).write(to: mwMarkerURL)
        let restoredMW = MachineWriteRecoveryState(
            storage: .init(read: { mwBarrier.read() }, write: { mwBarrier.write($0) })
        )
        #expect(restoredMW.pending == true)
        #expect(restoredMW.kind == .unknown)
        #expect(restoredMW.address == nil)
        #expect(restoredMW.arm(kind: .setting, address: upperUUID) == false)
    }

    @Test("Review Focus #2: early 0x83 before auth callback does not ready, 0x83 after transitions, fw 1.1.2 unsupported, stale generation dropped")
    func earlyAuthNotificationIgnoredAndGenerationIsolation() async throws {
        let clock = TestClock(10_000)
        let driver = FakeGattDriver()
        let states = LockedList<DeviceState>()
        let auth = CoffeeAuthentication(
            time: WallClockDateTime(year: 2026, month: 12, day: 29, hour: 10, minute: 0, second: 0),
            password: "123456"
        )
        let uuid = "11111111-2222-3333-4444-555555555555"

        let session = try DeviceSession(
            role: .coffee,
            driver: driver,
            clock: { clock.now() },
            wallClock: { auth.time },
            stateChanged: { states.append($0) }
        )

        try await session.connect(address: uuid, authentication: auth)
        let gen1 = await session.generation
        #expect(await session.state == .connecting)

        // Complete connect -> discover -> subscribe.
        let connectCall = try #require(driver.snapshotCalls().last)
        guard case let .connect(_, connectToken, addr) = connectCall else {
            Issue.record("Expected connect call")
            return
        }
        #expect(addr == uuid)
        await session.onComplete(generation: gen1, token: connectToken, result: .succeeded())
        #expect(await session.state == .discovering)

        guard case let .discover(_, discoverToken) = try #require(driver.snapshotCalls().last) else {
            Issue.record("Expected discover call")
            return
        }
        await session.onComplete(generation: gen1, token: discoverToken, result: .succeeded(characteristics: coffeeCharacteristics()))
        #expect(await session.state == .subscribing)

        guard case let .subscribe(_, subscribeToken, notifyEndpoint, indication) = try #require(driver.snapshotCalls().last) else {
            Issue.record("Expected subscribe call")
            return
        }
        #expect(notifyEndpoint == KnownGatt.coffeeNotify)
        #expect(indication == false)
        await session.onComplete(generation: gen1, token: subscribeToken, result: .succeeded())
        #expect(await session.state == .initializing)

        // Grab auth write token (handoff has occurred).
        guard case let .write(_, authToken, writeEndpoint, authFrame, _) = try #require(driver.snapshotCalls().last) else {
            Issue.record("Expected auth write call")
            return
        }
        #expect(writeEndpoint == KnownGatt.coffeeWrite)
        #expect(authFrame.sensitive == true)
        let handoffAt = try #require(await session.coffeeAuthenticationHandoffAt)
        #expect(handoffAt == 10_000)

        // 0x83 arriving BEFORE coffeeAuthenticationHandoffAt is ignored completely:
        // even after auth write callback succeeds, session MUST enter .synchronizing (NOT .ready).
        clock.advance(by: 50)
        await session.onNotification(
            generation: gen1,
            endpoint: KnownGatt.coffeeNotify,
            bytes: makeSettingsFrame(major: 1, minor: 1, patch: 6),
            capturedAtMs: handoffAt - 1
        )
        #expect(await session.state == .initializing)
        await session.onComplete(generation: gen1, token: authToken, result: .succeeded())
        #expect(await session.state == .synchronizing)
        // Fresh 0x83 arriving AFTER auth write callback transitions gen1 to .ready.
        clock.advance(by: 50)
        await session.onNotification(
            generation: gen1,
            endpoint: KnownGatt.coffeeNotify,
            bytes: makeSettingsFrame(major: 1, minor: 1, patch: 6),
            capturedAtMs: clock.now()
        )
        #expect(await session.state == .ready)

        // Fresh gen2 proves stale gen1 callbacks are dropped AND verifies post-handoff pre-callback 0x83:
        // it stays .initializing before auth write callback and replays only once auth write callback succeeds
        // (matching upstream DeviceSession.kt:599-602).
        try await session.connect(address: uuid, authentication: auth)
        let gen2 = await session.generation
        #expect(gen2 == gen1 + 1)

        // Stale callback and notification from gen1 must be silently dropped.
        let stateBeforeStale = await session.state
        await session.onComplete(generation: gen1, token: authToken, result: .succeeded())
        await session.onDisconnected(generation: gen1, reason: "stale drop")
        await session.onNotification(
            generation: gen1,
            endpoint: KnownGatt.coffeeNotify,
            bytes: makeSettingsFrame(major: 1, minor: 1, patch: 6),
            capturedAtMs: clock.now()
        )
        #expect(await session.state == stateBeforeStale)
        #expect(await session.generation == gen2)

        // Advance gen2 through connect -> discover -> subscribe -> auth write handoff.
        guard case let .connect(_, c2, _) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen2, token: c2, result: .succeeded())
        guard case let .discover(_, d2) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen2, token: d2, result: .succeeded(characteristics: coffeeCharacteristics()))
        guard case let .subscribe(_, s2, _, _) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen2, token: s2, result: .succeeded())
        guard case let .write(_, a2, _, _, _) = try #require(driver.snapshotCalls().last) else { return }
        let handoff2 = try #require(await session.coffeeAuthenticationHandoffAt)
        clock.set(handoff2 + 50)
        // Post-handoff 0x83 before auth write callback MUST keep .initializing.
        await session.onNotification(
            generation: gen2,
            endpoint: KnownGatt.coffeeNotify,
            bytes: makeSettingsFrame(major: 1, minor: 1, patch: 6),
            capturedAtMs: clock.now()
        )
        #expect(await session.state == .initializing)
        // Completing auth write publishes .synchronizing and replays the post-handoff frame -> .ready.
        await session.onComplete(generation: gen2, token: a2, result: .succeeded())
        #expect(await session.state == .ready)
        #expect(await session.observedFirmware == CoffeeFirmware(major: 1, minor: 1, patch: 6))

        // Firmware 1.1.2 transitions to .unsupported.
        clock.advance(by: 100)
        await session.onNotification(
            generation: gen2,
            endpoint: KnownGatt.coffeeNotify,
            bytes: makeSettingsFrame(major: 1, minor: 1, patch: 2),
            capturedAtMs: clock.now()
        )
        #expect(await session.state == .unsupported)

        // Independent gen3 check: auth write succeeds with zero 0x83 -> .synchronizing -> post-callback 0x83 -> .ready.
        try await session.connect(address: uuid, authentication: auth)
        let gen3 = await session.generation
        #expect(gen3 == gen2 + 1)
        guard case let .connect(_, c3, _) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen3, token: c3, result: .succeeded())
        guard case let .discover(_, d3) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen3, token: d3, result: .succeeded(characteristics: coffeeCharacteristics()))
        guard case let .subscribe(_, s3, _, _) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen3, token: s3, result: .succeeded())
        guard case let .write(_, a3, _, _, _) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen3, token: a3, result: .succeeded())
        #expect(await session.state == .synchronizing)
        clock.advance(by: 100)
        await session.onNotification(
            generation: gen3,
            endpoint: KnownGatt.coffeeNotify,
            bytes: makeSettingsFrame(major: 1, minor: 1, patch: 6),
            capturedAtMs: clock.now()
        )
        #expect(await session.state == .ready)

        // GuardedGattDriver blocks forbidden opcode (0x17) and invalid 0x04 temp without invoking delegate.
        driver.resetCalls()
        let guarded = GuardedGattDriver(role: .coffee, delegate: driver)
        let bad17 = try guarded.write(
            generation: 1,
            token: 99,
            endpoint: KnownGatt.coffeeWrite,
            frame: ByteFrame([0x17, 0x02, 0x00, 0x01, 0x00]),
            withResponse: true
        )
        if case .rejected = bad17 { } else { Issue.record("Expected 0x17 to be rejected, got \(bad17)") }
        #expect(driver.writeCalls().isEmpty)

        // Timemore scale subscribe timeout is 35s (vs coffee 5s).
        let scaleDriver = FakeGattDriver()
        let scaleSession = try DeviceSession(
            role: .scale,
            driver: scaleDriver,
            clock: { clock.now() },
            scaleAdapter: TimemoreDotScaleProtocolAdapter
        )
        let scaleUUID = "22222222-3333-4444-5555-666666666666"
        try await scaleSession.connect(address: scaleUUID)
        let sg = await scaleSession.generation
        guard case let .connect(_, sc, _) = try #require(scaleDriver.snapshotCalls().last) else { return }
        await scaleSession.onComplete(generation: sg, token: sc, result: .succeeded())
        guard case let .discover(_, sd) = try #require(scaleDriver.snapshotCalls().last) else { return }
        let timemoreBinding = try #require(TimemoreDotScaleProtocolAdapter.binding)
        let timemoreChars = [
            GattCharacteristicInfo(
                endpoint: GattEndpoint(serviceUUID: timemoreBinding.serviceUUID, characteristicUUID: timemoreBinding.writeUUID!),
                write: false,
                writeWithoutResponse: true,
                notify: false,
                indicate: false
            ),
            GattCharacteristicInfo(
                endpoint: GattEndpoint(serviceUUID: timemoreBinding.serviceUUID, characteristicUUID: timemoreBinding.notifyUUID),
                write: false,
                writeWithoutResponse: false,
                notify: true,
                indicate: false
            ),
        ]
        await scaleSession.onComplete(generation: sg, token: sd, result: .succeeded(characteristics: timemoreChars))
        #expect(await scaleSession.state == .subscribing)
        clock.advance(by: 34_999)
        await scaleSession.tick()
        #expect(await scaleSession.state == .subscribing)
        clock.advance(by: 1)
        await scaleSession.tick()
        #expect(await scaleSession.state == .failed)
    }

    @Test("GattQueue: single in-flight, cap 64, urgent preempts and evicts tail, beforeDispatch sends 0 bytes, disconnect yields .unknown without retry")
    func gattQueueSingleInFlightUrgentAndBeforeDispatch() async throws {
        let clock = TestClock(0)
        let driver = FakeGattDriver()
        let queue = GattQueue(driver: driver, clock: { clock.now() })
        let gen = try await queue.open()

        let results = LockedList<(String, GattOperationResult)>()
        let stopCmd = try CoffeeCommands.stop(slot: 7).frame

        // First operation occupies the single in-flight slot.
        let inFlightToken = try #require(await queue.enqueue(
            .write(endpoint: KnownGatt.coffeeWrite, frame: try CoffeeCommands.brewTemperature(celsius: 92).frame, withResponse: true),
            timeoutMs: 5_000,
            priority: .normal
        ) { result in
            results.append(("inflight", result))
        })
        #expect(driver.writeCalls().count == 1)

        // Fill all 64 pending slots.
        for i in 0..<64 {
            let temp = 90 + (i % 10)
            let token = await queue.enqueue(
                .write(endpoint: KnownGatt.coffeeWrite, frame: try CoffeeCommands.brewTemperature(celsius: temp).frame, withResponse: true),
                timeoutMs: 5_000,
                priority: .normal
            ) { result in
                results.append(("normal-\(i)", result))
            }
            #expect(token != nil)
        }
        #expect(driver.writeCalls().count == 1) // still single in-flight

        // 65th normal write is rejected with queue full.
        let overflowToken = await queue.enqueue(
            .write(endpoint: KnownGatt.coffeeWrite, frame: try CoffeeCommands.brewTemperature(celsius: 95).frame, withResponse: true),
            timeoutMs: 5_000,
            priority: .normal
        ) { result in
            results.append(("overflow", result))
        }
        #expect(overflowToken == nil)
        #expect(results.snapshot().contains { $0.0 == "overflow" && $0.1 == .failed(reason: "queue full") })

        // Urgent stop evicts the tail (normal-63) and preempts normal-0..62.
        let urgentToken = try #require(await queue.enqueue(
            .write(endpoint: KnownGatt.coffeeWrite, frame: stopCmd, withResponse: true),
            timeoutMs: 5_000,
            priority: .urgent
        ) { result in
            results.append(("urgent", result))
        })
        #expect(urgentToken != inFlightToken)
        #expect(results.snapshot().contains { $0.0 == "normal-63" && $0.1 == .cancelled(reason: "displaced by urgent stop") })

        // Completing in-flight dispatches urgent stop immediately ahead of normal-0.
        await queue.complete(generation: gen, token: inFlightToken, result: .succeeded())
        let writesAfterPreempt = driver.writeCalls()
        #expect(writesAfterPreempt.count == 2)
        #expect(writesAfterPreempt[1].frame == stopCmd)

        // Disconnect while urgent stop is in-flight yields .unknown and never auto-retries.
        let writeCountBeforeDisconnect = driver.writeCalls().count
        await queue.disconnect(reason: "link lost")
        #expect(results.snapshot().contains { $0.0 == "urgent" && $0.1 == .unknown(reason: "link lost") })
        #expect(results.snapshot().contains { $0.0 == "normal-0" && $0.1 == .cancelled(reason: "link lost") })
        #expect(driver.writeCalls().count == writeCountBeforeDisconnect)

        // Fresh generation: beforeDispatch == false at dequeue sends 0 bytes and returns .rejectedBeforeDispatch.
        driver.resetCalls()
        _ = try await queue.open()
        let guardResult = await queue.enqueue(
            .write(endpoint: KnownGatt.coffeeWrite, frame: stopCmd, withResponse: true),
            timeoutMs: 5_000,
            priority: .normal,
            beforeDispatch: { false }
        )
        #expect(guardResult == .rejectedBeforeDispatch(reason: "pre-dispatch guard rejected operation"))
        #expect(driver.writeCalls().isEmpty)
    }

    @Test("Review Focus #3: two-phase persistence barrier crash durability and ownership token revision enforcement")
    func twoPhasePersistenceBarrierCrashAndOwnership() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hoyi-barrier-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let uuid = "ABCDEF01-2345-6789-ABCD-EF0123456789"
        let recordURL = dir.appendingPathComponent("mw-record.json")
        let markerURL = dir.appendingPathComponent("mw-marker.json")

        let failRecordWrite = LockedFlag(true)
        let failMarkerClear = LockedFlag(false)
        let events = LockedList<String>()

        let fileRecord = RecoveryRecordStorage<MachineWriteRecoveryState.Record>.jsonFile(
            url: recordURL,
            defaultWhenMissing: MachineWriteRecoveryState.Record(kind: nil, address: nil),
            corruptedFallback: MachineWriteRecoveryState.Record(kind: .unknown, address: nil)
        )
        let fileMarker = RecoveryMarkerStorage<MachineWriteRecoveryState.Record>.jsonFile(
            url: markerURL,
            corruptedFallback: MachineWriteRecoveryState.Record(kind: .unknown, address: nil)
        )

        let faultBarrier = RecoveryPersistenceBarrier<MachineWriteRecoveryState.Record>(
            record: .init(
                read: { fileRecord.read() },
                write: { value in
                    events.append("record.write(\(value.pending))")
                    if failRecordWrite.get() { return false }
                    return fileRecord.write(value)
                }
            ),
            marker: .init(
                exists: { fileMarker.exists() },
                read: { fileMarker.read() },
                write: { value in
                    events.append("marker.write(\(value.pending))")
                    return fileMarker.write(value)
                },
                clear: {
                    events.append("marker.clear")
                    if failMarkerClear.get() { return false }
                    return fileMarker.clear()
                }
            ),
            isPending: { $0.pending || $0.address != nil }
        )

        // Simulated crash/failure after marker write leaves marker intact so fresh restart restores pending.
        let pendingRecord = MachineWriteRecoveryState.Record(kind: .setting, address: uuid)
        #expect(faultBarrier.write(pendingRecord) == false)
        #expect(events.snapshot() == ["marker.write(true)", "record.write(true)"])
        #expect(fileMarker.exists() == true)

        let cleanBarrier = RecoveryPersistenceBarrier<MachineWriteRecoveryState.Record>(
            recordURL: recordURL,
            markerURL: markerURL,
            defaultRecord: MachineWriteRecoveryState.Record(kind: nil, address: nil),
            corruptedFallback: MachineWriteRecoveryState.Record(kind: .unknown, address: nil),
            isPending: { $0.pending || $0.address != nil }
        )
        #expect(cleanBarrier.read() == pendingRecord)

        // Simulated marker clear failure during clear commit retains marker.
        failRecordWrite.set(false)
        failMarkerClear.set(true)
        let clearedRecord = MachineWriteRecoveryState.Record(kind: nil, address: nil)
        #expect(faultBarrier.write(clearedRecord) == false)
        #expect(fileMarker.exists() == true)
        #expect(cleanBarrier.read() == pendingRecord)

        // Simulated record clear failure retains marker too.
        failRecordWrite.set(true)
        failMarkerClear.set(false)
        #expect(faultBarrier.write(clearedRecord) == false)
        #expect(fileMarker.exists() == true)
        #expect(cleanBarrier.read() == pendingRecord)

        // Full clear succeeds only when both record write and marker clear succeed.
        failRecordWrite.set(false)
        failMarkerClear.set(false)
        #expect(faultBarrier.write(clearedRecord) == true)
        #expect(fileMarker.exists() == false)
        #expect(cleanBarrier.read() == clearedRecord)

        // TarePersistenceBarrier follows the same marker-first durability rule.
        let tareRecordURL = dir.appendingPathComponent("tare-record.json")
        let tareMarkerURL = dir.appendingPathComponent("tare-marker.flag")
        let failTareRecord = LockedFlag(true)
        let baseTareRecord = TareRecordStorage.file(url: tareRecordURL)
        let baseTareMarker = TareMarkerStorage.file(url: tareMarkerURL)
        let tareBarrier = TarePersistenceBarrier(
            record: .init(
                read: { baseTareRecord.read() },
                write: { pending in failTareRecord.get() ? false : baseTareRecord.write(pending) }
            ),
            marker: baseTareMarker
        )
        #expect(tareBarrier.write(pending: true) == false)
        #expect(baseTareMarker.exists() == true)
        #expect(tareBarrier.read() == true)
        failTareRecord.set(false)
        #expect(tareBarrier.write(pending: false) == true)
        #expect(baseTareMarker.exists() == false)
        #expect(tareBarrier.read() == false)

        // Re-arming the same address increments revision and rejects old RecoveryOwnership token on clear.
        let shotRecordURL = dir.appendingPathComponent("own-shot.json")
        let shotMarkerURL = dir.appendingPathComponent("own-shot-marker.json")
        let shotBarrier = RecoveryPersistenceBarrier<ShotRecoveryState.Record>(
            recordURL: shotRecordURL,
            markerURL: shotMarkerURL,
            defaultRecord: .init(pending: false, address: nil),
            corruptedFallback: .init(pending: true, address: nil),
            isPending: { $0.pending || $0.address != nil }
        )
        let liveShot = ShotRecoveryState(storage: .init(read: { shotBarrier.read() }, write: { shotBarrier.write($0) }))
        #expect(liveShot.arm(uuid) == true)
        let oldToken = try #require(liveShot.captureOwnership())
        #expect(liveShot.clear() == true)
        #expect(liveShot.arm(uuid) == true)
        let newToken = try #require(liveShot.captureOwnership())
        #expect(oldToken.revision != newToken.revision)
        #expect(liveShot.owns(oldToken) == false)
        #expect(liveShot.clear(owner: oldToken) == false)
        #expect(liveShot.pending == true)
        #expect(liveShot.clear(owner: newToken) == true)
        #expect(liveShot.pending == false)

        // SplitMachineWriteJournal blocks recovered entries from reserve and rejects mismatched canonical addresses.
        let recoveredEntry = SplitMachineWriteJournal.Entry(kind: .boiler, address: uuid, target: .boiler(.brew, enabled: true))
        let journal = SplitMachineWriteJournal(
            store: .init(
                read: { .pending([recoveredEntry]) },
                replace: { _ in true },
                clear: { true },
                settleRecovered: { expected, entry in expected == [recoveredEntry] && entry == recoveredEntry }
            )
        )
        #expect(journal.reserve(recoveredEntry) == nil)
        let recOwner = try #require(journal.recoveryOwner(for: recoveredEntry))
        #expect(journal.settleRecovered(recOwner) == true)
        #expect(journal.pending == .empty)
    }

    @Test("SleepScheduleFreshness: new 0x40 invalidates old 0x80; gap > 10s or age > 180s rejects completeness")
    func sleepScheduleDoubleReadbackFreshness() async throws {
        guard case let .valid(.sleepPart(firstA)) = HoyiCodec.decodeLive(makeSleepFirstFrame(enabledBits: 0xAA, sleepHour: 22, wakeHour: 7)),
              case let .valid(.sleepPart(secondA)) = HoyiCodec.decodeLive(makeSleepSecondFrame(sleepHour: 23, wakeHour: 8)),
              case let .valid(.sleepPart(firstB)) = HoyiCodec.decodeLive(makeSleepFirstFrame(enabledBits: 0x55, sleepHour: 21, wakeHour: 6)) else {
            Issue.record("Failed to decode sleep fixtures")
            return
        }

        // Valid pair within 10s gap and 180s age.
        #expect(SleepScheduleFreshness.isFresh(first: firstA, firstAtMs: 1_000, second: secondA, secondAtMs: 2_000, nowMs: 10_000) == true)
        #expect(SettingsFreshness.isFresh(receivedAtMs: 1_000, nowMs: 181_000) == true)
        #expect(SettingsFreshness.isFresh(receivedAtMs: 1_000, nowMs: 181_001) == false)

        // Gap > 10s rejects completeness.
        #expect(SleepScheduleFreshness.isFresh(first: firstA, firstAtMs: 1_000, second: secondA, secondAtMs: 11_000, nowMs: 11_000) == true)
        #expect(SleepScheduleFreshness.isFresh(first: firstA, firstAtMs: 1_000, second: secondA, secondAtMs: 11_001, nowMs: 11_001) == false)

        // Age > 180s rejects completeness.
        #expect(SleepScheduleFreshness.isFresh(first: firstA, firstAtMs: 1_000, second: secondA, secondAtMs: 2_000, nowMs: 181_000) == true)
        #expect(SleepScheduleFreshness.isFresh(first: firstA, firstAtMs: 1_000, second: secondA, secondAtMs: 2_000, nowMs: 181_001) == false)

        // DeviceSession: receiving a new 0x40 first-part invalidates old 0x80 tail.
        let clock = TestClock(1_000)
        let driver = FakeGattDriver()
        let auth = CoffeeAuthentication(
            time: WallClockDateTime(year: 2026, month: 12, day: 29, hour: 10, minute: 0, second: 0),
            password: "123456"
        )
        let session = try DeviceSession(role: .coffee, driver: driver, clock: { clock.now() }, wallClock: { auth.time })
        try await session.connect(address: "AAAAAAAA-1111-2222-3333-444444444444", authentication: auth)
        let gen = await session.generation

        guard case let .connect(_, ct, _) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen, token: ct, result: .succeeded())
        guard case let .discover(_, dt) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen, token: dt, result: .succeeded(characteristics: coffeeCharacteristics()))
        guard case let .subscribe(_, st, _, _) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen, token: st, result: .succeeded())
        guard case let .write(_, at, _, _, _) = try #require(driver.snapshotCalls().last) else { return }
        await session.onComplete(generation: gen, token: at, result: .succeeded())

        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsFrame(), capturedAtMs: clock.now())
        #expect(await session.state == .ready)
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleFrame(), capturedAtMs: clock.now())

        clock.advance(by: 500)
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: firstA.raw.bytes, capturedAtMs: clock.now())
        clock.advance(by: 1_000)
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: secondA.raw.bytes, capturedAtMs: clock.now())
        #expect(await session.latestWeeklySleepSchedule() != nil)

        // New 0x40 arrives -> old 0x80 tail is invalidated immediately.
        clock.advance(by: 1_000)
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: firstB.raw.bytes, capturedAtMs: clock.now())
        #expect(await session.sleepSecond == nil)
        #expect(await session.sleepSecondAtMs == nil)
        #expect(await session.latestWeeklySleepSchedule() == nil)

        // New 0x80 completes the pair again.
        clock.advance(by: 1_000)
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: secondA.raw.bytes, capturedAtMs: clock.now())
        #expect(await session.latestWeeklySleepSchedule() != nil)

        // After >180s age from first part, schedule is no longer fresh.
        clock.advance(by: 180_000)
        #expect(await session.latestWeeklySleepSchedule() == nil)
    }

    @Test("Fix Round 1 #1: RecoveryPersistenceBarrier and TarePersistenceBarrier serialize concurrent read/write")
    func persistenceBarriersSerializeConcurrentAccess() async {
        final class DepthTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var current = 0
            private(set) var maxDepth = 0
            private var rec = ShotRecoveryState.Record(pending: false, address: nil)
            private var mark: ShotRecoveryState.Record?

            func enter() {
                lock.withLock {
                    current += 1
                    if current > maxDepth { maxDepth = current }
                }
                Thread.sleep(forTimeInterval: 0.002)
            }

            func leave() {
                lock.withLock { current -= 1 }
            }

            func readRec() -> ShotRecoveryState.Record {
                enter(); defer { leave() }
                return lock.withLock { rec }
            }

            func writeRec(_ value: ShotRecoveryState.Record) -> Bool {
                enter(); defer { leave() }
                lock.withLock { rec = value }
                return true
            }

            func existsMark() -> Bool {
                enter(); defer { leave() }
                return lock.withLock { mark != nil }
            }

            func readMark() -> ShotRecoveryState.Record? {
                enter(); defer { leave() }
                return lock.withLock { mark }
            }

            func writeMark(_ value: ShotRecoveryState.Record) -> Bool {
                enter(); defer { leave() }
                lock.withLock { mark = value }
                return true
            }

            func clearMark() -> Bool {
                enter(); defer { leave() }
                lock.withLock { mark = nil }
                return true
            }
        }

        final class TareTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var current = 0
            private(set) var maxDepth = 0
            private var rec = false
            private var armed = false

            func enter() {
                lock.withLock {
                    current += 1
                    if current > maxDepth { maxDepth = current }
                }
                Thread.sleep(forTimeInterval: 0.002)
            }

            func leave() {
                lock.withLock { current -= 1 }
            }

            func readRec() -> Bool {
                enter(); defer { leave() }
                return lock.withLock { rec }
            }

            func writeRec(_ value: Bool) -> Bool {
                enter(); defer { leave() }
                lock.withLock { rec = value }
                return true
            }

            func existsMark() -> Bool {
                enter(); defer { leave() }
                return lock.withLock { armed }
            }

            func armMark() -> Bool {
                enter(); defer { leave() }
                lock.withLock { armed = true }
                return true
            }

            func clearMark() -> Bool {
                enter(); defer { leave() }
                lock.withLock { armed = false }
                return true
            }
        }

        let uuid = "ABCDEF01-2345-6789-ABCD-EF0123456789"
        let recTracker = DepthTracker()
        let recBarrier = RecoveryPersistenceBarrier<ShotRecoveryState.Record>(
            record: .init(read: { recTracker.readRec() }, write: { recTracker.writeRec($0) }),
            marker: .init(
                exists: { recTracker.existsMark() },
                read: { recTracker.readMark() },
                write: { recTracker.writeMark($0) },
                clear: { recTracker.clearMark() }
            ),
            isPending: { $0.pending || $0.address != nil }
        )

        let tareTracker = TareTracker()
        let tareBarrier = TarePersistenceBarrier(
            record: .init(read: { tareTracker.readRec() }, write: { tareTracker.writeRec($0) }),
            marker: .init(exists: { tareTracker.existsMark() }, arm: { tareTracker.armMark() }, clear: { tareTracker.clearMark() })
        )

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                group.addTask {
                    if i % 3 == 0 {
                        _ = recBarrier.write(.init(pending: true, address: uuid))
                        _ = tareBarrier.write(pending: true)
                    } else if i % 3 == 1 {
                        _ = recBarrier.write(.init(pending: false, address: nil))
                        _ = tareBarrier.write(pending: false)
                    } else {
                        _ = recBarrier.read()
                        _ = tareBarrier.read()
                    }
                }
            }
        }

        #expect(recTracker.maxDepth == 1)
        #expect(tareTracker.maxDepth == 1)
    }

    @Test("Fix Round 1 #2: SplitMachineWriteJournal.Store uses optional atomic replaceExpected and clearExpected CAS hooks")
    func splitJournalUsesAtomicCasHooks() throws {
        let uuid = "ABCDEF01-2345-6789-ABCD-EF0123456789"
        let entry = SplitMachineWriteJournal.Entry(kind: .boiler, address: uuid, target: .boiler(.brew, enabled: true))

        let fallbackReplaceCalls = LockedList<[SplitMachineWriteJournal.Entry]>()
        let fallbackClearCalls = LockedList<Bool>()
        let casReplaceCalls = LockedList<([SplitMachineWriteJournal.Entry], [SplitMachineWriteJournal.Entry])>()
        let casClearCalls = LockedList<[SplitMachineWriteJournal.Entry]>()
        let allowCasReplace = LockedFlag(true)
        let allowCasClear = LockedFlag(false)

        let journal = SplitMachineWriteJournal(
            store: .init(
                read: { .empty },
                replace: {
                    fallbackReplaceCalls.append($0)
                    return true
                },
                clear: {
                    fallbackClearCalls.append(true)
                    return true
                },
                replaceExpected: { expected, replacement in
                    casReplaceCalls.append((expected, replacement))
                    return allowCasReplace.get()
                },
                clearExpected: { expected in
                    casClearCalls.append(expected)
                    return allowCasClear.get()
                }
            )
        )

        let owner = try #require(journal.reserve(entry))
        #expect(casReplaceCalls.snapshot().count == 1)
        #expect(casReplaceCalls.snapshot()[0].0 == [])
        #expect(casReplaceCalls.snapshot()[0].1 == [entry])
        #expect(fallbackReplaceCalls.snapshot().isEmpty)

        // Rejected CAS clearExpected flips snapshot to .blocked and clears ownership without calling fallback clear.
        #expect(journal.settle(owner) == false)
        #expect(casClearCalls.snapshot() == [[entry]])
        #expect(fallbackClearCalls.snapshot().isEmpty)
        #expect(journal.pending == .blocked)
        #expect(journal.owns(owner) == false)

        // Mismatched replaceExpected also rejects without invoking fallback replace.
        allowCasReplace.set(false)
        let journal2 = SplitMachineWriteJournal(
            store: .init(
                read: { .empty },
                replace: {
                    fallbackReplaceCalls.append($0)
                    return true
                },
                clear: { true },
                replaceExpected: { expected, replacement in
                    casReplaceCalls.append((expected, replacement))
                    return allowCasReplace.get()
                }
            )
        )
        #expect(journal2.reserve(entry) == nil)
        #expect(journal2.pending == .blocked)
        #expect(fallbackReplaceCalls.snapshot().isEmpty)
    }

    @Test("Fix Round 1 #3: Monotonic instanceID and domain reject stale tokens after instance deallocation and across domains")
    func recoveryOwnershipRejectsDeallocatedInstanceAndCrossDomainTokens() throws {
        let uuid = "ABCDEF01-2345-6789-ABCD-EF0123456789"
        final class SharedShotStorage: @unchecked Sendable {
            private let lock = NSLock()
            var record = ShotRecoveryState.Record(pending: false, address: nil)
            func read() -> ShotRecoveryState.Record { lock.withLock { record } }
            func write(_ value: ShotRecoveryState.Record) -> Bool { lock.withLock { record = value }; return true }
        }

        let shotStore = SharedShotStorage()
        var staleShotToken: RecoveryOwnership?
        do {
            let first = ShotRecoveryState(storage: .init(read: { shotStore.read() }, write: { shotStore.write($0) }))
            #expect(first.arm(uuid) == true)
            staleShotToken = first.captureOwnership()
        }
        let oldShotToken = try #require(staleShotToken)
        #expect(oldShotToken.domain == .shot)

        // New instance created after previous instance deallocated must never match old token even with same revision/storage.
        let second = ShotRecoveryState(storage: .init(read: { shotStore.read() }, write: { shotStore.write($0) }))
        let currentShotToken = try #require(second.captureOwnership())
        #expect(currentShotToken.instanceID != oldShotToken.instanceID)
        #expect(second.owns(oldShotToken) == false)
        #expect(second.clear(owner: oldShotToken) == false)
        #expect(second.pending == true)

        // Cross-domain forged token with identical instanceID & revision must be rejected.
        let forgedCrossDomain = RecoveryOwnership(
            domain: .machineWrite,
            instanceID: currentShotToken.instanceID,
            revision: currentShotToken.revision
        )
        #expect(second.owns(forgedCrossDomain) == false)
        #expect(second.clear(owner: forgedCrossDomain) == false)
        #expect(second.clear(owner: currentShotToken) == true)

        // Same check for MachineWriteRecoveryState.
        final class SharedMWStorage: @unchecked Sendable {
            private let lock = NSLock()
            var record = MachineWriteRecoveryState.Record(kind: nil, address: nil)
            func read() -> MachineWriteRecoveryState.Record { lock.withLock { record } }
            func write(_ value: MachineWriteRecoveryState.Record) -> Bool { lock.withLock { record = value }; return true }
        }
        let mwStore = SharedMWStorage()
        var staleMWToken: RecoveryOwnership?
        do {
            let mw1 = MachineWriteRecoveryState(storage: .init(read: { mwStore.read() }, write: { mwStore.write($0) }))
            #expect(mw1.arm(kind: .setting, address: uuid) == true)
            staleMWToken = mw1.captureOwnership()
        }
        let oldMWToken = try #require(staleMWToken)
        #expect(oldMWToken.domain == .machineWrite)

        let mw2 = MachineWriteRecoveryState(storage: .init(read: { mwStore.read() }, write: { mwStore.write($0) }))
        let curMWToken = try #require(mw2.captureOwnership())
        #expect(curMWToken.instanceID != oldMWToken.instanceID)
        #expect(mw2.owns(oldMWToken) == false)
        #expect(mw2.clear(owner: oldMWToken) == false)
        let forgedShotDomain = RecoveryOwnership(
            domain: .shot,
            instanceID: curMWToken.instanceID,
            revision: curMWToken.revision
        )
        #expect(mw2.owns(forgedShotDomain) == false)
        #expect(mw2.clear(owner: curMWToken) == true)

        // SplitMachineWriteJournal rejects stale ownership token after deallocation & re-creation.
        final class StatefulJournalStore: @unchecked Sendable {
            private let lock = NSLock()
            var snapshot: SplitMachineWriteJournal.Snapshot = .empty
            func read() -> SplitMachineWriteJournal.Snapshot { lock.withLock { snapshot } }
            func replace(_ entries: [SplitMachineWriteJournal.Entry]) -> Bool {
                lock.withLock { snapshot = .pending(entries) }
                return true
            }
            func clear() -> Bool {
                lock.withLock { snapshot = .empty }
                return true
            }
        }
        let entry = SplitMachineWriteJournal.Entry(kind: .boiler, address: uuid, target: .boiler(.brew, enabled: true))
        var staleJournalOwner: SplitMachineWriteJournal.Ownership?
        do {
            let s1 = StatefulJournalStore()
            let j1 = SplitMachineWriteJournal(store: .init(read: { s1.read() }, replace: { s1.replace($0) }, clear: { s1.clear() }))
            staleJournalOwner = j1.reserve(entry)
        }
        let oldJournalOwner = try #require(staleJournalOwner)
        let s2 = StatefulJournalStore()
        let j2 = SplitMachineWriteJournal(store: .init(read: { s2.read() }, replace: { s2.replace($0) }, clear: { s2.clear() }))
        let curJournalOwner = try #require(j2.reserve(entry))
        #expect(curJournalOwner.instanceID != oldJournalOwner.instanceID)
        #expect(j2.owns(oldJournalOwner) == false)
        #expect(j2.settle(oldJournalOwner) == false)
        #expect(j2.settle(curJournalOwner) == true)
    }

    @HoyiSessionActor
    @Test("Live BLE Hotfix: writeSetting arms BoilerReadback, emits bounded 0x01 at +250ms/+1250ms without control replay, and clears on 0x83")
    func writeSettingBoilerReadbackRefreshTimingAndReconciliation() throws {
        let clock = TestClock(10_000)
        let driver = FakeGattDriver()
        let auth = CoffeeAuthentication(
            time: WallClockDateTime(year: 2026, month: 12, day: 29, hour: 10, minute: 0, second: 0),
            password: "123456"
        )
        let uuid = "11111111-2222-3333-4444-555555555555"
        let tracker = SettingsWriteTracker()
        let receivedSettings = LockedList<CoffeeSettings>()
        final class SerialBox: @unchecked Sendable {
            private let lock = NSLock()
            var value: UInt64 = 0
            func next() -> UInt64 { lock.withLock { value += 1; return value } }
            func current() -> UInt64 { lock.withLock { value } }
        }
        let serials = SerialBox()

        let session = try DeviceSession(
            role: .coffee,
            driver: driver,
            clock: { clock.now() },
            wallClock: { auth.time },
            coffeeFrame: { frame, _ in
                if case .settings(let s) = frame {
                    receivedSettings.append(s)
                    _ = serials.next()
                }
            }
        )

        // Boot coffee session to .ready with brewTempC = 92.
        try session.connect(address: uuid, authentication: auth)
        let gen = session.generation
        func completeLast(_ result: GattOperationResult = .succeeded()) {
            guard let last = driver.snapshotCalls().last else { return }
            switch last {
            case .connect(let g, let t, _),
                 .discover(let g, let t),
                 .requestMtu(let g, let t, _),
                 .subscribe(let g, let t, _, _),
                 .write(let g, let t, _, _, _):
                session.onComplete(generation: g, token: t, result: result)
            case .disconnect, .close:
                break
            }
        }
        completeLast()
        completeLast(.succeeded(characteristics: coffeeCharacteristics()))
        completeLast()
        completeLast()
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsFrame(brewTempC: 92), capturedAtMs: clock.now())
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleFrame(brewTempHundredths: 9200), capturedAtMs: clock.now())
        #expect(session.state == .ready)

        func advanceAndTick(_ delta: Int64) {
            clock.advance(by: delta)
            session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleFrame(brewTempHundredths: 9200), capturedAtMs: clock.now())
            session.tick()
        }

        // 1. Brew temperature setting write (0x04) -> GATT OK -> bounded 0x01 at +250ms and +1250ms, never replaying 0x04.
        let writesBefore = driver.writeCalls().count
        let token = try #require(tracker.begin(.brewTemperature(celsius: 94)))
        let refreshAttempts = LockedList<Int>()
        session.writeSetting(.brewTemperature(celsius: 94), beforeDispatch: {
            tracker.permitsWrite(token: token)
        }, callback: { result in
            _ = tracker.written(token: token, result: result, sampleSerial: serials.current())
            if result.isSuccess {
                session.refreshBoilerSettings(beforeDispatch: {
                    tracker.permitsBoilerRefresh(token: token)
                }, outcome: { attempt, _ in
                    refreshAttempts.append(attempt)
                })
            }
        })
        completeLast()
        #expect(tracker.state == .waitingReadback)

        // +249ms: no 0x01 emitted yet.
        advanceAndTick(249)
        #expect(driver.writeCalls().count == writesBefore + 1)

        // +250ms: first 15-byte 0x01 time-sync emitted.
        advanceAndTick(1)
        let afterFirstSync = driver.writeCalls().dropFirst(writesBefore)
        #expect(afterFirstSync.map { $0.frame.bytes.first } == [0x04, 0x01])
        #expect(afterFirstSync.last?.frame.count == 15)
        #expect(afterFirstSync.last?.frame.sensitive == true)
        completeLast()
        #expect(refreshAttempts.snapshot() == [1])

        // First sync receives no 0x83 -> +1250ms emits second 0x01 (still only 1x 0x04 control write!).
        advanceAndTick(1_000)
        let afterSecondSync = driver.writeCalls().dropFirst(writesBefore)
        #expect(afterSecondSync.map { $0.frame.bytes.first } == [0x04, 0x01, 0x01])
        completeLast()
        #expect(refreshAttempts.snapshot() == [1, 2])

        // Receive matching 0x83 -> tracker confirms, readback cleared, zero further writes through +6000ms.
        clock.advance(by: 50)
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsFrame(brewTempC: 94), capturedAtMs: clock.now())
        let confirmedSettings = try #require(session.lastSettings)
        #expect(tracker.observe(sampleSerial: serials.current(), settings: confirmedSettings) == true)
        #expect(tracker.state == .confirmed)
        session.clearBoilerSettingsReadback()

        let writesAfterConfirm = driver.writeCalls().count
        advanceAndTick(5_000)
        #expect(driver.writeCalls().count == writesAfterConfirm)

        // 2. Failed setting write NEVER arms boilerReadback or sends 0x01 refresh.
        let failWritesBefore = driver.writeCalls().count
        let failToken = try #require(tracker.begin(.brewTemperature(celsius: 95)))
        session.writeSetting(.brewTemperature(celsius: 95), beforeDispatch: {
            tracker.permitsWrite(token: failToken)
        }, callback: { result in
            _ = tracker.written(token: failToken, result: result, sampleSerial: serials.current())
        })
        completeLast(.failed(reason: "gatt write rejected"))
        advanceAndTick(250)
        advanceAndTick(1_000)
        #expect(driver.writeCalls().count == failWritesBefore + 1)
        #expect(session.canRefreshUnknownBoilerSettings == false)

        // 3. Boiler heating toggle sets boilerReconciliationReady only after 0x01 sync dispatches.
        let boilerWritesBefore = driver.writeCalls().count
        let boilerToken = try #require(tracker.begin(.brewHeating(false)))
        session.writeSetting(.brewHeating(false), beforeDispatch: {
            tracker.permitsWrite(token: boilerToken)
        }, callback: { result in
            _ = tracker.written(token: boilerToken, result: result, sampleSerial: serials.current())
            if result.isSuccess {
                session.refreshBoilerSettings(beforeDispatch: {
                    tracker.permitsBoilerRefresh(token: boilerToken)
                })
            }
        })
        completeLast()
        #expect(session.boilerReconciliationReady == false)
        advanceAndTick(250)
        #expect(session.boilerReconciliationReady == true)
        let boilerOps = driver.writeCalls().dropFirst(boilerWritesBefore).map { $0.frame.bytes.first }
        #expect(boilerOps == [0x0C, 0x01])
        completeLast()

        // Post-sync mismatched 0x83 (brewHeating still true) reconciles cleanly.
        clock.advance(by: 50)
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsFrame(flags: 0x3C, brewTempC: 94), capturedAtMs: clock.now())
        let mismatched = try #require(session.lastSettings)
        #expect(tracker.observe(sampleSerial: serials.current(), settings: mismatched, reconcileBoilerMismatch: session.boilerReconciliationReady) == false)
        #expect(tracker.state == .reconciled)
        session.clearBoilerSettingsReadback()
    }

    @Test("Live BLE Hotfix: DiFluid difluid-dd-legacy (00dd/aa01 shared endpoint) tolerates benign init ACKs and decodes gram weights")
    func difluidDDLegacySharedEndpointDecodesWeightsAfterBenignAcks() async throws {
        let clock = TestClock(20_000)
        let driver = FakeGattDriver()
        let observations = LockedList<ScaleObservation>()
        let diagnostics = LockedList<String>()
        let uuid = "22222222-3333-4444-5555-666666666666"

        let session = try DeviceSession(
            role: .scale,
            driver: driver,
            clock: { clock.now() },
            scaleObservation: { observations.append($0) },
            diagnostic: { diagnostics.append($0) },
            scaleAdapter: DiFluidTiScaleProtocolAdapter
        )

        try await session.connect(address: uuid)
        let gen = await session.generation
        func completeLast(_ result: GattOperationResult = .succeeded()) async {
            guard let last = driver.snapshotCalls().last else { return }
            switch last {
            case .connect(let g, let t, _),
                 .discover(let g, let t),
                 .requestMtu(let g, let t, _),
                 .subscribe(let g, let t, _, _),
                 .write(let g, let t, _, _, _):
                await session.onComplete(generation: g, token: t, result: result)
            case .disconnect, .close:
                break
            }
        }

        // Exact Mb Ti GATT profile seen on real hardware: 00dd/ff01 + 00dd/aa01 (notify + write).
        let aa01 = GattEndpoint(serviceUUID: "000000dd-0000-1000-8000-00805f9b34fb", characteristicUUID: "0000aa01-0000-1000-8000-00805f9b34fb")
        let ff01 = GattEndpoint(serviceUUID: "000000dd-0000-1000-8000-00805f9b34fb", characteristicUUID: "0000ff01-0000-1000-8000-00805f9b34fb")
        await completeLast()
        await completeLast(.succeeded(characteristics: [
            GattCharacteristicInfo(endpoint: ff01, write: true, writeWithoutResponse: false, notify: true, indicate: false),
            GattCharacteristicInfo(endpoint: aa01, write: true, writeWithoutResponse: false, notify: true, indicate: false),
        ]))
        await completeLast()
        #expect(await session.state == .initializing)

        // Drive all 4 DiFluid init writes (500ms, 1000ms, 1200ms, 1400ms) on shared 00dd/aa01.
        for delta in [Int64(500), 500, 200, 200] {
            clock.advance(by: delta)
            await session.tick()
            await completeLast()
        }
        #expect(await session.state == .synchronizing)
        #expect(driver.writeCalls().map(\.frame.hex) == [
            "DFDF01000101C1",
            "DFDF01040100C4",
            "DFDF010400C3",
            "DFDF030500C6",
        ])
        #expect(driver.writeCalls().allSatisfy { $0.endpoint == aa01 })

        // Benign unit ACK (DFDF01040100C4) & device status (battery 100%) are non-weight frames: session stays synchronizing.
        let unitAck = try #require(ByteFrame(hex: "DFDF01040100C4")).bytes
        let statusFrame = try #require(ByteFrame(hex: "DFDF030508056401000000000038")).bytes
        clock.advance(by: 10)
        await session.onNotification(generation: gen, endpoint: aa01, bytes: unitAck, capturedAtMs: clock.now())
        clock.advance(by: 10)
        await session.onNotification(generation: gen, endpoint: aa01, bytes: statusFrame, capturedAtMs: clock.now())
        #expect(await session.state == .synchronizing)

        // 13-byte gram weight frame (76.00g) transitions session to .ready and publishes observation with battery=100.
        let weightFrame = try #require(ByteFrame(hex: "DFDF03000D000002F800000000000A27B000A9")).bytes
        clock.advance(by: 10)
        await session.onNotification(generation: gen, endpoint: aa01, bytes: weightFrame, capturedAtMs: clock.now())
        #expect(await session.state == .ready)
        let obs = try #require(observations.snapshot().last)
        #expect(obs.hundredthsGram == 7_600)
        #expect(obs.batteryPercent == 100)
        #expect(obs.unitVerified == true)
    }

    @HoyiSessionActor
    @Test("Round 2 BLE Audit (C1/C2/C3/I1): sleep schedule readback refresh, cup reset 0x01 refresh, stale sleep schedule wait, and sync-cut boiler reconciliation")
    func round2SessionReadbackRefreshAndSyncCutParity() throws {
        let clock = TestClock(10_000)
        let driver = FakeGattDriver()
        let auth = CoffeeAuthentication(
            time: WallClockDateTime(year: 2026, month: 12, day: 29, hour: 10, minute: 0, second: 0),
            password: "123456"
        )
        let uuid = "11111111-2222-3333-4444-555555555555"

        func makeSleepPart1(_ schedule: WeeklySleepSchedule) -> [UInt8] {
            var enabledBits: UInt8 = 0
            for (idx, day) in schedule.days.enumerated() where day.enabled {
                enabledBits |= UInt8(0x80 >> idx)
            }
            var body: [UInt8] = [0x83, 0x40, enabledBits]
            for idx in 0..<4 {
                let t = schedule.days[idx].time
                body.append(contentsOf: [UInt8(t.sleepHour), UInt8(t.sleepMinute), UInt8(t.wakeHour), UInt8(t.wakeMinute)])
            }
            return withXorTrailer(body)
        }

        func makeSleepPart2(_ schedule: WeeklySleepSchedule) -> [UInt8] {
            var body: [UInt8] = [0x83, 0x80]
            for idx in 4..<7 {
                let t = schedule.days[idx].time
                body.append(contentsOf: [UInt8(t.sleepHour), UInt8(t.sleepMinute), UInt8(t.wakeHour), UInt8(t.wakeMinute)])
            }
            return withXorTrailer(body)
        }

        let baseSchedule = try WeeklySleepSchedule(days: (0..<7).map { _ in
            WeeklySleepDay(enabled: true, time: SleepDay(sleepHour: 23, sleepMinute: 0, wakeHour: 7, wakeMinute: 0))
        })
        let updatedSchedule = try WeeklySleepSchedule(days: (0..<7).map { idx in
            WeeklySleepDay(enabled: idx != 0, time: SleepDay(sleepHour: 22, sleepMinute: 30, wakeHour: 6, wakeMinute: 45))
        })

        let session = try DeviceSession(
            role: .coffee,
            driver: driver,
            clock: { clock.now() },
            wallClock: { auth.time }
        )

        try session.connect(address: uuid, authentication: auth)
        let gen = session.generation
        func completeLast(_ result: GattOperationResult = .succeeded()) {
            guard let last = driver.snapshotCalls().last else { return }
            switch last {
            case .connect(let g, let t, _),
                 .discover(let g, let t),
                 .requestMtu(let g, let t, _),
                 .subscribe(let g, let t, _, _),
                 .write(let g, let t, _, _, _):
                session.onComplete(generation: g, token: t, result: result)
            case .disconnect, .close:
                break
            }
        }
        func advanceAndTick(_ delta: Int64, cupCount: UInt16 = 42) {
            clock.advance(by: delta)
            session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleFrame(brewTempHundredths: 9300, cupCount: cupCount), capturedAtMs: clock.now())
            session.tick()
        }

        completeLast()
        completeLast(.succeeded(characteristics: coffeeCharacteristics()))
        completeLast()
        completeLast()
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsFrame(flags: 0x3C, brewTempC: 93, cupCount: 42), capturedAtMs: clock.now())
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSleepPart1(baseSchedule), capturedAtMs: clock.now())
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSleepPart2(baseSchedule), capturedAtMs: clock.now())
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleFrame(brewTempHundredths: 9300, cupCount: 42), capturedAtMs: clock.now())
        #expect(session.state == .ready)

        // C1: writeSleepSchedule (2x 0x09 spaced 500ms) arms SleepScheduleReadback; refresh emits 0x01 at +700ms and +4200ms without replaying 0x09.
        let c1WritesBefore = driver.writeCalls().count
        let scheduleDone = LockedList<GattOperationResult>()
        let scheduleAttempts = LockedList<Int>()
        session.writeSleepSchedule(updatedSchedule, expected: baseSchedule) { result in
            scheduleDone.append(result)
            if result.isSuccess {
                session.refreshSleepScheduleReadback(beforeDispatch: { true }) { attempt, _ in
                    scheduleAttempts.append(attempt)
                }
            }
        }
        #expect(driver.writeCalls().count == c1WritesBefore + 1)
        #expect(driver.writeCalls().last?.frame.bytes.first == 0x09)
        completeLast()
        advanceAndTick(499)
        #expect(driver.writeCalls().count == c1WritesBefore + 1)
        advanceAndTick(1)
        #expect(driver.writeCalls().count == c1WritesBefore + 2)
        #expect(driver.writeCalls().last?.frame.bytes.first == 0x09)
        completeLast()
        #expect(scheduleDone.snapshot().last?.isSuccess == true)

        // +699ms after pkt2: no 0x01 yet; +700ms emits attempt 1 (0x01, 15 bytes).
        advanceAndTick(699)
        #expect(driver.writeCalls().count == c1WritesBefore + 2)
        advanceAndTick(1)
        #expect(driver.writeCalls().dropFirst(c1WritesBefore).map { $0.frame.bytes.first } == [0x09, 0x09, 0x01])
        completeLast()
        #expect(scheduleAttempts.snapshot() == [1])

        // Attempt 2 waits full 3500ms spacing (+4200ms total).
        advanceAndTick(3_499)
        #expect(driver.writeCalls().count == c1WritesBefore + 3)
        advanceAndTick(1)
        #expect(driver.writeCalls().dropFirst(c1WritesBefore).map { $0.frame.bytes.first } == [0x09, 0x09, 0x01, 0x01])
        completeLast()
        #expect(scheduleAttempts.snapshot() == [1, 2])

        // Receiving both updated sleep parts + clearing readback stops any further refresh.
        clock.advance(by: 20)
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSleepPart1(updatedSchedule), capturedAtMs: clock.now())
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSleepPart2(updatedSchedule), capturedAtMs: clock.now())
        session.clearSleepScheduleReadback()
        #expect(session.canRefreshUnknownSleepSchedule == false)

        // C2: resetCupCount (0x0A) arms CupResetRefresh; refreshCupResetSettings emits 1 bounded 0x01, never replays 0x0A.
        let c2WritesBefore = driver.writeCalls().count
        let cupWriteDone = LockedList<GattOperationResult>()
        session.resetCupCount(expectedCount: 42) { cupWriteDone.append($0) }
        #expect(driver.writeCalls().dropFirst(c2WritesBefore).map { $0.frame.bytes.first } == [0x0A])
        completeLast()
        #expect(cupWriteDone.snapshot().last?.isSuccess == true)
        #expect(session.canRefreshCupResetSettings == true)

        let cupRefreshRes = LockedList<GattOperationResult>()
        session.refreshCupResetSettings(beforeDispatch: { true }) { cupRefreshRes.append($0) }
        #expect(driver.writeCalls().dropFirst(c2WritesBefore).map { $0.frame.bytes.first } == [0x0A, 0x01])
        #expect(session.canRefreshCupResetSettings == false)
        completeLast()
        #expect(cupRefreshRes.snapshot().last?.isSuccess == true)

        // Second refresh MUST fail (strictly one-shot, never replays 0x0A or 0x01).
        let secondCupRefresh = LockedList<GattOperationResult>()
        session.refreshCupResetSettings(beforeDispatch: { true }) { secondCupRefresh.append($0) }
        #expect(secondCupRefresh.snapshot().last?.isSuccess == false)
        #expect(driver.writeCalls().count == c2WritesBefore + 2)

        // C3: refreshStaleSettings(requireSleepSchedule: true) waits for 0x83 AND BOTH 0x83 0x40 + 0x83 0x80!
        advanceAndTick(190_000, cupCount: 0)
        let staleDone = LockedList<GattOperationResult>()
        session.refreshStaleSettings(beforeDispatch: { true }, forceFreshReadback: true, requireSleepSchedule: true) {
            staleDone.append($0)
        }
        completeLast()
        clock.advance(by: 10)
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsFrame(flags: 0x3C, brewTempC: 93, cupCount: 0), capturedAtMs: clock.now())
        #expect(staleDone.snapshot().isEmpty)
        clock.advance(by: 10)
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSleepPart1(updatedSchedule), capturedAtMs: clock.now())
        #expect(staleDone.snapshot().isEmpty)
        clock.advance(by: 10)
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSleepPart2(updatedSchedule), capturedAtMs: clock.now())
        #expect(staleDone.snapshot().last?.isSuccess == true)

        // I1: qualifiesBoilerSyncedSettings rejects pre-sync 0x83 and accepts post-sync 0x83 (including manual resync past 6s).
        session.writeSetting(.brewHeating(false)) { result in
            if result.isSuccess {
                session.refreshBoilerSettings(beforeDispatch: { true })
            }
        }
        completeLast()
        // Pre-sync 0x83 before +250ms 0x01 MUST NOT qualify for boiler mismatch reconciliation!
        clock.advance(by: 50)
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsFrame(flags: 0x3C, brewTempC: 93, cupCount: 0), capturedAtMs: clock.now())
        #expect(session.qualifiesBoilerSyncedSettings(intent: .brewHeating(false)) == false)

        // Let original 6s automatic window expire, then run explicit manual unknown resync at +7000ms.
        advanceAndTick(200, cupCount: 0) // +250ms attempt 1
        completeLast()
        advanceAndTick(6_500, cupCount: 0) // past 6s automatic deadline
        #expect(session.canRefreshUnknownBoilerSettings == true)
        session.refreshUnknownBoilerSettings(beforeDispatch: { true })
        advanceAndTick(250, cupCount: 0)
        completeLast()
        // Post-manual-sync 0x83 qualifies even past original 6s automatic deadline!
        clock.advance(by: 30)
        session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsFrame(flags: 0x3C, brewTempC: 93, cupCount: 0), capturedAtMs: clock.now())
        #expect(session.qualifiesBoilerSyncedSettings(intent: .brewHeating(false)) == true)
        session.clearBoilerSettingsReadback()
    }
}
