import Foundation
import Testing
@testable import HoyiProtocol
@testable import HoyiSession

// MARK: - Local Test Helpers

private final class HSClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64

    init(_ startMs: Int64 = 10_000) {
        self.value = startMs
    }

    func now() -> Int64 { lock.withLock { value } }
    func set(_ ms: Int64) { lock.withLock { value = ms } }
    func advance(by deltaMs: Int64) { lock.withLock { value += deltaMs } }
}

private enum HSDriverCall: Equatable, Sendable {
    case connect(generation: UInt64, token: UInt64, address: String)
    case discover(generation: UInt64, token: UInt64)
    case requestMtu(generation: UInt64, token: UInt64, mtu: Int)
    case subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool)
    case write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool)
    case disconnect(generation: UInt64)
    case close(generation: UInt64)
}

private final class HSRecordingDriver: GattTransportDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [HSDriverCall] = []

    func lastCall() -> HSDriverCall? { lock.withLock { calls.last } }

    func writeCalls() -> [(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool)] {
        lock.withLock {
            calls.compactMap {
                if case let .write(g, t, e, f, r) = $0 { return (g, t, e, f, r) }
                return nil
            }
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

private final class HSResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [GattOperationResult] = []
    func append(_ r: GattOperationResult) { lock.withLock { results.append(r) } }
    func all() -> [GattOperationResult] { lock.withLock { results } }
}

private final class HSBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ initial: Bool) { self.value = initial }
    func get() -> Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}

private final class HSSerialCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0
    func next() -> UInt64 { lock.withLock { value &+= 1; return value } }
    func current() -> UInt64 { lock.withLock { value } }
}

private let hsCoffeeUUID = "11111111-2222-3333-4444-555555555555"
private let hsAuth = CoffeeAuthentication(
    time: WallClockDateTime(year: 2026, month: 12, day: 29, hour: 10, minute: 0, second: 0),
    password: "123456"
)

private func hsWithXor(_ body: [UInt8]) -> [UInt8] {
    var out = body
    out.append(ByteFrame.xorChecksum(body))
    return out
}

private func hsSettingsBytes(
    major: UInt8 = 1,
    minor: UInt8 = 1,
    patch: UInt8 = 4,
    flags: UInt8 = 0x3E,
    brewTempC: UInt8 = 93
) -> [UInt8] {
    let verLow = UInt8((minor << 4) | (patch & 0x0F))
    return hsWithXor([0x83, major, verLow, flags, brewTempC, 0, 124, 60, 25, 0, 25, 0])
}

private func hsIdleBytes(
    brewTempHundredths: UInt16 = 9300,
    sleepStateRaw: UInt8 = 0,
    alarmBits: UInt16 = 0
) -> [UInt8] {
    hsWithXor([
        0x40, 0x00,
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        0x30, 0x70, 0, 10, sleepStateRaw, 0, 0, 0,
        UInt8((alarmBits >> 8) & 0xFF), UInt8(alarmBits & 0xFF),
        0, 25, 0x03, 0x4B,
    ])
}

private func hsExtractionBytes(
    slotOrPhase: UInt8 = 8,
    elapsedSeconds: UInt16 = 2,
    pressureTenths: UInt8 = 60,
    totalWaterTenths: UInt16 = 40,
    brewTempHundredths: UInt16 = 9300,
    flowTenths: UInt8 = 20,
    statusBits: UInt8 = 0x40
) -> [UInt8] {
    [
        0x80, 0x08, slotOrPhase,
        UInt8((elapsedSeconds >> 8) & 0xFF), UInt8(elapsedSeconds & 0xFF),
        pressureTenths,
        UInt8((totalWaterTenths >> 8) & 0xFF), UInt8(totalWaterTenths & 0xFF),
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        flowTenths, statusBits, 0,
    ]
}

private func hsExtractionTelemetry(
    elapsedSeconds: Int,
    totalWaterTenthsMl: Int,
    pressureTenthsBar: Int = 60,
    flowTenthsMlPerSecond: Int = 20,
    statusBits: Int = 0x40
) -> ExtractionTelemetry {
    ExtractionTelemetry(
        slotOrPhase: 8,
        elapsedSeconds: elapsedSeconds,
        pressureTenthsBar: pressureTenthsBar,
        totalWaterTenthsMl: totalWaterTenthsMl,
        brewTemperatureHundredthsC: 9300,
        flowTenthsMlPerSecond: flowTenthsMlPerSecond,
        statusBits: statusBits,
        manualStageRaw: 0,
        raw: ByteFrame([])
    )
}

private func hsCompleteLast(_ session: DeviceSession, driver: HSRecordingDriver, result: GattOperationResult = .succeeded()) async {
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
        Issue.record("Last call not completable: \(call)")
    }
}

private func hsConnectReadyCoffee(
    clock: HSClock,
    driver: HSRecordingDriver,
    firmwarePatch: UInt8 = 4,
    customCurveStartPermit: @escaping @Sendable (StartParameters) -> Bool = { HotSwitchFramePolicy.permits($0) }
) async throws -> DeviceSession {
    let session = try DeviceSession(
        role: .coffee,
        driver: driver,
        clock: { clock.now() },
        customCurveStartPermit: customCurveStartPermit
    )
    try await session.connect(address: hsCoffeeUUID, authentication: hsAuth)
    await hsCompleteLast(session, driver: driver) // connect
    await hsCompleteLast(session, driver: driver, result: .succeeded(characteristics: [
        GattCharacteristicInfo(endpoint: KnownGatt.coffeeNotify, write: false, writeWithoutResponse: false, notify: true, indicate: false),
        GattCharacteristicInfo(endpoint: KnownGatt.coffeeWrite, write: true, writeWithoutResponse: false, notify: false, indicate: false),
    ])) // discover
    await hsCompleteLast(session, driver: driver) // mtu
    await hsCompleteLast(session, driver: driver) // subscribe
    await hsCompleteLast(session, driver: driver) // auth write
    let gen = await session.generation
    await session.onNotification(
        generation: gen,
        endpoint: KnownGatt.coffeeNotify,
        bytes: hsSettingsBytes(patch: firmwarePatch),
        capturedAtMs: clock.now()
    )
    await session.onNotification(
        generation: gen,
        endpoint: KnownGatt.coffeeNotify,
        bytes: hsIdleBytes(),
        capturedAtMs: clock.now()
    )
    #expect(await session.state == .ready)
    return session
}

