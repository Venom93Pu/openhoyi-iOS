import Foundation
import HoyiData

// MARK: - Strict LAN/Loopback Host Policy

/// Ensures `LanFullSyncClient` only ever transmits HMAC-signed sync requests to local LAN,
/// mDNS `.local`, or loopback hosts — never to public Internet addresses.
public enum LanFullSyncHostPolicy {
    public static func isAllowedHost(_ rawHost: String) -> Bool {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("@"),
              !trimmed.contains("?"),
              !trimmed.contains("#"),
              !trimmed.contains(" ") else {
            return false
        }

        let lower = trimmed.lowercased()
        if lower == "localhost" || lower == "::1" || lower == "[::1]" {
            return true
        }
        if lower.hasSuffix(".local"), lower.count > 6 {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.")
            return lower.unicodeScalars.allSatisfy { allowed.contains($0) }
        }

        // IPv4 check: loopback (127/8), RFC1918 (10/8, 172.16/12, 192.168/16), link-local (169.254/16)
        let octets = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }) {
            let b0 = UInt8(octets[0])!
            let b1 = UInt8(octets[1])!
            if b0 == 127 { return true }
            if b0 == 10 { return true }
            if b0 == 172 && (16...31).contains(b1) { return true }
            if b0 == 192 && b1 == 168 { return true }
            if b0 == 169 && b1 == 254 { return true }
            return false
        }

        // IPv6 private/link-local check (strip optional brackets & zone id)
        let unbracketed = lower.hasPrefix("[") && lower.hasSuffix("]")
            ? String(lower.dropFirst().dropLast())
            : lower
        let noZone = unbracketed.split(separator: "%", maxSplits: 1).first.map(String.init) ?? unbracketed
        if noZone.contains(":") {
            if noZone == "::1" { return true }
            if noZone.hasPrefix("fe80:") || noZone.hasPrefix("fc") || noZone.hasPrefix("fd") {
                return true
            }
        }
        return false
    }

    public static func makeURL(host: String, port: Int, path: String) throws -> URL {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAllowedHost(trimmed) else {
            throw LanFullSyncClientError.disallowedHost(trimmed)
        }
        guard (1...65_535).contains(port) else {
            throw LanFullSyncClientError.invalidPort(port)
        }
        let formattedHost: String
        if trimmed.contains(":"), !trimmed.hasPrefix("[") {
            formattedHost = "[\(trimmed)]"
        } else {
            formattedHost = trimmed
        }
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: "http://\(formattedHost):\(port)\(normalizedPath)") else {
            throw LanFullSyncClientError.disallowedHost(trimmed)
        }
        return url
    }
}

// MARK: - Client Errors

public enum LanFullSyncClientError: Error, Equatable, Sendable {
    case disallowedHost(String)
    case invalidPort(Int)
    case mockSandboxForbidden
    case extractionActive
    case unreachable(String)
    case unsupportedServer(String)
    case buildTypeMismatch(expected: String, actual: String)
    case unauthorized(String)
    case rateLimited(retryAfterSeconds: Int)
    case serverBusy(retryAfterSeconds: Int, message: String)
    case pairRejected(String)
    case pairExpired
    case checksumMismatch(String)
    case protocolError(statusCode: Int, code: String, message: String)
}

// MARK: - No-Redirect URLSession Delegate

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - LAN Full Sync HTTP Client

/// Ephemeral, no-redirect LAN HTTP client for pairing with an OpenHOYI host and running
/// bidirectional incremental full-device sync over `/v1/full-sync/*`.
public final class LanFullSyncClient: Sendable {
    private let session: URLSession
    private let delegate: NoRedirectSessionDelegate
    private let nowMs: @Sendable () -> Int64

