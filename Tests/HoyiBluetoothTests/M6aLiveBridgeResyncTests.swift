import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiBluetooth

private final class M6aBridgeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowValue: Int64 = 10_000

    func now() -> Int64 { lock.withLock { nowValue } }
    func set(_ value: Int64) { lock.withLock { nowValue = value } }
}

private final class M6aFakeCentralBackend: BLECentralBackend, @unchecked Sendable {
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

private final class M6aScriptedDriver: GattTransportDriver, @unchecked Sendable {
    struct RecordedOp: Sendable {
        let generation: UInt64
        let token: UInt64
        let kind: String
        let frame: ByteFrame?
    }

    private let lock = NSLock()
    let events: CoreBluetoothGattEvents
    var ops: [RecordedOp] = []
    var pendingWriteTokens: [(generation: UInt64, token: UInt64)] = []
    let services: [GattCharacteristicInfo]

    init(events: CoreBluetoothGattEvents) {
        self.events = events
        self.services = [
            GattCharacteristicInfo(
                endpoint: KnownGatt.coffeeNotify,
                write: false,
                writeWithoutResponse: false,
                notify: true,
                indicate: false
            ),
            GattCharacteristicInfo(
                endpoint: KnownGatt.coffeeWrite,
                write: true,
                writeWithoutResponse: false,
                notify: false,
                indicate: false
            ),
        ]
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
        lock.withLock {
            ops.append(RecordedOp(generation: generation, token: token, kind: "write", frame: frame))
            pendingWriteTokens.append((generation, token))
        }
        return .accepted
    }

    func completeNextWrite(_ result: GattOperationResult) {
        let next: (UInt64, UInt64)? = lock.withLock {
            guard !pendingWriteTokens.isEmpty else { return nil }
            return pendingWriteTokens.removeFirst()
        }
        if let next {
            events.onComplete(next.0, next.1, result)
        }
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

private final class M6aDriverBox: @unchecked Sendable {
    private let lock = NSLock()
    var coffee: M6aScriptedDriver?
    func setCoffee(_ driver: M6aScriptedDriver) { lock.withLock { coffee = driver } }
}

private func m6aBridgeMustHex(_ hex: String) -> [UInt8] {
    guard let frame = ByteFrame(hex: hex) else {
        fatalError("Invalid hex vector: \(hex)")
    }
    return frame.bytes
}

@Suite("M6a LiveRuntimeBridge Resync, TraceStore & Downlink-Unresponsive Protection")
struct M6aLiveBridgeResyncTests {

    private let coffeeID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-222222222222")!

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

    @Test("LiveRuntimeBridge records resync diagnostic in TraceStore, propagates downlinkUnresponsive, blocks control/sleep, and streams live extraction")
    func liveBridgeResyncTraceAndControlBlockWithStreamingTelemetry() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-m6a-bridge-\(UUID().uuidString)", isDirectory: true)
        let recoveryDir = rootDir.appendingPathComponent("recovery", isDirectory: true)
        let traceDir = rootDir.appendingPathComponent("traces", isDirectory: true)
        try FileManager.default.createDirectory(at: recoveryDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: traceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let clock = M6aBridgeClock()
        let traceStore = TraceStore(directory: traceDir, nowMs: { clock.now() })
        let box = M6aDriverBox()
        let backend = M6aFakeCentralBackend()

        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: recoveryDir,
            traceStore: traceStore,
            allowedStartFrames: [],
            backend: backend,
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = M6aScriptedDriver(events: events)
                box.setCoffee(d)
                return d
            }
        )

        // Connect and complete auth write -> SYNCHRONIZING at t = 10_000
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) >= 1 }
        box.coffee?.completeNextWrite(.succeeded())
        let syncSnap = await waitUntil(bridge) { $0.coffeeState == .synchronizing }
        #expect(syncSnap.coffeeState == .synchronizing)
        let writesAfterAuth = box.coffee?.recordedWrites().count ?? 0

