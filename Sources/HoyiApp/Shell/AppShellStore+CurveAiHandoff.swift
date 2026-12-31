import Foundation
import HoyiAI
import HoyiData
import HoyiProtocol

// MARK: - AppShellStore Curve Editor <-> HOYI.AI Three-Way Handoff

extension AppShellStore {
    /// True when HOYI.AI is ready to accept prompts (always true in Mock offline demo,
    /// or in Live mode whenever the active provider has an API key or allows empty keys).
    var isAiReadyForCurveHandoff: Bool {
        guard let coordinator = aiCoordinator else { return false }
        return coordinator.activeProfileHasApiKeyOrAllowedEmpty
    }

    /// Resolves the current default or single-shot-override coffee bean into a sanitized
    /// `CurveAiBeanContext` for bean-aware curve recommendation and draft review prompts.
    var activeCurveAiBeanContext: CurveAiBeanContext? {
        guard let beanId = ghostDefaultBeanId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !beanId.isEmpty else {
            return nil
        }
        let matchingBalances = beanBalances.filter { $0.batch.bean.id == beanId }
        let preferredBatch: BatchBalance? = {
            if let preferredId = defaultBeanConfig?.preferredBatchId,
               let exact = matchingBalances.first(where: { $0.batch.id == preferredId }) {
                return exact
            }
            return matchingBalances.first(where: { $0.balanceMg > 0 }) ?? matchingBalances.first
        }()

        let meta = beanMetadataSnapshot.beans[beanId]
        let resolvedName: String = {
            let metaName = meta?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !metaName.isEmpty { return metaName }
            if let batchName = preferredBatch?.batch.bean.name.trimmingCharacters(in: .whitespacesAndNewlines),
               !batchName.isEmpty {
                return batchName
            }
            return currentDefaultDoseBeanName ?? ""
        }()
        guard !resolvedName.isEmpty else { return nil }

        let originParts = [meta?.country, meta?.region]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let originText = originParts.isEmpty ? nil : originParts.joined(separator: " ")

        let daysSinceRoast: Int? = {
            guard let roastedEpochDay = preferredBatch?.batch.roastedOnEpochDay else { return nil }
            let todayEpochDay = Int64(floor(Date().timeIntervalSince1970 / 86_400.0))
            let delta = Int(todayEpochDay - roastedEpochDay)
            return delta >= 0 ? delta : nil
        }()

        return CurveAiBeanContext(
            beanName: resolvedName,
            roaster: meta?.roaster,
            roastLevel: meta?.roastLevel,
            origin: originText,
            process: meta?.process,
            variety: meta?.variety,
            flavorNotes: meta?.flavorNotes,
            doseGrams: currentDefaultDoseGrams,
            daysSinceRoast: daysSinceRoast
        )
    }

    /// Handoff (a): Request HOYI.AI to recommend an extraction strategy and draft a new custom curve
    /// based on the active default bean. Strictly read-only/draft-only (`awaiting_editor`).
    /// Returns `true` if the nested AI handoff sheet was already dismissed via `aiCoordinator`.
    @discardableResult
    func handoffBeanCurveRecommendationToAi(
        currentCurveName: String?,
        fromPresentedEditor: Bool = true
    ) -> Bool {
        let prompt = CurveAiHandoffPromptBuilder.buildBeanRecommendationPrompt(
            bean: activeCurveAiBeanContext,
            currentCurveName: currentCurveName,
            localeIsZh: language == .chinese
        )
        return routeCurveAiHandoff(
            initialSection: .chat,
            prompt: prompt,
            fromPresentedEditor: fromPresentedEditor
        )
    }

    /// Handoff (c): Send the currently edited curve draft and optional default bean background to
    /// HOYI.AI for optimization advice and a refined draft proposal for side-by-side manual Save.
    /// Returns `true` if the nested AI handoff sheet was already dismissed via `aiCoordinator`.
    @discardableResult
    func handoffCurveDraftReviewToAi(
        document: CustomCurveDocument,
        semantic: CurveSemanticExtraction? = nil,
        fromPresentedEditor: Bool = true
    ) -> Bool {
        let prompt = CurveAiHandoffPromptBuilder.buildDraftReviewPrompt(
            document: document,
            semantic: semantic,
            bean: activeCurveAiBeanContext,
            localeIsZh: language == .chinese
        )
        return routeCurveAiHandoff(
            initialSection: .chat,
            prompt: prompt,
            fromPresentedEditor: fromPresentedEditor
        )
    }

    /// Opens HOYI.AI provider settings gracefully when no API key is configured yet.
    /// Returns `true` if the nested AI handoff sheet was already dismissed via `aiCoordinator`.
    @discardableResult
    func handoffOpenAiProviderSettingsFromCurveEditor(fromPresentedEditor: Bool = true) -> Bool {
        routeCurveAiHandoff(
            initialSection: .providerManager,
            prompt: nil,
            fromPresentedEditor: fromPresentedEditor
        )
    }

    /// Flushes a queued AI workbench sheet request immediately after the curve editor Sheet finishes dismissing.
    func consumePendingCurveAiHandoffIfNeeded() {
        guard let request = pendingCurveAiHandoffRequest else { return }
        pendingCurveAiHandoffRequest = nil
        aiCoordinator?.setContextShotScope(nil)
        activeAiWorkbenchRequest = request
    }

    private func routeCurveAiHandoff(
        initialSection: AiWorkbenchSheetRequest.InitialSection,
        prompt: String?,
        fromPresentedEditor: Bool
    ) -> Bool {
        // Case 1: HOYI.AI workbench is already presented underneath (e.g., opened from AiCurveProposalCardView).
        if activeAiWorkbenchRequest != nil, let coordinator = aiCoordinator {
            let hadEditorSheet = (coordinator.activeEditorHandoff != nil)
            coordinator.setContextShotScope(nil)
            if initialSection == .providerManager {
                coordinator.pendingProviderManagerPresentation = hadEditorSheet
                    ? .afterEditorHandoffDismiss
                    : .immediate
            } else if let prompt, !prompt.isEmpty {
                coordinator.pendingComposerPrompt = prompt
            }
            coordinator.dismissEditorHandoff()
            return hadEditorSheet
        }

        // Case 2: Curve editor was presented directly from Curves library or Open MCP inbox.
        let staged = AiWorkbenchSheetRequest(
            contextShotId: nil,
            completionShotId: nil,
            initialSection: initialSection,
            initialPrompt: prompt
        )
        pendingCurveAiHandoffRequest = staged

        if !fromPresentedEditor {
            consumePendingCurveAiHandoffIfNeeded()
            return false
        }

        // Fallback trigger in case a sheet host did not hook `onDismiss`.
        let stagedId = staged.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, self.pendingCurveAiHandoffRequest?.id == stagedId else { return }
            self.consumePendingCurveAiHandoffIfNeeded()
        }
        return false
    }
}
