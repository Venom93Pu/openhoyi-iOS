import Foundation
import HoyiData
@preconcurrency import Network

/// Metadata for a nearby OpenHOYI LAN sync host discovered via Bonjour (`_openhoyi-sync._tcp`).
public struct DiscoveredLanSyncHost: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { serverId.isEmpty ? serviceName : serverId }

    public let serviceName: String
    public let serverId: String
    public let deviceName: String
    public let appId: String
    public let buildType: String
    public let protocolVersion: Int
    public let host: String?
    public let port: UInt16?
    public let lastSeenAtMs: Int64

    public init(
        serviceName: String,
        serverId: String,
        deviceName: String,
        appId: String,
        buildType: String,
        protocolVersion: Int,
        host: String? = nil,
        port: UInt16? = nil,
        lastSeenAtMs: Int64 = 0
    ) {
        self.serviceName = serviceName
        self.serverId = serverId
        self.deviceName = deviceName
        self.appId = appId
        self.buildType = buildType
        self.protocolVersion = protocolVersion
        self.host = host
        self.port = port
        self.lastSeenAtMs = lastSeenAtMs
    }

    public var displayTitle: String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? serviceName : trimmed
    }

    public var endpointDisplay: String? {
        guard let host, !host.isEmpty, let port, port > 0 else { return nil }
        return "\(host):\(port)"
    }
}