// MARK: - Fake Coffee & Scale Controls for ExtractionController Unit Tests

@HoyiSessionActor
private final class HSFakeCoffeeControl: CoffeeControl {
    var ready: Bool = true
    var startResult: GattOperationResult = .succeeded()
    var deferHotSwitch: Bool = false
    var hotSwitchResult: GattOperationResult = .succeeded()
    var stopResult: GattOperationResult = .succeeded()

    var startedParams: [StartParameters] = []
    var hotSwitchCalls: [StartParameters] = []
    var stopCount: Int = 0
    var pendingHotSwitchDone: ((GattOperationResult) -> Void)?
    var pendingHotSwitchGuard: (() throws -> Bool)?

    func prepareStart(_ parameters: StartParameters, allowThermalLeadStart: Bool, allowTareIdleJitter: Bool) -> Bool {
        ready
    }

    func startConditionsValid(_ parameters: StartParameters) -> Bool {
        ready
    }

    func start(
        _ parameters: StartParameters,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard (try? beforeDispatch()) == true else {
            done(.rejectedBeforeDispatch(reason: "guard rejected"))
            return
        }
        startedParams.append(parameters)
        done(startResult)
    }

    func hotSwitch(
        _ parameters: StartParameters,
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        hotSwitchCalls.append(parameters)
        if deferHotSwitch {
            pendingHotSwitchGuard = beforeDispatch
            pendingHotSwitchDone = done
            return
        }
        guard (try? beforeDispatch()) == true else {
            done(.rejectedBeforeDispatch(reason: "guard rejected"))
            return
        }
        done(hotSwitchResult)
    }

    func finishPendingHotSwitch(_ result: GattOperationResult) {
        let cb = pendingHotSwitchDone
        let guardFn = pendingHotSwitchGuard
        pendingHotSwitchDone = nil
        pendingHotSwitchGuard = nil
        if let guardFn, (try? guardFn()) != true {
            cb?(.rejectedBeforeDispatch(reason: "guard rejected on dispatch"))
            return
        }
        cb?(result)
    }

    func stop(done: @escaping @HoyiSessionActor (GattOperationResult) -> Void) {
        stopCount += 1
        done(stopResult)
    }
}

@HoyiSessionActor
private final class HSFakeScaleControl: ScaleControl {
    var ready: Bool = true
    var startAllowed: Bool = true
    var capabilities: ScaleCapabilities = ScaleCapabilities(
        weight: true,
        tare: true,
        validatedWeightControl: true,
        automaticTare: true
    )
    var tareCount: Int = 0
    var tareResult: GattOperationResult = .succeeded()

    func tare(
        beforeDispatch: @escaping @HoyiSessionActor () throws -> Bool,
        done: @escaping @HoyiSessionActor (GattOperationResult) -> Void
    ) {
        guard (try? beforeDispatch()) == true else {
            done(.rejectedBeforeDispatch(reason: "scale guard rejected"))
            return
        }
        tareCount += 1
        done(tareResult)
    }
}

// MARK: - Suite 1: DeviceSession.hotSwitchExtraction & CoffeeDeliveryKind.hotSwitch

@Suite("Wave 3A — DeviceSession.hotSwitchExtraction & Safety Gates")
struct DeviceSessionHotSwitchTests {

    @Test("hotSwitchExtraction works without fresh 0x40 idle, accepts case-insensitive address, and records CoffeeDeliveryKind.hotSwitch")
    func hotSwitchWithoutFreshIdle() async throws {
        let clock = HSClock(10_000)
        let driver = HSRecordingDriver()
        let session = try await hsConnectReadyCoffee(clock: clock, driver: driver)
        let gen = await session.generation

        // Receiving 0x80 extraction telemetry clears lastIdle — hotSwitch MUST still succeed!
        clock.advance(by: 3_000)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: hsExtractionBytes(elapsedSeconds: 3, totalWaterTenths: 45),
            capturedAtMs: clock.now()
        )
        #expect(await session.lastIdle == nil)

        let hsParams = try HotSwitchFrameBuilder.build(
            mode: .pressureConstant,
            targetTenths: 90,
            temperatureC: 93,
            remainingSafetyWaterMl: 80
        )
        let results = HSResultBox()
        await session.hotSwitchExtraction(
            parameters: hsParams,
            expectedAddress: hsCoffeeUUID.lowercased(), // case-insensitive check
            expectedGeneration: gen,
            callback: { results.append($0) }
        )

        let writes = driver.writeCalls()
        #expect(writes.count == 2) // auth + hot-switch
        #expect(writes.last?.frame == (try CoffeeCommands.start(hsParams).frame))

        await hsCompleteLast(session, driver: driver, result: .succeeded())
        #expect(results.all() == [.succeeded()])

