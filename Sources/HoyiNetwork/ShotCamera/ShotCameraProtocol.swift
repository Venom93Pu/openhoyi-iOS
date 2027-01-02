import Foundation

// MARK: - Core Enums

/// Timeline calibration state for a captured shot video clip.
/// Defined in `HoyiNetwork` for clean cross-module use in protocol/client calibration math.
public enum ShotCameraCalibrationState: String, Codable, Equatable, Hashable, Sendable {
    case calibrated
    case uncalibrated
}

/// Identifies whether the remote `Shot Camera v1` server is an OpenHOYI iPhone companion
/// or an open developer camera (e.g. ESP32-CAM / Raspberry Pi).
public enum ShotCameraDeviceKind: String, Codable, Equatable, Hashable, Sendable {
    case iphoneCompanion = "iphone_companion"
    case openCamera = "open_camera"
}

/// Capture transport mode advertised by a `Shot Camera v1` server.
public enum ShotCameraCaptureMode: String, Codable, Equatable, Hashable, Sendable {
    case clip = "clip"
    case snapshotBridge = "snapshot_bridge"
}

/// Live operational state reported by `GET /v1/camera/info`.
public enum ShotCameraServerRuntimeState: String, Codable, Equatable, Hashable, Sendable {
    case idle = "idle"
    case recording = "recording"
    case finalizing = "finalizing"
}

/// Readiness state of a recorded clip on the camera server.
public enum ShotCameraClipStatus: String, Codable, Equatable, Hashable, Sendable {
    case ready = "ready"
    case finalizing = "finalizing"
    case failed = "failed"
    case notFound = "not_found"
}

/// Target capture resolution preset.
public enum ShotCameraResolutionPreset: String, Codable, Equatable, Hashable, Sendable {
    case p720 = "720p"
    case p1080 = "1080p"
}

/// Torch illumination intensity for bottomless portafilter lighting.
public enum ShotCameraTorchLevel: String, Codable, Equatable, Hashable, Sendable {
    case off = "off"
    case low = "low"
    case medium = "medium"
    case high = "high"
}

// MARK: - Protocol Constants

/// Wire constants, routes, headers, error codes, and safety limits for `OpenHOYI Shot Camera v1`.
public enum ShotCameraProtocol {
    public static let protocolVersion: Int = 1
    public static let minCompatibleVersion: Int = 1

    public static let defaultPortRelease: UInt16 = LanWireIdentity.liveShotCameraPort
    public static let defaultPortMock: UInt16 = LanWireIdentity.mockShotCameraPort

    /// Apple Bonjour / DNS-SD service type (without trailing dot, matching `NSBonjourServices`).
    public static let serviceType = "_openhoyi-cam._tcp"
    /// DNS-SD service type with trailing dot.
    public static let nsdServiceType = "_openhoyi-cam._tcp."
    public static let serviceNamePrefix = "OpenHOYI-Cam-"

    // MARK: - Bonjour TXT Keys

    public static let txtVersion = "v"
    public static let txtServerId = "sid"
    public static let txtAppId = "app"
    public static let txtBuildType = "bt"
    public static let txtDeviceName = "dn"
    public static let txtKind = "kind"
    public static let txtMode = "mode"

    // MARK: - HTTP Headers (Strictly Aligned with SyncProtocol / SyncSigner)

    public static let headerCameraProtocol = "X-Camera-Protocol"
    public static let headerClientId = SyncProtocol.headerClientId
    public static let headerTimestampMs = SyncProtocol.headerTimestampMs
    public static let headerNonce = SyncProtocol.headerNonce
    public static let headerSignature = SyncProtocol.headerSignature
    public static let headerServerTimeMs = "X-HOYI-Server-Time-Ms"
    public static let headerFileSha256 = "X-HOYI-File-SHA256"

    // MARK: - Routes

    public static let pathInfo = "/v1/camera/info"
    public static let pathTime = "/v1/camera/time"
    public static let pathPairComplete = "/v1/camera/pair/complete"
    public static let pathPairRequest = "/v1/camera/pair/request"
    public static let pathPairStatus = "/v1/camera/pair/status"
    public static let pathPairStatusPrefix = "/v1/camera/pair/status/"
    public static let pathSnapshot = "/v1/camera/snapshot"
    public static let pathStart = "/v1/camera/start"
    public static let pathStop = "/v1/camera/stop"
    public static let pathClipPrefix = "/v1/camera/clip/"

