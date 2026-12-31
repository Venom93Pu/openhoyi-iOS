import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiBluetooth

private final class BrewCtrlClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowValue: Int64 = 10_000

    func now() -> Int64 { lock.withLock { nowValue } }
    func advance(by delta: Int64) { lock.withLock { nowValue += delta } }
}

private final class BrewCtrlBackend: BLECentralBackend, @unchecked Sendable {
    private let lock = NSLock()
    private weak var _delegate: (any BLECentralBackendDelegate)?

    var state: BLEAdapterState { .poweredOn }
    var delegate: (any BLECentralBackendDelegate)? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }

    func retrievePeripherals(withIdentifiers identifiers: [UUID]) -> [any BLEPeripheralBackend] { [] }
    func startScan(serviceUUIDs: [String]?) {}
    func stopScan() {}
    func connect(_ peripheral: any BLEPeripheralBackend) {}
    func disconnect(peripheralID: UUID) throws {}
    func cancelPeripheralConnection(_ peripheral: any BLEPeripheralBackend) {}
}

private final class BrewCtrlDriver: GattTransportDriver, @unchecked Sendable {
    struct RecordedOp: Sendable {
        let generation: UInt64
        let token: UInt64
        let kind: String
        let frame: ByteFrame?
    }

    private let lock = NSLock()
    let role: DeviceRole
    let events: CoreBluetoothGattEvents
    var ops: [RecordedOp] = []
    var autoAckWrite = true
    let services: [GattCharacteristicInfo]

    init(role: DeviceRole, events: CoreBluetoothGattEvents) {
        self.role = role
        self.events = events
        if role == .coffee {
            self.services = [
                GattCharacteristicInfo(endpoint: KnownGatt.coffeeNotify, write: false, writeWithoutResponse: false, notify: true, indicate: false),
                GattCharacteristicInfo(endpoint: KnownGatt.coffeeWrite, write: true, writeWithoutResponse: false, notify: false, indicate: false),
            ]
        } else {
            let binding = BookooScaleProtocolAdapter.binding!
            self.services = [
                GattCharacteristicInfo(endpoint: GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.notifyUUID), write: false, writeWithoutResponse: false, notify: true, indicate: false),
                GattCharacteristicInfo(endpoint: GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.writeUUID!), write: true, writeWithoutResponse: true, notify: false, indicate: false),
            ]
        }
    }

    func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "connect", frame: nil)) }
        events.onComplete(generation, token, .succeeded())
        return .accepted
    }

    func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "discover", frame: nil)) }
        events.onComplete(generation, token, .succeeded(characteristics: services))
        return .accepted
    }

    func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "mtu", frame: nil)) }
        events.onComplete(generation, token, .succeeded())
        return .accepted
    }

    func subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "subscribe", frame: nil)) }
        events.onComplete(generation, token, .succeeded())
        return .accepted
    }

    func write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool) throws -> GattDriverSubmission {
        let shouldAck: Bool = lock.withLock {
            ops.append(RecordedOp(generation: generation, token: token, kind: "write", frame: frame))
            return autoAckWrite
        }
        if shouldAck {
            events.onComplete(generation, token, .succeeded())
        }
        return .accepted
    }

    func disconnect(generation: UInt64) {}
    func close(generation: UInt64) throws {}

    func notifyCoffee(_ bytes: [UInt8], atMs: Int64) {
        let gen = lock.withLock { ops.last(where: { $0.kind == "connect" })?.generation ?? 1 }
        events.onNotification(gen, KnownGatt.coffeeNotify, bytes, atMs)
    }

    func notifyScale(_ bytes: [UInt8], atMs: Int64) {
        let gen = lock.withLock { ops.last(where: { $0.kind == "connect" })?.generation ?? 1 }
        let binding = BookooScaleProtocolAdapter.binding!
        let ep = GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.notifyUUID)
        events.onNotification(gen, ep, bytes, atMs)
    }

    func recordedWrites() -> [RecordedOp] {
        lock.withLock { ops.filter { $0.kind == "write" } }
    }
}

private final class BrewCtrlDriverBox: @unchecked Sendable {
    private let lock = NSLock()
    var coffee: BrewCtrlDriver?
    var scale: BrewCtrlDriver?
    func setCoffee(_ d: BrewCtrlDriver) { lock.withLock { coffee = d } }
    func setScale(_ d: BrewCtrlDriver) { lock.withLock { scale = d } }
}

private func bcWithXor(_ body: [UInt8]) -> [UInt8] {
    var out = body
    out.append(ByteFrame.xorChecksum(body))
    return out
}

