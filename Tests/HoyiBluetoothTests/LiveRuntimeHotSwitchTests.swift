import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiBluetooth

// MARK: - Local Bridge Test Harness

private final class LhsClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowValue: Int64 = 10_000

    func now() -> Int64 { lock.withLock { nowValue } }
    func advance(by delta: Int64) { lock.withLock { nowValue += delta } }
}

private final class LhsBackend: BLECentralBackend, @unchecked Sendable {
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

private final class LhsDriver: GattTransportDriver, @unchecked Sendable {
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
    var nextWriteResultOverride: GattOperationResult?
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

    func setNextWriteResult(_ result: GattOperationResult?) {
        lock.withLock { nextWriteResultOverride = result }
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
        let result: GattOperationResult = lock.withLock {
            ops.append(RecordedOp(generation: generation, token: token, kind: "write", frame: frame))
            if let override = nextWriteResultOverride {
                nextWriteResultOverride = nil
                return override
            }
            return .succeeded()
        }
        events.onComplete(generation, token, result)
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

private final class LhsDriverBox: @unchecked Sendable {
    private let lock = NSLock()
    var coffee: LhsDriver?
    var scale: LhsDriver?
    func setCoffee(_ d: LhsDriver) { lock.withLock { coffee = d } }
    func setScale(_ d: LhsDriver) { lock.withLock { scale = d } }
}

private func lhsWithXor(_ body: [UInt8]) -> [UInt8] {
    var out = body
    out.append(ByteFrame.xorChecksum(body))
    return out
}

private func lhsSettingsFrame(fwMinorPatch: UInt8 = 0x16, brewTempC: UInt8 = 93, flags: UInt8 = 0x3C) -> [UInt8] {
    lhsWithXor([0x83, 1, fwMinorPatch, flags, brewTempC, 0, 124, 60, 25, 0, 25, 0])
}

private func lhsBlankSleepPart(marker: UInt8) -> [UInt8] {
    var body: [UInt8] = [0x83, marker]
    if marker == 0x40 {
        body.append(0xFE)
        body.append(contentsOf: repeatElement(0xFF, count: 16))
    } else {
        body.append(contentsOf: repeatElement(0xFF, count: 12))
    }
    return lhsWithXor(body)
}

private func lhsIdleFrame(brewTempHundredths: UInt16 = 9300) -> [UInt8] {
    lhsWithXor([
        0x40, 0x00,
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        0x30, 0x70, 0, 10, 0, 0, 0, 0, 0, 0, 0, 25, 0x03, 0x4B,
    ])
}

private func lhsExtractionFrame(
    elapsedSeconds: UInt16,
    totalWaterTenths: UInt16 = 40,
    pressureTenths: UInt8 = 90,
    flowTenths: UInt8 = 20,
    statusBits: UInt8 = 0x40
) -> [UInt8] {
    [
        0x80, 0x08, 8,
        UInt8((elapsedSeconds >> 8) & 0xFF), UInt8(elapsedSeconds & 0xFF),
        pressureTenths,
        UInt8((totalWaterTenths >> 8) & 0xFF), UInt8(totalWaterTenths & 0xFF),
        0x24, 0x54,
        flowTenths,
        statusBits,
        0,
    ]
}

private func lhsBookooWeightFrame(grams: Double) -> [UInt8] {
    let hundredths = max(0, Int((grams * 100.0).rounded()))
    var bytes: [UInt8] = [
        0x03, 0x0B, 0x00, 0x00, 0x00, 0x01, 0x2B,
        UInt8((hundredths >> 16) & 0xFF),
        UInt8((hundredths >> 8) & 0xFF),
        UInt8(hundredths & 0xFF),
        0x2B, 0x00, 0x00, 80, 0x00, 0xC8, 0x03, 0x01, 0x00,
    ]
    var xor: UInt8 = 0
    for b in bytes { xor ^= b }
    bytes.append(xor)
    return bytes
}

@Suite("Wave 3A — LiveRuntimeBridge Hot-Switch Advanced Curve Integration")
struct LiveRuntimeHotSwitchTests {
    private let coffeeID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let scaleID = UUID(uuidString: "66666666-7777-8888-9999-AAAAAAAAAAAA")!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-v010-hs-\(UUID().uuidString)", isDirectory: true)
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

    private func makeBridge(clock: LhsClock, box: LhsDriverBox) async throws -> (LiveRuntimeBridge, URL) {
        let dir = try makeTempDir()
        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: dir,
            traceStore: nil,
            allowedStartFrames: [],
            backend: LhsBackend(),
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = LhsDriver(role: .coffee, events: events)
                box.setCoffee(d)
                return d
            },
            scaleDriverFactory: { _, events in
                let d = LhsDriver(role: .scale, events: events)
                box.setScale(d)
                return d
            }
        )
        return (bridge, dir)
    }