    public static func pairStatusPath(for pairSessionId: String) -> String {
        "\(pathPairStatusPrefix)\(pairSessionId)"
    }

    public static func clipPath(for clipId: String) -> String {
        "\(pathClipPrefix)\(clipId)"
    }

    public static func clipStatusPath(for clipId: String) -> String {
        "\(pathClipPrefix)\(clipId)/status"
    }

    // MARK: - Error Codes

    public static let errCompanionInactive = "COMPANION_INACTIVE"
    public static let errUnauthorized = SyncProtocol.errUnauthorized
    public static let errClockSkew = SyncProtocol.errClockSkew
    public static let errReplayNonce = SyncProtocol.errReplayNonce
    public static let errRateLimited = SyncProtocol.errRateLimited
    public static let errBadRequest = SyncProtocol.errBadRequest
    public static let errNotFound = SyncProtocol.errNotFound
    public static let errBusyRecording = "BUSY_RECORDING"
    public static let errRangeNotSatisfiable = "RANGE_NOT_SATISFIABLE"
    public static let errPayloadTooLarge = SyncProtocol.errPayloadTooLarge
    public static let errServiceUnavailable = SyncProtocol.errServiceUnavailable
    public static let errInternal = SyncProtocol.errInternal

    // MARK: - Limits & Security Windows

    public static let maxRequestBodyBytes: Int = 2 * 1024 * 1024
    public static let maxSnapshotBytes: Int = 1 * 1024 * 1024
    public static let maxDownloadChunkBytes: Int = 1_500_000
    public static let maxServerRangeSliceBytes: Int = 2 * 1024 * 1024
    public static let defaultMaxDurationSeconds: Int = 180
    public static let minMaxDurationSeconds: Int = 5
    public static let maxAllowedDurationSeconds: Int = 300
    public static let calibratedMaxRttMs: Int64 = 250
    public static let maxSpoolClips: Int = 5
    public static let spoolTTLMs: Int64 = 24 * 60 * 60 * 1_000
    public static let finalizingPollTimeoutMs: Int64 = 10_000
    public static let finalizingPollIntervalMs: Int64 = 250

    public static let clockSkewMaxMs: Int64 = SyncProtocol.clockSkewMaxMs
    public static let nonceWindowMs: Int64 = SyncProtocol.nonceWindowMs
    public static let nonceMaxEntries: Int = SyncProtocol.nonceMaxEntries
    public static let pairPinTTLMs: Int64 = SyncProtocol.pairPinTTLMs
    public static let pairMaxFailures: Int = SyncProtocol.pairMaxFailures
    public static let pairLockoutMs: Int64 = SyncProtocol.pairLockoutMs

    // MARK: - Identifier Validation

    public static func isValidClipId(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 96 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                || (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                || (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
                || scalar == "-" || scalar == "_"
        }
    }

    public static func isValidPairSessionId(_ raw: String) -> Bool {
        isValidClipId(raw)
    }
}

// MARK: - Private LAN Address Policy

/// Strict IPv4 literal allowlist restricting `ShotCameraClient` traffic exclusively to private LAN
/// ranges (RFC1918 `10/8`, `172.16/12`, `192.168/16`), link-local `169.254.0.0/16`, and loopback `127.0.0.1`.
/// Blocks public IPs and arbitrary hostnames to prevent SSRF and DNS rebinding.
public enum ShotCameraLanAddressPolicy {
    public static func isAllowedPrivateHost(_ rawHost: String) -> Bool {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("@"),
              !trimmed.contains("?"),
              !trimmed.contains("#"),
              !trimmed.contains(":"),
              !trimmed.contains(" ") else {
            return false
        }

        let octets = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }

        var parsed: [UInt8] = []
        parsed.reserveCapacity(4)
        for octet in octets {
            guard !octet.isEmpty, octet.count <= 3 else { return false }
            // Reject leading zeros (e.g. "010") to avoid octal-parsing ambiguity.
            if octet.count > 1, octet.first == "0" {
                return false
            }
            guard octet.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let value = UInt8(octet) else {
                return false
            }
            parsed.append(value)
        }

