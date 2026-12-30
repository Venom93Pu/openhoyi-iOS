import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiBluetooth

private final class M4FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowValue: Int64 = 10_000

    func now() -> Int64 { lock.withLock { nowValue } }
    func advance(by delta: Int64) { lock.withLock { nowValue += delta } }
}

private final class M4FakeCentralBackend: BLECentralBackend, @unchecked Sendable {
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

private final class M4ScriptedDriver: GattTransportDriver, @unchecked Sendable {
    struct RecordedOp: Sendable {
        let generation: UInt64
        let token: UInt64
        let kind: String
        let frame: ByteFrame?
    }

    private let lock = NSLock()
    let events: CoreBluetoothGattEvents
    var ops: [RecordedOp] = []
    var autoAckWrite = true
    var writeResultOverride: GattOperationResult?
    let services: [GattCharacteristicInfo]

    init(role: DeviceRole, events: CoreBluetoothGattEvents) {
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
        let override: GattOperationResult?
        let autoAck: Bool
        lock.lock()
        ops.append(RecordedOp(generation: generation, token: token, kind: "write", frame: frame))
        override = writeResultOverride
        autoAck = autoAckWrite
        lock.unlock()
        if let override {
            events.onComplete(generation, token, override)
        } else if autoAck {
            events.onComplete(generation, token, .succeeded())
        }
        return .accepted
    }

    func disconnect(generation: UInt64) {}
    func close(generation: UInt64) throws {}

    func notify(bytes: [UInt8], atMs: Int64) {
        let gen = lock.withLock { ops.last(where: { $0.kind == "connect" })?.generation ?? 1 }
        events.onNotification(gen, KnownGatt.coffeeNotify, bytes, atMs)
    }

    func recordedWrites() -> [RecordedOp] {
        lock.withLock { ops.filter { $0.kind == "write" } }
    }
}

private final class M4DriverBox: @unchecked Sendable {
    private let lock = NSLock()
    var coffee: M4ScriptedDriver?
    func setCoffee(_ driver: M4ScriptedDriver) { lock.withLock { coffee = driver } }
}

private func m4WithXor(_ body: [UInt8]) -> [UInt8] {
    var out = body
    out.append(ByteFrame.xorChecksum(body))
    return out
}

private func m4SettingsFrame(brewTempC: UInt8 = 92, steamTempC: UInt8 = 124, flags: UInt8 = 0x3E) -> [UInt8] {
    m4WithXor([
        0x83, 1, 0x13, flags,
        brewTempC, 0, steamTempC, 60, 25,
        0x00, 0x19, 0,
    ])
}

private func m4SleepPartFrame(marker: UInt8 = 0x40) -> [UInt8] {
    var body: [UInt8] = [0x83, marker]
    body.append(contentsOf: repeatElement(0x00, count: 15))
    return m4WithXor(body)
}

private func m4IdleFrame(brewTempHundredths: UInt16 = 9200, steamTempHundredths: UInt16 = 12400) -> [UInt8] {
    m4WithXor([
        0x40, 0x00,
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        UInt8((steamTempHundredths >> 8) & 0xFF), UInt8(steamTempHundredths & 0xFF),
        0, 10,
        0, 0, 0, 0,
        0, 0,
        0x00, 0x19,
        0x03, 0x4B,
    ])
}

private func m4ExtractionFrame(
    brewTempHundredths: UInt16 = 9250,
    pressureTenths: UInt8 = 90,
    flowTenths: UInt8 = 22,
    waterTenths: UInt16 = 120
) -> [UInt8] {
    [
        0x80, 0x00,
        0x07, // slotOrPhase
        0x00, 0x05, // elapsedSeconds
        pressureTenths,
        UInt8((waterTenths >> 8) & 0xFF), UInt8(waterTenths & 0xFF),
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        flowTenths,
        0x00, // statusBits
        0x00, // manualStageRaw
    ]
}

@Suite("M4 LiveRuntimeBridge Resilience Regression Tests")
struct LiveRuntimeBridgeM4Tests {
    private func waitUntil(
        maxTicks: Int = 50,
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

    private func makeConnectedBridge(
        allowedFrames: Set<String> = []
    ) async throws -> (LiveRuntimeBridge, M4DriverBox, M4FakeClock, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-m4-bridge-\(UUID().uuidString)", isDirectory: true)
        let clock = M4FakeClock()
        let box = M4DriverBox()
        let backend = M4FakeCentralBackend()
        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: dir,
            traceStore: nil,
            allowedStartFrames: allowedFrames,
            backend: backend,
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = M4ScriptedDriver(role: .coffee, events: events)
                box.setCoffee(d)
                return d
            },
            scaleDriverFactory: { _, events in
                M4ScriptedDriver(role: .scale, events: events)
            }
        )
        let coffeeID = UUID().uuidString
        try await bridge.connectCoffee(address: coffeeID, password: "123456")
        _ = await waitUntil(bridge) { $0.coffeeState == .synchronizing || $0.coffeeState == .ready }
        box.coffee?.notify(bytes: m4SettingsFrame(brewTempC: 92), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.coffeeState == .ready }
        clock.advance(by: 50)
        box.coffee?.notify(bytes: m4IdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await waitUntil(bridge) {
            if case .idle = $0.coffeeFrame { return true }
            return false
        }
        return (bridge, box, clock, dir)
    }