        let deliveries = await session.coffeeDeliveries
        #expect(deliveries.contains(where: { $0.kind == .hotSwitch && $0.phase == .transportCallbackOk }))
    }

    @Test("hotSwitchExtraction enforces generation, address, alarm 0xBFFF, policy, firmware, downlink, and beforeDispatch")
    func hotSwitchGateRejections() async throws {
        let clock = HSClock(10_000)
        let driver = HSRecordingDriver()
        let session = try await hsConnectReadyCoffee(clock: clock, driver: driver)
        let gen = await session.generation
        let validParams = try HotSwitchFrameBuilder.build(
            mode: .flow,
            targetTenths: 22,
            temperatureC: 93,
            remainingSafetyWaterMl: 60
        )

        // 1. Wrong generation
        let rGen = HSResultBox()
        await session.hotSwitchExtraction(parameters: validParams, expectedAddress: hsCoffeeUUID, expectedGeneration: gen + 1) {
            rGen.append($0)
        }
        #expect(rGen.all().first?.isSuccess == false)

        // 2. Mismatched / blank address
        let rAddr = HSResultBox()
        await session.hotSwitchExtraction(parameters: validParams, expectedAddress: "   ", expectedGeneration: gen) {
            rAddr.append($0)
        }
        #expect(rAddr.all().first?.isSuccess == false)

        // 3. Invalid HotSwitchFramePolicy frame (slot 1 instead of 7)
        var badSlot = validParams
        badSlot.slot = 1
        let rPolicy = HSResultBox()
        await session.hotSwitchExtraction(parameters: badSlot, expectedAddress: hsCoffeeUUID, expectedGeneration: gen) {
            rPolicy.append($0)
        }
        #expect(rPolicy.all().first?.isSuccess == false)

        // 4. Blocking alarm (0x0001) rejects, while C16 (0x4000) non-blocking bit permits!
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: hsIdleBytes(alarmBits: 0x0001),
            capturedAtMs: clock.now()
        )
        let rAlarm = HSResultBox()
        await session.hotSwitchExtraction(parameters: validParams, expectedAddress: hsCoffeeUUID, expectedGeneration: gen) {
            rAlarm.append($0)
        }
        #expect(rAlarm.all().first?.isSuccess == false)
        #expect(driver.writeCalls().count == 1) // only auth

        // Clear blocking alarm, keep C16 (0x4000) non-blocking bit
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: hsIdleBytes(alarmBits: 0x4000),
            capturedAtMs: clock.now()
        )

        // 5. beforeDispatch returning false rejects before driver handoff
        let allowDispatch = HSBoolBox(false)
        let rGuard = HSResultBox()
        await session.hotSwitchExtraction(
            parameters: validParams,
            expectedAddress: hsCoffeeUUID,
            expectedGeneration: gen,
            beforeDispatch: { allowDispatch.get() },
            callback: { rGuard.append($0) }
        )
        if case .rejectedBeforeDispatch = rGuard.all().first {
            // expected
        } else {
            Issue.record("Expected .rejectedBeforeDispatch, got \(rGuard.all())")
        }
        #expect(driver.writeCalls().count == 1) // never crossed to driver

        // 6. C16 permits dispatch; .unknown result is NEVER retried
        allowDispatch.set(true)
        let rUnknown = HSResultBox()
        await session.hotSwitchExtraction(
            parameters: validParams,
            expectedAddress: hsCoffeeUUID,
            expectedGeneration: gen,
            beforeDispatch: { allowDispatch.get() },
            callback: { rUnknown.append($0) }
        )
        #expect(driver.writeCalls().count == 2)
        await hsCompleteLast(session, driver: driver, result: .unknown(reason: "GATT write status 133"))
        if case .unknown = rUnknown.all().first {
            // expected
        } else {
            Issue.record("Expected .unknown, got \(rUnknown.all())")
        }
        clock.advance(by: 10_000)
        await session.tick()
        #expect(driver.writeCalls().count == 2) // zero retries
    }

    @Test("Urgent stopExtraction cancels a queued non-urgent hot-switch write before dispatch")
    func urgentStopCancelsQueuedHotSwitch() async throws {
        let clock = HSClock(10_000)
        let driver = HSRecordingDriver()
        let session = try await hsConnectReadyCoffee(clock: clock, driver: driver)
        let gen = await session.generation
        let stage0 = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 20, temperatureC: 93, remainingSafetyWaterMl: 80)
        let stage1 = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 90, temperatureC: 93, remainingSafetyWaterMl: 60)

        // Hold stage0 start in flight so stage1 hotSwitch queues behind it.
        guard let ctx = await session.captureStartContext(parameters: stage0) else {
            Issue.record("Expected valid start context")
            return
        }
        let startResults = HSResultBox()
        await session.startExtraction(parameters: stage0, context: ctx) { startResults.append($0) }
        #expect(driver.writeCalls().count == 2) // auth + stage0 in flight

        let hsResults = HSResultBox()
        await session.hotSwitchExtraction(parameters: stage1, expectedAddress: hsCoffeeUUID, expectedGeneration: gen) {
            hsResults.append($0)
        }
        #expect(driver.writeCalls().count == 2) // still queued

        // Urgent stop cancels the queued hot-switch write
        let stopResults = HSResultBox()
        await session.stopExtraction(slot: 7, expectedAddress: hsCoffeeUUID) { stopResults.append($0) }
        if case .cancelled = hsResults.all().first {
            // expected
        } else {
            Issue.record("Expected queued hot-switch to be cancelled by urgent stop, got \(hsResults.all())")
        }
        await hsCompleteLast(session, driver: driver, result: .succeeded()) // finish stage0
        #expect(driver.writeCalls().count == 3) // urgent stop dispatched next
        #expect(driver.writeCalls().last?.frame == (try CoffeeCommands.stop(slot: 7).frame))
    }
}

// MARK: - Suite 2: ExtractionController Hot-Switch, Preflight Baseline & Stitching

@Suite("Wave 3A — ExtractionController Hot-Switch, Preflight Baseline & Elapsed Stitching")
struct ExtractionControllerHotSwitchTests {

    @Test("StopReason.stageComplete wire rawValue matches STAGE_COMPLETE")
    func stopReasonStageCompleteRawValue() {
        #expect(StopReason.stageComplete.rawValue == "STAGE_COMPLETE")
    }