        let b0 = parsed[0]
        let b1 = parsed[1]
        let b2 = parsed[2]
        let b3 = parsed[3]

        // RFC1918: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
        if b0 == 10 { return true }
        if b0 == 172 && (16...31).contains(b1) { return true }
        if b0 == 192 && b1 == 168 { return true }
        // Link-local: 169.254.0.0/16
        if b0 == 169 && b1 == 254 { return true }
        // Loopback: strictly 127.0.0.1
        if b0 == 127 && b1 == 0 && b2 == 0 && b3 == 1 { return true }

        return false
    }

    public static func makeURL(
        host: String,
        port: Int,
        path: String,
        queryItems: [URLQueryItem] = []
    ) -> URL? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAllowedPrivateHost(trimmed), (1...65_535).contains(port) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "http"
        components.host = trimmed
        components.port = port
        components.path = path.hasPrefix("/") ? path : "/\(path)"
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url
    }
}

// MARK: - JSON Codec

public enum ShotCameraDTOCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        return try decoder.decode(type, from: data)
    }
}

// MARK: - Wire DTOs

public struct ShotCameraSnapshotOptions: Codable, Equatable, Hashable, Sendable {
    public let lens: String?
    public let torch: ShotCameraTorchLevel?
    public let focusX: Double?
    public let focusY: Double?
    public let maxWidth: Int?

    public init(
        lens: String? = nil,
        torch: ShotCameraTorchLevel? = nil,
        focusX: Double? = nil,
        focusY: Double? = nil,
        maxWidth: Int? = nil
    ) {
        self.lens = lens
        self.torch = torch
        self.focusX = focusX
        self.focusY = focusY
        self.maxWidth = maxWidth
    }

    public func queryItems() -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let lens, !lens.isEmpty {
            items.append(URLQueryItem(name: "lens", value: lens))
        }
        if let torch {
            items.append(URLQueryItem(name: "torch", value: torch.rawValue))
        }
        if let focusX, focusX.isFinite {
            let clamped = min(1.0, max(0.0, focusX))
            items.append(URLQueryItem(name: "focusX", value: String(format: "%.4f", clamped)))
        }
        if let focusY, focusY.isFinite {
            let clamped = min(1.0, max(0.0, focusY))
            items.append(URLQueryItem(name: "focusY", value: String(format: "%.4f", clamped)))
        }
        if let maxWidth, maxWidth > 0 {
            items.append(URLQueryItem(name: "maxWidth", value: String(maxWidth)))
        }
        return items
    }
}

public struct ShotCameraInfoResponse: Codable, Equatable, Hashable, Sendable {
    public let protocolVersion: Int
    public let serverId: String
    public let serverAppId: String
    public let serverBuildType: String
    public let deviceName: String
    public let kind: ShotCameraDeviceKind
    public let mode: ShotCameraCaptureMode
    public let companionActive: Bool
    public let state: ShotCameraServerRuntimeState
    public let lenses: [String]
    public let supportsTorch: Bool
    public let batteryPercent: Int?
    public let serverTimeMs: Int64
    public let requiresPairing: Bool
    public let pairedWithClient: Bool

