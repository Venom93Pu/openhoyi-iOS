import Foundation
import HoyiAI
import HoyiData
import HoyiNetwork
import Observation

// MARK: - Persisted Non-Secret LAN Full Sync Settings

enum LanFullSyncOutcome: String, Codable, Equatable, Sendable {
    case none
    case success
    case offline
    case unauthorized
    case pausedMock
    case pausedBrewing
    case failed
}

struct LanFullSyncPairedHost: Codable, Equatable, Sendable {
    var serverId: String
    var deviceName: String
    var host: String
    var port: Int
    var buildType: String
    var pairedAtMs: Int64

    var displayTitle: String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host : trimmed
    }

    var endpointDisplay: String {
        "\(host):\(port)"
    }
}

struct LanFullSyncSettings: Codable, Equatable, Sendable {
    var autoSyncEnabled: Bool = true
    var syncAppearanceAndWallpaper: Bool = true
    var hostAllowsAppearanceSync: Bool = true
    var pairedHost: LanFullSyncPairedHost? = nil
    var lastSyncAtMs: Int64? = nil
    var lastOutcome: LanFullSyncOutcome = .none
    var lastError: String? = nil
    var lastSummary: LanFullSyncRunSummary? = nil
}

enum LanFullSyncRunResult: Equatable, Sendable {
    case pausedMock
    case pausedBrewing
    case skippedUnpaired
    case skippedDisabled
    case skippedBusy
    case offline
    case unauthorized(String)
    case succeeded(LanFullSyncRunSummary)
    case failed(String)
}

/// One-shot sheet launch payload (either user tapped "连接主机" or scanned `openhoyi://sync-pair?...`).
struct LanFullSyncPairLaunchRequest: Identifiable, Equatable, Sendable {
    let id: String
    let prefill: SyncPairingQRPayload?

    init(id: String = UUID().uuidString.lowercased(), prefill: SyncPairingQRPayload? = nil) {
        self.id = id
        self.prefill = prefill
    }
}

/// Thread-safe lock-protected busy flag shared between `@MainActor` `AppShellStore` and
/// off-actor `LanFullSyncHostBridge` so host-side HTTP requests always respect active extractions.
final class LanFullSyncBusyFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var busy: Bool

    init(initial: Bool = false) {
        self.busy = initial
    }

    func set(_ value: Bool) {
        lock.withLock { busy = value }
    }

    func get() -> Bool {
        lock.withLock { busy }
    }
}

// MARK: - `@MainActor` LAN Full Sync Coordinator

/// Coordinates LAN Full Cross-Device Incremental Sync (`_openhoyi-sync._tcp`, `full_sync_v1`):
/// - Stores client HMAC tokens strictly inside `CredentialVault` (Keychain in `.live`, in-memory in `.mock`),
///   never in `UserDefaults`, backup ZIPs, or sync payloads.
/// - Discovers nearby OpenHOYI hosts via `LanSyncPeerBrowser` and auto-refreshes a paired host's IP/port
///   whenever router DHCP changes.
/// - Runs 4-second debounced auto-sync on launch, foreground return, post-shot settlement, and local edits,
///   quietly noting offline state when away from home Wi-Fi without intrusive alerts.
@MainActor
@Observable
final class LanFullSyncCoordinator {
    static let localChangeDebounceNanoseconds: UInt64 = 4_000_000_000 // 4 seconds
    private static let tokenKeyPrefix = "lan_full_sync.client_token."

    private let userDefaults: UserDefaults
    private let settingsKey: String
    @ObservationIgnored private let client = LanFullSyncClient()
    @ObservationIgnored private let peerBrowser = LanSyncPeerBrowser()
    @ObservationIgnored private var debounceTask: Task<Void, Never>?

    private(set) var settings: LanFullSyncSettings
    private(set) var discoveredHosts: [DiscoveredLanSyncHost] = []
    private(set) var isBrowsingPeers: Bool = false
    private(set) var browserPermissionDenied: Bool = false
    private(set) var isSyncing: Bool = false
    private(set) var syncProgress: LanFullSyncProgress? = nil
    private(set) var hasPendingDeferredSync: Bool = false
    private(set) var lastRunResult: LanFullSyncRunResult? = nil