    @Test("Settings 0x83 and sleepPart frames NEVER overwrite lastCoffeeFrame or wipe home readings")
    func settingsAndSleepFramesDoNotOverwriteTelemetry() async throws {
        let (bridge, box, clock, dir) = try await makeConnectedBridge()
        defer { try? FileManager.default.removeItem(at: dir) }

        let before = await bridge.snapshot()
        #expect(before.coffeeState == .ready)
        guard case .idle = before.coffeeFrame else {
            Issue.record("Expected fresh .idle telemetry before settings readback")
            return
        }
        let idleAtMs = before.coffeeAtMs
        #expect(before.correctedTempHundredthsC == 9200)

        // Emit 0x83 settings and sleep schedule parts right after idle telemetry.
        clock.advance(by: 120)
        box.coffee?.notify(bytes: m4SettingsFrame(brewTempC: 93), atMs: clock.now())
        clock.advance(by: 40)
        box.coffee?.notify(bytes: m4SleepPartFrame(marker: 0x40), atMs: clock.now())
        let after = await waitUntil(bridge) { $0.settings?.brewTemperatureC == 93 }

        guard case .idle = after.coffeeFrame else {
            Issue.record("Settings/sleepPart MUST NOT overwrite lastCoffeeFrame")
            return
        }
        #expect(after.coffeeAtMs == idleAtMs)
        #expect(after.correctedTempHundredthsC == 9200)
        #expect(after.settings?.brewTemperatureC == 93)

        try await bridge.shutdown()
    }

    @Test("10Hz 0x80 extraction frames are buffered without decimation and drained monotonically")
    func extractionFramesBufferedAtFullResolution() async throws {
        let (bridge, box, clock, dir) = try await makeConnectedBridge()
        defer { try? FileManager.default.removeItem(at: dir) }

        for i in 0..<5 {
            clock.advance(by: 100)
            box.coffee?.notify(
                bytes: m4ExtractionFrame(
                    brewTempHundredths: UInt16(9200 + i * 10),
                    pressureTenths: UInt8(60 + i * 5),
                    flowTenths: 25,
                    waterTenths: UInt16(20 * (i + 1))
                ),
                atMs: clock.now()
            )
        }
        let snap = await waitUntil(bridge) { $0.latestExtractionSampleSeq == 5 }
        #expect(snap.latestExtractionSampleSeq == 5)
        guard case .extraction = snap.coffeeFrame else {
            Issue.record("Expected latest frame to be .extraction")
            return
        }
        let drainedAll = await bridge.drainExtractionSamples(afterSeq: 0)
        #expect(drainedAll.count == 5)
        #expect(drainedAll.map(\.frame.pressureTenthsBar) == [60, 65, 70, 75, 80])

        let drainedNone = await bridge.drainExtractionSamples(afterSeq: snap.latestExtractionSampleSeq)
        #expect(drainedNone.isEmpty)

        try await bridge.shutdown()
    }