    public init(
        protocolVersion: Int = ShotCameraProtocol.protocolVersion,
        serverId: String,
        serverAppId: String = "",
        serverBuildType: String = "",
        deviceName: String,
        kind: ShotCameraDeviceKind,
        mode: ShotCameraCaptureMode,
        companionActive: Bool,
        state: ShotCameraServerRuntimeState = .idle,
        lenses: [String] = [],
        supportsTorch: Bool = false,
        batteryPercent: Int? = nil,
        serverTimeMs: Int64 = 0,
        requiresPairing: Bool = true,
        pairedWithClient: Bool = false
    ) {
        self.protocolVersion = protocolVersion
        self.serverId = serverId
        self.serverAppId = serverAppId
        self.serverBuildType = serverBuildType
        self.deviceName = deviceName
        self.kind = kind
        self.mode = mode
        self.companionActive = companionActive
        self.state = state
        self.lenses = lenses
        self.supportsTorch = supportsTorch
        self.batteryPercent = batteryPercent
        self.serverTimeMs = serverTimeMs
        self.requiresPairing = requiresPairing
        self.pairedWithClient = pairedWithClient
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion
        case serverId
        case serverAppId
        case serverBuildType
        case deviceName
        case kind
        case mode
        case companionActive
        case state
        case lenses
        case supportsTorch
        case batteryPercent
        case serverTimeMs
        case requiresPairing
        case pairedWithClient
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? ShotCameraProtocol.protocolVersion
        self.serverId = try c.decodeIfPresent(String.self, forKey: .serverId) ?? ""
        self.serverAppId = try c.decodeIfPresent(String.self, forKey: .serverAppId) ?? ""
        self.serverBuildType = try c.decodeIfPresent(String.self, forKey: .serverBuildType) ?? ""
        self.deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        let parsedKind = try c.decodeIfPresent(ShotCameraDeviceKind.self, forKey: .kind) ?? .openCamera
        self.kind = parsedKind
        self.mode = try c.decodeIfPresent(ShotCameraCaptureMode.self, forKey: .mode) ?? .clip
        self.companionActive = try c.decodeIfPresent(Bool.self, forKey: .companionActive) ?? (parsedKind == .openCamera)
        self.state = try c.decodeIfPresent(ShotCameraServerRuntimeState.self, forKey: .state) ?? .idle
        self.lenses = try c.decodeIfPresent([String].self, forKey: .lenses) ?? []
        self.supportsTorch = try c.decodeIfPresent(Bool.self, forKey: .supportsTorch) ?? false
        self.batteryPercent = try c.decodeIfPresent(Int.self, forKey: .batteryPercent)
        self.serverTimeMs = try c.decodeIfPresent(Int64.self, forKey: .serverTimeMs) ?? 0
        self.requiresPairing = try c.decodeIfPresent(Bool.self, forKey: .requiresPairing) ?? (parsedKind == .iphoneCompanion)
        self.pairedWithClient = try c.decodeIfPresent(Bool.self, forKey: .pairedWithClient) ?? false
    }
}

public struct ShotCameraStartRequest: Codable, Equatable, Hashable, Sendable {
    public let shotId: String
    public let shotStartedAtMs: Int64
    public let maxDurationSeconds: Int
    public let resolution: ShotCameraResolutionPreset
    public let fps: Int
    public let lens: String?
    public let torch: ShotCameraTorchLevel?

    public init(
        shotId: String,
        shotStartedAtMs: Int64,
        maxDurationSeconds: Int = ShotCameraProtocol.defaultMaxDurationSeconds,
        resolution: ShotCameraResolutionPreset = .p720,
        fps: Int = 30,
        lens: String? = nil,
        torch: ShotCameraTorchLevel? = nil
    ) {
        self.shotId = shotId
        self.shotStartedAtMs = shotStartedAtMs
        self.maxDurationSeconds = maxDurationSeconds
        self.resolution = resolution
        self.fps = fps
        self.lens = lens
        self.torch = torch
    }
}

public struct ShotCameraStartResponse: Codable, Equatable, Hashable, Sendable {
    public let clipId: String
    public let shotId: String
    public let serverReceivedAtMs: Int64
    public let recordingFirstFrameAtMs: Int64?
    public let serverRepliedAtMs: Int64

    public init(
        clipId: String,
        shotId: String,
        serverReceivedAtMs: Int64,
        recordingFirstFrameAtMs: Int64?,
        serverRepliedAtMs: Int64
    ) {
        self.clipId = clipId
        self.shotId = shotId
        self.serverReceivedAtMs = serverReceivedAtMs
        self.recordingFirstFrameAtMs = recordingFirstFrameAtMs
        self.serverRepliedAtMs = serverRepliedAtMs
    }
}

public struct ShotCameraStopRequest: Codable, Equatable, Hashable, Sendable {
    public let clipId: String
    public let shotId: String
    public let tailMs: Int64

    public init(clipId: String, shotId: String, tailMs: Int64 = 0) {
        self.clipId = clipId
        self.shotId = shotId
        self.tailMs = max(0, tailMs)
    }
}