    var pairedHost: LanFullSyncPairedHost? {
        settings.pairedHost
    }

    var isPaired: Bool {
        settings.pairedHost != nil
    }

    var canAutoSync: Bool {
        settings.pairedHost != nil && settings.autoSyncEnabled
    }

    init(
        userDefaults: UserDefaults = .standard,
        namespace: String = "live"
    ) {
        self.userDefaults = userDefaults
        self.settingsKey = "openhoyi.lanfullsync.settings.\(namespace)"

        if let data = userDefaults.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(LanFullSyncSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = LanFullSyncSettings()
            persistSettings()
        }
    }

    // MARK: - Settings Toggles

    func setAutoSyncEnabled(_ enabled: Bool) {
        settings.autoSyncEnabled = enabled
        persistSettings()
    }

    func setSyncAppearanceAndWallpaper(_ enabled: Bool) {
        settings.syncAppearanceAndWallpaper = enabled
        persistSettings()
    }

    func setHostAllowsAppearanceSync(_ enabled: Bool) {
        settings.hostAllowsAppearanceSync = enabled
        persistSettings()
    }

    func markDeferredSyncNeeded() {
        hasPendingDeferredSync = true
    }

    func clearDeferredSyncFlag() {
        hasPendingDeferredSync = false
    }

    func cancelDebouncedSync() {
        debounceTask?.cancel()
        debounceTask = nil
    }