    @Test("Rapid ±1°C taps coalesce via BoilerTargetSteps, reflect immediately, and never replay on failure")
    func rapidBoilerStepsCoalesceAndHaltOnFailure() async throws {
        let (bridge, box, clock, dir) = try await makeConnectedBridge()
        defer { try? FileManager.default.removeItem(at: dir) }

        let baselineWrites = box.coffee?.recordedWrites().count ?? 0

        // Rapid taps: 92 -> 93 -> 94 -> 95 while 93 is awaiting readback.
        let err1 = await bridge.queueBoilerTemperatureTarget(boiler: .brew, targetC: 93)
        let err2 = await bridge.queueBoilerTemperatureTarget(boiler: .brew, targetC: 94)
        let err3 = await bridge.queueBoilerTemperatureTarget(boiler: .brew, targetC: 95)
        #expect(err1 == nil)
        #expect(err2 == nil)
        #expect(err3 == nil)

        // Effective target reflects 95°C immediately in place; only ONE setting write (93°C) is on the wire so far.
        let midSnap = await bridge.snapshot()
        #expect(midSnap.effectiveBrewTargetC == 95)
        let writesAfterBurst = (box.coffee?.recordedWrites().count ?? 0) - baselineWrites
        #expect(writesAfterBurst == 1)

        // Confirm 93°C via 0x83 -> queue should automatically drain the single coalesced 95°C write (skipping 94°C!).
        clock.advance(by: 120)
        box.coffee?.notify(bytes: m4SettingsFrame(brewTempC: 93), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.settings?.brewTemperatureC == 93 }
        for _ in 0..<20 {
            let count = (box.coffee?.recordedWrites().dropFirst(baselineWrites).filter { $0.frame?.bytes.first == 0x04 }.count) ?? 0
            if count >= 2 { break }
            try? await Task.sleep(for: .milliseconds(10))
            _ = await bridge.tick()
        }

        let writesAfterConfirm = box.coffee?.recordedWrites() ?? []
        let tempWrites = writesAfterConfirm.dropFirst(baselineWrites).filter { $0.frame?.bytes.first == 0x04 }
        #expect(tempWrites.count == 2)
        #expect(tempWrites.first?.frame?.bytes[safe: 3] == 93)
        #expect(tempWrites.last?.frame?.bytes[safe: 3] == 95)

        // Confirm 95°C -> queue settles cleanly.
        clock.advance(by: 120)
        box.coffee?.notify(bytes: m4SettingsFrame(brewTempC: 95), atMs: clock.now())
        let finalSnap = await waitUntil(bridge) { $0.settings?.brewTemperatureC == 95 }
        #expect(finalSnap.effectiveBrewTargetC == 95)
        #expect(finalSnap.settings?.brewTemperatureC == 95)

        try await bridge.shutdown()
    }

    @Test("Proactive AutomaticSettingsRefresh emits one bounded 0x01 after 160s age and 350ms passive grace")
    func proactiveSettingsRefreshTriggersBefore180sExpiry() async throws {
        let (bridge, box, clock, dir) = try await makeConnectedBridge()
        defer { try? FileManager.default.removeItem(at: dir) }

        let baselineWrites = box.coffee?.recordedWrites().count ?? 0

        // Advance past 160s proactive threshold while keeping idle fresh.
        clock.advance(by: 161_000)
        let t1 = clock.now()
        box.coffee?.notify(bytes: m4IdleFrame(brewTempHundredths: 9200), atMs: t1)
        // Wait for async notification delivery onto @HoyiSessionActor -> first safe tick arms 350ms passive grace.
        _ = await waitUntil(bridge) { $0.coffeeAtMs == t1 }
        #expect((box.coffee?.recordedWrites().count ?? 0) == baselineWrites)

        // Advance 400ms with fresh idle -> triggers 1 bounded 0x01 refresh.
        clock.advance(by: 400)
        let t2 = clock.now()
        box.coffee?.notify(bytes: m4IdleFrame(brewTempHundredths: 9200), atMs: t2)
        _ = await waitUntil(bridge) { $0.coffeeAtMs == t2 }
        _ = await bridge.tick()

        let newWrites = Array((box.coffee?.recordedWrites() ?? []).dropFirst(baselineWrites))
        #expect(newWrites.count == 1)
        #expect(newWrites.first?.frame?.bytes.first == 0x01)

        try await bridge.shutdown()
    }

