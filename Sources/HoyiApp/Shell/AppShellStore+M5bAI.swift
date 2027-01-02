import CryptoKit
import Foundation
import HoyiAI
import HoyiData
import HoyiDiagnostics
import HoyiPresentation
import HoyiProtocol
import HoyiSession
#if canImport(Darwin)
import Darwin
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - AppShellStore M5b HOYI.AI Lifecycle, Routing & Read-Only Bridge

/// In-memory lossless undo token held per applied AI direct-action card (never serialized to disk;
/// cleared automatically on new session, profile switch, backup restore, and sandbox switch).
enum AiDirectActionUndoToken: Sendable {
    case stockAdjust(BeanLifecycleOps.StockAdjustUndo)
    case beanLifecycle(BeanLifecycleOps.LifecycleUndo)
    case defaultBean(BeanLifecycleOps.DefaultBeanUndo)
    case beanPreparation(BeanLifecycleOps.PreparationUndo)
    case shotCleanup(BeanLifecycleOps.ShotCleanupUndo)
    case curveMeta(before: CustomCurveDocument, after: CustomCurveDocument)
    case curveDeleteCurve(CustomCurveStore.Deletion)
    case curveDeleteSequence(CurveSequenceStore.Deletion)
    case presetSlot(slot: Int, previousCurveId: String?)
}

extension AppShellStore {
    // MARK: - UI Convenience Projections

    var isAiMockMode: Bool {
        aiCoordinator?.isMockMode ?? (runtimeMode == .mock)
    }

    var aiActiveProfile: AiProviderProfile? {
        aiCoordinator?.activeProfile
    }

    var aiReasoningEffort: AiReasoningEffort {
        aiCoordinator?.reasoningEffort ?? .defaultEffort
    }

    var aiExtractionReviewDotState: AiExtractionReviewDotState {
        aiCoordinator?.extractionReviewDotState ?? .hidden
    }

    var aiBackgroundActivityState: AiBackgroundActivityState {
        aiCoordinator?.backgroundActivityState ?? .idle
    }

    func handleAiScenePhaseChange(isActive: Bool, isBackground: Bool) {
        aiCoordinator?.handleScenePhaseChange(isActive: isActive, isBackground: isBackground)
    }

    var aiCompletionReviewTicket: CompletionShotReviewTicket? {
        aiCoordinator?.completionReviewTicket
    }

    var aiCompletionReviewResult: ShotReviewResult? {
        aiCoordinator?.completionReviewResult
    }

    // MARK: - Single-Point Sheet Routing & Deep-Analysis Entry Points

    /// Fast O(1) lookup backed by `AppAiCoordinator`'s in-memory `perShotAiSessionIds` cache
    /// (refreshed on bootstrap, after turns, after session clear, after shot delete, and after sync).
    func hasPerShotAiSession(shotId: String) -> Bool {
        aiCoordinator?.hasPerShotAiSession(shotId: shotId) ?? false
    }