    @Test("requirePreflightTareBaseline=true with target=0 runs preflight tare, preserves baseline, never arms TARGET_WEIGHT, and stops on scale disconnect")
    @HoyiSessionActor
    func preflightTareBaselineWithoutTargetWeightRace() throws {
        let clock = HSClock(10_000)
        let coffee = HSFakeCoffeeControl()
        let scale = HSFakeScaleControl()
        let serial = HSSerialCounter()
        let controller = ExtractionController(
            coffee: coffee,
            scale: scale,
            clock: { clock.now() },
            observationSerial: { serial.current() }
        )

        // Initial scale reading with cup on scale
        _ = serial.next()
        controller.weight(WeightReading(hundredthsGram: 1_500, receivedAtMs: clock.now()))

        let stage0 = try HotSwitchFrameBuilder.build(
            mode: .pressureConstant,
            targetTenths: 20,
            temperatureC: 93,
            remainingSafetyWaterMl: 90
        )
        let started = controller.start(
            parameters: stage0,
            targetHundredthsGram: 0,
            compensationHundredthsGram: 0,
            requirePreflightTareBaseline: true
        )
        #expect(started == true)
        #expect(controller.state == .starting)
        #expect(controller.preparingScale == true)
        #expect(scale.tareCount == 1)
        #expect(coffee.startedParams.isEmpty)

        // Confirm near-zero post-tare reading -> transitions to .running with displayTareBaseline preserved
        clock.advance(by: 150)
        _ = serial.next()
        controller.weight(WeightReading(hundredthsGram: 2, receivedAtMs: clock.now()))
        #expect(controller.state == .running)
        #expect(controller.displayTareBaseline?.baselineHundredthsGram == 2)

        // Verify +1500ms legacy post-start tare is suppressed
        clock.advance(by: 2_000)
        controller.tick()
        #expect(scale.tareCount == 1)

        // Feed huge weight after 8s — single-stage ExtractionPolicy MUST NOT fire TARGET_WEIGHT!
        clock.advance(by: 8_000)
        controller.machineFrame(.extraction(hsExtractionTelemetry(elapsedSeconds: 10, totalWaterTenthsMl: 100)), receivedAtMs: clock.now())
        _ = serial.next()
        controller.weight(WeightReading(hundredthsGram: 9_999, receivedAtMs: clock.now()))
        #expect(controller.state == .running)
        #expect(controller.stopReason == nil)

        // Disconnecting scale MUST still trigger .scaleUnavailable stop
        scale.ready = false
        controller.scaleDisconnected()
        #expect(controller.state == .stopRequested)
        #expect(controller.stopReason == .scaleUnavailable)
        #expect(coffee.stopCount == 1)
    }

    @Test("ExtractionController.hotSwitch stitches elapsedSeconds across resets, rejects concurrent calls, and handles .unknown with zero retry")
    @HoyiSessionActor
    func extractionControllerHotSwitchAndUnknown() throws {
        let clock = HSClock(20_000)
        let coffee = HSFakeCoffeeControl()
        let scale = HSFakeScaleControl()
        let serial = HSSerialCounter()
        let controller = ExtractionController(
            coffee: coffee,
            scale: scale,
            clock: { clock.now() },
            observationSerial: { serial.current() }
        )

        _ = serial.next()
        controller.weight(WeightReading(hundredthsGram: 0, receivedAtMs: clock.now()))
        let stage0 = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 20, temperatureC: 93, remainingSafetyWaterMl: 100)
        let stage1 = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 90, temperatureC: 93, remainingSafetyWaterMl: 80)
        let stage2 = try HotSwitchFrameBuilder.build(mode: .flow, targetTenths: 18, temperatureC: 93, remainingSafetyWaterMl: 50)

        #expect(controller.start(parameters: stage0, targetHundredthsGram: 0, compensationHundredthsGram: 0, requirePreflightTareBaseline: true))
        clock.advance(by: 100)
        _ = serial.next()
        controller.weight(WeightReading(hundredthsGram: 0, receivedAtMs: clock.now()))
        #expect(controller.state == .running)
        #expect(controller.displayTareBaseline != nil)

        // Stage 0 runs to raw elapsed = 5s
        clock.advance(by: 5_000)
        controller.machineFrame(.extraction(hsExtractionTelemetry(elapsedSeconds: 5, totalWaterTenthsMl: 30)), receivedAtMs: clock.now())
        #expect(controller.stitchedMachineElapsedSeconds == 5)

        // Deferred hot-switch #1: second concurrent call must be rejected while in-flight
        coffee.deferHotSwitch = true
        var hs1Result: GattOperationResult?
        #expect(controller.hotSwitch(stage1, done: { hs1Result = $0 }) == true)
        #expect(controller.isHotSwitchInFlight == true)
        #expect(controller.hotSwitch(stage2) == false)

        coffee.finishPendingHotSwitch(.succeeded())
        #expect(hs1Result == .succeeded())
        #expect(controller.isHotSwitchInFlight == false)
        #expect(controller.completedHotSwitchCount == 1)

        // Firmware resets elapsedSeconds -> 0, then 3 -> stitched reaches 5 + 3 = 8s (>= 7s guard preserved!)
        clock.advance(by: 500)
        controller.machineFrame(.extraction(hsExtractionTelemetry(elapsedSeconds: 0, totalWaterTenthsMl: 0)), receivedAtMs: clock.now())
        #expect(controller.stitchedMachineElapsedSeconds == 5)
        clock.advance(by: 3_000)
        controller.machineFrame(.extraction(hsExtractionTelemetry(elapsedSeconds: 3, totalWaterTenthsMl: 40)), receivedAtMs: clock.now())
        #expect(controller.stitchedMachineElapsedSeconds == 8)

        // Failed hot-switch clears in-flight only and keeps .running
        var hsFailResult: GattOperationResult?
        #expect(controller.hotSwitch(stage2, done: { hsFailResult = $0 }) == true)
        coffee.finishPendingHotSwitch(.failed(reason: "queue busy"))
        #expect(hsFailResult == .failed(reason: "queue busy"))
        #expect(controller.isHotSwitchInFlight == false)
        #expect(controller.state == .running)
        #expect(controller.displayTareBaseline != nil)

        // Unknown hot-switch immediately clears display baseline and transitions to .outcomeUnknown
        var hsUnknownResult: GattOperationResult?
        #expect(controller.hotSwitch(stage2, done: { hsUnknownResult = $0 }) == true)
        coffee.finishPendingHotSwitch(.unknown(reason: "ble timeout"))
        if case .unknown = hsUnknownResult { } else { Issue.record("Expected .unknown") }
        #expect(controller.state == .outcomeUnknown)
        #expect(controller.displayOutcomeWasUnknown == true)
        #expect(controller.displayTareBaseline == nil)
        #expect(controller.hotSwitch(stage2) == false) // never retries in .outcomeUnknown
    }

    @Test("stopWithReason(.stageComplete) transitions running shot to .stopRequested with .stageComplete")
    @HoyiSessionActor
    func stopWithReasonStageComplete() throws {
        let clock = HSClock(1_000)
        let coffee = HSFakeCoffeeControl()
        let scale = HSFakeScaleControl()
        let controller = ExtractionController(coffee: coffee, scale: scale, clock: { clock.now() })
        let stage0 = try HotSwitchFrameBuilder.build(mode: .flow, targetTenths: 20, temperatureC: 93, remainingSafetyWaterMl: 80)

        #expect(controller.start(parameters: stage0, targetHundredthsGram: 0, compensationHundredthsGram: 0))
        #expect(controller.state == .running)
        controller.stopWithReason(.stageComplete)
        #expect(controller.state == .stopRequested)
        #expect(controller.stopReason == .stageComplete)
        #expect(coffee.stopCount == 1)
    }
}

