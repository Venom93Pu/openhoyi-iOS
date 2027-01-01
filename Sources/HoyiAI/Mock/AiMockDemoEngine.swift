import Foundation
import HoyiData
import HoyiProtocol

/// Mock-sandbox store bundle backing 100% offline `DomainBridge` proposal validation
/// and `ShotReviewAttemptsStore` persistence inside `mock-sandbox/`.
public struct AiMockSandboxStores: Sendable {
    public let sandbox: StorageSandbox
    public let curveStore: CustomCurveStore
    public let beanInventory: BeanInventoryStore
    public let beanMetadata: BeanMetadataStore
    public let sequenceStore: CurveSequenceStore
    public let brewJournal: BrewJournalStore
    public let shotReviewAttempts: ShotReviewAttemptsStore
    public let curveLibrary: CurveLibrary
    public let factoryCatalog: BundledFactoryCurveCatalog
    public let draftTokens: DomainEditorDraftTokens

    public init(
        sandbox: StorageSandbox,
        curveStore: CustomCurveStore? = nil,
        beanInventory: BeanInventoryStore? = nil,
        beanMetadata: BeanMetadataStore? = nil,
        sequenceStore: CurveSequenceStore? = nil,
        brewJournal: BrewJournalStore? = nil,
        shotReviewAttempts: ShotReviewAttemptsStore? = nil,
        factoryCatalog: BundledFactoryCurveCatalog? = nil,
        draftTokens: DomainEditorDraftTokens = DomainEditorDraftTokens()
    ) throws {
        // Hard isolation invariant: AiMockDemoEngine MUST NEVER touch `.live` sandbox!
        guard sandbox.mode == .mock else {
            throw AiFailure(kind: .unsupported)
        }
        try sandbox.prepareDirectories()
        let catalog = try factoryCatalog ?? BundledFactoryCurveCatalog.loadBundled()
        let resolvedCurves = try curveStore ?? CustomCurveStore(sandbox: sandbox)
        let resolvedBeans = try beanInventory ?? BeanInventoryStore(sandbox: sandbox)
        let resolvedBeanMeta = try beanMetadata ?? BeanMetadataStore(sandbox: sandbox)
        let resolvedSequences = try sequenceStore ?? CurveSequenceStore(sandbox: sandbox)
        let resolvedJournal = try brewJournal ?? BrewJournalStore(sandbox: sandbox)
        let resolvedAttempts = shotReviewAttempts ?? ShotReviewAttemptsStore(sandbox: sandbox)
        let library = CurveLibrary(
            factoryCatalog: catalog,
            customCurveStore: resolvedCurves,
            sequenceStore: resolvedSequences
        )

        self.sandbox = sandbox
        self.curveStore = resolvedCurves
        self.beanInventory = resolvedBeans
        self.beanMetadata = resolvedBeanMeta
        self.sequenceStore = resolvedSequences
        self.brewJournal = resolvedJournal
        self.shotReviewAttempts = resolvedAttempts
        self.curveLibrary = library
        self.factoryCatalog = catalog
        self.draftTokens = draftTokens
    }
}

/// Offline simulated document extraction outcome for demonstrating DeepSeek paid OCR confirmation
/// vs zero-cost Apple-native offline extraction across all four provider protocols.
public enum AiMockDocumentDemoResult: Equatable, Sendable {
    case awaitingDeepSeekPaidConfirmation(bannerZh: String, bannerEn: String)
    case extracted(
        track: AiDocumentExtractionMode,
        pages: Int,
        extractedText: String,
        bannerZh: String,
        bannerEn: String
    )
}

/// Proposal domain requested in an offline `AiMockDemoEngine` demonstration turn.
public enum AiMockDemoProposalDomain: String, CaseIterable, Equatable, Sendable {
    case customCurve = "custom_curve"
    case beanEntry = "bean_entry"
    case curveSequence = "curve_sequence"
    case brewReview = "brew_review"
}

