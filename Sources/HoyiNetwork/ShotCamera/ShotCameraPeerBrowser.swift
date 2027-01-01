import Foundation
import HoyiData
@preconcurrency import Network

/// Metadata for a nearby `OpenHOYI Shot Camera v1` host discovered via Bonjour (`_openhoyi-cam._tcp`).
public struct DiscoveredShotCameraHost: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { serverId.isEmpty ? serviceName : serverId }

    public let serviceName: String
    public let serverId: String
    public let deviceName: String
    public let appId: String
    public let buildType: String
    public let protocolVersion: Int
    public let kind: ShotCameraDeviceKind
    public let mode: ShotCameraCaptureMode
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
        kind: ShotCameraDeviceKind,
        mode: ShotCameraCaptureMode,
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
        self.kind = kind
        self.mode = mode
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

/// Discovers nearby `OpenHOYI Shot Camera v1` hosts over `_openhoyi-cam._tcp` using Apple `NWBrowser`,
/// parses Bonjour TXT metadata (`v`, `sid`, `app`, `bt`, `dn`, `kind`, `mode`), strictly filters
/// self and cross-sandbox `bt` mismatches, and resolves endpoints to private LAN IPv4 addresses.
public actor ShotCameraPeerBrowser {
    public typealias HostsObserver = @Sendable ([DiscoveredShotCameraHost]) async -> Void
    public typealias PermissionObserver = @Sendable (Bool) async -> Void

    private struct Record {
        let serviceName: String
        let endpoint: NWEndpoint
        var hostInfo: DiscoveredShotCameraHost
    }

    private let queue = DispatchQueue(label: "io.openhoyi.network.shot-camera-peer-browser")
    private var browser: NWBrowser?
    private var records: [String: Record] = [:]
    private var resolveTasks: [String: Task<Void, Never>] = [:]
    private var excludeServerId: String?
    private var expectedBuildType: String?
    private var onHostsChanged: HostsObserver?
    private var onPermissionDeniedChanged: PermissionObserver?
    private var permissionDenied: Bool = false

    public init() {}

    public func currentHosts() -> [DiscoveredShotCameraHost] {
        sortedHosts()
    }

    public func isLocalNetworkPermissionDenied() -> Bool {
        permissionDenied
    }

    /// Starts browsing `_openhoyi-cam._tcp` on the local Wi-Fi network.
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
            type: ShotCameraProtocol.serviceType,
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

    // MARK: - Pure TXT Parsing & Cross-Sandbox Filtering

    /// Parses Bonjour TXT attributes (`v`, `sid`, `app`, `bt`, `dn`, `kind`, `mode`) and enforces
    /// self-exclusion and strict `bt` sandbox isolation (`release` never sees `mock`, and `mock`
    /// sees strictly `mock`).
    public nonisolated static func parseHost(
        serviceName: String,
        txt: [String: String],
        expectedBuildType: String?,
        excludeServerId: String?,
        host: String? = nil,
        port: UInt16? = nil,
        lastSeenAtMs: Int64 = 0
    ) -> DiscoveredShotCameraHost? {
        let serverId = (txt[ShotCameraProtocol.txtServerId] ?? txt["id"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let appId = (txt[ShotCameraProtocol.txtAppId] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let buildType = (txt[ShotCameraProtocol.txtBuildType] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceName = (txt[ShotCameraProtocol.txtDeviceName] ?? txt["name"] ?? serviceName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let versionRaw = (txt[ShotCameraProtocol.txtVersion] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let version: Int
        if versionRaw.isEmpty {
            version = ShotCameraProtocol.protocolVersion
        } else if let parsed = Int(versionRaw), parsed >= ShotCameraProtocol.minCompatibleVersion {
            version = parsed
        } else {
            return nil
        }

        // Parse kind (`iphone_companion` | `open_camera`, default `open_camera` if omitted).
        let kind: ShotCameraDeviceKind
        if let rawKind = txt[ShotCameraProtocol.txtKind]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawKind.isEmpty {
            guard let parsedKind = ShotCameraDeviceKind(rawValue: rawKind) else {
                return nil
            }
            kind = parsedKind
        } else {
            kind = .openCamera
        }

        // Parse mode (`clip` | `snapshot_bridge`, default `clip` if omitted).
        let mode: ShotCameraCaptureMode
        if let rawMode = txt[ShotCameraProtocol.txtMode]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawMode.isEmpty {
            guard let parsedMode = ShotCameraCaptureMode(rawValue: rawMode) else {
                return nil
            }
            mode = parsedMode
        } else {
            mode = .clip
        }

        // Exclude self.
        if let excludeServerId, !excludeServerId.isEmpty, serverId == excludeServerId {
            return nil
        }

        // Strict cross-sandbox `bt` filtering:
        // - In `mock` mode, ONLY accept peers explicitly tagged `bt=mock` (never real LAN cameras).
        // - In `release` mode, reject any non-matching `bt` (e.g. `mock`), reject mock appId,
        //   and require explicit `bt=release` on `iphone_companion` hosts while allowing
        //   third-party `open_camera` devices that omit `bt`.
        if let expectedBuildType, !expectedBuildType.isEmpty {
            if expectedBuildType == LanWireIdentity.mockServerBuildType {
                guard buildType == LanWireIdentity.mockServerBuildType else {
                    return nil
                }
            } else {
                if !buildType.isEmpty && buildType != expectedBuildType {
                    return nil
                }
                if appId == LanWireIdentity.mockServerAppId {
                    return nil
                }
                if kind == .iphoneCompanion && buildType.isEmpty {
                    return nil
                }
            }
        }

        return DiscoveredShotCameraHost(
            serviceName: serviceName,
            serverId: serverId,
            deviceName: deviceName.isEmpty ? serviceName : deviceName,
            appId: appId,
            buildType: buildType,
            protocolVersion: version,
            kind: kind,
            mode: mode,
            host: host,
            port: port,
            lastSeenAtMs: lastSeenAtMs
        )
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
            guard let parsed = Self.parseHost(
                serviceName: name,
                txt: txt,
                expectedBuildType: expectedBuildType,
                excludeServerId: excludeServerId,
                lastSeenAtMs: nowMs
            ) else {
                continue
            }

            let key = parsed.id
            nextKeys.insert(key)

            let existing = records[key]
            let hostInfo = DiscoveredShotCameraHost(
                serviceName: parsed.serviceName,
                serverId: parsed.serverId,
                deviceName: parsed.deviceName,
                appId: parsed.appId,
                buildType: parsed.buildType,
                protocolVersion: parsed.protocolVersion,
                kind: parsed.kind,
                mode: parsed.mode,
                host: existing?.hostInfo.host,
                port: existing?.hostInfo.port,
                lastSeenAtMs: nowMs
            )
            records[key] = Record(serviceName: name, endpoint: result.endpoint, hostInfo: hostInfo)

            if existing == nil || existing?.hostInfo.host == nil {
                scheduleEndpointResolution(key: key, endpoint: result.endpoint)
            }
        }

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
            guard ShotCameraLanAddressPolicy.isAllowedPrivateHost(resolved.host) else { return }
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
        record.hostInfo = DiscoveredShotCameraHost(
            serviceName: old.serviceName,
            serverId: old.serverId,
            deviceName: old.deviceName,
            appId: old.appId,
            buildType: old.buildType,
            protocolVersion: old.protocolVersion,
            kind: old.kind,
            mode: old.mode,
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

    private func sortedHosts() -> [DiscoveredShotCameraHost] {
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
            ShotCameraProtocol.txtVersion,
            ShotCameraProtocol.txtServerId,
            "id",
            ShotCameraProtocol.txtAppId,
            ShotCameraProtocol.txtBuildType,
            ShotCameraProtocol.txtDeviceName,
            "name",
            ShotCameraProtocol.txtKind,
            ShotCameraProtocol.txtMode,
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
        let resolveQueue = DispatchQueue(label: "io.openhoyi.network.shot-camera-peer-resolve")

        return await withCheckedContinuation { continuation in
            let stateBox = ShotCamEndpointResolveOnceBox(continuation: continuation)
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
            if bytes.count == 16,
               bytes[0..<10].allSatisfy({ $0 == 0 }),
               bytes[10] == 0xFF, bytes[11] == 0xFF {
                return ("\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])", portNum)
            }
            return nil
        case .name:
            return nil
        @unknown default:
            return nil
        }
    }
}

private final class ShotCamEndpointResolveOnceBox: @unchecked Sendable {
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