    func scheduleDebouncedSync(
        reason: String,
        action: @escaping @MainActor () async -> Void
    ) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.localChangeDebounceNanoseconds)
            guard !Task.isCancelled, self != nil else { return }
            await action()
        }
    }

    // MARK: - Bonjour Peer Discovery & Automatic DHCP IP Refresh

    func startDiscovery(
        excludeServerId: String?,
        expectedBuildType: String?
    ) {
        isBrowsingPeers = true
        browserPermissionDenied = false
        let browser = self.peerBrowser
        Task { [weak self, browser] in
            await browser.start(
                excludeServerId: excludeServerId,
                expectedBuildType: expectedBuildType,
                onHostsChanged: { [weak self] hosts in
                    await MainActor.run { [weak self] in
                        self?.applyDiscoveredHosts(hosts)
                    }
                },
                onPermissionDeniedChanged: { [weak self] denied in
                    await MainActor.run { [weak self] in
                        self?.browserPermissionDenied = denied
                    }
                }
            )
        }
    }

    func stopDiscovery() {
        isBrowsingPeers = false
        let browser = self.peerBrowser
        Task {
            await browser.stop()
        }
    }

    private func applyDiscoveredHosts(_ hosts: [DiscoveredLanSyncHost]) {
        discoveredHosts = hosts
        // Auto-refresh saved paired host's LAN IP/port/name if router DHCP reassigned it.
        guard var current = settings.pairedHost, !current.serverId.isEmpty else { return }
        guard let matched = hosts.first(where: { $0.serverId == current.serverId }) else { return }

        var changed = false
        if let resolvedHost = matched.host, !resolvedHost.isEmpty, resolvedHost != current.host {
            current.host = resolvedHost
            changed = true
        }
        if let resolvedPort = matched.port, resolvedPort > 0, Int(resolvedPort) != current.port {
            current.port = Int(resolvedPort)
            changed = true
        }
        let freshName = matched.displayTitle
        if !freshName.isEmpty && freshName != current.deviceName {
            current.deviceName = freshName
            changed = true
        }
        if changed {
            settings.pairedHost = current
            persistSettings()
        }
    }

    // MARK: - Pairing Flows (6-Digit PIN & Host-Side Manual Approval)

    func pairWithPin(
        host: String,
        port: Int,
        pin: String,
        clientId: String,
        clientAppId: String,
        clientVersionName: String,
        clientDeviceName: String,
        expectedBuildType: String,
        credentialVault: any CredentialVault
    ) async throws -> LanFullSyncPairedHost {
        let hello = try await validateHostBeforePairing(
            host: host,
            port: port,
            clientId: clientId,
            expectedBuildType: expectedBuildType
        )
        let response = try await client.pairWithPin(
            host: host,
            port: port,
            clientId: clientId,
            clientAppId: clientAppId,
            clientVersionName: clientVersionName,
            clientDeviceName: clientDeviceName,
            pin: pin
        )
        guard response.status == SyncProtocol.pairStatusApproved,
              let token = response.authToken, !token.isEmpty else {
            throw LanFullSyncClientError.pairRejected(response.message ?? "配对码错误或已过期")
        }
        return try persistPairedHost(
            hello: hello,
            host: host,
            port: port,
            authToken: token,
            credentialVault: credentialVault
        )
    }

    func requestManualApproval(
        host: String,
        port: Int,
        clientId: String,
        clientAppId: String,
        clientVersionName: String,
        clientDeviceName: String,
        expectedBuildType: String
    ) async throws -> (pairSessionId: String, hello: HelloResponse, expiresInSeconds: Int) {
        let hello = try await validateHostBeforePairing(
            host: host,
            port: port,
            clientId: clientId,
            expectedBuildType: expectedBuildType
        )
        let response = try await client.requestManualApproval(
            host: host,
            port: port,
            clientId: clientId,
            clientAppId: clientAppId,
            clientVersionName: clientVersionName,
            clientDeviceName: clientDeviceName
        )
        guard !response.pairSessionId.isEmpty else {
            throw LanFullSyncClientError.protocolError(
                statusCode: 200,
                code: "EMPTY_PAIR_SESSION",
                message: "主机未返回配对会话编号"
            )
        }
        return (response.pairSessionId, hello, max(10, response.expiresInSeconds))
    }

    func pollManualApproval(
        host: String,
        port: Int,
        clientId: String,
        pairSessionId: String,
        hello: HelloResponse,
        credentialVault: any CredentialVault
    ) async throws -> LanFullSyncPairedHost? {
        let response = try await client.pollPairApproval(
            host: host,
            port: port,
            clientId: clientId,
            pairSessionId: pairSessionId
        )
        if response.status == SyncProtocol.pairStatusApproved {
            guard let token = response.authToken, !token.isEmpty else {
                throw LanFullSyncClientError.pairExpired
            }
            return try persistPairedHost(
                hello: hello,
                host: host,
                port: port,
                authToken: token,
                credentialVault: credentialVault
            )
        }
        return nil
    }

    func unpair(credentialVault: any CredentialVault) {
        cancelDebouncedSync()
        if let serverId = settings.pairedHost?.serverId, !serverId.isEmpty {
            try? credentialVault.delete(key: Self.vaultKey(for: serverId))
        }
        settings.pairedHost = nil
        settings.lastOutcome = .none
        settings.lastError = nil
        settings.lastSummary = nil
        settings.lastSyncAtMs = nil
        hasPendingDeferredSync = false
        lastRunResult = nil
        persistSettings()
    }

    // MARK: - Bidirectional Incremental Sync Execution

    @discardableResult
    func runSync(
        runtimeMode: AppRuntimeMode,
        sandbox: StorageSandbox,
        localDeviceId: String,
        expectedBuildType: String,
        credentialVault: any CredentialVault,
        isManual: Bool,
        isExtractionActiveOrBusy: @escaping @Sendable () -> Bool,
        aiBridge: (any CloudDriveAiSyncBridge)?
    ) async -> LanFullSyncRunResult {
        guard runtimeMode == .live, sandbox.mode == .live else {
            settings.lastOutcome = .pausedMock
            persistSettings()
            let res = LanFullSyncRunResult.pausedMock
            lastRunResult = res
            return res
        }
        guard let target = settings.pairedHost else {
            let res = LanFullSyncRunResult.skippedUnpaired
            lastRunResult = res
            return res
        }
        if !isManual && !settings.autoSyncEnabled {
            let res = LanFullSyncRunResult.skippedDisabled
            lastRunResult = res
            return res
        }
        guard !isSyncing else {
            let res = LanFullSyncRunResult.skippedBusy
            lastRunResult = res
            return res
        }
        guard !isExtractionActiveOrBusy() else {
            hasPendingDeferredSync = true
            settings.lastOutcome = .pausedBrewing
            persistSettings()
            let res = LanFullSyncRunResult.pausedBrewing
            lastRunResult = res
            return res
        }

        let tokenKey = Self.vaultKey(for: target.serverId)
        guard let authToken = (try? credentialVault.readString(key: tokenKey)) ?? nil,
              !authToken.isEmpty else {
            settings.lastOutcome = .unauthorized
            settings.lastError = "本地配对凭证已缺失，请重新配对"
            persistSettings()
            let res = LanFullSyncRunResult.unauthorized("本地配对凭证已缺失，请重新配对")
            lastRunResult = res
            return res
        }

        isSyncing = true
        syncProgress = LanFullSyncProgress(phase: .connecting)
        defer {
            isSyncing = false
            syncProgress = nil
        }

        let clientRef = self.client
        let syncAppearance = settings.syncAppearanceAndWallpaper

        do {
            let summary = try await clientRef.synchronize(
                host: target.host,
                port: target.port,
                clientId: localDeviceId,
                authToken: authToken,
                sandbox: sandbox,
                localDeviceId: localDeviceId,
                expectedBuildType: expectedBuildType,
                syncAppearanceAndWallpaper: syncAppearance,
                aiBridge: aiBridge,
                isExtractionActive: isExtractionActiveOrBusy,
                onProgress: { [weak self] progress in
                    await MainActor.run { [weak self] in
                        self?.syncProgress = progress
                    }
                }
            )
            hasPendingDeferredSync = false
            if !summary.hostDeviceName.isEmpty && settings.pairedHost?.serverId == target.serverId {
                settings.pairedHost?.deviceName = summary.hostDeviceName
            }
            settings.lastSyncAtMs = summary.syncedAtMs
            settings.lastOutcome = .success
            settings.lastError = nil
            settings.lastSummary = summary
            persistSettings()
            let res = LanFullSyncRunResult.succeeded(summary)
            lastRunResult = res
            return res
        } catch LanFullSyncClientError.extractionActive {
            hasPendingDeferredSync = true
            settings.lastOutcome = .pausedBrewing
            persistSettings()
            let res = LanFullSyncRunResult.pausedBrewing
            lastRunResult = res
            return res
        } catch LanFullSyncClientError.serverBusy(_, let msg) {
            hasPendingDeferredSync = true
            settings.lastOutcome = .pausedBrewing
            settings.lastError = msg
            persistSettings()
            let res = LanFullSyncRunResult.pausedBrewing
            lastRunResult = res
            return res
        } catch LanFullSyncClientError.unreachable {
            // Away from home Wi-Fi or host app closed: stay calm & quiet.
            settings.lastOutcome = .offline
            settings.lastError = nil
            persistSettings()
            let res = LanFullSyncRunResult.offline
            lastRunResult = res
            return res
        } catch LanFullSyncClientError.unauthorized(let msg) {
            settings.lastOutcome = .unauthorized
            settings.lastError = msg
            persistSettings()
            let res = LanFullSyncRunResult.unauthorized(msg)
            lastRunResult = res
            return res
        } catch LanFullSyncClientError.mockSandboxForbidden {
            settings.lastOutcome = .pausedMock
            persistSettings()
            let res = LanFullSyncRunResult.pausedMock
            lastRunResult = res
            return res
        } catch {
            let msg = Self.userFacingErrorMessage(for: error, zh: true)
            settings.lastOutcome = .failed
            settings.lastError = msg
            persistSettings()
            let res = LanFullSyncRunResult.failed(msg)
            lastRunResult = res
            return res
        }
    }

    // MARK: - Private Helpers

    private func validateHostBeforePairing(
        host: String,
        port: Int,
        clientId: String,
        expectedBuildType: String
    ) async throws -> HelloResponse {
        let hello = try await client.probeHello(host: host, port: port, clientId: clientId)
        if !hello.serverBuildType.isEmpty && hello.serverBuildType != expectedBuildType {
            throw LanFullSyncClientError.buildTypeMismatch(expected: expectedBuildType, actual: hello.serverBuildType)
        }
        guard hello.capabilities.contains(LanFullSyncProtocol.capabilityFullSyncV1) else {
            throw LanFullSyncClientError.unsupportedServer("对方版本暂不支持全量局域网同步，请升级至最新版 OpenHOYI")
        }
        return hello
    }

    private func persistPairedHost(
        hello: HelloResponse,
        host: String,
        port: Int,
        authToken: String,
        credentialVault: any CredentialVault
    ) throws -> LanFullSyncPairedHost {
        let previousServerId = settings.pairedHost?.serverId
        let serverId = hello.serverId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !serverId.isEmpty else {
            throw LanFullSyncClientError.protocolError(
                statusCode: 200,
                code: "EMPTY_SERVER_ID",
                message: "主机未返回设备标识"
            )
        }

        try credentialVault.writeString(authToken, forKey: Self.vaultKey(for: serverId))
        if let previousServerId, previousServerId != serverId {
            try? credentialVault.delete(key: Self.vaultKey(for: previousServerId))
        }

        let paired = LanFullSyncPairedHost(
            serverId: serverId,
            deviceName: hello.deviceName.isEmpty ? host : hello.deviceName,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            buildType: hello.serverBuildType,
            pairedAtMs: BeanClock.defaultEpochMs()
        )
        settings.pairedHost = paired
        settings.autoSyncEnabled = true
        settings.lastOutcome = .none
        settings.lastError = nil
        persistSettings()
        return paired
    }

    private static func vaultKey(for serverId: String) -> String {
        "\(tokenKeyPrefix)\(serverId)"
    }

    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            userDefaults.set(data, forKey: settingsKey)
        }
    }

    static func userFacingErrorMessage(for error: Error, zh: Bool) -> String {
        if let clientErr = error as? LanFullSyncClientError {
            switch clientErr {
            case .disallowedHost:
                return zh ? "仅支持连接同一局域网内的设备地址" : "Only local LAN addresses are allowed"
            case .invalidPort:
                return zh ? "端口号无效（需在 1–65535 之间）" : "Invalid port number (must be 1–65535)"
            case .mockSandboxForbidden:
                return zh ? "模拟沙盒下已暂停局域网全量同步" : "LAN full sync is paused in Demo Sandbox"
            case .extractionActive:
                return zh ? "当前正在萃取中，同步已自动延后" : "Extraction in progress; sync deferred"
            case .unreachable:
                return zh
                    ? "无法连接到主机，请确认两台设备在同一 Wi-Fi 且主机已开启局域网同步"
                    : "Cannot reach host. Ensure both devices share the same Wi-Fi and the host is active"
            case .unsupportedServer(let msg):
                return zh ? msg : "Host does not support LAN Full Sync. Please update OpenHOYI on the host."
            case .buildTypeMismatch:
                return zh ? "两端处于不同的运行环境（正式版与模拟沙盒不可互通）" : "Devices are in different modes (Live vs Demo Sandbox)."
            case .unauthorized(let msg):
                return zh ? msg : "Pairing authorization expired or was revoked. Please pair again."
            case .rateLimited(let sec):
                return zh ? "配对尝试过于频繁，请在 \(sec) 秒后重试" : "Too many attempts. Try again in \(sec)s."
            case .serverBusy(_, let msg):
                return zh ? msg : "Host is currently busy or brewing. Try again shortly."
            case .pairRejected:
                return zh ? "配对未通过：请检查 6 位配对码是否正确或已刷新" : "Pairing rejected: verify the 6-digit PIN."
            case .pairExpired:
                return zh ? "配对请求已过期，请重新发起" : "Pairing request expired. Please try again."
            case .checksumMismatch:
                return zh ? "同步文件校验不一致，请重新点击同步" : "File verification mismatch. Please sync again."
            case .protocolError(_, _, let msg):
                return msg.isEmpty
                    ? (zh ? "局域网同步请求未完成，请稍后重试" : "LAN sync request failed. Please try again.")
                    : msg
            }
        }
        return error.localizedDescription
    }
}