    /// Switches HOYI.AI into `shotId`'s independent encrypted session, sets focused shot context,
    /// opens the AI workbench, and only auto-sends the deep-review prompt when `autoPromptIfEmpty == true`
    /// AND the shot session has no existing transcript yet; otherwise opens straight into the existing
    /// conversation so the user can keep chatting cleanly.
    func openPerShotAiSession(shotId: String, autoPromptIfEmpty: Bool = false) {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return }
        let sessionExists = hasPerShotAiSession(shotId: shotId)
        let shouldPrompt = autoPromptIfEmpty && !sessionExists
        let prompt = shouldPrompt ? buildShotDeepAnalysisPrompt(forShotId: shotId) : nil
        openAiWorkbench(
            contextShotId: shotId,
            completionShotId: nil,
            initialSection: .chat,
            initialPrompt: prompt,
            sessionScopeShotId: shotId,
            autoSendPromptIfEmpty: shouldPrompt
        )
        if !sessionExists {
            Task { @MainActor [weak self] in
                _ = await self?.aiCoordinator?.prepareShotVisualAttachments(
                    forShotId: shotId,
                    resetDismissed: true
                )
            }
        }
    }

    /// Loads the shot's local cached 3×3 bottomless keyframe sheet or cross-device synced preview JPEG
    /// for 1-tap full-screen lightbox viewing from History.
    func loadLatestShotContactSheetLightboxItem(forShotId shotId: String) -> AiImagePreviewLightboxItem? {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return nil }

        let imageData: Data? = {
            if let sheetURL = (shotCaptureCoordinator?.mediaStore ?? shotMediaStore)?.keyframeSheetURL(forShotId: shotId),
               let localSheet = Self.readRegularFileNoSymlink(at: sheetURL, maxBytes: 4 * 1024 * 1024),
               !localSheet.isEmpty {
                return localSheet
            }
            if let transcript = aiCoordinator?.transcript {
                for message in transcript.reversed() {
                    if let ref = message.attachmentPreviews.last(where: { $0.shotId == shotId && $0.kind == .shotContactSheet }),
                       let data = loadShotAttachmentPreviewImageData(ref: ref),
                       !data.isEmpty {
                        return data
                    }
                }
            }
            let slug = Self.shotAttachmentSlug(forShotId: shotId)
            return Self.findLatestSyncedContactSheetPreview(
                forShotSlug: slug,
                in: sandbox
            )
        }()

        guard let imageData, !imageData.isEmpty else { return nil }
        let entry = historyEntries.first(where: { $0.id == shotId })
        let curveName = entry.flatMap { resolveCurveDisplayName(for: $0.curveId) }
        let title = language == .chinese ? "无底萃取 3×3 关键帧" : "Bottomless 3×3 Keyframes"
        let subtitle: String? = {
            if let curveName, let weightH = entry?.weightHundredthsGram, weightH > 0 {
                return "\(curveName) · \(String(format: "%.1fg", Double(weightH) / 100.0))"
            }
            return curveName
        }()
        return AiImagePreviewLightboxItem(
            id: "contact_sheet_\(shotId)",
            title: title,
            subtitle: subtitle,
            imageData: imageData,
            shotId: shotId
        )
    }

    /// Deletes all encrypted per-shot AI session slots belonging to a removed shot and refreshes the cache.
    func cleanupPerShotAiSession(forShotId shotId: String) async {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return }
        await aiCoordinator?.deletePerShotSessions(forShotId: shotId)
    }

    func openAiWorkbench(
        contextShotId: String? = nil,
        completionShotId: String? = nil,
        initialSection: AiWorkbenchSheetRequest.InitialSection = .chat,
        initialPrompt: String? = nil,
        sessionScopeShotId: String? = nil,
        autoSendPromptIfEmpty: Bool = false
    ) {
        let validContext = contextShotId.flatMap { ExtractionSamplesProjection.isValidShotId($0) ? $0 : nil }
        let validCompletion = completionShotId.flatMap { ExtractionSamplesProjection.isValidShotId($0) ? $0 : nil }
        let validSessionScope = sessionScopeShotId.flatMap { ExtractionSamplesProjection.isValidShotId($0) ? $0 : nil }
        let explicitShotScope = validSessionScope ?? validContext ?? validCompletion
        if explicitShotScope != nil || aiCoordinator?.isStreaming != true {
            aiCoordinator?.setContextShotScope(explicitShotScope)
        }
        aiCoordinator?.setWorkbenchPresented(true)
        activeAiWorkbenchRequest = AiWorkbenchSheetRequest(
            contextShotId: validContext ?? validSessionScope,
            completionShotId: validCompletion,
            initialSection: initialSection,
            initialPrompt: initialPrompt,
            sessionScopeShotId: validSessionScope,
            autoSendPromptIfEmpty: autoSendPromptIfEmpty
        )
    }

    /// Opens HOYI.AI routed into `shotId`'s independent encrypted per-shot session ("AI 深入分析本杯").
    /// When the shot session has no existing transcript yet, prefills the deep-review prompt and lazily
    /// stages the 3×3 bottomless keyframe contact sheet (+ optional spike close-up) into the composer
    /// draft strip without polluting the global chat.
    func openAiDeepAnalysis(forShotId shotId: String) {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return }
        let sessionExists = hasPerShotAiSession(shotId: shotId)
        let prompt: String? = sessionExists ? nil : buildShotDeepAnalysisPrompt(forShotId: shotId)
        openAiWorkbench(
            contextShotId: shotId,
            completionShotId: nil,
            initialSection: .chat,
            initialPrompt: prompt,
            sessionScopeShotId: shotId,
            autoSendPromptIfEmpty: false
        )
        if !sessionExists {
            Task { @MainActor [weak self] in
                _ = await self?.aiCoordinator?.prepareShotVisualAttachments(
                    forShotId: shotId,
                    resetDismissed: true
                )
            }
        }
    }

    private func buildShotDeepAnalysisPrompt(forShotId shotId: String) -> String {
        let hasReadyVideo = mediaRecord(forShotId: shotId)?.transferState == .ready
            && shotVideoFileURL(forShotId: shotId) != nil
        let shouldAutoAttach = shotCaptureCoordinator?.autoAttachShotVideoInDeepReview ?? true
        if hasReadyVideo && shouldAutoAttach {
            return language == .chinese
                ? "请结合这杯萃取的采样曲线、无底关键帧画面、参数与点评，帮我深入分析表现并给出下一杯调整建议。"
                : "Analyze this shot's recorded samples, bottomless keyframe sheet, recipe parameters, and review in depth, and suggest next-cup adjustments."
        }
        return language == .chinese
            ? "请结合这杯萃取的采样曲线、参数与点评，帮我深入分析表现并给出下一杯调整建议。"
            : "Analyze this shot's recorded samples, recipe parameters, and review in depth, and suggest next-cup adjustments."
    }

    // MARK: - Human-Viewable Attachment Preview Persistence, Loading & Cross-Device Sync Provider

    /// Compresses `jpegData` to an EXIF-stripped JPEG (`<= 1280px` long edge, `<= 200 KB`) and persists it
    /// atomically under `<sandbox>/ai/synced_previews/<attachmentId>.jpg` (`0o700`, backup-excluded, no symlinks).
    func persistViewableAttachmentPreview(jpegData: Data, attachmentId: String) -> String? {
        guard PortableAiSessionSync.isValidAttachmentId(attachmentId),
              let compressed = Self.compressPreviewJpegData(jpegData),
              let targetURL = PortableAiSessionSync.syncedPreviewFileURL(forAttachmentId: attachmentId, in: sandbox) else {
            return nil
        }
        let dirURL = targetURL.deletingLastPathComponent()
        guard Self.ensurePrivateBackupExcludedDirectory(dirURL, inside: sandbox.rootDirectory),
              !Self.isSymlinkPath(targetURL) else {
            return nil
        }
        guard DurableFileStore.writeAtomicDurable(data: compressed, to: targetURL) else {
            return nil
        }
        #if canImport(Darwin)
        _ = chmod(targetURL.path, S_IRUSR | S_IWUSR)
        #endif
        var mutableURL = targetURL
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(resourceValues)
        return "\(PortableAiSessionSync.syncedPreviewsRelativeDirectory)/\(attachmentId).jpg"
    }

    /// Synchronously resolves local preview bytes for an `AiTranscriptAttachmentRef`, checking:
    /// 1. `relativeMediaPath` strictly inside `sandbox.rootDirectory`
    /// 2. `<sandbox>/ai/synced_previews/<id>.jpg`
    /// 3. `<sandbox>/shot_media/keyframes/` for shot contact sheets & detail frames
    /// All paths reject symlinks via `lstat`.
    func loadShotAttachmentPreviewImageData(ref: AiTranscriptAttachmentRef) -> Data? {
        Self.loadLocalPreviewImageDataSync(
            ref: ref,
            sandbox: sandbox,
            mediaStore: shotCaptureCoordinator?.mediaStore ?? shotMediaStore
        )
    }

    /// Async preview loader extending `loadShotAttachmentPreviewImageData(ref:)` with encrypted
    /// `AiPrivateImageVault` fallback when `ref.vaultKey` is present.
    func loadShotAttachmentPreviewImageDataAsync(ref: AiTranscriptAttachmentRef) async -> Data? {
        if let local = loadShotAttachmentPreviewImageData(ref: ref) {
            return local
        }
        guard let vaultKey = ref.vaultKey,
              !vaultKey.isEmpty,
              let ai = aiCoordinator else {
            return nil
        }
        if let data = try? await ai.imageVault.load(id: vaultKey, profileId: ai.activeProfileId),
           !data.isEmpty {
            return data
        }
        for profile in ai.profiles where profile.id != ai.activeProfileId {
            if let data = try? await ai.imageVault.load(id: vaultKey, profileId: profile.id),
               !data.isEmpty {
                return data
            }
        }
        return nil
    }

    /// Builds the `PortableAiSessionSync` preview-image provider exporting EXIF-stripped compressed
    /// JPEGs (`<= 1280px` long edge, `<= 200 KB`) from `synced_previews/`, `AiPrivateImageVault`,
    /// or `shot_media/keyframes/`.
    func makePortableAiSyncPreviewImageDataProvider(
        for targetSandbox: StorageSandbox
    ) -> (@Sendable (AiTranscriptAttachmentRef) async -> Data?) {
        let imageVault = aiCoordinator?.imageVault
        let profileIds = aiCoordinator?.profiles.map(\.id) ?? []
        let activeProfileId = aiCoordinator?.activeProfileId
        let mediaStore = (targetSandbox == sandbox) ? (shotCaptureCoordinator?.mediaStore ?? shotMediaStore) : ShotMediaStore(sandbox: targetSandbox)

        return { ref in
            if let local = Self.loadLocalPreviewImageDataSync(
                ref: ref,
                sandbox: targetSandbox,
                mediaStore: mediaStore
            ), let compressed = Self.compressPreviewJpegData(local) {
                return compressed
            }

            if let vaultKey = ref.vaultKey, !vaultKey.isEmpty, let imageVault {
                var orderedProfiles: [String] = []
                if let activeProfileId {
                    orderedProfiles.append(activeProfileId)
                }
                for pid in profileIds where pid != activeProfileId {
                    orderedProfiles.append(pid)
                }
                for pid in orderedProfiles {
                    if let raw = try? await imageVault.load(id: vaultKey, profileId: pid),
                       !raw.isEmpty,
                       let compressed = Self.compressPreviewJpegData(raw) {
                        return compressed
                    }
                }
            }
            return nil
        }
    }

    nonisolated static func shotAttachmentSlug(forShotId shotId: String) -> String {
        let digest = SHA256.hash(data: Data(shotId.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func loadLocalPreviewImageDataSync(
        ref: AiTranscriptAttachmentRef,
        sandbox: StorageSandbox,
        mediaStore: ShotMediaStore?
    ) -> Data? {
        if let rel = ref.relativeMediaPath,
           let candidateURL = safeSandboxFileURL(relativePath: rel, in: sandbox),
           let data = readRegularFileNoSymlink(at: candidateURL, maxBytes: 4 * 1024 * 1024),
           !data.isEmpty {
            return data
        }
        if let syncedURL = PortableAiSessionSync.syncedPreviewFileURL(forAttachmentId: ref.id, in: sandbox),
           let data = readRegularFileNoSymlink(at: syncedURL, maxBytes: 4 * 1024 * 1024),
           !data.isEmpty {
            return data
        }
        if let shotId = ref.shotId, ExtractionSamplesProjection.isValidShotId(shotId) {
            let resolvedMediaStore = mediaStore ?? ShotMediaStore(sandbox: sandbox)
            switch ref.kind {
            case .shotContactSheet:
                if let sheetURL = resolvedMediaStore.keyframeSheetURL(forShotId: shotId),
                   let data = readRegularFileNoSymlink(at: sheetURL, maxBytes: 4 * 1024 * 1024),
                   !data.isEmpty {
                    return data
                }
            case .shotDetailFrame:
                if let detailURL = resolvedMediaStore.keyframeDetailURL(forShotId: shotId, index: 0),
                   let data = readRegularFileNoSymlink(at: detailURL, maxBytes: 4 * 1024 * 1024),
                   !data.isEmpty {
                    return data
                }
            case .userPhoto:
                break
            }
        }
        return nil
    }

    private nonisolated static func findLatestSyncedContactSheetPreview(
        forShotSlug shotSlug: String,
        in sandbox: StorageSandbox
    ) -> Data? {
        let dirURL = sandbox.aiDirectory
            .appendingPathComponent("synced_previews", isDirectory: true)
            .standardizedFileURL
        guard !isSymlinkPath(sandbox.rootDirectory),
              !isSymlinkPath(sandbox.aiDirectory),
              !isSymlinkPath(dirURL) else {
            return nil
        }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let prefix = "att_sheet_\(shotSlug)_"
        var candidates: [(url: URL, modDate: Date)] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix(prefix), name.hasSuffix(".jpg"), !isSymlinkPath(entry) else {
                continue
            }
            let modDate = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            candidates.append((entry, modDate))
        }
        candidates.sort { $0.modDate > $1.modDate }
        for item in candidates {
            if let data = readRegularFileNoSymlink(at: item.url, maxBytes: 4 * 1024 * 1024),
               PortableAiSessionSync.isValidJpegBytes(data) {
                return data
            }
        }
        return nil
    }

    /// Downscales `rawData` to `<= 1280px` long edge and encodes an EXIF-stripped JPEG `<= 200 KB`.
    private nonisolated static func compressPreviewJpegData(
        _ rawData: Data,
        maxLongEdgePx: Double = 1280,
        maxBytes: Int = 200 * 1024
    ) -> Data? {
        guard !rawData.isEmpty else { return nil }
        #if canImport(UIKit)
        guard let image = UIImage(data: rawData) else {
            if PortableAiSessionSync.isValidJpegBytes(rawData) {
                let stripped = PortableAiSessionSync.stripJpegMetadata(rawData) ?? rawData
                return stripped.count <= maxBytes ? stripped : nil
            }
            return nil
        }
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        let edgeLadder: [CGFloat] = [CGFloat(maxLongEdgePx), 960, 720, 512]
        let qualityLadder: [CGFloat] = [0.80, 0.68, 0.56, 0.44, 0.34, 0.24]

        for maxEdge in edgeLadder {
            let longest = max(pixelWidth, pixelHeight)
            let scaleRatio = longest > maxEdge ? (maxEdge / longest) : 1.0
            let targetSize = CGSize(
                width: max(1, (pixelWidth * scaleRatio).rounded()),
                height: max(1, (pixelHeight * scaleRatio).rounded())
            )
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1.0
            format.opaque = true
            let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            for quality in qualityLadder {
                guard let encoded = rendered.jpegData(compressionQuality: quality) else { continue }
                let stripped = PortableAiSessionSync.stripJpegMetadata(encoded) ?? encoded
                if PortableAiSessionSync.isValidJpegBytes(stripped), stripped.count <= maxBytes {
                    return stripped
                }
            }
        }
        return nil
        #else
        guard PortableAiSessionSync.isValidJpegBytes(rawData) else { return nil }
        let stripped = PortableAiSessionSync.stripJpegMetadata(rawData) ?? rawData
        return stripped.count <= maxBytes ? stripped : nil
        #endif
    }

    private nonisolated static func safeSandboxFileURL(
        relativePath: String,
        in sandbox: StorageSandbox
    ) -> URL? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("\\"),
              !trimmed.contains(".."),
              !trimmed.contains("\n"),
              !trimmed.contains("\r") else {
            return nil
        }
        let rootURL = sandbox.rootDirectory.standardizedFileURL
        guard !isSymlinkPath(rootURL) else { return nil }
        let candidate = rootURL.appendingPathComponent(trimmed).standardizedFileURL
        guard candidate.path.hasPrefix(rootURL.path + "/") else { return nil }
        // Verify no path component inside sandbox is a symlink.
        var cursor = candidate.deletingLastPathComponent()
        while cursor.path.count > rootURL.path.count {
            if isSymlinkPath(cursor) { return nil }
            cursor.deleteLastPathComponent()
        }
        return isSymlinkPath(candidate) ? nil : candidate
    }

    private nonisolated static func isSymlinkPath(_ url: URL) -> Bool {
        #if canImport(Darwin)
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
        #else
        return false
        #endif
    }

    private nonisolated static func readRegularFileNoSymlink(at url: URL, maxBytes: Int) -> Data? {
        guard !isSymlinkPath(url), !isSymlinkPath(url.deletingLastPathComponent()) else {
            return nil
        }
        #if canImport(Darwin)
        var st = stat()
        guard lstat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              Int64(st.st_size) > 0,
              Int64(st.st_size) <= Int64(maxBytes) else {
            return nil
        }
        #endif
        guard let data = try? Data(contentsOf: url), data.count <= maxBytes else {
            return nil
        }
        return data
    }

    private nonisolated static func ensurePrivateBackupExcludedDirectory(
        _ dirURL: URL,
        inside rootURL: URL
    ) -> Bool {
        let stdRoot = rootURL.standardizedFileURL
        let stdDir = dirURL.standardizedFileURL
        guard stdDir.path.hasPrefix(stdRoot.path + "/"),
              !isSymlinkPath(stdRoot),
              !isSymlinkPath(stdDir.deletingLastPathComponent()),
              !isSymlinkPath(stdDir) else {
            return false
        }
        #if canImport(Darwin)
        var st = stat()
        if lstat(stdDir.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFDIR else { return false }
            _ = chmod(stdDir.path, S_IRWXU)
        } else {
            do {
                try FileManager.default.createDirectory(
                    at: stdDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                _ = chmod(stdDir.path, S_IRWXU)
            } catch {
                return false
            }
        }
        #else
        try? FileManager.default.createDirectory(at: stdDir, withIntermediateDirectories: true)
        #endif
        var mutableDir = stdDir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableDir.setResourceValues(values)
        return true
    }

    /// Atomically consumes the one-shot `CompletionShotReview` ticket for `shotId` and opens
    /// HOYI.AI scoped strictly to that exact completed shot.
    func openAiFromCompletionReview(shotId: String) async {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return }
        _ = await aiCoordinator?.consumeCompletionReviewTicket(shotId: shotId)
        openAiDeepAnalysis(forShotId: shotId)
    }

    func openAiProviderManager() {
        openAiWorkbench(initialSection: .providerManager)
    }

    func openAiUsageSheet() {
        openAiWorkbench(initialSection: .usage)
    }

    func closeAiWorkbench() {
        aiCoordinator?.dismissEditorHandoff()
        aiCoordinator?.setWorkbenchPresented(false)
        activeAiWorkbenchRequest = nil
    }

    // MARK: - Opt-In Shared iCloud Keychain AI Credentials (`coffeehub.ai.keys.v1`)

    func enableSharedAiKeychainSync() async throws -> [SharedAiKeyConflict] {
        guard runtimeMode == .live, let ai = aiCoordinator else {
            throw SharedAiKeychainError.unavailable
        }
        let profileIds = ai.profiles.map(\.id)
        var remoteUpdatedAt: [String: Int64] = [:]
        for (id, sharedProfile) in coffeeHubLabRoastSnapshot.aiProfilesById where sharedProfile.keyUpdatedAtMs > 0 {
            remoteUpdatedAt[id] = sharedProfile.keyUpdatedAtMs
        }
        let conflicts = try ai.keyStore.enableSharedKeychainSync(
            profileIds: profileIds,
            sharedKeyUpdatedAtMs: remoteUpdatedAt
        )
        sharedAiKeychainSyncRevision &+= 1
        if conflicts.isEmpty {
            await ai.refreshAfterSharedKeychainChange()
            notifyCloudDriveLocalChange(reason: "shared_ai_keychain_enabled")
        }
        return conflicts
    }

    @discardableResult
    func resolveSharedAiKeychainConflicts(
        _ resolutions: [String: SharedAiKeyConflictResolution]
    ) async throws -> Set<String> {
        guard runtimeMode == .live, let ai = aiCoordinator else {
            throw SharedAiKeychainError.unavailable
        }
        let profileIds = Set(ai.profiles.map(\.id))
        var remoteMetadata: [String: AiKeyRevisionMetadata] = [:]
        for (id, sharedProfile) in coffeeHubLabRoastSnapshot.aiProfilesById
            where !sharedProfile.keyRevision.isEmpty {
            remoteMetadata[id] = AiKeyRevisionMetadata(
                profileId: id,
                keyRevision: sharedProfile.keyRevision,
                keyUpdatedAtMs: sharedProfile.keyUpdatedAtMs
            )
        }
        let rotated = try ai.keyStore.resolveSharedKeychainConflicts(
            resolutions,
            profileIds: profileIds,
            sharedKeyMetadata: remoteMetadata
        )
        sharedAiKeychainSyncRevision &+= 1
        await ai.refreshAfterSharedKeychainChange()
        notifyCloudDriveLocalChange(reason: "shared_ai_keychain_resolved")
        return rotated
    }

    @discardableResult
    func disableSharedAiKeychainSync() async throws -> Set<String> {
        guard runtimeMode == .live, let ai = aiCoordinator else {
            return []
        }
        let profileIds = ai.profiles.map(\.id)
        let copied = try ai.keyStore.disableSharedKeychainSync(profileIds: profileIds)
        sharedAiKeychainSyncRevision &+= 1
        await ai.refreshAfterSharedKeychainChange()
        return copied
    }

    /// Display-only curve recommendation handoff (`present_curve_cards`, strictly `writes: false`).
    /// Selects the curve and navigates to Extraction / Home WITHOUT auto-starting extraction.
    func openRecommendedCurveInExtraction(curveId: String) async {
        guard !isNavigationLocked else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }
        await selectCurve(id: curveId)
        closeAiWorkbench()
        selectDestination(.brew)
    }

    // MARK: - Native Editor Handoff Manual-Save Commits (Zero Direct AI Writes)

    @discardableResult
    func commitAiCurveDraft(
        proposalId: String,
        token: String,
        edited: CustomCurveDocument
    ) async throws -> CustomCurveDocument {
        guard let store = customCurveStore else {
            throw DomainProposalValidationError.unavailable("CustomCurveStore unavailable")
        }
        let targetId = edited.id
        let canReplace = !(isStartingExtraction
            || ((isShotActiveOrUnsettled || activeSequenceStatus != nil)
                && (activeShotCurveId == targetId || activeCurveId == targetId || activeShotSequenceDoc?.id == targetId)))
        do {
            let saved = try await DomainEditorDraftTokens.shared.saveCurve(
                token: token,
                edited: edited,
                store: store,
                permitted: { canReplace }
            )
            if runtimeMode == .live,
               let bridge = liveBridge,
               !isShotActiveOrUnsettled && !isStartingExtraction && activeSequenceStatus == nil {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
            }
            await refreshCurveLibrarySnapshots()
            await aiCoordinator?.markProposalCommitted(id: proposalId)
            return saved
        } catch let err as DomainProposalValidationError {
            if isStaleProposalError(err) {
                aiCoordinator?.markProposalStale(id: proposalId)
            }
            throw err
        }
    }

    @discardableResult
    func commitAiSequenceDraft(
        proposalId: String,
        token: String,
        edited: CurveSequenceDocument
    ) async throws -> CurveSequenceDocument {
        guard let store = curveSequenceStore else {
            throw DomainProposalValidationError.unavailable("CurveSequenceStore unavailable")
        }
        let targetId = edited.id
        let canReplace = !(isStartingExtraction
            || ((isShotActiveOrUnsettled || activeSequenceStatus != nil)
                && (activeShotCurveId == targetId || activeCurveId == targetId || activeShotSequenceDoc?.id == targetId)))
        do {
            let saved = try await DomainEditorDraftTokens.shared.saveSequence(
                token: token,
                edited: edited,
                store: store,
                permitted: { _ in canReplace }
            )
            if runtimeMode == .live,
               let bridge = liveBridge,
               !isShotActiveOrUnsettled && !isStartingExtraction && activeSequenceStatus == nil {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
            }
            await refreshCurveLibrarySnapshots()
            await aiCoordinator?.markProposalCommitted(id: proposalId)
            return saved
        } catch let err as DomainProposalValidationError {
            if isStaleProposalError(err) {
                aiCoordinator?.markProposalStale(id: proposalId)
            }
            throw err
        }
    }

    @discardableResult
    func commitAiBeanDraft(
        proposalId: String,
        token: String,
        write: @escaping @Sendable () async throws -> Void
    ) async throws -> Bool {
        let committed = try await DomainEditorDraftTokens.shared.commitBean(
            token: token,
            write: write
        )
        if committed {
            await refreshBeanAndJournalSnapshots()
            await aiCoordinator?.markProposalCommitted(id: proposalId)
        } else {
            aiCoordinator?.markProposalStale(id: proposalId)
        }
        return committed
    }

    @discardableResult
    func commitAiBrewReviewDraft(
        proposalId: String,
        token: String,
        edited: BrewJournalNotes
    ) async throws -> Bool {
        guard let journal = brewJournalStore else {
            throw DomainProposalValidationError.unavailable("BrewJournalStore unavailable")
        }
        let saved = try await DomainEditorDraftTokens.shared.saveReview(
            token: token,
            edited: edited,
            journal: journal
        )
        if saved {
            await refreshBeanAndJournalSnapshots()
            await aiCoordinator?.markProposalCommitted(id: proposalId)
        } else {
            aiCoordinator?.markProposalStale(id: proposalId)
        }
        return saved
    }

    // MARK: - Confirmed Direct-Apply & Lossless Inline Undo for AI v2 Action Cards

    /// Executes a user-confirmed v2 AI action card (NEVER called automatically by AI tools;
    /// invoked strictly when the user explicitly taps Confirm on the card or destructive dialog).
    func applyAiDirectActionProposal(
        _ typed: AiTypedActionProposal,
        selectedIds: Set<String>?
    ) async throws -> AiDirectActionUndoToken {
        switch typed {
        case .bean, .sequence, .brewReview:
            throw DomainProposalValidationError.invalidArguments("Draft proposals must be confirmed in their native editor")

        case .stockAdjust(let proposal):
            guard let inventory = beanInventoryStore, let meta = beanMetadataStore else {
                throw DomainProposalValidationError.unavailable("豆仓存储暂不可用")
            }
            let chosen = selectedIds.map { set in proposal.items.filter { set.contains($0.batchId) } } ?? proposal.items
            guard !chosen.isEmpty else {
                throw DomainProposalValidationError.invalidArguments("未选择要调整的批次")
            }
            let specs = chosen.map { item in
                BeanLifecycleOps.StockAdjustSpec(
                    batchId: item.batchId,
                    targetMg: item.targetMg,
                    reason: item.reason,
                    markDone: item.markDone,
                    expectedBalanceMg: item.currentMg
                )
            }
            let undo = try await BeanLifecycleOps.adjustStock(
                specs: specs,
                inventory: inventory,
                metadata: meta,
                preparation: beanPreparationStore,
                defaultBean: defaultBeanPreferenceStore
            )
            await refreshBeanAndJournalSnapshots()
            notifyCloudDriveLocalChange(reason: "ai_stock_adjust")
            return .stockAdjust(undo)

        case .beanLifecycle(let proposal):
            guard let inventory = beanInventoryStore, let meta = beanMetadataStore else {
                throw DomainProposalValidationError.unavailable("豆仓存储暂不可用")
            }
            let chosen = selectedIds.map { set in proposal.items.filter { set.contains($0.batchId) } } ?? proposal.items
            let ids = chosen.map(\.batchId)
            guard !ids.isEmpty else {
                throw DomainProposalValidationError.invalidArguments("未选择要操作的批次")
            }
            let undo: BeanLifecycleOps.LifecycleUndo
            switch proposal.action {
            case "mark_done":
                let reason = proposal.reason ?? (language == .chinese ? "标记喝完归零" : "Marked finished")
                undo = try await BeanLifecycleOps.markDoneBatches(
                    batchIds: ids,
                    zeroRemaining: proposal.zeroRemaining,
                    zeroReason: reason,
                    inventory: inventory,
                    metadata: meta,
                    preparation: beanPreparationStore,
                    defaultBean: defaultBeanPreferenceStore
                )
            case "restore":
                undo = try await BeanLifecycleOps.restoreBatches(
                    batchIds: ids,
                    inventory: inventory,
                    metadata: meta
                )
            case "delete":
                undo = try await BeanLifecycleOps.softDeleteBatches(
                    batchIds: ids,
                    inventory: inventory,
                    metadata: meta,
                    preparation: beanPreparationStore,
                    defaultBean: defaultBeanPreferenceStore
                )
            default:
                throw DomainProposalValidationError.invalidArguments("不支持的豆仓生命周期操作")
            }
            await refreshBeanAndJournalSnapshots()
            notifyCloudDriveLocalChange(reason: "ai_bean_lifecycle")
            return .beanLifecycle(undo)

        case .defaultBean(let proposal):
            guard let pref = defaultBeanPreferenceStore else {
                throw DomainProposalValidationError.unavailable("默认豆设置暂不可用")
            }
            let undo: BeanLifecycleOps.DefaultBeanUndo
            if proposal.clear {
                undo = try await BeanLifecycleOps.clearDefaultBean(defaultBean: pref)
            } else {
                guard let inventory = beanInventoryStore,
                      let meta = beanMetadataStore,
                      let beanId = proposal.beanId else {
                    throw DomainProposalValidationError.unavailable("豆仓存储暂不可用")
                }
                undo = try await BeanLifecycleOps.setDefaultBean(
                    beanId: beanId,
                    preferredBatchId: proposal.preferredBatchId,
                    explicitDoseMg: proposal.doseMg,
                    inventory: inventory,
                    metadata: meta,
                    defaultBean: pref,
                    preparation: beanPreparationStore
                )
            }
            await refreshBeanAndJournalSnapshots()
            notifyCloudDriveLocalChange(reason: "ai_default_bean")
            return .defaultBean(undo)

        case .beanPreparation(let proposal):
            guard let prep = beanPreparationStore else {
                throw DomainProposalValidationError.unavailable("备豆存储暂不可用")
            }
            let undo: BeanLifecycleOps.PreparationUndo
            if proposal.clear {
                undo = try await BeanLifecycleOps.clearPreparation(preparation: prep)
            } else {
                guard let inventory = beanInventoryStore,
                      let meta = beanMetadataStore,
                      let batchId = proposal.batchId,
                      let doseMg = proposal.doseMg else {
                    throw DomainProposalValidationError.unavailable("豆仓存储暂不可用")
                }
                undo = try await BeanLifecycleOps.prepareDose(
                    batchId: batchId,
                    doseMg: doseMg,
                    inventory: inventory,
                    metadata: meta,
                    preparation: prep
                )
            }
            await refreshBeanAndJournalSnapshots()
            notifyCloudDriveLocalChange(reason: "ai_bean_preparation")
            return .beanPreparation(undo)

        case .shotCleanup(let proposal):
            guard let journal = brewJournalStore else {
                throw DomainProposalValidationError.unavailable("历史存储暂不可用")
            }
            let chosen = selectedIds.map { set in proposal.items.filter { set.contains($0.shotId) } } ?? proposal.items
            guard !chosen.isEmpty else {
                throw DomainProposalValidationError.invalidArguments("未选择要清理的萃取记录")
            }
            let activeId = activeShotId
            for item in chosen {
                if activeId == item.shotId && (isShotActiveOrUnsettled || manualShotActive || isStartingExtraction) {
                    throw DomainProposalValidationError.targetInUse("当前正在进行萃取的记录不可删除")
                }
            }
            let specs = chosen.map { item in
                BeanLifecycleOps.ShotCleanupSpec(shotId: item.shotId, revertBeans: item.revertBeans)
            }
            let undo = try await BeanLifecycleOps.cleanupShots(
                specs: specs,
                journal: journal,
                history: shotHistoryStore,
                inventory: beanInventoryStore,
                preparation: beanPreparationStore,
                defaultBean: defaultBeanPreferenceStore,
                revertReason: strings("dose_revert_ledger_reason")
            )
            await refreshHistory()
            await refreshShotReviewAttempts()
            await refreshBeanAndJournalSnapshots()
            notifyCloudDriveLocalChange(reason: "ai_shot_cleanup")
            return .shotCleanup(undo)

        case .curveMeta(let proposal):
            guard let curveStore = customCurveStore else {
                throw DomainProposalValidationError.unavailable("自定义曲线存储暂不可用")
            }
            let targetId = proposal.curveId
            let busy = isStartingExtraction
                || ((isShotActiveOrUnsettled || activeSequenceStatus != nil)
                    && (activeShotCurveId == targetId || activeCurveId == targetId))
            guard !busy else {
                throw DomainProposalValidationError.targetInUse("该曲线正在萃取中，请稍后再修改")
            }
            let expectedDoc = try CustomCurveDocument.decode(proposal.expectedDocumentJSON)
            let updatedDoc = try proposal.updatedDocument()
            try await curveStore.save(updatedDoc, expected: expectedDoc)
            await refreshCurveLibrarySnapshots()
            notifyCloudDriveLocalChange(reason: "ai_curve_meta")
            return .curveMeta(before: expectedDoc, after: updatedDoc)

        case .curveDelete(let proposal):
            if proposal.isSequence {
                let expectedDoc = try CurveSequenceDocument.decode(proposal.expectedDocumentJSON)
                let deletion = try await deleteUserSequence(id: proposal.targetId, expected: expectedDoc)
                notifyCloudDriveLocalChange(reason: "ai_sequence_delete")
                return .curveDeleteSequence(deletion)
            } else {
                let expectedDoc = try CustomCurveDocument.decode(proposal.expectedDocumentJSON)
                let deletion = try await deleteCustomCurve(id: proposal.targetId, expected: expectedDoc)
                notifyCloudDriveLocalChange(reason: "ai_curve_delete")
                return .curveDeleteCurve(deletion)
            }

        case .presetSlot(let proposal):
            let previousId = quickSlotCurveIds[proposal.slot]
            await bindQuickSlot(proposal.slot, toCurveId: proposal.afterCurveId)
            notifyCloudDriveLocalChange(reason: "ai_preset_slot")
            return .presetSlot(slot: proposal.slot, previousCurveId: previousId)
        }
    }

    @discardableResult
    func undoAiDirectActionProposal(_ token: AiDirectActionUndoToken) async throws -> Bool {
        let restored: Bool
        switch token {
        case .stockAdjust(let undo):
            guard let inventory = beanInventoryStore, let meta = beanMetadataStore else { return false }
            restored = await BeanLifecycleOps.undoStockAdjust(
                undo,
                undoReason: language == .chinese ? "撤销库存校准" : "Undo stock adjustment",
                inventory: inventory,
                metadata: meta,
                preparation: beanPreparationStore,
                defaultBean: defaultBeanPreferenceStore
            )
            await refreshBeanAndJournalSnapshots()

        case .beanLifecycle(let undo):
            guard let inventory = beanInventoryStore, let meta = beanMetadataStore else { return false }
            restored = await BeanLifecycleOps.undoLifecycle(
                undo,
                undoReason: language == .chinese ? "撤销豆仓操作" : "Undo bean lifecycle action",
                inventory: inventory,
                metadata: meta,
                preparation: beanPreparationStore,
                defaultBean: defaultBeanPreferenceStore
            )
            await refreshBeanAndJournalSnapshots()

        case .defaultBean(let undo):
            guard let pref = defaultBeanPreferenceStore, let meta = beanMetadataStore else { return false }
            restored = await BeanLifecycleOps.undoDefaultBean(
                undo,
                metadata: meta,
                defaultBean: pref
            )
            await refreshBeanAndJournalSnapshots()

        case .beanPreparation(let undo):
            guard let prep = beanPreparationStore, let inventory = beanInventoryStore else { return false }
            restored = await BeanLifecycleOps.undoPreparation(
                undo,
                inventory: inventory,
                preparation: prep
            )
            await refreshBeanAndJournalSnapshots()

        case .shotCleanup(let undo):
            guard let journal = brewJournalStore else { return false }
            restored = await BeanLifecycleOps.undoShotCleanup(
                undo,
                undoReason: language == .chinese ? "撤销删除萃取记录" : "Undo shot cleanup",
                journal: journal,
                history: shotHistoryStore,
                inventory: beanInventoryStore
            )
            await refreshHistory()
            await refreshShotReviewAttempts()
            await refreshBeanAndJournalSnapshots()

        case .curveMeta(let before, let after):
            guard let curveStore = customCurveStore else { return false }
            try await curveStore.save(before, expected: after)
            await refreshCurveLibrarySnapshots()
            restored = true

        case .curveDeleteCurve(let deletion):
            guard let curveStore = customCurveStore else { return false }
            restored = try await curveStore.undo(deletion)
            stopPendingDeletionCountdown()
            pendingDeletionBanner = nil
            await refreshCurveLibrarySnapshots()

        case .curveDeleteSequence(let deletion):
            guard let seqStore = curveSequenceStore else { return false }
            restored = try await seqStore.undo(deletion)
            stopPendingDeletionCountdown()
            pendingDeletionBanner = nil
            await refreshCurveLibrarySnapshots()

        case .presetSlot(let slot, let previousCurveId):
            await bindQuickSlot(slot, toCurveId: previousCurveId)
            restored = true
        }
        if restored {
            notifyCloudDriveLocalChange(reason: "ai_direct_action_undo")
        }
        return restored
    }

    // MARK: - Automatic Shot Review & Post-Shot Trigger

    @discardableResult
    func triggerShotReviewIfEligible(forShotId shotId: String) async -> AutomaticShotReviewOutcome {
        guard let coordinator = aiCoordinator else { return .skipped }
        return await coordinator.triggerShotReviewIfEligible(
            shotId: shotId,
            retainedShotIds: Set(historyEntries.map(\.id))
        )
    }

    func handlePersistedShotForAiReview(
        entry: ShotHistoryEntry,
        points: [ShotPoint],
        observedRunning: Bool
    ) {
        guard let coordinator = aiCoordinator else { return }
        coordinator.handleShotPersisted(
            entry: entry,
            points: points,
            observedRunning: observedRunning,
            retainedShotIds: Set(historyEntries.map(\.id))
        )
    }

    // MARK: - Sandbox Lifecycle & Backup-Restore Concurrency Barriers

    func bootstrapAiForCurrentSandbox() async {
        let targetMode = runtimeMode
        let targetSandbox = sandbox
        let dataSource = AppReadOnlyAiDataSource(store: self, expectedSandbox: targetSandbox)
        let mockStores = makeCurrentMockAiStoresIfApplicable(for: targetSandbox)

        let coordinator = AppAiCoordinator(
            sandbox: targetSandbox,
            preferencesStore: preferencesStore,
            liveCredentialVault: targetMode == .live ? credentialVault : nil,
            shotReviewAttemptsStore: shotReviewAttemptsStore,
            aiAnalysisReportStore: aiAnalysisReportStore,
            mockStores: mockStores,
            traceStore: traceStore,
            dataSource: dataSource,
            resolveReportMetadata: { [weak self] shotId in
                guard let self, let shotId else { return (nil, nil, nil) }
                let entry = self.historyEntries.first(where: { $0.id == shotId })
                let journal = self.brewJournalEntries[shotId]
                let curveId = entry?.curveId ?? journal?.observation.curveId
                let curveName = curveId.flatMap { self.resolveCurveDisplayName(for: $0) }
                let beanName = journal?.notes.beanName
                return (curveId: curveId, curveName: curveName, beanName: beanName)
            },
            onShotReviewLedgerDidChange: { [weak self] in
                guard let self else { return }
                await self.refreshShotReviewAttempts()
                self.aiCoordinator?.syncCompletionReviewResult(from: self.shotReviewAttempts)
            },
            onAiAnalysisReportDidChange: { [weak self] in
                guard let self else { return }
                await self.refreshAiAnalysisReports()
                self.notifyCloudDriveLocalChange(reason: "ai_report_saved")
            },
            onAiSessionDidChange: { [weak self] in
                guard let self else { return }
                self.notifyCloudDriveLocalChange(reason: "ai_session_updated")
            },
            onExecuteDirectAction: { [weak self] typed, selectedIds in
                guard let self else {
                    throw DomainProposalValidationError.unavailable("Store unavailable")
                }
                return try await self.applyAiDirectActionProposal(typed, selectedIds: selectedIds)
            },
            onUndoDirectAction: { [weak self] token in
                guard let self else { return false }
                return try await self.undoAiDirectActionProposal(token)
            },
            loadShotRecordForReview: { [weak self] shotId in
                guard let self,
                      let entry = self.historyEntries.first(where: { $0.id == shotId }) else {
                    return nil
                }
                let points = await self.loadHistorySamples(id: shotId)
                return (entry: entry, points: points)
            },
            isAutoAttachShotVideoInDeepReviewEnabled: { [weak self] in
                self?.shotCaptureCoordinator?.autoAttachShotVideoInDeepReview ?? true
            },
            loadShotVisualContext: { [weak self] shotId in
                guard let self else { return nil }
                return await self.buildShotVisualReviewContext(forShotId: shotId, awaitTimeoutSeconds: nil)
            },
            awaitShotVisualContext: { [weak self] shotId, timeoutSeconds in
                guard let self else { return nil }
                return await self.buildShotVisualReviewContext(forShotId: shotId, awaitTimeoutSeconds: timeoutSeconds)
            },
            persistAttachmentPreview: { [weak self] jpegData, attachmentId in
                self?.persistViewableAttachmentPreview(jpegData: jpegData, attachmentId: attachmentId)
            },
            localeIsZh: { [weak self] in
                (self?.language ?? .chinese) == .chinese
            }
        )

        setAiCoordinatorInternal(coordinator)
        await coordinator.bootstrap()
        guard runtimeMode == targetMode, sandbox == targetSandbox else {
            await coordinator.teardownForSandboxSwitch()
            return
        }
        coordinator.syncCompletionReviewResult(from: shotReviewAttempts)
    }

    func teardownAiForSandboxSwitch() async {
        pendingCurveAiHandoffRequest = nil
        activeAiWorkbenchRequest = nil
        if let existing = aiCoordinator {
            setAiCoordinatorInternal(nil)
            await existing.teardownForSandboxSwitch()
        } else {
            await DomainEditorDraftTokens.shared.invalidateAll()
        }
    }

    /// Invoked BEFORE `AppBackupEngine.restoreBackup` touches disk.
    func prepareAiForBackupRestore() async {
        pendingCurveAiHandoffRequest = nil
        activeAiWorkbenchRequest = nil
        if let coordinator = aiCoordinator {
            await coordinator.prepareForBackupRestore()
        } else {
            await DomainEditorDraftTokens.shared.invalidateAll()
        }
    }

    /// Invoked AFTER `AppBackupEngine.restoreBackup` and `reloadAllM2StoresAfterRestore()` complete
    /// (and also in the error/rollback path so the coordinator never remains latched in restore mode).
    func reloadAiAfterBackupRestore() async {
        let retainedIds = Set(historyEntries.map(\.id))
        let mockStores = makeCurrentMockAiStoresIfApplicable(for: sandbox)
        if let coordinator = aiCoordinator {
            await coordinator.reloadAfterBackupRestore(
                retainedShotIds: retainedIds,
                shotReviewAttemptsStore: shotReviewAttemptsStore,
                aiAnalysisReportStore: aiAnalysisReportStore,
                mockStores: mockStores
            )
            coordinator.syncCompletionReviewResult(from: shotReviewAttempts)
        }
    }

    private func buildShotVisualReviewContext(
        forShotId shotId: String,
        awaitTimeoutSeconds: Double?
    ) async -> ShotVisualReviewContext? {
        guard let capture = shotCaptureCoordinator else { return nil }
        let readyRecord: ShotMediaRecord?
        if let awaitTimeoutSeconds {
            readyRecord = await awaitShotClipReady(forShotId: shotId, timeoutSeconds: awaitTimeoutSeconds)
        } else {
            readyRecord = mediaRecord(forShotId: shotId)
        }
        guard let record = readyRecord,
              record.transferState == .ready,
              let videoURL = shotVideoFileURL(forShotId: shotId),
              FileManager.default.fileExists(atPath: videoURL.path) else {
            return nil
        }

        let entry = historyEntries.first(where: { $0.id == shotId })
        let points = await loadHistorySamples(id: shotId)
        let stageMarkers = await loadStageMarkers(forShotId: shotId)
        let curveRef = entry.flatMap { physicsCurveReference(for: $0.curveId) }
        let analysis = points.isEmpty ? nil : ShotPhysicsDiagnostics.analyze(points: points, curve: curveRef)
        let mediaStoreRef = capture.mediaStore

        return ShotVisualReviewContext(
            shotId: shotId,
            record: record,
            videoURL: videoURL,
            sheetCacheURL: mediaStoreRef.keyframeSheetURL(forShotId: shotId),
            detailCacheURL: { idx in mediaStoreRef.keyframeDetailURL(forShotId: shotId, index: idx) },
            entry: entry,
            points: points,
            stageMarkers: stageMarkers,
            physicsAnalysis: analysis
        )
    }

    private func makeCurrentMockAiStoresIfApplicable(for targetSandbox: StorageSandbox) -> AiMockSandboxStores? {
        guard targetSandbox.mode == .mock else { return nil }
        return try? AiMockSandboxStores(
            sandbox: targetSandbox,
            curveStore: customCurveStore,
            beanInventory: beanInventoryStore,
            beanMetadata: beanMetadataStore,
            sequenceStore: curveSequenceStore,
            brewJournal: brewJournalStore,
            shotReviewAttempts: shotReviewAttemptsStore,
            factoryCatalog: factoryCurveCatalog,
            draftTokens: .shared
        )
    }

    private func isStaleProposalError(_ error: DomainProposalValidationError) -> Bool {
        switch error {
        case .draftExpired, .staleRevision, .baselineMismatch:
            return true
        case .payloadTooLarge, .duplicateKey, .invalidArguments, .targetInUse, .unavailable:
            return false
        }
    }
}