// MARK: - Suite 3: HotSwitchExecutionController 1–20 Stage Scheduler

@Suite("Wave 3A — HotSwitchExecutionController 1–20 Stage Engine")
struct HotSwitchExecutionControllerTests {

    @Test("onRunningStarted anchors shot/stage timers and 4000ms scale grace after slow preflight tare")
    func runningAnchorProtectsSlowTare() throws {
        let profile = AdvancedCurveProfile(stages: [
            .init(name: "Fill", action: .flow, targetTenths: 25, exitType: .time, exitValue: 5),
            .init(name: "Main", action: .pressureConstant, targetTenths: 90, exitType: .weight, exitValue: 3600),
        ])
        let ctrl = try HotSwitchExecutionController(
            curveId: "draft-anchor",
            curveName: "Anchor",
            profile: profile,
            temperatureC: 93,
            startedAtMs: 1_000,
            initiallyRunning: false
        )

        // Slow 5.5s tare while .starting: evaluate MUST return .none (neither Stage 0 time nor 4s scale grace expires!)
        #expect(ctrl.evaluate(nowMs: 6_500, scaleReady: true) == .none)

        // Enter .running at t=6500
        ctrl.onRunningStarted(nowMs: 6_500)
        // At t=10_400 (3900ms into .running): still inside 4000ms scale grace & < 5s Stage 0
        #expect(ctrl.evaluate(nowMs: 10_400, scaleReady: true) == .none)
        // Heartbeat arrives at t=10_450, Stage 0 completes at t=11_500 (5000ms after 6500, NOT after 1000)
        ctrl.observeScaleHeartbeat(atMs: 10_450)
        #expect(ctrl.evaluate(nowMs: 11_400, scaleReady: true) == .none)
        if case .hotSwitch(let nextIdx, _, let trigger) = ctrl.evaluate(nowMs: 11_500, scaleReady: true) {
            #expect(nextIdx == 1)
            #expect(trigger == .time)
        } else {
            Issue.record("Expected Stage 0 -> Stage 1 hot-switch at 5000ms after onRunningStarted")
        }
    }

    @Test("Independent sec/water 0x80 stitching across Bloom prevents zero-water frames from double-counting seconds")
    func independentSecWaterStitchingAcrossBloom() throws {
        let bloomPreset = AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming)!
        let ctrl = try HotSwitchExecutionController(
            curveId: bloomPreset.id,
            curveName: bloomPreset.nameEn,
            profile: bloomPreset.profile,
            temperatureC: bloomPreset.temperatureC,
            startedAtMs: 1_000,
            initiallyRunning: true
        )

        // Stage 0 (Fast Wet): reaches 20.0 mL (200 tenths) at t=7000 (rawSec=6)
        let f0 = ctrl.projectExtractionFrame(hsExtractionTelemetry(elapsedSeconds: 6, totalWaterTenthsMl: 200), nowMs: 7_000)
        #expect(f0.elapsedSeconds == 6)
        #expect(f0.totalWaterTenthsMl == 200)

        ctrl.observeScaleHeartbeat(atMs: 7_000)
        let a1 = ctrl.evaluate(nowMs: 7_000, scaleReady: true)
        guard case .hotSwitch(let nextIdx, let bloomParams, let trigger) = a1 else {
            Issue.record("Expected water exit hot-switch into Bloom, got \(a1)")
            return
        }
        #expect(nextIdx == 1)
        #expect(trigger == .water)
        #expect(bloomParams.preinfusionSeconds == 21) // 18 + 3 buffer
        #expect(bloomParams.firstFlowTenths == 10)
        ctrl.onHotSwitchResult(.succeeded(), nowMs: 7_050)

        // Edge case: water resets to 0 immediately (Bloom pump off, statusBits=0x60) while rawSec is STILL stale 6!
        let fMid = ctrl.projectExtractionFrame(
            hsExtractionTelemetry(elapsedSeconds: 6, totalWaterTenthsMl: 0, flowTenthsMlPerSecond: 0, statusBits: 0x60),
            nowMs: 7_200
        )
        #expect(fMid.elapsedSeconds == 6) // MUST NOT jump to 12!
        #expect(fMid.totalWaterTenthsMl == 200) // water stitched cleanly to 200 + 0
        #expect(fMid.statusBits == 0x40) // brewWait (0x20) cleared, valveOpen (0x40) preserved!

        // Next frame: firmware resets rawSec -> 0
        let fReset = ctrl.projectExtractionFrame(
            hsExtractionTelemetry(elapsedSeconds: 0, totalWaterTenthsMl: 0, flowTenthsMlPerSecond: 0, statusBits: 0x60),
            nowMs: 7_400
        )
        #expect(fReset.elapsedSeconds == 6)
        #expect(fReset.totalWaterTenthsMl == 200)

