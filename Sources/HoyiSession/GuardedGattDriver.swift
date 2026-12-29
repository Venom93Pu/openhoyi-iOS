import HoyiProtocol

/// Every outbound write crosses this boundary immediately before transport submission.
/// Enforces `OutboundWritePolicy.authorizeCoffeeWrite` for coffee writes and the active
/// `ScaleProtocolAdapter.permitsWrite` whitelist for scale writes. Rejected frames return
/// `.rejected` without invoking the delegate driver.
public final class GuardedGattDriver: GattTransportDriver {
    private let role: DeviceRole
    private let delegate: any GattTransportDriver
    private let scaleAdapterProvider: @Sendable () -> any ScaleProtocolAdapter

    public init(
        role: DeviceRole,
        delegate: any GattTransportDriver,
        scaleAdapter: any ScaleProtocolAdapter = BookooScaleProtocolAdapter
    ) {
        self.role = role
        self.delegate = delegate
        self.scaleAdapterProvider = { scaleAdapter }
    }

    public init(
        role: DeviceRole,
        delegate: any GattTransportDriver,
        scaleAdapterProvider: @escaping @Sendable () -> any ScaleProtocolAdapter
    ) {
        self.role = role
        self.delegate = delegate
        self.scaleAdapterProvider = scaleAdapterProvider
    }

    public func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        try delegate.connect(generation: generation, token: token, address: address)
    }

    public func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        try delegate.discover(generation: generation, token: token)
    }

    public func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        try delegate.requestMtu(generation: generation, token: token, mtu: mtu)
    }

    public func subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool) throws -> GattDriverSubmission {
        try delegate.subscribe(generation: generation, token: token, endpoint: endpoint, indication: indication)
    }

    public func write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool) throws -> GattDriverSubmission {
        guard endpoint.isCanonical else {
            return .rejected(reason: "Non-canonical GATT endpoint UUID")
        }

        switch role {
        case .coffee:
            guard endpoint == KnownGatt.coffeeWrite else {
                return .rejected(reason: "Coffee write endpoint mismatch")
            }
            let auth = OutboundWritePolicy.authorizeCoffeeWrite(frame)
            guard case .allowed = auth else {
                if case .rejected(let reason) = auth {
                    return .rejected(reason: reason)
                }
                return .rejected(reason: "Outbound coffee frame rejected")
            }

        case .scale:
            let adapter = scaleAdapterProvider()
            guard adapter.evidence == .verifiedTransport || adapter.evidence == .documentedTransport else {
                return .rejected(reason: "Scale adapter is not writable")
            }
            guard adapter.permitsWrite(
                serviceUUID: endpoint.serviceUUID,
                characteristicUUID: endpoint.characteristicUUID,
                bytes: frame.bytes,
                withResponse: withResponse
            ) else {
                return .rejected(reason: "Scale frame rejected by adapter whitelist")
            }
        }

        return try delegate.write(
            generation: generation,
            token: token,
            endpoint: endpoint,
            frame: frame,
            withResponse: withResponse
        )
    }

    public func disconnect(generation: UInt64) {
        delegate.disconnect(generation: generation)
    }

    public func close(generation: UInt64) throws {
        try delegate.close(generation: generation)
    }
}