// MARK: - Strictly Read-Only `AiReadOnlyDataSource` Adapter (Zero BLE / Zero Direct Writes)

@MainActor
private final class WeakAppShellStoreBox {
    weak var store: AppShellStore?

    init(_ store: AppShellStore) {
        self.store = store
    }
}

/// Read-only snapshot and anti-ABA draft-token staging adapter bridging `AppShellStore` to `HoyiAI`.
///
/// Security boundary:
/// - Never exposes `LiveRuntimeBridge`, `CentralManagerCoordinator`, `GattQueue`, `ExtractionController`,
///   or any writable Store handle into `HoyiAI`.
/// - `stage*DraftToken` ONLY registers a one-shot token in `DomainEditorDraftTokens.shared` for a
///   native SwiftUI editor; disk persistence occurs exclusively when the user taps Save.
private struct AppReadOnlyAiDataSource: AiReadOnlyDataSource {
    private let box: WeakAppShellStoreBox
    private let expectedSandbox: StorageSandbox

    @MainActor
    init(store: AppShellStore, expectedSandbox: StorageSandbox) {
        self.box = WeakAppShellStoreBox(store)
        self.expectedSandbox = expectedSandbox
    }

    func currentStatusSnapshot() async -> (
        machine: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot
    ) {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (
                    DomainReadOnlyQuery.MachineStatusSnapshot(
                        connectionStatus: "disconnected",
                        connectionState: DeviceState.disconnected.rawValue
                    ),
                    DomainReadOnlyQuery.ScaleStatusSnapshot(
                        connectionStatus: "disconnected",
                        connectionState: DeviceState.disconnected.rawValue
                    )
                )
            }