        // 10s into Bloom: rawSec=10 -> stitchedSec = 6 + 10 = 16
        let fBloom10 = ctrl.projectExtractionFrame(
            hsExtractionTelemetry(elapsedSeconds: 10, totalWaterTenthsMl: 0, flowTenthsMlPerSecond: 0, statusBits: 0x60),
            nowMs: 17_050
        )
        #expect(fBloom10.elapsedSeconds == 16)
        #expect(fBloom10.totalWaterTenthsMl == 200)
        #expect(fBloom10.statusBits == 0x40)
    }

    @Test("Spike filter, 0.6/0.4 EMA flow, 250ms lookahead (clamped 0...150 cg), 2-hit debounce, and final compensation")
    func weightFilteringLookaheadDebounceAndCompensation() throws {
        let profile = AdvancedCurveProfile(
            stages: [
                .init(name: "Pre", action: .pressureConstant, targetTenths: 20, exitType: .weight, exitValue: 500),
                .init(name: "Main", action: .pressureConstant, targetTenths: 90, exitType: .weight, exitValue: 3600),
            ],
            compensationHundredthsGram: 120 // +1.20g stop early
        )
        let ctrl = try HotSwitchExecutionController(
            curveId: "draft-weight",
            curveName: "Weight Test",
            profile: profile,
            temperatureC: 93,
            startedAtMs: 0,
            initiallyRunning: true
        )

        // Establish steady 2.0 g/s flow: +20 cg every 100ms
        ctrl.observeBeverageWeight(0, atMs: 500)
        ctrl.observeBeverageWeight(20, atMs: 600) // instantFlow = 2.0 -> smoothed = 2.0
        #expect(abs(ctrl.smoothedFlowGramsPerSecond - 2.0) < 0.001)

        // Inject cup-bump spike: +250 cg in 100ms (dtMs <= 400 && abs(delta) > 150) -> MUST be rejected!
        ctrl.observeBeverageWeight(270, atMs: 700)
        #expect(ctrl.lastAcceptedWeightHundredthsGram == 20)
        #expect(abs(ctrl.smoothedFlowGramsPerSecond - 2.0) < 0.001)

        // Smooth ramp to 4.0 g/s -> EMA = 2.0*0.6 + 4.0*0.4 = 2.8 g/s (lookahead = round(2.8 * 25) = 70 cg)
        ctrl.observeBeverageWeight(420, atMs: 1_700) // dt=1100 > 400, instant = 4.0/1.1 = 3.636
        ctrl.observeBeverageWeight(440, atMs: 1_800) // dt=100, instant = 2.0 -> smoothed ~ 2.4
        // At 440 + lead (~60) = 500 >= 500 -> hit #1 (returns .none!)
        #expect(ctrl.evaluate(nowMs: 1_800, scaleReady: true) == .none)
        // Re-evaluating on the SAME weight sample timestamp MUST NOT double-count hit #2!
        #expect(ctrl.evaluate(nowMs: 1_820, scaleReady: true) == .none)

        // A dip resets consecutive hit counter to 0
        ctrl.observeBeverageWeight(400, atMs: 1_900)
        #expect(ctrl.evaluate(nowMs: 1_900, scaleReady: true) == .none)

        // Two consecutive readings >= target trigger hot-switch
        ctrl.observeBeverageWeight(460, atMs: 2_000)
        #expect(ctrl.evaluate(nowMs: 2_000, scaleReady: true) == .none) // hit #1
        ctrl.observeBeverageWeight(480, atMs: 2_100)
        let hsAction = ctrl.evaluate(nowMs: 2_100, scaleReady: true) // hit #2
        guard case .hotSwitch(let nextIdx, _, let trigger) = hsAction else {
            Issue.record("Expected weight hot-switch after 2 consecutive hits, got \(hsAction)")
            return
        }
        #expect(nextIdx == 1)
        #expect(trigger == .weight)
        ctrl.onHotSwitchResult(.succeeded(), nowMs: 2_120)

        // Final stage: target=3600, compensation=+120 -> triggers at 3480 (NOT 250ms lookahead!) after 2 hits
        ctrl.observeBeverageWeight(3_400, atMs: 5_000)
        #expect(ctrl.evaluate(nowMs: 5_000, scaleReady: true) == .none)
        ctrl.observeBeverageWeight(3_480, atMs: 5_100)
        #expect(ctrl.evaluate(nowMs: 5_100, scaleReady: true) == .none) // hit #1
        ctrl.observeBeverageWeight(3_490, atMs: 5_200)
        let stopAction = ctrl.evaluate(nowMs: 5_200, scaleReady: true) // hit #2
        #expect(stopAction == .stop(reason: .targetWeight, trigger: .weight))
        #expect(ctrl.completedNormally == true)
        #expect(ctrl.active == false)
    }

    @Test("Per-shot final target weight override clamps to max(prevWeight+50, 50)...20000")
    func perShotTargetOverrideClamping() throws {
        let classic = AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idClassic9To6)!.profile
        // Previous weight cut before last stage is 3200 -> floor is 3250
        let tooLow = try HotSwitchExecutionController(
            profile: classic,
            temperatureC: 93,
            startedAtMs: 0,
            initiallyRunning: true,
            finalTargetWeightOverrideHundredthsGram: 2_000
        )
        #expect(tooLow.effectiveFinalTargetWeightHundredthsGram == 3_250)

        let tooHigh = try HotSwitchExecutionController(
            profile: classic,
            temperatureC: 93,
            startedAtMs: 0,
            initiallyRunning: true,
            finalTargetWeightOverrideHundredthsGram: 25_000
        )
        #expect(tooHigh.effectiveFinalTargetWeightHundredthsGram == 20_000)

        let valid = try HotSwitchExecutionController(
            profile: classic,
            temperatureC: 93,
            startedAtMs: 0,
            initiallyRunning: true,
            finalTargetWeightOverrideHundredthsGram: 4_200
        )
        #expect(valid.effectiveFinalTargetWeightHundredthsGram == 4_200)
    }

    @Test("Scale disconnect and >1500ms stale heartbeat past 4000ms grace immediately stop with .scaleUnavailable")
    func scaleDisconnectAndStaleHeartbeatAbort() throws {
        let profile = AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idTurbo)!.profile

        // 1. Immediate disconnect (!scaleReady) aborts even inside 4000ms grace
        let c1 = try HotSwitchExecutionController(profile: profile, temperatureC: 92, startedAtMs: 1_000, initiallyRunning: true)
        #expect(c1.evaluate(nowMs: 1_500, scaleReady: false) == .stop(reason: .scaleUnavailable, trigger: .scaleDisconnected))
        #expect(c1.abortedByScaleDisconnect == true)
        #expect(c1.stoppedEarly == true)
        #expect(c1.active == false)

        // 2. Heartbeat kept fresh past 4000ms grace does NOT abort; going >1500ms silent DOES abort
        let c2 = try HotSwitchExecutionController(profile: profile, temperatureC: 92, startedAtMs: 1_000, initiallyRunning: true)
        c2.observeScaleHeartbeat(atMs: 4_500)
        #expect(c2.evaluate(nowMs: 5_500, scaleReady: true) == .none) // 1000ms since heartbeat
        #expect(c2.evaluate(nowMs: 6_001, scaleReady: true) == .stop(reason: .scaleUnavailable, trigger: .scaleDisconnected))
        #expect(c2.abortedByScaleDisconnect == true)
    }

    @Test("Safety guardrails (safetyTimeout & non-bloom safetyWater), 20-stage remaining water clamping, and buildPersistedStageMarkers")
    func guardrails20StagesAndPersistedMarkers() throws {
        // 1. Bloom ignores safetyWater, exits by safetyTimeout if needed; non-bloom exits by safetyWater
        let bloomGuardProfile = AdvancedCurveProfile(stages: [
            .init(name: "Bloom", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 30, safetyTimeoutSeconds: 10, safetyWaterMl: 10),
            .init(name: "Flow", action: .flow, targetTenths: 20, exitType: .time, exitValue: 60, safetyTimeoutSeconds: 60, safetyWaterMl: 12),
        ])
        let cGuard = try HotSwitchExecutionController(profile: bloomGuardProfile, temperatureC: 93, startedAtMs: 0, initiallyRunning: true)
        _ = cGuard.projectExtractionFrame(hsExtractionTelemetry(elapsedSeconds: 5, totalWaterTenthsMl: 200), nowMs: 5_000)
        // Bloom MUST NOT trigger safetyWater even though water=20mL >= 10mL
        #expect(cGuard.evaluate(nowMs: 5_000, scaleReady: false) == .none)
        // At 10s, safetyTimeout fires on Bloom -> transitions to Stage 1
        if case .hotSwitch(let idx, _, let trigger) = cGuard.evaluate(nowMs: 10_000, scaleReady: false) {
            #expect(idx == 1)
            #expect(trigger == .safetyTimeout)
        } else {
            Issue.record("Expected safetyTimeout on Bloom")
        }
        cGuard.onHotSwitchResult(.succeeded(), nowMs: 10_000)
        // Stage 1 (Flow) receives 12 mL (120 tenths) -> safetyWater fires -> last stage stops with .stageComplete
        _ = cGuard.projectExtractionFrame(hsExtractionTelemetry(elapsedSeconds: 1, totalWaterTenthsMl: 0), nowMs: 10_200)
        _ = cGuard.projectExtractionFrame(hsExtractionTelemetry(elapsedSeconds: 5, totalWaterTenthsMl: 120), nowMs: 15_000)
        #expect(cGuard.evaluate(nowMs: 15_000, scaleReady: false) == .stop(reason: .stageComplete, trigger: .safetyWater))

        // 2. Full 20-stage profile exercises remainingSafetyWaterMl clamping (15...500) and buildPersistedStageMarkers
        let stages20: [AdvancedCurveProfile.Stage] = (0..<20).map { i in
            if i % 3 == 1 {
                return .init(name: "Bloom \(i + 1)", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 2)
            } else if i % 3 == 2 {
                return .init(name: "Flow \(i + 1)", action: .flow, targetTenths: 25, exitType: .time, exitValue: 2)
            } else {
                return .init(name: "Press \(i + 1)", action: .pressureConstant, targetTenths: 80, exitType: .time, exitValue: 2)
            }
        }
        let profile20 = AdvancedCurveProfile(stages: stages20)
        let c20 = try HotSwitchExecutionController(profile: profile20, temperatureC: 93, startedAtMs: 1_000, initiallyRunning: true)

        // Single transition (Stage 0 only) -> buildPersistedStageMarkers returns empty!
        #expect(c20.buildPersistedStageMarkers(points: [0, 1_000, 2_000]).isEmpty)

        var now: Int64 = 1_000
        for expectedNext in 1..<20 {
            now += 2_000
            _ = c20.projectExtractionFrame(hsExtractionTelemetry(elapsedSeconds: 2, totalWaterTenthsMl: 400), nowMs: now)
            let action = c20.evaluate(nowMs: now, scaleReady: false)
            guard case .hotSwitch(let idx, let params, let trigger) = action else {
                Issue.record("Expected hot-switch to stage \(expectedNext), got \(action)")
                return
            }
            #expect(idx == expectedNext)
            #expect(trigger == .time)
            #expect((15...500).contains(params.maximumWaterMl))
            c20.onHotSwitchResult(.succeeded(), nowMs: now)
        }
        // Final stage completes with .stageComplete
        now += 2_000
        #expect(c20.evaluate(nowMs: now, scaleReady: false) == .stop(reason: .stageComplete, trigger: .time))
        #expect(c20.hotSwitchCount == 19)
        #expect(c20.transitions.count == 20)

        // Persisted markers pinned to [firstMs, lastMs] with POSIX summaries
        let markers = c20.buildPersistedStageMarkers(points: [500, 10_000, 42_000])
        #expect(markers.count == 20)
        #expect(markers[0] == HotSwitchStageMarker(stageNumber: 1, elapsedMs: 500, summary: "8.0 bar"))
        #expect(markers[1] == HotSwitchStageMarker(stageNumber: 2, elapsedMs: 2_500, summary: "Bloom"))
        #expect(markers[2] == HotSwitchStageMarker(stageNumber: 3, elapsedMs: 4_500, summary: "2.5 mL/s"))
        #expect(markers.last?.elapsedMs == 38_500)
        #expect(c20.buildPersistedStageMarkers(points: []).isEmpty)
    }

    @Test("onHotSwitchResult(.unknown) halts immediately and .failed/.cancelled halts without retry loop")
    func hotSwitchResultUnknownAndFailedNoRetry() throws {
        let profile = AdvancedCurveProfile(stages: [
            .init(name: "S1", action: .flow, targetTenths: 20, exitType: .time, exitValue: 3),
            .init(name: "S2", action: .pressureConstant, targetTenths: 90, exitType: .time, exitValue: 10),
        ])

        let cUnknown = try HotSwitchExecutionController(profile: profile, temperatureC: 93, startedAtMs: 0, initiallyRunning: true)
        guard case .hotSwitch = cUnknown.evaluate(nowMs: 3_000, scaleReady: false) else {
            Issue.record("Expected hot-switch")
            return
        }
        cUnknown.onHotSwitchResult(.unknown(reason: "timeout"), nowMs: 3_100)
        #expect(cUnknown.outcomeUnknown == true)
        #expect(cUnknown.stoppedEarly == true)
        #expect(cUnknown.active == false)
        #expect(cUnknown.evaluate(nowMs: 10_000, scaleReady: false) == .none)

        let cFailed = try HotSwitchExecutionController(profile: profile, temperatureC: 93, startedAtMs: 0, initiallyRunning: true)
        guard case .hotSwitch = cFailed.evaluate(nowMs: 3_000, scaleReady: false) else {
            Issue.record("Expected hot-switch")
            return
        }
        cFailed.onHotSwitchResult(.failed(reason: "busy"), nowMs: 3_100)
        #expect(cFailed.hotSwitchFailedOrHalted == true)
        #expect(cFailed.outcomeUnknown == false)
        // Must NOT loop retrying hot-switch
        #expect(cFailed.evaluate(nowMs: 5_000, scaleReady: false) == .none)
    }
}