/// Lightweight read-only LAN clock probe response from `GET /v1/camera/time`.
public struct ShotCameraTimeResponse: Codable, Equatable, Hashable, Sendable {
    public let serverReceivedAtMs: Int64
    public let serverRepliedAtMs: Int64

    public init(serverReceivedAtMs: Int64, serverRepliedAtMs: Int64) {
        self.serverReceivedAtMs = serverReceivedAtMs
        self.serverRepliedAtMs = serverRepliedAtMs
    }
}

public struct ShotCameraStopResponse: Codable, Equatable, Hashable, Sendable {
    public let clipId: String
    public let status: ShotCameraClipStatus
    public let durationMs: Int64
    public let sizeBytes: Int64
    public let sha256: String
    public let width: Int
    public let height: Int
    public let fps: Double
    public let codec: String
    /// Authoritative server-clock wall timestamp of the first captured video frame (optional,
    /// backward-compatible with older companions / open cameras). Recovers calibrated alignment
    /// even when cold camera startup exceeded `/start`'s brief first-frame wait.
    public let recordingFirstFrameAtMs: Int64?

    public init(
        clipId: String,
        status: ShotCameraClipStatus,
        durationMs: Int64,
        sizeBytes: Int64,
        sha256: String,
        width: Int,
        height: Int,
        fps: Double,
        codec: String,
        recordingFirstFrameAtMs: Int64? = nil
    ) {
        self.clipId = clipId
        self.status = status
        self.durationMs = durationMs
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
        self.recordingFirstFrameAtMs = recordingFirstFrameAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case clipId
        case status
        case durationMs
        case sizeBytes
        case sha256
        case width
        case height
        case fps
        case codec
        case recordingFirstFrameAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.clipId = try c.decode(String.self, forKey: .clipId)
        self.status = try c.decode(ShotCameraClipStatus.self, forKey: .status)
        self.durationMs = try c.decode(Int64.self, forKey: .durationMs)
        self.sizeBytes = try c.decode(Int64.self, forKey: .sizeBytes)
        self.sha256 = try c.decode(String.self, forKey: .sha256)
        self.width = try c.decode(Int.self, forKey: .width)
        self.height = try c.decode(Int.self, forKey: .height)
        self.fps = try c.decode(Double.self, forKey: .fps)
        self.codec = try c.decode(String.self, forKey: .codec)
        self.recordingFirstFrameAtMs = try c.decodeIfPresent(Int64.self, forKey: .recordingFirstFrameAtMs)
    }
}

public struct ShotCameraClipStatusResponse: Codable, Equatable, Hashable, Sendable {
    public let clipId: String
    public let shotId: String
    public let status: ShotCameraClipStatus
    public let durationMs: Int64
    public let sizeBytes: Int64
    public let sha256: String
    public let width: Int
    public let height: Int
    public let fps: Double
    public let codec: String
    public let errorMessage: String?
    public let recordingFirstFrameAtMs: Int64?

    public init(
        clipId: String,
        shotId: String = "",
        status: ShotCameraClipStatus,
        durationMs: Int64 = 0,
        sizeBytes: Int64 = 0,
        sha256: String = "",
        width: Int = 0,
        height: Int = 0,
        fps: Double = 0,
        codec: String = "",
        errorMessage: String? = nil,
        recordingFirstFrameAtMs: Int64? = nil
    ) {
        self.clipId = clipId
        self.shotId = shotId
        self.status = status
        self.durationMs = durationMs
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
        self.errorMessage = errorMessage
        self.recordingFirstFrameAtMs = recordingFirstFrameAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case clipId
        case shotId
        case status
        case durationMs
        case sizeBytes
        case sha256
        case width
        case height
        case fps
        case codec
        case errorMessage
        case recordingFirstFrameAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.clipId = try c.decode(String.self, forKey: .clipId)
        self.shotId = try c.decodeIfPresent(String.self, forKey: .shotId) ?? ""
        self.status = try c.decode(ShotCameraClipStatus.self, forKey: .status)
        self.durationMs = try c.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0
        self.sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        self.sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        self.width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        self.height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        self.fps = try c.decodeIfPresent(Double.self, forKey: .fps) ?? 0
        self.codec = try c.decodeIfPresent(String.self, forKey: .codec) ?? ""
        self.errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        self.recordingFirstFrameAtMs = try c.decodeIfPresent(Int64.self, forKey: .recordingFirstFrameAtMs)
    }
}