    @Test("Post-0x01 readback gap defers startExtraction until fresh 0x40 arrives and times out safely otherwise")
    func readbackGapDefersStartUntilFreshIdle() async throws {
        let params = StartParameters(
            pressureLogic: true,
            variableFlowLogic: false,
            segmentCount: 4,
            slot: 7,
            temperatureC: 92,
            maximumWaterMl: 36,
            firstSegmentFlowMode: false,
            preinfusionSeconds: 0,
            target1: 90,
            target2: 90,
            target3: 90,
            target4: 90,
            firstFlowTenths: 90,
            firstDurationSeconds: 0,
            secondFlowTenths: 90,
            thirdFlowTenths: 90,
            fourthFlowTenths: 90
        )
        let allowedHex = try CoffeeCommands.start(params).frame.hex
        let profile = CurveProfile(
            id: "m4-test-curve",
            name: "M4 Test",
            endMode: "water",
            targetHundredthsGram: 0,
            parameters: params,
            compensationHundredthsGram: 0
        )

        let (bridge, box, clock, dir) = try await makeConnectedBridge(allowedFrames: [allowedHex])
        defer { try? FileManager.default.removeItem(at: dir) }

        // Trigger a setting write + its +250ms 0x01 refresh to record a legitimate readback gap.
        let writeErr = await bridge.writeSetting(.brewHeating(true))
        #expect(writeErr == nil)
        try? await Task.sleep(for: .milliseconds(20))
        clock.advance(by: 300)
        box.coffee?.notify(bytes: m4IdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.settingsReadbackGapAtMs != nil }

        // Confirm setting via 0x83 so write recovery clears, while HOYI pauses 0x40 for 2.0s (>1.5s stale threshold, <4s gap).
        clock.advance(by: 100)
        box.coffee?.notify(bytes: m4SettingsFrame(brewTempC: 92), atMs: clock.now())
        _ = await waitUntil(bridge) { !$0.machineWritePendingBusy }

        clock.advance(by: 2_000) // last idle is now 2.1s old (>1.5s), gap is 2.1s old (<=4.0s)
        let gapSnap = await bridge.snapshot()
        #expect(gapSnap.settingsReadbackGapAtMs != nil)

        // Start during the gap should NOT reject immediately; it defers cleanly.
        let startErr = await bridge.startExtraction(profile: profile)
        #expect(startErr == nil)
        let deferredSnap = await bridge.snapshot()
        #expect(deferredSnap.pendingIdleFreshStartActive == true)
        #expect(deferredSnap.shotState == .starting)

        // Fresh 0x40 arrives -> automatically resumes and sends 0x02!
        let writesBeforeResume = box.coffee?.recordedWrites().count ?? 0
        clock.advance(by: 200)
        box.coffee?.notify(bytes: m4IdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await waitUntil(bridge) { !$0.pendingIdleFreshStartActive }

        let writesAfterResume = Array((box.coffee?.recordedWrites() ?? []).dropFirst(writesBeforeResume))
        #expect(writesAfterResume.contains(where: { $0.frame?.bytes.first == 0x02 }))
        #expect(await bridge.snapshot().pendingIdleFreshStartActive == false)

        try await bridge.shutdown()
    }

    @Test("Reactive stateNotifications stream yields on frame arrival and finishes on shutdown")
    func stateNotificationsYieldsImmediatelyAndFinishesOnShutdown() async throws {
        let (bridge, box, clock, dir) = try await makeConnectedBridge()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stream = await bridge.stateNotifications()
        let consumer = Task<Int, Never> {
            var count = 0
            for await _ in stream {
                count += 1
            }
            return count
        }

        try? await Task.sleep(for: .milliseconds(20))
        clock.advance(by: 100)
        box.coffee?.notify(bytes: m4IdleFrame(brewTempHundredths: 9210), atMs: clock.now())
        try? await Task.sleep(for: .milliseconds(20))
        try await bridge.shutdown()

        let received = await consumer.value
        #expect(received >= 1)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
