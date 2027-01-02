import CryptoKit
import Foundation
import HoyiAI
import HoyiData
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Observation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Workbench Routing, Proposal Display & Handoff Models

/// Read-only snapshot of a shot's recorded video clip and telemetry passed into `AppAiCoordinator`
/// for lazy 3×3 contact sheet planning/rendering (strictly zero BLE or write handles).
struct ShotVisualReviewContext: Sendable {
    let shotId: String
    let record: ShotMediaRecord
    let videoURL: URL
    let sheetCacheURL: URL?
    let detailCacheURL: @Sendable (Int) -> URL?
    let entry: ShotHistoryEntry?
    let points: [ShotPoint]
    let stageMarkers: [ShotStageMarker]
    let physicsAnalysis: ShotPhysicsAnalysis?
}

/// Single-point root sheet request consumed by `AdaptiveRootShell`.
struct AiWorkbenchSheetRequest: Identifiable, Equatable, Sendable {
    enum InitialSection: String, Equatable, Hashable, Sendable {
        case chat
        case providerManager
        case usage
    }

    let id: String
    let contextShotId: String?
    let completionShotId: String?
    let initialSection: InitialSection
    let initialPrompt: String?
    let sessionScopeShotId: String?
    let autoSendPromptIfEmpty: Bool

    init(
        id: String = UUID().uuidString.lowercased(),
        contextShotId: String? = nil,
        completionShotId: String? = nil,
        initialSection: InitialSection = .chat,
        initialPrompt: String? = nil,
        sessionScopeShotId: String? = nil,
        autoSendPromptIfEmpty: Bool = false
    ) {
        self.id = id
        self.contextShotId = contextShotId
        self.completionShotId = completionShotId
        self.initialSection = initialSection
        self.initialPrompt = initialPrompt
        self.sessionScopeShotId = sessionScopeShotId
        self.autoSendPromptIfEmpty = autoSendPromptIfEmpty
    }
}

/// UI lifecycle state for a draft or direct-confirm action card rendered inside the HOYI.AI transcript.
enum AiProposalDisplayStatus: String, Equatable, Hashable, Sendable {
    case pending
    case saved
    case undone
    case stale
    case cancelled
}

/// Transcript-scoped custom curve proposal card state (retains saved/stale badge after commit).
struct AiDisplayedCurveProposal: Identifiable, Equatable, Sendable {
    let id: String
    let proposal: DomainCustomCurveProposal
    let draftToken: String?
    let createdAtMs: Int64
    var status: AiProposalDisplayStatus
}

/// Transcript-scoped action proposal card state covering Bean v3/v4, Sequence, Brew Review,
/// Shot Cleanup, Curve metadata/delete, and Home A-D preset slot actions.
struct AiDisplayedActionProposal: Identifiable, Equatable, Sendable {
    let id: String
    let domain: DomainActionCard.Domain
    let card: DomainActionCard
    let typedProposal: AiTypedActionProposal
    let draftToken: String?
    let createdAtMs: Int64
    var status: AiProposalDisplayStatus
    var canUndo: Bool = false
    var errorNotice: String? = nil
}

/// Active native-editor prefill handoff request carrying a one-shot `DomainEditorDraftTokens.shared` token.
struct AiEditorHandoffRequest: Identifiable, Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case customCurve(proposalId: String, proposal: DomainCustomCurveProposal, draftToken: String)
        case bean(proposalId: String, proposal: DomainBeanProposal, draftToken: String)
        case curveSequence(proposalId: String, proposal: DomainSequenceProposal, draftToken: String)
        case brewReview(proposalId: String, proposal: DomainBrewReviewProposal, draftToken: String)
    }

    let id: String
    let target: Target

    init(id: String = UUID().uuidString.lowercased(), target: Target) {
        self.id = id
        self.target = target
    }

    var proposalId: String {
        switch target {
        case .customCurve(let proposalId, _, _),
             .bean(let proposalId, _, _),
             .curveSequence(let proposalId, _, _),
             .brewReview(let proposalId, _, _):
            return proposalId
        }
    }

    var draftToken: String {
        switch target {
        case .customCurve(_, _, let token),
             .bean(_, _, let token),
             .curveSequence(_, _, let token),
             .brewReview(_, _, let token):
            return token
        }
    }
}

/// Compact 6pt status dot state displayed on `ExtractionView`'s tools button (0pt layout shift).
enum AiExtractionReviewDotState: Equatable, Hashable, Sendable {
    case hidden
    case pending
    case ready
    case failedOrUnknown
}

/// Foreground/background status surfaced on all `HOYI.AI` entry buttons when the AI workbench sheet is closed.
enum AiBackgroundActivityState: Equatable, Hashable, Sendable {
    case idle
    case running
    case unreadCompleted
    case unreadFailed
}

/// Result of a bounded, non-redirect provider connection check.
struct AiConnectionTestResult: Equatable, Sendable {
    let profileId: String
    let succeeded: Bool
    let message: String
    let testedAtMs: Int64
}

// MARK: - Sandbox-Isolated Multi-Provider AI Coordinator

/// `@MainActor` sandbox-isolated coordinator bridging four-protocol `HoyiAI` (Live) or
/// four-protocol offline `AiMockDemoEngine` (Mock) to SwiftUI views.
///
/// Hard architectural invariants:
/// - **Zero BLE / machine control handles**: never holds `LiveRuntimeBridge`, `CentralManagerCoordinator`,
///   `GattQueue`, or `ExtractionController`.
/// - **Zero direct domain writes**: every curve/bean/sequence/review suggestion goes through
///   `HoyiData/DomainBridge/` anti-ABA validators and `DomainEditorDraftTokens.shared` into a native
///   SwiftUI editor where the user explicitly taps Save.
/// - **Strict `.live` vs `.mock` isolation**: Live uses `KeychainCredentialVault` + `<base>/live/ai/`;
///   Mock uses an isolated `InMemoryCredentialVault` + `<base>/mock-sandbox/` + zero `URLSession`.
/// - **Backup-restore concurrency barrier**: `prepareForBackupRestore()` cancels all in-flight chat,
///   compaction, OCR, connection-test, and automatic shot-review tasks and invalidates all draft tokens
///   & completion tickets BEFORE `AppBackupEngine.restoreBackup` swaps files on disk.
@MainActor
@Observable
final class AppAiCoordinator {
    // MARK: - Immutable Sandbox & Core HoyiAI Services

    let runtimeMode: AppRuntimeMode
    let sandbox: StorageSandbox
    let keyStore: AiKeyStore
    let profileStore: AiProviderProfileStore?
    let sessionStore: AiSessionStore
    let attachmentVault: AiAttachmentVault
    let imageVault: AiPrivateImageVault
    let usageStore: AiUsageStore
    let consentPolicy: AiConsentPolicy
    let proposalCoordinators: AiProposalSessionCoordinators
    let curveCardCollector: AiCurveCardCollector
    let attachmentConversation: AiAttachmentConversation
    let shotReviewPreferences: ShotReviewPreferences
    let completionShotReview: CompletionShotReview

    private(set) var automaticShotReviewController: AutomaticShotReviewController?
    private(set) var chatEngine: AiChatEngine?
    private(set) var mockDemoEngine: AiMockDemoEngine?

    private let credentialVault: any CredentialVault
    private let preferencesStore: PreferencesStore
    private let diagnostics: AiDiagnosticRecorder
    private let dataSource: any AiReadOnlyDataSource
    private let transport: AiSafeTransport?
    private var aiAnalysisReportStore: AiAnalysisReportStore?
    private let resolveReportMetadata: @MainActor (String?) -> (curveId: String?, curveName: String?, beanName: String?)
    private let onShotReviewLedgerDidChange: @MainActor () async -> Void
    private let onAiAnalysisReportDidChange: @MainActor () async -> Void
    private let onAiSessionDidChange: @MainActor () async -> Void
    private let onExecuteDirectAction: @MainActor (AiTypedActionProposal, Set<String>?) async throws -> AiDirectActionUndoToken
    private let onUndoDirectAction: @MainActor (AiDirectActionUndoToken) async throws -> Bool
    private let loadShotRecordForReview: @MainActor (String) async -> (entry: ShotHistoryEntry, points: [ShotPoint])?
    private let isAutoAttachShotVideoInDeepReviewEnabled: @MainActor () -> Bool
    private let loadShotVisualContext: @MainActor (String) async -> ShotVisualReviewContext?
    private let awaitShotVisualContext: @MainActor (String, Double) async -> ShotVisualReviewContext?
    private let persistAttachmentPreview: @MainActor (Data, String) -> String?
    private let localeIsZhProvider: @MainActor () -> Bool
    private let portableSessionSync: PortableAiSessionSync?
    @ObservationIgnored private var directActionUndoTokens: [String: AiDirectActionUndoToken] = [:]

    // MARK: - Observable Provider, Key & Capability State

    private(set) var profiles: [AiProviderProfile]
    private(set) var activeProfile: AiProviderProfile
    private(set) var shotReviewProfileId: String? = nil
    private(set) var profileKeyPresence: [String: Bool] = [:]
    private(set) var consentAcceptedProfileIds: Set<String> = []
    private(set) var isTestingConnection: Bool = false
    private(set) var lastConnectionTestResult: AiConnectionTestResult? = nil

    // MARK: - Observable Reasoning, Transcript, Streaming & Budget State

    private(set) var reasoningEffort: AiReasoningEffort = .defaultEffort
    var thinkingEnabled: Bool = true
    private(set) var transcript: [AiTranscriptMessage] = []
    private(set) var sessionGeneration: UInt64 = 1
    private(set) var sessionLockReason: AiSessionUnreadableReason? = nil
    private(set) var isStreaming: Bool = false
    private(set) var isWorkbenchPresented: Bool = false
    private(set) var hasUnreadBackgroundCompletion: Bool = false
    private(set) var hasUnreadBackgroundFailure: Bool = false
    private(set) var streamPreview: AiStreamPreview = AiStreamPreview()
    private(set) var estimatedContextTokens: Int = 0
    private(set) var contextBudgetTokens: Int = AiContextPolicy.maxInputBudgetTokens
    private(set) var activeSessionScopeShotId: String? = nil
    private(set) var perShotAiSessionIds: Set<String> = []
    private(set) var activeContextShotId: String? = nil
    private(set) var lastFailure: AiFailure? = nil
    private(set) var lastErrorMessage: String? = nil

    // MARK: - Observable Attachments & Dual-Track OCR State

    private(set) var draftAttachments: [AiPreparedAttachment] = []
    private(set) var isExtractingDocument: Bool = false

    // MARK: - Observable Proposals, Cards & Editor Handoff State

    private(set) var presentedCurveCards: [AiCurveRecommendationCard] = []
    private(set) var pendingCurveProposal: AiPendingCurveProposal? = nil
    private(set) var pendingActionProposals: [AiPendingActionProposal] = []
    /// Deferred provider-manager presentation triggered from a nested curve editor handoff.
    enum PendingProviderManagerPresentation: Equatable, Sendable {
        case none
        case immediate
        case afterEditorHandoffDismiss
    }

    private(set) var displayedCurveProposals: [AiDisplayedCurveProposal] = []
    private(set) var displayedActionProposals: [AiDisplayedActionProposal] = []
    var activeEditorHandoff: AiEditorHandoffRequest? = nil
    var pendingComposerPrompt: String? = nil
    var pendingProviderManagerPresentation: PendingProviderManagerPresentation = .none

    // MARK: - Observable Usage State

    private(set) var deviceUsageSnapshot: AiUsageSnapshot = AiUsageSnapshot()
    private(set) var sessionUsage: AiTokenUsage = AiTokenUsage()
    private(set) var sessionRequestCount: Int64 = 0
    private(set) var sessionOcrPages: Int64 = 0
    private(set) var sessionWebSearches: Int64 = 0

    // MARK: - Observable Automatic Shot Review & Extraction Status Dot State

    private(set) var shotReviewAuthorization = ShotReviewAuthorizationSnapshot(
        enabledInPreferences: false,
        boundProfileId: nil,
        hasValidKeychainGrant: false,
        epochMatches: false,
        revocationUnconfirmed: false,
        consentRevision: 1
    )
    /// Offline synthetic 3-line shot review toggle for Mock mode (defaults ON for zero-network demo;
    /// Live mode strictly obeys dual-gated `ShotReviewPreferences`, default OFF).
    private(set) var mockAutoShotReviewEnabled: Bool
    /// Opt-in visual auto-review toggle for Mock mode (defaults OFF, mirroring Keychain Grant v2).
    private(set) var mockVisualAutoShotReviewEnabled: Bool = false
    private(set) var autoShotReviewErrorBanner: String? = nil
    private(set) var completionReviewTicket: CompletionShotReviewTicket? = nil
    private(set) var completionReviewResult: ShotReviewResult? = nil

    // MARK: - Observable Lifecycle State

    private(set) var isBackupRestoreInFlight: Bool = false
    private(set) var isBootstrapped: Bool = false

    // MARK: - Private Concurrency & Mock Slot State

    private final class ObserverTokenBox: @unchecked Sendable {
        private let lock = NSLock()
        private var token: UUID?

        func store(_ value: UUID?) {
            lock.withLock { token = value }
        }

        func take() -> UUID? {
            lock.withLock {
                let current = token
                token = nil
                return current
            }
        }
    }

    private struct StagedVisualAttachmentMeta {
        let draftAttachmentId: String
        let deterministicAttachmentId: String
        let kind: AiTranscriptAttachmentKind
        let title: String
        let shotId: String
        let timelineCalibrated: Bool
        let shotElapsedMs: Int64?
        let jpegData: Data
    }

    private struct StagedShotVisualContext {
        let shotId: String
        let profileId: String
        let signature: String
        var attachmentIds: Set<String>
        var attachmentsById: [String: StagedVisualAttachmentMeta]
        let metadataJSON: String
    }

    private var lifecycleGeneration: UInt64 = 1
    private let keyMutationObserverBox = ObserverTokenBox()
    private var activeTurnTask: Task<Void, Never>?
    #if canImport(UIKit)
    @ObservationIgnored private var activeTurnBackgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    #endif
    private var activeOcrTasks: [String: Task<Void, Never>] = [:]
    private var activeConnectionTestTask: Task<AiConnectionTestResult, Never>?
    private var activeShotReviewTasks: [String: Task<AutomaticShotReviewOutcome, Never>] = [:]
    private var activeVisualStagingTask: Task<[AiPreparedAttachment], Never>?
    private var activeVisualStagingShotId: String? = nil
    private var visualStagingGeneration: UInt64 = 0
    private var stagedShotVisualContext: StagedShotVisualContext? = nil
    private var dismissedAutoVisualShotId: String? = nil
    private var mockVisualBoundProfileId: String? = nil
    private var mockVisualBoundBaseURL: String? = nil
    private var mockVisualBoundEpoch: String? = nil
    private var mockTranscriptsBySlot: [String: [AiTranscriptMessage]] = [:]
    private var mockDemoDrafts: [AiPreparedAttachment] = []
    private var mockDemoExtractedTexts: [String: String] = [:]

    // MARK: - Computed Properties for Wave 3B UI

    var isMockMode: Bool { runtimeMode == .mock }
    var backgroundActivityState: AiBackgroundActivityState {
        if isStreaming && !isWorkbenchPresented {
            return .running
        }
        if hasUnreadBackgroundFailure {
            return .unreadFailed
        }
        if hasUnreadBackgroundCompletion {
            return .unreadCompleted
        }
        return .idle
    }
    var activeProfileId: String { activeProfile.id }
    var activeModelId: String { activeProfile.modelId }
    var activeCapabilities: AiProviderCapabilities { activeProfile.capabilities }
    var supportsVision: Bool { AiModelPolicy.supportsVision(for: activeProfile, modelId: activeProfile.modelId) }
    var activeModelSupportsVision: Bool { supportsVision }
    var supportsReasoningEffort: Bool { activeProfile.capabilities.supportsReasoningEffort }
    var supportsWebSearch: Bool { activeProfile.capabilities.supportsWebSearch }
    var supportsCloudOcr: Bool { activeProfile.capabilities.supportsCloudOcr }
    var effectiveDocumentExtractionMode: AiDocumentExtractionMode { activeProfile.effectiveDocumentExtractionMode }
    var presetCatalog: [AiProviderPreset] { AiProviderPresetCatalog.allPresets }

    var availableToolNames: [String] {
        AiMockDemoEngine.availableToolNames(for: activeProfile)
    }

    var availableToolCount: Int {
        availableToolNames.count
    }

    var compactionThresholdTokens: Int {
        AiContextPolicy.compactionThresholdTokens(for: activeProfile.capabilities.contextWindowTokens)
    }

    var effectiveShotReviewProfile: AiProviderProfile {
        if let designatedId = shotReviewProfileId,
           let match = profiles.first(where: { $0.id == designatedId }) {
            return match
        }
        return activeProfile
    }

    var effectiveShotReviewModelId: String {
        AiModelPolicy.effectiveShotReviewModelId(for: effectiveShotReviewProfile)
    }

    var effectiveShotReviewSupportsVision: Bool {
        AiModelPolicy.supportsVision(
            for: effectiveShotReviewProfile,
            modelId: effectiveShotReviewModelId
        )
    }