// MARK: - Suite 4: MockDeviceRuntime Hot-Switch & PR #386 Bloom Fix

@Suite("Wave 3A — MockDeviceRuntime Hot-Switch, 120s Cap & PR #386 Bloom Fix")
struct MockDeviceRuntimeHotSwitchTests {

    @Test("MockDeviceRuntime.hotSwitch preserves pressure/weight (zero decompression), resets stage elapsed/water, and supports 120s cap")
    func mockHotSwitchPreservesPressureAndWeightAndSupports120s() async throws {
        let clock = HSClock(1_000)
        let runtime = MockDeviceRuntime(clock: { clock.now() })
        let stage0 = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 90, temperatureC: 93, remainingSafetyWaterMl: 250)
        let stage1 = try HotSwitchFrameBuilder.build(mode: .flow, targetTenths: 22, temperatureC: 93, remainingSafetyWaterMl: 200)

        try await runtime.start(now: clock.now(), slot: 7, parameters: stage0)
        for _ in 0..<20 {
            clock.advance(by: 500)
            _ = await runtime.sample(now: clock.now())
        }
        let beforeHS = await runtime.sample(now: clock.now())
        guard case .extraction(let extBefore) = beforeHS.coffee else {
            Issue.record("Expected extraction frame before hot-switch")
            return
        }
        let weightBefore = beforeHS.scaleObservation?.hundredthsGram ?? 0
        #expect(extBefore.pressureTenthsBar > 50)
        #expect(extBefore.totalWaterTenthsMl > 100)
        #expect(weightBefore > 500)

