import Foundation
import Testing
@testable import HoyiProtocol
@testable import HoyiSession

// MARK: - Test Infrastructure

private final class StepClock: @unchecked Sendable {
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

private enum SessionDriverCall: Equatable, Sendable {
    case connect(generation: UInt64, token: UInt64, address: String)
    case discover(generation: UInt64, token: UInt64)
    case requestMtu(generation: UInt64, token: UInt64, mtu: Int)
    case subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool)
    case write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool)
    case disconnect(generation: UInt64)
    case close(generation: UInt64)
}

private final class RecordingGattDriver: GattTransportDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [SessionDriverCall] = []

    func allCalls() -> [SessionDriverCall] {
        lock.withLock { calls }
    }

    func lastCall() -> SessionDriverCall? {
        lock.withLock { calls.last }
    }

    func writeFrames() -> [ByteFrame] {
        lock.withLock {
            calls.compactMap {
                if case let .write(_, _, _, frame, _) = $0 { return frame }
                return nil
            }
        }
    }

    func writeCalls() -> [(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool)] {
        lock.withLock {
            calls.compactMap {
                if case let .write(g, t, e, f, r) = $0 { return (g, t, e, f, r) }
                return nil
            }
        }
    }

    func disconnectCount() -> Int {
        lock.withLock {
            calls.filter { if case .disconnect = $0 { return true }; return false }.count
        }
    }

    func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        lock.withLock { calls.append(.connect(generation: generation, token: token, address: address)) }
        return .accepted
    }

    func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        lock.withLock { calls.append(.discover(generation: generation, token: token)) }
        return .accepted
    }

    func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        lock.withLock { calls.append(.requestMtu(generation: generation, token: token, mtu: mtu)) }
        return .accepted
    }

    func subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool) throws -> GattDriverSubmission {
        lock.withLock { calls.append(.subscribe(generation: generation, token: token, endpoint: endpoint, indication: indication)) }
        return .accepted
    }

    func write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool) throws -> GattDriverSubmission {
        lock.withLock { calls.append(.write(generation: generation, token: token, endpoint: endpoint, frame: frame, withResponse: withResponse)) }
        return .accepted
    }

    func disconnect(generation: UInt64) {
        lock.withLock { calls.append(.disconnect(generation: generation)) }
    }

    func close(generation: UInt64) throws {
        lock.withLock { calls.append(.close(generation: generation)) }
    }
}

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) { self.value = initial }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
}

private final class ResultLog<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ item: T) { lock.withLock { items.append(item) } }
    func snapshot() -> [T] { lock.withLock { items } }
}

private func hexBytes(_ hex: String) -> [UInt8] {
    ByteFrame(hex: hex)!.bytes
}

private func withXor(_ body: [UInt8]) -> [UInt8] {
    var out = body
    out.append(ByteFrame.xorChecksum(body))
    return out
}

private func makeSettingsBytes(
    major: UInt8 = 1,
    minor: UInt8 = 1,
    patch: UInt8 = 6,
    flags: UInt8 = 0x3E, // studio=1(0x04), brewHeat=1(0x20), steamHeat=1(0x10), light=1(0x08), piped=1(0x02)
    brewTempC: UInt8 = 92,
    compensationTenths: UInt8 = 0,
    steamTempC: UInt8 = 124,
    standbyMinutes: UInt8 = 60,
    standbyTempC: UInt8 = 25,
    cupCount: UInt16 = 25,
    filterFlags: UInt8 = 0
) -> [UInt8] {
    let verLow = UInt8((minor << 4) | (patch & 0x0F))
    return withXor([
        0x83, major, verLow, flags,
        brewTempC, compensationTenths, steamTempC,
        standbyMinutes, standbyTempC,
        UInt8((cupCount >> 8) & 0xFF), UInt8(cupCount & 0xFF),
        filterFlags,
    ])
}

private func makeIdleBytes(
    brewTempHundredths: UInt16 = 9200,
    steamTempHundredths: UInt16 = 12400,
    brewPressureTenths: UInt8 = 0,
    steamPressureTenths: UInt8 = 10,
    sleepStateRaw: UInt8 = 0,
    alarmBits: UInt16 = 0,
    cupCount: UInt16 = 25
) -> [UInt8] {
    return withXor([
        0x40, 0x00,
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        UInt8((steamTempHundredths >> 8) & 0xFF), UInt8(steamTempHundredths & 0xFF),
        brewPressureTenths, steamPressureTenths,
        sleepStateRaw, 0x00, 0x00, 0x00,
        UInt8((alarmBits >> 8) & 0xFF), UInt8(alarmBits & 0xFF),
        UInt8((cupCount >> 8) & 0xFF), UInt8(cupCount & 0xFF),
        0x03, 0x4B,
    ])
}

private func makeSleepReadbackParts(_ schedule: WeeklySleepSchedule) -> (first: [UInt8], second: [UInt8]) {
    var enabledBits: UInt8 = 0
    for (idx, day) in schedule.days.enumerated() where day.enabled {
        enabledBits |= UInt8(0x80 >> idx)
    }
    var part1: [UInt8] = [0x83, 0x40, enabledBits]
    for day in schedule.days.prefix(4) {
        part1.append(contentsOf: [
            UInt8(day.time.sleepHour),
            UInt8(day.time.sleepMinute),
            UInt8(day.time.wakeHour),
            UInt8(day.time.wakeMinute),
        ])
    }
    var part2: [UInt8] = [0x83, 0x80]
    for day in schedule.days.dropFirst(4) {
        part2.append(contentsOf: [
            UInt8(day.time.sleepHour),
            UInt8(day.time.sleepMinute),
            UInt8(day.time.wakeHour),
            UInt8(day.time.wakeMinute),
        ])
    }
    return (withXor(part1), withXor(part2))
}

private func makeExtractionBytes(
    slotOrPhase: UInt8 = 7,
    elapsedSeconds: UInt16 = 1,
    pressureTenths: UInt8 = 60,
    totalWaterTenths: UInt16 = 15,
    brewTempHundredths: UInt16 = 9200,
    flowTenths: UInt8 = 20,
    statusBits: UInt8 = 0x40,
    manualStageRaw: UInt8 = 92
) -> [UInt8] {
    [
        0x80, 0x08, slotOrPhase,
        UInt8((elapsedSeconds >> 8) & 0xFF), UInt8(elapsedSeconds & 0xFF),
        pressureTenths,
        UInt8((totalWaterTenths >> 8) & 0xFF), UInt8(totalWaterTenths & 0xFF),
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        flowTenths, statusBits, manualStageRaw,
    ]
}

private let testCoffeeUUID = "11111111-2222-3333-4444-555555555555"
private let testScaleUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
private let testAuth = CoffeeAuthentication(
    time: WallClockDateTime(year: 2026, month: 12, day: 29, hour: 10, minute: 0, second: 0),
    password: "123456"
)

private func completeLastCall(_ session: DeviceSession, driver: RecordingGattDriver, result: GattOperationResult = .succeeded()) async {
    guard let call = driver.lastCall() else {
        Issue.record("No driver call to complete")
        return
    }
    switch call {
    case let .connect(g, t, _),
         let .discover(g, t),
         let .requestMtu(g, t, _),
         let .subscribe(g, t, _, _),
         let .write(g, t, _, _, _):
        await session.onComplete(generation: g, token: t, result: result)
    default:
        Issue.record("Last call was not a completable operation: \(call)")
    }
}

private func connectCoffeeSession(
    _ session: DeviceSession,
    driver: RecordingGattDriver,
    clock: StepClock,
    address: String = testCoffeeUUID,
    preserveUplink: Bool = false,
    settingsBytes: [UInt8]? = makeSettingsBytes()
) async throws {
    try await session.connect(address: address, authentication: testAuth, preserveUplinkOnSyncTimeout: preserveUplink)
    await completeLastCall(session, driver: driver) // connect
    await completeLastCall(session, driver: driver, result: .succeeded(characteristics: [
        GattCharacteristicInfo(endpoint: KnownGatt.coffeeWrite, write: true, writeWithoutResponse: true, notify: false, indicate: false),
        GattCharacteristicInfo(endpoint: KnownGatt.coffeeNotify, write: false, writeWithoutResponse: false, notify: true, indicate: false),
    ])) // discover
    await completeLastCall(session, driver: driver) // subscribe
    await completeLastCall(session, driver: driver) // auth 0x01
    if let settingsBytes {
        let gen = await session.generation
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: settingsBytes, capturedAtMs: clock.now())
    }
}

private func connectBookooScaleSession(
    _ session: DeviceSession,
    driver: RecordingGattDriver,
    clock: StepClock,
    address: String = testScaleUUID
) async throws {
    try await session.connect(address: address)
    await completeLastCall(session, driver: driver) // connect
    await completeLastCall(session, driver: driver, result: .succeeded(characteristics: [
        GattCharacteristicInfo(endpoint: KnownGatt.bookooWrite, write: true, writeWithoutResponse: true, notify: false, indicate: false),
        GattCharacteristicInfo(endpoint: KnownGatt.bookooNotify, write: false, writeWithoutResponse: false, notify: true, indicate: false),
    ])) // discover
    await completeLastCall(session, driver: driver) // subscribe
    // 3 timed init commands at t+500, t+1000, t+2000ms
    for delta: Int64 in [500, 500, 1_000] {
        clock.advance(by: delta)
        await session.tick()
        await completeLastCall(session, driver: driver)
    }
    let gen = await session.generation
    // Valid captured Bookoo 0.20g frame from shots.tsv (with valid XOR checksum)
    let zeroBookoo = hexBytes("030B000000012D0000142B00004600C803010097")
    await session.onNotification(generation: gen, endpoint: KnownGatt.bookooNotify, bytes: zeroBookoo, capturedAtMs: clock.now())
    #expect(await session.state == .ready)
}

// MARK: - Synchronous Fakes for ExtractionController

@HoyiSessionActor
private final class FakeCoffeeControl: CoffeeControl {
    var ready: Bool = true
    var permitValid: Bool = true
    var starts: Int = 0
    var stops: Int = 0
    var stopTimes: [Int64] = []
    var nextStartResult: GattOperationResult = .succeeded()
    var nextStopResult: GattOperationResult = .succeeded()
    var deferStop: Bool = false
    var pendingStopCallback: (@HoyiSessionActor (GattOperationResult) -> Void)?
    var clock: (@HoyiSessionActor () -> Int64)?

    func prepareStart(_ parameters: StartParameters, allowThermalLeadStart: Bool, allowTareIdleJitter: Bool) -> Bool {
        ready
    }

    func startConditionsValid(_ parameters: StartParameters) -> Bool {
        ready && permitValid
    }

    func start(_ parameters: StartParameters, beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool, done: @escaping @HoyiSessionActor (GattOperationResult) -> Void) {
        let allowed = (try? beforeDispatch()) ?? false
        guard allowed else {
            done(.rejectedBeforeDispatch(reason: "caller rejected"))
            return
        }
        starts += 1
        done(nextStartResult)
    }

    func stop(done: @escaping @HoyiSessionActor (GattOperationResult) -> Void) {
        stops += 1
        if let clock { stopTimes.append(clock()) }
        if deferStop {
            pendingStopCallback = done
        } else {
            done(nextStopResult)
        }
    }
}

@HoyiSessionActor
private final class FakeScaleControl: ScaleControl {
    var ready: Bool = true
    var startAllowed: Bool = true
    var capabilities: ScaleCapabilities
    var tares: Int = 0
    var nextTareResult: GattOperationResult = .succeeded()

    init(capabilities: ScaleCapabilities = BookooScaleProtocolAdapter.capabilities) {
        self.capabilities = capabilities
    }

    func canRetryUnknownTare(readingAtMs: Int64) -> Bool { false }

    func tare(beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool, done: @escaping @HoyiSessionActor (GattOperationResult) -> Void) {
        let allowed = (try? beforeDispatch()) ?? false
        guard allowed else {
            done(.rejectedBeforeDispatch(reason: "guard rejected"))
            return
        }
        tares += 1
        done(nextTareResult)
    }
}

// MARK: - Task 5 Tests

@Suite("HoyiSession Extraction, Safety Gates, Downlink Recovery & Write Trackers")
struct ExtractionAndSafetyGateTests {