    var activeProfileHasApiKeyOrAllowedEmpty: Bool {
        if isMockMode { return true }
        return activeProfile.allowsEmptyApiKey || hasApiKey(forProfileId: activeProfile.id)
    }

    var effectiveShotReviewHasApiKeyOrAllowedEmpty: Bool {
        if isMockMode { return true }
        let profile = effectiveShotReviewProfile
        return profile.allowsEmptyApiKey || hasApiKey(forProfileId: profile.id)
    }

    var hasAcceptedConsentForActiveProfile: Bool {
        isMockMode || consentAcceptedProfileIds.contains(activeProfile.id)
    }

    var pendingOcrDrafts: [AiPreparedAttachment] {
        draftAttachments.filter { $0.kind == .document && $0.ocrRecord != nil }
    }

    var hasUnreadyDocumentDrafts: Bool {
        draftAttachments.contains { $0.kind == .document && !$0.isReadyForSend }
    }

    var hasVisionBlockedImageDrafts: Bool {
        !supportsVision && draftAttachments.contains { $0.kind == .image }
    }

    var canSendCurrentTurn: Bool {
        !isStreaming
            && !isBackupRestoreInFlight
            && sessionLockReason == nil
            && !hasUnreadyDocumentDrafts
            && !hasVisionBlockedImageDrafts
    }

    var isAutoShotReviewEnabled: Bool {
        isMockMode ? mockAutoShotReviewEnabled : shotReviewAuthorization.isAuthorized
    }

    var isAutoShotReviewRevocationUnconfirmed: Bool {
        !isMockMode && shotReviewAuthorization.revocationUnconfirmed
    }

    var isVisualAutoShotReviewAuthorized: Bool {
        shotReviewAuthorization.isVisualAuthorized
    }

    var visualAutoShotReviewRevocationUnconfirmed: Bool {
        !isMockMode && shotReviewAuthorization.revocationUnconfirmed
    }

    var effectiveAutoShotReviewBanner: String? {
        if isAutoShotReviewRevocationUnconfirmed {
            return localeIsZhProvider()
                ? ShotReviewPreferences.revocationWarningZh
                : ShotReviewPreferences.revocationWarningEn
        }
        return autoShotReviewErrorBanner
    }

    var extractionReviewDotState: AiExtractionReviewDotState {
        guard completionReviewTicket != nil else { return .hidden }
        guard let result = completionReviewResult else { return .pending }
        switch result.status {
        case .pending:
            return .pending
        case .ready:
            return .ready
        case .failed, .unknown:
            return .failedOrUnknown
        }
    }

    // MARK: - Initialization