    public init(
        requestTimeoutSeconds: TimeInterval = 20,
        resourceTimeoutSeconds: TimeInterval = 60,
        nowMs: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = requestTimeoutSeconds
        config.timeoutIntervalForResource = resourceTimeoutSeconds
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let del = NoRedirectSessionDelegate()
        self.delegate = del
        self.session = URLSession(configuration: config, delegate: del, delegateQueue: nil)
        self.nowMs = nowMs
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Discovery Probe & Pairing

    public func probeHello(
        host: String,
        port: Int,
        clientId: String
    ) async throws -> HelloResponse {
        let url = try LanFullSyncHostPolicy.makeURL(host: host, port: port, path: SyncProtocol.pathHello)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(String(SyncProtocol.protocolVersion), forHTTPHeaderField: SyncProtocol.headerProtocol)
        if !clientId.isEmpty {
            req.setValue(clientId, forHTTPHeaderField: SyncProtocol.headerClientId)
        }
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, body: data)
        }
        return try decodeDTO(HelloResponse.self, from: data)
    }

    public func pairWithPin(
        host: String,
        port: Int,
        clientId: String,
        clientAppId: String,
        clientVersionName: String,
        clientDeviceName: String,
        pin: String
    ) async throws -> PairResponse {
        let cleanedPin = pin.filter(\.isNumber)
        let payload = PairRequest(
            clientId: clientId,
            clientAppId: clientAppId,
            clientVersionName: clientVersionName,
            clientDeviceName: clientDeviceName,
            pin: cleanedPin
        )
        return try await sendPairRequest(host: host, port: port, payload: payload)
    }

    public func requestManualApproval(
        host: String,
        port: Int,
        clientId: String,
        clientAppId: String,
        clientVersionName: String,
        clientDeviceName: String
    ) async throws -> PairResponse {
        let payload = PairRequest(
            clientId: clientId,
            clientAppId: clientAppId,
            clientVersionName: clientVersionName,
            clientDeviceName: clientDeviceName,
            pin: nil
        )
        return try await sendPairRequest(host: host, port: port, payload: payload)
    }

    public func pollPairApproval(
        host: String,
        port: Int,
        clientId: String,
        pairSessionId: String
    ) async throws -> PairResponse {
        let url = try LanFullSyncHostPolicy.makeURL(host: host, port: port, path: SyncProtocol.pathPairPoll)
        let body = try SyncDTOCodec.encode(PairPollRequest(clientId: clientId, pairSessionId: pairSessionId))
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, body: data)
        }
        let decoded = try decodeDTO(PairResponse.self, from: data)
        if decoded.status == SyncProtocol.pairStatusRejected {
            throw LanFullSyncClientError.pairRejected(decoded.message ?? "主机拒绝了配对请求")
        }
        if decoded.status == SyncProtocol.pairStatusExpired {
            throw LanFullSyncClientError.pairExpired
        }
        return decoded
    }

    // MARK: - Full Bidirectional Incremental Sync

    public func synchronize(
        host: String,
        port: Int,
        clientId: String,
        authToken: String,
        sandbox: StorageSandbox,
        localDeviceId: String,
        expectedBuildType: String? = nil,
        syncAppearanceAndWallpaper: Bool,
        aiBridge: (any CloudDriveAiSyncBridge)? = nil,
        isExtractionActive: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (LanFullSyncProgress) async -> Void)? = nil
    ) async throws -> LanFullSyncRunSummary {
        guard sandbox.mode == .live else {
            throw LanFullSyncClientError.mockSandboxForbidden
        }
        guard !isExtractionActive() else {
            throw LanFullSyncClientError.extractionActive
        }
        guard !authToken.isEmpty else {
            throw LanFullSyncClientError.unauthorized("缺少同步配对凭证，请重新配对")
        }

        // 1. Probe host capability & pairing status
        await onProgress?(LanFullSyncProgress(phase: .connecting))
        let hello = try await probeHello(host: host, port: port, clientId: clientId)
        if let expectedBuildType, !expectedBuildType.isEmpty,
           !hello.serverBuildType.isEmpty,
           hello.serverBuildType != expectedBuildType {
            throw LanFullSyncClientError.buildTypeMismatch(expected: expectedBuildType, actual: hello.serverBuildType)
        }
        guard hello.capabilities.contains(LanFullSyncProtocol.capabilityFullSyncV1) else {
            throw LanFullSyncClientError.unsupportedServer("对方版本暂不支持全量局域网同步，请升级至最新版 OpenHOYI")
        }
        guard hello.pairedWithClient else {
            throw LanFullSyncClientError.unauthorized("主机已解除与本机的配对，请重新配对")
        }

        guard !isExtractionActive() else {
            throw LanFullSyncClientError.extractionActive
        }

        // 2. Publish client's latest local snapshot into client's private mirror
        await onProgress?(LanFullSyncProgress(phase: .indexing))
        let mirrorStore = LanFullSyncMirrorStore(sandbox: sandbox, nowMs: nowMs)
        try await mirrorStore.prepareMirrorDirectory()
        let engine = CloudDriveSyncEngine(
            sandbox: sandbox,
            deviceId: localDeviceId,
            aiBridge: aiBridge,
            nowMs: nowMs
        )
        do {
            _ = try await engine.publishLocalSnapshot(
                to: mirrorStore.mirrorRootURL,
                syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
                isExtractionActive: isExtractionActive
            )
        } catch CloudDriveSyncError.extractionActive {
            throw LanFullSyncClientError.extractionActive
        } catch CloudDriveSyncError.mockSandboxForbidden {
            throw LanFullSyncClientError.mockSandboxForbidden
        }

        // 3. Fetch host's fresh mirror index
        let indexReq = LanFullSyncIndexRequest(
            clientDeviceId: localDeviceId,
            syncAppearanceAndWallpaper: syncAppearanceAndWallpaper
        )
        let indexResp: LanFullSyncIndexResponse = try await postSignedJSON(
            host: host,
            port: port,
            path: LanFullSyncProtocol.pathIndex,
            clientId: clientId,
            authToken: authToken,
            payload: indexReq
        )

        let localFiles = try await mirrorStore.listFiles()
        let localByPath = Dictionary(uniqueKeysWithValues: localFiles.map { ($0.path, $0) })
        let remoteByPath = Dictionary(uniqueKeysWithValues: indexResp.files.map { ($0.path, $0) })

        let ownDevicePrefix = "\(CloudDriveSyncSpec.devicesDirectoryName)/\(localDeviceId)/"
        let hostDevicePrefix = "\(CloudDriveSyncSpec.devicesDirectoryName)/\(indexResp.deviceId)/"
        let assetsPrefix = "\(CloudDriveSyncSpec.assetsDirectoryName)/"

        // 4. Download missing or modified files from host (never overwrite client's own fresh device docs)
        let toDownload = indexResp.files.filter { entry in
            guard LanFullSyncPathValidator.isAllowed(entry.path) else { return false }
            if entry.path.hasPrefix(ownDevicePrefix) { return false }
            if !syncAppearanceAndWallpaper && entry.path.hasPrefix(assetsPrefix) { return false }
            return localByPath[entry.path]?.sha256 != entry.sha256
        }

        var filesDownloaded = 0
        var bytesDownloaded: Int64 = 0
        for (idx, entry) in toDownload.enumerated() {
            guard !isExtractionActive() else { throw LanFullSyncClientError.extractionActive }
            await onProgress?(LanFullSyncProgress(phase: .downloading, completedItems: idx, totalItems: toDownload.count))

            let (rawBytes, headerSha) = try await downloadSignedFile(
                host: host,
                port: port,
                path: entry.path,
                clientId: clientId,
                authToken: authToken
            )
            let actualSha = CloudDriveSyncSpec.sha256Hex(rawBytes)
            guard actualSha == entry.sha256 else {
                throw LanFullSyncClientError.checksumMismatch(entry.path)
            }
            if let headerSha, !headerSha.isEmpty, headerSha.lowercased() != actualSha {
                throw LanFullSyncClientError.checksumMismatch(entry.path)
            }
            try await mirrorStore.writeCompleteFile(
                relativePath: entry.path,
                data: rawBytes,
                expectedSha256: actualSha
            )
            filesDownloaded += 1
            bytesDownloaded += Int64(rawBytes.count)
        }

        // 5. Upload missing or modified local files to host in <=1.5 MiB raw chunks
        let toUpload = localFiles.filter { entry in
            guard LanFullSyncPathValidator.isAllowed(entry.path) else { return false }
            if entry.path.hasPrefix(hostDevicePrefix) { return false }
            if !syncAppearanceAndWallpaper && entry.path.hasPrefix(assetsPrefix) { return false }
            return remoteByPath[entry.path]?.sha256 != entry.sha256
        }

        var filesUploaded = 0
        var bytesUploaded: Int64 = 0
        var shotsUploaded = 0
        for (idx, entry) in toUpload.enumerated() {
            guard !isExtractionActive() else { throw LanFullSyncClientError.extractionActive }
            await onProgress?(LanFullSyncProgress(phase: .uploading, completedItems: idx, totalItems: toUpload.count))

            let (rawBytes, actualSha) = try await mirrorStore.readFile(relativePath: entry.path)
            try await uploadFileChunked(
                host: host,
                port: port,
                relativePath: entry.path,
                data: rawBytes,
                sha256: actualSha,
                clientId: clientId,
                authToken: authToken,
                isExtractionActive: isExtractionActive
            )
            filesUploaded += 1
            bytesUploaded += Int64(rawBytes.count)
            if entry.path.hasPrefix("\(CloudDriveSyncSpec.shotsDirectoryName)/") && entry.path.hasSuffix(".json") {
                shotsUploaded += 1
            }
        }

        // 6. Commit on host so host merges client's newly uploaded changes & updates host UI
        guard !isExtractionActive() else { throw LanFullSyncClientError.extractionActive }
        await onProgress?(LanFullSyncProgress(phase: .committing))
        let commitReq = LanFullSyncCommitRequest(
            clientDeviceId: localDeviceId,
            syncAppearanceAndWallpaper: syncAppearanceAndWallpaper
        )
        let commitResp: LanFullSyncCommitResponse = try await postSignedJSON(
            host: host,
            port: port,
            path: LanFullSyncProtocol.pathCommit,
            clientId: clientId,
            authToken: authToken,
            payload: commitReq
        )

        // 7. Merge locally on client against client's updated mirror
        guard !isExtractionActive() else { throw LanFullSyncClientError.extractionActive }
        await onProgress?(LanFullSyncProgress(phase: .mergingLocal))
        let localSummary: CloudDriveSyncSummary
        do {
            localSummary = try await engine.synchronize(
                syncRootURL: mirrorStore.mirrorRootURL,
                syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
                isExtractionActive: isExtractionActive
            )
        } catch CloudDriveSyncError.extractionActive {
            throw LanFullSyncClientError.extractionActive
        } catch CloudDriveSyncError.mockSandboxForbidden {
            throw LanFullSyncClientError.mockSandboxForbidden
        }

        return LanFullSyncRunSummary(
            filesDownloaded: filesDownloaded,
            filesUploaded: filesUploaded,
            bytesDownloaded: bytesDownloaded,
            bytesUploaded: bytesUploaded,
            shotsUploaded: shotsUploaded,
            shotsDownloaded: localSummary.shotsDownloaded,
            localSummary: localSummary,
            hostSummary: commitResp.summary,
            hostDeviceName: indexResp.deviceName.isEmpty ? hello.deviceName : indexResp.deviceName,
            syncedAtMs: localSummary.syncedAtMs > 0 ? localSummary.syncedAtMs : nowMs()
        )
    }

    // MARK: - Signed Transport Helpers

    private func sendPairRequest(
        host: String,
        port: Int,
        payload: PairRequest
    ) async throws -> PairResponse {
        let url = try LanFullSyncHostPolicy.makeURL(host: host, port: port, path: SyncProtocol.pathPairRequest)
        let body = try SyncDTOCodec.encode(payload)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await perform(req)

        if response.statusCode == 200 {
            return try decodeDTO(PairResponse.self, from: data)
        }
        if response.statusCode == 429 {
            let decoded = try? SyncDTOCodec.decode(PairResponse.self, from: data)
            let retry = decoded?.retryAfterSeconds ?? Int(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            throw LanFullSyncClientError.rateLimited(retryAfterSeconds: max(1, retry))
        }
        if response.statusCode == 403 {
            let decoded = try? SyncDTOCodec.decode(PairResponse.self, from: data)
            throw LanFullSyncClientError.pairRejected(decoded?.message ?? "配对码错误或已过期")
        }
        throw mapHTTPError(statusCode: response.statusCode, body: data)
    }

    private func uploadFileChunked(
        host: String,
        port: Int,
        relativePath: String,
        data: Data,
        sha256: String,
        clientId: String,
        authToken: String,
        isExtractionActive: @Sendable () -> Bool
    ) async throws {
        let uploadId = "up-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        let chunkSize = LanFullSyncProtocol.maxUploadChunkBytes
        let total = data.count

        if total == 0 {
            let req = LanFullSyncUploadRequest(
                uploadId: uploadId,
                path: relativePath,
                offset: 0,
                totalBytes: 0,
                sha256: sha256,
                isFinal: true,
                dataBase64: ""
            )
            let _: LanFullSyncUploadResponse = try await postSignedJSON(
                host: host,
                port: port,
                path: LanFullSyncProtocol.pathUpload,
                clientId: clientId,
                authToken: authToken,
                payload: req
            )
            return
        }

        var offset = 0
        while offset < total {
            guard !isExtractionActive() else { throw LanFullSyncClientError.extractionActive }
            let end = min(offset + chunkSize, total)
            let slice = data.subdata(in: offset..<end)
            let isFinal = end == total
            let req = LanFullSyncUploadRequest(
                uploadId: uploadId,
                path: relativePath,
                offset: offset,
                totalBytes: total,
                sha256: sha256,
                isFinal: isFinal,
                dataBase64: slice.base64EncodedString()
            )
            let _: LanFullSyncUploadResponse = try await postSignedJSON(
                host: host,
                port: port,
                path: LanFullSyncProtocol.pathUpload,
                clientId: clientId,
                authToken: authToken,
                payload: req
            )
            offset = end
        }
    }

    private func postSignedJSON<Req: Encodable, Resp: Decodable>(
        host: String,
        port: Int,
        path: String,
        clientId: String,
        authToken: String,
        payload: Req
    ) async throws -> Resp {
        let body = try SyncDTOCodec.encode(payload)
        let req = try buildSignedPostRequest(
            host: host,
            port: port,
            path: path,
            body: body,
            clientId: clientId,
            authToken: authToken
        )
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, body: data)
        }
        return try decodeDTO(Resp.self, from: data)
    }

    private func downloadSignedFile(
        host: String,
        port: Int,
        path relativePath: String,
        clientId: String,
        authToken: String
    ) async throws -> (data: Data, headerSha256: String?) {
        let body = try SyncDTOCodec.encode(LanFullSyncDownloadRequest(path: relativePath))
        let req = try buildSignedPostRequest(
            host: host,
            port: port,
            path: LanFullSyncProtocol.pathDownload,
            body: body,
            clientId: clientId,
            authToken: authToken
        )
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, body: data)
        }
        let headerSha = response.value(forHTTPHeaderField: LanFullSyncProtocol.headerFileSha256)
        return (data, headerSha)
    }

    private func buildSignedPostRequest(
        host: String,
        port: Int,
        path: String,
        body: Data,
        clientId: String,
        authToken: String
    ) throws -> URLRequest {
        let url = try LanFullSyncHostPolicy.makeURL(host: host, port: port, path: path)
        let ts = nowMs()
        let nonce = SyncSigner.generateNonceHex()
        let sig = SyncSigner.signRequest(
            authToken: authToken,
            method: "POST",
            path: path,
            timestampMs: ts,
            nonce: nonce,
            body: body
        )
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(String(SyncProtocol.protocolVersion), forHTTPHeaderField: SyncProtocol.headerProtocol)
        req.setValue(clientId, forHTTPHeaderField: SyncProtocol.headerClientId)
        req.setValue(String(ts), forHTTPHeaderField: SyncProtocol.headerTimestampMs)
        req.setValue(nonce, forHTTPHeaderField: SyncProtocol.headerNonce)
        req.setValue(sig, forHTTPHeaderField: SyncProtocol.headerSignature)
        return req
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LanFullSyncClientError.unreachable("无效的网络响应")
            }
            return (data, http)
        } catch let error as LanFullSyncClientError {
            throw error
        } catch {
            throw LanFullSyncClientError.unreachable(error.localizedDescription)
        }
    }

    private func decodeDTO<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try SyncDTOCodec.decode(type, from: data)
        } catch {
            throw LanFullSyncClientError.protocolError(
                statusCode: 200,
                code: "DECODE_ERROR",
                message: "无法解析主机返回的数据"
            )
        }
    }

    private func mapHTTPError(statusCode: Int, body: Data) -> LanFullSyncClientError {
        let env = try? SyncDTOCodec.decode(SyncErrorResponse.self, from: body)
        let code = env?.errorCode ?? "HTTP_\(statusCode)"
        let message = env?.message ?? ""
        let retry = env?.retryAfterSeconds ?? 0

        if statusCode == 401 {
            return .unauthorized(message.isEmpty ? "同步授权已失效，请重新配对" : message)
        }
        if statusCode == 429 {
            return .rateLimited(retryAfterSeconds: max(1, retry))
        }
        if statusCode == 503 {
            return .serverBusy(
                retryAfterSeconds: max(1, retry),
                message: message.isEmpty ? "主机当前忙碌或正在萃取，请稍后重试" : message
            )
        }
        if code == LanFullSyncProtocol.errChecksumMismatch {
            return .checksumMismatch(message)
        }
        if code == LanFullSyncProtocol.errMockForbidden {
            return .mockSandboxForbidden
        }
        return .protocolError(statusCode: statusCode, code: code, message: message)
    }
}