    @Test("shots.tsv real replay parity: shots 1 & 2, cup 3 out-of-order rejection, and adapted target-weight stop")
    @HoyiSessionActor
    func shotsTsvRealReplayParity() throws {
        let url = try #require(
            Bundle.module.url(forResource: "shots", withExtension: "tsv", subdirectory: "Fixtures")
        )
        let rawContent = try String(contentsOf: url, encoding: .utf8)
        let rows = rawContent
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.split(separator: "\t").map(String.init) }
        #expect(rows.count == 2_428)

        let profiles: [StartParameters] = [
            StartParameters(pressureLogic: false, variableFlowLogic: false, segmentCount: 2, slot: 7, temperatureC: 91, maximumWaterMl: 108, firstSegmentFlowMode: false, preinfusionSeconds: 0, target1: 90, target2: 65, target3: 0, target4: 0, firstFlowTenths: 350, firstDurationSeconds: 22, secondFlowTenths: 170, thirdFlowTenths: 0, fourthFlowTenths: 0),
            StartParameters(pressureLogic: true, variableFlowLogic: true, segmentCount: 3, slot: 7, temperatureC: 92, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 0, target1: 20, target2: 38, target3: 20, target4: 0, firstFlowTenths: 160, firstDurationSeconds: 5, secondFlowTenths: 400, thirdFlowTenths: 140, fourthFlowTenths: 0),
            StartParameters(pressureLogic: true, variableFlowLogic: true, segmentCount: 3, slot: 7, temperatureC: 92, maximumWaterMl: 136, firstSegmentFlowMode: false, preinfusionSeconds: 0, target1: 20, target2: 35, target3: 18, target4: 0, firstFlowTenths: 150, firstDurationSeconds: 5, secondFlowTenths: 400, thirdFlowTenths: 130, fourthFlowTenths: 0),
        ]
        let targets = [2_700, 0, 3_400]

        struct ReplayResult {
            let starts: Int
            let tares: Int
            let stops: [Int64]
            let state: ExtractionState
        }

        func replay(shotIndex: Int, requestDelta: Int64 = 0) -> ReplayResult {
            let replayOrigin: Int64 = 10_000
            let clock = StepClock(replayOrigin - 2_000)
            let coffee = FakeCoffeeControl()
            coffee.clock = { clock.now() - replayOrigin }
            let scale = FakeScaleControl(capabilities: BookooScaleProtocolAdapter.capabilities)
            let controller = ExtractionController(coffee: coffee, scale: scale, clock: { clock.now() })

            var started = false
            for row in rows where Int(row[0]) == shotIndex + 1 {
                let at = replayOrigin + Int64(row[1])!
                if !started && at >= replayOrigin + requestDelta {
                    clock.set(replayOrigin + requestDelta)
                    let ok = controller.start(
                        parameters: profiles[shotIndex],
                        targetHundredthsGram: targets[shotIndex],
                        compensationHundredthsGram: 0
                    )
                    #expect(ok)
                    started = true
                }
                while started && clock.now() + 50 < at {
                    clock.advance(by: 50)
                    controller.tick()
                }
                clock.set(at)
                let bytes = hexBytes(row[4])
                if row[2] == "manual-stop" {
                    controller.manualStop()
                }
                if row[2] == "rx" {
                    if row[3] == "scale" {
                        if case .valid(let sample) = BookooScaleCodec.decode(bytes) {
                            controller.weight(WeightReading(hundredthsGram: sample.weightHundredthsGram, receivedAtMs: clock.now()))
                        } else {
                            Issue.record("Unexpected invalid Bookoo row in shots.tsv")
                        }
                    } else if started {
                        if case .valid(let message) = HoyiCodec.decode(bytes) {
                            controller.machineFrame(message, receivedAtMs: clock.now())
                        } else {
                            Issue.record("Unexpected invalid coffee row in shots.tsv")
                        }
                    }
                }
                if started {
                    controller.tick()
                }
            }
            return ReplayResult(starts: coffee.starts, tares: scale.tares, stops: coffee.stopTimes, state: controller.state)
        }

        // Shot 1: weight target with manual stop at 44098ms
        let shot1 = replay(shotIndex: 0)
        #expect(shot1.starts == 1)
        #expect(shot1.tares == 1)
        #expect(shot1.stops == [44_098])

        // Shot 2: flow-only, machine ends without synthesized stop
        let shot2 = replay(shotIndex: 1)
        #expect(shot2.starts == 1)
        #expect(shot2.tares == 1)
        #expect(shot2.stops.isEmpty)

        // Shot 3 raw (requestDelta=0): valve-open at +41ms precedes post-tare zero at +56ms -> rejects native start
        let shot3Raw = replay(shotIndex: 2, requestDelta: 0)
        #expect(shot3Raw.starts == 0)
        #expect(shot3Raw.tares == 1)
        #expect(shot3Raw.stops.isEmpty)
        #expect(shot3Raw.state == .idle)

        // Shot 3 adapted: request preflight just before last pre-start near-zero reading (-36ms)
        let lastPreStartZero = try #require(
            rows.filter { $0[0] == "3" && Int64($0[1])! < 0 && $0[2] == "rx" && $0[3] == "scale" }
                .last { row in
                    guard case .valid(let sample) = BookooScaleCodec.decode(hexBytes(row[4])) else { return false }
                    return ScaleReadingPolicy.isNearZero(sample.weightHundredthsGram)
                }
        )
        let requestAt = Int64(lastPreStartZero[1])! - 1
        #expect(requestAt == -36)

        let shot3Adapted = replay(shotIndex: 2, requestDelta: requestAt)
        #expect(shot3Adapted.starts == 1)
        #expect(shot3Adapted.tares == 1)
        #expect(shot3Adapted.stops.count == 1)
        #expect((17_500...18_500).contains(shot3Adapted.stops[0]))
    }

    @Test("Review Focus #3: split sleep schedule packet 2 blocked by drift stays UNKNOWN, recovery stays armed, no rollback or auto-retry")
    func splitSleepSchedulePacketTwoBlockedStaysUnknown() async throws {
        let clock = StepClock(10_000)
        let driver = RecordingGattDriver()
        let session = try DeviceSession(role: .coffee, driver: driver, clock: { clock.now() })
        try await connectCoffeeSession(session, driver: driver, clock: clock)

        let expectedDays = (0..<7).map { _ in
            WeeklySleepDay(enabled: false, time: SleepDay(sleepHour: 22, sleepMinute: 0, wakeHour: 7, wakeMinute: 0))
        }
        let targetDays = (0..<7).map { idx in
            WeeklySleepDay(enabled: idx == 1, time: SleepDay(sleepHour: 23, sleepMinute: 15, wakeHour: 6, wakeMinute: 30))
        }
        let expectedSchedule = try WeeklySleepSchedule(days: expectedDays)
        let targetSchedule = try WeeklySleepSchedule(days: targetDays)

        let (part1, part2) = makeSleepReadbackParts(expectedSchedule)
        let gen = await session.generation
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: part1, capturedAtMs: clock.now())
        clock.advance(by: 100)
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: part2, capturedAtMs: clock.now())
        clock.advance(by: 100)
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleBytes(), capturedAtMs: clock.now())

        let storedRecord = Box(MachineWriteRecoveryState.Record(kind: nil, address: nil))
        let recovery = MachineWriteRecoveryState(storage: .init(
            read: { storedRecord.get() },
            write: { storedRecord.set($0); return true }
        ))
        let tracker = SleepScheduleWriteTracker()
        let firstSerialBefore = await session.sleepFirstSerial
        let secondSerialBefore = await session.sleepSecondSerial
        let reg = MachineWriteRegistration.begin(
            recovery: recovery,
            address: testCoffeeUUID,
            request: .schedule(
                tracker: tracker,
                target: targetSchedule,
                firstSerial: firstSerialBefore,
                secondSerial: secondSerialBefore,
                first: await session.sleepFirst,
                second: await session.sleepSecond
            )
        )
        guard case .registered(let token) = reg else {
            Issue.record("Expected schedule registration to succeed")
            return
        }
        #expect(recovery.pending)
        #expect(recovery.kind == .sleepSchedule)
        #expect(recovery.address == testCoffeeUUID)

        let writesBeforeSchedule = driver.writeFrames().count
        let outcome = ResultLog<GattOperationResult>()
        let permitStillValid = Box(true)
        await session.writeSleepSchedule(
            targetSchedule,
            expected: expectedSchedule,
            beforeDispatch: { permitStillValid.get() },
            callback: { outcome.append($0) }
        )

        // Packet 1 (19B 0x09) is transmitted and succeeds.
        let writesAfterP1 = driver.writeFrames()
        #expect(writesAfterP1.count == writesBeforeSchedule + 1)
        #expect(writesAfterP1.last?.bytes[0] == 0x09)
        #expect(writesAfterP1.last?.count == 19)
        await completeLastCall(session, driver: driver, result: .succeeded())
        #expect(outcome.snapshot().isEmpty)

        // State drift during the 500ms inter-packet delay: blocking bit15 alarm arrives!
        clock.advance(by: 200)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: makeIdleBytes(alarmBits: 0x8000),
            capturedAtMs: clock.now()
        )

        // Advance past 500ms second-packet due time -> packet 2 must be rejected before dispatch and reported as .unknown.
        clock.advance(by: 350)
        await session.tick()

        let results = outcome.snapshot()
        #expect(results.count == 1)
        if case .unknown = results[0] {
            // Expected UNKNOWN after partial packet 1 write
        } else {
            Issue.record("Expected .unknown when packet 2 is blocked after packet 1 succeeded, got \(results[0])")
        }

        // Feed transport result into tracker: enters .unknown, recovery stays armed, 0 extra writes (no rollback, no retry).
        let applied = tracker.written(
            token: token,
            result: results[0],
            firstSerial: await session.sleepFirstSerial,
            secondSerial: await session.sleepSecondSerial,
            first: await session.sleepFirst,
            second: await session.sleepSecond
        )
        #expect(applied)
        #expect(tracker.state == .unknown)
        #expect(recovery.pending)
        #expect(recovery.kind == .sleepSchedule)
        #expect(driver.writeFrames().count == writesBeforeSchedule + 1)

        // Further ticks and clearing alarm never auto-retry or roll back packet 1.
        clock.advance(by: 1_000)
        await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleBytes(alarmBits: 0), capturedAtMs: clock.now())
        await session.tick()
        clock.advance(by: 1_000)
        await session.tick()
        #expect(driver.writeFrames().count == writesBeforeSchedule + 1)
        #expect(tracker.state == .unknown)
        #expect(recovery.pending)

        // After disconnect in UNKNOWN, later matching schedule only RECONCILES (never CONFIRMS).
        tracker.disconnected(firstSerial: await session.sleepFirstSerial, secondSerial: await session.sleepSecondSerial)
        let (t1Bytes, t2Bytes) = makeSleepReadbackParts(targetSchedule)
        guard case .valid(.sleepPart(let t1)) = HoyiCodec.decodeLive(t1Bytes),
              case .valid(.sleepPart(let t2)) = HoyiCodec.decodeLive(t2Bytes) else {
            Issue.record("Failed to decode target sleep parts")
            return
        }
        var readbackEvents: [OrdinaryWriteReadback.Event] = []
        let shouldRefresh = OrdinaryWriteReadback.schedule(
            tracker: tracker,
            recovery: recovery,
            fresh: true,
            firstSerial: firstSerialBefore + 10,
            secondSerial: secondSerialBefore + 10,
            first: t1,
            second: t2,
            clearRecord: { recovery.clear() },
            allowSameConnectionMatch: true,
            publish: { readbackEvents.append($0) }
        )
        #expect(!shouldRefresh)
        #expect(readbackEvents == [.reconciled])
        #expect(tracker.state == .reconciled)
        #expect(recovery.pending)
    }

    @Test("Review Focus #4: dequeue drift cancels queued start, preheat, and tare via beforeDispatch with 0 GATT writes emitted")
    func dequeueDriftCancelsStartPreheatAndTareWithoutSending() async throws {
        let studioProfile = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 108, firstSegmentFlowMode: false, preinfusionSeconds: 0,
            target1: 90, target2: 65, target3: 0, target4: 0,
            firstFlowTenths: 350, firstDurationSeconds: 22, secondFlowTenths: 170, thirdFlowTenths: 0, fourthFlowTenths: 0
        )

        // Helper: connect a studio coffee session, enqueue a blocking normal write so subsequent ops stay queued,
        // inject drift, complete blocker, verify target op returned .rejectedBeforeDispatch and emitted 0 writes.
        func verifyQueuedStartDrift(driftName: String, injectDrift: (DeviceSession, UInt64, StepClock, Box<Bool>) async -> Void) async throws {
            let clock = StepClock(5_000)
            let driver = RecordingGattDriver()
            let session = try DeviceSession(
                role: .coffee,
                driver: driver,
                clock: { clock.now() },
                customPressureStartPermit: { _ in true },
                customCurveStartPermit: { _ in true }
            )
            try await connectCoffeeSession(session, driver: driver, clock: clock, settingsBytes: makeSettingsBytes(flags: 0x3E, brewTempC: 92))
            let gen = await session.generation
            await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleBytes(brewTempHundredths: 9200), capturedAtMs: clock.now())

            let context = try #require(await session.captureStartContext(parameters: studioProfile))
            // Hold the single in-flight queue slot with a benign light toggle write.
            let blockerResult = ResultLog<GattOperationResult>()
            await session.writeSetting(.light(false), callback: { blockerResult.append($0) })
            let writesWithBlockerOnly = driver.writeFrames().count

            let scaleFreshFlag = Box(true)
            let startResult = ResultLog<GattOperationResult>()
            await session.startExtraction(
                parameters: studioProfile,
                context: context,
                beforeDispatch: { scaleFreshFlag.get() },
                callback: { startResult.append($0) }
            )

            // Inject state drift while start is queued!
            await injectDrift(session, gen, clock, scaleFreshFlag)

            // Release the blocker so queued start dequeues and evaluates beforeDispatch.
            await completeLastCall(session, driver: driver, result: .succeeded())

            let results = startResult.snapshot()
            #expect(results.count == 1, "Drift \(driftName) should settle queued start")
            if case .rejectedBeforeDispatch = results[0] {
                // Expected
            } else {
                Issue.record("Drift \(driftName) expected .rejectedBeforeDispatch, got \(results[0])")
            }
            // Zero 0x02 writes emitted!
            #expect(driver.writeFrames().count == writesWithBlockerOnly, "Drift \(driftName) emitted unexpected GATT write")
            #expect(driver.writeFrames().filter { $0.bytes.first == 0x02 }.isEmpty, "Drift \(driftName) sent 0x02")
        }

        // 1. Studio -> Cafe flip while queued
        try await verifyQueuedStartDrift(driftName: "studio-to-cafe") { session, gen, clock, _ in
            clock.advance(by: 50)
            await session.onNotification(
                generation: gen,
                endpoint: KnownGatt.coffeeNotify,
                bytes: makeSettingsBytes(flags: 0x3A, brewTempC: 92), // bit2 (0x04 studio) cleared -> Cafe
                capturedAtMs: clock.now()
            )
        }

        // 2. Unknown bit15 (0x8000) alarm while queued
        try await verifyQueuedStartDrift(driftName: "bit15-alarm") { session, gen, clock, _ in
            clock.advance(by: 50)
            await session.onNotification(
                generation: gen,
                endpoint: KnownGatt.coffeeNotify,
                bytes: makeIdleBytes(brewTempHundredths: 9200, alarmBits: 0x8000),
                capturedAtMs: clock.now()
            )
        }

        // 3. Manual lever valveOpen (0x80) while queued
        try await verifyQueuedStartDrift(driftName: "manual-valve-open") { session, gen, clock, _ in
            clock.advance(by: 50)
            await session.onNotification(
                generation: gen,
                endpoint: KnownGatt.coffeeNotify,
                bytes: makeExtractionBytes(slotOrPhase: 7, elapsedSeconds: 1, statusBits: 0x40),
                capturedAtMs: clock.now()
            )
        }

        // 4. Scale reading becomes stale while queued
        try await verifyQueuedStartDrift(driftName: "scale-stale") { _, _, clock, scaleFreshFlag in
            clock.advance(by: 50)
            scaleFreshFlag.set(false)
        }

        // 5. Queued preheat (setBrewWait(92)) cancelled by Studio -> Cafe flip at dequeue with 0 writes
        do {
            let clock = StepClock(5_000)
            let driver = RecordingGattDriver()
            let session = try DeviceSession(role: .coffee, driver: driver, clock: { clock.now() })
            try await connectCoffeeSession(session, driver: driver, clock: clock, settingsBytes: makeSettingsBytes(flags: 0x3E, brewTempC: 92))
            let gen = await session.generation
            await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleBytes(brewTempHundredths: 8500), capturedAtMs: clock.now())

            let prep = BrewPreparation()
            let token = try #require(prep.begin(profile: "studio-curve", target: 92))
            #expect(prep.permitsWrite(token: token, requestedTargetC: 92))

            await session.writeSetting(.light(false), callback: { _ in })
            let writesWithBlockerOnly = driver.writeFrames().count

            let preheatResult = ResultLog<GattOperationResult>()
            await session.setBrewWait(
                celsius: 92,
                beforeDispatch: { true },
                callback: { preheatResult.append($0) }
            )

            // Studio -> Cafe flip while preheat is queued
            clock.advance(by: 50)
            await session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeSettingsBytes(flags: 0x3A, brewTempC: 92), capturedAtMs: clock.now())
            await completeLastCall(session, driver: driver, result: .succeeded())

            let results = preheatResult.snapshot()
            #expect(results.count == 1)
            if case .rejectedBeforeDispatch = results[0] {} else {
                Issue.record("Expected preheat .rejectedBeforeDispatch on Studio->Cafe flip, got \(results[0])")
            }
            #expect(driver.writeFrames().count == writesWithBlockerOnly)
            #expect(driver.writeFrames().filter { $0.bytes.first == 0x06 }.isEmpty)
            #expect(prep.written(token: token, result: results[0], sampleSerial: 1))
            #expect(prep.state == .failed)
        }

        // 6. Queued scale tare cancelled at dequeue when manual shot starts (StandaloneTareDispatchPermit == false) with 0 tare writes
        do {
            let clock = StepClock(1_000)
            let driver = RecordingGattDriver()
            let scaleSession = try DeviceSession(role: .scale, driver: driver, clock: { clock.now() }, scaleAdapter: BookooScaleProtocolAdapter)
            try await connectBookooScaleSession(scaleSession, driver: driver, clock: clock)

            // Enqueue a first tare to occupy in-flight, then queue a second tare whose permit flips false before dequeue.
            let firstResult = ResultLog<GattOperationResult>()
            await scaleSession.tare(beforeDispatch: { true }, callback: { firstResult.append($0) })
            let writesAfterFirstTare = driver.writeFrames().count

            let manualShotActive = Box(false)
            let secondResult = ResultLog<GattOperationResult>()
            await scaleSession.tare(
                beforeDispatch: {
                    StandaloneTareDispatchPermit.allows(
                        originalAddress: testScaleUUID,
                        currentAddress: testScaleUUID,
                        sameHub: true,
                        ready: true,
                        manualShot: manualShotActive.get(),
                        shotState: .idle
                    )
                },
                callback: { secondResult.append($0) }
            )

            // Manual shot starts while second tare is queued
            manualShotActive.set(true)
            await completeLastCall(scaleSession, driver: driver, result: .succeeded())

            let secondResults = secondResult.snapshot()
            #expect(secondResults.count == 1)
            if case .rejectedBeforeDispatch = secondResults[0] {} else {
                Issue.record("Expected queued tare .rejectedBeforeDispatch on manual shot, got \(secondResults[0])")
            }
            #expect(driver.writeFrames().count == writesAfterFirstTare)
        }
    }

    @Test("Review Focus #4: downlink stall enters START_UNRESPONSIVE at 7s, probes 0x01 once (3s), reconnects coffee-only once (5s), enters CONTROL_UNRESPONSIVE while preserving passive shot recording")
    func downlinkStallProbesOnceAndReconnectsCoffeeOnly() async throws {
        let ultraCurve = StartParameters(
            pressureLogic: true, variableFlowLogic: true, segmentCount: 3, slot: 7,
            temperatureC: 92, maximumWaterMl: 280, firstSegmentFlowMode: false, preinfusionSeconds: 0,
            target1: 60, target2: 50, target3: 20, target4: 0,
            firstFlowTenths: 300, firstDurationSeconds: 15,
            secondFlowTenths: 350, thirdFlowTenths: 500, fourthFlowTenths: 0
        )
        let settings116 = hexBytes("8301163A5C007C3C1924F2007D")
        let idleAwake = hexBytes("4000240F3059520B00000000000024F2034BC5")
        let manualLever1 = hexBytes("80080700000000042429324003")
        let manualLever2 = hexBytes("800807000000000F2429234045")
        let manualLever3 = hexBytes("800807000100001E24272D404D")
        let truncatedPacket = hexBytes("0000000024F20399BF")

        let clock = StepClock(1_000)
        let coffeeDriver = RecordingGattDriver()
        let scaleDriver = RecordingGattDriver()
        let recovery = CoffeeDownlinkRecovery()
        let passiveDetector = PassiveShotDetector()
        recovery.onTargetDevice(testCoffeeUUID)

        let coffeeSession = try DeviceSession(
            role: .coffee,
            driver: coffeeDriver,
            clock: { clock.now() },
            customPressureStartPermit: { _ in true },
            customCurveStartPermit: { _ in true },
            trackCoffeeDelivery: true
        )
        let scaleSession = try DeviceSession(
            role: .scale,
            driver: scaleDriver,
            clock: { clock.now() },
            scaleAdapter: BookooScaleProtocolAdapter
        )
        try await connectCoffeeSession(coffeeSession, driver: coffeeDriver, clock: clock, settingsBytes: settings116)
        try await connectBookooScaleSession(scaleSession, driver: scaleDriver, clock: clock)
        let gen1 = await coffeeSession.generation
        recovery.onCoffeeConnectedReady(generation: gen1, freshSettingsHandshake: true, uplinkOnlyDegraded: false)

        let scaleWritesBeforeFault = scaleDriver.writeFrames().count
        let scaleDisconnectsBeforeFault = scaleDriver.disconnectCount()

        // Emit awake idle and send 0x02 start directly through DeviceSession (tare preflight takes 1.5s, 0x02 sent at t=2500ms).
        clock.set(1_000)
        await coffeeSession.onNotification(generation: gen1, endpoint: KnownGatt.coffeeNotify, bytes: idleAwake, capturedAtMs: 1_000)
        clock.set(2_500)
        await coffeeSession.onNotification(generation: gen1, endpoint: KnownGatt.coffeeNotify, bytes: idleAwake, capturedAtMs: 2_500)
        let startContext = try #require(await coffeeSession.captureStartContext(parameters: ultraCurve, allowTareIdleJitter: true))
        let startCallbackLog = ResultLog<GattOperationResult>()
        await coffeeSession.startExtraction(parameters: ultraCurve, context: startContext, callback: { startCallbackLog.append($0) })
        await completeLastCall(coffeeSession, driver: coffeeDriver, result: .succeeded())
        #expect(startCallbackLog.snapshot().first?.isSuccess == true)

        func coffeeStartWriteCount() -> Int {
            coffeeDriver.writeFrames().filter { $0.count == 20 && $0.bytes[0] == 0x02 }.count
        }
        func coffeeAuthProbeWriteCount() -> Int {
            coffeeDriver.writeFrames().filter { $0.count == 15 && $0.bytes[0] == 0x01 }.count
        }
        #expect(coffeeStartWriteCount() == 1)
        let authWritesAfterConnect1 = coffeeAuthProbeWriteCount()
        #expect(authWritesAfterConnect1 == 1)

        // Start sent at t=2500ms -> zero 0x80 arrives.
        recovery.onStartCommandSent(generation: gen1, sentAtMs: 2_500)

        // At +6.9s (9400ms): still HEALTHY.
        clock.set(9_400)
        await coffeeSession.onNotification(generation: gen1, endpoint: KnownGatt.coffeeNotify, bytes: idleAwake, capturedAtMs: 9_400)
        let actions6900 = recovery.tick(
            nowMs: 9_400,
            coffeeState: await coffeeSession.state,
            generation: gen1,
            shotState: .running,
            isMachineAwakeIdle: true,
            isManualLeverActive: passiveDetector.active,
            canProbeNow: await coffeeSession.canProbeDownlink
        )
        #expect(actions6900.isEmpty)
        #expect(recovery.snapshot.phase == .healthy)

        // At +7.0s (9500ms): enters START_UNRESPONSIVE!
        clock.set(9_500)
        await coffeeSession.onNotification(generation: gen1, endpoint: KnownGatt.coffeeNotify, bytes: idleAwake, capturedAtMs: 9_500)
        let actions7000 = recovery.tick(
            nowMs: 9_500,
            coffeeState: await coffeeSession.state,
            generation: gen1,
            shotState: .running,
            isMachineAwakeIdle: true,
            isManualLeverActive: passiveDetector.active,
            canProbeNow: await coffeeSession.canProbeDownlink
        )
        #expect(actions7000.isEmpty)
        #expect(recovery.snapshot.phase == .startUnresponsive)
        #expect(recovery.snapshot.trigger == .startUnresponsive)

        // User stops unresponsive shot -> settles -> arms and starts exactly 1 read-only 0x01 probe (3s timeout).
        recovery.onManualStopRequested(generation: gen1, nowMs: 9_500)
        #expect(recovery.snapshot.pendingEarlyStopProbe)
        let settleActions = recovery.onShotSettled(
            generation: gen1,
            nowMs: 9_600,
            coffeeState: await coffeeSession.state,
            isMachineAwakeIdle: true,
            isManualLeverActive: false,
            canProbeNow: await coffeeSession.canProbeDownlink
        )
        #expect(settleActions == [.startReadOnlyProbe])
        #expect(recovery.snapshot.phase == .probing)
        #expect(recovery.snapshot.autoProbesUsedInCycle == 1)

        // Execute the single read-only 0x01 probe via DeviceSession.
        clock.set(9_600)
        let probeResults = ResultLog<GattOperationResult>()
        await coffeeSession.probeDownlinkReadOnly(
            timeoutMs: CoffeeDownlinkRecovery.probeTimeoutMs,
            beforeDispatch: { true },
            done: { probeResults.append($0) }
        )
        #expect(coffeeAuthProbeWriteCount() == authWritesAfterConnect1 + 1)
        await completeLastCall(coffeeSession, driver: coffeeDriver, result: .succeeded()) // 0x01 GATT ACK, no 0x83 reply

        // At +2999ms: still probing
        clock.set(12_599)
        await coffeeSession.tick()
        #expect(probeResults.snapshot().isEmpty)

        // At +3000ms: probe times out -> .unknown -> recovery triggers exactly 1 bounded coffee-only auto-reconnect!
        clock.set(12_600)
        await coffeeSession.tick()
        let probeFinal = try #require(probeResults.snapshot().first)
        if case .unknown = probeFinal {} else {
            Issue.record("Expected probe timeout to yield .unknown, got \(probeFinal)")
        }
        let afterProbeActions = recovery.onProbeResult(generation: gen1, outcome: .timedOut)
        #expect(afterProbeActions == [.executeBoundedAutoReconnect])
        #expect(recovery.snapshot.phase == .autoReconnecting)
        #expect(recovery.snapshot.autoReconnectsUsedInCycle == 1)

        // Execute bounded coffee-only reconnect with preserveUplinkOnSyncTimeout=true, blackhole (no 0x83).
        try await connectCoffeeSession(
            coffeeSession,
            driver: coffeeDriver,
            clock: clock,
            preserveUplink: true,
            settingsBytes: nil
        )
        let gen2 = await coffeeSession.generation
        #expect(gen2 == gen1 + 1)
        #expect(await coffeeSession.state == .synchronizing)

        // Machine still emits 0x40 uplink telemetry during 5s recovery sync, zero 0x83.
        clock.set(14_000)
        await coffeeSession.onNotification(generation: gen2, endpoint: KnownGatt.coffeeNotify, bytes: idleAwake, capturedAtMs: 14_000)
        clock.set(17_600) // 5000ms after reconnect at 12_600 -> uplink-only degraded READY!
        await coffeeSession.tick()
        #expect(await coffeeSession.state == .ready)
        #expect(await coffeeSession.downlinkUnresponsive == true)

        recovery.onCoffeeConnectedReady(generation: gen2, freshSettingsHandshake: false, uplinkOnlyDegraded: true)
        #expect(recovery.snapshot.phase == .controlUnresponsive)

        // Scale was NEVER touched; 0x02 was NEVER resent!
        #expect(scaleDriver.writeFrames().count == scaleWritesBeforeFault)
        #expect(scaleDriver.disconnectCount() == scaleDisconnectsBeforeFault)
        #expect(await scaleSession.state == .ready)
        #expect(coffeeStartWriteCount() == 1)

        // New curve starts blocked by ExtractionStartGate & captureStartContext
        guard case .valid(let idleMsg) = HoyiCodec.decodeLive(idleAwake) else {
            Issue.record("Expected valid idle message")
            return
        }
        #expect(
            ExtractionStartGate.block(
                targetHundredthsGram: 7_000,
                validated: true,
                coffee: await coffeeSession.state,
                coffeeFrame: idleMsg,
                coffeeAt: 17_600,
                scale: await scaleSession.state,
                weightAt: 17_600,
                now: 17_600,
                shot: .idle,
                downlinkUnresponsive: true
            ) == .downlinkUnresponsive
        )
        #expect(await coffeeSession.captureStartContext(parameters: ultraCurve) == nil)

        // Anti-loop budget: another truncated frame does NOT trigger a 2nd auto-probe or 2nd reconnect.
        recovery.onMalformedCoffeeFrame(generation: gen2, atMs: 17_700)
        let loopActions = recovery.tick(
            nowMs: 17_800,
            coffeeState: await coffeeSession.state,
            generation: gen2,
            shotState: .idle,
            isMachineAwakeIdle: false,
            isManualLeverActive: false,
            canProbeNow: await coffeeSession.canProbeDownlink
        )
        #expect(loopActions.isEmpty)
        #expect(recovery.snapshot.autoProbesUsedInCycle == 1)
        #expect(recovery.snapshot.autoReconnectsUsedInCycle == 1)

        // Passive manual lever shot STILL records cleanly during CONTROL_UNRESPONSIVE!
        guard case .valid(let m1) = HoyiCodec.decodeLive(manualLever1),
              case .valid(let m2) = HoyiCodec.decodeLive(manualLever2),
              case .valid(let m3) = HoyiCodec.decodeLive(manualLever3) else {
            Issue.record("Failed to decode manual lever frames")
            return
        }
        _ = passiveDetector.observe(m1, atMs: 18_000, appShotInProgress: false)
        #expect(!passiveDetector.active)
        let startedEvents = passiveDetector.observe(m2, atMs: 18_200, appShotInProgress: false)
        #expect(passiveDetector.active)
        #expect(passiveDetector.kind == .manual)
        #expect(startedEvents.contains { if case .started = $0 { return true }; return false })
        let pointEvents = passiveDetector.observe(m3, atMs: 18_400, appShotInProgress: false)
        #expect(pointEvents.count == 1)
        // CONTROL_UNRESPONSIVE remains armed until physical reboot handshake succeeds.
        #expect(recovery.snapshot.phase == .controlUnresponsive)
        #expect(coffeeStartWriteCount() == 1)
        _ = truncatedPacket // sanity verify decodeLive rejects 9B truncated packet
        if case .unknown = HoyiCodec.decodeLive(truncatedPacket) {} else {
            Issue.record("9B truncated frame should decode .unknown")
        }
    }

    @Test("Target-weight 7s min brew, read-only software tare (0 BLE writes), >1.5s scale drop stop, 3 stop resends (200ms/2s), and >2.8s idle ENDED_OBSERVED")
    @HoyiSessionActor
    func targetWeightStopAndThreeStopResends() async throws {
        let profile = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 3, slot: 7,
            temperatureC: 93, maximumWaterMl: 180, firstSegmentFlowMode: false, preinfusionSeconds: 5,
            target1: 20, target2: 90, target3: 60, target4: 0,
            firstFlowTenths: 200, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 210, fourthFlowTenths: 0
        )
        let raw = ByteFrame([])
        func activeFrame(elapsed: Int, statusBits: Int = 0x40) -> HoyiMessage {
            .extraction(ExtractionTelemetry(
                slotOrPhase: 8, elapsedSeconds: elapsed, pressureTenthsBar: 72,
                totalWaterTenthsMl: 988, brewTemperatureHundredthsC: 8900,
                flowTenthsMlPerSecond: 21, statusBits: statusBits, manualStageRaw: 0x5D, raw: raw
            ))
        }
        let idleFrame = HoyiMessage.idle(IdleTelemetry(
            brewTemperatureHundredthsC: 9230, steamTemperatureHundredthsC: 12900,
            brewPressureTenthsBar: 0, steamPressureTenthsBar: 0,
            sleepStateRaw: 0, alarmBits: 0, cupCount: 24, extraSensorRaw: 0, raw: raw
        ))

        // Part A: Read-only scale (software tare with 0 BLE scale writes) + 7s minimumBrewMs + 3 automatic stop resends + >2.8s idle -> ENDED_OBSERVED.
        do {
            let clock = StepClock(1_000)
            let coffee = FakeCoffeeControl()
            let readOnlyScale = FakeScaleControl(capabilities: FelicitaReadOnlyScaleProtocolAdapter.capabilities)
            let resendEvents = ResultLog<StopResendEvent>()
            let controller = ExtractionController(
                coffee: coffee,
                scale: readOnlyScale,
                clock: { clock.now() },
                onStopResend: { resendEvents.append($0) }
            )

            // Cup weighs 150.00g on a read-only scale -> software tare locks baseline 15000 with 0 BLE scale writes.
            controller.weight(WeightReading(hundredthsGram: 15_000, receivedAtMs: clock.now()))
            #expect(controller.start(parameters: profile, targetHundredthsGram: 3_600, compensationHundredthsGram: 100))
            #expect(readOnlyScale.tares == 0)
            #expect(coffee.starts == 1)
            #expect(controller.state == .running)
            #expect(controller.displayTareBaseline?.softwareTare == true)
            #expect(controller.displayTareBaseline?.baselineHundredthsGram == 15_000)

            // At 6s: net = (18_600 - 15_000) + 100 = 3_700 >= 3_600, but elapsed < 7s -> MUST NOT stop yet!
            clock.set(7_000)
            controller.machineFrame(activeFrame(elapsed: 6), receivedAtMs: clock.now())
            controller.weight(WeightReading(hundredthsGram: 18_600, receivedAtMs: clock.now()))
            #expect(coffee.stops == 0)
            #expect(controller.state == .running)

            // At 7s: net >= target -> triggers stop #1!
            clock.set(8_000)
            controller.machineFrame(activeFrame(elapsed: 7), receivedAtMs: clock.now())
            controller.weight(WeightReading(hundredthsGram: 18_650, receivedAtMs: clock.now()))
            #expect(coffee.stops == 1)
            #expect(controller.state == .stopRequested)
            #expect(controller.stopReason == .targetWeight)

            // Active frame at +199ms must NOT resend.
            clock.set(8_199)
            controller.machineFrame(activeFrame(elapsed: 7), receivedAtMs: clock.now())
            #expect(coffee.stops == 1)
            #expect(resendEvents.snapshot().isEmpty)

            // 3 fresh valveOpen frames spaced 200ms within 2s -> 3 automatic resends!
            for idx in 1...3 {
                clock.set(8_000 + Int64(idx) * 200)
                controller.machineFrame(activeFrame(elapsed: 7 + idx), receivedAtMs: clock.now())
                #expect(coffee.stops == 1 + idx)
                #expect(controller.state == .stopRequested)
            }
            #expect(resendEvents.snapshot().map(\.resendNumber) == [1, 2, 3])

            // 4th active frame does NOT exceed cap of 3 automatic resends!
            clock.set(8_800)
            controller.machineFrame(activeFrame(elapsed: 11), receivedAtMs: clock.now())
            #expect(coffee.stops == 4)
            #expect(resendEvents.snapshot().count == 3)

            // Idle at +2800ms after last active (8800 + 2800 = 11600): still STOP_REQUESTED (strictly > 2800ms required!)
            clock.set(11_600)
            controller.machineFrame(idleFrame, receivedAtMs: clock.now())
            #expect(controller.state == .stopRequested)

            // Idle at +2801ms (11601): enters ENDED_OBSERVED!
            clock.set(11_601)
            controller.machineFrame(idleFrame, receivedAtMs: clock.now())
            #expect(controller.state == .endedObserved)
            #expect(readOnlyScale.tares == 0)
        }

        // Part B: Scale drop >1.5s triggers SCALE_UNAVAILABLE stop.
        do {
            let clock = StepClock(1_000)
            let coffee = FakeCoffeeControl()
            let scale = FakeScaleControl(capabilities: BookooScaleProtocolAdapter.capabilities)
            let controller = ExtractionController(coffee: coffee, scale: scale, clock: { clock.now() })

            controller.weight(WeightReading(hundredthsGram: 0, receivedAtMs: clock.now()))
            #expect(controller.start(parameters: profile, targetHundredthsGram: 3_600, compensationHundredthsGram: 0))
            clock.set(1_100)
            controller.weight(WeightReading(hundredthsGram: 0, receivedAtMs: clock.now()))
            #expect(controller.state == .running)

            // At +1500ms: still healthy
            clock.set(2_600)
            controller.tick()
            #expect(controller.state == .running)
            #expect(coffee.stops == 0)

            // At +1501ms: scale dropped > 1.5s -> triggers SCALE_UNAVAILABLE stop!
            clock.set(2_601)
            controller.tick()
            #expect(controller.state == .stopRequested)
            #expect(controller.stopReason == .scaleUnavailable)
            #expect(coffee.stops == 1)
        }

        // Part C: Real DeviceSession emits exact stop(slot: 7) frame (0200070000) through GuardedGattDriver.
        do {
            let clock = StepClock(1_000)
            let driver = RecordingGattDriver()
            let session = try DeviceSession(
                role: .coffee,
                driver: driver,
                clock: { clock.now() },
                customPressureStartPermit: { _ in true },
                customCurveStartPermit: { _ in true }
            )
            try await connectCoffeeSession(session, driver: driver, clock: clock, settingsBytes: makeSettingsBytes(flags: 0x3A))
            let gen = session.generation
            session.onNotification(generation: gen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleBytes(), capturedAtMs: clock.now())

            let control = try CoffeeSessionControl(session: session)
            #expect(control.prepareStart(profile))
            let startDone = ResultLog<GattOperationResult>()
            control.start(profile, beforeDispatch: { true }, done: { startDone.append($0) })
            await completeLastCall(session, driver: driver, result: .succeeded())
            #expect(startDone.snapshot().first?.isSuccess == true)

            let stopDone = ResultLog<GattOperationResult>()
            control.stop(done: { stopDone.append($0) })
            await completeLastCall(session, driver: driver, result: .succeeded())
            #expect(stopDone.snapshot().first?.isSuccess == true)

            let expectedStopFrame = try CoffeeCommands.stop(slot: 7).frame
            let stopWrites = driver.writeFrames().filter { $0 == expectedStopFrame }
            #expect(stopWrites.count == 1)
        }

        // Part D: Verify all 12 ExtractionStartGate blocking reasons.
        let validIdle = HoyiMessage.idle(IdleTelemetry(
            brewTemperatureHundredthsC: 9200, steamTemperatureHundredthsC: 12000,
            brewPressureTenthsBar: 0, steamPressureTenthsBar: 10,
            sleepStateRaw: 0, alarmBits: 0, cupCount: 10, extraSensorRaw: 0, raw: raw
        ))
        let asleepIdle = HoyiMessage.idle(IdleTelemetry(
            brewTemperatureHundredthsC: 9200, steamTemperatureHundredthsC: 12000,
            brewPressureTenthsBar: 0, steamPressureTenthsBar: 10,
            sleepStateRaw: 1, alarmBits: 0, cupCount: 10, extraSensorRaw: 0, raw: raw
        ))
        let unknownSleepIdle = HoyiMessage.idle(IdleTelemetry(
            brewTemperatureHundredthsC: 9200, steamTemperatureHundredthsC: 12000,
            brewPressureTenthsBar: 0, steamPressureTenthsBar: 10,
            sleepStateRaw: 2, alarmBits: 0, cupCount: 10, extraSensorRaw: 0, raw: raw
        ))
        let alarmIdle = HoyiMessage.idle(IdleTelemetry(
            brewTemperatureHundredthsC: 9200, steamTemperatureHundredthsC: 12000,
            brewPressureTenthsBar: 0, steamPressureTenthsBar: 10,
            sleepStateRaw: 0, alarmBits: 0x8000, cupCount: 10, extraSensorRaw: 0, raw: raw
        ))
        #expect(ExtractionStartGate.block(targetHundredthsGram: nil, validated: true, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle) == .curveMissing)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: false, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle) == .curveUnverified)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .running) == .extractionUnsettled)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .disconnected, coffeeFrame: validIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle) == .coffeeNotReady)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle, downlinkUnresponsive: true) == .downlinkUnresponsive)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 0, scale: .ready, weightAt: 2_000, now: 2_000, shot: .idle) == .idleNotFresh)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: asleepIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle) == .asleep)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: unknownSleepIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle) == .sleepUnknown)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 1_000, scale: .disconnected, weightAt: 1_000, now: 1_000, shot: .idle) == .scaleNotReady)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle, scaleControlValidated: false) == .scaleControlUnverified)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 2_000, scale: .ready, weightAt: 0, now: 2_000, shot: .idle) == .weightNotFresh)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: alarmIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle) == .alarm)
        #expect(ExtractionStartGate.block(targetHundredthsGram: 3_600, validated: true, coffee: .ready, coffeeFrame: validIdle, coffeeAt: 1_000, scale: .ready, weightAt: 1_000, now: 1_000, shot: .idle) == nil)
    }

    @Test("Passive shot <12s purge filter, >=12s commit, and >=30g cup-placement 300ms settle single re-tare")
    func passiveShot12sPurgeFilterAndCupPlacementTare() throws {
        let raw = ByteFrame([])
        func ext(slot: Int = 6, seconds: Int, water: Int, valve: Bool = true, brewWait: Bool = false) -> HoyiMessage {
            .extraction(ExtractionTelemetry(
                slotOrPhase: slot, elapsedSeconds: seconds, pressureTenthsBar: 70,
                totalWaterTenthsMl: water, brewTemperatureHundredthsC: 9300,
                flowTenthsMlPerSecond: 20, statusBits: (valve ? 64 : 0) | (brewWait ? 32 : 0),
                manualStageRaw: 92, raw: raw
            ))
        }
        let idle = HoyiMessage.idle(IdleTelemetry(
            brewTemperatureHundredthsC: 9300, steamTemperatureHundredthsC: 12000,
            brewPressureTenthsBar: 0, steamPressureTenthsBar: 8,
            sleepStateRaw: 0, alarmBits: 0, cupCount: 42, extraSensorRaw: 0, raw: raw
        ))

        // 1. Short 5s purge (<12s) starts, emits points, ends after >2.8s idle, and NEVER commits!
        let shortDetector = PassiveShotDetector()
        #expect(shortDetector.observe(ext(seconds: 0, water: 1), atMs: 1_000, appShotInProgress: false).isEmpty)
        let startEvents = shortDetector.observe(ext(seconds: 1, water: 4), atMs: 1_800, appShotInProgress: false)
        #expect(startEvents.count == 1)
        if case .started = startEvents[0] {} else { Issue.record("Expected .started") }
        for sec in 2...5 {
            let ev = shortDetector.observe(ext(seconds: sec, water: sec * 3), atMs: 1_800 + Int64(sec - 1) * 1_000, appShotInProgress: false)
            #expect(ev.count == 1)
            #expect(!shortDetector.isCommitted)
        }
        #expect(shortDetector.observe(idle, atMs: 8_600, appShotInProgress: false).isEmpty) // exactly 2800ms after 5800
        #expect(shortDetector.observe(idle, atMs: 8_601, appShotInProgress: false) == [.ended])
        #expect(!shortDetector.active)
        #expect(!shortDetector.isCommitted)

        // 2. >=12s passive shot commits exactly once on the 12s threshold point.
        let longDetector = PassiveShotDetector()
        _ = longDetector.observe(ext(seconds: 0, water: 1), atMs: 1_000, appShotInProgress: false)
        _ = longDetector.observe(ext(seconds: 1, water: 4), atMs: 1_800, appShotInProgress: false)
        var commitCount = 0
        for sec in 2...13 {
            let ev = longDetector.observe(ext(seconds: sec, water: sec * 4), atMs: 1_800 + Int64(sec - 1) * 1_000, appShotInProgress: false)
            commitCount += ev.filter { $0 == .committed }.count
            if sec < 12 {
                #expect(!longDetector.isCommitted)
            } else {
                #expect(longDetector.isCommitted)
            }
        }
        #expect(commitCount == 1)
        #expect(longDetector.observe(idle, atMs: 17_000, appShotInProgress: false) == [.ended])

        // 3. PassiveScaleTareController: initial tare, >=30g cup placement within 6s stabilizing 300ms ±1g -> at most 1 extra re-tare.
        let tareCtrl = PassiveScaleTareController()
        try tareCtrl.begin(id: "manual-cup", startedAtMs: 1_000, initialElapsedSeconds: 0, scaleReadyAtStart: true, initialScaleEpoch: 1)
        #expect(tareCtrl.evaluate(nowMs: 1_000, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 0, receivedAtMs: 980), scaleEpoch: 1) == .tare)
        tareCtrl.onTareResult(succeeded: true, atMs: 1_150)
        #expect(tareCtrl.evaluate(nowMs: 1_250, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 5, receivedAtMs: 1_220), scaleEpoch: 1) == .none)
        #expect(tareCtrl.confirmedBaseline?.generation == 1)

        // Scale near zero until 2900ms, then user drops 150g cup (15000 >= 3000 threshold).
        _ = tareCtrl.evaluate(nowMs: 2_900, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 10, receivedAtMs: 2_880), scaleEpoch: 1)
        _ = tareCtrl.evaluate(nowMs: 3_200, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 15_000, receivedAtMs: 3_180), scaleEpoch: 1)
        #expect(tareCtrl.cupPlacementPending)
        #expect(tareCtrl.confirmedBaseline == nil)

        // Vibrates >1g at 3350ms -> resets settle anchor.
        #expect(tareCtrl.evaluate(nowMs: 3_350, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 15_250, receivedAtMs: 3_330), scaleEpoch: 1) == .none)
        // Stable within ±1g at 3500ms (+150ms, < 300ms) -> still waiting.
        #expect(tareCtrl.evaluate(nowMs: 3_500, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 15_220, receivedAtMs: 3_480), scaleEpoch: 1) == .none)
        // Stable within ±1g at 3680ms (+350ms >= 300ms) -> dispatches ONE cup-placement re-tare!
        #expect(tareCtrl.evaluate(nowMs: 3_680, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 15_230, receivedAtMs: 3_660), scaleEpoch: 1) == .cupPlacementRetare)
        #expect(tareCtrl.cupPlacementRetareUsed)
        #expect(!tareCtrl.cupPlacementPending)

        // Re-tare confirms gen=2 baseline; a 2nd huge jump NEVER triggers a 3rd tare.
        tareCtrl.onTareResult(succeeded: true, atMs: 3_800)
        _ = tareCtrl.evaluate(nowMs: 4_000, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 12, receivedAtMs: 3_980), scaleEpoch: 1)
        #expect(tareCtrl.confirmedBaseline?.generation == 2)
        #expect(tareCtrl.evaluate(nowMs: 4_300, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 12_000, receivedAtMs: 4_280), scaleEpoch: 1) == .none)
        #expect(tareCtrl.evaluate(nowMs: 4_700, scaleReady: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 12_000, receivedAtMs: 4_680), scaleEpoch: 1) == .none)
    }

    @Test("Cup reset dual watermark sequence numbers reject stale zero; re-armed preheat rejects expired watchdog old ownership")
    func cupResetDualWatermarkAndPreheatTimeoutOwnership() throws {
        // Part A: CupResetTracker dual watermark sequence numbers + CupResetReadback
        do {
            let stored = Box(MachineWriteRecoveryState.Record(kind: nil, address: nil))
            let recovery = MachineWriteRecoveryState(storage: .init(
                read: { stored.get() },
                write: { stored.set($0); return true }
            ))
            let tracker = CupResetTracker()
            let token = try #require(try tracker.begin(count: 25))
            #expect(recovery.arm(kind: .cupReset, address: testCoffeeUUID))
            #expect(tracker.written(token: token, result: .succeeded(), settingsSerial: 10, idleSerial: 20))
            #expect(tracker.state == .waitingZero)

            // Newer non-zero settings (serial 12, count 25) arrives first.
            #expect(CupResetReadback.observe(tracker: tracker, recovery: recovery, sample: .settings(serial: 12, count: 25)).isEmpty)
            // Stale older zero (serial 11, count 0) and duplicate serial (12, count 0) MUST NOT overwrite newer 25!
            #expect(CupResetReadback.observe(tracker: tracker, recovery: recovery, sample: .settings(serial: 11, count: 0)).isEmpty)
            #expect(CupResetReadback.observe(tracker: tracker, recovery: recovery, sample: .settings(serial: 12, count: 0)).isEmpty)
            // Fresh idle zero (serial 21, count 0) alone cannot confirm against newer settings count 25!
            #expect(CupResetReadback.observe(tracker: tracker, recovery: recovery, sample: .idle(serial: 21, count: 0)).isEmpty)
            #expect(tracker.state == .waitingZero)
            #expect(recovery.pending)

            // Also verify idle channel rejects stale older zero after newer non-zero!
            #expect(CupResetReadback.observe(tracker: tracker, recovery: recovery, sample: .idle(serial: 23, count: 25)).isEmpty)
            #expect(CupResetReadback.observe(tracker: tracker, recovery: recovery, sample: .idle(serial: 22, count: 0)).isEmpty)
            #expect(CupResetReadback.observe(tracker: tracker, recovery: recovery, sample: .settings(serial: 13, count: 0)).isEmpty)
            #expect(tracker.state == .waitingZero)
            #expect(recovery.pending)

            // Strictly newer zero on idle (serial 24) + settings (serial 13 already 0) confirms and clears recovery!
            let finalEvents = CupResetReadback.observe(tracker: tracker, recovery: recovery, sample: .idle(serial: 24, count: 0))
            #expect(finalEvents == [.confirmed])
            #expect(tracker.state == .confirmed)
            #expect(!recovery.pending)
        }

        // Part B: Re-armed preheat rejects expired BrewPreparationWatchdog timer's old ownership!
        do {
            #expect(BrewPreparationWatchdog.timeoutMs == 600_000)

            for reachedReady in [false, true] {
                let stored = Box(MachineWriteRecoveryState.Record(kind: nil, address: nil))
                let recovery = MachineWriteRecoveryState(storage: .init(
                    read: { stored.get() },
                    write: { stored.set($0); return true }
                ))
                let tracker = BrewPreparation()
                let token = try #require(tracker.begin(profile: "curve-1", target: 91))
                #expect(recovery.arm(kind: .brewWait, address: testCoffeeUUID))
                let oldOwner = try #require(recovery.captureOwnership())
                #expect(tracker.written(token: token, result: .succeeded(), sampleSerial: 0))
                if reachedReady {
                    #expect(tracker.observe(sampleSerial: 1, correctedHundredthsC: 9_100))
                    #expect(tracker.state == .ready)
                }

                // Clear & re-arm the exact same canonical UUID -> ownership revision increments!
                #expect(recovery.clear())
                #expect(recovery.arm(kind: .brewWait, address: testCoffeeUUID))
                let newOwner = try #require(recovery.captureOwnership())
                #expect(oldOwner != newOwner)
                #expect(!recovery.owns(oldOwner))
                #expect(recovery.owns(newOwner))

                var cancelInvocations = 0
                let watchdogResult = BrewPreparationWatchdog.expire(
                    tracker: tracker,
                    token: token,
                    beforeCancel: { recovery.owns(oldOwner) },
                    authorizationFailure: "ownership changed",
                    requestCancel: {
                        cancelInvocations += 1
                        _ = tracker.beginCancel()
                        return nil
                    }
                )
                #expect(watchdogResult == BrewPreparationWatchdog.Result(outcome: .cancelBlocked, blocked: "ownership changed"))
                #expect(cancelInvocations == 0)
                #expect(tracker.state == .unknown)
                #expect(recovery.pending)
                #expect(recovery.owns(newOwner))
            }

            // Reentrant guard replacing preheat with a newer request cannot time out the newer request.
            let tracker = BrewPreparation()
            let oldToken = try #require(tracker.begin(profile: "old", target: 91))
            #expect(tracker.written(token: oldToken, result: .succeeded(), sampleSerial: 0))
            var newToken: UInt64 = 0
            var cancelCalls = 0
            let reentrantResult = BrewPreparationWatchdog.expire(
                tracker: tracker,
                token: oldToken,
                beforeCancel: {
                    tracker.consumed()
                    newToken = tracker.begin(profile: "new", target: 93) ?? 0
                    return true
                },
                authorizationFailure: "blocked",
                requestCancel: {
                    cancelCalls += 1
                    return nil
                }
            )
            #expect(reentrantResult == nil)
            #expect(cancelCalls == 0)
            #expect(tracker.permitsWrite(token: newToken, requestedTargetC: 93))
        }
    }

    @Test("RightLeverAutoController: 1500ms auto-tare, 7s target-weight stop, mismatch disarm, and manual lever downgrade")
    func rightLeverAutoControllerBehavior() throws {
        let raw = ByteFrame(Array(repeating: 0, count: 13))
        let pressureFixedHex = "08025c0046001e5a000000960001900000000053"
        let expected = try #require(RightLeverAutoController.SnapshotExpectation.fromStoredFrameHex(
            pressureFixedHex,
            targetHundredthsGram: 2_800,
            compensationHundredthsGram: 150
        ))

        func leverFrame(slot: Int = PassiveShotDetector.rightLeverAutoSlot, elapsed: Int = 1, statusBits: Int = 0x40, tempC: Int = 92) -> ExtractionTelemetry {
            ExtractionTelemetry(
                slotOrPhase: slot, elapsedSeconds: elapsed, pressureTenthsBar: 80,
                totalWaterTenthsMl: 120, brewTemperatureHundredthsC: 9200,
                flowTenthsMlPerSecond: 15, statusBits: statusBits, manualStageRaw: tempC, raw: raw
            )
        }

        // Happy path: 1500ms tare -> near-zero baseline -> 7s target stop with compensation
        let ctrl = RightLeverAutoController()
        try ctrl.begin(id: "rl-1", startedAtMs: 1_000, expectation: expected)
        #expect(ctrl.observeMachineFrame(leverFrame(elapsed: 1), atMs: 1_500) == nil)
        #expect(ctrl.evaluate(nowMs: 2_499, scaleReady: true, scaleSupportsTargetWeight: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 15_000, receivedAtMs: 2_450)) == .none)
        #expect(ctrl.evaluate(nowMs: 2_500, scaleReady: true, scaleSupportsTargetWeight: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 15_000, receivedAtMs: 2_450)) == .tare)
        ctrl.onTareResult(succeeded: true, atMs: 2_550)
        #expect(ctrl.evaluate(nowMs: 2_900, scaleReady: true, scaleSupportsTargetWeight: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 10, receivedAtMs: 2_800)) == .none)
        #expect(ctrl.baselineHundredthsGram == 10)
        #expect(ctrl.tareConfirmed)

        // Before 7s: does not stop
        _ = ctrl.observeMachineFrame(leverFrame(elapsed: 6), atMs: 7_000)
        #expect(ctrl.evaluate(nowMs: 7_100, scaleReady: true, scaleSupportsTargetWeight: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 2_700, receivedAtMs: 7_050)) == .none)

        // At 7s: net = 2660 - 10 + 150 = 2800 >= 2800 -> STOP_TARGET_WEIGHT once
        _ = ctrl.observeMachineFrame(leverFrame(elapsed: 7), atMs: 8_000)
        #expect(ctrl.evaluate(nowMs: 8_100, scaleReady: true, scaleSupportsTargetWeight: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 2_660, receivedAtMs: 8_050)) == .stopTargetWeight)
        ctrl.onStopResult(reason: .targetWeight, outcome: .succeeded)
        #expect(ctrl.stopReason == .targetWeight)
        #expect(ctrl.evaluate(nowMs: 8_500, scaleReady: true, scaleSupportsTargetWeight: true, scaleCanTare: true, reading: WeightReading(hundredthsGram: 3_200, receivedAtMs: 8_450)) == .none)

        // Mode mismatch disarms auto-stop but permits manual stop
        let mismatchCtrl = RightLeverAutoController()
        try mismatchCtrl.begin(id: "rl-2", startedAtMs: 1_000, expectation: expected)
        #expect(mismatchCtrl.observeMachineFrame(leverFrame(statusBits: 0x41, tempC: 92), atMs: 1_500) == .controlMode)
        #expect(!mismatchCtrl.weightStopArmed)
        #expect(mismatchCtrl.requestManualStop())

        // Left manual lever slot 7 resets and disarms right-lever controller
        let downgradeCtrl = RightLeverAutoController()
        try downgradeCtrl.begin(id: "rl-3", startedAtMs: 1_000, expectation: expected)
        #expect(downgradeCtrl.observeMachineFrame(leverFrame(slot: 7, elapsed: 2, statusBits: 0x60), atMs: 2_000) == nil)
        #expect(!downgradeCtrl.active)
    }

    @Test("Write trackers, StandaloneTare durability, DeviceIdentity permits, PreheatGate, ShotSafetyPolicy & Downlink probe abort")
    func writeTrackersPermitsAndSafetyPolicies() async throws {
        // 1. SettingsWriteTracker + SleepNowTracker + MachineWriteWatchdog + MachineWriteDispatchPermit
        let stored = Box(MachineWriteRecoveryState.Record(kind: nil, address: nil))
        let recovery = MachineWriteRecoveryState(storage: .init(
            read: { stored.get() },
            write: { stored.set($0); return true }
        ))
        let settingsTracker = SettingsWriteTracker()
        let reg = MachineWriteRegistration.begin(
            recovery: recovery,
            address: testCoffeeUUID,
            request: .setting(tracker: settingsTracker, change: .brewTemperature(celsius: 93), sampleSerial: 5)
        )
        guard case .registered(let sToken) = reg else {
            Issue.record("Expected setting registration")
            return
        }
        let permitCtx = MachineWriteDispatchPermit.Context(
            recovery: recovery,
            originalAddress: testCoffeeUUID.lowercased(),
            currentAddress: testCoffeeUUID,
            manualShotActive: false,
            shotRecoveryPending: false,
            shotActive: false,
            preparationActive: false
        )
        #expect(MachineWriteDispatchPermit.allows(token: sToken, request: .setting(settingsTracker), context: permitCtx))
        // Different device UUID rejected
        let wrongDeviceCtx = MachineWriteDispatchPermit.Context(
            recovery: recovery,
            originalAddress: testCoffeeUUID,
            currentAddress: testScaleUUID,
            manualShotActive: false,
            shotRecoveryPending: false,
            shotActive: false,
            preparationActive: false
        )
        #expect(!MachineWriteDispatchPermit.allows(token: sToken, request: .setting(settingsTracker), context: wrongDeviceCtx))

        #expect(MachineWriteResult.apply(token: sToken, result: .succeeded(), request: .setting(tracker: settingsTracker, sampleSerial: 5)) == .waiting)
        guard case .valid(.settings(let matchingSettings)) = HoyiCodec.decodeLive(makeSettingsBytes(brewTempC: 93)) else {
            Issue.record("Failed to decode settings")
            return
        }
        var events: [OrdinaryWriteReadback.Event] = []
        #expect(OrdinaryWriteReadback.settings(
            tracker: settingsTracker,
            recovery: recovery,
            serial: 6,
            frame: matchingSettings,
            publish: { events.append($0) }
        ))
        #expect(events == [.confirmed])
        #expect(!recovery.pending)

        // 2. SleepNowTracker + Watchdog timeout -> UNKNOWN -> reconciled on awake idle
        let sleepTracker = SleepNowTracker()
        let sleepToken = try #require(sleepTracker.begin())
        #expect(sleepTracker.written(token: sleepToken, result: .succeeded(), sampleSerial: 10))
        var scheduledDelay: Int64 = 0
        var scheduledBlock: (() -> Void)?
        let watchdog = MachineWriteWatchdog(
            schedule: { delay, block in
                scheduledDelay = delay
                scheduledBlock = block
            },
            currentSerials: {
                MachineWriteWatchdog.Serials(settings: 0, cupSettings: 0, cupIdle: 0, sleepFirst: 0, sleepSecond: 0, sleep: 10)
            }
        )
        var expiredCount = 0
        watchdog.awaitReadback(token: sleepToken, request: .sleep(sleepTracker), onExpired: { _ in expiredCount += 1 })
        #expect(scheduledDelay == 12_000)
        scheduledBlock?()
        #expect(expiredCount == 1)
        #expect(sleepTracker.state == .unknown)
        #expect(!sleepTracker.observe(sampleSerial: 11, sleepStateRaw: 0))
        #expect(sleepTracker.state == .reconciled)

        // 3. StandaloneTare + ScaleSessionControl synchronous callback settlement + 5s timeout + restored-unknown retry
        let clock = StepClock(1_000)
        let persistedFlag = Box(true) // simulate cold restart with pending tare marker
        let restoredTare = StandaloneTare(
            storage: .init(read: { persistedFlag.get() }, write: { persistedFlag.set($0); return true }),
            clock: { clock.now() }
        )
        #expect(restoredTare.state == .unknown)
        #expect(restoredTare.unresolved)
        // Restored unknown has no prior live timestamp, so immediate retry is permitted.
        #expect(restoredTare.canRetryUnknownTare(readingAtMs: 1_000))

        let scaleDriver = RecordingGattDriver()
        let scaleSession = try DeviceSession(role: .scale, driver: scaleDriver, clock: { clock.now() }, scaleAdapter: BookooScaleProtocolAdapter)
        try await connectBookooScaleSession(scaleSession, driver: scaleDriver, clock: clock)
        let serialCounter = Box<UInt64>(1)
        let scaleControl = try ScaleSessionControl(session: scaleSession, tareState: restoredTare, sampleSerial: { serialCounter.get() })
        #expect(!(await scaleControl.startAllowed))
        let tareOutcome = ResultLog<GattOperationResult>()
        await scaleControl.tare(beforeDispatch: { true }, done: { tareOutcome.append($0) })
        await completeLastCall(scaleSession, driver: scaleDriver, result: .succeeded())
        #expect(tareOutcome.snapshot().first?.isSuccess == true)
        #expect(await scaleControl.tareStatus == .waitingZero)
        // Fresh near-zero reading confirms tare and clears durable marker
        clock.advance(by: 100)
        await scaleControl.sample(sampleSerial: 2, hundredthsGram: 10, capturedAtMs: clock.now())
        #expect(await scaleControl.tareStatus == .confirmed)
        #expect(await scaleControl.startAllowed)
        #expect(!persistedFlag.get())

        // 4. PreheatGate, ShotDispatchPermit, ShotSafetyPolicy
        let prep = BrewPreparation()
        let pTok = try #require(prep.begin(profile: "p1", target: 92))
        prep.written(token: pTok, result: .succeeded(), sampleSerial: 1)
        #expect(prep.observe(sampleSerial: 2, correctedHundredthsC: 9_200))
        guard case .valid(.settings(let cafeSettings)) = HoyiCodec.decodeLive(makeSettingsBytes(flags: 0x3A, brewTempC: 92)) else {
            Issue.record("Failed to decode cafe settings")
            return
        }
        #expect(PreheatGate.startBlock(settings: cafeSettings, correctedHundredthsC: 9_200, profileId: "p1", targetC: 92, preparation: prep) == .modeChanged)
        #expect(ShotSafetyPolicy.reason(shot: .outcomeUnknown, coffee: .disconnected) == .unknownAndDisconnected)
        #expect(ShotSafetyPolicy.reason(shot: .outcomeUnknown, coffee: .ready) == .outcomeUnknown)
        #expect(ShotSafetyPolicy.reason(shot: .running, coffee: .disconnected) == .activeAndDisconnected)

        let shotPermit = ShotDispatchPermit.Context(
            originalAddress: testCoffeeUUID,
            currentAddress: testCoffeeUUID.lowercased(),
            sameHub: true,
            ready: true,
            sameValidatedProfile: true,
            manualShotActive: false,
            ordinaryWriteBusy: false,
            shotPending: true,
            shotAddress: testCoffeeUUID,
            originalMachineIntent: MachineWriteRecoveryState.Record(kind: .brewWait, address: testCoffeeUUID),
            currentMachineIntent: MachineWriteRecoveryState.Record(kind: .brewWait, address: testCoffeeUUID)
        )
        #expect(ShotDispatchPermit.allows(shotPermit))

        // 5. CoffeeDownlinkRecovery: manual lever aborts active 3s probe immediately & reboot clears CONTROL_UNRESPONSIVE
        let dr = CoffeeDownlinkRecovery()
        dr.onTargetDevice(testCoffeeUUID)
        dr.onStartCommandSent(generation: 1, sentAtMs: 1_000)
        dr.onManualStopRequested(generation: 1, nowMs: 4_000) // >= 3s arms probe
        let probeAct = dr.onShotSettled(generation: 1, nowMs: 4_500, coffeeState: .ready, isMachineAwakeIdle: true, isManualLeverActive: false, canProbeNow: true)
        #expect(probeAct == [.startReadOnlyProbe])
        #expect(dr.snapshot.isProbing)
        let abortAct = dr.onExtractionTelemetryObserved(generation: 1, atMs: 5_000)
        #expect(abortAct == [.cancelReadOnlyProbe])
        #expect(dr.snapshot.phase == .healthy)

        // Manual reconnect resets budget and clears fault on clean reboot handshake
        let manAct = dr.onManualReconnectRequested(shotState: .idle, isManualLeverActive: false)
        #expect(manAct == [.executeManualReconnectNow])
        #expect(dr.snapshot.autoProbesUsedInCycle == 0)
        dr.onCoffeeConnectedReady(generation: 2, freshSettingsHandshake: true, uplinkOnlyDegraded: false)
        #expect(dr.snapshot.phase == .healthy)
        #expect(dr.snapshot.showReconnectedNotice)
        dr.dismissReconnectedNotice()
        #expect(!dr.snapshot.showReconnectedNotice)
    }

    @Test("Fix Round 1 Critical #1: TimemoreLegacyReadOnly (unitVerified=false) stops at target weight with 0 BLE writes; offlineCandidate rejected")
    @HoyiSessionActor
    func timemoreLegacyReadOnlyObservationAndOfflineRejection() throws {
        func makeTimemoreLegacyFrame(primaryTenths: Int32, secondaryTenths: Int32 = 0) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 9)
            bytes[0] = 0x10
            var sec = secondaryTenths.littleEndian
            var pri = primaryTenths.littleEndian
            withUnsafeBytes(of: &sec) { src in
                for i in 0..<4 { bytes[1 + i] = src[i] }
            }
            withUnsafeBytes(of: &pri) { src in
                for i in 0..<4 { bytes[5 + i] = src[i] }
            }
            return bytes
        }

        let profile = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 108, firstSegmentFlowMode: false, preinfusionSeconds: 0,
            target1: 90, target2: 65, target3: 0, target4: 0,
            firstFlowTenths: 350, firstDurationSeconds: 22, secondFlowTenths: 170, thirdFlowTenths: 0, fourthFlowTenths: 0
        )

        let clock = StepClock(1_000)
        let coffee = FakeCoffeeControl()
        let scale = FakeScaleControl(capabilities: TimemoreLegacyReadOnlyScaleProtocolAdapter.capabilities)
        let controller = ExtractionController(coffee: coffee, scale: scale, clock: { clock.now() })
        let decoder = TimemoreLegacyReadOnlyScaleProtocolAdapter.makeStreamDecoder()

        // 1. Offline candidate observation MUST be rejected even when fresh and within weight bounds.
        let offlineObs = ScaleObservation(
            hundredthsGram: 12_000,
            unitVerified: true,
            raw: ByteFrame([0x01, 0x02]),
            evidence: .offlineCandidate,
            receivedAtMs: clock.now()
        )
        controller.weight(offlineObs)
        #expect(!controller.start(parameters: profile, targetHundredthsGram: 3_600, compensationHundredthsGram: 0))
        #expect(coffee.starts == 0)

        // 2. Real 9B Timemore legacy frame decodes with unitVerified == false and evidence == .liveReadOnly.
        //    ExtractionController.weight(_ observation:) MUST accept it and lock software tare baseline with 0 BLE writes.
        let batch0 = decoder.feed(makeTimemoreLegacyFrame(primaryTenths: 1_500), receivedAtMs: clock.now()) // 150.0g cup
        guard case .valid(let obs0) = batch0.latest else {
            Issue.record("Expected valid Timemore legacy frame")
            return
        }
        #expect(!obs0.unitVerified)
        #expect(obs0.evidence == .liveReadOnly)
        #expect(obs0.hundredthsGram == 15_000)

        controller.weight(obs0)
        #expect(controller.start(parameters: profile, targetHundredthsGram: 3_600, compensationHundredthsGram: 0))
        #expect(scale.tares == 0)
        #expect(coffee.starts == 1)
        #expect(controller.state == .running)
        #expect(controller.displayTareBaseline?.softwareTare == true)
        #expect(controller.displayTareBaseline?.baselineHundredthsGram == 15_000)

        // 3. Offline candidate cannot trigger target stop during running shot.
        clock.set(8_500)
        controller.weight(ScaleObservation(
            hundredthsGram: 25_000,
            unitVerified: true,
            raw: ByteFrame([0x01, 0x02]),
            evidence: .offlineCandidate,
            receivedAtMs: clock.now()
        ))
        #expect(coffee.stops == 0)
        #expect(controller.state == .running)

        // 4. Live Timemore legacy frame reaching 150.0g + 36.0g = 186.0g at >=7s triggers TARGET_WEIGHT stop with 0 BLE scale writes!
        let batchTarget = decoder.feed(makeTimemoreLegacyFrame(primaryTenths: 1_860), receivedAtMs: clock.now())
        guard case .valid(let obsTarget) = batchTarget.latest else {
            Issue.record("Expected valid Timemore legacy target frame")
            return
        }
        #expect(!obsTarget.unitVerified)
        controller.weight(obsTarget)
        #expect(coffee.stops == 1)
        #expect(controller.state == .stopRequested)
        #expect(controller.stopReason == .targetWeight)
        #expect(scale.tares == 0)
    }

    @Test("Fix Round 1 Critical #2: ExtractionController wired directly to real CoffeeSessionControl + ScaleSessionControl + DeviceSession enforces dequeue scale staleness and preserves stopOwner on rejected start")
    @HoyiSessionActor
    func extractionControllerWiredToRealDeviceSessionControls() async throws {
        let profileSlot7 = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 108, firstSegmentFlowMode: false, preinfusionSeconds: 0,
            target1: 90, target2: 65, target3: 0, target4: 0,
            firstFlowTenths: 350, firstDurationSeconds: 22, secondFlowTenths: 170, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let profileSlot5 = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 2, slot: 5,
            temperatureC: 92, maximumWaterMl: 108, firstSegmentFlowMode: false, preinfusionSeconds: 0,
            target1: 90, target2: 65, target3: 0, target4: 0,
            firstFlowTenths: 350, firstDurationSeconds: 0, secondFlowTenths: 170, thirdFlowTenths: 0, fourthFlowTenths: 0
        )

        let clock = StepClock(10_000)
        let coffeeDriver = RecordingGattDriver()
        let scaleDriver = RecordingGattDriver()

        let coffeeSession = try DeviceSession(
            role: .coffee,
            driver: coffeeDriver,
            clock: { clock.now() },
            customPressureStartPermit: { _ in true },
            customCurveStartPermit: { _ in true }
        )
        let scaleSession = try DeviceSession(
            role: .scale,
            driver: scaleDriver,
            clock: { clock.now() },
            scaleAdapter: BookooScaleProtocolAdapter
        )

        try await connectCoffeeSession(coffeeSession, driver: coffeeDriver, clock: clock, settingsBytes: makeSettingsBytes(flags: 0x3E, brewTempC: 92))
        try await connectBookooScaleSession(scaleSession, driver: scaleDriver, clock: clock)

        let coffeeGen = coffeeSession.generation
        coffeeSession.onNotification(generation: coffeeGen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleBytes(brewTempHundredths: 9200), capturedAtMs: clock.now())

        let tarePersisted = Box(false)
        let tareState = StandaloneTare(
            storage: .init(read: { tarePersisted.get() }, write: { tarePersisted.set($0); return true }),
            clock: { clock.now() }
        )
        let scaleSerial = Box<UInt64>(1)
        let coffeeControl = try CoffeeSessionControl(session: coffeeSession)
        let scaleControl = try ScaleSessionControl(session: scaleSession, tareState: tareState, sampleSerial: { scaleSerial.get() })
        let controller = ExtractionController(
            coffee: coffeeControl,
            scale: scaleControl,
            clock: { clock.now() },
            observationSerial: { scaleSerial.get() }
        )

        // Step 1: Real end-to-end start (slot 7) -> establishes stopOwner(slot 7) -> settles to ENDED_OBSERVED.
        let obsInitial = ScaleObservation(
            hundredthsGram: 0,
            unitVerified: true,
            raw: ByteFrame([]),
            evidence: .verifiedTransport,
            receivedAtMs: clock.now()
        )
        controller.weight(obsInitial)
        #expect(controller.start(parameters: profileSlot7, targetHundredthsGram: 0, compensationHundredthsGram: 0))
        await completeLastCall(coffeeSession, driver: coffeeDriver, result: .succeeded())
        #expect(controller.state == .running)
        controller.machineIdle()
        #expect(controller.state == .endedObserved)

        // Step 2: Queue a new weight-target start (slot 5) behind an in-flight light write.
        // Scale completes preflight tare and zero reading, queueing 0x02(slot 5) in coffeeSession.
        // Then scale reading goes stale (>1500ms) while coffee idle is kept fresh!
        // When blocker completes, ExtractionController's real beforeDispatch MUST reject with 0 bytes emitted
        // AND MUST NOT overwrite CoffeeSessionControl's earlier stopOwner (slot 7)!
        coffeeSession.writeSetting(.light(false), callback: { _ in })
        let coffeeWritesWithBlockerOnly = coffeeDriver.writeFrames().count

        clock.advance(by: 100)
        coffeeSession.onNotification(generation: coffeeGen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleBytes(brewTempHundredths: 9200), capturedAtMs: clock.now())
        scaleSerial.set(scaleSerial.get() + 1)
        controller.weight(ScaleObservation(hundredthsGram: 0, unitVerified: true, raw: ByteFrame([]), evidence: .verifiedTransport, receivedAtMs: clock.now()))

        #expect(controller.start(parameters: profileSlot5, targetHundredthsGram: 3_600, compensationHundredthsGram: 0))
        #expect(controller.preparingScale)
        await completeLastCall(scaleSession, driver: scaleDriver, result: .succeeded()) // Bookoo tare write succeeds

        clock.advance(by: 50)
        scaleSerial.set(scaleSerial.get() + 1)
        tareState.sample(sampleSerial: scaleSerial.get(), hundredthsGram: 0, capturedAtMs: clock.now())
        controller.weight(ScaleObservation(hundredthsGram: 0, unitVerified: true, raw: ByteFrame([]), evidence: .verifiedTransport, receivedAtMs: clock.now()))
        #expect(!controller.preparingScale) // 0x02(slot 5) is now queued behind the in-flight light write!

        // Let scale reading age 1600ms (>1500ms), while refreshing coffee idle so ONLY scale is stale!
        clock.advance(by: 1_600)
        coffeeSession.onNotification(generation: coffeeGen, endpoint: KnownGatt.coffeeNotify, bytes: makeIdleBytes(brewTempHundredths: 9200), capturedAtMs: clock.now())

        // Complete the in-flight light write -> queued 0x02(slot 5) dequeues and runs ExtractionController's real beforeDispatch!
        await completeLastCall(coffeeSession, driver: coffeeDriver, result: .succeeded())

        #expect(controller.state == .idle)
        #expect(controller.lastStartRejectedBeforeTransport)
        // ZERO new coffee writes emitted (0x02(slot 5) was never handed off to driver)!
        #expect(coffeeDriver.writeFrames().count == coffeeWritesWithBlockerOnly)

        // Verify stopOwner was NOT overwritten by the rejected slot-5 start: stop() MUST emit stop(slot: 7)!
        let stopResults = ResultLog<GattOperationResult>()
        coffeeControl.stop(done: { stopResults.append($0) })
        await completeLastCall(coffeeSession, driver: coffeeDriver, result: .succeeded())
        #expect(stopResults.snapshot().first?.isSuccess == true)
        let stop7Frame = try CoffeeCommands.stop(slot: 7).frame
        let stop5Frame = try CoffeeCommands.stop(slot: 5).frame
        #expect(coffeeDriver.writeFrames().last == stop7Frame)
        #expect(coffeeDriver.writeFrames().filter { $0 == stop5Frame }.isEmpty)

        // Step 3: Disconnected scale fails ScaleSessionControl.tare immediately without arming durable storage!
        scaleSession.disconnect()
        tareState.disconnected()
        #expect(!tarePersisted.get())
        let disconnectedTareResults = ResultLog<GattOperationResult>()
        scaleControl.tare(beforeDispatch: { true }, done: { disconnectedTareResults.append($0) })
        #expect(disconnectedTareResults.snapshot().count == 1)
        if case .failed = disconnectedTareResults.snapshot()[0] {} else {
            Issue.record("Expected disconnected scale tare to fail immediately")
        }
        #expect(!tarePersisted.get())
    }

    @Test("Fix Round 1 Important #1: MachineWriteAutoClearPolicy, BrewWriteDispatchPermit, MachineWriteAcknowledgement, MachineWriteDisconnection, and MachineRecoveryActivity")
    func remainingSafetyPoliciesAndTrackersCoverage() throws {
        // 1. MachineWriteAutoClearPolicy: auto-clear & user dismiss invariants
        func makeAutoFacts(
            recoveryKind: MachineWriteRecoveryState.Kind? = .brewWait,
            matchesDevice: Bool = true,
            downlinkUnresponsive: Bool = false,
            opaqueFence: Bool = false,
            splitOwned: Bool = false,
            frame: MachineWriteAutoClearPolicy.LiveStatusFrame = .idleAwakeClear,
            brewState: BrewPreparation.State = .unknown,
            settingsState: SettingsWriteTracker.State = .idle
        ) -> MachineWriteAutoClearPolicy.AutoClearFacts {
            MachineWriteAutoClearPolicy.AutoClearFacts(
                recoveryKind: recoveryKind,
                recoveryMatchesConnectedDevice: matchesDevice,
                connectedReady: true,
                connectedAddressPresent: true,
                downlinkControlUnresponsive: downlinkUnresponsive,
                opaqueV2RecoveryFence: opaqueFence,
                splitOwned: splitOwned,
                frame: frame,
                frameFresh: true,
                brewState: brewState,
                brewWaitConsumedByActiveShot: false,
                settingsState: settingsState,
                cupResetState: .idle,
                scheduleState: .idle,
                sleepNowState: .idle,
                idleSerialAfterBoundary: true,
                sleepSerialAfterBoundary: true,
                settingsFreshAfterBoundary: true,
                cupPairMatchedAfterBoundary: true,
                schedulePairFreshAfterBoundary: true,
                hasFreshAwakeOrAsleepIdle: true
            )
        }
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts()) == .brewWaitRecord)
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts(matchesDevice: false)) == .none) // cross-machine blocked
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts(downlinkUnresponsive: true)) == .none) // downlink fault blocked
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts(opaqueFence: true)) == .none) // opaque fence blocked
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts(splitOwned: true)) == .none) // split journal blocked
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts(brewState: .writing)) == .none) // in-flight busy blocked
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts(recoveryKind: .unknown)) == .none) // corrupt blocked
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts(recoveryKind: nil, brewState: .unknown)) == .brewPreparationMemoryOnly)
        #expect(MachineWriteAutoClearPolicy.evaluateAutoClear(makeAutoFacts(recoveryKind: .setting, frame: .settings)) == .settingRecord)

        let dismissAllowed = MachineWriteAutoClearPolicy.UserDismissFacts(
            recoveryKind: .setting,
            manualSafetyPending: false,
            opaqueV2RecoveryFence: false,
            splitOwned: false,
            shotActive: false,
            brewWaitConsumedByActiveShot: false,
            brewState: .idle,
            settingsState: .unknown,
            cupResetState: .idle,
            scheduleState: .idle,
            sleepNowState: .idle
        )
        #expect(MachineWriteAutoClearPolicy.evaluateUserDismiss(dismissAllowed) == .settingRecord)
        let dismissBlockedByBusy = MachineWriteAutoClearPolicy.UserDismissFacts(
            recoveryKind: .setting,
            manualSafetyPending: false,
            opaqueV2RecoveryFence: false,
            splitOwned: false,
            shotActive: false,
            brewWaitConsumedByActiveShot: false,
            brewState: .idle,
            settingsState: .waitingReadback,
            cupResetState: .idle,
            scheduleState: .idle,
            sleepNowState: .idle
        )
        #expect(MachineWriteAutoClearPolicy.evaluateUserDismiss(dismissBlockedByBusy) == .none)
        let dismissBlockedByManualSafety = MachineWriteAutoClearPolicy.UserDismissFacts(
            recoveryKind: .brewWait,
            manualSafetyPending: true,
            opaqueV2RecoveryFence: false,
            splitOwned: false,
            shotActive: false,
            brewWaitConsumedByActiveShot: false,
            brewState: .unknown,
            settingsState: .idle,
            cupResetState: .idle,
            scheduleState: .idle,
            sleepNowState: .idle
        )
        #expect(MachineWriteAutoClearPolicy.evaluateUserDismiss(dismissBlockedByManualSafety) == .none)

        // 2. BrewWriteDispatchPermit: valid owner vs stale owner vs profile change vs zero cancel
        let brewStorage = Box(MachineWriteRecoveryState.Record(kind: nil, address: nil))
        let brewRecovery = MachineWriteRecoveryState(storage: .init(
            read: { brewStorage.get() },
            write: { brewStorage.set($0); return true }
        ))
        let prep = BrewPreparation()
        let brewToken = try #require(prep.begin(profile: "curve-A", target: 92))
        #expect(brewRecovery.arm(kind: .brewWait, address: testCoffeeUUID))
        let brewOwner = try #require(brewRecovery.captureOwnership())

        func makeBrewContext(
            owner: RecoveryOwnership? = brewOwner,
            currentAddress: String? = testCoffeeUUID.lowercased(),
            manualShot: Bool = false,
            sameProfile: Bool = true
        ) -> BrewWriteDispatchPermit.Context {
            BrewWriteDispatchPermit.Context(
                recovery: brewRecovery,
                owner: owner,
                originalAddress: testCoffeeUUID,
                currentAddress: currentAddress,
                sameHub: true,
                ready: true,
                manualShot: manualShot,
                shotPending: false,
                shotActive: false,
                sameValidatedProfile: sameProfile
            )
        }
        #expect(BrewWriteDispatchPermit.allows(token: brewToken, preparation: prep, targetC: 92, context: makeBrewContext()))
        #expect(!BrewWriteDispatchPermit.allows(token: brewToken, preparation: prep, targetC: 92, context: makeBrewContext(currentAddress: testScaleUUID)))
        #expect(!BrewWriteDispatchPermit.allows(token: brewToken, preparation: prep, targetC: 92, context: makeBrewContext(manualShot: true)))
        #expect(!BrewWriteDispatchPermit.allows(token: brewToken, preparation: prep, targetC: 92, context: makeBrewContext(sameProfile: false)))
        // Zero-target cancel does NOT require sameValidatedProfile
        let cancelToken = try #require(prep.beginCancel())
        #expect(BrewWriteDispatchPermit.allows(token: cancelToken, preparation: prep, targetC: 0, context: makeBrewContext(sameProfile: false)))

        // 3. MachineWriteAcknowledgement: waiting -> clearFailed -> acknowledged
        let allowClearWrite = Box(false)
        let ackStorage = Box(MachineWriteRecoveryState.Record(kind: nil, address: nil))
        let ackRecovery = MachineWriteRecoveryState(storage: .init(
            read: { ackStorage.get() },
            write: { next in
                if !next.pending && !allowClearWrite.get() { return false }
                ackStorage.set(next)
                return true
            }
        ))
        #expect(ackRecovery.arm(kind: .brewWait, address: testCoffeeUUID))
        let ackOwner = try #require(ackRecovery.captureOwnership())
        let brewEvidence = MachineWriteRecoveryState.BrewWaitEvidence(
            address: testCoffeeUUID,
            idleAwake: true,
            idleSerial: 12,
            idleAtMs: 5_000,
            nowMs: 5_200,
            writeActive: false
        )
        #expect(MachineWriteAcknowledgement.acknowledge(recovery: ackRecovery, ready: false, request: .brewWait(evidence: brewEvidence, afterIdleSerial: 10), expectedOwner: ackOwner) == .waiting)
        #expect(MachineWriteAcknowledgement.acknowledge(recovery: ackRecovery, ready: true, request: .brewWait(evidence: brewEvidence, afterIdleSerial: 10), expectedOwner: ackOwner) == .clearFailed)
        allowClearWrite.set(true)
        #expect(MachineWriteAcknowledgement.acknowledge(recovery: ackRecovery, ready: true, request: .brewWait(evidence: brewEvidence, afterIdleSerial: 10), expectedOwner: ackOwner) == .acknowledged)
        #expect(!ackRecovery.pending)

        // 4. MachineWriteDisconnection & MachineRecoveryActivity
        let sTracker = SettingsWriteTracker()
        let cTracker = CupResetTracker()
        let schedTracker = SleepScheduleWriteTracker()
        let slTracker = SleepNowTracker()
        let bTracker = BrewPreparation()
        _ = sTracker.begin(.light(true))
        _ = try cTracker.begin(count: 10)
        let days = (0..<7).map { _ in WeeklySleepDay(enabled: false, time: SleepDay(sleepHour: 22, sleepMinute: 0, wakeHour: 7, wakeMinute: 0)) }
        _ = schedTracker.begin(schedule: try WeeklySleepSchedule(days: days), firstSerial: 1, secondSerial: 2)
        _ = slTracker.begin()
        _ = bTracker.begin(profile: "p", target: 92)

        #expect(MachineRecoveryActivity.isBusy(sTracker.state))
        #expect(MachineRecoveryActivity.isBusy(cTracker.state))
        #expect(MachineRecoveryActivity.isBusy(schedTracker.state))
        #expect(MachineRecoveryActivity.isBusy(slTracker.state))
        #expect(MachineRecoveryActivity.isBusy(bTracker.state))
        #expect(!MachineRecoveryActivity.available(kind: .setting, cup: cTracker.state, setting: sTracker.state, schedule: schedTracker.state, sleep: slTracker.state, brew: bTracker.state, shotPending: false, shotActive: false))

        let disconnection = MachineWriteDisconnection(settings: sTracker, cups: cTracker, schedule: schedTracker, sleep: slTracker, brew: bTracker)
        disconnection.apply(.init(settings: 5, cupSettings: 6, cupIdle: 7, sleepFirst: 8, sleepSecond: 9, sleep: 10))
        #expect(sTracker.state == .unknown)
        #expect(cTracker.state == .unknown)
        #expect(schedTracker.state == .unknown)
        #expect(slTracker.state == .unknown)
        #expect(bTracker.state == .unknown)
        #expect(MachineRecoveryActivity.available(kind: .setting, cup: cTracker.state, setting: sTracker.state, schedule: schedTracker.state, sleep: slTracker.state, brew: bTracker.state, shotPending: false, shotActive: false))
        #expect(!MachineRecoveryActivity.available(kind: .brewWait, cup: cTracker.state, setting: sTracker.state, schedule: schedTracker.state, sleep: slTracker.state, brew: bTracker.state, shotPending: true, shotActive: false))
        #expect(MachineRecoveryActivity.available(kind: .brewWait, cup: cTracker.state, setting: sTracker.state, schedule: schedTracker.state, sleep: slTracker.state, brew: bTracker.state, shotPending: false, shotActive: false))
    }
}
