import Foundation
@preconcurrency import Network
#if canImport(Darwin)
import Darwin
#endif

/// Single IPv4 interface candidate discovered via `getifaddrs`.
public struct LANInterfaceCandidate: Equatable, Hashable, Sendable {
    public let name: String
    public let ipv4: String
    public let isUp: Bool
    public let isLoopback: Bool

    public init(name: String, ipv4: String, isUp: Bool, isLoopback: Bool) {
        self.name = name
        self.ipv4 = ipv4
        self.isUp = isUp
        self.isLoopback = isLoopback
    }
}

/// Immutable snapshot of current local LAN IPv4 discovery state.
public struct LANAddressSnapshot: Equatable, Sendable {
    /// Best LAN IPv4 address (nil when no active non-virtual IPv4 interface is present).
    public let lanIPv4: String?
    /// `lanIPv4` if available, otherwise `"127.0.0.1"`.
    public let effectiveHost: String
    public let isPathSatisfied: Bool
    public let usesWifiOrWired: Bool
    public let candidates: [LANInterfaceCandidate]

    public init(
        lanIPv4: String?,
        isPathSatisfied: Bool = true,
        usesWifiOrWired: Bool = false,
        candidates: [LANInterfaceCandidate] = []
    ) {
        self.lanIPv4 = lanIPv4
        self.effectiveHost = lanIPv4 ?? "127.0.0.1"
        self.isPathSatisfied = isPathSatisfied
        self.usesWifiOrWired = usesWifiOrWired
        self.candidates = candidates
    }
}

/// Monitors network path changes with `NWPathMonitor` and selects the best local IPv4 address via `getifaddrs`
/// (preferring `en*` RFC1918 private addresses while excluding `utun`/`ipsec`/`ppp`/`pdp_ip`/`awdl`/`llw`/`lo`).
public actor LANAddressMonitor {
    public typealias ChangeHandler = @Sendable (LANAddressSnapshot) async -> Void

    private static let excludedInterfacePrefixes: [String] = [
        "lo",
        "utun",
        "ipsec",
        "ppp",
        "pdp_ip",
        "awdl",
        "llw",
    ]

    public private(set) var currentSnapshot: LANAddressSnapshot
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "io.openhoyi.network.lan-monitor")
    private var onChange: ChangeHandler?
    private var lastPathSatisfied: Bool = true
    private var lastUsesWifiOrWired: Bool = false
    private let diagnostics: LanDiagnosticRecorder

    public init(diagnostics: LanDiagnosticRecorder = LanDiagnosticRecorder()) {
        self.diagnostics = diagnostics
        let initialCandidates = Self.currentInterfaceCandidates()
        let initialIPv4 = Self.selectBestIPv4(from: initialCandidates)
        self.currentSnapshot = LANAddressSnapshot(
            lanIPv4: initialIPv4,
            isPathSatisfied: true,
            usesWifiOrWired: initialIPv4 != nil,
            candidates: initialCandidates
        )
    }

    @discardableResult
    public func start(onChange: ChangeHandler? = nil) -> LANAddressSnapshot {
        stop()
        self.onChange = onChange

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let wifiOrWired = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { [weak self] in
                await self?.handlePathUpdate(isSatisfied: satisfied, usesWifiOrWired: wifiOrWired)
            }
        }
        self.pathMonitor = monitor
        monitor.start(queue: monitorQueue)
        return refresh()
    }

    @discardableResult
    public func refresh() -> LANAddressSnapshot {
        let candidates = Self.currentInterfaceCandidates()
        let best = Self.selectBestIPv4(from: candidates)
        let updated = LANAddressSnapshot(
            lanIPv4: best,
            isPathSatisfied: lastPathSatisfied,
            usesWifiOrWired: lastUsesWifiOrWired || best != nil,
            candidates: candidates
        )
        let changed = updated.lanIPv4 != currentSnapshot.lanIPv4
            || updated.isPathSatisfied != currentSnapshot.isPathSatisfied
        currentSnapshot = updated
        if changed {
            diagnostics.record(.addressChanged, count: candidates.count)
        }
        return updated
    }

    public func stop() {
        pathMonitor?.cancel()
        pathMonitor = nil
        onChange = nil
    }

    private func handlePathUpdate(isSatisfied: Bool, usesWifiOrWired: Bool) async {
        lastPathSatisfied = isSatisfied
        lastUsesWifiOrWired = usesWifiOrWired
        let previous = currentSnapshot
        let updated = refresh()
        if updated != previous, let onChange {
            await onChange(updated)
        }
    }

    // MARK: - Pure Testable IPv4 Selection & Filtering

    public static func selectBestIPv4(from candidates: [LANInterfaceCandidate]) -> String? {
        let eligible = candidates.filter { candidate in
            guard candidate.isUp, !candidate.isLoopback else { return false }
            let lowerName = candidate.name.lowercased()
            if excludedInterfacePrefixes.contains(where: { lowerName.hasPrefix($0) }) {
                return false
            }
            guard isValidNonLoopbackIPv4(candidate.ipv4), !isLinkLocal(candidate.ipv4) else {
                return false
            }
            return true
        }
        guard !eligible.isEmpty else { return nil }

        let ranked = eligible.sorted { lhs, rhs in
            let lScore = interfacePriorityScore(lhs)
            let rScore = interfacePriorityScore(rhs)
            if lScore != rScore {
                return lScore < rScore
            }
            if lhs.name != rhs.name {
                return lhs.name < rhs.name
            }
            return lhs.ipv4 < rhs.ipv4
        }
        return ranked.first?.ipv4
    }

    public static func isRFC1918(_ ipv4: String) -> Bool {
        guard let octets = parseIPv4Octets(ipv4) else { return false }
        if octets[0] == 10 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        return false
    }

    public static func isLinkLocal(_ ipv4: String) -> Bool {
        guard let octets = parseIPv4Octets(ipv4) else { return false }
        return octets[0] == 169 && octets[1] == 254
    }

    private static func isValidNonLoopbackIPv4(_ ipv4: String) -> Bool {
        guard let octets = parseIPv4Octets(ipv4) else { return false }
        if octets[0] == 0 || octets[0] == 127 { return false }
        return true
    }

    private static func parseIPv4Octets(_ ipv4: String) -> [UInt8]? {
        let parts = ipv4.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard let byte = UInt8(part) else { return nil }
            octets.append(byte)
        }
        return octets
    }

    /// Lower score wins:
    /// 0 = `en0` RFC1918, 1 = other `en*` RFC1918, 2 = non-`en*` RFC1918, 3 = `en*` non-RFC1918, 4 = other.
    private static func interfacePriorityScore(_ candidate: LANInterfaceCandidate) -> Int {
        let lower = candidate.name.lowercased()
        let isEn = lower.hasPrefix("en")
        let rfc1918 = isRFC1918(candidate.ipv4)
        if lower == "en0" && rfc1918 { return 0 }
        if isEn && rfc1918 { return 1 }
        if rfc1918 { return 2 }
        if isEn { return 3 }
        return 4
    }

    public static func currentInterfaceCandidates() -> [LANInterfaceCandidate] {
        #if canImport(Darwin)
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var results: [LANInterfaceCandidate] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let name = String(cString: current.pointee.ifa_name)

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let ipBytes = hostBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let ip = String(decoding: ipBytes, as: UTF8.self)
            results.append(LANInterfaceCandidate(name: name, ipv4: ip, isUp: isUp, isLoopback: isLoopback))
        }
        return results
        #else
        return []
        #endif
    }
}