    init(
        sandbox: StorageSandbox,
        preferencesStore: PreferencesStore,
        liveCredentialVault: (any CredentialVault)?,
        shotReviewAttemptsStore: ShotReviewAttemptsStore?,
        aiAnalysisReportStore: AiAnalysisReportStore? = nil,
        mockStores: AiMockSandboxStores?,
        traceStore: TraceStore?,
        dataSource: any AiReadOnlyDataSource,
        resolveReportMetadata: @escaping @MainActor (String?) -> (curveId: String?, curveName: String?, beanName: String?) = { _ in (nil, nil, nil) },
        onShotReviewLedgerDidChange: @escaping @MainActor () async -> Void,
        onAiAnalysisReportDidChange: @escaping @MainActor () async -> Void = {},
        onAiSessionDidChange: @escaping @MainActor () async -> Void = {},
        onExecuteDirectAction: @escaping @MainActor (AiTypedActionProposal, Set<String>?) async throws -> AiDirectActionUndoToken = { _, _ in
            throw DomainProposalValidationError.unavailable("Direct action executor unavailable")
        },
        onUndoDirectAction: @escaping @MainActor (AiDirectActionUndoToken) async throws -> Bool = { _ in false },
        loadShotRecordForReview: @escaping @MainActor (String) async -> (entry: ShotHistoryEntry, points: [ShotPoint])?,
        isAutoAttachShotVideoInDeepReviewEnabled: @escaping @MainActor () -> Bool = { true },
        loadShotVisualContext: @escaping @MainActor (String) async -> ShotVisualReviewContext? = { _ in nil },
        awaitShotVisualContext: @escaping @MainActor (String, Double) async -> ShotVisualReviewContext? = { _, _ in nil },
        persistAttachmentPreview: @escaping @MainActor (Data, String) -> String? = { _, _ in nil },
        localeIsZh: @escaping @MainActor () -> Bool
    ) {
        self.runtimeMode = sandbox.mode
        self.sandbox = sandbox
        self.preferencesStore = preferencesStore
        self.dataSource = dataSource
        self.aiAnalysisReportStore = aiAnalysisReportStore
        self.resolveReportMetadata = resolveReportMetadata
        self.onShotReviewLedgerDidChange = onShotReviewLedgerDidChange
        self.onAiAnalysisReportDidChange = onAiAnalysisReportDidChange
        self.onAiSessionDidChange = onAiSessionDidChange
        self.onExecuteDirectAction = onExecuteDirectAction
        self.onUndoDirectAction = onUndoDirectAction
        self.loadShotRecordForReview = loadShotRecordForReview
        self.isAutoAttachShotVideoInDeepReviewEnabled = isAutoAttachShotVideoInDeepReviewEnabled
        self.loadShotVisualContext = loadShotVisualContext
        self.awaitShotVisualContext = awaitShotVisualContext
        self.persistAttachmentPreview = persistAttachmentPreview
        self.localeIsZhProvider = localeIsZh

        let recorder = AiDiagnosticRecorder(traceStore: traceStore)
        self.diagnostics = recorder

        // Strict credential vault isolation: Live uses KeychainCredentialVault; Mock ALWAYS uses fresh InMemoryCredentialVault.
        let resolvedVault: any CredentialVault
        if sandbox.mode == .live {
            resolvedVault = liveCredentialVault ?? sandbox.makeCredentialVault()
        } else {
            resolvedVault = InMemoryCredentialVault()
        }
        self.credentialVault = resolvedVault

        let resolvedSharedBackend = SharedAiKeychainRuntimeFactory.makeBackendIfAvailable(mode: sandbox.mode)
        let resolvedKeyStore = AiKeyStore(
            vault: resolvedVault,
            preferencesDirectory: sandbox.preferencesDirectory,
            diagnostics: recorder,
            sharedKeychainBackend: resolvedSharedBackend
        )
        self.keyStore = resolvedKeyStore
        self.sessionStore = AiSessionStore(sandbox: sandbox, keyStore: resolvedKeyStore, diagnostics: recorder)
        self.attachmentVault = AiAttachmentVault(sandbox: sandbox, keyStore: resolvedKeyStore)
        self.imageVault = AiPrivateImageVault(sandbox: sandbox, keyStore: resolvedKeyStore)
        self.usageStore = AiUsageStore(sandbox: sandbox)
        self.consentPolicy = AiConsentPolicy(preferencesStore: preferencesStore)
        self.proposalCoordinators = AiProposalSessionCoordinators(draftTokens: .shared)
        self.curveCardCollector = AiCurveCardCollector()
        self.shotReviewPreferences = ShotReviewPreferences(
            preferencesStore: preferencesStore,
            vault: resolvedVault,
            keyStore: resolvedKeyStore
        )
        self.completionShotReview = CompletionShotReview()
        self.mockAutoShotReviewEnabled = (sandbox.mode == .mock)

        if sandbox.mode == .mock {
            // 100% offline four-protocol Mock advisor (strictly ZERO URLSession / transport).
            let demoProfiles = AiMockDemoEngine.defaultDemoProfiles()
            self.profiles = demoProfiles
            self.activeProfile = demoProfiles[0]
            self.profileStore = nil
            self.portableSessionSync = nil
            self.transport = nil
            self.chatEngine = nil
            self.automaticShotReviewController = nil
            if let mockStores {
                self.mockDemoEngine = AiMockDemoEngine(stores: mockStores)
            } else {
                self.mockDemoEngine = try? AiMockDemoEngine(sandbox: sandbox)
            }
            self.attachmentConversation = AiAttachmentConversation(
                sandbox: sandbox,
                attachmentVault: attachmentVault,
                imageVault: imageVault,
                keyStore: resolvedKeyStore,
                ocrClient: nil,
                diagnostics: recorder
            )
        } else {
            // Real 4-protocol Live advisor over ephemeral no-redirect AiSafeTransport.
            let liveTransport = AiSafeTransport(keyStore: resolvedKeyStore, diagnostics: recorder)
            self.transport = liveTransport
            self.mockDemoEngine = nil

            let resolvedProfileStore = try? AiProviderProfileStore(sandbox: sandbox, keyStore: resolvedKeyStore)
            self.profileStore = resolvedProfileStore
            if let resolvedProfileStore {
                self.portableSessionSync = PortableAiSessionSync(
                    sandbox: sandbox,
                    sessionStore: sessionStore,
                    profileStore: resolvedProfileStore
                )
            } else {
                self.portableSessionSync = nil
            }
            let defaultDeepSeek = AiProviderPresetCatalog.defaultDeepSeekProfile()
            self.profiles = [defaultDeepSeek]
            self.activeProfile = defaultDeepSeek

            let webSearchClient = AiWebSearchClient(transport: liveTransport)
            let toolRegistry = AiToolRegistry(
                dataSource: dataSource,
                proposals: proposalCoordinators,
                curveCardCollector: curveCardCollector,
                webSearchClient: webSearchClient
            )
            if let resolvedProfileStore {
                self.chatEngine = AiChatEngine(
                    profileStore: resolvedProfileStore,
                    keyStore: resolvedKeyStore,
                    sessionStore: sessionStore,
                    usageStore: usageStore,
                    transport: liveTransport,
                    toolExecutor: toolRegistry,
                    proposalCoordinators: proposalCoordinators,
                    diagnostics: recorder
                )
                if let attemptsStore = shotReviewAttemptsStore {
                    self.automaticShotReviewController = AutomaticShotReviewController(
                        attemptsStore: attemptsStore,
                        preferences: shotReviewPreferences,
                        profileStore: resolvedProfileStore,
                        keyStore: resolvedKeyStore,
                        transport: liveTransport,
                        diagnostics: recorder,
                        isMockMode: false
                    )
                } else {
                    self.automaticShotReviewController = nil
                }
            } else {
                self.chatEngine = nil
                self.automaticShotReviewController = nil
            }

            let ocrClient = AiDocumentOcrClient(transport: liveTransport)
            self.attachmentConversation = AiAttachmentConversation(
                sandbox: sandbox,
                attachmentVault: attachmentVault,
                imageVault: imageVault,
                keyStore: resolvedKeyStore,
                ocrClient: ocrClient,
                diagnostics: recorder
            )
        }

        self.contextBudgetTokens = AiContextPolicy.workingBudgetTokens(
            for: self.activeProfile.capabilities.contextWindowTokens
        )

        let observerToken = resolvedKeyStore.observeMutation { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleKeyStoreMutation()
            }
        }
        self.keyMutationObserverBox.store(observerToken)
    }

    deinit {
        if let token = keyMutationObserverBox.take() {
            keyStore.removeObserver(token)
        }
    }

    // MARK: - Lifecycle: Bootstrap, Backup-Restore Barrier & Sandbox Teardown

    func bootstrap() async {
        guard !isBootstrapped else { return }
        let expectedGen = lifecycleGeneration

        if isMockMode {
            if let mockEngine = mockDemoEngine {
                profiles = await mockEngine.allProfiles()
                activeProfile = await mockEngine.activeProfile()
            }
        } else if let profileStore {
            let snap = await profileStore.snapshot()
            profiles = snap.profiles
            activeProfile = await profileStore.activeProfile()
            shotReviewProfileId = snap.shotReviewProfileId
        }
        guard lifecycleGeneration == expectedGen else { return }

        await reloadReasoningEffortFromStore()
        await refreshKeyPresenceAndConsent()
        await refreshShotReviewAuthorization()
        await refreshUsageSnapshot()
        await refreshDraftAttachments()
        await refreshPerShotSessionIds()
        await loadActiveSessionIntoUI()
        guard lifecycleGeneration == expectedGen else { return }

        isBootstrapped = true
    }

    /// Pre-restore concurrency barrier: MUST run BEFORE `AppBackupEngine.restoreBackup` touches disk.
    ///
    /// Cancels all in-flight chat, compaction, OCR, connection-test, and automatic shot-review tasks,
    /// invalidates `DomainEditorDraftTokens.shared`, `AiProposalSessionCoordinators`, and
    /// `CompletionShotReview`, and latches `isBackupRestoreInFlight` so stale completions never write back.
    func prepareForBackupRestore() async {
        isBackupRestoreInFlight = true
        lifecycleGeneration &+= 1

        // 1. Cancel all in-flight chat & compaction turns.
        activeTurnTask?.cancel()
        if let turnTask = activeTurnTask {
            await turnTask.value
            activeTurnTask = nil
        }
        await chatEngine?.cancelActiveTurn()

        // 2. Cancel all in-flight OCR / local extraction tasks.
        let runningOcr = activeOcrTasks
        activeOcrTasks.removeAll()
        for task in runningOcr.values {
            task.cancel()
        }
        await attachmentConversation.cancelAllActiveExtractions()
        for task in runningOcr.values {
            await task.value
        }

        // 3. Cancel any connection test & visual staging.
        activeConnectionTestTask?.cancel()
        if let testTask = activeConnectionTestTask {
            _ = await testTask.value
            activeConnectionTestTask = nil
        }
        visualStagingGeneration &+= 1
        activeVisualStagingTask?.cancel()
        activeVisualStagingTask = nil
        activeVisualStagingShotId = nil
        stagedShotVisualContext = nil
        dismissedAutoVisualShotId = nil

        // 4. Cancel all in-flight automatic shot reviews & latch restore barrier BEFORE disk swap.
        let runningReviews = activeShotReviewTasks
        activeShotReviewTasks.removeAll()
        for task in runningReviews.values {
            task.cancel()
        }
        await automaticShotReviewController?.cancelAllForBackupRestore()
        for task in runningReviews.values {
            _ = await task.value
        }

        // 5. Invalidate all editor draft tokens, pending proposals, and one-shot completion tickets.
        await DomainEditorDraftTokens.shared.invalidateAll()
        await proposalCoordinators.cancelAll()
        await completionShotReview.invalidate()

        // 6. Clear transient UI state cleanly.
        activeEditorHandoff = nil
        pendingComposerPrompt = nil
        pendingProviderManagerPresentation = .none
        completionReviewTicket = nil
        completionReviewResult = nil
        pendingCurveProposal = nil
        pendingActionProposals = []
        displayedCurveProposals = []
        displayedActionProposals = []
        directActionUndoTokens.removeAll()
        presentedCurveCards = []
        isStreaming = false
        hasUnreadBackgroundCompletion = false
        hasUnreadBackgroundFailure = false
        endActiveTurnBackgroundTaskIfNeeded()
        isExtractingDocument = false
        isTestingConnection = false
        streamPreview = AiStreamPreview()
        sessionGeneration &+= 1
    }

    /// Post-restore reload: rebinds fresh post-restore stores, reloads `ShotReviewAttemptsStore`,
    /// `publishRetained`, `PreferenceGroup.aiReasoning`, Provider profiles, and shot-review authorization,
    /// then lifts the restore barrier cleanly.
    func reloadAfterBackupRestore(
        retainedShotIds: Set<String>,
        shotReviewAttemptsStore: ShotReviewAttemptsStore?,
        aiAnalysisReportStore: AiAnalysisReportStore? = nil,
        mockStores: AiMockSandboxStores?
    ) async {
        if let aiAnalysisReportStore {
            self.aiAnalysisReportStore = aiAnalysisReportStore
        }
        await self.aiAnalysisReportStore?.reloadFromDisk()
        // Rebind freshly instantiated post-restore stores so actor identity (`===`) matches AppShellStore.
        if isMockMode {
            if let mockStores {
                let previousActiveId = activeProfile.id
                let previousModelId = activeProfile.modelId
                let previousDocMode = activeProfile.documentExtractionMode
                let engine = AiMockDemoEngine(stores: mockStores)
                if (try? await engine.selectProfile(id: previousActiveId)) != nil {
                    _ = try? await engine.setModel(profileId: previousActiveId, modelId: previousModelId)
                    _ = try? await engine.setDocumentExtractionMode(profileId: previousActiveId, mode: previousDocMode)
                }
                mockDemoEngine = engine
            }
            if let attempts = shotReviewAttemptsStore {
                await attempts.reloadFromDisk()
                await attempts.publishRetained(retainedShotIds)
            }
        } else {
            if let attempts = shotReviewAttemptsStore {
                await attempts.reloadFromDisk()
                await attempts.publishRetained(retainedShotIds)
                if let profileStore, let transport {
                    automaticShotReviewController = AutomaticShotReviewController(
                        attemptsStore: attempts,
                        preferences: shotReviewPreferences,
                        profileStore: profileStore,
                        keyStore: keyStore,
                        transport: transport,
                        diagnostics: diagnostics,
                        isMockMode: false
                    )
                }
            } else {
                await automaticShotReviewController?.resumeAfterBackupRestore()
            }

            if let profileStore {
                let snap = await profileStore.snapshot()
                profiles = snap.profiles
                activeProfile = await profileStore.activeProfile()
                shotReviewProfileId = snap.shotReviewProfileId
            }
        }

        await reloadReasoningEffortFromStore()
        await refreshKeyPresenceAndConsent()
        await refreshShotReviewAuthorization()
        await refreshUsageSnapshot()
        await refreshDraftAttachments()
        if let scopedId = activeSessionScopeShotId, !retainedShotIds.contains(scopedId) {
            activeSessionScopeShotId = nil
            activeContextShotId = nil
        }
        await refreshPerShotSessionIds()
        await loadActiveSessionIntoUI()

        isBackupRestoreInFlight = false
        sessionGeneration &+= 1
        await onShotReviewLedgerDidChange()
    }

    /// Complete teardown invoked BEFORE switching `.live <-> .mock` sandboxes.
    func teardownForSandboxSwitch() async {
        lifecycleGeneration &+= 1
        if let token = keyMutationObserverBox.take() {
            keyStore.removeObserver(token)
        }

        activeTurnTask?.cancel()
        if let turnTask = activeTurnTask {
            await turnTask.value
            activeTurnTask = nil
        }
        await chatEngine?.cancelActiveTurn()

        let runningOcr = activeOcrTasks
        activeOcrTasks.removeAll()
        for task in runningOcr.values {
            task.cancel()
        }
        await attachmentConversation.cancelAllActiveExtractions()
        for task in runningOcr.values {
            await task.value
        }

        activeConnectionTestTask?.cancel()
        if let testTask = activeConnectionTestTask {
            _ = await testTask.value
            activeConnectionTestTask = nil
        }
        visualStagingGeneration &+= 1
        activeVisualStagingTask?.cancel()
        activeVisualStagingTask = nil
        activeVisualStagingShotId = nil
        stagedShotVisualContext = nil
        dismissedAutoVisualShotId = nil

        let runningReviews = activeShotReviewTasks
        activeShotReviewTasks.removeAll()
        for task in runningReviews.values {
            task.cancel()
        }
        await automaticShotReviewController?.cancelAllInFlight()
        for task in runningReviews.values {
            _ = await task.value
        }

        await proposalCoordinators.cancelAll()
        await completionShotReview.invalidate()
        await DomainEditorDraftTokens.shared.invalidateAll()

        activeEditorHandoff = nil
        pendingComposerPrompt = nil
        pendingProviderManagerPresentation = .none
        completionReviewTicket = nil
        completionReviewResult = nil
        pendingCurveProposal = nil
        pendingActionProposals = []
        displayedCurveProposals = []
        displayedActionProposals = []
        directActionUndoTokens.removeAll()
        presentedCurveCards = []
        mockDemoDrafts = []
        mockDemoExtractedTexts = [:]
        draftAttachments = []
        transcript = []
        activeSessionScopeShotId = nil
        activeContextShotId = nil
        perShotAiSessionIds = []
        isStreaming = false
        hasUnreadBackgroundCompletion = false
        hasUnreadBackgroundFailure = false
        endActiveTurnBackgroundTaskIfNeeded()
        isExtractingDocument = false
        isTestingConnection = false
        streamPreview = AiStreamPreview()
        sessionGeneration &+= 1
    }

    // MARK: - Provider & Profile Management

    func hasApiKey(forProfileId profileId: String) -> Bool {
        profileKeyPresence[profileId] ?? keyStore.hasApiKey(forProfileId: profileId)
    }

    /// Inline validation for `AiProviderEditorSheet` enforcing `AiEndpointPolicy` & `AiModelPolicy`.
    /// Returns `nil` when valid, or a localized human-readable error string (zero internal enum jargon).
    func validateProfileDraft(_ profile: AiProviderProfile) -> String? {
        let zh = localeIsZhProvider()
        guard AiProviderProfile.isValidProfileId(profile.id) else {
            return zh ? "配置标识格式无效。" : "Invalid profile identifier."
        }
        let trimmedName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.utf16.count <= 80 else {
            return zh ? "请输入 1 至 80 字的配置名称。" : "Enter a profile name between 1 and 80 characters."
        }
        guard AiModelPolicy.isValidModelId(profile.modelId, protocolKind: profile.protocolKind) else {
            return zh ? "模型名称格式不受当前协议支持。" : "Model name is not valid for the selected protocol."
        }
        do {
            _ = try AiEndpointPolicy.resolveChatURL(for: profile)
            return nil
        } catch let failure as AiFailure {
            return localizedMessage(for: failure)
        } catch {
            return zh ? "服务地址不符合安全规则。" : "Endpoint URL failed security validation."
        }
    }

    /// Switches the active Provider Profile (increments ONLY `revision`, NEVER rotates `credentialEpoch`).
    func switchActiveProfile(id: String) async {
        guard !isBackupRestoreInFlight else { return }
        clearError()

        if isMockMode {
            guard let target = profiles.first(where: { $0.id == id }) else { return }
            await cancelActiveTurn()
            await proposalCoordinators.cancelAll()
            await completionShotReview.invalidate()
            _ = keyStore.notifyActiveSelectionChanged()
            if let engine = mockDemoEngine {
                _ = try? await engine.selectProfile(id: id)
            }
            activeProfile = target
            resetTurnEphemeralUIState()
            if stagedShotVisualContext?.profileId != target.id {
                await clearAutoStagedShotVisualAttachments()
            }
            loadMockSlotIntoUI()
            await refreshDraftAttachments()
            await refreshShotReviewAuthorization()
            return
        }

        guard let chatEngine else { return }
        activeTurnTask?.cancel()
        if let turnTask = activeTurnTask {
            await turnTask.value
            activeTurnTask = nil
        }
        isStreaming = false

        do {
            let result = try await chatEngine.switchActiveProfile(id: id)
            activeProfile = result.profile
            if let profileStore {
                profiles = await profileStore.allProfiles()
            }
            resetTurnEphemeralUIState()
            if stagedShotVisualContext?.profileId != result.profile.id {
                await clearAutoStagedShotVisualAttachments()
            }
            applyLoadedSessionState(result.sessionState)
            await refreshKeyPresenceAndConsent()
            await refreshShotReviewAuthorization()
        } catch {
            presentError(error)
        }
    }

    /// Switches the model ID on an existing profile (e.g. `deepseek-flash` <-> `deepseek-v4-pro`).
    /// Increments ONLY `revision` so encrypted sessions and auto-review grants remain intact.
    func switchActiveModel(profileId: String, modelId: String) async {
        guard !isBackupRestoreInFlight else { return }
        clearError()

        if isMockMode {
            guard let index = profiles.firstIndex(where: { $0.id == profileId }) else { return }
            let existing = profiles[index]
            guard AiModelPolicy.isValidModelId(modelId, protocolKind: existing.protocolKind) else {
                presentError(AiFailure(kind: .badRequest, providerReason: .invalidModel, providerParameter: .model))
                return
            }
            await cancelActiveTurn()
            await proposalCoordinators.cancelAll()
            await completionShotReview.invalidate()
            _ = keyStore.notifyActiveSelectionChanged()

            let updated: AiProviderProfile
            if let engine = mockDemoEngine,
               let synced = try? await engine.setModel(profileId: profileId, modelId: modelId) {
                updated = synced
            } else {
                updated = AiProviderProfile(
                    id: existing.id,
                    name: existing.protocolKind == .deepseekOfficial
                        ? (AiDeepSeekModel.fromWire(modelId)?.displayName ?? existing.name)
                        : existing.name,
                    protocolKind: existing.protocolKind,
                    baseURL: existing.baseURL,
                    modelId: modelId,
                    supportsVision: existing.protocolKind == .deepseekOfficial
                        ? AiModelPolicy.supportsVision(deepSeekModelId: modelId)
                        : existing.supportsVision,
                    supportsReasoningEffort: existing.supportsReasoningEffort,
                    allowLocalNetworkHTTP: existing.allowLocalNetworkHTTP,
                    contextWindowTokens: existing.contextWindowTokens,
                    documentExtractionMode: existing.documentExtractionMode,
                    isBuiltInDefault: existing.isBuiltInDefault
                )
            }
            profiles[index] = updated
            if activeProfile.id == updated.id {
                activeProfile = updated
                resetTurnEphemeralUIState()
                loadMockSlotIntoUI()
            }
            await refreshShotReviewAuthorization()
            return
        }

        guard let chatEngine else { return }
        activeTurnTask?.cancel()
        if let turnTask = activeTurnTask {
            await turnTask.value
            activeTurnTask = nil
        }
        isStreaming = false

        do {
            let result = try await chatEngine.switchActiveModel(profileId: profileId, modelId: modelId)
            if let profileStore {
                profiles = await profileStore.allProfiles()
                activeProfile = await profileStore.activeProfile()
            } else if activeProfile.id == result.profile.id {
                activeProfile = result.profile
            }
            if activeProfile.id == result.profile.id {
                resetTurnEphemeralUIState()
                applyLoadedSessionState(result.sessionState)
            }
            await refreshShotReviewAuthorization()
        } catch {
            presentError(error)
        }
    }

    /// Creates or updates a provider profile after strict `AiEndpointPolicy` validation,
    /// optionally saving a newly entered write-only API key into that profile's isolated vault slot.
    @discardableResult
    func upsertProfile(
        _ profile: AiProviderProfile,
        newApiKey: String? = nil
    ) async throws -> AiProviderProfile {
        // 1. Validate endpoint URL & model BEFORE touching any store.
        _ = try AiEndpointPolicy.resolveChatURL(for: profile)
        let trimmedKey = newApiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let key = trimmedKey, !key.isEmpty {
            guard AiKeyCodec.isValid(key) else {
                throw AiKeyStoreError.invalidApiKey
            }
        }

        if isMockMode {
            let saved: AiProviderProfile
            if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
                let previous = profiles[idx]
                let normalized = AiProviderProfile(
                    id: previous.id,
                    name: profile.name.trimmingCharacters(in: .whitespacesAndNewlines),
                    protocolKind: previous.isBuiltInDefault ? .deepseekOfficial : profile.protocolKind,
                    baseURL: previous.isBuiltInDefault ? nil : profile.baseURL,
                    modelId: profile.modelId,
                    supportsVision: profile.supportsVision,
                    supportsReasoningEffort: profile.supportsReasoningEffort,
                    allowLocalNetworkHTTP: previous.isBuiltInDefault ? false : profile.allowLocalNetworkHTTP,
                    contextWindowTokens: profile.contextWindowTokens,
                    documentExtractionMode: profile.documentExtractionMode,
                    isBuiltInDefault: previous.isBuiltInDefault
                )
                profiles[idx] = normalized
                saved = normalized
                if previous.effectiveBaseURL != normalized.effectiveBaseURL
                    || previous.protocolKind != normalized.protocolKind {
                    _ = try keyStore.rotateCredentialEpoch(forProfileId: normalized.id)
                } else {
                    _ = keyStore.notifyActiveSelectionChanged()
                }
            } else {
                var inserted = profile
                inserted.isBuiltInDefault = false
                profiles.append(inserted)
                saved = inserted
            }
            if let key = trimmedKey, !key.isEmpty {
                _ = try keyStore.save(apiKey: key, forProfileId: saved.id)
            }
            if let engine = mockDemoEngine {
                _ = try? await engine.setModel(profileId: saved.id, modelId: saved.modelId)
                _ = try? await engine.setDocumentExtractionMode(profileId: saved.id, mode: saved.documentExtractionMode)
            }
            if activeProfile.id == saved.id {
                activeProfile = saved
                contextBudgetTokens = AiContextPolicy.workingBudgetTokens(for: saved.capabilities.contextWindowTokens)
            }
            await refreshKeyPresenceAndConsent()
            await refreshShotReviewAuthorization()
            return saved
        }

        guard let profileStore else {
            throw AiFailure(kind: .storage)
        }
        let saved = try await profileStore.upsertProfile(profile)
        if let key = trimmedKey, !key.isEmpty {
            _ = try keyStore.save(apiKey: key, forProfileId: saved.id)
        }
        profiles = await profileStore.allProfiles()
        activeProfile = await profileStore.activeProfile()
        contextBudgetTokens = AiContextPolicy.workingBudgetTokens(for: activeProfile.capabilities.contextWindowTokens)
        await refreshKeyPresenceAndConsent()
        await refreshShotReviewAuthorization()
        if activeProfile.id == saved.id {
            await loadActiveSessionIntoUI()
        }
        return saved
    }

    func deleteProfile(id: String) async throws {
        if isMockMode {
            guard let idx = profiles.firstIndex(where: { $0.id == id }) else {
                throw AiProviderProfileStoreError.profileNotFound(id)
            }
            guard !profiles[idx].isBuiltInDefault else {
                throw AiProviderProfileStoreError.cannotDeleteBuiltInDefault
            }
            await cancelActiveTurn()
            await proposalCoordinators.cancelAll()
            await completionShotReview.invalidate()
            profiles.remove(at: idx)
            _ = try keyStore.delete(forProfileId: id)
            if activeProfile.id == id {
                activeProfile = profiles.first ?? AiMockDemoEngine.defaultDemoProfiles()[0]
                loadMockSlotIntoUI()
            }
            if shotReviewProfileId == id {
                shotReviewProfileId = nil
            }
            await refreshKeyPresenceAndConsent()
            await refreshShotReviewAuthorization()
            return
        }

        guard let profileStore else {
            throw AiFailure(kind: .storage)
        }
        await cancelActiveTurn()
        await proposalCoordinators.cancelAll()
        await completionShotReview.invalidate()
        try await profileStore.deleteProfile(id: id)
        let snap = await profileStore.snapshot()
        profiles = snap.profiles
        activeProfile = await profileStore.activeProfile()
        shotReviewProfileId = snap.shotReviewProfileId
        resetTurnEphemeralUIState()
        await loadActiveSessionIntoUI()
        await refreshKeyPresenceAndConsent()
        await refreshShotReviewAuthorization()
    }

    /// Saves a write-only API key into the profile's isolated Keychain/in-memory slot.
    /// Rotates ONLY `profileId`'s `credentialEpoch` and increments `revision`.
    func saveApiKey(_ rawKey: String, forProfileId profileId: String) async throws {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try keyStore.save(apiKey: trimmed, forProfileId: profileId)
        await refreshKeyPresenceAndConsent()
        await refreshShotReviewAuthorization()
        if !isMockMode && activeProfile.id == profileId {
            await loadActiveSessionIntoUI()
        }
    }

    /// Deletes the API key from `profileId`'s isolated slot, rotating ONLY its `credentialEpoch`.
    func deleteApiKey(forProfileId profileId: String) async throws {
        _ = try keyStore.delete(forProfileId: profileId)
        await refreshKeyPresenceAndConsent()
        await refreshShotReviewAuthorization()
        if !isMockMode && activeProfile.id == profileId {
            await loadActiveSessionIntoUI()
        }
    }

    /// Toggles document extraction mode on a DeepSeek Official profile (`.deepSeekCloudOcr` vs `.localOffline`).
    func setDocumentExtractionMode(
        _ mode: AiDocumentExtractionMode,
        forProfileId profileId: String
    ) async throws {
        guard let existing = profiles.first(where: { $0.id == profileId }) else {
            throw AiProviderProfileStoreError.profileNotFound(profileId)
        }
        var updated = existing
        updated.documentExtractionMode = (existing.protocolKind == .deepseekOfficial) ? mode : .localOffline
        _ = try await upsertProfile(updated)
    }

    /// Executes a bounded non-redirect connection test without mutating conversation history or usage.
    /// In Mock mode, returns an instant zero-network offline confirmation.
    @discardableResult
    func testConnection(for profile: AiProviderProfile) async -> AiConnectionTestResult {
        activeConnectionTestTask?.cancel()
        isTestingConnection = true
        lastConnectionTestResult = nil

        let expectedGen = lifecycleGeneration
        let task = Task<AiConnectionTestResult, Never> { @MainActor [weak self] in
            guard let self else {
                return AiConnectionTestResult(
                    profileId: profile.id,
                    succeeded: false,
                    message: "",
                    testedAtMs: Self.wallNowMs()
                )
            }
            if let validationError = self.validateProfileDraft(profile) {
                return AiConnectionTestResult(
                    profileId: profile.id,
                    succeeded: false,
                    message: validationError,
                    testedAtMs: Self.wallNowMs()
                )
            }

            if self.isMockMode {
                let message: String
                if let engine = self.mockDemoEngine {
                    message = await engine.simulateTestConnection(for: profile)
                } else {
                    message = "\(profile.name)（\(profile.protocolKind.displayNameZh) · \(profile.modelId)）离线演示连接正常。"
                }
                return AiConnectionTestResult(
                    profileId: profile.id,
                    succeeded: true,
                    message: message,
                    testedAtMs: Self.wallNowMs()
                )
            }

            guard let transport = self.transport else {
                return AiConnectionTestResult(
                    profileId: profile.id,
                    succeeded: false,
                    message: self.localeIsZhProvider() ? "当前网络传输不可用。" : "AI transport is unavailable.",
                    testedAtMs: Self.wallNowMs()
                )
            }

            let expectedRevision = self.keyStore.revision
            let keyStoreRef = self.keyStore
            do {
                _ = try await transport.testConnection(
                    profile: profile,
                    expectedRevision: expectedRevision,
                    sendPermit: { keyStoreRef.isCurrent(revision: expectedRevision) }
                )
                let okMsg = self.localeIsZhProvider()
                    ? "\(profile.name)（\(profile.modelId)）连接测试通过。"
                    : "\(profile.name) (\(profile.modelId)) connection verified."
                return AiConnectionTestResult(
                    profileId: profile.id,
                    succeeded: true,
                    message: okMsg,
                    testedAtMs: Self.wallNowMs()
                )
            } catch let failure as AiFailure {
                return AiConnectionTestResult(
                    profileId: profile.id,
                    succeeded: false,
                    message: self.localizedMessage(for: failure),
                    testedAtMs: Self.wallNowMs()
                )
            } catch {
                return AiConnectionTestResult(
                    profileId: profile.id,
                    succeeded: false,
                    message: self.localeIsZhProvider() ? "连接测试未通过，请检查网络或配置。" : "Connection test failed.",
                    testedAtMs: Self.wallNowMs()
                )
            }
        }
        activeConnectionTestTask = task
        let result = await task.value
        if lifecycleGeneration == expectedGen {
            activeConnectionTestTask = nil
            isTestingConnection = false
            lastConnectionTestResult = result
        }
        return result
    }

    func clearConnectionTestResult() {
        lastConnectionTestResult = nil
    }

    func acceptConsent(forProfileId profileId: String? = nil) async {
        let targetId = profileId ?? activeProfile.id
        try? await consentPolicy.recordConsent(forProfileId: targetId)
        consentAcceptedProfileIds.insert(targetId)
    }

    func revokeConsent(forProfileId profileId: String? = nil) async {
        let targetId = profileId ?? activeProfile.id
        try? await consentPolicy.revokeConsent(forProfileId: targetId)
        consentAcceptedProfileIds.remove(targetId)
    }

    // MARK: - Reasoning Effort (`PreferenceGroup.aiReasoning`) & Shot Context Scope

    func setReasoningEffort(_ effort: AiReasoningEffort) async {
        let previous = reasoningEffort
        reasoningEffort = effort
        if isMockMode, let engine = mockDemoEngine {
            await engine.setReasoningEffort(effort)
        }
        do {
            try await effort.save(to: preferencesStore)
        } catch {
            reasoningEffort = previous
            presentError(AiFailure(kind: .storage))
        }
    }

    func setWorkbenchPresented(_ presented: Bool) {
        isWorkbenchPresented = presented
        if presented {
            hasUnreadBackgroundCompletion = false
            hasUnreadBackgroundFailure = false
        }
    }

    /// Preserves an in-flight Live AI turn briefly when the app transitions to `.background`,
    /// mirroring `AppLanCoordinator` without adding background entitlements.
    func handleScenePhaseChange(isActive: Bool, isBackground: Bool) {
        if isBackground {
            if isStreaming && !isMockMode {
                beginActiveTurnBackgroundTaskIfNeeded()
            }
        } else if isActive {
            endActiveTurnBackgroundTaskIfNeeded()
        }
    }

    private func beginActiveTurnBackgroundTaskIfNeeded() {
        #if canImport(UIKit)
        guard activeTurnBackgroundTaskId == .invalid else { return }
        activeTurnBackgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "OpenHOYI.AiActiveTurn") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endActiveTurnBackgroundTaskIfNeeded()
            }
        }
        #endif
    }

    private func endActiveTurnBackgroundTaskIfNeeded() {
        #if canImport(UIKit)
        guard activeTurnBackgroundTaskId != .invalid else { return }
        let taskId = activeTurnBackgroundTaskId
        activeTurnBackgroundTaskId = .invalid
        UIApplication.shared.endBackgroundTask(taskId)
        #endif
    }

    func hasPerShotAiSession(shotId: String) -> Bool {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return false }
        return perShotAiSessionIds.contains(shotId)
    }

    func refreshPerShotSessionIds() async {
        if isMockMode {
            var ids = Set<String>()
            for (slotKey, rows) in mockTranscriptsBySlot where !rows.isEmpty {
                if let range = slotKey.range(of: "::shot::") {
                    let shotId = String(slotKey[range.upperBound...])
                    if ExtractionSamplesProjection.isValidShotId(shotId) {
                        ids.insert(shotId)
                    }
                }
            }
            perShotAiSessionIds = ids
            return
        }
        let knownSlots = await sessionStore.listKnownSlots()
        var ids = Set<String>()
        for slot in knownSlots {
            if let shotId = slot.shotScopeId, ExtractionSamplesProjection.isValidShotId(shotId) {
                ids.insert(shotId)
            }
        }
        perShotAiSessionIds = ids
    }

    /// Switches HOYI.AI into the independent encrypted session scoped strictly to `shotId`.
    func switchToShotSession(shotId: String) async {
        guard !isBackupRestoreInFlight,
              ExtractionSamplesProjection.isValidShotId(shotId) else {
            return
        }
        if activeSessionScopeShotId == shotId && isStreaming {
            activeContextShotId = shotId
            return
        }
        let scopeChanged = (activeSessionScopeShotId != shotId)
        clearError()
        if scopeChanged {
            await cancelActiveTurn()
            await proposalCoordinators.cancelAll()
            await curveCardCollector.reset()
            resetTurnEphemeralUIState()
            if activeVisualStagingShotId != shotId {
                visualStagingGeneration &+= 1
                activeVisualStagingTask?.cancel()
                activeVisualStagingTask = nil
                activeVisualStagingShotId = nil
            }
            if stagedShotVisualContext?.shotId != shotId {
                await clearAutoStagedShotVisualAttachments()
            }
        }
        activeSessionScopeShotId = shotId
        setContextShotScope(shotId)
        await loadActiveSessionIntoUI()
    }

    /// Switches HOYI.AI back to the global `(profileId, modelId)` conversation slot (`shotScopeId == nil`).
    func switchToGlobalSession() async {
        guard !isBackupRestoreInFlight else { return }
        if activeSessionScopeShotId == nil && activeContextShotId == nil && !isStreaming {
            return
        }
        clearError()
        await cancelActiveTurn()
        await proposalCoordinators.cancelAll()
        await curveCardCollector.reset()
        activeSessionScopeShotId = nil
        setContextShotScope(nil)
        resetTurnEphemeralUIState()
        await loadActiveSessionIntoUI()
    }

    /// Deletes all encrypted per-shot session files for `shotId` across all profiles/models,
    /// returning to global chat if `shotId` is currently open.
    func deletePerShotSessions(forShotId shotId: String) async {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return }
        if activeSessionScopeShotId == shotId {
            await switchToGlobalSession()
        } else if activeContextShotId == shotId {
            setContextShotScope(nil)
        }
        if isMockMode {
            let suffix = "::shot::\(shotId)"
            let keysToRemove = mockTranscriptsBySlot.keys.filter { $0.hasSuffix(suffix) }
            for key in keysToRemove {
                mockTranscriptsBySlot.removeValue(forKey: key)
            }
            await refreshPerShotSessionIds()
            return
        }
        await sessionStore.deleteSessions(forShotScopeId: shotId)
        await refreshPerShotSessionIds()
        await onAiSessionDidChange()
    }

    func setContextShotScope(_ shotId: String?) {
        let normalized: String?
        if let shotId, ExtractionSamplesProjection.isValidShotId(shotId) {
            normalized = shotId
        } else {
            normalized = nil
        }
        let changed = (activeContextShotId != normalized)
        activeContextShotId = normalized
        if changed {
            if dismissedAutoVisualShotId != normalized {
                dismissedAutoVisualShotId = nil
            }
            if stagedShotVisualContext?.shotId != normalized {
                Task { @MainActor [weak self] in
                    await self?.clearAutoStagedShotVisualAttachments()
                }
            }
        }
    }

    // MARK: - Deep-Review Bottomless Video Visual Auto-Staging

    /// Lazily plans and stages a shot's 3×3 bottomless keyframe contact sheet (plus 0–1 calibrated
    /// peak-channel-spike close-up) into the composer draft strip (`<= AiAttachmentPolicy.maxAttachmentsPerTurn`),
    /// storing its `dataOnly: true` frame index JSON for the scoped deep-review turn.
    @discardableResult
    func prepareShotVisualAttachments(
        forShotId shotId: String,
        resetDismissed: Bool = false
    ) async -> [AiPreparedAttachment] {
        guard !isBackupRestoreInFlight,
              ExtractionSamplesProjection.isValidShotId(shotId) else {
            return []
        }
        if resetDismissed && dismissedAutoVisualShotId == shotId {
            dismissedAutoVisualShotId = nil
        }
        guard dismissedAutoVisualShotId != shotId else {
            return []
        }
        guard isAutoAttachShotVideoInDeepReviewEnabled() else {
            await clearAutoStagedShotVisualAttachments()
            return []
        }
        guard let visualContext = await loadShotVisualContext(shotId) else {
            if stagedShotVisualContext?.shotId != shotId {
                await clearAutoStagedShotVisualAttachments()
            }
            return []
        }

        let profile = activeProfile
        guard AiModelPolicy.supportsVision(for: profile, modelId: profile.modelId) else {
            await clearAutoStagedShotVisualAttachments()
            lastFailure = nil
            lastErrorMessage = localeIsZhProvider()
                ? "当前模型不支持视觉，本次仅分析遥测数据；切换支持视觉的模型可结合无底画面复盘"
                : "The active model does not support vision, so this review uses telemetry only. Switch to a vision-capable model to include bottomless shot frames."
            return []
        }

        let signature = "\(shotId)|\(visualContext.record.sha256)|\(visualContext.record.effectiveVideoStartOffsetMs)|\(visualContext.record.calibrationState.rawValue)|\(visualContext.record.displayRotationDegrees)|\(profile.id)"
        if let existing = stagedShotVisualContext,
           existing.signature == signature {
            let liveIds = Set(draftAttachments.map(\.id))
            let surviving = existing.attachmentIds.intersection(liveIds)
            if !surviving.isEmpty {
                return draftAttachments.filter { surviving.contains($0.id) }
            }
        }

        await clearAutoStagedShotVisualAttachments()

        let remainingSlots = max(0, AiAttachmentPolicy.maxAttachmentsPerTurn - draftAttachments.count)
        guard remainingSlots > 0 else {
            return []
        }

        visualStagingGeneration &+= 1
        let capturedVisualGen = visualStagingGeneration
        let capturedLifecycleGen = lifecycleGeneration
        activeVisualStagingTask?.cancel()
        activeVisualStagingShotId = shotId

        let zh = localeIsZhProvider()
        let maxDetails = remainingSlots >= 2 ? 1 : 0
        let task = Task<[AiPreparedAttachment], Never> { @MainActor [weak self] in
            guard let self else { return [] }
            let rendered = await Task.detached(priority: .userInitiated) {
                await Self.renderOrLoadShotVisualPackage(
                    context: visualContext,
                    maxDetailFrames: maxDetails
                )
            }.value

            guard self.lifecycleGeneration == capturedLifecycleGen,
                  self.visualStagingGeneration == capturedVisualGen,
                  !self.isBackupRestoreInFlight,
                  !Task.isCancelled,
                  self.dismissedAutoVisualShotId != shotId,
                  self.activeProfile.id == profile.id,
                  AiModelPolicy.supportsVision(for: self.activeProfile, modelId: self.activeProfile.modelId),
                  let rendered else {
                return []
            }

            let availableSlots = max(0, AiAttachmentPolicy.maxAttachmentsPerTurn - self.draftAttachments.count)
            guard availableSlots > 0 else { return [] }

            var stagedItems: [AiPreparedAttachment] = []
            var stagedIds: Set<String> = []
            var stagedMetaById: [String: StagedVisualAttachmentMeta] = [:]
            let sigHash = Self.shortSha256Hex(signature, byteCount: 4)
            let shotSlug = Self.shortSha256Hex(shotId, byteCount: 8)

            let sheetTitle = zh
                ? "无底萃取 \(rendered.plan.gridColumns)×\(rendered.plan.gridRows) 关键帧"
                : "Bottomless \(rendered.plan.gridColumns)×\(rendered.plan.gridRows) Keyframes"
            let sheetName = zh
                ? "无底萃取 \(rendered.plan.gridColumns)×\(rendered.plan.gridRows) 关键帧.jpg"
                : "bottomless-keyframes-\(rendered.plan.gridColumns)x\(rendered.plan.gridRows).jpg"
            if let sheetAttachment = try? await self.attachmentConversation.stageImage(
                data: rendered.sheetJpegData,
                displayName: sheetName,
                profile: self.activeProfile
            ) {
                stagedItems.append(sheetAttachment)
                stagedIds.insert(sheetAttachment.id)
                stagedMetaById[sheetAttachment.id] = StagedVisualAttachmentMeta(
                    draftAttachmentId: sheetAttachment.id,
                    deterministicAttachmentId: "att_sheet_\(shotSlug)_\(sigHash)",
                    kind: .shotContactSheet,
                    title: sheetTitle,
                    shotId: shotId,
                    timelineCalibrated: rendered.plan.timelineCalibrated,
                    shotElapsedMs: nil,
                    jpegData: rendered.sheetJpegData
                )
            }

            if availableSlots >= 2,
               let detailData = rendered.detailJpegDatas.first,
               stagedItems.count < availableSlots {
                let detailFrame = rendered.plan.detailFrames.first
                let detailElapsedMs: Int64? = rendered.plan.timelineCalibrated ? detailFrame?.shotElapsedMs : nil
                let detailTitle: String = {
                    if let ms = detailElapsedMs {
                        let secStr = String(format: "%.1fs", Double(ms) / 1_000.0)
                        return zh ? "通道异常特写 \(secStr)" : "Channel Spike \(secStr)"
                    }
                    return zh ? "通道异常特写帧" : "Channel Spike Close-up"
                }()
                let detailName = zh ? "通道异常特写帧.jpg" : "channel-spike-closeup.jpg"
                if let detailAttachment = try? await self.attachmentConversation.stageImage(
                    data: detailData,
                    displayName: detailName,
                    profile: self.activeProfile
                ) {
                    stagedItems.append(detailAttachment)
                    stagedIds.insert(detailAttachment.id)
                    let elapsedTag = detailElapsedMs.map { String($0) } ?? "0"
                    stagedMetaById[detailAttachment.id] = StagedVisualAttachmentMeta(
                        draftAttachmentId: detailAttachment.id,
                        deterministicAttachmentId: "att_detail_\(shotSlug)_\(sigHash)_\(elapsedTag)",
                        kind: .shotDetailFrame,
                        title: detailTitle,
                        shotId: shotId,
                        timelineCalibrated: rendered.plan.timelineCalibrated,
                        shotElapsedMs: detailElapsedMs,
                        jpegData: detailData
                    )
                }
            }

            guard !stagedIds.isEmpty else { return [] }
            self.stagedShotVisualContext = StagedShotVisualContext(
                shotId: shotId,
                profileId: self.activeProfile.id,
                signature: signature,
                attachmentIds: stagedIds,
                attachmentsById: stagedMetaById,
                metadataJSON: rendered.metadataJSON
            )
            if self.lastFailure == nil {
                self.lastErrorMessage = nil
            }
            await self.refreshDraftAttachments()
            return stagedItems
        }

        activeVisualStagingTask = task
        let result = await task.value
        if visualStagingGeneration == capturedVisualGen {
            activeVisualStagingTask = nil
            activeVisualStagingShotId = nil
        }
        return result
    }

    private func clearAutoStagedShotVisualAttachments() async {
        guard let existing = stagedShotVisualContext else { return }
        stagedShotVisualContext = nil
        for attachmentId in existing.attachmentIds {
            await attachmentConversation.removeDraft(id: attachmentId)
        }
        await refreshDraftAttachments()
    }

    // MARK: - Session & Chat Turn Execution

    func sendMessage(
        _ text: String,
        contextShotId: String? = nil,
        mockProposalDomain: AiMockDemoProposalDomain? = nil
    ) async {
        guard !isBackupRestoreInFlight, !isStreaming else { return }
        clearError()

        if let contextShotId, ExtractionSamplesProjection.isValidShotId(contextShotId) {
            activeContextShotId = contextShotId
        }
        let effectiveShotId = activeSessionScopeShotId ?? contextShotId ?? activeContextShotId
        if let effectiveShotId {
            activeContextShotId = effectiveShotId
        }

        if let effectiveShotId {
            if let inFlight = activeVisualStagingTask, activeVisualStagingShotId == effectiveShotId {
                _ = await inFlight.value
            } else if (stagedShotVisualContext?.shotId != effectiveShotId
                       || stagedShotVisualContext?.profileId != activeProfile.id),
                      dismissedAutoVisualShotId != effectiveShotId,
                      isAutoAttachShotVideoInDeepReviewEnabled(),
                      AiModelPolicy.supportsVision(for: activeProfile, modelId: activeProfile.modelId) {
                _ = await prepareShotVisualAttachments(forShotId: effectiveShotId)
            }
        }

        if isMockMode {
            await executeMockTurn(
                prompt: text,
                contextShotId: effectiveShotId,
                proposalDomain: mockProposalDomain
            )
            return
        }

        guard let chatEngine else {
            presentError(AiFailure(kind: .storage))
            return
        }
        if sessionLockReason != nil {
            presentError(AiFailure(kind: .sessionLocked))
            return
        }

        let profile = activeProfile
        let resolvedAttachments: AiResolvedDraftAttachments
        do {
            resolvedAttachments = try await attachmentConversation.resolveDraftsForTurn(for: profile)
        } catch {
            presentError(error)
            return
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !resolvedAttachments.images.isEmpty || !resolvedAttachments.textBlocks.isEmpty else {
            return
        }

        var turnTextAttachments = resolvedAttachments.textBlocks.map(\.text)
        if let visualCtx = stagedShotVisualContext,
           visualCtx.shotId == effectiveShotId,
           !visualCtx.attachmentIds.isDisjoint(with: Set(draftAttachments.map(\.id))) {
            turnTextAttachments.append(visualCtx.metadataJSON)
        }

        let attachmentPreviews = await buildAndPersistAttachmentPreviews(
            forProfileId: profile.id,
            effectiveShotId: effectiveShotId
        )

        if await chatEngine.currentSessionScopeShotId() != activeSessionScopeShotId {
            _ = try? await chatEngine.loadActiveSession(shotScopeId: activeSessionScopeShotId)
        }

        let targetShotScopeId = activeSessionScopeShotId
        let turnInput = AiTurnInput(
            text: trimmed,
            images: resolvedAttachments.images,
            textAttachmentContents: turnTextAttachments,
            availableImageIds: resolvedAttachments.imageAttachmentIds,
            selectedHistoryId: effectiveShotId,
            authorizedShotId: effectiveShotId,
            thinkingEnabled: thinkingEnabled && profile.capabilities.supportsReasoningEffort,
            reasoningEffort: reasoningEffort,
            localeIsZh: localeIsZhProvider(),
            attachmentPreviews: attachmentPreviews
        )

        hasUnreadBackgroundCompletion = false
        hasUnreadBackgroundFailure = false
        isStreaming = true
        streamPreview = AiStreamPreview(
            phase: turnInput.thinkingEnabled ? .thinking : .answering,
            maxToolCalls: nil,
            maxWebSearches: profile.capabilities.supportsWebSearch ? nil : 0,
            estimatedContextTokens: estimatedContextTokens,
            contextBudgetTokens: contextBudgetTokens,
            startedAtMs: Self.wallNowMs()
        )

        let expectedGen = lifecycleGeneration
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                let outcome = try await chatEngine.sendTurn(turnInput) { [weak self] updatedPreview in
                    Task { @MainActor [weak self] in
                        guard let self, self.lifecycleGeneration == expectedGen else { return }
                        self.streamPreview = updatedPreview
                    }
                }
                guard self.lifecycleGeneration == expectedGen, !Task.isCancelled else { return }

                self.transcript = outcome.session.transcript
                self.sessionLockReason = nil
                self.sessionUsage.inputTokens += outcome.usage.inputTokens
                self.sessionUsage.outputTokens += outcome.usage.outputTokens
                self.sessionUsage.reasoningTokens += outcome.usage.reasoningTokens
                self.sessionRequestCount += 1
                self.sessionWebSearches += Int64(self.streamPreview.webSearchesUsed)

                await self.syncProposalsAndCardsFromActors()
                self.stagedShotVisualContext = nil
                await self.attachmentConversation.clearDrafts()
                await self.refreshDraftAttachments()
                await self.refreshUsageSnapshot()
                self.recomputeEstimatedContextTokens(from: outcome.session)
                await self.persistAnalysisReportIfEligible(
                    assistantMessage: outcome.assistantMessage,
                    userPrompt: trimmed,
                    shotId: effectiveShotId,
                    modelId: outcome.modelId
                )
                if let portableSync = self.portableSessionSync {
                    await portableSync.registerKnownSlot(
                        profileId: outcome.profileId,
                        modelId: outcome.modelId,
                        shotScopeId: targetShotScopeId
                    )
                }
                await self.refreshPerShotSessionIds()
                await self.onAiSessionDidChange()
                self.isStreaming = false
                if !self.isWorkbenchPresented {
                    self.hasUnreadBackgroundCompletion = true
                    self.hasUnreadBackgroundFailure = false
                }
                self.endActiveTurnBackgroundTaskIfNeeded()
                self.sessionGeneration &+= 1
            } catch {
                guard self.lifecycleGeneration == expectedGen else { return }
                self.isStreaming = false
                self.endActiveTurnBackgroundTaskIfNeeded()
                if let failure = error as? AiFailure, failure.kind == .cancelled {
                    self.streamPreview.phase = .idle
                    return
                }
                self.streamPreview.phase = .failed
                if !self.isWorkbenchPresented {
                    self.hasUnreadBackgroundFailure = true
                    self.hasUnreadBackgroundCompletion = false
                }
                self.presentError(error)
                if let failure = error as? AiFailure, failure.kind == .sessionLocked {
                    await self.loadActiveSessionIntoUI()
                }
            }
        }
        activeTurnTask = task
        await task.value
        if lifecycleGeneration == expectedGen {
            activeTurnTask = nil
        }
    }

    func cancelActiveTurn() async {
        activeTurnTask?.cancel()
        await chatEngine?.cancelActiveTurn()
        if let task = activeTurnTask {
            await task.value
            activeTurnTask = nil
        }
        isStreaming = false
        hasUnreadBackgroundCompletion = false
        hasUnreadBackgroundFailure = false
        endActiveTurnBackgroundTaskIfNeeded()
        if streamPreview.phase != .idle && streamPreview.phase != .completed {
            streamPreview.phase = .idle
            streamPreview.isCompacting = false
        }
    }

    func startNewSession() async {
        guard !isBackupRestoreInFlight else { return }
        clearError()
        await cancelActiveTurn()
        await proposalCoordinators.cancelAll()
        await curveCardCollector.reset()
        await clearDraftAttachments()

        let targetShotScopeId = activeSessionScopeShotId
        if isMockMode {
            mockTranscriptsBySlot[Self.slotKey(for: activeProfile, shotScopeId: targetShotScopeId)] = []
            resetTurnEphemeralUIState()
            transcript = []
            estimatedContextTokens = 0
            await refreshPerShotSessionIds()
            sessionGeneration &+= 1
            return
        }

        guard let chatEngine else { return }
        do {
            try await chatEngine.startNewSession(shotScopeId: targetShotScopeId)
            resetTurnEphemeralUIState()
            transcript = []
            sessionLockReason = nil
            estimatedContextTokens = 0
            await refreshPerShotSessionIds()
            await onAiSessionDidChange()
            sessionGeneration &+= 1
        } catch {
            presentError(error)
        }
    }

    /// Durably archives & byte-verifies an unreadable encrypted session slot (`preserveUnreadable()`),
    /// unlocking a clean fresh session only after verification succeeds.
    @discardableResult
    func preserveUnreadableSession() async -> Bool {
        guard !isMockMode, !isBackupRestoreInFlight, let chatEngine else { return false }
        clearError()
        let targetShotScopeId = activeSessionScopeShotId
        do {
            _ = try await chatEngine.preserveUnreadableSession(shotScopeId: targetShotScopeId)
            resetTurnEphemeralUIState()
            transcript = []
            sessionLockReason = nil
            estimatedContextTokens = 0
            await refreshPerShotSessionIds()
            await onAiSessionDidChange()
            sessionGeneration &+= 1
            return true
        } catch {
            presentError(error)
            return false
        }
    }

    func clearError() {
        lastFailure = nil
        lastErrorMessage = nil
    }

    // MARK: - Attachments & Dual-Track Document Extraction

    @discardableResult
    func stageImageAttachment(data: Data, displayName: String) async -> AiPreparedAttachment? {
        guard !isBackupRestoreInFlight else { return nil }
        clearError()

        guard AiModelPolicy.supportsVision(for: activeProfile) else {
            presentError(AiFailure(kind: .visionUnsupported))
            return nil
        }

        do {
            let staged = try await attachmentConversation.stageImage(
                data: data,
                displayName: displayName,
                profile: activeProfile
            )
            await refreshDraftAttachments()
            return staged
        } catch {
            presentError(error)
            return nil
        }
    }

    @discardableResult
    func stageTextAttachment(
        data: Data,
        displayName: String,
        fileExtension: String? = nil
    ) async -> AiPreparedAttachment? {
        guard !isBackupRestoreInFlight else { return nil }
        clearError()
        do {
            let staged = try await attachmentConversation.stageText(
                data: data,
                displayName: displayName,
                fileExtension: fileExtension,
                profile: activeProfile
            )
            await refreshDraftAttachments()
            return staged
        } catch {
            presentError(error)
            return nil
        }
    }

    @discardableResult
    func stageDocumentAttachment(
        data: Data,
        displayName: String,
        fileExtension: String
    ) async -> AiPreparedAttachment? {
        guard !isBackupRestoreInFlight else { return nil }
        clearError()
        let profile = activeProfile
        do {
            // Strictly 0 network calls during staging (validates PDF/DOCX/PPTX & ZIP-bomb locally).
            let staged = try await attachmentConversation.stageDocument(
                data: data,
                displayName: displayName,
                fileExtension: fileExtension,
                profile: profile,
                autoExtractOffline: false
            )
            await refreshDraftAttachments()

            // For non-DeepSeek providers or DeepSeek local-offline mode, start zero-cost offline extraction automatically.
            if profile.effectiveDocumentExtractionMode == .localOffline {
                await extractDocumentLocally(attachmentId: staged.id)
                return draftAttachments.first(where: { $0.id == staged.id }) ?? staged
            }
            return staged
        } catch {
            presentError(error)
            return nil
        }
    }

    /// Mock-only convenience for demonstrating DeepSeek paid OCR confirmation vs non-DeepSeek
    /// zero-cost offline extraction in UI / XCUITests without needing external sample files.
    @discardableResult
    func stageMockDemoDocument(
        fileName: String = "recipe-guide.pdf",
        format: AiAttachmentDocumentFormat = .pdf
    ) async -> AiPreparedAttachment? {
        guard isMockMode, !isBackupRestoreInFlight, let engine = mockDemoEngine else { return nil }
        clearError()

        do {
            try AiAttachmentDraftLimits.validateAddition(existing: draftAttachments, addingBytes: 4_096)
        } catch {
            presentError(error)
            return nil
        }

        let profile = activeProfile
        let id = AiAttachmentDraftLimits.makeAttachmentId(prefix: "mockdoc")
        let sim = await engine.simulateDocumentExtraction(
            fileName: fileName,
            format: format,
            profile: profile,
            userConfirmedCloudOcr: false
        )

        let record: AiOcrRecord
        switch sim {
        case .awaitingDeepSeekPaidConfirmation:
            record = AiOcrRecord(
                attachmentId: id,
                profileId: profile.id,
                format: format,
                track: .deepSeekCloudOcr,
                status: .staged,
                updatedAtMs: Self.wallNowMs()
            )
        case .extracted(let track, let pages, let extractedText, _, _):
            mockDemoExtractedTexts[id] = extractedText
            record = AiOcrRecord(
                attachmentId: id,
                profileId: profile.id,
                format: format,
                track: track,
                status: .ready,
                extractedAttachmentId: "ocr_\(id)",
                pageCount: pages,
                extractedTextBytes: extractedText.utf8.count,
                updatedAtMs: Self.wallNowMs()
            )
        }

        let attachment = AiPreparedAttachment(
            id: id,
            kind: .document,
            displayName: fileName,
            mimeType: format.mimeType,
            byteCount: 4_096,
            documentFormat: format,
            sha256Hex: AiAttachmentDraftLimits.sha256Hex(Data("\(id)|\(fileName)".utf8)),
            ocrRecord: record
        )
        mockDemoDrafts.append(attachment)
        await refreshDraftAttachments()
        return attachment
    }

    /// Runs DeepSeek paid cloud OCR AFTER explicit user tap on the bottom confirmation strip.
    /// In Mock mode, simulates extraction offline (0 network, 0 cost).
    func confirmCloudOcr(attachmentId: String) async {
        guard !isBackupRestoreInFlight else { return }
        clearError()

        if isMockMode {
            await completeMockDocumentExtraction(attachmentId: attachmentId, forceLocalOffline: false)
            return
        }

        let profile = activeProfile
        let expectedRevision = keyStore.revision
        let keyStoreRef = keyStore
        let expectedGen = lifecycleGeneration

        isExtractingDocument = true
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await self.attachmentConversation.confirmDeepSeekCloudOcr(
                    attachmentId: attachmentId,
                    profile: profile,
                    expectedRevision: expectedRevision,
                    sendPermit: { keyStoreRef.isCurrent(revision: expectedRevision) }
                )
                guard self.lifecycleGeneration == expectedGen else { return }
                let pages = Int64(max(1, updated.ocrRecord?.pageCount ?? 1))
                self.sessionOcrPages += pages
                try? await self.usageStore.record(
                    profileId: profile.id,
                    modelId: profile.modelId,
                    requests: 1,
                    ocrPages: pages,
                    atMs: Self.wallNowMs()
                )
                await self.refreshUsageSnapshot()
                await self.refreshDraftAttachments()
            } catch {
                guard self.lifecycleGeneration == expectedGen else { return }
                await self.refreshDraftAttachments()
                if let failure = error as? AiFailure, failure.kind == .cancelled {
                    return
                }
                self.presentError(error)
            }
        }
        activeOcrTasks[attachmentId] = task
        await task.value
        if lifecycleGeneration == expectedGen {
            activeOcrTasks.removeValue(forKey: attachmentId)
            isExtractingDocument = !activeOcrTasks.isEmpty
        }
    }

    /// Runs zero-cost Apple-native offline document text extraction (`PDFKit` + `Vision` + ZIP/XML),
    /// or offline simulated local extraction for synthetic Mock demo documents.
    func extractDocumentLocally(attachmentId: String) async {
        guard !isBackupRestoreInFlight else { return }
        clearError()

        if isMockMode && mockDemoDrafts.contains(where: { $0.id == attachmentId }) {
            await completeMockDocumentExtraction(attachmentId: attachmentId, forceLocalOffline: true)
            return
        }

        let profile = activeProfile
        let expectedGen = lifecycleGeneration
        isExtractingDocument = true

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.attachmentConversation.extractDocumentLocally(
                    attachmentId: attachmentId,
                    profile: profile
                )
                guard self.lifecycleGeneration == expectedGen else { return }
                await self.refreshDraftAttachments()
            } catch {
                guard self.lifecycleGeneration == expectedGen else { return }
                await self.refreshDraftAttachments()
                if let failure = error as? AiFailure, failure.kind == .cancelled {
                    return
                }
                self.presentError(error)
            }
        }
        activeOcrTasks[attachmentId] = task
        await task.value
        if lifecycleGeneration == expectedGen {
            activeOcrTasks.removeValue(forKey: attachmentId)
            isExtractingDocument = !activeOcrTasks.isEmpty
        }
    }

    func removeDraftAttachment(id: String) async {
        activeOcrTasks[id]?.cancel()
        activeOcrTasks.removeValue(forKey: id)
        mockDemoDrafts.removeAll { $0.id == id }
        mockDemoExtractedTexts.removeValue(forKey: id)
        if var visualCtx = stagedShotVisualContext, visualCtx.attachmentIds.remove(id) != nil {
            visualCtx.attachmentsById.removeValue(forKey: id)
            dismissedAutoVisualShotId = visualCtx.shotId
            stagedShotVisualContext = visualCtx.attachmentIds.isEmpty ? nil : visualCtx
        }
        await attachmentConversation.removeDraft(id: id)
        isExtractingDocument = !activeOcrTasks.isEmpty
        await refreshDraftAttachments()
    }

    func clearDraftAttachments() async {
        let running = activeOcrTasks
        activeOcrTasks.removeAll()
        for task in running.values {
            task.cancel()
        }
        visualStagingGeneration &+= 1
        activeVisualStagingTask?.cancel()
        activeVisualStagingTask = nil
        activeVisualStagingShotId = nil
        stagedShotVisualContext = nil
        mockDemoDrafts.removeAll()
        mockDemoExtractedTexts.removeAll()
        await attachmentConversation.clearDrafts()
        isExtractingDocument = false
        await refreshDraftAttachments()
    }

    // MARK: - Proposals & Native Editor Handoff (Zero Direct Writes)

    @discardableResult
    func openCurveProposalInEditor(id: String) async -> Bool {
        guard let item = displayedCurveProposals.first(where: { $0.id == id }),
              item.status == .pending,
              let token = item.draftToken else {
            markProposalStale(id: id)
            return false
        }
        let available = await DomainEditorDraftTokens.shared.isCurveAvailable(token: token)
        guard available else {
            markProposalStale(id: id)
            return false
        }
        activeEditorHandoff = AiEditorHandoffRequest(
            target: .customCurve(proposalId: item.id, proposal: item.proposal, draftToken: token)
        )
        return true
    }

    @discardableResult
    func openActionProposalInEditor(id: String) async -> Bool {
        guard let item = displayedActionProposals.first(where: { $0.id == id }),
              item.status == .pending,
              let token = item.draftToken else {
            markProposalStale(id: id)
            return false
        }

        let available: Bool
        switch item.typedProposal {
        case .bean:
            available = await DomainEditorDraftTokens.shared.isBeanAvailable(token: token)
        case .sequence:
            available = await DomainEditorDraftTokens.shared.isSequenceAvailable(token: token)
        case .brewReview:
            available = await DomainEditorDraftTokens.shared.isReviewAvailable(token: token)
        case .stockAdjust, .beanLifecycle, .defaultBean, .beanPreparation,
             .shotCleanup, .curveMeta, .curveDelete, .presetSlot:
            return false
        }
        guard available else {
            markProposalStale(id: id)
            return false
        }

        switch item.typedProposal {
        case .bean(let proposal):
            activeEditorHandoff = AiEditorHandoffRequest(
                target: .bean(proposalId: item.id, proposal: proposal, draftToken: token)
            )
        case .sequence(let proposal):
            activeEditorHandoff = AiEditorHandoffRequest(
                target: .curveSequence(proposalId: item.id, proposal: proposal, draftToken: token)
            )
        case .brewReview(let proposal):
            activeEditorHandoff = AiEditorHandoffRequest(
                target: .brewReview(proposalId: item.id, proposal: proposal, draftToken: token)
            )
        case .stockAdjust, .beanLifecycle, .defaultBean, .beanPreparation,
             .shotCleanup, .curveMeta, .curveDelete, .presetSlot:
            return false
        }
        return true
    }

    @discardableResult
    func applyDirectActionProposal(id: String, selectedIds: Set<String>? = nil) async -> Bool {
        guard !isBackupRestoreInFlight,
              let idx = displayedActionProposals.firstIndex(where: { $0.id == id }),
              displayedActionProposals[idx].status == .pending else {
            return false
        }
        let item = displayedActionProposals[idx]
        guard item.card.kind.isLightweightDirectApply || item.card.kind.isDangerConfirm else {
            return false
        }
        displayedActionProposals[idx].errorNotice = nil
        do {
            let undoToken = try await onExecuteDirectAction(item.typedProposal, selectedIds)
            directActionUndoTokens[id] = undoToken
            await proposalCoordinators.markActionCommitted(id: id)
            if let freshIdx = displayedActionProposals.firstIndex(where: { $0.id == id }) {
                displayedActionProposals[freshIdx].status = .saved
                displayedActionProposals[freshIdx].canUndo = true
                displayedActionProposals[freshIdx].errorNotice = nil
            }
            await refreshPendingProposalMirror()
            return true
        } catch {
            if let freshIdx = displayedActionProposals.firstIndex(where: { $0.id == id }) {
                if let valErr = error as? DomainProposalValidationError,
                   case .staleRevision = valErr {
                    displayedActionProposals[freshIdx].status = .stale
                } else if let lifeErr = error as? BeanLifecycleError,
                          case .balanceChangedConcurrently = lifeErr {
                    displayedActionProposals[freshIdx].status = .stale
                }
                displayedActionProposals[freshIdx].errorNotice = error.localizedDescription
            }
            return false
        }
    }

    @discardableResult
    func undoDirectActionProposal(id: String) async -> Bool {
        guard !isBackupRestoreInFlight,
              let token = directActionUndoTokens[id],
              let idx = displayedActionProposals.firstIndex(where: { $0.id == id }),
              displayedActionProposals[idx].status == .saved else {
            return false
        }
        displayedActionProposals[idx].errorNotice = nil
        do {
            let restored = try await onUndoDirectAction(token)
            directActionUndoTokens.removeValue(forKey: id)
            if let freshIdx = displayedActionProposals.firstIndex(where: { $0.id == id }) {
                displayedActionProposals[freshIdx].canUndo = false
                if restored {
                    displayedActionProposals[freshIdx].status = .undone
                } else {
                    displayedActionProposals[freshIdx].errorNotice = localeIsZhProvider()
                        ? "数据已发生新变化，无法自动撤销。"
                        : "Underlying data changed; undo is no longer available."
                }
            }
            return restored
        } catch {
            if let freshIdx = displayedActionProposals.firstIndex(where: { $0.id == id }) {
                displayedActionProposals[freshIdx].errorNotice = error.localizedDescription
            }
            return false
        }
    }

    func dismissEditorHandoff() {
        activeEditorHandoff = nil
    }

    func markProposalCommitted(id: String) async {
        await proposalCoordinators.markCurveCommitted(id: id)
        await proposalCoordinators.markActionCommitted(id: id)
        if let idx = displayedCurveProposals.firstIndex(where: { $0.id == id }) {
            displayedCurveProposals[idx].status = .saved
        }
        if let idx = displayedActionProposals.firstIndex(where: { $0.id == id }) {
            displayedActionProposals[idx].status = .saved
        }
        if activeEditorHandoff?.proposalId == id {
            activeEditorHandoff = nil
        }
        await refreshPendingProposalMirror()
    }

    func markProposalStale(id: String) {
        if let idx = displayedCurveProposals.firstIndex(where: { $0.id == id }) {
            displayedCurveProposals[idx].status = .stale
        }
        if let idx = displayedActionProposals.firstIndex(where: { $0.id == id }) {
            displayedActionProposals[idx].status = .stale
        }
        if activeEditorHandoff?.proposalId == id {
            activeEditorHandoff = nil
        }
    }

    func cancelCurveProposal(id: String) async {
        await proposalCoordinators.cancelCurve()
        if let idx = displayedCurveProposals.firstIndex(where: { $0.id == id }) {
            if let token = displayedCurveProposals[idx].draftToken {
                await DomainEditorDraftTokens.shared.removeCurve(token: token)
            }
            displayedCurveProposals[idx].status = .cancelled
        }
        if activeEditorHandoff?.proposalId == id {
            activeEditorHandoff = nil
        }
        await refreshPendingProposalMirror()
    }

    func cancelActionProposal(id: String) async {
        await proposalCoordinators.cancelAction(id: id)
        if let idx = displayedActionProposals.firstIndex(where: { $0.id == id }) {
            if let token = displayedActionProposals[idx].draftToken {
                switch displayedActionProposals[idx].domain {
                case .bean:
                    await DomainEditorDraftTokens.shared.removeBean(token: token)
                case .sequence:
                    await DomainEditorDraftTokens.shared.removeSequence(token: token)
                case .brewReview:
                    await DomainEditorDraftTokens.shared.removeReview(token: token)
                case .curve, .presetSlot:
                    break
                }
            }
            displayedActionProposals[idx].status = .cancelled
        }
        if activeEditorHandoff?.proposalId == id {
            activeEditorHandoff = nil
        }
        await refreshPendingProposalMirror()
    }

    // MARK: - Usage Counters

    func refreshUsageSnapshot() async {
        deviceUsageSnapshot = await usageStore.snapshot()
    }

    func resetDeviceUsage() async {
        do {
            try await usageStore.reset()
            deviceUsageSnapshot = await usageStore.snapshot()
        } catch {
            presentError(AiFailure(kind: .storage))
        }
    }

    // MARK: - Automatic 3-Line Shot Review & Extraction Completion Ticket

    func setShotReviewProfile(id: String?) async throws {
        autoShotReviewErrorBanner = nil
        if let id {
            guard profiles.contains(where: { $0.id == id }) else {
                throw AiProviderProfileStoreError.profileNotFound(id)
            }
        }
        if isMockMode {
            shotReviewProfileId = id
            await refreshShotReviewAuthorization()
            return
        }
        guard let profileStore else { throw AiFailure(kind: .storage) }
        try await profileStore.setShotReviewProfile(id: id)
        shotReviewProfileId = id
        await refreshShotReviewAuthorization()
    }

    func enableAutoShotReview(forProfileId profileId: String? = nil) async throws {
        autoShotReviewErrorBanner = nil
        if isMockMode {
            if let profileId {
                guard profiles.contains(where: { $0.id == profileId }) else {
                    throw AiProviderProfileStoreError.profileNotFound(profileId)
                }
                shotReviewProfileId = profileId
            }
            mockAutoShotReviewEnabled = true
            await refreshShotReviewAuthorization()
            return
        }

        let targetId = profileId ?? effectiveShotReviewProfile.id
        if let profileId {
            try await setShotReviewProfile(id: profileId)
        }
        do {
            _ = try await shotReviewPreferences.enable(forProfileId: targetId)
            await refreshShotReviewAuthorization()
        } catch let err as ShotReviewPreferencesError {
            autoShotReviewErrorBanner = localizedShotReviewError(err)
            await refreshShotReviewAuthorization()
            throw err
        }
    }

    func disableAutoShotReview() async throws {
        autoShotReviewErrorBanner = nil
        if isMockMode {
            mockAutoShotReviewEnabled = false
            mockVisualAutoShotReviewEnabled = false
            mockVisualBoundProfileId = nil
            mockVisualBoundBaseURL = nil
            mockVisualBoundEpoch = nil
            await refreshShotReviewAuthorization()
            return
        }
        do {
            _ = try await shotReviewPreferences.disable()
            await refreshShotReviewAuthorization()
        } catch let err as ShotReviewPreferencesError {
            await refreshShotReviewAuthorization()
            autoShotReviewErrorBanner = localizedShotReviewError(err)
            throw err
        }
    }

    func retryAutoShotReviewRevocation() async throws {
        autoShotReviewErrorBanner = nil
        if isMockMode {
            mockAutoShotReviewEnabled = false
            mockVisualAutoShotReviewEnabled = false
            mockVisualBoundProfileId = nil
            mockVisualBoundBaseURL = nil
            mockVisualBoundEpoch = nil
            await refreshShotReviewAuthorization()
            return
        }
        do {
            _ = try await shotReviewPreferences.retryRevocation()
            await refreshShotReviewAuthorization()
        } catch let err as ShotReviewPreferencesError {
            await refreshShotReviewAuthorization()
            autoShotReviewErrorBanner = localizedShotReviewError(err)
            throw err
        }
    }

    /// Grants opt-in Keychain Grant v2 visual auto-review authorization bound to the effective
    /// shot-review profile's `(id, normalizedBaseURL, credentialEpoch)` and vision capability.
    func enableVisualAutoShotReview() async throws {
        autoShotReviewErrorBanner = nil
        let zh = localeIsZhProvider()
        guard !isAutoShotReviewRevocationUnconfirmed else {
            autoShotReviewErrorBanner = zh
                ? ShotReviewPreferences.revocationWarningZh
                : ShotReviewPreferences.revocationWarningEn
            throw ShotReviewPreferencesError.revocationUnconfirmedMustBeCleared
        }
        guard isAutoShotReviewEnabled else {
            autoShotReviewErrorBanner = zh
                ? "请先开启自动单杯点评，再启用附带无底画面。"
                : "Enable Automatic Shot Review before turning on visual review."
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }
        guard effectiveShotReviewSupportsVision else {
            autoShotReviewErrorBanner = zh
                ? "当前快评模型不支持视觉，请切换支持视觉的模型后再启用。"
                : "The effective shot-review model does not support vision. Switch to a vision-capable model first."
            throw ShotReviewPreferencesError.authorizationWriteFailed
        }

        let targetProfile = effectiveShotReviewProfile
        if isMockMode {
            mockVisualAutoShotReviewEnabled = true
            mockVisualBoundProfileId = targetProfile.id
            mockVisualBoundBaseURL = ShotReviewPreferences.normalizedBaseURL(for: targetProfile)
            mockVisualBoundEpoch = try? keyStore.credentialEpoch(forProfileId: targetProfile.id)
            await refreshShotReviewAuthorization()
            return
        }

        do {
            shotReviewAuthorization = try await shotReviewPreferences.enableVisual(forProfile: targetProfile)
        } catch let err as ShotReviewPreferencesError {
            autoShotReviewErrorBanner = localizedShotReviewError(err)
            await refreshShotReviewAuthorization()
            throw err
        }
    }

    /// Revokes opt-in visual auto-review authorization while preserving telemetry auto-review.
    func disableVisualAutoShotReview() async throws {
        autoShotReviewErrorBanner = nil
        if isMockMode {
            mockVisualAutoShotReviewEnabled = false
            mockVisualBoundProfileId = nil
            mockVisualBoundBaseURL = nil
            mockVisualBoundEpoch = nil
            await refreshShotReviewAuthorization()
            return
        }

        do {
            _ = try await shotReviewPreferences.disableVisual()
            await refreshShotReviewAuthorization()
        } catch let err as ShotReviewPreferencesError {
            await refreshShotReviewAuthorization()
            autoShotReviewErrorBanner = localizedShotReviewError(err)
            throw err
        }
    }

    func clearAutoShotReviewErrorBanner() {
        autoShotReviewErrorBanner = nil
    }

    /// Invoked by `AppShellStore.finalizeActiveShotIfNeeded` ONLY AFTER `ShotHistoryStore` entry,
    /// samples, and `refreshHistory()` (`publishRetained`) have durably persisted an `ENDED` shot.
    func handleShotPersisted(
        entry: ShotHistoryEntry,
        points: [ShotPoint],
        observedRunning: Bool,
        retainedShotIds: Set<String>
    ) {
        guard !isBackupRestoreInFlight,
              entry.status == .ended,
              observedRunning,
              entry.machineTimingInterrupted != true,
              !points.isEmpty else {
            return
        }
        guard activeShotReviewTasks[entry.id] == nil else { return }

        let expectedGen = lifecycleGeneration
        let shotId = entry.id

        let task = Task<AutomaticShotReviewOutcome, Never> { @MainActor [weak self] in
            guard let self else { return .skipped }
            return await self.runAutomaticShotReview(
                entry: entry,
                points: points,
                observedRunning: observedRunning,
                retainedShotIds: retainedShotIds,
                expectedGen: expectedGen
            )
        }
        activeShotReviewTasks[shotId] = task
    }

    /// Explicitly attempts an automatic shot review for a persisted eligible `shotId` that has NOT
    /// been attempted yet (`ShotReviewAttemptsStore` strictly prevents replaying existing `PENDING`/terminal rows).
    @discardableResult
    func triggerShotReviewIfEligible(
        shotId: String,
        retainedShotIds: Set<String>
    ) async -> AutomaticShotReviewOutcome {
        guard !isBackupRestoreInFlight else { return .cancelledForBackupRestore }
        guard let record = await loadShotRecordForReview(shotId) else { return .skipped }
        guard activeShotReviewTasks[shotId] == nil else { return .alreadyAttemptedOrUnretained }

        let expectedGen = lifecycleGeneration
        let task = Task<AutomaticShotReviewOutcome, Never> { @MainActor [weak self] in
            guard let self else { return .skipped }
            return await self.runAutomaticShotReview(
                entry: record.entry,
                points: record.points,
                observedRunning: record.entry.observedRunning,
                retainedShotIds: retainedShotIds,
                expectedGen: expectedGen
            )
        }
        activeShotReviewTasks[shotId] = task
        return await task.value
    }

    func syncCompletionReviewResult(from ledger: [String: ShotReviewResult]) {
        guard let shotId = completionReviewTicket?.completionShotId else {
            completionReviewResult = nil
            return
        }
        completionReviewResult = ledger[shotId]
    }

    @discardableResult
    func consumeCompletionReviewTicket(shotId: String) async -> CompletionShotReviewTicket? {
        let consumed = await completionShotReview.consume(
            completionShotId: shotId,
            ticketId: completionReviewTicket?.ticketId,
            currentKeyRevision: keyStore.revision
        )
        completionReviewTicket = await completionShotReview.peek()
        if completionReviewTicket == nil {
            completionReviewResult = nil
        }
        return consumed
    }

    func dismissCompletionReviewTicket() async {
        await completionShotReview.invalidate()
        completionReviewTicket = nil
        completionReviewResult = nil
    }

    // MARK: - Private Execution Helpers

    private func runAutomaticShotReview(
        entry: ShotHistoryEntry,
        points: [ShotPoint],
        observedRunning: Bool,
        retainedShotIds: Set<String>,
        expectedGen: UInt64
    ) async -> AutomaticShotReviewOutcome {
        defer {
            if lifecycleGeneration == expectedGen {
                activeShotReviewTasks.removeValue(forKey: entry.id)
            }
        }

        if isMockMode {
            guard mockAutoShotReviewEnabled,
                  !isBackupRestoreInFlight,
                  let mockEngine = mockDemoEngine else {
                return .skipped
            }

            let ticket = await completionShotReview.issue(
                completionShotId: entry.id,
                keyRevision: keyStore.revision
            )
            if lifecycleGeneration == expectedGen {
                completionReviewTicket = ticket
                completionReviewResult = ShotReviewResult(status: .pending)
            }

            do {
                let result = try await mockEngine.generateSyntheticShotReview(
                    shotId: entry.id,
                    points: points,
                    retainedShotIds: retainedShotIds,
                    localeIsZh: localeIsZhProvider()
                )
                guard lifecycleGeneration == expectedGen, !isBackupRestoreInFlight, !Task.isCancelled else {
                    return .cancelledForBackupRestore
                }
                completionReviewResult = result
                await onShotReviewLedgerDidChange()
                return .finalized(result)
            } catch {
                guard lifecycleGeneration == expectedGen, !isBackupRestoreInFlight else {
                    return .cancelledForBackupRestore
                }
                let failed = ShotReviewResult(status: .failed)
                completionReviewResult = failed
                await onShotReviewLedgerDidChange()
                return .finalized(failed)
            }
        }

        // Live path: strict ShotReviewPreferences dual authorization + AutomaticShotReviewController.
        guard let controller = automaticShotReviewController,
              !isBackupRestoreInFlight else {
            return .skipped
        }

        let targetProfile = effectiveShotReviewProfile
        let authSnap = await shotReviewPreferences.snapshot(forProfile: targetProfile)
        if lifecycleGeneration == expectedGen {
            shotReviewAuthorization = authSnap
        }
        guard authSnap.isAuthorized else {
            return .skipped
        }
        guard targetProfile.allowsEmptyApiKey || keyStore.hasApiKey(forProfileId: targetProfile.id) else {
            return .skipped
        }

        let ticket = await completionShotReview.issue(
            completionShotId: entry.id,
            keyRevision: keyStore.revision
        )
        if lifecycleGeneration == expectedGen {
            completionReviewTicket = ticket
            completionReviewResult = ShotReviewResult(status: .pending)
        }

        // Opt-in Keychain Grant v2 visual auto-review: bounded <=10s clip readiness wait;
        // any timeout, missing clip, or render failure silently falls back to telemetry-only.
        let effectiveModelId = AiModelPolicy.effectiveShotReviewModelId(for: targetProfile)
        var visualContactSheet: AiInlineImagePayload? = nil
        var visualTimelineCalibrated: Bool = true
        if authSnap.isVisualAuthorized
            && AiModelPolicy.supportsVision(for: targetProfile, modelId: effectiveModelId) {
            if let visualBundle = await prepareBoundedVisualContactSheetForAutoReview(
                shotId: entry.id,
                timeoutSeconds: 10.0,
                expectedGen: expectedGen
            ) {
                visualContactSheet = visualBundle.payload
                visualTimelineCalibrated = visualBundle.timelineCalibrated
            }
        }

        guard lifecycleGeneration == expectedGen, !isBackupRestoreInFlight, !Task.isCancelled else {
            return .cancelledForBackupRestore
        }

        let outcome = await controller.reviewShotIfEligible(
            shotId: entry.id,
            status: entry.status,
            observedRunning: observedRunning,
            machineTimingInterrupted: entry.machineTimingInterrupted,
            points: points,
            localeIsZh: localeIsZhProvider(),
            finalSettledWeightHundredthsGram: entry.weightHundredthsGram,
            visualContactSheet: visualContactSheet,
            visualTimelineCalibrated: visualTimelineCalibrated
        )

        guard lifecycleGeneration == expectedGen, !isBackupRestoreInFlight else {
            return .cancelledForBackupRestore
        }

        switch outcome {
        case .finalized(let result):
            completionReviewResult = result
            await onShotReviewLedgerDidChange()
        case .cancelledForBackupRestore:
            completionReviewTicket = nil
            completionReviewResult = nil
        case .skipped, .alreadyAttemptedOrUnretained:
            if completionReviewTicket?.completionShotId == entry.id {
                await completionShotReview.invalidate()
                completionReviewTicket = nil
                completionReviewResult = nil
            }
            await onShotReviewLedgerDidChange()
        }
        return outcome
    }

    private func executeMockTurn(
        prompt: String,
        contextShotId: String?,
        proposalDomain: AiMockDemoProposalDomain?
    ) async {
        guard let mockEngine = mockDemoEngine else {
            presentError(AiFailure(kind: .storage))
            return
        }
        let profile = activeProfile
        let hasImage = draftAttachments.contains { $0.kind == .image }
        if hasImage && !AiModelPolicy.supportsVision(for: profile) {
            presentError(AiFailure(kind: .visionUnsupported))
            return
        }
        if hasUnreadyDocumentDrafts {
            let hasUnknown = draftAttachments.contains { $0.ocrRecord?.status == .unknown }
            presentError(AiFailure(kind: hasUnknown ? .ocrUnknown : .ocrIncomplete))
            return
        }

        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !draftAttachments.isEmpty || proposalDomain != nil else {
            return
        }

        let attachmentCount = draftAttachments.count
        let attachmentPreviews = await buildAndPersistAttachmentPreviews(
            forProfileId: profile.id,
            effectiveShotId: contextShotId
        )
        let targetShotScopeId = activeSessionScopeShotId
        let expectedGen = lifecycleGeneration
        isStreaming = true
        streamPreview = AiStreamPreview(
            phase: profile.capabilities.supportsReasoningEffort ? .thinking : .answering,
            maxToolCalls: AiChatPolicy.maxToolCallsPerTurn,
            maxWebSearches: profile.capabilities.supportsWebSearch ? AiChatPolicy.maxWebSearchesPerTurn : 0,
            estimatedContextTokens: estimatedContextTokens,
            contextBudgetTokens: contextBudgetTokens,
            startedAtMs: Self.wallNowMs()
        )

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                await self.proposalCoordinators.beginTurn()
                let result = try await mockEngine.runDemoTurn(
                    prompt: trimmed.isEmpty ? "请帮我分析当前附件内容" : trimmed,
                    profile: profile,
                    hasImageAttachment: hasImage,
                    proposalDomain: proposalDomain,
                    contextShotId: contextShotId
                ) { [weak self] event in
                    Task { @MainActor [weak self] in
                        guard let self, self.lifecycleGeneration == expectedGen else { return }
                        self.applyMockStreamEvent(event)
                    }
                }
                guard self.lifecycleGeneration == expectedGen, !Task.isCancelled else { return }

                let ts = Self.wallNowMs()
                var actionPayloads: [String] = []

                if let curveProp = result.curveProposal, let token = result.curveDraftToken {
                    let pendingId = UUID().uuidString.lowercased()
                    if let staged = await self.proposalCoordinators.stageCurve(
                        id: pendingId,
                        curveProp,
                        draftToken: token,
                        atMs: ts
                    ) {
                        self.upsertDisplayedCurveProposal(staged)
                    }
                }
                if let beanProp = result.beanProposal, let token = result.beanDraftToken,
                   let card = try? DomainActionCard.bean(beanProp) {
                    let pendingId = UUID().uuidString.lowercased()
                    if let staged = await self.proposalCoordinators.stageAction(
                        id: pendingId,
                        card: card,
                        typedProposal: .bean(beanProp),
                        draftToken: token,
                        atMs: ts
                    ) {
                        self.upsertDisplayedActionProposal(staged)
                        if let encoded = try? card.encode() { actionPayloads.append(encoded) }
                    }
                }
                if let seqProp = result.sequenceProposal, let token = result.sequenceDraftToken,
                   let card = try? DomainActionCard.sequence(seqProp) {
                    let pendingId = UUID().uuidString.lowercased()
                    if let staged = await self.proposalCoordinators.stageAction(
                        id: pendingId,
                        card: card,
                        typedProposal: .sequence(seqProp),
                        draftToken: token,
                        atMs: ts
                    ) {
                        self.upsertDisplayedActionProposal(staged)
                        if let encoded = try? card.encode() { actionPayloads.append(encoded) }
                    }
                }
                if let reviewProp = result.reviewProposal, let token = result.reviewDraftToken,
                   let card = try? DomainActionCard.brewReview(reviewProp) {
                    let pendingId = UUID().uuidString.lowercased()
                    if let staged = await self.proposalCoordinators.stageAction(
                        id: pendingId,
                        card: card,
                        typedProposal: .brewReview(reviewProp),
                        draftToken: token,
                        atMs: ts
                    ) {
                        self.upsertDisplayedActionProposal(staged)
                        if let encoded = try? card.encode() { actionPayloads.append(encoded) }
                    }
                }

                let userRow = AiTranscriptMessage(
                    role: .user,
                    text: trimmed.isEmpty ? "（已发送附件）" : trimmed,
                    createdAtMs: ts,
                    attachmentCount: attachmentCount,
                    attachmentPreviews: attachmentPreviews
                )
                let assistantRow = AiTranscriptMessage(
                    role: .assistant,
                    text: result.answerMarkdown,
                    reasoningSummary: result.reasoningText,
                    isPartial: false,
                    createdAtMs: ts,
                    toolCallCount: 1,
                    curveCardIds: [],
                    actionCardPayloads: actionPayloads
                )

                let slot = Self.slotKey(for: profile, shotScopeId: targetShotScopeId)
                var rows = self.mockTranscriptsBySlot[slot] ?? []
                rows.append(userRow)
                rows.append(assistantRow)
                self.mockTranscriptsBySlot[slot] = rows
                self.transcript = rows
                await self.refreshPerShotSessionIds()

                self.sessionUsage.inputTokens += result.usage.inputTokens
                self.sessionUsage.outputTokens += result.usage.outputTokens
                self.sessionUsage.reasoningTokens += result.usage.reasoningTokens
                self.sessionRequestCount += 1
                self.estimatedContextTokens += result.usage.totalTokens
                try? await self.usageStore.record(
                    profileId: profile.id,
                    modelId: profile.modelId,
                    requests: 1,
                    inputTokens: Int64(result.usage.inputTokens),
                    outputTokens: Int64(result.usage.outputTokens),
                    reasoningTokens: Int64(result.usage.reasoningTokens),
                    webSearches: profile.capabilities.supportsWebSearch ? 1 : 0,
                    atMs: ts
                )
                await self.refreshPendingProposalMirror()
                await self.clearDraftAttachments()
                await self.refreshUsageSnapshot()
                await self.persistAnalysisReportIfEligible(
                    assistantMessage: assistantRow,
                    userPrompt: trimmed,
                    shotId: contextShotId,
                    modelId: profile.modelId
                )
                self.streamPreview.phase = .completed
                self.isStreaming = false
                if !self.isWorkbenchPresented {
                    self.hasUnreadBackgroundCompletion = true
                    self.hasUnreadBackgroundFailure = false
                }
                self.sessionGeneration &+= 1
            } catch {
                guard self.lifecycleGeneration == expectedGen else { return }
                self.isStreaming = false
                if let failure = error as? AiFailure, failure.kind == .cancelled {
                    self.streamPreview.phase = .idle
                    return
                }
                self.streamPreview.phase = .failed
                if !self.isWorkbenchPresented {
                    self.hasUnreadBackgroundFailure = true
                    self.hasUnreadBackgroundCompletion = false
                }
                self.presentError(error)
            }
        }
        activeTurnTask = task
        await task.value
        if lifecycleGeneration == expectedGen {
            activeTurnTask = nil
        }
    }

    private func completeMockDocumentExtraction(attachmentId: String, forceLocalOffline: Bool) async {
        guard let engine = mockDemoEngine else { return }

        if let idx = mockDemoDrafts.firstIndex(where: { $0.id == attachmentId }) {
            let item = mockDemoDrafts[idx]
            let format = item.documentFormat ?? .pdf
            var effectiveProfile = activeProfile
            if forceLocalOffline {
                effectiveProfile.documentExtractionMode = .localOffline
            }
            let sim = await engine.simulateDocumentExtraction(
                fileName: item.displayName,
                format: format,
                profile: effectiveProfile,
                userConfirmedCloudOcr: !forceLocalOffline
            )
            if case .extracted(let track, let pages, let text, _, _) = sim {
                mockDemoExtractedTexts[attachmentId] = text
                let updatedRecord = AiOcrRecord(
                    attachmentId: attachmentId,
                    profileId: activeProfile.id,
                    format: format,
                    track: track,
                    status: .ready,
                    extractedAttachmentId: "ocr_\(attachmentId)",
                    pageCount: pages,
                    extractedTextBytes: text.utf8.count,
                    updatedAtMs: Self.wallNowMs()
                )
                mockDemoDrafts[idx].ocrRecord = updatedRecord
                if track == .deepSeekCloudOcr {
                    sessionOcrPages += Int64(pages)
                    try? await usageStore.record(
                        profileId: activeProfile.id,
                        modelId: activeProfile.modelId,
                        requests: 1,
                        ocrPages: Int64(pages),
                        atMs: Self.wallNowMs()
                    )
                    await refreshUsageSnapshot()
                }
                await refreshDraftAttachments()
            }
            return
        }

        // Real file staged in Mock mode under DeepSeek cloud OCR -> simulate offline without network!
        guard let staged = draftAttachments.first(where: { $0.id == attachmentId }),
              let format = staged.documentFormat else {
            return
        }
        if forceLocalOffline {
            await extractDocumentLocally(attachmentId: attachmentId)
            return
        }
        let sim = await engine.simulateDocumentExtraction(
            fileName: staged.displayName,
            format: format,
            profile: activeProfile,
            userConfirmedCloudOcr: true
        )
        if case .extracted(let track, let pages, let text, _, _) = sim {
            await attachmentConversation.removeDraft(id: attachmentId)
            mockDemoExtractedTexts[attachmentId] = text
            let record = AiOcrRecord(
                attachmentId: attachmentId,
                profileId: activeProfile.id,
                format: format,
                track: track,
                status: .ready,
                extractedAttachmentId: "ocr_\(attachmentId)",
                pageCount: pages,
                extractedTextBytes: text.utf8.count,
                updatedAtMs: Self.wallNowMs()
            )
            let replaced = AiPreparedAttachment(
                id: attachmentId,
                kind: .document,
                displayName: staged.displayName,
                mimeType: staged.mimeType,
                byteCount: staged.byteCount,
                documentFormat: format,
                sha256Hex: staged.sha256Hex,
                ocrRecord: record
            )
            mockDemoDrafts.append(replaced)
            sessionOcrPages += Int64(pages)
            await refreshDraftAttachments()
        }
    }

    private func applyMockStreamEvent(_ event: AiStreamEvent) {
        switch event {
        case .reasoningDelta(let delta):
            streamPreview.appendReasoning(delta)
        case .textDelta(let delta):
            streamPreview.appendAnswer(delta)
        case .toolCallDelta(_, let id, let name):
            if let name, !name.isEmpty {
                let stepIdx = streamPreview.toolSteps.count + 1
                streamPreview.phase = .runningTool
                streamPreview.toolCallsUsed = stepIdx
                streamPreview.toolSteps.append(
                    AiToolStepPreview(id: id ?? "mock-\(stepIdx)", toolName: name, stepIndex: stepIdx, isFinished: true)
                )
            }
        case .usage(let usage):
            streamPreview.estimatedContextTokens = estimatedContextTokens + usage.totalTokens
        }
    }

    private func handleKeyStoreMutation() async {
        // Invalidates one-shot completion tickets and refreshes credential/authorization projections
        // immediately whenever any key, baseURL, or active profile selection changes.
        await completionShotReview.invalidate()
        completionReviewTicket = nil
        completionReviewResult = nil
        await refreshKeyPresenceAndConsent()
        await refreshShotReviewAuthorization()
    }

    private func reloadReasoningEffortFromStore() async {
        if let loaded = try? await AiReasoningEffort.load(from: preferencesStore) {
            reasoningEffort = loaded
        } else {
            reasoningEffort = .defaultEffort
        }
        if isMockMode, let engine = mockDemoEngine {
            await engine.setReasoningEffort(reasoningEffort)
        }
    }

    func refreshAfterSharedKeychainChange() async {
        await refreshKeyPresenceAndConsent()
        await refreshShotReviewAuthorization()
    }

    private func refreshKeyPresenceAndConsent() async {
        var keys: [String: Bool] = [:]
        var consented: Set<String> = []
        for profile in profiles {
            keys[profile.id] = keyStore.hasApiKey(forProfileId: profile.id)
            if isMockMode {
                consented.insert(profile.id)
            } else if (try? await consentPolicy.hasAcceptedConsent(forProfileId: profile.id)) == true {
                consented.insert(profile.id)
            }
        }
        profileKeyPresence = keys
        consentAcceptedProfileIds = consented
    }

    private func refreshShotReviewAuthorization() async {
        let targetProfile = effectiveShotReviewProfile
        if isMockMode {
            let effectiveModelId = AiModelPolicy.effectiveShotReviewModelId(for: targetProfile)
            let visionOK = AiModelPolicy.supportsVision(for: targetProfile, modelId: effectiveModelId)
            let liveBase = ShotReviewPreferences.normalizedBaseURL(for: targetProfile)
            let liveEpoch = keyStore.currentCredentialEpochIfPresent(forProfileId: targetProfile.id)

            if mockVisualAutoShotReviewEnabled {
                let intact = mockAutoShotReviewEnabled
                    && visionOK
                    && mockVisualBoundProfileId == targetProfile.id
                    && mockVisualBoundBaseURL == liveBase
                    && mockVisualBoundEpoch == liveEpoch
                if !intact {
                    mockVisualAutoShotReviewEnabled = false
                    mockVisualBoundProfileId = nil
                    mockVisualBoundBaseURL = nil
                    mockVisualBoundEpoch = nil
                }
            }

            shotReviewAuthorization = ShotReviewAuthorizationSnapshot(
                enabledInPreferences: mockAutoShotReviewEnabled,
                boundProfileId: targetProfile.id,
                hasValidKeychainGrant: mockAutoShotReviewEnabled,
                epochMatches: true,
                revocationUnconfirmed: false,
                consentRevision: await shotReviewPreferences.currentConsentRevision(),
                visualEnabledInPreferences: mockVisualAutoShotReviewEnabled,
                boundBaseURL: mockVisualBoundBaseURL,
                hasValidVisualKeychainGrant: mockVisualAutoShotReviewEnabled,
                baseURLMatches: mockVisualAutoShotReviewEnabled && mockVisualBoundBaseURL == liveBase,
                effectiveModelSupportsVision: visionOK
            )
            return
        }
        shotReviewAuthorization = await shotReviewPreferences.snapshot(
            forProfile: targetProfile
        )
    }

    // MARK: - Shot Visual Contact-Sheet Rendering, Disk Cache & Bounded Auto-Review Helper

    private struct RenderedShotVisualResult: Sendable {
        let sheetJpegData: Data
        let detailJpegDatas: [Data]
        let metadataJSON: String
        let plan: ShotKeyframePlan
    }

    private func prepareBoundedVisualContactSheetForAutoReview(
        shotId: String,
        timeoutSeconds: Double,
        expectedGen: UInt64
    ) async -> (payload: AiInlineImagePayload, timelineCalibrated: Bool)? {
        guard let visualContext = await awaitShotVisualContext(shotId, timeoutSeconds) else {
            return nil
        }
        guard lifecycleGeneration == expectedGen, !isBackupRestoreInFlight, !Task.isCancelled else {
            return nil
        }
        let rendered = await Task.detached(priority: .utility) {
            await Self.renderOrLoadShotVisualPackage(
                context: visualContext,
                maxDetailFrames: 0
            )
        }.value
        guard lifecycleGeneration == expectedGen,
              !isBackupRestoreInFlight,
              !Task.isCancelled,
              let rendered else {
            return nil
        }
        // Guarantee cached bytes also conform to EXIF-free <= 1 MiB JPEG invariant before inline upload.
        guard let sanitized = try? AiAttachmentImages.processImage(rendered.sheetJpegData) else {
            return nil
        }
        let payload = AiInlineImagePayload(
            mimeType: sanitized.mimeType,
            base64Data: sanitized.jpegData.base64EncodedString()
        )
        return (payload: payload, timelineCalibrated: rendered.plan.timelineCalibrated)
    }

    private nonisolated static func renderOrLoadShotVisualPackage(
        context: ShotVisualReviewContext,
        maxDetailFrames: Int
    ) async -> RenderedShotVisualResult? {
        let shotDurationMs = context.entry?.elapsedMs
            ?? context.points.map(\.elapsedMs).max()
            ?? context.record.durationMs
        let calibration: ShotVideoTimelineCalibration =
            context.record.calibrationState == .calibrated ? .calibrated : .uncalibrated

        let plan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: shotDurationMs,
            clipDurationMs: context.record.durationMs,
            effectiveVideoStartOffsetMs: context.record.effectiveVideoStartOffsetMs,
            calibrationState: calibration,
            points: context.points,
            analysis: context.physicsAnalysis,
            stageMarkers: context.stageMarkers,
            maxDetailFrames: maxDetailFrames
        )
        guard !plan.sheetFrames.isEmpty else { return nil }

        // Fast path: reuse cached derived JPEGs in `<sandbox>/shot_media/keyframes/` when present.
        if let sheetURL = context.sheetCacheURL,
           let cachedSheet = readRegularFileNoSymlink(at: sheetURL),
           !cachedSheet.isEmpty {
            var cachedDetails: [Data] = []
            var allDetailsFound = true
            for idx in 0..<plan.detailFrames.count {
                guard let detailURL = context.detailCacheURL(idx),
                      let detailData = readRegularFileNoSymlink(at: detailURL),
                      !detailData.isEmpty else {
                    allDetailsFound = false
                    break
                }
                cachedDetails.append(detailData)
            }
            if allDetailsFound,
               let metadataJSON = buildShotKeyframeMetadataJSON(plan: plan) {
                return RenderedShotVisualResult(
                    sheetJpegData: cachedSheet,
                    detailJpegDatas: cachedDetails,
                    metadataJSON: metadataJSON,
                    plan: plan
                )
            }
        }

        // Slow path: decode frames via AVAssetImageGenerator + CoreGraphics + EXIF strip.
        guard let package = try? await ShotVideoContactSheetRenderer.render(
            videoURL: context.videoURL,
            plan: plan,
            additionalRotationDegrees: context.record.displayRotationDegrees
        ) else {
            return nil
        }

        // Best-effort cache write under hardened 0o700 backup-excluded keyframes directory.
        if let sheetURL = context.sheetCacheURL {
            persistDerivedKeyframeCache(data: package.contactSheet.jpegData, to: sheetURL)
        }
        for (idx, detail) in package.detailImages.enumerated() {
            if let detailURL = context.detailCacheURL(idx) {
                persistDerivedKeyframeCache(data: detail.jpegData, to: detailURL)
            }
        }

        return RenderedShotVisualResult(
            sheetJpegData: package.contactSheet.jpegData,
            detailJpegDatas: package.detailImages.map(\.jpegData),
            metadataJSON: package.metadataJSON,
            plan: plan
        )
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

    private nonisolated static func readRegularFileNoSymlink(at url: URL) -> Data? {
        guard !isSymlinkPath(url),
              !isSymlinkPath(url.deletingLastPathComponent()) else {
            return nil
        }
        #if canImport(Darwin)
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        #else
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        #endif
        return try? Data(contentsOf: url)
    }

    private nonisolated static func persistDerivedKeyframeCache(data: Data, to url: URL) {
        let dir = url.deletingLastPathComponent()
        guard !isSymlinkPath(dir), !isSymlinkPath(url) else { return }
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            var mutableDir = dir
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try? mutableDir.setResourceValues(resourceValues)
        }
        _ = DurableFileStore.writeAtomicDurable(data: data, to: url)
    }

    private nonisolated static func buildShotKeyframeMetadataJSON(plan: ShotKeyframePlan) -> String? {
        func serializeFrame(_ frame: ShotPlannedKeyframe) -> [String: Any] {
            var dict: [String: Any] = [
                "index": frame.index,
                "videoTimeMs": frame.videoTimeMs,
                "milestone": frame.milestone.rawValue,
                "isAnomalyHighlight": frame.isAnomalyHighlight,
                "label": frame.watermarkLabel,
            ]
            if plan.timelineCalibrated {
                if let shotElapsedMs = frame.shotElapsedMs {
                    dict["shotElapsedMs"] = shotElapsedMs
                }
                if let pressureBar = frame.pressureBar {
                    dict["pressureBar"] = pressureBar
                }
                if let flowMlPerSec = frame.flowMlPerSec {
                    dict["flowMlPerSec"] = flowMlPerSec
                }
                if let beverageWeightGrams = frame.beverageWeightGrams {
                    dict["beverageWeightGrams"] = beverageWeightGrams
                }
            }
            return dict
        }

        let maxCells = max(0, plan.gridColumns * plan.gridRows)
        let sheetFrames = Array(plan.sheetFrames.prefix(maxCells))
        let root: [String: Any] = [
            "dataOnly": true,
            "timelineCalibrated": plan.timelineCalibrated,
            "grid": [
                "columns": plan.gridColumns,
                "rows": plan.gridRows,
            ],
            "frames": sheetFrames.map(serializeFrame),
            "detailFrames": plan.detailFrames.map(serializeFrame),
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: root,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func refreshDraftAttachments() async {
        let realDrafts = await attachmentConversation.allDrafts()
        draftAttachments = realDrafts + mockDemoDrafts
    }

    private func buildAndPersistAttachmentPreviews(
        forProfileId profileId: String,
        effectiveShotId: String?
    ) async -> [AiTranscriptAttachmentRef] {
        let zh = localeIsZhProvider()
        var refs: [AiTranscriptAttachmentRef] = []
        var seenIds = Set<String>()

        for draft in draftAttachments where draft.kind == .image {
            if let visualMeta = stagedShotVisualContext?.attachmentsById[draft.id] {
                let previewId = visualMeta.deterministicAttachmentId
                guard PortableAiSessionSync.isValidAttachmentId(previewId),
                      seenIds.insert(previewId).inserted else {
                    continue
                }
                let relativePath = persistAttachmentPreview(visualMeta.jpegData, previewId)
                refs.append(AiTranscriptAttachmentRef(
                    id: previewId,
                    kind: visualMeta.kind,
                    title: visualMeta.title,
                    shotId: visualMeta.shotId,
                    vaultKey: draft.id,
                    relativeMediaPath: relativePath,
                    timelineCalibrated: visualMeta.timelineCalibrated,
                    shotElapsedMs: visualMeta.shotElapsedMs
                ))
            } else {
                let rawBytes = try? await imageVault.load(id: draft.id, profileId: profileId)
                let hashPrefix = String(draft.sha256Hex.prefix(16))
                let rawPreviewId = hashPrefix.isEmpty ? "att_photo_\(draft.id)" : "att_photo_\(hashPrefix)"
                let previewId = PortableAiSessionSync.isValidAttachmentId(rawPreviewId)
                    ? rawPreviewId
                    : "att_photo_\(Self.shortSha256Hex(draft.id, byteCount: 8))"
                guard seenIds.insert(previewId).inserted else { continue }
                let relativePath = rawBytes.flatMap { persistAttachmentPreview($0, previewId) }
                let trimmedName = draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = trimmedName.isEmpty ? (zh ? "上传照片" : "Photo") : trimmedName
                refs.append(AiTranscriptAttachmentRef(
                    id: previewId,
                    kind: .userPhoto,
                    title: title,
                    shotId: effectiveShotId,
                    vaultKey: draft.id,
                    relativeMediaPath: relativePath,
                    timelineCalibrated: nil,
                    shotElapsedMs: nil
                ))
            }
        }
        return refs
    }

    private func loadActiveSessionIntoUI() async {
        contextBudgetTokens = AiContextPolicy.workingBudgetTokens(
            for: activeProfile.capabilities.contextWindowTokens
        )
        if isMockMode {
            loadMockSlotIntoUI()
            return
        }
        guard let chatEngine else {
            transcript = []
            sessionLockReason = nil
            estimatedContextTokens = 0
            return
        }
        do {
            let state = try await chatEngine.loadActiveSession(shotScopeId: activeSessionScopeShotId)
            applyLoadedSessionState(state)
        } catch {
            presentError(error)
        }
    }

    private func loadMockSlotIntoUI() {
        contextBudgetTokens = AiContextPolicy.workingBudgetTokens(
            for: activeProfile.capabilities.contextWindowTokens
        )
        let rows = mockTranscriptsBySlot[Self.slotKey(for: activeProfile, shotScopeId: activeSessionScopeShotId)] ?? []
        transcript = rows
        sessionLockReason = nil
        estimatedContextTokens = rows.reduce(0) { $0 + max(16, $1.text.utf8.count / 2) }
        sessionGeneration &+= 1
    }

    private func applyLoadedSessionState(_ state: AiSessionState) {
        switch state {
        case .empty:
            transcript = []
            sessionLockReason = nil
            estimatedContextTokens = 0
        case .ready(let snapshot):
            transcript = snapshot.transcript
            sessionLockReason = nil
            recomputeEstimatedContextTokens(from: snapshot)
        case .locked(let reason):
            transcript = []
            sessionLockReason = reason
            estimatedContextTokens = 0
        }
        sessionGeneration &+= 1
    }

    private func recomputeEstimatedContextTokens(from snapshot: AiChatSessionSnapshot) {
        let systemPrompt = AiPromptTemplates.buildSystemPrompt(
            capabilities: activeProfile.capabilities,
            selectedHistoryId: activeContextShotId,
            localeIsZh: localeIsZhProvider()
        )
        let localEstimate = AiContextCompactor.estimateContextTokens(
            systemPrompt: systemPrompt,
            messages: snapshot.protocolHistory.messages
        )
        let reportedEstimate = snapshot.protocolHistory.lastReportedInputTokens
            + snapshot.protocolHistory.lastReportedOutputTokens
        estimatedContextTokens = max(localEstimate, reportedEstimate)
        contextBudgetTokens = AiContextPolicy.workingBudgetTokens(
            for: activeProfile.capabilities.contextWindowTokens
        )
    }

    private func syncProposalsAndCardsFromActors() async {
        presentedCurveCards = await curveCardCollector.currentPresentedCards()
        let snap = await proposalCoordinators.snapshot()
        pendingCurveProposal = snap.pendingCurve
        pendingActionProposals = snap.pendingActions
        if let curve = snap.pendingCurve {
            upsertDisplayedCurveProposal(curve)
        }
        for action in snap.pendingActions {
            upsertDisplayedActionProposal(action)
        }
    }

    private func refreshPendingProposalMirror() async {
        let snap = await proposalCoordinators.snapshot()
        pendingCurveProposal = snap.pendingCurve
        pendingActionProposals = snap.pendingActions
    }

    private func upsertDisplayedCurveProposal(_ pending: AiPendingCurveProposal) {
        if let idx = displayedCurveProposals.firstIndex(where: { $0.id == pending.id }) {
            displayedCurveProposals[idx].status = .pending
        } else {
            displayedCurveProposals.append(
                AiDisplayedCurveProposal(
                    id: pending.id,
                    proposal: pending.proposal,
                    draftToken: pending.draftToken,
                    createdAtMs: pending.createdAtMs,
                    status: .pending
                )
            )
        }
    }

    private func upsertDisplayedActionProposal(_ pending: AiPendingActionProposal) {
        if let idx = displayedActionProposals.firstIndex(where: { $0.id == pending.id }) {
            displayedActionProposals[idx].status = .pending
        } else {
            displayedActionProposals.append(
                AiDisplayedActionProposal(
                    id: pending.id,
                    domain: pending.domain,
                    card: pending.card,
                    typedProposal: pending.typedProposal,
                    draftToken: pending.draftToken,
                    createdAtMs: pending.createdAtMs,
                    status: .pending
                )
            )
        }
    }

    private func persistAnalysisReportIfEligible(
        assistantMessage: AiTranscriptMessage,
        userPrompt: String,
        shotId: String?,
        modelId: String
    ) async {
        guard let reportStore = aiAnalysisReportStore else { return }
        guard AiAnalysisReport.shouldPersistAssistantReply(
            text: assistantMessage.text,
            shotId: shotId,
            toolCallCount: assistantMessage.toolCallCount
        ) else {
            return
        }

        let meta = resolveReportMetadata(shotId)
        let title = AiAnalysisReport.deriveTitle(
            fromMarkdown: assistantMessage.text,
            shotCurveName: meta.curveName,
            beanName: meta.beanName,
            userPrompt: userPrompt,
            localeIsZh: localeIsZhProvider()
        )
        let report = AiAnalysisReport(
            id: AiAnalysisReport.reportId(forMessageId: assistantMessage.id),
            shotId: shotId,
            title: title,
            markdownBody: assistantMessage.text,
            curveId: meta.curveId,
            curveName: meta.curveName,
            beanName: meta.beanName,
            modelId: modelId,
            createdAtMs: assistantMessage.createdAtMs,
            updatedAtMs: assistantMessage.createdAtMs,
            isPinned: false
        )
        if (try? await reportStore.upsert(report)) != nil {
            await onAiAnalysisReportDidChange()
        }
    }

    private func resetTurnEphemeralUIState() {
        activeEditorHandoff = nil
        presentedCurveCards = []
        pendingCurveProposal = nil
        pendingActionProposals = []
        displayedCurveProposals = []
        displayedActionProposals = []
        directActionUndoTokens.removeAll()
        directActionUndoTokens.removeAll()
        streamPreview = AiStreamPreview()
        isStreaming = false
    }

    private func presentError(_ error: Error) {
        if let failure = error as? AiFailure {
            lastFailure = failure
            lastErrorMessage = localizedMessage(for: failure)
            return
        }
        if let keyError = error as? AiKeyStoreError {
            let mapped: AiFailure
            switch keyError {
            case .staleRevision:
                mapped = AiFailure(kind: .cancelled)
            case .missingApiKey, .invalidApiKey, .invalidProfileId, .failedWrite, .vaultUnavailable:
                mapped = AiFailure(kind: .key)
            }
            lastFailure = mapped
            lastErrorMessage = localizedMessage(for: mapped)
            return
        }
        lastFailure = AiFailure(kind: .storage)
        lastErrorMessage = localeIsZhProvider()
            ? "操作未能完成，请检查当前配置后重试。"
            : "The operation could not be completed. Please check your configuration and try again."
    }

    private func localizedMessage(for failure: AiFailure) -> String {
        localeIsZhProvider() ? failure.userFacingMessageZh : failure.userFacingMessageEn
    }

    private func localizedShotReviewError(_ error: ShotReviewPreferencesError) -> String {
        let zh = localeIsZhProvider()
        switch error {
        case .invalidProfileId:
            return zh ? "所选点评服务配置无效。" : "Selected shot-review provider profile is invalid."
        case .revocationUnconfirmedMustBeCleared:
            return zh ? ShotReviewPreferences.revocationWarningZh : ShotReviewPreferences.revocationWarningEn
        case .authorizationWriteFailed:
            return zh ? "保存自动单杯点评授权失败，请重试。" : "Could not save automatic shot review authorization. Please try again."
        case .revocationFailed:
            return zh ? ShotReviewPreferences.revocationWarningZh : ShotReviewPreferences.revocationWarningEn
        }
    }

    private static func slotKey(for profile: AiProviderProfile, shotScopeId: String? = nil) -> String {
        PortableAiSessionRecord.makeSlotKey(
            profileId: profile.id,
            modelId: profile.modelId,
            shotScopeId: shotScopeId
        )
    }

    private static func shortSha256Hex(_ raw: String, byteCount: Int) -> String {
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(max(1, byteCount)).map { String(format: "%02x", $0) }.joined()
    }

    private static func wallNowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }
}