public struct ShotCameraPairCompleteRequest: Codable, Equatable, Hashable, Sendable {
    public let clientId: String
    public let clientAppId: String
    public let clientDeviceName: String
    public let pin: String

    public init(
        clientId: String,
        clientAppId: String = "",
        clientDeviceName: String = "",
        pin: String
    ) {
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientDeviceName = clientDeviceName
        self.pin = pin
    }
}

public struct ShotCameraPairRequest: Codable, Equatable, Hashable, Sendable {
    public let clientId: String
    public let clientAppId: String
    public let clientDeviceName: String

    public init(
        clientId: String,
        clientAppId: String = "",
        clientDeviceName: String = ""
    ) {
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientDeviceName = clientDeviceName
    }
}

public struct ShotCameraPairPollResponse: Codable, Equatable, Hashable, Sendable {
    public let pairSessionId: String
    public let status: String
    public let expiresInSeconds: Int
    public let authToken: String?
    public let serverId: String?
    public let deviceName: String?
    public let message: String?
    public let retryAfterSeconds: Int?

    public init(
        pairSessionId: String = "",
        status: String,
        expiresInSeconds: Int = 0,
        authToken: String? = nil,
        serverId: String? = nil,
        deviceName: String? = nil,
        message: String? = nil,
        retryAfterSeconds: Int? = nil
    ) {
        self.pairSessionId = pairSessionId
        self.status = status
        self.expiresInSeconds = expiresInSeconds
        self.authToken = authToken
        self.serverId = serverId
        self.deviceName = deviceName
        self.message = message
        self.retryAfterSeconds = retryAfterSeconds
    }
}

/// Non-secret metadata for a manually configured open developer camera on the private LAN.
/// Optional Bearer tokens are stored strictly in `ShotCameraSecretsStore`, never in this struct.
public struct ShotCameraManualEndpointConfig: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let host: String
    public let port: Int
    public let mode: ShotCameraCaptureMode
    public let hasBearerToken: Bool
    public let createdAtMs: Int64

    public init(
        id: String = "open-cam-\(UUID().uuidString.lowercased())",
        displayName: String,
        host: String,
        port: Int,
        mode: ShotCameraCaptureMode = .clip,
        hasBearerToken: Bool = false,
        createdAtMs: Int64 = 0
    ) {
        self.id = id
        self.displayName = displayName
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.mode = mode
        self.hasBearerToken = hasBearerToken
        self.createdAtMs = createdAtMs
    }
}

public struct ShotCameraDeleteClipResponse: Codable, Equatable, Hashable, Sendable {
    public let clipId: String
    public let deleted: Bool

    public init(clipId: String, deleted: Bool) {
        self.clipId = clipId
        self.deleted = deleted
    }
}

public struct ShotCameraErrorResponse: Codable, Equatable, Hashable, Sendable {
    public let error: String
    public let errorCode: String
    public let message: String
    public let serverTimeMs: Int64
    public let retryAfterSeconds: Int

    public init(
        error: String,
        message: String = "",
        serverTimeMs: Int64 = 0,
        retryAfterSeconds: Int = 0
    ) {
        self.error = error
        self.errorCode = error
        self.message = message
        self.serverTimeMs = serverTimeMs
        self.retryAfterSeconds = retryAfterSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case error
        case errorCode
        case message
        case serverTimeMs
        case retryAfterSeconds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let primary = try c.decodeIfPresent(String.self, forKey: .error)
        let secondary = try c.decodeIfPresent(String.self, forKey: .errorCode)
        let resolved = primary ?? secondary ?? ShotCameraProtocol.errInternal
        self.error = resolved
        self.errorCode = secondary ?? resolved
        self.message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        self.serverTimeMs = try c.decodeIfPresent(Int64.self, forKey: .serverTimeMs) ?? 0
        self.retryAfterSeconds = try c.decodeIfPresent(Int.self, forKey: .retryAfterSeconds) ?? 0
    }
}