            let nowMs = store.currentMonotonicNowMsInternal
            let readings = store.machineHomeReadings
            let coffeeAgeMs = store.effectiveCoffeeAtMsInternal.map { max(0, nowMs - $0) }
            let observedMode: String
            var brewPressureBar: Double?
            var steamPressureBar: Double?
            var machineFlow: Double?
            var waterMl: Double?
            var machineElapsedSec: Int?

            if let frame = store.latestCoffeeFrame {
                switch frame {
                case .idle(let idle):
                    observedMode = "idle"
                    if readings.isFresh {
                        brewPressureBar = Double(idle.brewPressureTenthsBar) / 10.0
                        steamPressureBar = Double(idle.steamPressureTenthsBar) / 10.0
                    }
                case .extraction(let ext):
                    observedMode = "extraction"
                    if readings.isFresh {
                        brewPressureBar = Double(ext.pressureTenthsBar) / 10.0
                        machineFlow = Double(ext.flowTenthsMlPerSecond) / 10.0
                        waterMl = Double(ext.totalWaterTenthsMl) / 10.0
                        machineElapsedSec = ext.elapsedSeconds
                    }
                case .settings, .sleepPart:
                    observedMode = "unknown"
                }
            } else {
                observedMode = "unknown"
            }

            let sleepState: String
            let asleep: Bool?
            if let sleepRaw = store.sleepRaw {
                asleep = (sleepRaw == 1)
                sleepState = (sleepRaw == 1) ? "asleep" : "awake"
            } else {
                asleep = nil
                sleepState = "unknown"
            }