    private func connectCoffee(
        bridge: LiveRuntimeBridge,
        box: LhsDriverBox,
        clock: LhsClock,
        brewTempC: UInt8 = 93
    ) async throws {
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) >= 1 }
        clock.advance(by: 50)
        box.coffee?.notifyCoffee(lhsSettingsFrame(brewTempC: brewTempC), atMs: clock.now())
        box.coffee?.notifyCoffee(lhsBlankSleepPart(marker: 0x40), atMs: clock.now())
        box.coffee?.notifyCoffee(lhsBlankSleepPart(marker: 0x80), atMs: clock.now())
        box.coffee?.notifyCoffee(lhsIdleFrame(brewTempHundredths: UInt16(brewTempC) * 100), atMs: clock.now())
        let snap = await waitUntil(bridge) { $0.coffeeState == .ready && $0.coffeeFrame != nil }
        #expect(snap.coffeeState == .ready)
        #expect(snap.coffeeFrame != nil)
    }

    private func connectScale(
        bridge: LiveRuntimeBridge,
        box: LhsDriverBox,
        clock: LhsClock,
        brewTempC: UInt8 = 93,
        initialGrams: Double = 12.5
    ) async throws {
        try await bridge.connectScale(address: scaleID.uuidString, protocolId: BookooScaleProtocolAdapter.id)
        _ = await waitUntil(bridge) { $0.scaleState == .initializing || $0.scaleState == .synchronizing || $0.scaleState == .ready }
        for _ in 0..<8 {
            clock.advance(by: 600)
            _ = await bridge.tick()
            try? await Task.sleep(for: .milliseconds(5))
        }
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: initialGrams), atMs: clock.now())
        box.coffee?.notifyCoffee(lhsIdleFrame(brewTempHundredths: UInt16(brewTempC) * 100), atMs: clock.now())
        let snap = await waitUntil(bridge) { $0.scaleState == .ready && $0.scaleObservation != nil && $0.coffeeAtMs == clock.now() }
        #expect(snap.scaleState == .ready)
        #expect(snap.scaleObservation != nil)
    }

    private func settle(_ bridge: LiveRuntimeBridge) async -> LiveRuntimeSnapshot {
        try? await Task.sleep(for: .milliseconds(10))
        return await bridge.tick()
    }

    @Test("Unscaled start block rejects scale-requiring adv-preset-* without scale, while allowing pure time/water Schema 4 curves")
    func unscaledStartGuardAndTimeOnlySuccess() async throws {
        let clock = LhsClock()
        let box = LhsDriverBox()
        let (bridge, dir) = try await makeBridge(clock: clock, box: box)
        defer { try? FileManager.default.removeItem(at: dir) }

        try await connectCoffee(bridge: bridge, box: box, clock: clock, brewTempC: 93)

        // 1. Scale-requiring preset MUST be blocked when scale is disconnected
        let classicDoc = try AdvancedCurveCatalog.toDocument(
            AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idClassic9To6)!
        )
        let err = await bridge.startAdvancedExtraction(document: classicDoc)
        #expect(err != nil)
        #expect(box.coffee?.recordedWrites().count == 1) // only auth

        // 2. Pure time/water Schema 4 curve (requiresScale == false) starts cleanly without a scale!
        let timeProfile = AdvancedCurveProfile(stages: [
            .init(name: "Fill", action: .flow, targetTenths: 25, exitType: .time, exitValue: 3),
            .init(name: "Main", action: .pressureConstant, targetTenths: 90, exitType: .time, exitValue: 4),
        ])
        let timeDoc = CustomCurveDocument(
            id: "draft-11111111-1111-4111-8111-111111111111",
            name: "No Scale Time Curve",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: timeProfile.legacySummaryStages(),
            totalWaterLimitMl: timeProfile.totalSafetyWaterBudgetMl,
            advancedProfile: timeProfile
        )
        let startErr = await bridge.startAdvancedExtraction(document: timeDoc)
        #expect(startErr == nil)
        var snap = await waitUntil(bridge) { $0.shotState == .running }
        #expect(snap.shotState == .running)
        #expect(snap.hotSwitchStatus?.currentStageNumber == 1)
        #expect(snap.machineWritePendingBusy == false)

        // Advance 3s -> automatic hot-switch to Stage 2
        clock.advance(by: 3_000)
        snap = await waitUntil(bridge) { $0.hotSwitchStatus?.currentStageNumber == 2 }
        #expect(snap.hotSwitchStatus?.currentStageNumber == 2)
        #expect(snap.hotSwitchStatus?.hotSwitchCount == 1)
        #expect(snap.machineWritePendingBusy == false)

        // Advance 4s -> Stage 2 completes with StopReason.stageComplete
        clock.advance(by: 4_000)
        snap = await waitUntil(bridge) { $0.shotState == .stopRequested }
        #expect(snap.shotState == .stopRequested)
        #expect(snap.lastStopReason == .stageComplete)

        // Verify zero 0x08 lever EEPROM frames were ever emitted
        let writes = box.coffee?.recordedWrites() ?? []
        #expect(writes.allSatisfy { $0.frame?.bytes.first != 0x08 })
        try await bridge.shutdown()
    }

    @Test("Full scale-based multi-stage advanced run avoids single-stage TARGET_WEIGHT race, stitches 0x80, runs PostStopDripObserver, and produces persisted markers")
    func fullScaleBasedHotSwitchAndPostStopDrip() async throws {
        let clock = LhsClock()
        let box = LhsDriverBox()
        let (bridge, dir) = try await makeBridge(clock: clock, box: box)
        defer { try? FileManager.default.removeItem(at: dir) }

        try await connectCoffee(bridge: bridge, box: box, clock: clock, brewTempC: 93)
        try await connectScale(bridge: bridge, box: box, clock: clock, brewTempC: 93, initialGrams: 12.5)

        let profile = AdvancedCurveProfile(stages: [
            .init(name: "Pre", action: .pressureConstant, targetTenths: 20, exitType: .weight, exitValue: 200),
            .init(name: "Bloom", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 4),
            .init(name: "Finish", action: .flow, targetTenths: 20, exitType: .weight, exitValue: 3600),
        ])
        let doc = CustomCurveDocument(
            id: "draft-22222222-2222-4222-8222-222222222222",
            name: "3-Stage Scale Test",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: profile.legacySummaryStages(),
            totalWaterLimitMl: profile.totalSafetyWaterBudgetMl,
            advancedProfile: profile
        )

        // Start with per-shot final target weight override = 40.00g (4000 cg)
        let startErr = await bridge.startAdvancedExtraction(
            document: doc,
            finalTargetWeightOverrideHundredthsGram: 4_000
        )
        #expect(startErr == nil)
        // Preflight tare is active (.starting)
        var snap = await waitUntil(bridge) { $0.shotState == .starting }
        #expect(snap.shotState == .starting)
        #expect(snap.hotSwitchStatus?.runningStarted == false)
        #expect(snap.hotSwitchStatus?.effectiveFinalTargetWeightHundredthsGram == 4_000)

        // Confirm scale tare zero -> enters .running & anchors HotSwitchExecutionController
        clock.advance(by: 150)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 0.0), atMs: clock.now())
        snap = await waitUntil(bridge) { $0.shotState == .running && $0.hotSwitchStatus?.runningStarted == true }
        #expect(snap.shotState == .running)
        #expect(snap.hotSwitchStatus?.runningStarted == true)
        #expect(snap.hotSwitchStatus?.currentStageNumber == 1)
        #expect(snap.machineWritePendingBusy == false)

        // Stage 1 telemetry + 2 consecutive readings >= 2.00g after 800ms -> hot-switch to Stage 2 (Bloom)
        clock.advance(by: 900)
        box.coffee?.notifyCoffee(lhsExtractionFrame(elapsedSeconds: 1, totalWaterTenths: 30, pressureTenths: 20), atMs: clock.now())
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 2.10), atMs: clock.now())
        _ = await settle(bridge)
        clock.advance(by: 100)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 2.20), atMs: clock.now())
        snap = await waitUntil(bridge) { $0.hotSwitchStatus?.currentStageNumber == 2 }
        #expect(snap.hotSwitchStatus?.currentStageNumber == 2)
        #expect(snap.hotSwitchStatus?.hotSwitchCount == 1)
        #expect(snap.machineWritePendingBusy == false)

        // Bloom frame with statusBits=0x60 and reset sec=0 -> projected frame keeps valveOpen (0x40) & monotonic elapsedSeconds
        clock.advance(by: 500)
        box.coffee?.notifyCoffee(lhsExtractionFrame(elapsedSeconds: 0, totalWaterTenths: 0, pressureTenths: 10, flowTenths: 0, statusBits: 0x60), atMs: clock.now())
        snap = await settle(bridge)
        if case .extraction(let ext) = snap.coffeeFrame {
            #expect(ext.elapsedSeconds >= 1)
            #expect(ext.totalWaterTenthsMl >= 30)
            #expect(ext.statusBits == 0x40)
        } else {
            Issue.record("Expected projected extraction frame during Bloom")
        }

        // Advance past 4s Bloom with 10Hz scale heartbeats -> hot-switch to Stage 3 (Finish)
        for _ in 0..<4 {
            clock.advance(by: 1_000)
            box.scale?.notifyScale(lhsBookooWeightFrame(grams: 2.20), atMs: clock.now())
            _ = await settle(bridge)
        }
        snap = await waitUntil(bridge) { $0.hotSwitchStatus?.currentStageNumber == 3 }
        #expect(snap.hotSwitchStatus?.currentStageNumber == 3)
        #expect(snap.hotSwitchStatus?.hotSwitchCount == 2)

        // Feed 36.50g (above recipe's original 36.00g, BELOW override 40.00g) -> MUST KEEP RUNNING!
        // Also proves single-stage ExtractionPolicy did NOT race to stop!
        clock.advance(by: 1_000)
        box.coffee?.notifyCoffee(lhsExtractionFrame(elapsedSeconds: 2, totalWaterTenths: 80, flowTenths: 20), atMs: clock.now())
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 36.50), atMs: clock.now())
        _ = await settle(bridge)
        clock.advance(by: 100)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 36.80), atMs: clock.now())
        snap = await settle(bridge)
        #expect(snap.shotState == .running)

        // Two consecutive readings >= 40.00g override -> stops with .targetWeight
        clock.advance(by: 500)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 40.00), atMs: clock.now())
        _ = await settle(bridge)
        clock.advance(by: 100)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 40.10), atMs: clock.now())
        snap = await waitUntil(bridge) { $0.shotState == .stopRequested }
        #expect(snap.shotState == .stopRequested)
        #expect(snap.lastStopReason == .targetWeight)

        // Machine goes idle -> ends shot, starts non-blocking PostStopDripObserver, preserves stage markers
        clock.advance(by: 3_000)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 40.80), atMs: clock.now())
        box.coffee?.notifyCoffee(lhsIdleFrame(), atMs: clock.now())
        snap = await waitUntil(bridge) { $0.shotState == .endedObserved }
        #expect(snap.shotState == .endedObserved)
        #expect(snap.isPostStopDripObserving == true)
        #expect(snap.machineWritePendingBusy == false)
        #expect(snap.hotSwitchStatus == nil) // cleared from active status after completion
        let sleepGate = await bridge.remoteSleepGateSnapshot()
        #expect(sleepGate.canAcceptRemoteSleep == true)

        // Complete 3.5s read-only drip observation without blocking or polluting AdaptiveStopLagStore
        clock.advance(by: 1_500)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 41.20), atMs: clock.now())
        _ = await settle(bridge)
        clock.advance(by: 2_100)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 41.20), atMs: clock.now())
        let dripDoneSnap = await waitUntil(bridge) { $0.completedPostStopDripSeq >= 1 }
        #expect(dripDoneSnap.isPostStopDripObserving == false)
        #expect(dripDoneSnap.completedPostStopDripResolution?.settledWeight?.settledNetHundredthsGram == 4_120)
        #expect(dripDoneSnap.completedPostStopDripObservation == nil) // settledWeightOnly never pollutes lag learning!

        // Stage markers remain retrievable for sidecar persistence
        let markers = await bridge.buildActiveHotSwitchStageMarkers(points: [0, 2_000, 10_000])
        #expect(markers.count == 3)
        if markers.count == 3 {
            #expect(markers[0].summary == "2.0 bar")
            #expect(markers[1].summary == "Bloom")
            #expect(markers[2].summary == "2.0 mL/s")
        }

        try await bridge.shutdown()
    }

    @Test("Mid-shot scale disconnect aborts advanced shot with .scaleUnavailable and sets abortedByScaleDisconnect")
    func midShotScaleDisconnectAborts() async throws {
        let clock = LhsClock()
        let box = LhsDriverBox()
        let (bridge, dir) = try await makeBridge(clock: clock, box: box)
        defer { try? FileManager.default.removeItem(at: dir) }

        try await connectCoffee(bridge: bridge, box: box, clock: clock, brewTempC: 92)
        try await connectScale(bridge: bridge, box: box, clock: clock, brewTempC: 92, initialGrams: 10.0)

        let turboDoc = try AdvancedCurveCatalog.toDocument(
            AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idTurbo)!
        )
        #expect(await bridge.startAdvancedExtraction(document: turboDoc) == nil)
        _ = await waitUntil(bridge) { $0.shotState == .starting }
        clock.advance(by: 150)
        box.scale?.notifyScale(lhsBookooWeightFrame(grams: 0.0), atMs: clock.now())
        var snap = await waitUntil(bridge) { $0.shotState == .running && $0.hotSwitchStatus?.runningStarted == true }
        #expect(snap.shotState == .running)

        // Advance past 4000ms initial grace without scale heartbeat -> stale abort triggers .scaleUnavailable!
        clock.advance(by: 4_500)
        snap = await waitUntil(bridge) { $0.shotState == .stopRequested }
        #expect(snap.shotState == .stopRequested)
        #expect(snap.lastStopReason == .scaleUnavailable)
        #expect(snap.hotSwitchStatus?.abortedByScaleDisconnect == true)

        try await bridge.shutdown()
    }

    @Test("Hot-switch .unknown enters .outcomeUnknown with shotRecoveryUnknown=true, zero retry, and requires recovery acknowledgement")
    func hotSwitchUnknownRecoveryIsolation() async throws {
        let clock = LhsClock()
        let box = LhsDriverBox()
        let (bridge, dir) = try await makeBridge(clock: clock, box: box)
        defer { try? FileManager.default.removeItem(at: dir) }

        try await connectCoffee(bridge: bridge, box: box, clock: clock, brewTempC: 93)

        let timeProfile = AdvancedCurveProfile(stages: [
            .init(name: "S1", action: .flow, targetTenths: 20, exitType: .time, exitValue: 2),
            .init(name: "S2", action: .pressureConstant, targetTenths: 90, exitType: .time, exitValue: 10),
        ])
        let doc = CustomCurveDocument(
            id: "draft-33333333-3333-4333-8333-333333333333",
            name: "Unknown HotSwitch",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: timeProfile.legacySummaryStages(),
            totalWaterLimitMl: timeProfile.totalSafetyWaterBudgetMl,
            advancedProfile: timeProfile
        )
        #expect(await bridge.startAdvancedExtraction(document: doc) == nil)
        var snap = await waitUntil(bridge) { $0.shotState == .running }
        #expect(snap.shotState == .running)
        let writesBeforeHS = box.coffee?.recordedWrites().count ?? 0

        // Inject .unknown for next coffee write (Stage 2 hot-switch)
        box.coffee?.setNextWriteResult(.unknown(reason: "gatt write status 133"))
        clock.advance(by: 2_000)
        snap = await waitUntil(bridge) { $0.shotState == .outcomeUnknown }
        #expect(snap.shotState == .outcomeUnknown)
        #expect(snap.shotRecoveryUnknown == true)
        #expect(snap.hotSwitchStatus?.outcomeUnknown == true)
        #expect(box.coffee?.recordedWrites().count == writesBeforeHS + 1)

        // Advance clock -> zero retries; new start blocked until manual acknowledgement
        clock.advance(by: 5_000)
        _ = await settle(bridge)
        #expect(box.coffee?.recordedWrites().count == writesBeforeHS + 1)
        let blockedErr = await bridge.startAdvancedExtraction(document: doc)
        #expect(blockedErr != nil)

        // Fresh idle + manual acknowledge clears unknown recovery cleanly
        box.coffee?.notifyCoffee(lhsIdleFrame(), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.coffeeAtMs == clock.now() }
        let ackErr = await bridge.acknowledgeUnknownOutcome()
        #expect(ackErr == nil)
        snap = await bridge.tick()
        #expect(snap.shotRecoveryUnknown == false)
        #expect(snap.hotSwitchStatus == nil)

        try await bridge.shutdown()
    }

    @Test("0x08 lever write hard guard rejects all adv-preset-* and Schema 4 documents")
    func leverWriteGuardRejectsAdvancedCurves() throws {
        for spec in AdvancedCurveCatalog.templates {
            let doc = try AdvancedCurveCatalog.toDocument(spec)
            #expect(LiveRuntimeBridge.permitsLeverRecipeWrite(curveId: spec.id, document: doc) == false)
            #expect(LiveRuntimeBridge.permitsLeverRecipeWrite(curveId: spec.id, document: nil) == false)
        }
        let userAdvProfile = AdvancedCurveProfile(stages: [
            .init(name: "S1", action: .pressureConstant, targetTenths: 90, exitType: .time, exitValue: 20),
        ])
        let userAdvDoc = CustomCurveDocument(
            id: "draft-44444444-4444-4444-8444-444444444444",
            name: "User Advanced",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: userAdvProfile.legacySummaryStages(),
            totalWaterLimitMl: userAdvProfile.totalSafetyWaterBudgetMl,
            advancedProfile: userAdvProfile
        )
        #expect(LiveRuntimeBridge.permitsLeverRecipeWrite(curveId: userAdvDoc.id, document: userAdvDoc) == false)

        // Traditional factory & schema-1 drafts remain permitted
        #expect(LiveRuntimeBridge.permitsLeverRecipeWrite(curveId: "factory-v3-001", document: nil) == true)
        let traditional = CustomCurveDocument(
            id: "draft-55555555-5555-4555-8555-555555555555",
            name: "Traditional",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [CustomCurveDocument.Stage(target: 90, waterTenthsMl: 900)]
        )
        #expect(LiveRuntimeBridge.permitsLeverRecipeWrite(curveId: traditional.id, document: traditional) == true)
    }
}