        // 10_200: prefixed extraction frame (elapsed = 31) triggers resync diagnostic
        clock.set(10_200)
        box.coffee?.notify(bytes: m6aBridgeMustHex("005c800808001f3d0382242915415c"), atMs: 10_200)
        var resyncLogged = false
        for _ in 0..<40 {
            _ = await bridge.tick()
            await traceStore.flush()
            let export = try await traceStore.exportSnapshot()
            let text = export.segments.compactMap { String(data: $0.data, encoding: .utf8) }.joined(separator: "\n")
            if text.contains("coffee frame boundary resynchronized") {
                resyncLogged = true
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(resyncLogged)
        let snapAfterFirst = await bridge.tick()
        #expect(snapAfterFirst.coffeeState == .synchronizing)
        #expect(snapAfterFirst.downlinkUnresponsive == false)

        // 10_400: second extraction frame (elapsed = 32) stays SYNCHRONIZING inside 1,500ms grace
        clock.set(10_400)
        box.coffee?.notify(bytes: m6aBridgeMustHex("80080800203d0387242815415c"), atMs: 10_400)
        try? await Task.sleep(for: .milliseconds(20))
        let snapAfterSecond = await bridge.tick()
        #expect(snapAfterSecond.coffeeState == .synchronizing)
        #expect(snapAfterSecond.downlinkUnresponsive == false)

        // 11_750: third extraction frame (elapsed = 33) -> promotes to READY with downlinkUnresponsive == true
        clock.set(11_750)
        box.coffee?.notify(bytes: m6aBridgeMustHex("80080800213a039c242415415c"), atMs: 11_750)
        let uplinkReadySnap = await waitUntil(bridge) { snap in
            guard snap.coffeeState == .ready, case .extraction(let ext) = snap.coffeeFrame else {
                return false
            }
            return ext.elapsedSeconds == 33
        }
        #expect(uplinkReadySnap.coffeeState == .ready)
        #expect(uplinkReadySnap.downlinkUnresponsive == true)

        if case .extraction(let ext33) = uplinkReadySnap.coffeeFrame {
            #expect(ext33.elapsedSeconds == 33)
        } else {
            Issue.record("Expected replayed extraction frame on LiveRuntimeSnapshot, got \(String(describing: uplinkReadySnap.coffeeFrame))")
        }

        // Verify remote sleep & control writes are blocked while downlinkUnresponsive == true
        #expect(await bridge.canAcceptRemoteSleepCommand() == false)
        #expect(await bridge.remoteSleepGateSnapshot().downlinkUnresponsive == true)
        #expect(await bridge.enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false) != nil)
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) != nil)
        #expect(await bridge.queueBoilerTemperatureTarget(boiler: .brew, targetC: 94) != nil)
        #expect((box.coffee?.recordedWrites().count ?? 0) == writesAfterAuth)

        // 11_950: subsequent 0x80 extraction frame (elapsed = 34) continues streaming live telemetry
        clock.set(11_950)
        box.coffee?.notify(bytes: m6aBridgeMustHex("80080800223a03a0242415415c"), atMs: 11_950)
        let streamSnap = await waitUntil(bridge) {
            if case .extraction(let ext) = $0.coffeeFrame { return ext.elapsedSeconds == 34 }
            return false
        }
        if case .extraction(let ext34) = streamSnap.coffeeFrame {
            #expect(ext34.elapsedSeconds == 34)
        } else {
            Issue.record("Expected streamed extraction frame (elapsed=34)")
        }
        let buffered = await bridge.drainExtractionSamples(afterSeq: 0)
        #expect(buffered.map(\.frame.elapsedSeconds).contains(33))
        #expect(buffered.map(\.frame.elapsedSeconds).contains(34))

        // 12_500: late 0x83 restores downlinkUnresponsive == false and populates settings
        clock.set(12_500)
        box.coffee?.notify(bytes: m6aBridgeMustHex("8301133d5d0a7d000001db005c"), atMs: 12_500)
        let recoveredSnap = await waitUntil(bridge) { !$0.downlinkUnresponsive && $0.settings != nil }
        #expect(recoveredSnap.downlinkUnresponsive == false)
        #expect(recoveredSnap.settings?.firmwareInteger == 0x113)
        #expect(recoveredSnap.settings?.brewTemperatureC == 93)

        // Flush TraceStore and confirm both diagnostics were persisted
        await traceStore.flush()
        let traceExport = try await traceStore.exportSnapshot()
        let combinedTrace = traceExport.segments
            .compactMap { String(data: $0.data, encoding: .utf8) }
            .joined(separator: "\n")
        #expect(combinedTrace.contains("coffee frame boundary resynchronized"))
        #expect(combinedTrace.contains("coffee.downlink_unresponsive.uplink_preserved"))

        try await bridge.shutdown()
        await traceStore.close()
    }
}