            let freshAlarmBits: UInt16?
            if TelemetryFreshness.isFresh(atMs: store.effectiveAlarmAtMsInternal, nowMs: nowMs) {
                freshAlarmBits = store.latestAlarmBits
            } else {
                freshAlarmBits = nil
            }

            let machineSnap = DomainReadOnlyQuery.MachineStatusSnapshot(
                connectionStatus: Self.connectionStatusString(for: store.coffeeState),
                connectionState: store.coffeeState.rawValue,
                telemetryAgeMs: coffeeAgeMs,
                telemetryFresh: readings.isFresh,
                observedMode: observedMode,
                brewing: store.isShotActiveOrUnsettled || store.manualShotActive,
                sleepState: sleepState,
                asleep: asleep,
                brewTemperatureC: readings.isFresh ? readings.correctedBrewTempC : nil,
                brewPressureBar: brewPressureBar,
                steamTemperatureC: readings.isFresh ? readings.steamTempC : nil,
                steamPressureBar: steamPressureBar,
                machineFlowMlPerSecond: machineFlow,
                waterMl: waterMl,
                machineElapsedSeconds: machineElapsedSec,
                activeAlarmBits: freshAlarmBits
            )

            let scaleObs = store.latestScaleObservation
            let scaleAtMs = store.effectiveScaleAtMsInternal
            let scaleAgeMs = scaleAtMs.map { max(0, nowMs - $0) }
            let scaleFresh = TelemetryFreshness.isFresh(atMs: scaleAtMs, nowMs: nowMs)
            let scaleSnap = DomainReadOnlyQuery.ScaleStatusSnapshot(
                connectionStatus: Self.connectionStatusString(for: store.scaleState),
                connectionState: store.scaleState.rawValue,
                telemetryAgeMs: scaleAgeMs,
                telemetryFresh: scaleFresh,
                weightGrams: scaleObs.map { Double($0.hundredthsGram) / 100.0 },
                flowGramsPerSecond: scaleObs?.hundredthsGramPerSecond.map { Double($0) / 100.0 },
                batteryPercent: store.latestScaleBatteryPercent
            )

