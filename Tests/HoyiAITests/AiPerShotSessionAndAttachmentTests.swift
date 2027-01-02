import CryptoKit
import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import HoyiAI
import HoyiData
import HoyiDiagnostics
import HoyiSession

@Suite("v0.15.0 Per-Shot Encrypted Sessions, Synced Attachment Previews & Parallel Read-Only Tool Execution")
struct AiPerShotSessionAndAttachmentTests {
    private let baseNowMs: Int64 = 1_765_000_000_000

    // MARK: - Helpers & Test Doubles

    private final class AtomicBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value

        init(_ initial: Value) {
            self.value = initial
        }

        func get() -> Value {
            lock.withLock { value }
        }

        func set(_ newValue: Value) {
            lock.withLock { value = newValue }
        }

        @discardableResult
        func modify<R>(_ body: (inout Value) -> R) -> R {
            lock.withLock { body(&value) }
        }
    }

    private struct FakeWireAdapter: AiProviderWireAdapter {
        let protocolKind: AiProviderProtocol
        let handler: @Sendable (
            AiCanonicalTurnRequest,
            UInt64,
            @escaping @Sendable () -> Bool,
            @escaping @Sendable (AiStreamEvent) -> Void
        ) async throws -> AiCanonicalCompletion

        func buildURLRequest(for request: AiCanonicalTurnRequest) throws -> URLRequest {
            URLRequest(url: URL(string: "https://stub.invalid/v0150")!)
        }

        func streamTurn(
            _ request: AiCanonicalTurnRequest,
            expectedRevision: UInt64,
            sendPermit: @escaping @Sendable () -> Bool,
            onEvent: @escaping @Sendable (AiStreamEvent) -> Void
        ) async throws -> AiCanonicalCompletion {
            try await handler(request, expectedRevision, sendPermit, onEvent)
        }
    }

    /// Lock-backed `AiToolExecutor` (non-actor) so concurrent `withThrowingTaskGroup` invocations
    /// truly overlap without actor-queue serialization, while recording exact concurrency & ordering.
    private final class ConcurrentMeasuringToolExecutor: AiToolExecutor, @unchecked Sendable {
        private let lock = NSLock()
        private var currentInFlight = 0
        private var maxInFlight = 0
        private var inFlightByCallId: [String: Int] = [:]
        private var startEvents: [String] = []
        private var finishEvents: [String] = []
        private var earliestStartNs: UInt64?
        private var latestFinishNs: UInt64?
        private var sumOfToolDurationsNs: UInt64 = 0

        private let delayMsByCallId: [String: UInt64]
        private let responseProvider: (@Sendable (AiToolCall) -> AiToolResult)?

        init(
            delayMsByCallId: [String: UInt64] = [:],
            responseProvider: (@Sendable (AiToolCall) -> AiToolResult)? = nil
        ) {
            self.delayMsByCallId = delayMsByCallId
            self.responseProvider = responseProvider
        }

        func toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration] {
            AiToolRegistry.toolDeclarations(for: capabilities)
        }

        func beginTurn() async {}

        func execute(call: AiToolCall, context: AiToolExecutionContext) async -> AiToolResult {
            let startNs = DispatchTime.now().uptimeNanoseconds
            lock.withLock {
                currentInFlight += 1
                if currentInFlight > maxInFlight {
                    maxInFlight = currentInFlight
                }
                inFlightByCallId[call.id] = max(inFlightByCallId[call.id] ?? 0, currentInFlight)
                startEvents.append(call.id)
                if let existing = earliestStartNs {
                    earliestStartNs = min(existing, startNs)
                } else {
                    earliestStartNs = startNs
                }
            }

            let delayMs = delayMsByCallId[call.id] ?? 0
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }

            let finishNs = DispatchTime.now().uptimeNanoseconds
            lock.withLock {
                inFlightByCallId[call.id] = max(inFlightByCallId[call.id] ?? 0, currentInFlight)
                currentInFlight -= 1
                finishEvents.append(call.id)
                if let existing = latestFinishNs {
                    latestFinishNs = max(existing, finishNs)
                } else {
                    latestFinishNs = finishNs
                }
                if finishNs >= startNs {
                    sumOfToolDurationsNs &+= (finishNs - startNs)
                }
            }

            if let responseProvider {
                return responseProvider(call)
            }
            return AiToolResult(
                toolCallId: call.id,
                providerCallId: call.providerCallId,
                name: call.name,
                contentJSON: #"{"status":"ok","callId":"\#(call.id)","tool":"\#(call.name)","dataOnly":true}"#,
                isError: false
            )
        }

        func snapshotMetrics() -> (
            maxInFlight: Int,
            inFlightByCallId: [String: Int],
            startEvents: [String],
            finishEvents: [String],
            batchWallMs: Double,
            sumOfToolDurationsMs: Double
        ) {
            lock.withLock {
                let wallNs: UInt64
                if let s = earliestStartNs, let f = latestFinishNs, f >= s {
                    wallNs = f - s
                } else {
                    wallNs = 0
                }
                return (
                    maxInFlight,
                    inFlightByCallId,
                    startEvents,
                    finishEvents,
                    Double(wallNs) / 1_000_000.0,
                    Double(sumOfToolDurationsNs) / 1_000_000.0
                )
            }
        }
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-v0150-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private func makeDevice(label: String, mode: AppRuntimeMode = .live) throws -> (
        base: URL,
        sandbox: StorageSandbox,
        vault: InMemoryCredentialVault,
        keyStore: AiKeyStore,
        profileStore: AiProviderProfileStore,
        sessionStore: AiSessionStore,
        usageStore: AiUsageStore,
        transport: AiSafeTransport
    ) {
        let base = try makeTempDir(prefix: label)
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(vault: vault, preferencesDirectory: sandbox.preferencesDirectory)
        let profileStore = try AiProviderProfileStore(sandbox: sandbox, keyStore: keyStore)
        let sessionStore = AiSessionStore(sandbox: sandbox, keyStore: keyStore)
        let usageStore = AiUsageStore(sandbox: sandbox)
        let transport = AiSafeTransport(keyStore: keyStore)
        return (base, sandbox, vault, keyStore, profileStore, sessionStore, usageStore, transport)
    }

    /// Builds a structurally valid synthetic JPEG containing optional APP1 EXIF marker bytes and
    /// configurable payload padding, so `stripJpegMetadata` and `isValidJpegBytes` can be tested deterministically.
    private func makeSyntheticJpeg(exifPayload: String? = nil, scanPayloadSize: Int = 64) -> Data {
        var data = Data([0xFF, 0xD8]) // SOI
        // APP0 JFIF segment
        let jfifBody: [UInt8] = [0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00]
        let jfifLen = jfifBody.count + 2
        data.append(contentsOf: [0xFF, 0xE0, UInt8(jfifLen >> 8), UInt8(jfifLen & 0xFF)])
        data.append(contentsOf: jfifBody)
        // Optional APP1 EXIF segment (MUST be stripped on sync!)
        if let exifPayload {
            let exifBytes = Array("Exif\0\0\(exifPayload)".utf8)
            let exifLen = exifBytes.count + 2
            data.append(contentsOf: [0xFF, 0xE1, UInt8(exifLen >> 8), UInt8(exifLen & 0xFF)])
            data.append(contentsOf: exifBytes)
        }
        // Minimal SOS + scan payload + EOI
        data.append(contentsOf: [0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00])
        data.append(Data(repeating: 0x5A, count: max(1, scanPayloadSize)))
        data.append(contentsOf: [0xFF, 0xD9])
        return data
    }

    // MARK: - 1. AiSessionStore: Per-Shot Isolation, AAD Replay Protection & Multi-Profile Deletion

    @Test("AiSessionStore isolates global and per-shot slots, rejects AAD cross-replay, and deletes all profiles for a shot safely")
    func testSessionStorePerShotIsolationAadAndCleanup() async throws {
        let dev = try makeDevice(label: "store-iso", mode: .mock)
        defer { try? FileManager.default.removeItem(at: dev.base) }

        let dsProfile = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let claudeProfile = "claude-custom"
        let flashModel = AiDeepSeekModel.flash.rawValue
        let proModel = AiDeepSeekModel.v4Pro.rawValue
        let claudeModel = "claude-sonnet-4-20250514"

        let globalPayload = Data("global-chat-secret".utf8)
        let shotAFlashPayload = Data("shot-a-flash-history".utf8)
        let shotAProPayload = Data("shot-a-pro-history".utf8)
        let shotAClaudePayload = Data("shot-a-claude-history".utf8)
        let shotBFlashPayload = Data("shot-b-flash-history".utf8)

        // Save global + shot-a across 2 profiles & 3 models + shot-b.
        try await dev.sessionStore.save(payload: globalPayload, forProfileId: dsProfile, modelId: flashModel)
        try await dev.sessionStore.save(payload: shotAFlashPayload, forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-a")
        try await dev.sessionStore.save(payload: shotAProPayload, forProfileId: dsProfile, modelId: proModel, shotScopeId: "shot-a")
        try await dev.sessionStore.save(payload: shotAClaudePayload, forProfileId: claudeProfile, modelId: claudeModel, shotScopeId: "shot-a")
        try await dev.sessionStore.save(payload: shotBFlashPayload, forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-b")

        // Verify distinct filenames (`slot-*.v1` vs `shot-<16hex>-*.v1`).
        let globalURL = await dev.sessionStore.slotFileURL(forProfileId: dsProfile, modelId: flashModel)
        let shotAURL = await dev.sessionStore.slotFileURL(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-a")
        let shotBURL = await dev.sessionStore.slotFileURL(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-b")
        #expect(globalURL.lastPathComponent.hasPrefix("slot-"))
        #expect(shotAURL.lastPathComponent.hasPrefix("shot-"))
        #expect(shotBURL.lastPathComponent.hasPrefix("shot-"))
        #expect(globalURL != shotAURL)
        #expect(shotAURL != shotBURL)

        // Verify exact independent loads + hasSession + hasAnySession + listKnownSlots.
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: flashModel) == .loaded(globalPayload))
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-a") == .loaded(shotAFlashPayload))
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: proModel, shotScopeId: "shot-a") == .loaded(shotAProPayload))
        #expect(try await dev.sessionStore.load(forProfileId: claudeProfile, modelId: claudeModel, shotScopeId: "shot-a") == .loaded(shotAClaudePayload))
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-b") == .loaded(shotBFlashPayload))

        #expect(await dev.sessionStore.hasSession(forProfileId: dsProfile, modelId: flashModel) == true)
        #expect(await dev.sessionStore.hasSession(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-a") == true)
        #expect(await dev.sessionStore.hasSession(forProfileId: dsProfile, modelId: proModel, shotScopeId: "shot-b") == false)
        #expect(await dev.sessionStore.hasAnySession(forShotScopeId: "shot-a") == true)
        #expect(await dev.sessionStore.hasAnySession(forShotScopeId: "shot-b") == true)
        #expect(await dev.sessionStore.hasAnySession(forShotScopeId: "shot-missing") == false)

        let knownSlots = await dev.sessionStore.listKnownSlots()
        #expect(knownSlots.count == 5)
        #expect(knownSlots.contains(AiSessionSlotDescriptor(profileId: dsProfile, modelId: flashModel, shotScopeId: nil)))
        #expect(knownSlots.contains(AiSessionSlotDescriptor(profileId: claudeProfile, modelId: claudeModel, shotScopeId: "shot-a")))

        // Invalid shotScopeId (path traversal / slash / empty) rejected safely.
        for badShotId in ["../escape", "shot/sub", "", "shot with space"] {
            await #expect(throws: AiSessionStoreError.invalidProfileOrModel) {
                _ = try await dev.sessionStore.load(forProfileId: dsProfile, modelId: flashModel, shotScopeId: badShotId)
            }
            await #expect(throws: AiSessionStoreError.invalidProfileOrModel) {
                try await dev.sessionStore.save(payload: Data("x".utf8), forProfileId: dsProfile, modelId: flashModel, shotScopeId: badShotId)
            }
            #expect(await dev.sessionStore.hasTurnHeadroom(forProfileId: dsProfile, modelId: flashModel, shotScopeId: badShotId) == false)
            #expect(await dev.sessionStore.hasSession(forProfileId: dsProfile, modelId: flashModel, shotScopeId: badShotId) == false)
            #expect(await dev.sessionStore.hasAnySession(forShotScopeId: badShotId) == false)
        }

        // AAD cross-replay rejection:
        // 1) Copying shot-a ciphertext into shot-c slot MUST fail AES-GCM authentication!
        let shotACiphertext = try Data(contentsOf: shotAURL)
        let shotCURL = await dev.sessionStore.slotFileURL(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-c")
        #expect(DurableFileStore.writeAtomicDurable(data: shotACiphertext, to: shotCURL))
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-c") == .unreadable(.authenticationFailed))

        // 2) Copying shot-a ciphertext over a fresh global model slot MUST fail authentication!
        let globalProURL = await dev.sessionStore.slotFileURL(forProfileId: dsProfile, modelId: proModel)
        #expect(DurableFileStore.writeAtomicDurable(data: shotACiphertext, to: globalProURL))
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: proModel) == .unreadable(.authenticationFailed))

        // 3) Copying global ciphertext into shot-d MUST fail authentication!
        let globalCiphertext = try Data(contentsOf: globalURL)
        let shotDURL = await dev.sessionStore.slotFileURL(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-d")
        #expect(DurableFileStore.writeAtomicDurable(data: globalCiphertext, to: shotDURL))
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-d") == .unreadable(.authenticationFailed))

        // Create a preserved `.bak` archive for shot-a (by tampering & preserving a 4th slot) AND a symlink trap!
        let shotATempModel = "deepseek-temp"
        try await dev.sessionStore.save(payload: Data("to-be-corrupted".utf8), forProfileId: dsProfile, modelId: shotATempModel, shotScopeId: "shot-a")
        let shotATempURL = await dev.sessionStore.slotFileURL(forProfileId: dsProfile, modelId: shotATempModel, shotScopeId: "shot-a")
        var tampered = try Data(contentsOf: shotATempURL)
        tampered[tampered.count - 1] ^= 0xFF
        #expect(DurableFileStore.writeAtomicDurable(data: tampered, to: shotATempURL))
        let preservedBakURL = try await dev.sessionStore.preserveUnreadable(
            forProfileId: dsProfile,
            modelId: shotATempModel,
            shotScopeId: "shot-a",
            atMs: baseNowMs
        )
        #expect(FileManager.default.fileExists(atPath: preservedBakURL.path))
        #expect(preservedBakURL.lastPathComponent.hasPrefix("unreadable-shot-"))

        // Symlink trap matching `shot-<shotASlug>-*.v1` pointing to an external sentinel file.
        let sentinelURL = dev.base.appendingPathComponent("external-sentinel.txt")
        try Data("DO_NOT_DELETE".utf8).write(to: sentinelURL)
        let shotAPrefix = String(shotAURL.lastPathComponent.prefix("shot-".count + 17)) // "shot-<16hex>-"
        let symlinkTrapURL = await dev.sessionStore.sessionDirectory.appendingPathComponent("\(shotAPrefix)symlinktrap.v1")
        try FileManager.default.createSymbolicLink(at: symlinkTrapURL, withDestinationURL: sentinelURL)

        // Delete ALL sessions for "shot-a" across ALL profiles & models + its `.bak`!
        await dev.sessionStore.deleteSessions(forShotScopeId: "shot-a")

        #expect(await dev.sessionStore.hasAnySession(forShotScopeId: "shot-a") == false)
        #expect(await dev.sessionStore.hasSession(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-a") == false)
        #expect(await dev.sessionStore.hasSession(forProfileId: dsProfile, modelId: proModel, shotScopeId: "shot-a") == false)
        #expect(await dev.sessionStore.hasSession(forProfileId: claudeProfile, modelId: claudeModel, shotScopeId: "shot-a") == false)
        #expect(!FileManager.default.fileExists(atPath: preservedBakURL.path))

        // Sentinel behind symlink was NEVER touched or deleted!
        #expect(try Data(contentsOf: sentinelURL) == Data("DO_NOT_DELETE".utf8))

        // Global slot and "shot-b" remain 100% intact and readable!
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: flashModel) == .loaded(globalPayload))
        #expect(try await dev.sessionStore.load(forProfileId: dsProfile, modelId: flashModel, shotScopeId: "shot-b") == .loaded(shotBFlashPayload))
        #expect(await dev.sessionStore.hasAnySession(forShotScopeId: "shot-b") == true)
    }

    // MARK: - 2. AiTranscriptMessage Backward Compatibility + Full Per-Shot & Attachment Preview Sync

    @Test("AiTranscriptMessage decodes legacy JSON without attachmentPreviews and round-trips all attachment kinds")
    func testTranscriptMessageBackwardCompatibleDecodeAndRoundTrip() throws {
        // Legacy v0.14.0 JSON payload omitting `attachmentPreviews` completely.
        let legacyJSON = """
        {
          "actionCardPayloads": [],
          "attachmentCount": 1,
          "createdAtMs": 1765000000100,
          "curveCardIds": ["factory-v3-001"],
          "id": "legacy-row-1",
          "isPartial": false,
          "reasoningSummary": "前段流速略快",
          "role": "user",
          "text": "帮我看看这杯萃取",
          "toolCallCount": 0
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AiTranscriptMessage.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.id == "legacy-row-1")
        #expect(decodedLegacy.role == .user)
        #expect(decodedLegacy.text == "帮我看看这杯萃取")
        #expect(decodedLegacy.attachmentCount == 1)
        #expect(decodedLegacy.attachmentPreviews.isEmpty)

        // Legacy v0.14.0 PortableAiSessionRecord lacking `shotScopeId` & `syncedAttachmentPayloads`.
        let legacyRecordJSON = """
        {
          "compactedCount": 0,
          "messages": [],
          "modelId": "deepseek-flash",
          "profileId": "deepseek-official",
          "slotKey": "deepseek-official::deepseek-flash",
          "transcript": [],
          "updatedAtMs": 1765000000200,
          "updatedByDeviceId": "dev-old"
        }
        """
        let decodedLegacyRecord = try JSONDecoder().decode(PortableAiSessionRecord.self, from: Data(legacyRecordJSON.utf8))
        #expect(decodedLegacyRecord.shotScopeId == nil)
        #expect(decodedLegacyRecord.syncedAttachmentPayloads.isEmpty)
        #expect(decodedLegacyRecord.slotKey == "deepseek-official::deepseek-flash")

        // Round-trip all three attachment kinds with full metadata.
        let previews: [AiTranscriptAttachmentRef] = [
            AiTranscriptAttachmentRef(
                id: "att-contact-1",
                kind: .shotContactSheet,
                title: "无底 9 宫格关键帧",
                shotId: "shot-001",
                vaultKey: "vault-local-1",
                relativeMediaPath: "ai/synced_previews/att-contact-1.jpg",
                timelineCalibrated: true,
                shotElapsedMs: nil
            ),
            AiTranscriptAttachmentRef(
                id: "att-frame-2",
                kind: .shotDetailFrame,
                title: "14.2s 通道刺穿特写",
                shotId: "shot-001",
                vaultKey: nil,
                relativeMediaPath: "shot_media/shot-001/frame-14200.jpg",
                timelineCalibrated: true,
                shotElapsedMs: 14_200
            ),
            AiTranscriptAttachmentRef(
                id: "att-photo-3",
                kind: .userPhoto,
                title: "粉饼表面照片",
                shotId: nil,
                vaultKey: "vault-photo-3",
                relativeMediaPath: nil,
                timelineCalibrated: nil,
                shotElapsedMs: nil
            ),
        ]
        let row = AiTranscriptMessage(
            id: "row-with-previews",
            role: .user,
            text: "请结合无底视频和粉饼照片复盘",
            createdAtMs: baseNowMs,
            attachmentCount: 3,
            attachmentPreviews: previews
        )
        let encoded = try JSONEncoder().encode(row)
        let roundTripped = try JSONDecoder().decode(AiTranscriptMessage.self, from: encoded)
        #expect(roundTripped == row)
        #expect(roundTripped.attachmentPreviews.count == 3)
        #expect(roundTripped.attachmentPreviews[0].kind == .shotContactSheet)
        #expect(roundTripped.attachmentPreviews[1].shotElapsedMs == 14_200)
        #expect(roundTripped.attachmentPreviews[2].kind == .userPhoto)
    }

    @Test("PortableAiSessionSync syncs per-shot sessions and EXIF-stripped JPEG attachment previews across devices, and propagates per-shot deletion tombstones")
    func testPortableSyncPerShotSessionsAndViewableAttachmentPreviews() async throws {
        let devA = try makeDevice(label: "sync-shot-a", mode: .live)
        let devB = try makeDevice(label: "sync-shot-b", mode: .live)
        defer {
            try? FileManager.default.removeItem(at: devA.base)
            try? FileManager.default.removeItem(at: devB.base)
        }

        let pid = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let mid = AiDeepSeekModel.flash.rawValue
        let shotId = "shot-sync-42"

        _ = try devA.keyStore.save(apiKey: "sk-device-a-per-shot-secret-1111", forProfileId: pid)
        _ = try devB.keyStore.save(apiKey: "sk-device-b-per-shot-secret-2222", forProfileId: pid)

        // Create a local JPEG preview WITH embedded GPS/EXIF string on Device A.
        let exifSecret = "GPS_LAT_39_9042_CAMERA_SERIAL_XYZ987"
        let jpegWithExif = makeSyntheticJpeg(exifPayload: exifSecret, scanPayloadSize: 128)
        let previewId = "att-contact-shot42"
        let localRelPath = "ai/synced_previews/\(previewId).jpg"
        let localPreviewURL = try #require(PortableAiSessionSync.syncedPreviewFileURL(forAttachmentId: previewId, in: devA.sandbox))
        try FileManager.default.createDirectory(at: localPreviewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(DurableFileStore.writeAtomicDurable(data: jpegWithExif, to: localPreviewURL))

        // Save BOTH a global session AND a per-shot session with attachmentPreviews on Device A.
        let globalSnapA = AiChatSessionSnapshot(
            profileId: pid,
            modelId: mid,
            protocolHistory: try AiProtocolHistory(messages: [
                AiCanonicalMessage(role: .user, text: "全局豆子推荐"),
                AiCanonicalMessage(role: .assistant, text: "推荐浅烘埃塞水洗。"),
            ]),
            transcript: [
                AiTranscriptMessage(id: "g1", role: .user, text: "全局豆子推荐", createdAtMs: baseNowMs + 10),
                AiTranscriptMessage(id: "g2", role: .assistant, text: "推荐浅烘埃塞水洗。", createdAtMs: baseNowMs + 20),
            ],
            updatedAtMs: baseNowMs + 20
        )
        try await devA.sessionStore.save(payload: try globalSnapA.encodedData(), forProfileId: pid, modelId: mid)

        let previewRef = AiTranscriptAttachmentRef(
            id: previewId,
            kind: .shotContactSheet,
            title: "无底 9 宫格关键帧",
            shotId: shotId,
            vaultKey: "device-a-private-vault-key-999",
            relativeMediaPath: localRelPath,
            timelineCalibrated: true,
            shotElapsedMs: 7_400
        )
        let shotSnapA = AiChatSessionSnapshot(
            profileId: pid,
            modelId: mid,
            protocolHistory: try AiProtocolHistory(messages: [
                AiCanonicalMessage(role: .user, text: "深度复盘这杯 \(shotId)"),
                AiCanonicalMessage(role: .assistant, text: "7.4s 首滴平稳，14.2s 轻度通道。"),
            ]),
            transcript: [
                AiTranscriptMessage(
                    id: "s1",
                    role: .user,
                    text: "深度复盘这杯 \(shotId)",
                    createdAtMs: baseNowMs + 100,
                    attachmentCount: 1,
                    attachmentPreviews: [previewRef]
                ),
                AiTranscriptMessage(
                    id: "s2",
                    role: .assistant,
                    text: "7.4s 首滴平稳，14.2s 轻度通道。",
                    createdAtMs: baseNowMs + 200,
                    toolCallCount: 1
                ),
            ],
            updatedAtMs: baseNowMs + 200
        )
        try await devA.sessionStore.save(
            payload: try shotSnapA.encodedData(),
            forProfileId: pid,
            modelId: mid,
            shotScopeId: shotId
        )

        let syncA = PortableAiSessionSync(sandbox: devA.sandbox, sessionStore: devA.sessionStore, profileStore: devA.profileStore)
        let syncB = PortableAiSessionSync(sandbox: devB.sandbox, sessionStore: devB.sessionStore, profileStore: devB.profileStore)

        // Export from Device A (auto-discovers per-shot session via AiSessionStore.listKnownSlots!).
        let payloadA1 = try #require(await syncA.exportLocalPortablePayload(deviceId: "dev-a", nowMs: baseNowMs + 1_000))
        let rawPayloadText = try #require(String(data: payloadA1, encoding: .utf8))

        // Verify zero source vault keys, zero API keys, zero EXIF GPS/camera metadata in exported JSON!
        #expect(!rawPayloadText.contains("device-a-private-vault-key-999"))
        #expect(!rawPayloadText.contains("sk-device-a-per-shot-secret-1111"))
        #expect(!rawPayloadText.contains(exifSecret))
        #expect(!rawPayloadText.contains("base64Data"))

        let exportedDocA = try JSONDecoder().decode(PortableAiSyncDocument.self, from: payloadA1)
        #expect(exportedDocA.sessions.count == 2)
        let exportedShotRecord = try #require(exportedDocA.sessions.first(where: { $0.shotScopeId == shotId }))
        #expect(exportedShotRecord.slotKey == "\(pid)::\(mid)::shot::\(shotId)")
        #expect(exportedShotRecord.syncedAttachmentPayloads[previewId] != nil)
        #expect(exportedShotRecord.transcript.first?.attachmentPreviews.count == 1)
        #expect(exportedShotRecord.transcript.first?.attachmentPreviews.first?.vaultKey == nil)

        // Import on Device B -> re-encrypts BOTH global and per-shot sessions with Device B's keys,
        // and materializes the EXIF-stripped JPEG under `<sandboxB>/ai/synced_previews/<id>.jpg`!
        let importResultB = try await syncB.importMergedPortablePayloads(
            [payloadA1],
            localDeviceId: "dev-b",
            nowMs: baseNowMs + 1_500
        )
        #expect(importResultB.sessionsMerged == 2)
        #expect(importResultB.localChangesApplied == true)

        // Verify global session on Device B.
        guard case .loaded(let globalBytesB) = try await devB.sessionStore.load(forProfileId: pid, modelId: mid) else {
            Issue.record("Expected synced global session on Device B")
            return
        }
        let decodedGlobalB = try AiChatSessionSnapshot.decode(from: globalBytesB)
        #expect(decodedGlobalB.transcript.first?.text == "全局豆子推荐")

        // Verify per-shot session on Device B (decrypted with Device B's own master key + epoch + shot AAD!).
        guard case .loaded(let shotBytesB) = try await devB.sessionStore.load(
            forProfileId: pid,
            modelId: mid,
            shotScopeId: shotId
        ) else {
            Issue.record("Expected synced per-shot session on Device B")
            return
        }
        let decodedShotB = try AiChatSessionSnapshot.decode(from: shotBytesB)
        #expect(decodedShotB.transcript.count == 2)
        let importedRef = try #require(decodedShotB.transcript[0].attachmentPreviews.first)
        #expect(importedRef.id == previewId)
        #expect(importedRef.kind == .shotContactSheet)
        #expect(importedRef.title == "无底 9 宫格关键帧")
        #expect(importedRef.shotId == shotId)
        #expect(importedRef.vaultKey == nil)
        #expect(importedRef.relativeMediaPath == "ai/synced_previews/\(previewId).jpg")
        #expect(importedRef.timelineCalibrated == true)
        #expect(importedRef.shotElapsedMs == 7_400)

        // Verify materialized JPEG file on Device B exists, is valid JPEG, and has EXIF stripped!
        let materializedURLB = try #require(PortableAiSessionSync.syncedPreviewFileURL(forAttachmentId: previewId, in: devB.sandbox))
        let materializedBytesB = try Data(contentsOf: materializedURLB)
        #expect(PortableAiSessionSync.isValidJpegBytes(materializedBytesB))
        #expect(!String(decoding: materializedBytesB, as: UTF8.self).contains(exifSecret))

        // Verify deleting the per-shot session on Device B propagates a per-shot tombstone back to Device A
        // without touching the global session!
        await devB.sessionStore.deleteSessions(forShotScopeId: shotId)
        let payloadB2 = try #require(await syncB.exportLocalPortablePayload(deviceId: "dev-b", nowMs: baseNowMs + 5_000))
        let decodedDocB2 = try JSONDecoder().decode(PortableAiSyncDocument.self, from: payloadB2)
        #expect(decodedDocB2.sessionTombstones.contains(where: { $0.id == "\(pid)::\(mid)::shot::\(shotId)" }))

        _ = try await syncA.importMergedPortablePayloads([payloadA1, payloadB2], localDeviceId: "dev-a", nowMs: baseNowMs + 5_500)
        #expect(try await devA.sessionStore.load(forProfileId: pid, modelId: mid, shotScopeId: shotId) == .empty)
        #expect(try await devA.sessionStore.load(forProfileId: pid, modelId: mid) == .loaded(try globalSnapA.encodedData()))
    }

    // MARK: - 3. AiChatEngine: Per-Shot Session Switching + Attachment Previews Persistence

    @Test("AiChatEngine isolates global and per-shot conversations cleanly and persists attachmentPreviews")
    func testChatEnginePerShotSessionSwitchingAndAttachmentPreviews() async throws {
        let dev = try makeDevice(label: "engine-scope", mode: .mock)
        defer { try? FileManager.default.removeItem(at: dev.base) }

        let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { req, _, _, _ in
            let lastUser = req.messages.last(where: { $0.role == .user })?.text ?? ""
            return AiCanonicalCompletion(
                finishReason: .stop,
                text: "回复：\(lastUser)（历史消息数=\(req.messages.count)）"
            )
        }

        let engine = AiChatEngine(
            profileStore: dev.profileStore,
            keyStore: dev.keyStore,
            sessionStore: dev.sessionStore,
            usageStore: dev.usageStore,
            transport: dev.transport,
            toolExecutor: ConcurrentMeasuringToolExecutor(),
            adapterProvider: { _ in adapter }
        )

        // 1. Default global session (shotScopeId == nil).
        #expect(await engine.currentSessionScopeShotId() == nil)
        #expect(try await engine.loadActiveSession() == .empty)
        let globalTurn = try await engine.sendTurn(AiTurnInput(text: "全局问题 1"))
        #expect(globalTurn.session.transcript.count == 2)
        #expect(globalTurn.assistantMessage.text.contains("历史消息数=1"))

        // 2. Switch into per-shot session "shot-alpha" with attachmentPreviews.
        #expect(try await engine.loadActiveSession(shotScopeId: "shot-alpha") == .empty)
        #expect(await engine.currentSessionScopeShotId() == "shot-alpha")
        #expect(await engine.activeSessionScopeShotId == "shot-alpha")

        let alphaPreview = AiTranscriptAttachmentRef(
            id: "alpha-contact-1",
            kind: .shotContactSheet,
            title: "Alpha 9宫格",
            shotId: "shot-alpha",
            relativeMediaPath: "ai/synced_previews/alpha-contact-1.jpg",
            timelineCalibrated: true,
            shotElapsedMs: 8_500
        )
        let alphaTurn1 = try await engine.sendTurn(
            AiTurnInput(
                text: "分析 Alpha 这杯",
                selectedHistoryId: "shot-alpha",
                attachmentPreviews: [alphaPreview]
            )
        )
        #expect(alphaTurn1.session.transcript.count == 2)
        #expect(alphaTurn1.session.transcript[0].attachmentPreviews == [alphaPreview])
        // Independent protocol history: did NOT inherit global turn!
        #expect(alphaTurn1.assistantMessage.text.contains("历史消息数=1"))

        // 3. Switch into another per-shot session "shot-beta".
        #expect(try await engine.loadActiveSession(shotScopeId: "shot-beta") == .empty)
        #expect(await engine.currentSessionScopeShotId() == "shot-beta")
        let betaTurn1 = try await engine.sendTurn(AiTurnInput(text: "分析 Beta 这杯"))
        #expect(betaTurn1.session.transcript.count == 2)
        #expect(betaTurn1.assistantMessage.text.contains("历史消息数=1"))

        // 4. Switch back to "shot-alpha" -> restores Alpha's transcript & attachmentPreviews, continues history!
        let reloadedAlpha = try await engine.loadActiveSession(shotScopeId: "shot-alpha")
        guard case .ready(let alphaSnap) = reloadedAlpha else {
            Issue.record("Expected ready session for shot-alpha, got \(reloadedAlpha)")
            return
        }
        #expect(alphaSnap.transcript.count == 2)
        #expect(alphaSnap.transcript[0].attachmentPreviews == [alphaPreview])

        let alphaTurn2 = try await engine.sendTurn(AiTurnInput(text: "Alpha 追问"))
        #expect(alphaTurn2.session.transcript.count == 4)
        #expect(alphaTurn2.assistantMessage.text.contains("历史消息数=3"))

        // 5. Switch back to global (`nil`) -> global history untouched by shot-alpha & shot-beta!
        let reloadedGlobal = try await engine.loadActiveSession(shotScopeId: nil)
        guard case .ready(let globalSnap) = reloadedGlobal else {
            Issue.record("Expected ready global session, got \(reloadedGlobal)")
            return
        }
        #expect(globalSnap.transcript.count == 2)
        #expect(globalSnap.transcript[0].text == "全局问题 1")

        // 6. Clearing "shot-alpha" does NOT affect global or "shot-beta".
        try await engine.startNewSession(shotScopeId: "shot-alpha")
        #expect(try await engine.loadActiveSession(shotScopeId: "shot-alpha") == .empty)
        if case .ready(let betaSnap) = try await engine.loadActiveSession(shotScopeId: "shot-beta") {
            #expect(betaSnap.transcript.count == 2)
        } else {
            Issue.record("shot-beta must stay intact when shot-alpha is cleared")
        }
        if case .ready(let stillGlobal) = try await engine.loadActiveSession() {
            #expect(stillGlobal.transcript.count == 2)
        } else {
            Issue.record("global session must stay intact when shot-alpha is cleared")
        }
    }

    // MARK: - 4. P1-1 Parallel Read-Only Tool Batch Execution

    @Test("AiChatEngine executes consecutive read-only tool calls concurrently, preserves exact index order, and keeps proposals sequential")
    func testParallelReadOnlyToolBatchPreservesOrderAndRespectsSequentialProposals() async throws {
        let dev = try makeDevice(label: "parallel-tools", mode: .mock)
        defer { try? FileManager.default.removeItem(at: dev.base) }

        // Staggered async delays: serial sum = 140 + 50 + 110 + 30 = 330ms; parallel finishes around ~140ms,
        // and calls complete OUT OF ORDER (c3 -> c1 -> c2 -> c0) to prove strict index-order preservation!
        let delays: [String: UInt64] = [
            "c0": 140,
            "c1": 50,
            "c2": 110,
            "c3": 30,
        ]
        let toolExec = ConcurrentMeasuringToolExecutor(delayMsByCallId: delays)
        let round = AtomicBox<Int>(0)
        let capturedToolResultOrder = AtomicBox<[String]>([])

        let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { req, _, _, _ in
            let step = round.modify { v -> Int in v += 1; return v }
            if step == 1 {
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [
                        AiToolCall(id: "c0", name: "machine_context", argumentsJSON: "{}"),
                        AiToolCall(id: "c1", name: "curves", argumentsJSON: "{}"),
                        AiToolCall(id: "c2", name: "extraction_samples", argumentsJSON: #"{"shotId":"shot-1"}"#),
                        AiToolCall(id: "c3", name: "extraction_samples", argumentsJSON: #"{"shotId":"shot-2"}"#),
                    ]
                )
            }
            if let toolMsg = req.messages.last(where: { $0.role == .tool }) {
                capturedToolResultOrder.set(toolMsg.toolResults.map(\.toolCallId))
            }
            return AiCanonicalCompletion(finishReason: .stop, text: "并行只读分析完成。")
        }

        let engine = AiChatEngine(
            profileStore: dev.profileStore,
            keyStore: dev.keyStore,
            sessionStore: dev.sessionStore,
            usageStore: dev.usageStore,
            transport: dev.transport,
            toolExecutor: toolExec,
            adapterProvider: { _ in adapter }
        )

        let previewSnapshots = AtomicBox<[AiStreamPreview]>([])
        let outcome = try await engine.sendTurn(AiTurnInput(text: "并行对比两杯萃取")) { snap in
            previewSnapshots.modify { $0.append(snap) }
        }

        #expect(outcome.assistantMessage.text == "并行只读分析完成。")
        #expect(outcome.assistantMessage.toolCallCount == 4)

        // Exact original index order preserved in both `toolResults` and `AiStreamPreview.toolSteps`!
        #expect(capturedToolResultOrder.get() == ["c0", "c1", "c2", "c3"])
        let finalPreview = try #require(previewSnapshots.get().last)
        #expect(finalPreview.toolSteps.map(\.id) == ["c0", "c1", "c2", "c3"])
        #expect(finalPreview.toolSteps.allSatisfy { $0.isFinished && !$0.isError })

        // Scale-invariant, load-immune proof of real concurrency:
        // multiple calls overlapped in flight AND the batch wall window was strictly shorter than
        // the sum of individual tool durations (immune to host CPU saturation & disk/crypto overhead).
        let metrics = toolExec.snapshotMetrics()
        #expect(metrics.maxInFlight >= 2)
        #expect(metrics.sumOfToolDurationsMs > 0)
        #expect(metrics.batchWallMs < metrics.sumOfToolDurationsMs)

        // Now verify mixed batch: [read0, read1, propose_custom_curve, read2, read3]
        // Proposal MUST execute strictly sequentially (in-flight == 1) AFTER read0/read1 finish and BEFORE read2/read3 start!
        let mixedExec = ConcurrentMeasuringToolExecutor(delayMsByCallId: [
            "r0": 60,
            "r1": 60,
            "p0": 40,
            "r2": 60,
            "r3": 60,
        ])
        let mixedRound = AtomicBox<Int>(0)
        let mixedResultOrder = AtomicBox<[String]>([])
        let mixedAdapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { req, _, _, _ in
            let step = mixedRound.modify { v -> Int in v += 1; return v }
            if step == 1 {
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [
                        AiToolCall(id: "r0", name: "shot_review_dossier", argumentsJSON: #"{"shotId":"shot-1"}"#),
                        AiToolCall(id: "r1", name: "bean_inventory", argumentsJSON: "{}"),
                        AiToolCall(id: "p0", name: "propose_custom_curve", argumentsJSON: #"{"name":"新曲线"}"#),
                        AiToolCall(id: "r2", name: "curves", argumentsJSON: "{}"),
                        AiToolCall(id: "r3", name: "machine_context", argumentsJSON: "{}"),
                    ]
                )
            }
            if let toolMsg = req.messages.last(where: { $0.role == .tool }) {
                mixedResultOrder.set(toolMsg.toolResults.map(\.toolCallId))
            }
            return AiCanonicalCompletion(finishReason: .stop, text: "混合批次执行完成。")
        }

        let mixedEngine = AiChatEngine(
            profileStore: dev.profileStore,
            keyStore: dev.keyStore,
            sessionStore: dev.sessionStore,
            usageStore: dev.usageStore,
            transport: dev.transport,
            toolExecutor: mixedExec,
            adapterProvider: { _ in mixedAdapter }
        )
        let mixedOutcome = try await mixedEngine.sendTurn(AiTurnInput(text: "先查后提案再查"))
        #expect(mixedOutcome.assistantMessage.text == "混合批次执行完成。")
        #expect(mixedResultOrder.get() == ["r0", "r1", "p0", "r2", "r3"])

        let mixedMetrics = mixedExec.snapshotMetrics()
        #expect(mixedMetrics.inFlightByCallId["p0"] == 1)
        let p0StartIdx = try #require(mixedMetrics.startEvents.firstIndex(of: "p0"))
        let p0FinishIdx = try #require(mixedMetrics.finishEvents.firstIndex(of: "p0"))
        let r0FinishIdx = try #require(mixedMetrics.finishEvents.firstIndex(of: "r0"))
        let r1FinishIdx = try #require(mixedMetrics.finishEvents.firstIndex(of: "r1"))
        let r2StartIdx = try #require(mixedMetrics.startEvents.firstIndex(of: "r2"))
        let r3StartIdx = try #require(mixedMetrics.startEvents.firstIndex(of: "r3"))
        #expect(r0FinishIdx < p0FinishIdx && r1FinishIdx < p0FinishIdx)
        #expect(p0StartIdx < r2StartIdx && p0StartIdx < r3StartIdx)
        // Verify p0 strictly did not overlap with any other call (finished before r2/r3 started).
        #expect(mixedMetrics.startEvents[..<p0StartIdx].contains("r0"))
        #expect(mixedMetrics.startEvents[..<p0StartIdx].contains("r1"))
        #expect(!mixedMetrics.startEvents[..<p0StartIdx].contains("r2"))
        #expect(!mixedMetrics.startEvents[..<p0StartIdx].contains("r3"))
    }

    @Test("PortableAiSessionSync rejects non-JPEG/oversized/traversal attachment payloads and trims oldest previews first under budget")
    func testSyncedPreviewSecurityValidationAndOldestFirstBudgetTrimming() async throws {
        let devB = try makeDevice(label: "sync-sec-b", mode: .live)
        defer { try? FileManager.default.removeItem(at: devB.base) }

        let pid = AiProviderPresetCatalog.builtInDeepSeekProfileId
        let mid = AiDeepSeekModel.flash.rawValue
        let validJpeg = makeSyntheticJpeg(exifPayload: "EXIF_DROP_ME", scanPayloadSize: 32)
        let oversizedJpeg = makeSyntheticJpeg(scanPayloadSize: PortableAiSessionSync.maxImportPreviewImageBytes + 1_024)
        let fakePng = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let maliciousRecord = PortableAiSessionRecord(
            profileId: pid,
            modelId: mid,
            shotScopeId: "shot-sec-1",
            updatedAtMs: baseNowMs + 500,
            updatedByDeviceId: "dev-peer",
            messages: [PortableAiCanonicalMessage(role: .user, text: "检查安全附件")],
            transcript: [
                AiTranscriptMessage(
                    id: "sec-row-1",
                    role: .user,
                    text: "检查安全附件",
                    createdAtMs: baseNowMs + 500,
                    attachmentCount: 4,
                    attachmentPreviews: [
                        AiTranscriptAttachmentRef(id: "ok-jpeg", kind: .userPhoto, title: "合法图"),
                        AiTranscriptAttachmentRef(id: "bad-png", kind: .userPhoto, title: "伪装 PNG"),
                        AiTranscriptAttachmentRef(id: "too-big", kind: .userPhoto, title: "超限大图"),
                        AiTranscriptAttachmentRef(id: "../escape", kind: .userPhoto, title: "路径穿越"),
                    ]
                ),
            ],
            syncedAttachmentPayloads: [
                "ok-jpeg": validJpeg.base64EncodedString(),
                "bad-png": fakePng.base64EncodedString(),
                "too-big": oversizedJpeg.base64EncodedString(),
                "../escape": validJpeg.base64EncodedString(),
            ]
        )
        let doc = PortableAiSyncDocument(
            deviceId: "dev-peer",
            updatedAtMs: baseNowMs + 500,
            sessions: [maliciousRecord]
        )
        let payload = try JSONEncoder().encode(doc)

        let syncB = PortableAiSessionSync(sandbox: devB.sandbox, sessionStore: devB.sessionStore, profileStore: devB.profileStore)
        _ = try await syncB.importMergedPortablePayloads([payload], localDeviceId: "dev-b", nowMs: baseNowMs + 600)

        guard case .loaded(let bytes) = try await devB.sessionStore.load(
            forProfileId: pid,
            modelId: mid,
            shotScopeId: "shot-sec-1"
        ) else {
            Issue.record("Expected imported shot-sec-1 session")
            return
        }
        let decoded = try AiChatSessionSnapshot.decode(from: bytes)
        let refs = decoded.transcript[0].attachmentPreviews
        // Path-traversal ID dropped completely; only ok-jpeg materialized; bad-png & too-big NOT written!
        #expect(!refs.contains(where: { $0.id == "../escape" }))
        let okRef = try #require(refs.first(where: { $0.id == "ok-jpeg" }))
        #expect(okRef.relativeMediaPath == "ai/synced_previews/ok-jpeg.jpg")
        #expect(refs.first(where: { $0.id == "bad-png" })?.relativeMediaPath == nil)
        #expect(refs.first(where: { $0.id == "too-big" })?.relativeMediaPath == nil)
        #expect(!FileManager.default.fileExists(atPath: devB.sandbox.aiDirectory.appendingPathComponent("escape.jpg").path))

        // Verify oldest-first budget trimming drops older image payload while preserving newer image payload!
        let olderPayload = String(repeating: "A", count: 800)
        let newerPayload = String(repeating: "B", count: 800)
        let oldSession = PortableAiSessionRecord(
            profileId: pid,
            modelId: mid,
            shotScopeId: "shot-old",
            updatedAtMs: baseNowMs + 100,
            updatedByDeviceId: "dev-a",
            transcript: [
                AiTranscriptMessage(
                    id: "old-row",
                    role: .user,
                    text: "旧图",
                    createdAtMs: baseNowMs + 100,
                    attachmentPreviews: [AiTranscriptAttachmentRef(id: "img-old", kind: .userPhoto, title: "旧")]
                ),
            ],
            syncedAttachmentPayloads: ["img-old": olderPayload]
        )
        let newSession = PortableAiSessionRecord(
            profileId: pid,
            modelId: mid,
            shotScopeId: "shot-new",
            updatedAtMs: baseNowMs + 900,
            updatedByDeviceId: "dev-a",
            transcript: [
                AiTranscriptMessage(
                    id: "new-row",
                    role: .user,
                    text: "新图",
                    createdAtMs: baseNowMs + 900,
                    attachmentPreviews: [AiTranscriptAttachmentRef(id: "img-new", kind: .userPhoto, title: "新")]
                ),
            ],
            syncedAttachmentPayloads: ["img-new": newerPayload]
        )
        let encoder = JSONEncoder()
        let fullSize = try encoder.encode([oldSession, newSession]).count
        let trimmed = PortableAiSessionSync.trimOldestAttachmentPayloadsToFit(
            sessions: [oldSession, newSession],
            maxBytes: fullSize - 400
        ) { try encoder.encode($0) }
        #expect(trimmed[0].syncedAttachmentPayloads["img-old"] == nil)
        #expect(trimmed[1].syncedAttachmentPayloads["img-new"] == newerPayload)
    }

    @Test("AiChatEngine enforces per-turn tool budget gracefully mid-parallel-batch and finalizes with empty tools")
    func testParallelBatchBudgetExhaustionFinalizesGracefully() async throws {
        let dev = try makeDevice(label: "parallel-budget", mode: .mock)
        defer { try? FileManager.default.removeItem(at: dev.base) }

        let toolExec = ConcurrentMeasuringToolExecutor(delayMsByCallId: ["b0": 40, "b1": 40, "b2": 40])
        let round = AtomicBox<Int>(0)
        let sawEmptyToolsOnFinalPass = AtomicBox<Bool>(false)
        let capturedResults = AtomicBox<[AiToolResult]>([])

        let adapter = FakeWireAdapter(protocolKind: .deepseekOfficial) { req, _, _, _ in
            let step = round.modify { v -> Int in v += 1; return v }
            if step == 1 {
                return AiCanonicalCompletion(
                    finishReason: .toolCalls,
                    text: "",
                    toolCalls: [
                        AiToolCall(id: "b0", name: "machine_context", argumentsJSON: "{}"),
                        AiToolCall(id: "b1", name: "curves", argumentsJSON: "{}"),
                        AiToolCall(id: "b2", name: "bean_inventory", argumentsJSON: "{}"),
                    ]
                )
            }
            if req.tools.isEmpty {
                sawEmptyToolsOnFinalPass.set(true)
            }
            if let toolMsg = req.messages.last(where: { $0.role == .tool }) {
                capturedResults.set(toolMsg.toolResults)
            }
            return AiCanonicalCompletion(finishReason: .stop, text: "已按已采集证据输出最终结论。")
        }

        let engine = AiChatEngine(
            profileStore: dev.profileStore,
            keyStore: dev.keyStore,
            sessionStore: dev.sessionStore,
            usageStore: dev.usageStore,
            transport: dev.transport,
            toolExecutor: toolExec,
            budgetConfiguration: AiRequestBudgetConfiguration(maxToolCalls: 2),
            adapterProvider: { _ in adapter }
        )

        let outcome = try await engine.sendTurn(AiTurnInput(text: "受限预算并行查询"))
        #expect(outcome.assistantMessage.text == "已按已采集证据输出最终结论。")
        #expect(sawEmptyToolsOnFinalPass.get() == true)
        let res = capturedResults.get()
        #expect(res.map(\.toolCallId) == ["b0", "b1", "b2"])
        #expect(!res[0].contentJSON.contains("tool_budget_reached"))
        #expect(!res[1].contentJSON.contains("tool_budget_reached"))
        #expect(res[2].contentJSON.contains("tool_budget_reached"))
        #expect(toolExec.snapshotMetrics().startEvents.count == 2)
    }
}