/// Output of a single 100% offline `AiMockDemoEngine` turn.
public struct AiMockDemoTurnResult: Equatable, Sendable {
    public let profile: AiProviderProfile
    public let availableToolNames: [String]
    public let reasoningText: String?
    public let answerMarkdown: String
    public let curveProposal: DomainCustomCurveProposal?
    public let curveDraftToken: String?
    public let beanProposal: DomainBeanProposal?
    public let beanDraftToken: String?
    public let sequenceProposal: DomainSequenceProposal?
    public let sequenceDraftToken: String?
    public let reviewProposal: DomainBrewReviewProposal?
    public let reviewDraftToken: String?
    public let usage: AiTokenUsage

    public init(
        profile: AiProviderProfile,
        availableToolNames: [String],
        reasoningText: String?,
        answerMarkdown: String,
        curveProposal: DomainCustomCurveProposal? = nil,
        curveDraftToken: String? = nil,
        beanProposal: DomainBeanProposal? = nil,
        beanDraftToken: String? = nil,
        sequenceProposal: DomainSequenceProposal? = nil,
        sequenceDraftToken: String? = nil,
        reviewProposal: DomainBrewReviewProposal? = nil,
        reviewDraftToken: String? = nil,
        usage: AiTokenUsage
    ) {
        self.profile = profile
        self.availableToolNames = availableToolNames
        self.reasoningText = reasoningText
        self.answerMarkdown = answerMarkdown
        self.curveProposal = curveProposal
        self.curveDraftToken = curveDraftToken
        self.beanProposal = beanProposal
        self.beanDraftToken = beanDraftToken
        self.sequenceProposal = sequenceProposal
        self.sequenceDraftToken = sequenceDraftToken
        self.reviewProposal = reviewProposal
        self.reviewDraftToken = reviewDraftToken
        self.usage = usage
    }
}

