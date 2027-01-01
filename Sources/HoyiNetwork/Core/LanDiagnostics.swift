import Foundation
import HoyiDiagnostics

/// Closed-set diagnostic events emitted by `HoyiNetwork` into `TraceStore`.
/// Strictly forbids logging raw bearer tokens, HMAC secrets, PIN codes, signatures, or HTTP payloads.
public enum LanDiagnosticEvent: String, Equatable, Hashable, Sendable {
    case serverStarted = "lan.server_started"
    case serverStopped = "lan.server_stopped"
    case serverPortFallback = "lan.server_port_fallback"
    case serverPermissionDenied = "lan.server_permission_denied"
    case serverFailed = "lan.server_failed"
    case serverBackgroundSuspended = "lan.server_background_suspended"
    case serverForegroundResumed = "lan.server_foreground_resumed"
    case httpParseRejected = "lan.http_parse_rejected"
    case httpConcurrencyRejected = "lan.http_concurrency_rejected"
    case httpReadTimeout = "lan.http_read_timeout"
    case sseUpgraded = "lan.sse_upgraded"
    case sseClosed = "lan.sse_closed"
    case ssePoolRejected = "lan.sse_pool_rejected"
    case bonjourRegistered = "lan.bonjour_registered"
    case bonjourFailed = "lan.bonjour_failed"
    case addressChanged = "lan.address_changed"
    case syncAuthFailed = "lan.sync_auth_failed"
    case syncPairLocked = "lan.sync_pair_locked"
    case syncCommitted = "lan.sync_committed"
    case mcpAuthFailed = "lan.mcp_auth_failed"
    case mcpScopeDenied = "lan.mcp_scope_denied"
    case mcpToolExecuted = "lan.mcp_tool_executed"
    case mcpControlRejected = "lan.mcp_control_rejected"
    case mcpControlExecuted = "lan.mcp_control_executed"
    case shotCameraAuthFailed = "lan.shot_camera_auth_failed"
    case shotCameraPairLocked = "lan.shot_camera_pair_locked"
    case shotCameraInactiveRejected = "lan.shot_camera_inactive_rejected"
    case backupBarrierEntered = "lan.backup_barrier_entered"
    case backupBarrierReleased = "lan.backup_barrier_released"
}

/// Sanitized closed-set trace recorder forwarding only enum/numeric/bounded non-secret metadata to `TraceStore`.
public struct LanDiagnosticRecorder: Sendable {
    private let traceStore: TraceStore?

    public init(traceStore: TraceStore? = nil) {
        self.traceStore = traceStore
    }

    public func record(
        _ event: LanDiagnosticEvent,
        service: LanServiceKind? = nil,
        port: UInt16? = nil,
        httpStatus: Int? = nil,
        code: String? = nil,
        reason: String? = nil,
        count: Int? = nil,
        bytes: Int? = nil
    ) {
        guard let traceStore else { return }
        var fields: [String: String] = [:]
        if let service {
            fields["service"] = service.rawValue
        }
        if let port {
            fields["port"] = String(port)
        }
        if let httpStatus {
            fields["status"] = String(httpStatus)
        }
        if let code, let sanitized = Self.sanitizeIdentifier(code, maxLength: 64) {
            fields["code"] = sanitized
        }
        if let reason, let sanitized = Self.sanitizeIdentifier(reason, maxLength: 64) {
            fields["reason"] = sanitized
        }
        if let count {
            fields["count"] = String(count)
        }
        if let bytes {
            fields["bytes"] = String(bytes)
        }
        traceStore.record(kind: event.rawValue, fields: fields)
    }

    /// Redacts any secret token into a short irreversible preview suitable for UI display (never raw secret).
    public static func redactTokenPreview(_ raw: String) -> String {
        if raw.count <= 12 {
            return "***"
        }
        return "\(raw.prefix(10))...\(raw.suffix(4))"
    }

    /// Restricts diagnostic code/reason tokens to safe ASCII identifier characters so arbitrary payloads never leak.
    private static func sanitizeIdentifier(_ value: String, maxLength: Int) -> String? {
        let allowed = value.unicodeScalars.filter { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                || (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                || (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
                || scalar == "_" || scalar == "-" || scalar == "." || scalar == ":"
        }
        guard !allowed.isEmpty else { return nil }
        return String(String.UnicodeScalarView(allowed).prefix(maxLength))
    }
}