private func bcSettingsFrame(
    fwMinorPatch: UInt8 = 0x16, // 1.1.6
    brewTempC: UInt8 = 93,
    flags: UInt8 = 0x3C
) -> [UInt8] {
    bcWithXor([
        0x83, 1, fwMinorPatch, flags,
        brewTempC, 0, 124, 60, 25,
        0, 25, 0,
    ])
}

private func bcBlankSleepPart(marker: UInt8) -> [UInt8] {
    var body: [UInt8] = [0x83, marker]
    if marker == 0x40 {
        body.append(0xFE)
        body.append(contentsOf: repeatElement(0xFF, count: 16))
    } else {
        body.append(contentsOf: repeatElement(0xFF, count: 12))
    }
    return bcWithXor(body)
}

private func bcIdleFrame(brewTempHundredths: UInt16 = 9300) -> [UInt8] {
    bcWithXor([
        0x40, 0x00,
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        0x30, 0x70,
        0, 10,
        0, // awake
        0, 0, 0,
        0, 0, // no alarms
        0, 25,
        0x03, 0x4B,
    ])
}

private func bcExtractionFrame(elapsedSeconds: UInt16, valveOpen: Bool = true) -> [UInt8] {
    [
        0x80, 0x00,
        8, // slot 7 reports phase 8
        UInt8((elapsedSeconds >> 8) & 0xFF), UInt8(elapsedSeconds & 0xFF),
        90,
        0, 40,
        0x24, 0x54,
        20,
        valveOpen ? 0x40 : 0x00,
        0,
    ]
}

private func bcBookooWeightFrame(grams: Double) -> [UInt8] {
    let hundredths = max(0, Int((grams * 100.0).rounded()))
    var bytes: [UInt8] = [
        0x03, 0x0B,
        0x00, 0x00, 0x00,
        0x01,
        0x2B,
        UInt8((hundredths >> 16) & 0xFF),
        UInt8((hundredths >> 8) & 0xFF),
        UInt8(hundredths & 0xFF),
        0x2B, 0x00, 0x00,
        80,
        0x00, 0xC8, 0x03, 0x01, 0x00,
    ]
    var xor: UInt8 = 0
    for b in bytes { xor ^= b }
    bytes.append(xor)
    return bytes
}

@Suite("M7 Brew Control — LiveRuntimeBridge Non-Blocking Drip Observer & FW 1.1.4 Preheat Cap")
struct LiveRuntimeBridgeBrewControlTests {
    private let coffeeID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let scaleID = UUID(uuidString: "66666666-7777-8888-9999-AAAAAAAAAAAA")!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-m7-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitUntil(
        maxTicks: Int = 60,
        _ bridge: LiveRuntimeBridge,
        predicate: @Sendable (LiveRuntimeSnapshot) -> Bool
    ) async -> LiveRuntimeSnapshot {
        var snap = await bridge.tick()
        for _ in 0..<maxTicks where !predicate(snap) {
            try? await Task.sleep(for: .milliseconds(5))
            snap = await bridge.tick()
        }
        return snap
    }

