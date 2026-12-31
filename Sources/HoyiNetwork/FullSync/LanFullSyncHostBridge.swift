import Foundation
import HoyiData

/// Host-side bridge backing the 4 `/v1/full-sync/*` HTTP endpoints on `BeanShelfSyncServerHost`.
///
/// Reuses `CloudDriveSyncEngine` and `LanFullSyncMirrorStore` so both LAN peers share the exact
/// same deterministic merge, tombstone, and zero-secret boundaries as iCloud Drive sync.
public actor LanFullSyncHostBridge: LanFullSyncServerDelegate {
    public let sandbox: StorageSandbox
    public let deviceId: String
    public let mirrorStore: LanFullSyncMirrorStore

    private let deviceNameProvider: @Sendable () async -> String
    private let hostAllowsAppearanceSync: @Sendable () async -> Bool
    private let isExtractionActive: @Sendable () -> Bool
    private let aiBridgeProvider: @Sendable () async -> (any CloudDriveAiSyncBridge)?
    private let onHostStoresMutated: (@Sendable (CloudDriveSyncSummary) async -> Void)?
    private let nowMs: @Sendable () -> Int64

    public init(
        sandbox: StorageSandbox,
        deviceId: String,
        deviceNameProvider: @escaping @Sendable () async -> String,
        hostAllowsAppearanceSync: @escaping @Sendable () async -> Bool = { true },
        isExtractionActive: @escaping @Sendable () -> Bool = { false },
        aiBridgeProvider: @escaping @Sendable () async -> (any CloudDriveAiSyncBridge)? = { nil },
        onHostStoresMutated: (@Sendable (CloudDriveSyncSummary) async -> Void)? = nil,
        nowMs: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        self.sandbox = sandbox
        self.deviceId = deviceId
        self.mirrorStore = LanFullSyncMirrorStore(sandbox: sandbox, nowMs: nowMs)
        self.deviceNameProvider = deviceNameProvider
        self.hostAllowsAppearanceSync = hostAllowsAppearanceSync
        self.isExtractionActive = isExtractionActive
        self.aiBridgeProvider = aiBridgeProvider
        self.onHostStoresMutated = onHostStoresMutated
        self.nowMs = nowMs
    }

    public func buildIndex(
        clientId: String,
        request: LanFullSyncIndexRequest
    ) async throws -> LanFullSyncIndexResponse {
        try guardLiveAndIdle()
        guard CloudDriveSyncSpec.isValidDeviceId(request.clientDeviceId) else {
            throw LanFullSyncServerError.badRequest("Invalid clientDeviceId")
        }

        let hostAllowsAppearance = await hostAllowsAppearanceSync()
        let effectiveAppearance = request.syncAppearanceAndWallpaper && hostAllowsAppearance
        let aiBridge = await aiBridgeProvider()
        do {
            try await mirrorStore.prepareMirrorDirectory()
            let engine = CloudDriveSyncEngine(
                sandbox: sandbox,
                deviceId: deviceId,
                aiBridge: aiBridge,
                nowMs: nowMs
            )
            _ = try await engine.publishLocalSnapshot(
                to: mirrorStore.mirrorRootURL,
                syncAppearanceAndWallpaper: effectiveAppearance,
                isExtractionActive: isExtractionActive
            )
            let files = try await mirrorStore.listFiles()
            let displayName = await deviceNameProvider()
            return LanFullSyncIndexResponse(
                schemaVersion: CloudDriveSyncSpec.schemaVersion,
                deviceId: deviceId,
                deviceName: displayName,
                files: files
            )
        } catch {
            throw mapError(error)
        }
    }

    public func readFile(
        clientId: String,
        relativePath: String
    ) async throws -> (data: Data, sha256: String) {
        guard sandbox.mode == .live else {
            throw LanFullSyncServerError.mockSandboxForbidden
        }
        guard LanFullSyncPathValidator.isAllowed(relativePath) else {
            throw LanFullSyncServerError.badRequest("Disallowed sync path")
        }
        do {
            return try await mirrorStore.readFile(relativePath: relativePath)
        } catch {
            throw mapError(error)
        }
    }

    public func receiveUploadChunk(
        clientId: String,
        request: LanFullSyncUploadRequest
    ) async throws -> LanFullSyncUploadResponse {
        try guardLiveAndIdle()
        guard LanFullSyncPathValidator.isValidUploadId(request.uploadId) else {
            throw LanFullSyncServerError.badRequest("Invalid uploadId")
        }
        guard LanFullSyncPathValidator.isAllowed(request.path) else {
            throw LanFullSyncServerError.badRequest("Disallowed sync path")
        }
        guard let chunkData = Data(base64Encoded: request.dataBase64) else {
            throw LanFullSyncServerError.badRequest("Invalid Base64 chunk payload")
        }
        guard chunkData.count <= LanFullSyncProtocol.maxUploadChunkBytes else {
            throw LanFullSyncServerError.payloadTooLarge("Chunk exceeds maximum size")
        }

        do {
            let committed = try await mirrorStore.appendUploadChunk(
                uploadId: request.uploadId,
                relativePath: request.path,
                offset: request.offset,
                totalBytes: request.totalBytes,
                expectedSha256: request.sha256,
                isFinal: request.isFinal,
                chunkData: chunkData
            )
            return LanFullSyncUploadResponse(
                uploadId: request.uploadId,
                path: request.path,
                receivedBytes: request.offset + chunkData.count,
                committed: committed
            )
        } catch {
            throw mapError(error)
        }
    }

    public func commit(
        clientId: String,
        request: LanFullSyncCommitRequest
    ) async throws -> LanFullSyncCommitResponse {
        try guardLiveAndIdle()
        guard CloudDriveSyncSpec.isValidDeviceId(request.clientDeviceId) else {
            throw LanFullSyncServerError.badRequest("Invalid clientDeviceId")
        }

        let hostAllowsAppearance = await hostAllowsAppearanceSync()
        let effectiveAppearance = request.syncAppearanceAndWallpaper && hostAllowsAppearance
        let aiBridge = await aiBridgeProvider()
        do {
            try await mirrorStore.prepareMirrorDirectory()
            let engine = CloudDriveSyncEngine(
                sandbox: sandbox,
                deviceId: deviceId,
                aiBridge: aiBridge,
                nowMs: nowMs
            )
            let summary = try await engine.synchronize(
                syncRootURL: mirrorStore.mirrorRootURL,
                syncAppearanceAndWallpaper: effectiveAppearance,
                isExtractionActive: isExtractionActive
            )
            if summary.localChangesApplied {
                await onHostStoresMutated?(summary)
            }
            return LanFullSyncCommitResponse(summary: summary)
        } catch {
            throw mapError(error)
        }
    }

    public func resetTransientUploads() async {
        await mirrorStore.clearStaging()
    }

    // MARK: - Guards & Error Mapping

    private func guardLiveAndIdle() throws {
        guard sandbox.mode == .live else {
            throw LanFullSyncServerError.mockSandboxForbidden
        }
        guard !isExtractionActive() else {
            throw LanFullSyncServerError.extractionActive
        }
    }

    private func mapError(_ error: Error) -> LanFullSyncServerError {
        if let serverError = error as? LanFullSyncServerError {
            return serverError
        }
        if let syncError = error as? CloudDriveSyncError {
            switch syncError {
            case .mockSandboxForbidden:
                return .mockSandboxForbidden
            case .extractionActive:
                return .extractionActive
            case .invalidDeviceId(let msg), .pathTraversalDetected(let msg), .symlinkDetected(let msg), .corruptedPayload(let msg):
                return .badRequest(msg)
            case .unsupportedSchemaVersion(let ver):
                return .badRequest("Unsupported schema version \(ver)")
            case .notADirectory(let msg), .permissionLost(let msg), .downloadTimeout(let msg), .ioError(let msg):
                return .internalError(msg)
            }
        }
        if let mirrorError = error as? LanFullSyncMirrorError {
            switch mirrorError {
            case .mockSandboxForbidden:
                return .mockSandboxForbidden
            case .invalidRelativePath(let msg), .symlinkDetected(let msg), .invalidUploadId(let msg):
                return .badRequest(msg)
            case .chunkOffsetMismatch(let expected, let actual):
                return .badRequest("Chunk offset mismatch (expected \(expected), got \(actual))")
            case .totalBytesMismatch(let expected, let actual):
                return .badRequest("Total bytes mismatch (expected \(expected), got \(actual))")
            case .payloadTooLarge(let path, let maxBytes):
                return .payloadTooLarge("\(path) exceeds limit \(maxBytes)")
            case .fileNotFound(let path):
                return .notFound(path)
            case .checksumMismatch(let path):
                return .checksumMismatch("SHA-256 mismatch for \(path)")
            case .ioError(let msg):
                return .internalError(msg)
            }
        }
        return .internalError(error.localizedDescription)
    }
}
