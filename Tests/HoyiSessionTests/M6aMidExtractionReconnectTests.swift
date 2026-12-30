import Foundation
import Testing
@testable import HoyiProtocol
@testable import HoyiSession

private final class M6aSessionClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowMs: Int64

    init(_ startMs: Int64 = 10_000) {
        self.nowMs = startMs
    }

    func now() -> Int64 { lock.withLock { nowMs } }
    func set(_ value: Int64) { lock.withLock { nowMs = value } }
}

private enum M6aDriverCall: Equatable, Sendable {
    case connect(generation: UInt64, token: UInt64, address: String)
    case discover(generation: UInt64, token: UInt64)
    case requestMtu(generation: UInt64, token: UInt64, mtu: Int)
    case subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool)
    case write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool)
    case disconnect(generation: UInt64)
    case close(generation: UInt64)
}

private final class M6aFakeGattDriver: GattTransportDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [M6aDriverCall] = []

    func snapshotCalls() -> [M6aDriverCall] {
        lock.withLock { calls }
    }

    func writeCount() -> Int {
        lock.withLock {
            calls.reduce(0) { count, call in
                if case .write = call { return count + 1 }
                return count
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

private final class M6aLockedList<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ value: T) { lock.withLock { items.append(value) } }
    func snapshot() -> [T] { lock.withLock { items } }
}

private func m6aMustHex(_ hex: String) -> [UInt8] {
    guard let frame = ByteFrame(hex: hex) else {
        fatalError("Invalid hex vector: \(hex)")
    }
    return frame.bytes
}

private func m6aWithXor(_ body: [UInt8]) -> [UInt8] {
    var out = body
    out.append(ByteFrame.xorChecksum(body))
    return out
}

private func m6aCoffeeCharacteristics() -> [GattCharacteristicInfo] {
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

@Suite("M6a Upstream #381: Mid-Extraction Reconnect Uplink Preservation")
struct M6aMidExtractionReconnectTests {

    private let coffeeAddress = "11111111-2222-3333-4444-555555555555"

    private func advanceToSynchronizing(
        session: DeviceSession,
        driver: M6aFakeGattDriver,
        clock: M6aSessionClock,
        preserveUplinkOnSyncTimeout: Bool = false
    ) async throws -> UInt64 {
        let auth = CoffeeAuthentication(
            time: WallClockDateTime(year: 2026, month: 12, day: 31, hour: 9, minute: 0, second: 0),
            password: "123456"
        )
        try await session.connect(
            address: coffeeAddress,
            authentication: auth,
            preserveUplinkOnSyncTimeout: preserveUplinkOnSyncTimeout
        )
        let gen = await session.generation

        guard case let .connect(_, connectToken, _) = try #require(driver.snapshotCalls().last) else {
            throw NSError(domain: "M6aTest", code: 1)
        }
        await session.onComplete(generation: gen, token: connectToken, result: .succeeded())

        guard case let .discover(_, discoverToken) = try #require(driver.snapshotCalls().last) else {
            throw NSError(domain: "M6aTest", code: 2)
        }
        await session.onComplete(generation: gen, token: discoverToken, result: .succeeded(characteristics: m6aCoffeeCharacteristics()))

        guard case let .subscribe(_, subscribeToken, _, _) = try #require(driver.snapshotCalls().last) else {
            throw NSError(domain: "M6aTest", code: 3)
        }
        await session.onComplete(generation: gen, token: subscribeToken, result: .succeeded())

        guard case let .write(_, authToken, _, _, _) = try #require(driver.snapshotCalls().last) else {
            throw NSError(domain: "M6aTest", code: 4)
        }
        await session.onComplete(generation: gen, token: authToken, result: .succeeded())
        #expect(await session.state == .synchronizing)
        #expect(clock.now() == 10_000)
        return gen
    }

    @Test("Exact replay of g=28: resynced 0x80 + grace period enters uplink-preserved READY, blocks writes, late 0x83 restores downlink")
    func exactReplayG28MidExtractionReconnect() async throws {
        let clock = M6aSessionClock(10_000)
        let driver = M6aFakeGattDriver()
        let diagnostics = M6aLockedList<String>()
        let frames = M6aLockedList<(HoyiMessage, Int64)>()

        let session = try DeviceSession(
            role: .coffee,
            driver: driver,
            clock: { clock.now() },
            coffeeFrame: { msg, at in frames.append((msg, at)) },
            diagnostic: { msg in diagnostics.append(msg) }
        )

        #expect(await DeviceSession.extractionSyncUplinkGraceMs == 1_500)
        #expect(await DeviceSession.extractionSyncMinFrames == 2)

        let gen = try await advanceToSynchronizing(
            session: session,
            driver: driver,
            clock: clock,
            preserveUplinkOnSyncTimeout: false
        )

        // 10_200: prefixed extraction frame (elapsed = 31) resynchronizes, stays SYNCHRONIZING
        clock.set(10_200)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("005c800808001f3d0382242915415c"),
            capturedAtMs: 10_200
        )
        #expect(diagnostics.snapshot().contains("coffee frame boundary resynchronized"))
        #expect(await session.state == .synchronizing)
        #expect(await session.downlinkUnresponsive == false)
        #expect(frames.snapshot().isEmpty)

        // 10_400: second extraction frame (elapsed = 32) + tick -> still inside 1,500ms grace window
        clock.set(10_400)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("80080800203d0387242815415c"),
            capturedAtMs: 10_400
        )
        await session.tick()
        #expect(await session.state == .synchronizing)
        #expect(await session.downlinkUnresponsive == false)
        #expect(frames.snapshot().isEmpty)

        // 11_750: third extraction frame (elapsed = 33) + tick -> grace elapsed (11_750 >= 10_200 + 1_500)
        clock.set(11_750)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("80080800213a039c242415415c"),
            capturedAtMs: 11_750
        )
        await session.tick()

        #expect(await session.state == .ready)
        #expect(await session.downlinkUnresponsive == true)
        #expect(diagnostics.snapshot().contains("coffee.downlink_unresponsive.uplink_preserved"))

        let replayed = try #require(frames.snapshot().last)
        #expect(replayed.1 == 11_750)
        guard case .extraction(let ext33) = replayed.0 else {
            Issue.record("Expected replayed extraction telemetry, got \(replayed.0)")
            return
        }
        #expect(ext33.elapsedSeconds == 33)

        // Control writes MUST be blocked while downlinkUnresponsive == true (zero extra BLE writes)
        let writesBeforeBlockedControl = driver.writeCount()
        let writeResults = M6aLockedList<GattOperationResult>()
        await session.writeSetting(.brewTemperature(celsius: 94)) { writeResults.append($0) }
        await session.enterSleep { writeResults.append($0) }
        #expect(await session.canProbeDownlink == false)
        #expect(driver.writeCount() == writesBeforeBlockedControl)
        #expect(writeResults.snapshot().count == 2)
        for result in writeResults.snapshot() {
            #expect(!result.isSuccess)
        }

        // 11_950: live extraction frame (elapsed = 34) streams straight through
        clock.set(11_950)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("80080800223a03a0242415415c"),
            capturedAtMs: 11_950
        )
        let latestStream = try #require(frames.snapshot().last)
        #expect(latestStream.1 == 11_950)
        guard case .extraction(let ext34) = latestStream.0 else {
            Issue.record("Expected streamed extraction frame, got \(latestStream.0)")
            return
        }
        #expect(ext34.elapsedSeconds == 34)

        // 12_500: late valid 0x83 (FW 1.1.3) automatically clears downlinkUnresponsive
        clock.set(12_500)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("8301133d5d0a7d000001db005c"),
            capturedAtMs: 12_500
        )
        #expect(await session.downlinkUnresponsive == false)
        #expect(await session.state == .ready)
        #expect(await session.lastSettings?.firmwareInteger == 0x113)
        if case .settings(let settings) = frames.snapshot().last?.0 {
            #expect(settings.brewTemperatureC == 93)
        } else {
            Issue.record("Expected late 0x83 settings frame delivered to coffeeFrame callback")
        }
    }

    @Test("Exact replay of g=19: zero notifications during SYNCHRONIZING stay synchronizing at 19_999 and fail at 20_000")
    func exactReplayG19ZeroNotificationsTimeout() async throws {
        let clock = M6aSessionClock(10_000)
        let driver = M6aFakeGattDriver()
        let diagnostics = M6aLockedList<String>()

        let session = try DeviceSession(
            role: .coffee,
            driver: driver,
            clock: { clock.now() },
            diagnostic: { msg in diagnostics.append(msg) }
        )

        _ = try await advanceToSynchronizing(
            session: session,
            driver: driver,
            clock: clock,
            preserveUplinkOnSyncTimeout: false
        )

        clock.set(19_999)
        await session.tick()
        #expect(await session.state == .synchronizing)
        #expect(await session.downlinkUnresponsive == false)
        #expect(await session.lastFailure == nil)

        clock.set(20_000)
        await session.tick()
        #expect(await session.state == .failed)
        #expect(await session.lastFailure == .protocolTimeout)
        #expect(diagnostics.snapshot().contains(await DeviceSession.protocolTimeoutReason))
        #expect(diagnostics.snapshot().contains("protocol initialization timeout"))
    }

    @Test("Single stray extraction frame does not satisfy extractionSyncMinFrames and still fails at 10s deadline")
    func singleExtractionFrameDoesNotPromoteEarly() async throws {
        let clock = M6aSessionClock(10_000)
        let driver = M6aFakeGattDriver()
        let diagnostics = M6aLockedList<String>()

        let session = try DeviceSession(
            role: .coffee,
            driver: driver,
            clock: { clock.now() },
            diagnostic: { msg in diagnostics.append(msg) }
        )

        let gen = try await advanceToSynchronizing(
            session: session,
            driver: driver,
            clock: clock,
            preserveUplinkOnSyncTimeout: false
        )

        // Only 1 extraction frame arrives
        clock.set(10_200)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("005c800808001f3d0382242915415c"),
            capturedAtMs: 10_200
        )

        // Past 1,500ms grace window, but extractionFrames == 1 < 2
        clock.set(12_000)
        await session.tick()
        #expect(await session.state == .synchronizing)
        #expect(await session.downlinkUnresponsive == false)

        // Still fails at 20_000 stageDeadline
        clock.set(20_000)
        await session.tick()
        #expect(await session.state == .failed)
        #expect(await session.lastFailure == .protocolTimeout)
        #expect(diagnostics.snapshot().contains(await DeviceSession.protocolTimeoutReason))
    }

    @Test("Late unsupported firmware 0x83 after uplink-preserved ready still enforces FW 1.1.3-1.1.6 whitelist")
    func lateUnsupportedFirmwareEnforcesWhitelist() async throws {
        let clock = M6aSessionClock(10_000)
        let driver = M6aFakeGattDriver()

        let session = try DeviceSession(
            role: .coffee,
            driver: driver,
            clock: { clock.now() }
        )

        let gen = try await advanceToSynchronizing(
            session: session,
            driver: driver,
            clock: clock,
            preserveUplinkOnSyncTimeout: false
        )

        clock.set(10_200)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("005c800808001f3d0382242915415c"),
            capturedAtMs: 10_200
        )
        clock.set(10_400)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("80080800203d0387242815415c"),
            capturedAtMs: 10_400
        )
        clock.set(11_750)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: m6aMustHex("80080800213a039c242415415c"),
            capturedAtMs: 11_750
        )
        await session.tick()
        #expect(await session.state == .ready)
        #expect(await session.downlinkUnresponsive == true)

        // Late 0x83 reports unsupported FW 1.1.7 -> MUST drop to .unsupported
        let unsupportedFw117 = m6aWithXor([
            0x83, 0x01, 0x17, 0x3d, 0x5d, 0x0a, 0x7d, 0x00, 0x00, 0x01, 0xdb, 0x00,
        ])
        clock.set(12_500)
        await session.onNotification(
            generation: gen,
            endpoint: KnownGatt.coffeeNotify,
            bytes: unsupportedFw117,
            capturedAtMs: 12_500
        )
        #expect(await session.state == .unsupported)
        #expect(await session.downlinkUnresponsive == false)
    }
}