    private func connectBothReady(
        bridge: LiveRuntimeBridge,
        box: BrewCtrlDriverBox,
        clock: BrewCtrlClock,
        fwMinorPatch: UInt8 = 0x16,
        brewTempC: UInt8 = 95
    ) async throws {
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) >= 1 }
        clock.advance(by: 50)
        box.coffee?.notifyCoffee(bcSettingsFrame(fwMinorPatch: fwMinorPatch, brewTempC: brewTempC, flags: 0x3C), atMs: clock.now())
        box.coffee?.notifyCoffee(bcBlankSleepPart(marker: 0x40), atMs: clock.now())
        box.coffee?.notifyCoffee(bcBlankSleepPart(marker: 0x80), atMs: clock.now())
        box.coffee?.notifyCoffee(bcIdleFrame(brewTempHundredths: UInt16(brewTempC) * 100), atMs: clock.now())
        let coffeeSnap = await waitUntil(bridge) { $0.coffeeState == .ready }
        #expect(coffeeSnap.coffeeState == .ready)

        try await bridge.connectScale(address: scaleID.uuidString, protocolId: BookooScaleProtocolAdapter.id)
        _ = await waitUntil(bridge) { $0.scaleState == .initializing || $0.scaleState == .synchronizing || $0.scaleState == .ready }
        for _ in 0..<8 {
            clock.advance(by: 600)
            _ = await bridge.tick()
            try? await Task.sleep(for: .milliseconds(5))
        }
        box.scale?.notifyScale(bcBookooWeightFrame(grams: 12.0), atMs: clock.now())
        let scaleSnap = await waitUntil(bridge) { $0.scaleState == .ready }
        #expect(scaleSnap.scaleState == .ready)
    }

    @Test("LiveRuntimeBridge runs non-blocking read-only 3.5s drip observation after predictive stop without setting busy or unsettled flags")
    func liveBridgeNonBlockingPostStopDripObservation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = BrewCtrlClock()
        let box = BrewCtrlDriverBox()
        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: dir,
            traceStore: nil,
            allowedStartFrames: [],
            backend: BrewCtrlBackend(),
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = BrewCtrlDriver(role: .coffee, events: events)
                box.setCoffee(d)
                return d
            },
            scaleDriverFactory: { _, events in
                let d = BrewCtrlDriver(role: .scale, events: events)
                box.setScale(d)
                return d
            }
        )

        try await connectBothReady(bridge: bridge, box: box, clock: clock, fwMinorPatch: 0x16, brewTempC: 95)

        // Apply one-shot override onto a factory curve (temp 93->95C, target 36g)
        let factory = FactoryCurve(
            id: "factory-v3-001",
            category: "medium",
            name: "Classic 9 Bar",
            tips: "",
            iconPath: "",
            flowMl: 60,
            weightTenthsGram: 360,
            weightCompensationTenthsGram: 15,
            preinfusionSeconds: 3,
            temperatureC: 93,
            pressureLogic: false,
            variableFlowLogic: false,
            segmentCount: 2,
            targets: [30, 90, 0, 0],
            segmentFlowMl: [15, 45, 0, 0],
            firstDurationSeconds: 5
        )
        let baseProfile = try FactoryCurveAdapter.profile(factory, scaleConnected: true, slot: 7)
        let override = OneShotBrewOverride(curveId: factory.id, temperatureC: 95, yieldMode: .weightGrams(36.0))
        let applied = try #require(override.apply(to: baseProfile, scaleConnected: true))

        await bridge.authorizeCustomStart(
            curveId: factory.id,
            pressureParameters: CustomPressureStartPolicy.permits(applied.profile.parameters) ? [applied.profile.parameters] : [],
            curveParameters: CustomCurveStartPolicy.permits(applied.profile.parameters) ? [applied.profile.parameters] : []
        )

        // Refresh idle & scale freshness right before start
        clock.advance(by: 100)
        box.coffee?.notifyCoffee(bcIdleFrame(brewTempHundredths: 9500), atMs: clock.now())
        box.scale?.notifyScale(bcBookooWeightFrame(grams: 12.0), atMs: clock.now())
        _ = await bridge.tick()

        let startErr = await bridge.startExtraction(
            profile: applied.profile,
            predictiveStop: PredictiveStopConfiguration(enabled: true, effectiveLagMs: 1_000)
        )
        #expect(startErr == nil)

        // Wait until preflight tare write has completed so preflightTareWrittenAt is stamped.
        _ = await waitUntil(bridge) { $0.tareStatus == .waitingZero }

        // Preflight tare confirms near-zero -> triggers 0x02 machine start
        clock.advance(by: 100)
        box.coffee?.notifyCoffee(bcIdleFrame(brewTempHundredths: 9500), atMs: clock.now())
        box.scale?.notifyScale(bcBookooWeightFrame(grams: 0.0), atMs: clock.now())
        let runningSnap = await waitUntil(bridge) { $0.shotState == .running }
        #expect(runningSnap.shotState == .running)

        // Stream steady 2.0 g/s flow past 7s minimum brew time until predictive stop fires at ~34.0g
        var grams = 0.0
        var elapsedSec: UInt16 = 0
        var stopped = false
        for step in 1...100 {
            clock.advance(by: 200)
            let now = clock.now()
            if step % 5 == 0 {
                elapsedSec += 1
            }
            grams += 0.4 // 2.0 g/s
            box.coffee?.notifyCoffee(bcExtractionFrame(elapsedSeconds: elapsedSec, valveOpen: true), atMs: now)
            box.scale?.notifyScale(bcBookooWeightFrame(grams: grams), atMs: now)
            try? await Task.sleep(for: .milliseconds(2))
            let snap = await bridge.tick()
            if snap.shotState == .stopRequested {
                stopped = true
                #expect(snap.lastStopReason == .targetWeight)
                // Must trigger early around 34.0g (34.0 + 2.0 predicted = 36.0)
                #expect(grams >= 33.5 && grams <= 34.5)
                break
            }
        }
        #expect(stopped)

        // Machine transitions back to idle (>2800ms after last active valveOpen frame) -> .endedObserved
        clock.advance(by: 3_000)
        box.coffee?.notifyCoffee(bcIdleFrame(brewTempHundredths: 9500), atMs: clock.now())
        box.scale?.notifyScale(bcBookooWeightFrame(grams: 35.0), atMs: clock.now())
        let settledSnap = await waitUntil(bridge) { $0.shotState == .endedObserved }

        // CRITICAL INVARIANT: During the 3.5s drip observation window, machine MUST NOT be blocked!
        #expect(settledSnap.shotState == .endedObserved)
        #expect(settledSnap.machineWritePendingBusy == false)
        #expect(settledSnap.shotRecoveryUnknown == false)
        let sleepGate = await bridge.remoteSleepGateSnapshot()
        #expect(sleepGate.canAcceptRemoteSleep == true)
        #expect(settledSnap.completedPostStopDripObservation == nil)

        // Passive post-stop drip continues over 3.5s to settle at 36.6g (+2.6g drip over 34.0g trigger)
        let settledTargetGrams = 36.6
        clock.advance(by: 1_500)
        box.coffee?.notifyCoffee(bcIdleFrame(brewTempHundredths: 9500), atMs: clock.now())
        box.scale?.notifyScale(bcBookooWeightFrame(grams: 36.2), atMs: clock.now())
        try? await Task.sleep(for: .milliseconds(2))
        _ = await bridge.tick()

        clock.advance(by: 1_500)
        box.coffee?.notifyCoffee(bcIdleFrame(brewTempHundredths: 9500), atMs: clock.now())
        box.scale?.notifyScale(bcBookooWeightFrame(grams: settledTargetGrams), atMs: clock.now())
        try? await Task.sleep(for: .milliseconds(2))
        _ = await bridge.tick()

        clock.advance(by: 600)
        box.coffee?.notifyCoffee(bcIdleFrame(brewTempHundredths: 9500), atMs: clock.now())
        box.scale?.notifyScale(bcBookooWeightFrame(grams: settledTargetGrams), atMs: clock.now())
        let doneSnap = await waitUntil(bridge) { $0.completedPostStopDripSeq >= 1 }

        let observation = try #require(doneSnap.completedPostStopDripObservation)
        #expect(doneSnap.completedPostStopDripSeq == 1)
        #expect(observation.curveId == factory.id)
        #expect(observation.settledNetHundredthsGram == 3_660)
        #expect(observation.actualDripHundredthsGram == 3_660 - observation.netAtStopHundredthsGram)
        #expect(observation.overshootHundredthsGram == 60)
        #expect(observation.impliedLagMs >= 1_200 && observation.impliedLagMs <= 1_400)
        #expect(doneSnap.machineWritePendingBusy == false)

        try await bridge.shutdown()
    }

    @Test("LiveRuntimeBridge enforces firmware 1.1.4 Studio 0x11 preheat 96C ceiling")
    func liveBridgeEnforcesFw114PreheatCap() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = BrewCtrlClock()
        let box = BrewCtrlDriverBox()
        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: dir,
            traceStore: nil,
            allowedStartFrames: [],
            backend: BrewCtrlBackend(),
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = BrewCtrlDriver(role: .coffee, events: events)
                box.setCoffee(d)
                return d
            }
        )

        // Connect as firmware 1.1.4 (0x14) in Studio mode
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) >= 1 }
        clock.advance(by: 50)
        box.coffee?.notifyCoffee(bcSettingsFrame(fwMinorPatch: 0x14, brewTempC: 92, flags: 0x3C), atMs: clock.now())
        box.coffee?.notifyCoffee(bcBlankSleepPart(marker: 0x40), atMs: clock.now())
        box.coffee?.notifyCoffee(bcBlankSleepPart(marker: 0x80), atMs: clock.now())
        box.coffee?.notifyCoffee(bcIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.coffeeState == .ready }

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        let rejected = await bridge.startPreheat(targetC: 97, profileId: "factory-v3-001")
        #expect(rejected != nil)
        #expect(rejected?.contains("96") == true)
        #expect((box.coffee?.recordedWrites().count ?? 0) == writesBefore)

        let allowed = await bridge.startPreheat(targetC: 96, profileId: "factory-v3-001")
        #expect(allowed == nil)

        try await bridge.shutdown()
    }
}