            return (machineSnap, scaleSnap)
        }
    }

    func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return DomainReadOnlyQuery.MachineContextSnapshot(
                    serviceBound: false,
                    connectionStatus: "disconnected",
                    connectionState: DeviceState.disconnected.rawValue
                )
            }
            let nowMs = store.currentMonotonicNowMsInternal
            let settingsAgeMs = store.effectiveSettingsAtMsInternal.map { max(0, nowMs - $0) }
            let freshAlarmBits: UInt16? = TelemetryFreshness.isFresh(atMs: store.effectiveAlarmAtMsInternal, nowMs: nowMs)
                ? store.latestAlarmBits
                : nil

            let slots: [DomainReadOnlyQuery.PresetSlotSummary] = PresetSlots.userFacingSlots.map { slot in
                let label = (try? PresetSlots.label(slot: slot)) ?? "\(slot)"
                let curveId = store.quickSlotCurveIds[slot]
                let name = curveId.flatMap { store.resolveCurveDisplayName(for: $0) }
                let kind = DomainReadOnlyQuery.presetSlotKind(for: curveId)
                return DomainReadOnlyQuery.PresetSlotSummary(
                    slot: slot,
                    label: label,
                    curveId: curveId,
                    name: name,
                    kind: kind
                )
            }

            return DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: store.isBootstrapped,
                connectionStatus: Self.connectionStatusString(for: store.coffeeState),
                connectionState: store.coffeeState.rawValue,
                settings: store.latestSettings,
                settingsAgeMs: settingsAgeMs,
                weeklySleep: store.latestSleepSchedule,
                sleepUnconfigured: store.latestSettings?.sleepScheduleEnabled == false && store.latestSleepSchedule == nil,
                alarmBits: freshAlarmBits,
                presetSlots: slots
            )
        }
    }

    func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] {
        let (customStore, fallbackCustom, factoryCurves, localeIsZh) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as CustomCurveStore?, [CustomCurveDocument](), [FactoryCurve](), true)
            }
            return (
                store.customCurveStore,
                store.customCurves,
                store.factoryCurveCatalog?.curves ?? [],
                store.language == .chinese
            )
        }
        let liveCustom: [CustomCurveDocument]
        if let customStore {
            liveCustom = await customStore.list()
        } else {
            liveCustom = fallbackCustom
        }
        let advancedPresets = AdvancedCurveCatalog.builtInDocuments(localeIsZh: localeIsZh)
        return DomainReadOnlyQuery.curveSummaries(
            custom: liveCustom,
            advancedPresets: advancedPresets,
            factory: factoryCurves
        )
    }

    func advancedPresetCurves() async -> [CustomCurveDocument] {
        let localeIsZh = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return true }
            return store.language == .chinese
        }
        return AdvancedCurveCatalog.builtInDocuments(localeIsZh: localeIsZh)
    }

    func advancedPresetCurve(id: String) async -> CustomCurveDocument? {
        let localeIsZh = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return true }
            return store.language == .chinese
        }
        guard let spec = AdvancedCurveCatalog.template(for: id) else { return nil }
        return try? AdvancedCurveCatalog.toDocument(spec, localeIsZh: localeIsZh)
    }

    func customCurveDocument(id: String) async -> CustomCurveDocument? {
        let customStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CustomCurveStore? }
            return store.customCurveStore
        }
        return await customStore?.find(id: id)
    }

    func factoryCurve(id: String) async -> FactoryCurve? {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil }
            return store.factoryCurveCatalog?.curve(id: id)
        }
    }

    func beansSnapshot() async -> AiBeansReadOnlySnapshot {
        let handles = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (
                    nil as BeanInventoryStore?,
                    nil as BeanMetadataStore?,
                    nil as BeanPreparationStore?,
                    nil as DefaultBeanPreferenceStore?,
                    [String: String](),
                    nil as CoffeeHubLabRoastCacheStore?
                )
            }
            var names: [String: String] = [:]
            for item in store.allCurveLibraryItems {
                names[item.id] = item.name
            }
            for preset in store.builtInAdvancedPresetDocuments {
                names[preset.id] = preset.name
            }
            for factory in store.factoryCurveCatalog?.curves ?? [] where names[factory.id] == nil {
                names[factory.id] = factory.name
            }
            for custom in store.customCurves where names[custom.id] == nil {
                names[custom.id] = custom.name
            }
            for seq in store.userSequences + store.presetSequences where names[seq.id] == nil {
                names[seq.id] = seq.name
            }
            return (
                store.beanInventoryStore,
                store.beanMetadataStore,
                store.beanPreparationStore,
                store.defaultBeanPreferenceStore,
                names,
                store.coffeeHubLabRoastCacheStore
            )
        }

        let batches = await handles.0?.batches() ?? []
        let events = await handles.0?.events() ?? []
        let beanMeta = await handles.1?.all() ?? [:]
        let batchMeta = await handles.1?.allBatches() ?? [:]
        let prep = await handles.2?.current()
        let defaultBean = try? await handles.3?.current()
        let coffeeHubCache = await handles.5?.snapshot()

        return AiBeansReadOnlySnapshot(
            batches: batches,
            beanMetadata: beanMeta,
            batchMetadata: batchMeta,
            preparation: prep,
            todayEpochDay: BeanCalendarDay.todayEpochDay(),
            metadataAvailable: handles.1 != nil,
            preparationAvailable: handles.2 != nil,
            curveNames: handles.4,
            defaultBean: defaultBean,
            events: events,
            coffeeHubCache: coffeeHubCache
        )
    }

    func isBatchInActiveExtraction(batchId: String) async -> Bool {
        let (isActive, prepStore) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (false, nil as BeanPreparationStore?)
            }
            let active = store.isShotActiveOrUnsettled || store.manualShotActive || store.isStartingExtraction
            return (active, store.beanPreparationStore)
        }
        if let prepStore,
           await BeanLifecycleOps.isBatchInActiveExtraction(batchId: batchId, preparation: prepStore) {
            return true
        }
        if isActive {
            let prep = await prepStore?.current()
            if prep?.batchId == batchId { return true }
        }
        return false
    }

    func isShotActive(shotId: String) async -> Bool {
        let (activeId, isRunning, historyStore) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as String?, false, nil as ShotHistoryStore?)
            }
            let running = store.isShotActiveOrUnsettled || store.manualShotActive || store.isStartingExtraction
            return (store.activeShotId, running, store.shotHistoryStore)
        }
        if isRunning && activeId == shotId {
            return true
        }
        if let historyStore, await historyStore.isActive(id: shotId) {
            return true
        }
        return false
    }

    func isCurveInUse(id: String) async -> Bool {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return false }
            let busy = store.isStartingExtraction || store.isShotActiveOrUnsettled || store.activeSequenceStatus != nil
            guard busy else { return false }
            return store.activeShotCurveId == id
                || store.activeCurveId == id
                || store.activeShotSequenceDoc?.id == id
        }
    }

    func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot {
        let seqStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CurveSequenceStore? }
            return store.curveSequenceStore
        }
        let userDocs = await seqStore?.list() ?? []
        return AiCurveSequencesReadOnlySnapshot(
            sequences: CurveSequenceCatalog.allPresets + userDocs,
            localSequencesAvailable: seqStore != nil
        )
    }

    func curveSequenceDocument(id: String) async -> CurveSequenceDocument? {
        if let preset = CurveSequenceCatalog.find(id: id) {
            return preset
        }
        let seqStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CurveSequenceStore? }
            return store.curveSequenceStore
        }
        return await seqStore?.find(id: id)
    }

    func extractionHistoryEntries() async -> [BrewJournalEntry] {
        let (journal, history) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as BrewJournalStore?, nil as ShotHistoryStore?)
            }
            return (store.brewJournalStore, store.shotHistoryStore)
        }
        let journalEntries = await journal?.entries() ?? []
        let historyEntries = await history?.entries() ?? []
        return BrewJournalStore.mergedWithShotHistory(
            journalEntries: journalEntries,
            historyEntries: historyEntries
        )
    }

    func curveDisplayNames() async -> [String: String] {
        let (customStore, snapshotNames) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as CustomCurveStore?, [String: String]())
            }
            var names: [String: String] = [:]
            for item in store.allCurveLibraryItems {
                names[item.id] = item.name
            }
            for preset in store.builtInAdvancedPresetDocuments {
                names[preset.id] = preset.name
            }
            for factory in store.factoryCurveCatalog?.curves ?? [] where names[factory.id] == nil {
                names[factory.id] = factory.name
            }
            for custom in store.customCurves where names[custom.id] == nil {
                names[custom.id] = custom.name
            }
            for seq in store.userSequences + store.presetSequences where names[seq.id] == nil {
                names[seq.id] = seq.name
            }
            return (store.customCurveStore, names)
        }
        var names = snapshotNames
        if let customStore {
            for doc in await customStore.list() {
                names[doc.id] = doc.name
            }
        }
        return names
    }

    func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] {
        let history = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as ShotHistoryStore? }
            return store.shotHistoryStore
        }
        guard let history else { return [] }
        return try await history.loadSamples(id: shotId)
    }

    func pinnedGhostShotId() async -> String? {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil }
            let trimmed = store.pinnedGhostShotId?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }
    }

    func loadStageMarkers(shotId: String) async -> [ShotStageMarker] {
        let history = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as ShotHistoryStore? }
            return store.shotHistoryStore
        }
        guard let history else { return [] }
        return await history.loadStageMarkers(id: shotId)
    }

    func shotVideoReviewMetadata(shotId: String) async -> AiShotVideoReviewMetadata? {
        let snapshot = await MainActor.run {
            guard let store = box.store,
                  store.sandbox == expectedSandbox,
                  let record = store.mediaRecord(forShotId: shotId),
                  record.transferState == .ready,
                  let videoURL = store.shotVideoFileURL(forShotId: shotId),
                  FileManager.default.fileExists(atPath: videoURL.path) else {
                return nil as (
                    record: ShotMediaRecord,
                    entry: ShotHistoryEntry?,
                    history: ShotHistoryStore?,
                    curveRef: ShotPhysicsCurveReference?
                )?
            }
            let entry = store.historyEntries.first(where: { $0.id == shotId })
            let curveRef = entry.flatMap { store.physicsCurveReference(for: $0.curveId) }
            return (record: record, entry: entry, history: store.shotHistoryStore, curveRef: curveRef)
        }
        guard let snapshot else {
            return AiShotVideoReviewMetadata(hasVideo: false, timelineCalibrated: false)
        }

        let points = (try? await snapshot.history?.loadSamples(id: shotId)) ?? []
        let stageMarkers = await snapshot.history?.loadStageMarkers(id: shotId) ?? []
        let analysis = points.isEmpty
            ? nil
            : ShotPhysicsDiagnostics.analyze(points: points, curve: snapshot.curveRef)
        let shotDurationMs = snapshot.entry?.elapsedMs
            ?? points.map(\.elapsedMs).max()
            ?? snapshot.record.durationMs
        let calibration: ShotVideoTimelineCalibration =
            snapshot.record.calibrationState == .calibrated ? .calibrated : .uncalibrated

        let plan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: shotDurationMs,
            clipDurationMs: snapshot.record.durationMs,
            effectiveVideoStartOffsetMs: snapshot.record.effectiveVideoStartOffsetMs,
            calibrationState: calibration,
            points: points,
            analysis: analysis,
            stageMarkers: stageMarkers,
            maxDetailFrames: 0
        )

        let isCalibrated = plan.timelineCalibrated
        let clipDurationSeconds: Double? = snapshot.record.durationMs > 0
            ? Double(snapshot.record.durationMs) / 1_000.0
            : nil
        let effectiveOffsetSeconds: Double? = isCalibrated
            ? Double(snapshot.record.effectiveVideoStartOffsetMs) / 1_000.0
            : nil
        let keyframeTimestampsSeconds: [Double] = isCalibrated
            ? plan.sheetFrames.compactMap { frame in
                guard let elapsedMs = frame.shotElapsedMs, elapsedMs >= 0 else { return nil }
                return Double(elapsedMs) / 1_000.0
            }
            : []

        return AiShotVideoReviewMetadata(
            hasVideo: true,
            timelineCalibrated: isCalibrated,
            clipDurationSeconds: clipDurationSeconds,
            effectiveOffsetSeconds: effectiveOffsetSeconds,
            keyframeTimestampsSeconds: keyframeTimestampsSeconds
        )
    }

    // MARK: - Zero-Write Draft Proposal Validation & One-Shot Token Staging

    func validateCurveProposal(
        argumentsJSON: String,
        availableImageIds: Set<String>
    ) async throws -> DomainCustomCurveProposal {
        let (customStore, catalog, localeIsZh) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as CustomCurveStore?, nil as BundledFactoryCurveCatalog?, true)
            }
            return (store.customCurveStore, store.factoryCurveCatalog, store.language == .chinese)
        }
        guard let customStore else {
            throw DomainProposalValidationError.unavailable("CustomCurveStore unavailable")
        }
        return try await DomainCurveProposalValidator.validate(
            argumentsJSON: argumentsJSON,
            store: customStore,
            resolveFactory: { id in catalog?.curve(id: id) },
            availableImageIds: availableImageIds,
            resolveAdvancedPreset: { id in
                guard let spec = AdvancedCurveCatalog.template(for: id) else { return nil }
                return try? AdvancedCurveCatalog.toDocument(spec, localeIsZh: localeIsZh)
            }
        )
    }

    func stageCurveDraftToken(
        proposal: DomainCustomCurveProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        let (customStore, catalog, localeIsZh) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as CustomCurveStore?, nil as BundledFactoryCurveCatalog?, true)
            }
            return (store.customCurveStore, store.factoryCurveCatalog, store.language == .chinese)
        }
        guard let customStore else {
            throw DomainProposalValidationError.unavailable("CustomCurveStore unavailable")
        }
        let boxRef = box
        let sandboxRef = expectedSandbox
        return try await DomainEditorDraftTokens.shared.putCurve(
            proposal: proposal,
            store: customStore,
            resolveFactory: { id in catalog?.curve(id: id) },
            originCurrent: {
                let sandboxStillCurrent = await MainActor.run { boxRef.store?.sandbox == sandboxRef }
                guard sandboxStillCurrent else { return false }
                return await originCurrent()
            },
            onCommitted: onCommitted,
            resolveAdvancedPreset: { id in
                guard let spec = AdvancedCurveCatalog.template(for: id) else { return nil }
                return try? AdvancedCurveCatalog.toDocument(spec, localeIsZh: localeIsZh)
            }
        )
    }

    func stageBeanDraftToken(
        proposal: DomainBeanProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        let (inventory, metadata) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as BeanInventoryStore?, nil as BeanMetadataStore?)
            }
            return (store.beanInventoryStore, store.beanMetadataStore)
        }
        guard let inventory, let metadata else {
            throw DomainProposalValidationError.unavailable("Bean stores unavailable")
        }
        let boxRef = box
        let sandboxRef = expectedSandbox
        return try await DomainEditorDraftTokens.shared.putBean(
            proposal: proposal,
            beanExists: { beanId in
                await inventory.batches().contains { $0.batch.bean.id == beanId }
            },
            originCurrent: {
                let sandboxStillCurrent = await MainActor.run { boxRef.store?.sandbox == sandboxRef }
                guard sandboxStillCurrent else { return false }
                return await originCurrent()
            },
            currentFlavor: { beanId in
                await metadata.flavorOf(beanId)
            },
            currentEditSnapshot: { batchId in
                guard let batch = await inventory.batches().first(where: { $0.batch.id == batchId })?.batch else {
                    return nil
                }
                let beanMeta = await metadata.all()[batch.bean.id] ?? BeanMetadata()
                let batchMeta = await metadata.allBatches()[batch.id] ?? BatchMetadata()
                return DomainBeanEditSnapshot.from(batch: batch, beanMeta: beanMeta, batchMeta: batchMeta)
            },
            onCommitted: onCommitted
        )
    }

    func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal {
        let seqStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CurveSequenceStore? }
            return store.curveSequenceStore
        }
        guard let seqStore else {
            throw DomainProposalValidationError.unavailable("CurveSequenceStore unavailable")
        }
        return try await DomainActionProposalValidator.validateSequence(
            argumentsJSON: argumentsJSON,
            store: seqStore
        )
    }

    func stageSequenceDraftToken(
        proposal: DomainSequenceProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        let seqStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CurveSequenceStore? }
            return store.curveSequenceStore
        }
        guard let seqStore else {
            throw DomainProposalValidationError.unavailable("CurveSequenceStore unavailable")
        }
        let boxRef = box
        let sandboxRef = expectedSandbox
        return try await DomainEditorDraftTokens.shared.putSequence(
            proposal: proposal,
            store: seqStore,
            originCurrent: {
                let sandboxStillCurrent = await MainActor.run { boxRef.store?.sandbox == sandboxRef }
                guard sandboxStillCurrent else { return false }
                return await originCurrent()
            },
            onCommitted: onCommitted
        )
    }

    func validateBrewReviewProposal(
        argumentsJSON: String,
        selectedHistoryId: String?
    ) async throws -> DomainBrewReviewProposal {
        let (journal, inventory) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as BrewJournalStore?, nil as BeanInventoryStore?)
            }
            return (store.brewJournalStore, store.beanInventoryStore)
        }
        guard let journal else {
            throw DomainProposalValidationError.unavailable("BrewJournalStore unavailable")
        }
        return try await DomainActionProposalValidator.validateReview(
            argumentsJSON: argumentsJSON,
            journal: journal,
            findBean: { beanId in
                await inventory?.batches().first(where: { $0.batch.bean.id == beanId })?.batch.bean
            },
            selectedHistoryId: selectedHistoryId
        )
    }

    func stageBrewReviewDraftToken(
        proposal: DomainBrewReviewProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        let journal = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as BrewJournalStore? }
            return store.brewJournalStore
        }
        guard let journal else {
            throw DomainProposalValidationError.unavailable("BrewJournalStore unavailable")
        }
        let boxRef = box
        let sandboxRef = expectedSandbox
        return try await DomainEditorDraftTokens.shared.putReview(
            proposal: proposal,
            journal: journal,
            originCurrent: {
                let sandboxStillCurrent = await MainActor.run { boxRef.store?.sandbox == sandboxRef }
                guard sandboxStillCurrent else { return false }
                return await originCurrent()
            },
            onCommitted: onCommitted
        )
    }

    private static func connectionStatusString(for state: DeviceState) -> String {
        switch state {
        case .ready:
            return "connected"
        case .connecting, .discovering, .subscribing, .initializing, .synchronizing:
            return "connecting"
        case .unsupported:
            return "unsupported"
        case .failed:
            return "failed"
        case .disconnected:
            return "disconnected"
        }
    }
}