/// 100% offline four-protocol Mock advisor engine (strictly ZERO `URLSession` / network usage).
///
/// Features:
/// - Ships 4 built-in offline demo profiles (`DeepSeek Flash`, `OpenAI 兼容演示`,
///   `Claude 原生演示`, `Gemini 原生演示`) plus DeepSeek `deepseek-v4-pro` vision toggle.
/// - Demonstrates exact 16-tool (`web_search` on DeepSeek Official) vs 15-tool degradation.
/// - Blocks image attachments whenever `profile.capabilities.supportsVision == false`.
/// - Demonstrates DeepSeek paid cloud OCR confirmation strip vs free local offline extraction.
/// - Produces genuine `HoyiData/DomainBridge/` validated draft proposals across all 4 domains
///   (custom curve, bean entry, curve sequence, brew review) with real `DomainEditorDraftTokens`
///   bound strictly to `mock-sandbox/` (never touching `live/` or Live Keychain).
/// - Synthesizes strict 3-line shot reviews persisted via `ShotReviewAttemptsStore` passing
///   `PassthroughDocumentValidator.validateShotReviewAttempts`.
public actor AiMockDemoEngine {
    public static let deepSeekDemoProfileId = "mock-deepseek-flash"
    public static let openAIDemoProfileId = "mock-openai-compat"
    public static let claudeDemoProfileId = "mock-claude-native"
    public static let geminiDemoProfileId = "mock-gemini-native"

    /// Exact 23 read-only / card / proposal local tools shared by all 4 protocols.
    public static let localToolNames: [String] = AiToolName.localToolNames.map(\.rawValue)

    public static let webSearchToolName = "web_search"

    public static func defaultDemoProfiles() -> [AiProviderProfile] {
        [
            AiProviderProfile(
                id: deepSeekDemoProfileId,
                name: "DeepSeek Flash",
                protocolKind: .deepseekOfficial,
                baseURL: nil,
                modelId: AiDeepSeekModel.flash.rawValue,
                supportsVision: true,
                supportsReasoningEffort: true,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: AiContextPolicy.workingWindowTokens,
                documentExtractionMode: .deepSeekCloudOcr,
                isBuiltInDefault: true
            ),
            AiProviderProfile(
                id: openAIDemoProfileId,
                name: "OpenAI 兼容演示",
                protocolKind: .openAICompatible,
                baseURL: "https://api.openai.com/v1",
                modelId: "gpt-4.1",
                supportsVision: true,
                supportsReasoningEffort: true,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: 128_000,
                documentExtractionMode: .localOffline,
                isBuiltInDefault: false
            ),
            AiProviderProfile(
                id: claudeDemoProfileId,
                name: "Claude 原生演示",
                protocolKind: .anthropicNative,
                baseURL: "https://api.anthropic.com",
                modelId: "claude-sonnet-4-20250514",
                supportsVision: true,
                supportsReasoningEffort: true,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: 200_000,
                documentExtractionMode: .localOffline,
                isBuiltInDefault: false
            ),
            AiProviderProfile(
                id: geminiDemoProfileId,
                name: "Gemini 原生演示",
                protocolKind: .geminiNative,
                baseURL: "https://generativelanguage.googleapis.com",
                modelId: "gemini-2.5-flash",
                supportsVision: true,
                supportsReasoningEffort: true,
                allowLocalNetworkHTTP: false,
                contextWindowTokens: AiContextPolicy.workingWindowTokens,
                documentExtractionMode: .localOffline,
                isBuiltInDefault: false
            ),
        ]
    }

    public let stores: AiMockSandboxStores
    private var profiles: [AiProviderProfile]
    private var activeProfileId: String
    private var reasoningEffort: AiReasoningEffort = .high

    public init(stores: AiMockSandboxStores) {
        self.stores = stores
        let defaults = Self.defaultDemoProfiles()
        self.profiles = defaults
        self.activeProfileId = Self.deepSeekDemoProfileId
    }

    public init(sandbox: StorageSandbox) throws {
        let stores = try AiMockSandboxStores(sandbox: sandbox)
        self.init(stores: stores)
    }

    // MARK: - Demo Profile Management & Capability Inspection

    public func allProfiles() -> [AiProviderProfile] {
        profiles
    }

    public func activeProfile() -> AiProviderProfile {
        profiles.first(where: { $0.id == activeProfileId }) ?? Self.defaultDemoProfiles()[0]
    }

    @discardableResult
    public func selectProfile(id: String) throws -> AiProviderProfile {
        guard let target = profiles.first(where: { $0.id == id }) else {
            throw AiFailure(kind: .unsupported)
        }
        activeProfileId = target.id
        return target
    }

    /// Switches model ID on an existing Mock profile (e.g., `deepseek-flash` <-> `deepseek-v4-pro`
    /// to demonstrate `supportsVision == false` image blocking without silent fallback).
    @discardableResult
    public func setModel(profileId: String, modelId: String) throws -> AiProviderProfile {
        guard let index = profiles.firstIndex(where: { $0.id == profileId }) else {
            throw AiFailure(kind: .unsupported)
        }
        let existing = profiles[index]
        guard AiModelPolicy.isValidModelId(modelId, protocolKind: existing.protocolKind) else {
            throw AiFailure(kind: .badRequest, providerReason: .invalidModel, providerParameter: .model)
        }
        let updated = AiProviderProfile(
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
        profiles[index] = updated
        return updated
    }

    @discardableResult
    public func setDocumentExtractionMode(
        profileId: String,
        mode: AiDocumentExtractionMode
    ) throws -> AiProviderProfile {
        guard let index = profiles.firstIndex(where: { $0.id == profileId }) else {
            throw AiFailure(kind: .unsupported)
        }
        let existing = profiles[index]
        let updated = AiProviderProfile(
            id: existing.id,
            name: existing.name,
            protocolKind: existing.protocolKind,
            baseURL: existing.baseURL,
            modelId: existing.modelId,
            supportsVision: existing.supportsVision,
            supportsReasoningEffort: existing.supportsReasoningEffort,
            allowLocalNetworkHTTP: existing.allowLocalNetworkHTTP,
            contextWindowTokens: existing.contextWindowTokens,
            documentExtractionMode: mode,
            isBuiltInDefault: existing.isBuiltInDefault
        )
        profiles[index] = updated
        return updated
    }

    public func setReasoningEffort(_ effort: AiReasoningEffort) {
        reasoningEffort = effort
    }

    public func currentReasoningEffort() -> AiReasoningEffort {
        reasoningEffort
    }

    /// Returns exact 16 tools (including `web_search`) for `deepseekOfficial` and exact 15 local
    /// tools (without `web_search`) for `openAICompatible`, `anthropicNative`, and `geminiNative`.
    public static func availableToolNames(for profile: AiProviderProfile) -> [String] {
        if profile.capabilities.supportsWebSearch {
            return localToolNames + [webSearchToolName]
        }
        return localToolNames
    }

    /// Instant offline connection check for Mock Provider Manager UI (zero network).
    public func simulateTestConnection(for profile: AiProviderProfile) -> String {
        "\(profile.name)（\(profile.protocolKind.displayNameZh) · \(profile.modelId)）离线演示连接正常。"
    }

    // MARK: - Dual-Track Document Extraction Demo (DeepSeek Paid OCR Strip vs Local Offline)

    public func simulateDocumentExtraction(
        fileName: String,
        format: AiAttachmentDocumentFormat,
        profile overrideProfile: AiProviderProfile? = nil,
        userConfirmedCloudOcr: Bool = false
    ) -> AiMockDocumentDemoResult {
        let profile = overrideProfile ?? activeProfile()
        let safeName = AiAttachmentDraftLimits.sanitizeDisplayName(fileName)
        let mode = profile.effectiveDocumentExtractionMode

        if mode == .deepSeekCloudOcr {
            if !userConfirmedCloudOcr {
                return .awaitingDeepSeekPaidConfirmation(
                    bannerZh: "待确认文字提取 · 调用 DeepSeek OCR 按页计费",
                    bannerEn: "Confirm paid text extraction via DeepSeek OCR"
                )
            }
            let sample = "[Page 1]\n离线演示文档（\(safeName)）：93°C 三段变压意式方案，前段 3.0 bar 闷蒸 4 秒，主段 8.5 bar，目标液重 36g。\n\n[Page 2]\n烘焙豆档案参考：埃塞俄比亚水洗花魁，浅烘，养豆 7 天进入赏味期。"
            return .extracted(
                track: .deepSeekCloudOcr,
                pages: 2,
                extractedText: sample,
                bannerZh: "已提取 2 页文档文字（离线演示）",
                bannerEn: "Extracted 2 pages of document text (offline demo)"
            )
        } else {
            let header = format == .pptx ? "[Slide 1]" : "[Page 1]"
            let second = format == .pptx ? "[Slide 2]" : "[Page 2]"
            let sample = "\(header)\n本机离线提取演示（\(safeName)）：92°C 变温五段手冲编排，总注水 225 mL。\n\n\(second)\n参数要点：流速 4.0 mL/s，首段闷蒸 35 秒，后段降温至 90°C 提升甜感。"
            return .extracted(
                track: .localOffline,
                pages: 2,
                extractedText: sample,
                bannerZh: "本机已提取 2 页（免费离线）",
                bannerEn: "Extracted 2 pages offline on device (free)"
            )
        }
    }

    // MARK: - 4 Real `DomainBridge`-Validated Draft Proposals (Mock Sandbox Only)

    /// Generates a real schema-3 `DomainCustomCurveProposal` validated by `DomainCurveProposalValidator`
    /// and registers a one-shot token in `stores.draftTokens` (opens Mock curve editor, never direct-writes).
    public func makeDemoCurveProposal(
        name: String = "演示柔和变压 8.5bar"
    ) async throws -> (proposal: DomainCustomCurveProposal, draftToken: String) {
        let demoCurve = CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: name,
            temperatureC: 93,
            targetHundredthsGram: 3_600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 85, waterTenthsMl: 250),
                CustomCurveDocument.Stage(target: 60, waterTenthsMl: 150),
            ],
            totalWaterLimitMl: 55,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: false,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 4,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 200,
                inactiveStages: [
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                ]
            )
        )
        guard var curveObj = try JSONSerialization.jsonObject(with: Data(demoCurve.encode().utf8)) as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }
        curveObj.removeValue(forKey: "id")
        let payloadData = try JSONSerialization.data(
            withJSONObject: [
                "operation": "create",
                "curve": curveObj,
            ],
            options: [.sortedKeys]
        )
        let argsJSON = String(decoding: payloadData, as: UTF8.self)
        let proposal = try await DomainCurveProposalValidator.validate(
            argumentsJSON: argsJSON,
            store: stores.curveStore,
            resolveFactory: { [catalog = stores.factoryCatalog] id in catalog.curve(id: id) }
        )
        let token = try await stores.draftTokens.putCurve(
            proposal: proposal,
            store: stores.curveStore,
            resolveFactory: { [catalog = stores.factoryCatalog] id in catalog.curve(id: id) },
            originCurrent: { true }
        )
        return (proposal, token)
    }

    /// Generates a real v3 `DomainBeanProposal` validated by `DomainActionProposalValidator.validateBean`
    /// and registers a one-shot token in `stores.draftTokens` (bound to an existing factory curve).
    public func makeDemoBeanProposal(
        beanName: String = "埃塞俄比亚 耶加雪菲 水洗（演示）"
    ) async throws -> (proposal: DomainBeanProposal, draftToken: String) {
        let args: [String: Any] = [
            "operation": "create_bean_batch",
            "beanName": beanName,
            "initialGrams": 250.0,
            "flavorNotes": "茉莉花 · 佛手柑 · 白桃",
            "roaster": "OpenHOYI Mock Roastery",
            "country": "埃塞俄比亚",
            "region": "耶加雪菲",
            "process": "水洗",
            "roastLevel": "浅烘",
            "restDays": 7,
            "peakDays": 30,
            "defaultDoseGrams": 18.0,
            "defaultCurveId": "factory-v3-001",
            "priceYuan": 128.0,
            "currency": "CNY",
            "storageStatus": BeanMetadataStore.statusStock,
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
        let argsJSON = String(decoding: payloadData, as: UTF8.self)

        let proposal = try await DomainActionProposalValidator.validateBean(
            argumentsJSON: argsJSON,
            inventory: stores.beanInventory,
            metadata: stores.beanMetadata,
            library: stores.curveLibrary
        )
        let inventory = stores.beanInventory
        let metadata = stores.beanMetadata
        let token = try await stores.draftTokens.putBean(
            proposal: proposal,
            beanExists: { id in await inventory.batches().contains { $0.batch.bean.id == id } },
            originCurrent: { true },
            currentFlavor: { id in await metadata.flavorOf(id) }
        )
        return (proposal, token)
    }

    /// Generates a real `DomainSequenceProposal` validated by `DomainActionProposalValidator.validateSequence`
    /// (copying the bundled `seq-preset-hybrid-temp-drop` pour-over preset) and registers a one-shot token.
    public func makeDemoSequenceProposal(
        name: String = "演示变温四六手冲编排"
    ) async throws -> (proposal: DomainSequenceProposal, draftToken: String) {
        let presetId = CurveSequenceCatalog.Preset.hybridTempDrop.id
        guard let preset = CurveSequenceCatalog.find(id: presetId) else {
            throw AiFailure(kind: .unsupported)
        }
        let editedDoc = CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: name,
            targetHundredthsGram: preset.targetHundredthsGram,
            mode: preset.mode,
            autoPour: preset.autoPour,
            customGroup: preset.customGroup,
            brewNote: "离线演示编排草稿：首段 96°C 充分浸润，后段降至 90°C 平衡甜感。"
        )
        guard var seqObj = try JSONSerialization.jsonObject(with: Data(editedDoc.encode().utf8)) as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }
        seqObj.removeValue(forKey: "id")

        let payloadData = try JSONSerialization.data(
            withJSONObject: [
                "operation": "copy_from_preset",
                "sourceId": presetId,
                "sequence": seqObj,
            ],
            options: [.sortedKeys]
        )
        let argsJSON = String(decoding: payloadData, as: UTF8.self)

        let proposal = try await DomainActionProposalValidator.validateSequence(
            argumentsJSON: argsJSON,
            store: stores.sequenceStore
        )
        let token = try await stores.draftTokens.putSequence(
            proposal: proposal,
            store: stores.sequenceStore,
            originCurrent: { true }
        )
        return (proposal, token)
    }

    /// Generates a real `DomainBrewReviewProposal` validated by `DomainActionProposalValidator.validateReview`
    /// against an existing Mock `BrewJournalStore` entry (seeding a demo observation in `mock-sandbox/` if needed)
    /// and registers a one-shot token in `stores.draftTokens`.
    public func makeDemoBrewReviewProposal(
        shotId: String? = nil,
        selectedHistoryId: String? = nil
    ) async throws -> (proposal: DomainBrewReviewProposal, draftToken: String) {
        let resolvedShotId: String
        if let requested = shotId {
            resolvedShotId = requested
        } else if let existing = await stores.brewJournal.entries().first {
            resolvedShotId = existing.observation.id
        } else {
            let demoShotId = "mock-shot-demo-001"
            try await stores.brewJournal.observe(
                BrewJournalObservation(
                    id: demoShotId,
                    curveId: "factory-v3-001",
                    startedAtMs: 1_740_000_000_000,
                    endedAtMs: 1_740_000_029_000,
                    elapsedMs: 29_000,
                    status: .ended,
                    weightHundredthsGram: 3_620
                )
            )
            resolvedShotId = demoShotId
        }

        let args: [String: Any] = [
            "shotId": resolvedShotId,
            "grind": "C40 18 格",
            "curveExpectation": "前段稳压浸润，中后段保持甜感与干净尾韵",
            "taste": "酸甜平衡，花香明显，余韵顺滑",
            "nextAdjustment": "下次可尝试调细半格观察 28–30 秒出液流速",
            "rating": 5,
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
        let argsJSON = String(decoding: payloadData, as: UTF8.self)

        let inventory = stores.beanInventory
        let proposal = try await DomainActionProposalValidator.validateReview(
            argumentsJSON: argsJSON,
            journal: stores.brewJournal,
            findBean: { beanId in
                await inventory.batches().first(where: { $0.batch.bean.id == beanId })?.batch.bean
            },
            selectedHistoryId: selectedHistoryId
        )
        let token = try await stores.draftTokens.putReview(
            proposal: proposal,
            journal: stores.brewJournal,
            originCurrent: { true }
        )
        return (proposal, token)
    }

    // MARK: - Simulated Offline Streaming Turn

    /// Executes a 100% offline simulated streaming turn for the active (or specified) demo profile.
    /// - Enforces `supportsVision == false` image blocking without silent fallback.
    /// - Emits incremental `AiStreamEvent`s (`reasoningDelta`, `toolCallDelta`, `textDelta`, `usage`).
    /// - Optionally attaches a real `DomainBridge`-validated proposal and draft token.
    public func runDemoTurn(
        prompt: String,
        profile overrideProfile: AiProviderProfile? = nil,
        hasImageAttachment: Bool = false,
        proposalDomain: AiMockDemoProposalDomain? = nil,
        contextShotId: String? = nil,
        onEvent: @escaping @Sendable (AiStreamEvent) -> Void = { _ in }
    ) async throws -> AiMockDemoTurnResult {
        let profile = overrideProfile ?? activeProfile()

        if hasImageAttachment && !AiModelPolicy.supportsVision(for: profile) {
            throw AiFailure(kind: .visionUnsupported)
        }

        let tools = Self.availableToolNames(for: profile)
        let reasoningText: String? = profile.capabilities.supportsReasoningEffort
            ? "正在使用「\(profile.name)」（\(profile.protocolKind.displayNameZh) · \(profile.modelId)）离线分析（可用只读与草稿工具 \(tools.count) 项，零直写、零控机）。"
            : nil

        if let reasoningText {
            onEvent(.reasoningDelta(reasoningText))
        }

        let inferredDomain = proposalDomain ?? inferProposalDomain(from: prompt)
        let simulatedToolName: String
        switch inferredDomain {
        case .customCurve:
            simulatedToolName = "propose_custom_curve"
        case .beanEntry:
            simulatedToolName = "propose_bean_entry"
        case .curveSequence:
            simulatedToolName = "propose_curve_sequence"
        case .brewReview:
            simulatedToolName = "propose_brew_review"
        case nil:
            simulatedToolName = profile.capabilities.supportsWebSearch ? "web_search" : "extraction_history"
        }
        onEvent(.toolCallDelta(index: 0, id: "mock-call-1", name: simulatedToolName))

        var curveProposal: DomainCustomCurveProposal?
        var curveToken: String?
        var beanProposal: DomainBeanProposal?
        var beanToken: String?
        var sequenceProposal: DomainSequenceProposal?
        var sequenceToken: String?
        var reviewProposal: DomainBrewReviewProposal?
        var reviewToken: String?

        let answer: String
        switch inferredDomain {
        case .customCurve:
            let built = try await makeDemoCurveProposal()
            curveProposal = built.proposal
            curveToken = built.draftToken
            answer = "已基于当前模拟环境生成一条 3 段柔和变压曲线草稿（93°C · 目标 36g）。本草稿不直写也不控机，请点击卡片在曲线编辑器中确认后手动保存。"

        case .beanEntry:
            let built = try await makeDemoBeanProposal()
            beanProposal = built.proposal
            beanToken = built.draftToken
            answer = "已为你整理好豆仓批次草稿（默认绑定工厂曲线 factory-v3-001）。请点击卡片打开豆仓编辑器核对参数后手动保存。"

        case .curveSequence:
            let built = try await makeDemoSequenceProposal()
            sequenceProposal = built.proposal
            sequenceToken = built.draftToken
            answer = "已基于变温四六法预设生成手冲编排草稿（96°C → 90°C，总注水 225 mL）。请点击卡片进入编排编辑器检查后保存。"

        case .brewReview:
            let built = try await makeDemoBrewReviewProposal(shotId: contextShotId)
            reviewProposal = built.proposal
            reviewToken = built.draftToken
            answer = "已针对出杯记录生成复盘笔记草稿（含研磨度、风味评价与下杯调整建议）。请点击卡片在复盘草稿页确认保存。"

        case nil:
            let searchNote = profile.capabilities.supportsWebSearch
                ? "当前支持 16 项工具（含联网搜索）与云端/离线双轨文档提取。"
                : "当前支持 15 项本地只读与草稿工具，文档采用本机免费离线提取。"
            answer = "【离线演示 · \(profile.name)】已收到你的问题。\(searchNote)所有修改建议均通过原生编辑器由你确认后才会保存。"
        }

        onEvent(.textDelta(answer))
        let usage = AiTokenUsage(
            inputTokens: max(120, prompt.utf8.count),
            outputTokens: max(64, answer.utf8.count / 2),
            reasoningTokens: reasoningText.map { max(32, $0.utf8.count / 2) } ?? 0
        )
        onEvent(.usage(usage))

        return AiMockDemoTurnResult(
            profile: profile,
            availableToolNames: tools,
            reasoningText: reasoningText,
            answerMarkdown: answer,
            curveProposal: curveProposal,
            curveDraftToken: curveToken,
            beanProposal: beanProposal,
            beanDraftToken: beanToken,
            sequenceProposal: sequenceProposal,
            sequenceDraftToken: sequenceToken,
            reviewProposal: reviewProposal,
            reviewDraftToken: reviewToken,
            usage: usage
        )
    }

    // MARK: - Synthetic 3-Line Shot Review Persisted to `mock-sandbox/`

    /// Generates a synthetic 3-line shot review from measured Mock `ShotPoint`s, validates it
    /// strictly through `ShotReviewWire.parseThreeSlotJSON`, and persists it into
    /// `mock-sandbox/files/ai_automatic_shot_review_attempts_v1.json` passing
    /// `PassthroughDocumentValidator.validateShotReviewAttempts`.
    @discardableResult
    public func generateSyntheticShotReview(
        shotId: String,
        points: [ShotPoint],
        retainedShotIds: Set<String>? = nil,
        localeIsZh: Bool = true
    ) async throws -> ShotReviewResult {
        guard ExtractionSamplesProjection.isValidShotId(shotId), !points.isEmpty else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let thinned = ShotReviewWire.thinPoints(points)
        let peakPressureTenths = thinned.map(\.pressureTenthsBar).max() ?? 0
        let avgTempHundredths = thinned.map(\.displayTemperatureHundredthsC).reduce(0, +) / max(1, thinned.count)
        let durationSec = max(1, Int((thinned.last?.elapsedMs ?? 0) / 1_000))

        let peakBarText = String(format: "%.1f", Double(peakPressureTenths) / 10.0)
        let avgTempText = String(format: "%.1f", Double(avgTempHundredths) / 100.0)

        let rawJSON: String
        if localeIsZh {
            rawJSON = """
            {"good":"亮点：峰值压力 \(peakBarText) bar 平稳建压，均温 \(avgTempText)°C 稳定。","deviation":"偏差：整体耗时约 \(durationSec) 秒，尾段流速略有波动。","nextCup":"下一杯：保持当前水温，微调研磨半格观察中后段流速。"}
            """
        } else {
            rawJSON = """
            {"good":"Peak pressure built cleanly to \(peakBarText) bar with stable \(avgTempText)°C mean temp.","deviation":"Total duration reached \(durationSec)s with slight late-stage flow drift.","nextCup":"Keep brew temperature steady and nudge grind half a step finer to tighten tail flow."}
            """
        }
        guard let parsed = ShotReviewWire.parseThreeSlotJSON(rawJSON) else {
            throw AiFailure(kind: .protocol)
        }

        var retained = retainedShotIds ?? []
        retained.insert(shotId)
        await stores.shotReviewAttempts.publishRetained(retained)

        guard await stores.shotReviewAttempts.reserve(shotId: shotId) else {
            if let existing = await stores.shotReviewAttempts.read(shotId: shotId) {
                return existing
            }
            throw AiFailure(kind: .storage)
        }

        let finalResult = ShotReviewResult(status: .ready, text: parsed.joinedText)
        try await stores.shotReviewAttempts.finish(shotId: shotId, result: finalResult)
        return finalResult
    }

    private func inferProposalDomain(from prompt: String) -> AiMockDemoProposalDomain? {
        let lower = prompt.lowercased()
        if lower.contains("曲线") || lower.contains("curve") {
            return .customCurve
        }
        if lower.contains("豆") || lower.contains("bean") {
            return .beanEntry
        }
        if lower.contains("编排") || lower.contains("手冲") || lower.contains("sequence") {
            return .curveSequence
        }
        if lower.contains("复盘") || lower.contains("笔记") || lower.contains("review") {
            return .brewReview
        }
        return nil
    }
}