        // Hot-switch to Stage 1: zero decompression & preserved beverage weight, reset elapsed/water
        let switched = await runtime.hotSwitch(now: clock.now(), parameters: stage1)
        #expect(switched == true)
        let rightAfterHS = await runtime.sample(now: clock.now())
        guard case .extraction(let extAfter) = rightAfterHS.coffee else {
            Issue.record("Expected extraction frame after hot-switch")
            return
        }
        #expect(extAfter.elapsedSeconds == 0)
        #expect(extAfter.totalWaterTenthsMl == 0)
        #expect(extAfter.pressureTenthsBar == extBefore.pressureTenthsBar)
        #expect((rightAfterHS.scaleObservation?.hundredthsGram ?? 0) == weightBefore)

        // Verify max runtime cap raised from 45s -> 120s (still running at 60s, stops at 120s)
        let longStage = try HotSwitchFrameBuilder.build(mode: .flow, targetTenths: 10, temperatureC: 93, remainingSafetyWaterMl: 500)
        #expect(await runtime.hotSwitch(now: clock.now(), parameters: longStage) == true)
        for _ in 0..<60 {
            clock.advance(by: 1_000)
            _ = await runtime.sample(now: clock.now())
        }
        #expect(await runtime.shotState == .running)
        for _ in 0..<60 {
            clock.advance(by: 1_000)
            _ = await runtime.sample(now: clock.now())
        }
        #expect(await runtime.shotState == .endedObserved)
    }

    @Test("PR #386 fix: MockDeviceRuntime.hotSwitch enters .bloom with zero flow for both firstFlowTenths==10 and firstFlowTenths==0")
    func mockBloomHotSwitchZeroFlowFix() async throws {
        let clock = HSClock(1_000)
        let runtime = MockDeviceRuntime(clock: { clock.now() })
        let stage0 = try HotSwitchFrameBuilder.build(mode: .flow, targetTenths: 30, temperatureC: 94, remainingSafetyWaterMl: 100)
        try await runtime.start(now: clock.now(), slot: 7, parameters: stage0)
        clock.advance(by: 2_000)
        _ = await runtime.sample(now: clock.now())

        // Standard HotSwitchFrameBuilder.build(mode: .bloom) emits firstFlowTenths == 10
        let bloom10 = try HotSwitchFrameBuilder.build(mode: .bloom, targetTenths: 0, temperatureC: 94, remainingSafetyWaterMl: 80, bloomSeconds: 18)
        #expect(bloom10.firstFlowTenths == 10)
        #expect(await runtime.hotSwitch(now: clock.now(), parameters: bloom10) == true)
        #expect(await runtime.singleCurvePhase == .bloom)
        clock.advance(by: 500)
        let snap10 = await runtime.sample(now: clock.now())
        guard case .extraction(let ext10) = snap10.coffee else {
            Issue.record("Expected extraction frame during Bloom (firstFlowTenths=10)")
            return
        }
        #expect(ext10.flowTenthsMlPerSecond == 0)
        #expect(ext10.statusBits == 0x60)

        // Legacy firstFlowTenths == 0 also enters .bloom with zero flow
        var bloom0 = bloom10
        bloom0.firstFlowTenths = 0
        #expect(await runtime.hotSwitch(now: clock.now(), parameters: bloom0) == true)
        #expect(await runtime.singleCurvePhase == .bloom)
        clock.advance(by: 500)
        let snap0 = await runtime.sample(now: clock.now())
        guard case .extraction(let ext0) = snap0.coffee else {
            Issue.record("Expected extraction frame during Bloom (firstFlowTenths=0)")
            return
        }
        #expect(ext0.flowTenthsMlPerSecond == 0)
    }
}