/// Discovers nearby OpenHOYI LAN sync hosts over `_openhoyi-sync._tcp` using Apple `NWBrowser`,
/// parses Bonjour TXT metadata (`v`, `sid`, `app`, `bt`, `dn`), filters out self & cross-mode hosts,
/// and resolves each service endpoint to a LAN IPv4 address + TCP port.
public actor LanSyncPeerBrowser {
    public typealias HostsObserver = @Sendable ([DiscoveredLanSyncHost]) async -> Void
    public typealias PermissionObserver = @Sendable (Bool) async -> Void

    private struct Record {
        let serviceName: String
        let endpoint: NWEndpoint
        var hostInfo: DiscoveredLanSyncHost
    }

    private let queue = DispatchQueue(label: "io.openhoyi.network.lan-peer-browser")
    private var browser: NWBrowser?
    private var records: [String: Record] = [:]
    private var resolveTasks: [String: Task<Void, Never>] = [:]
    private var excludeServerId: String?
    private var expectedBuildType: String?
    private var onHostsChanged: HostsObserver?
    private var onPermissionDeniedChanged: PermissionObserver?
    private var permissionDenied: Bool = false

    public init() {}

    public func currentHosts() -> [DiscoveredLanSyncHost] {
        sortedHosts()
    }

    public func isLocalNetworkPermissionDenied() -> Bool {
        permissionDenied
    }

    /// Starts browsing `_openhoyi-sync._tcp` on the local Wi-Fi network.
    public func start(
        excludeServerId: String? = nil,
        expectedBuildType: String? = nil,
        onHostsChanged: HostsObserver? = nil,
        onPermissionDeniedChanged: PermissionObserver? = nil
    ) {
        stop()
        self.excludeServerId = excludeServerId
        self.expectedBuildType = expectedBuildType
        self.onHostsChanged = onHostsChanged
        self.onPermissionDeniedChanged = onPermissionDeniedChanged
        self.permissionDenied = false

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: SyncProtocol.serviceType,
            domain: nil
        )
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let newBrowser = NWBrowser(for: descriptor, using: params)
        self.browser = newBrowser

        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { [weak self] in
                await self?.handleStateUpdate(state)
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let snapshot = Array(results)
            Task { [weak self] in
                await self?.handleBrowseResults(snapshot)
            }
        }
        newBrowser.start(queue: queue)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        for task in resolveTasks.values {
            task.cancel()
        }
        resolveTasks.removeAll()
        records.removeAll()
        onHostsChanged = nil
        onPermissionDeniedChanged = nil
    }

    // MARK: - Browser Callbacks

    private func handleStateUpdate(_ state: NWBrowser.State) async {
        let denied: Bool
        switch state {
        case .waiting(let err), .failed(let err):
            denied = BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(err)
        default:
            denied = false
        }
        if denied != permissionDenied {
            permissionDenied = denied
            await onPermissionDeniedChanged?(denied)
        }
    }

    private func handleBrowseResults(_ results: [NWBrowser.Result]) async {
        let nowMs = BeanClock.defaultEpochMs()
        var nextKeys = Set<String>()

        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            let txt = Self.parseTXT(from: result.metadata)
            let serverId = txt[SyncProtocol.txtServerId] ?? ""
            let appId = txt[SyncProtocol.txtAppId] ?? ""
            let buildType = txt[SyncProtocol.txtBuildType] ?? ""
            let deviceName = txt[SyncProtocol.txtDeviceName] ?? name
            let version = Int(txt[SyncProtocol.txtVersion] ?? "") ?? 1

            // Never list self or cross-mode hosts (e.g. `.mock` when running `.live`).
            if let excludeServerId, !excludeServerId.isEmpty, serverId == excludeServerId {
                continue
            }
            if let expectedBuildType, !expectedBuildType.isEmpty,
               !buildType.isEmpty, buildType != expectedBuildType {
                continue
            }

            let key = serverId.isEmpty ? name : serverId
            nextKeys.insert(key)

            let existing = records[key]
            let hostInfo = DiscoveredLanSyncHost(
                serviceName: name,
                serverId: serverId,
                deviceName: deviceName,
                appId: appId,
                buildType: buildType,
                protocolVersion: version,
                host: existing?.hostInfo.host,
                port: existing?.hostInfo.port,
                lastSeenAtMs: nowMs
            )
            records[key] = Record(serviceName: name, endpoint: result.endpoint, hostInfo: hostInfo)

            if existing == nil || existing?.hostInfo.host == nil {
                scheduleEndpointResolution(key: key, endpoint: result.endpoint)
            }
        }

        // Remove disappeared services
        let disappearedKeys = records.keys.filter { !nextKeys.contains($0) }
        for key in disappearedKeys {
            records.removeValue(forKey: key)
            resolveTasks.removeValue(forKey: key)?.cancel()
        }

        await notifyHostsChanged()
    }

    private func scheduleEndpointResolution(key: String, endpoint: NWEndpoint) {
        resolveTasks[key]?.cancel()
        resolveTasks[key] = Task { [weak self] in
            guard let resolved = await Self.resolveEndpoint(endpoint) else { return }
            guard !Task.isCancelled else { return }
            await self?.applyResolvedEndpoint(key: key, host: resolved.host, port: resolved.port)
        }
    }

    private func applyResolvedEndpoint(key: String, host: String, port: UInt16) async {
        resolveTasks.removeValue(forKey: key)
        guard var record = records[key] else { return }
        let old = record.hostInfo
        if old.host == host && old.port == port {
            return
        }
        record.hostInfo = DiscoveredLanSyncHost(
            serviceName: old.serviceName,
            serverId: old.serverId,
            deviceName: old.deviceName,
            appId: old.appId,
            buildType: old.buildType,
            protocolVersion: old.protocolVersion,
            host: host,
            port: port,
            lastSeenAtMs: BeanClock.defaultEpochMs()
        )
        records[key] = record
        await notifyHostsChanged()
    }

    private func notifyHostsChanged() async {
        await onHostsChanged?(sortedHosts())
    }

    private func sortedHosts() -> [DiscoveredLanSyncHost] {
        records.values
            .map(\.hostInfo)
            .sorted { lhs, rhs in
                if lhs.displayTitle != rhs.displayTitle {
                    return lhs.displayTitle < rhs.displayTitle
                }
                return lhs.id < rhs.id
            }
    }

    // MARK: - TXT Parsing & Endpoint Resolution

    private static func parseTXT(from metadata: NWBrowser.Result.Metadata) -> [String: String] {
        guard case .bonjour(let txtRecord) = metadata else { return [:] }
        var out: [String: String] = [:]
        for key in [
            SyncProtocol.txtVersion,
            SyncProtocol.txtServerId,
            SyncProtocol.txtAppId,
            SyncProtocol.txtBuildType,
            SyncProtocol.txtDeviceName,
        ] {
            if let value = txtRecord[key] {
                out[key] = value
            }
        }
        return out
    }

    private static func resolveEndpoint(_ endpoint: NWEndpoint) async -> (host: String, port: UInt16)? {
        if let v4 = await resolveEndpointOnce(endpoint, forceIPv4: true, timeoutSeconds: 3.0) {
            return v4
        }
        return await resolveEndpointOnce(endpoint, forceIPv4: false, timeoutSeconds: 3.0)
    }

    private static func resolveEndpointOnce(
        _ endpoint: NWEndpoint,
        forceIPv4: Bool,
        timeoutSeconds: Double
    ) async -> (host: String, port: UInt16)? {
        let params = NWParameters.tcp
        if forceIPv4,
           let ipOptions = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOptions.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: params)
        let resolveQueue = DispatchQueue(label: "io.openhoyi.network.lan-peer-resolve")

        return await withCheckedContinuation { continuation in
            let stateBox = EndpointResolveOnceBox(continuation: continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let remote = connection.currentPath?.remoteEndpoint,
                       let extracted = extractHostAndPort(from: remote) {
                        stateBox.finish(with: extracted, connection: connection)
                    } else {
                        stateBox.finish(with: nil, connection: connection)
                    }
                case .failed, .cancelled:
                    stateBox.finish(with: nil, connection: connection)
                default:
                    break
                }
            }
            connection.start(queue: resolveQueue)
            resolveQueue.asyncAfter(deadline: .now() + timeoutSeconds) {
                stateBox.finish(with: nil, connection: connection)
            }
        }
    }

    private static func extractHostAndPort(from endpoint: NWEndpoint) -> (host: String, port: UInt16)? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let portNum = port.rawValue
        guard portNum > 0 else { return nil }

        switch host {
        case .ipv4(let ipv4):
            let bytes = Array(ipv4.rawValue)
            guard bytes.count == 4 else { return nil }
            return ("\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])", portNum)
        case .ipv6(let ipv6):
            let bytes = Array(ipv6.rawValue)
            // Detect IPv4-mapped IPv6 (`::ffff:a.b.c.d`) and return clean dotted IPv4.
            if bytes.count == 16,
               bytes[0..<10].allSatisfy({ $0 == 0 }),
               bytes[10] == 0xFF, bytes[11] == 0xFF {
                return ("\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])", portNum)
            }
            let raw = ipv6.debugDescription
            let cleaned = raw.split(separator: "%", maxSplits: 1).first.map(String.init) ?? raw
            return cleaned.isEmpty ? nil : (cleaned, portNum)
        case .name(let hostname, _):
            let cleaned = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : (cleaned, portNum)
        @unknown default:
            return nil
        }
    }
}

private final class EndpointResolveOnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(host: String, port: UInt16)?, Never>?

    init(continuation: CheckedContinuation<(host: String, port: UInt16)?, Never>) {
        self.continuation = continuation
    }

    func finish(with value: (host: String, port: UInt16)?, connection: NWConnection) {
        let cont: CheckedContinuation<(host: String, port: UInt16)?, Never>? = lock.withLock {
            let current = continuation
            continuation = nil
            return current
        }
        guard let cont else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        cont.resume(returning: value)
    }
}
