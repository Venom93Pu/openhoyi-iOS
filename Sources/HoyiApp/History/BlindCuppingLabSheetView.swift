import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// 4-step anti-spoiler Blind A/B/C Cupping Lab sheet (`setup` -> `brewing` -> `tasting` -> `revealed`)
/// plus an inline saved archive drawer.
///
/// Architectural & safety invariants:
/// - Root wrapped in `NavigationStack` with `.interactiveDismissDisabled(true)` and iOS 18+
///   `.presentationSizing(.page)` so `956×440pt` landscape overscroll never accidentally dismisses.
/// - Strict anti-spoiler separation at the type level: Step 2 (`BlindBrewingStepView`) and Step 3
///   (`BlindTastingStepView`) consume ONLY `[MaskedBlindCupView]` projected by
///   `BlindCuppingPresentationModel.visibleCups(for:)` and never receive raw `BlindCupEntry`
///   values (`actualVariableLabel`, `actualCurveId`, `actualTemperatureC`).
/// - Zero `LazyVGrid` for small control groups (all chips, ratings, flavor tags use non-lazy
///   `VStack`/`HStack`), every interactive control enforces `>= 48×48pt`, and every static
///   sub-section boundary is wrapped in `.hoyiTypeBoundary()` for shallow Release `arm64` stacks.
struct BlindCuppingLabSheetView: View {
    @Bindable var store: AppShellStore
    let photoWallpaper: Bool
    let onDismiss: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // Active workflow state
    @State private var session: BlindCuppingSession? = nil
    @State private var draft = BlindSetupDraft()
    @State private var didSeedInitialDraft: Bool = false
    @State private var showingSavedDrawer: Bool = false

    // Live brew observation state (Step 2)
    @State private var brewingCupId: String? = nil
    @State private var trackedLiveShotId: String? = nil
    @State private var priorHistoryIds: Set<String> = []
    @State private var liveBrewNotice: String? = nil
    @State private var expandedHistoryPickerCupId: String? = nil

    // Step 4 reveal hydration & writeback state
    @State private var isHydratingSnapshots: Bool = false
    @State private var writeArchive: Bool = true
    @State private var writeBeanNotes: Bool = true
    @State private var writeJournalNotes: Bool = true
    @State private var isSavingReveal: Bool = false
    @State private var saveFeedbackMessage: String? = nil
    @State private var saveFeedbackIsError: Bool = false

    // Haptics
    @State private var selectionHapticTrigger: Int = 0
    @State private var successHapticTrigger: Int = 0
    @State private var warningHapticTrigger: Int = 0

    private var localeIsZh: Bool {
        strings.language == .chinese
    }

    private var currentPhase: BlindSessionPhase {
        session?.phase ?? .setup
    }

    private var currentSourceMode: BlindSessionSourceMode {
        session?.sourceMode ?? draft.sourceMode
    }

    private var maskedCups: [MaskedBlindCupView] {
        guard let session else { return [] }
        return BlindCuppingPresentationModel.visibleCups(for: session)
    }

    private var availableBeans: [BlindBeanOption] {
        Self.collectBeanOptions(store: store)
    }

    private var availableCurves: [BlindCurveOption] {
        Self.collectCurveOptions(store: store, localeIsZh: localeIsZh)
    }

    private var eligibleHistoryEntries: [ShotHistoryEntry] {
        Self.collectEligibleHistoryEntries(store: store)
    }

    private var historyNeutralLookup: [String: BlindHistoryCandidateSummary] {
        var map: [String: BlindHistoryCandidateSummary] = [:]
        for entry in store.historyEntries where entry.status != .notStarted {
            map[entry.id] = BlindHistoryCandidateSummary(entry: entry)
        }
        return map
    }

    private var linkedCupCount: Int {
        maskedCups.filter(\.hasLinkedShot).count
    }

    private var canProceedToTasting: Bool {
        guard let session, session.phase == .brewing else { return false }
        let minimumNeeded = min(2, max(1, session.cups.count))
        return linkedCupCount >= minimumNeeded && !store.isShotActiveOrUnsettled && brewingCupId == nil
    }

    private var canStartSetupSession: Bool {
        draft.cupCount >= 2 && draft.cupCount <= 3
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                // Use `verticalSizeClass` instead of `proxy.size.height` so iPadOS software
                // keyboard appearance never flips `isWideLayout` / `isCompactHeight` and tears
                // down focused `TextField`s, while iPhone landscape (`956×440pt`) stays single-column.
                let isCompactHeight = verticalSizeClass == .compact
                let isWideLayout = proxy.size.width >= 760 && verticalSizeClass != .compact

                VStack(spacing: 0) {
                    if !showingSavedDrawer {
                        BlindProgressStripView(
                            currentPhase: currentPhase,
                            sourceMode: currentSourceMode,
                            compactHeight: isCompactHeight,
                            photoWallpaper: photoWallpaper,
                            onSelectPhase: handleStepStripTap(_:)
                        )
                        .hoyiTypeBoundary()
                    }

                    activeBodyContent(
                        isCompactHeight: isCompactHeight,
                        isWideLayout: isWideLayout
                    )
                    .hoyiTypeBoundary()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .hoyiTypeBoundary()
            .background(theme.page)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomActionBar
                    .hoyiTypeBoundary()
            }
            .hoyiHaptic(.selection, trigger: selectionHapticTrigger)
            .hoyiHaptic(.success, trigger: successHapticTrigger)
            .hoyiHaptic(.warning, trigger: warningHapticTrigger)
            .navigationTitle(showingSavedDrawer
                ? strings.bi("历史盲测实验", "Saved Blind Tests")
                : strings.bi("盲测实验台", "Blind Cupping Lab"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onDismiss()
                    } label: {
                        Text(strings.bi("关闭", "Close"))
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                            .hoyiTouchTarget()
                    }
                    .accessibilityIdentifier("blind_lab_close_button")
                }

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        selectionHapticTrigger &+= 1
                        showingSavedDrawer.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: showingSavedDrawer ? "flask.fill" : "clock.arrow.circlepath")
                                .font(.system(size: 14, weight: .semibold))
                            Text(showingSavedDrawer
                                ? strings.bi("返回实验", "Back")
                                : savedToolbarLabel)
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        }
                        .hoyiTouchTarget()
                    }
                    .accessibilityIdentifier("blind_lab_saved_toggle_button")
                }
            }
            .onAppear {
                bootstrapInitialState()
                Task { await store.loadBlindCuppingSessions() }
            }
            .onChange(of: store.activeShotId) { oldId, newId in
                handleActiveShotIdChanged(oldId: oldId, newId: newId)
            }
            .onChange(of: store.isShotActiveOrUnsettled) { _, isActive in
                if !isActive, brewingCupId != nil {
                    finalizeTrackedLiveBrewIfNeeded(fallbackShotId: trackedLiveShotId)
                }
            }
            .onChange(of: store.historyEntries.first?.id) { _, _ in
                if brewingCupId != nil && !store.isShotActiveOrUnsettled {
                    finalizeTrackedLiveBrewIfNeeded(fallbackShotId: trackedLiveShotId)
                }
            }
            .onChange(of: store.historyEntries.first?.status) { _, _ in
                if brewingCupId != nil && !store.isShotActiveOrUnsettled {
                    finalizeTrackedLiveBrewIfNeeded(fallbackShotId: trackedLiveShotId)
                }
            }
            .onChange(of: strings.language) { _, _ in
                draft.refreshLocalizedDefaultsIfUntouched(localeIsZh: strings.language == .chinese)
            }
        }
        .interactiveDismissDisabled(true)
        .blindLabPagePresentationSizing()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("blind_cupping_lab_sheet_root")
    }

    private var savedToolbarLabel: String {
        let count = store.blindCuppingSessions.count
        if count > 0 {
            return strings.bi("历史实验 (\(count))", "Saved (\(count))")
        }
        return strings.bi("历史实验", "Saved")
    }

    // MARK: - Main Content Router

    @ViewBuilder
    private func activeBodyContent(
        isCompactHeight: Bool,
        isWideLayout: Bool
    ) -> some View {
        if showingSavedDrawer {
            BlindSavedArchivesView(
                sessions: store.blindCuppingSessions,
                activeSessionId: session?.id,
                photoWallpaper: photoWallpaper,
                isCompactHeight: isCompactHeight,
                onOpenSession: openArchivedSession(_:),
                onDeleteSession: { id in
                    Task { await store.deleteBlindCuppingSession(id: id) }
                },
                onStartNewSession: startFreshSetupSession
            )
            .hoyiTypeBoundary()
        } else {
            switch currentPhase {
            case .setup:
                BlindSetupStepView(
                    draft: $draft,
                    availableBeans: availableBeans,
                    availableCurves: availableCurves,
                    photoWallpaper: photoWallpaper,
                    isCompactHeight: isCompactHeight,
                    isWideLayout: isWideLayout,
                    onSelectionFeedback: { selectionHapticTrigger &+= 1 }
                )
                .hoyiTypeBoundary()

            case .brewing:
                if let activeSession = session {
                    let candidates = eligibleHistoryEntries.map(BlindHistoryCandidateSummary.init(entry:))
                    BlindBrewingStepView(
                        sourceMode: activeSession.sourceMode,
                        controlVariable: activeSession.controlVariable,
                        maskedCups: maskedCups,
                        historySummaryById: historyNeutralLookup,
                        eligibleCandidates: candidates,
                        brewingCupId: brewingCupId,
                        isMachineShotRunning: store.isShotActiveOrUnsettled,
                        liveElapsedMs: store.activeShotElapsedMs,
                        isMachineReadyForLiveBrew: store.coffeeState == .ready && store.startBlockReason == nil,
                        liveBrewNotice: liveBrewNotice,
                        expandedPickerCupId: $expandedHistoryPickerCupId,
                        photoWallpaper: photoWallpaper,
                        isCompactHeight: isCompactHeight,
                        onStartLiveBrewCup: { cupId in
                            Task { await launchLiveBrew(forCupId: cupId) }
                        },
                        onStopLiveBrew: {
                            Task { await store.stopExtraction(reason: strings("extraction_stop_manual")) }
                        },
                        onSwitchToHistoryPick: {
                            switchActiveSessionMode(to: .historyPick)
                        },
                        onSwitchToLiveBrew: {
                            switchActiveSessionMode(to: .liveBrew)
                        },
                        onLinkLatestShot: linkLatestCompletedShotToNextCup,
                        onQuickBlindAssignHistory: quickBlindAssignHistoryShots,
                        onAssignHistoryShot: assignHistoryShot(shotId:toCupId:),
                        onSelectionFeedback: { selectionHapticTrigger &+= 1 }
                    )
                    .hoyiTypeBoundary()
                }

            case .tasting:
                if let activeSession = session {
                    BlindTastingStepView(
                        controlVariable: activeSession.controlVariable,
                        maskedCups: maskedCups,
                        photoWallpaper: photoWallpaper,
                        isCompactHeight: isCompactHeight,
                        onTogglePreferred: togglePreferredCup(blindCode:),
                        onSelectRating: updateCupRating(cupId:rating:),
                        onToggleFlavorTag: toggleCupFlavorTag(cupId:tag:),
                        onUpdateTastingNote: updateCupTastingNote(cupId:note:)
                    )
                    .hoyiTypeBoundary()
                }

            case .revealed:
                if let activeSession = session {
                    BlindRevealedStepView(
                        session: activeSession,
                        revealedCups: maskedCups,
                        resolvedCurveName: { curveId in
                            store.resolveCurveDisplayName(for: curveId)
                        },
                        isHydratingSnapshots: isHydratingSnapshots,
                        conclusionSummary: Binding(
                            get: { session?.conclusionSummary ?? "" },
                            set: { newValue in
                                mutateActiveSession { $0.conclusionSummary = newValue }
                            }
                        ),
                        writeArchive: $writeArchive,
                        writeBeanNotes: $writeBeanNotes,
                        writeJournalNotes: $writeJournalNotes,
                        isSavingReveal: isSavingReveal,
                        saveFeedbackMessage: saveFeedbackMessage,
                        saveFeedbackIsError: saveFeedbackIsError,
                        photoWallpaper: photoWallpaper,
                        isCompactHeight: isCompactHeight,
                        onSaveReveal: {
                            Task { await commitRevealWritebacks() }
                        },
                        onOpenAiReview: openAiReviewForRevealedSession,
                        onStartNewSession: startFreshSetupSession,
                        onSelectionFeedback: { selectionHapticTrigger &+= 1 }
                    )
                    .hoyiTypeBoundary()
                }
            }
        }
    }

    // MARK: - Sticky Bottom Action Bar

    @ViewBuilder
    private var bottomActionBar: some View {
        if !showingSavedDrawer {
            switch currentPhase {
            case .setup:
                bottomBarContainer {
                    Button {
                        startBlindSessionFromDraft()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "eye.slash.fill")
                                .font(.system(size: 16, weight: .semibold))
                            Text(strings.bi("开始盲测 · 锁定并隐藏变量", "Start Blind Test · Lock & Hide Variables"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                    .disabled(!canStartSetupSession)
                    .accessibilityIdentifier("blind_start_session_button")
                }

            case .brewing:
                bottomBarContainer {
                    VStack(spacing: 6) {
                        HStack {
                            Text(strings.bi(
                                "已关联 \(linkedCupCount) / \(maskedCups.count) 杯",
                                "\(linkedCupCount) of \(maskedCups.count) cups ready"
                            ))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            Spacer(minLength: 8)
                            if !canProceedToTasting {
                                Text(strings.bi("至少完成 2 杯即可进入盲评", "Link at least 2 cups to taste"))
                                    .hoyiTypography(.caption, singleLine: true)
                                    .foregroundStyle(theme.muted)
                                    .lineLimit(1)
                            }
                        }

                        Button {
                            advanceToTastingPhase()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "cup.and.saucer.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                Text(strings.bi("进入盲评打分", "Proceed to Blind Tasting"))
                                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                        }
                        .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                        .disabled(!canProceedToTasting)
                        .accessibilityIdentifier("blind_proceed_tasting_button")
                    }
                }

            case .tasting:
                bottomBarContainer {
                    Button {
                        revealBlindSession()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "eye.fill")
                                .font(.system(size: 16, weight: .semibold))
                            Text(strings.bi("完成盲评 · 揭晓真相", "Finish Tasting · Reveal Truth"))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                    .accessibilityIdentifier("blind_reveal_button")
                }

            case .revealed:
                EmptyView()
            }
        }
    }

    private func bottomBarContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HoyiHairlineDivider()
            content()
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, 8)
                .padding(.bottom, 10)
                .hoyiReadableContentWidth(enabled: true)
        }
        .hoyiChromeMaterial(photoWallpaper: photoWallpaper, edges: .bottom)
    }

    // MARK: - Lifecycle & Session Transitions

    private func bootstrapInitialState() {
        if !didSeedInitialDraft {
            didSeedInitialDraft = true
            draft.seedDefaults(
                localeIsZh: localeIsZh,
                beans: availableBeans,
                defaultBeanId: store.defaultBeanConfig?.beanId,
                curves: availableCurves,
                activeCurveId: store.activeCurveId
            )
        }

        if session == nil, let active = store.activeBlindCuppingSession {
            session = active
            syncWritebackToggles(for: active)
        }
    }

    private func handleStepStripTap(_ tapped: BlindSessionPhase) {
        guard let active = session else { return }
        // Never allow jumping forward to `.revealed` without tapping the explicit Reveal CTA,
        // and never jump back to `.setup` while mid-experiment (prevents spoiling hidden values).
        if active.phase == .tasting && tapped == .brewing {
            selectionHapticTrigger &+= 1
            mutateActiveSession { $0.phase = .brewing }
        }
    }

    private func startFreshSetupSession() {
        selectionHapticTrigger &+= 1
        brewingCupId = nil
        trackedLiveShotId = nil
        liveBrewNotice = nil
        expandedHistoryPickerCupId = nil
        saveFeedbackMessage = nil
        saveFeedbackIsError = false
        session = nil
        store.activeBlindCuppingSession = nil
        showingSavedDrawer = false
        draft = BlindSetupDraft()
        draft.seedDefaults(
            localeIsZh: localeIsZh,
            beans: availableBeans,
            defaultBeanId: store.defaultBeanConfig?.beanId,
            curves: availableCurves,
            activeCurveId: store.activeCurveId
        )
    }

    private func openArchivedSession(_ archived: BlindCuppingSession) {
        selectionHapticTrigger &+= 1
        brewingCupId = nil
        trackedLiveShotId = nil
        liveBrewNotice = nil
        expandedHistoryPickerCupId = nil
        saveFeedbackMessage = nil
        saveFeedbackIsError = false
        session = archived
        store.activeBlindCuppingSession = archived
        syncWritebackToggles(for: archived)
        showingSavedDrawer = false
        if archived.phase == .revealed {
            Task { await hydrateMissingSnapshotsIfNeeded(sessionId: archived.id) }
        }
    }

    private func startBlindSessionFromDraft() {
        guard canStartSetupSession else { return }
        selectionHapticTrigger &+= 1

        let codes = BlindCuppingPresentationModel.makeCupCodes(
            count: draft.cupCount,
            shuffled: draft.shuffleOrder
        )
        let curves = availableCurves
        let selectedBean = draft.selectedBeanId.flatMap { id in
            availableBeans.first(where: { $0.id == id })
        }

        var cups: [BlindCupEntry] = []
        cups.reserveCapacity(codes.count)

        for idx in 0..<codes.count {
            let code = codes[idx]
            switch draft.controlVariable {
            case .grind:
                let raw = draft.grindLabels[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                let label = raw.isEmpty ? BlindSetupDraft.defaultGrindLabel(index: idx, localeIsZh: localeIsZh) : raw
                cups.append(BlindCupEntry(blindCode: code, actualVariableLabel: label))

            case .temperature:
                let temp = min(max(draft.temperaturesC[idx], 75), 105)
                cups.append(
                    BlindCupEntry(
                        blindCode: code,
                        actualVariableLabel: "\(temp)°C",
                        actualTemperatureC: temp
                    )
                )

            case .curve:
                let chosenId = draft.curveIds[idx]
                let matched = curves.first(where: { $0.id == chosenId })
                    ?? curves.indices.contains(idx).ifTrue(curves[idx])
                    ?? curves.first
                let curveId = matched?.id ?? chosenId
                let curveName = matched?.name
                    ?? store.resolveCurveDisplayName(for: curveId)
                    ?? (localeIsZh ? "配方 \(idx + 1)" : "Recipe \(idx + 1)")
                cups.append(
                    BlindCupEntry(
                        blindCode: code,
                        actualVariableLabel: curveName,
                        actualCurveId: curveId.isEmpty ? nil : curveId
                    )
                )

            case .ratio:
                let raw = draft.ratioLabels[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                let label = raw.isEmpty ? BlindSetupDraft.defaultRatioLabel(index: idx, localeIsZh: localeIsZh) : raw
                cups.append(BlindCupEntry(blindCode: code, actualVariableLabel: label))
            }
        }

        let newSession = BlindCuppingSession(
            createdAtMs: store.wallNowMsInternal(),
            sourceMode: draft.sourceMode,
            phase: .brewing,
            controlVariable: draft.controlVariable,
            beanId: selectedBean?.id,
            beanName: selectedBean?.name,
            baselineSummary: draft.baselineSummary.trimmingCharacters(in: .whitespacesAndNewlines),
            shuffled: draft.shuffleOrder,
            cups: cups
        )

        liveBrewNotice = nil
        expandedHistoryPickerCupId = nil
        saveFeedbackMessage = nil
        saveFeedbackIsError = false
        session = newSession
        store.activeBlindCuppingSession = newSession
    }

    private func switchActiveSessionMode(to mode: BlindSessionSourceMode) {
        selectionHapticTrigger &+= 1
        liveBrewNotice = nil
        expandedHistoryPickerCupId = nil
        mutateActiveSession { $0.sourceMode = mode }
    }

    private func advanceToTastingPhase() {
        guard canProceedToTasting else { return }
        selectionHapticTrigger &+= 1
        expandedHistoryPickerCupId = nil
        mutateActiveSession { $0.phase = .tasting }
    }

    private func revealBlindSession() {
        guard var current = session else { return }
        successHapticTrigger &+= 1
        current.phase = .revealed
        if current.revealedAtMs == nil || (current.revealedAtMs ?? 0) <= 0 {
            current.revealedAtMs = store.wallNowMsInternal()
        }
        saveFeedbackMessage = nil
        saveFeedbackIsError = false
        session = current
        store.activeBlindCuppingSession = current
        syncWritebackToggles(for: current)

        let sessionId = current.id
        Task {
            await hydrateMissingSnapshotsIfNeeded(sessionId: sessionId)
        }
    }

    private func syncWritebackToggles(for target: BlindCuppingSession) {
        writeArchive = true
        writeBeanNotes = (target.beanId != nil)
        writeJournalNotes = target.cups.contains(where: { $0.shotId != nil })
    }

    // MARK: - Live Brew & History Pick Actions (Anti-Spoiler Safe)

    private func launchLiveBrew(forCupId cupId: String) async {
        guard let activeSession = session,
              let cup = activeSession.cups.first(where: { $0.id == cupId }) else {
            return
        }

        selectionHapticTrigger &+= 1
        liveBrewNotice = nil
        priorHistoryIds = Set(store.historyEntries.map(\.id))
        brewingCupId = cup.id
        trackedLiveShotId = nil

        let started = await store.launchBlindCupBrew(for: cup, in: activeSession)
        if !started {
            brewingCupId = nil
            warningHapticTrigger &+= 1
            liveBrewNotice = sanitizedNonSpoilingErrorMessage(
                rawBanner: store.statusBannerMessage,
                session: activeSession
            )
            return
        }

        if let currentShotId = store.activeShotId {
            trackedLiveShotId = currentShotId
        }
        if !store.isShotActiveOrUnsettled {
            finalizeTrackedLiveBrewIfNeeded(fallbackShotId: trackedLiveShotId)
        }
    }

    private func handleActiveShotIdChanged(oldId: String?, newId: String?) {
        guard brewingCupId != nil else { return }
        if let newId, !newId.isEmpty {
            trackedLiveShotId = newId
        } else if let oldId, !oldId.isEmpty {
            finalizeTrackedLiveBrewIfNeeded(fallbackShotId: oldId)
        }
    }

    private func finalizeTrackedLiveBrewIfNeeded(fallbackShotId: String?) {
        guard let targetCupId = brewingCupId else { return }

        let candidateId: String? = {
            if let direct = fallbackShotId ?? trackedLiveShotId, !direct.isEmpty {
                return direct
            }
            return store.historyEntries.first(where: {
                !priorHistoryIds.contains($0.id) && $0.status != .notStarted
            })?.id
        }()

        guard let resolvedShotId = candidateId else {
            if !store.isShotActiveOrUnsettled {
                brewingCupId = nil
                trackedLiveShotId = nil
            }
            return
        }

        if let entry = store.historyEntries.first(where: { $0.id == resolvedShotId }) {
            if entry.status.isUnsettled {
                return
            }
            if entry.status == .notStarted {
                brewingCupId = nil
                trackedLiveShotId = nil
                liveBrewNotice = strings.bi(
                    "本杯萃取未启动完成，可重新点击开始萃取。",
                    "This cup did not complete starting. You can tap brew again."
                )
                return
            }
        }

        brewingCupId = nil
        trackedLiveShotId = nil
        successHapticTrigger &+= 1

        mutateActiveSession { s in
            guard let idx = s.cups.firstIndex(where: { $0.id == targetCupId }) else { return }
            s.cups[idx].shotId = resolvedShotId
            s.cups[idx].snapshot = nil
        }

        let currentSessionId = session?.id
        Task {
            let snapshot = await store.buildBlindCupShotSnapshot(shotId: resolvedShotId)
            guard let snapshot, session?.id == currentSessionId else { return }
            mutateActiveSession { s in
                guard let idx = s.cups.firstIndex(where: { $0.id == targetCupId }),
                      s.cups[idx].shotId == resolvedShotId else { return }
                s.cups[idx].snapshot = snapshot
            }
        }
    }

    private func linkLatestCompletedShotToNextCup() {
        guard let current = session else { return }
        let alreadyLinked = Set(current.cups.compactMap(\.shotId))
        guard let nextEntry = eligibleHistoryEntries.first(where: { !alreadyLinked.contains($0.id) }) else {
            warningHapticTrigger &+= 1
            liveBrewNotice = strings.bi(
                "暂无可关联的已完成历史萃取，可先萃取或切换历史挑杯盲评。",
                "No unlinked completed shots available yet."
            )
            return
        }

        let orderedCups = BlindCuppingPresentationModel.visibleCups(for: current)
        guard let targetCup = orderedCups.first(where: { !$0.hasLinkedShot }) ?? orderedCups.first else {
            return
        }
        assignHistoryShot(shotId: nextEntry.id, toCupId: targetCup.id)
    }

    private func quickBlindAssignHistoryShots() {
        guard let current = session else { return }
        let orderedVisible = BlindCuppingPresentationModel.visibleCups(for: current)
        let pool = Array(eligibleHistoryEntries.prefix(orderedVisible.count))
        guard pool.count >= 2 else { return }

        selectionHapticTrigger &+= 1
        var selectedEntries = pool
        if current.shuffled {
            var rng = SystemRandomNumberGenerator()
            selectedEntries.shuffle(using: &rng)
        }

        let updates: [(cupId: String, entry: ShotHistoryEntry)] = zip(orderedVisible, selectedEntries).map {
            (cupId: $0.id, entry: $1)
        }

        mutateActiveSession { s in
            for pair in updates {
                guard let idx = s.cups.firstIndex(where: { $0.id == pair.cupId }) else { continue }
                s.cups[idx].shotId = pair.entry.id
                s.cups[idx].snapshot = nil
                if s.controlVariable == .curve {
                    s.cups[idx].actualCurveId = pair.entry.curveId
                    s.cups[idx].actualVariableLabel = store.resolveCurveDisplayName(for: pair.entry.curveId)
                        ?? pair.entry.curveId
                } else if s.cups[idx].actualCurveId == nil {
                    s.cups[idx].actualCurveId = pair.entry.curveId
                }
            }
        }
        expandedHistoryPickerCupId = nil

        let sessionId = current.id
        Task {
            await hydrateMissingSnapshotsIfNeeded(sessionId: sessionId)
        }
    }

    private func assignHistoryShot(shotId: String, toCupId cupId: String) {
        guard let current = session else { return }
        let entry = store.historyEntries.first(where: { $0.id == shotId })
        selectionHapticTrigger &+= 1

        mutateActiveSession { s in
            guard let idx = s.cups.firstIndex(where: { $0.id == cupId }) else { return }
            s.cups[idx].shotId = shotId
            s.cups[idx].snapshot = nil
            if let entry {
                if s.controlVariable == .curve {
                    s.cups[idx].actualCurveId = entry.curveId
                    s.cups[idx].actualVariableLabel = store.resolveCurveDisplayName(for: entry.curveId)
                        ?? entry.curveId
                } else if s.cups[idx].actualCurveId == nil {
                    s.cups[idx].actualCurveId = entry.curveId
                }
            }
        }
        expandedHistoryPickerCupId = nil

        let sessionId = current.id
        Task {
            let snapshot = await store.buildBlindCupShotSnapshot(shotId: shotId)
            guard let snapshot, session?.id == sessionId else { return }
            mutateActiveSession { s in
                guard let idx = s.cups.firstIndex(where: { $0.id == cupId }),
                      s.cups[idx].shotId == shotId else { return }
                s.cups[idx].snapshot = snapshot
            }
        }
    }

    // MARK: - Step 3 Tasting Mutations

    private func togglePreferredCup(blindCode: String) {
        selectionHapticTrigger &+= 1
        mutateActiveSession { s in
            if s.preferredCupCode == blindCode {
                s.preferredCupCode = nil
            } else {
                s.preferredCupCode = blindCode
            }
        }
    }

    private func updateCupRating(cupId: String, rating: Int) {
        selectionHapticTrigger &+= 1
        mutateActiveSession { s in
            guard let idx = s.cups.firstIndex(where: { $0.id == cupId }) else { return }
            if s.cups[idx].rating == rating {
                s.cups[idx].rating = nil
            } else {
                s.cups[idx].rating = rating
            }
        }
    }

    private func toggleCupFlavorTag(cupId: String, tag: String) {
        selectionHapticTrigger &+= 1
        let matchingVariants: Set<String> = {
            if let def = BlindFlavorTag.all.first(where: { $0.zh == tag || $0.en == tag }) {
                return [def.zh, def.en]
            }
            return [tag]
        }()
        mutateActiveSession { s in
            guard let idx = s.cups.firstIndex(where: { $0.id == cupId }) else { return }
            if s.cups[idx].flavorTags.contains(where: { matchingVariants.contains($0) }) {
                s.cups[idx].flavorTags.removeAll(where: { matchingVariants.contains($0) })
            } else {
                s.cups[idx].flavorTags.append(tag)
            }
        }
    }

    private func updateCupTastingNote(cupId: String, note: String) {
        mutateActiveSession(persistImmediately: false) { s in
            guard let idx = s.cups.firstIndex(where: { $0.id == cupId }) else { return }
            s.cups[idx].tastingNote = note
        }
    }

    // MARK: - Step 4 Snapshot Hydration, Writeback & AI Handoff

    private func hydrateMissingSnapshotsIfNeeded(sessionId: String) async {
        guard let snapshotSource = session, snapshotSource.id == sessionId else { return }
        let missingCups: [(id: String, shotId: String)] = snapshotSource.cups.compactMap { cup in
            guard cup.snapshot == nil,
                  let sid = cup.shotId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !sid.isEmpty else {
                return nil
            }
            return (id: cup.id, shotId: sid)
        }
        guard !missingCups.isEmpty else { return }

        isHydratingSnapshots = true
        defer { isHydratingSnapshots = false }

        var hydrated: [String: BlindCupShotSnapshot] = [:]
        for item in missingCups {
            if let snap = await store.buildBlindCupShotSnapshot(shotId: item.shotId) {
                hydrated[item.id] = snap
            }
        }

        guard !hydrated.isEmpty, session?.id == sessionId else { return }
        mutateActiveSession(persistImmediately: false) { s in
            for idx in s.cups.indices {
                if let snap = hydrated[s.cups[idx].id], s.cups[idx].snapshot == nil {
                    s.cups[idx].snapshot = snap
                }
            }
        }
    }

    private func commitRevealWritebacks() async {
        guard let current = session, current.phase == .revealed, !isSavingReveal else { return }
        isSavingReveal = true
        saveFeedbackMessage = nil
        saveFeedbackIsError = false
        defer { isSavingReveal = false }

        let shouldWriteBean = writeBeanNotes && current.beanId != nil
        let shouldWriteJournal = writeJournalNotes && current.cups.contains(where: { $0.shotId != nil })

        do {
            let committed = try await store.commitBlindCuppingReveal(
                current,
                writeArchive: writeArchive,
                writeBeanNotes: shouldWriteBean,
                writeJournalNotes: shouldWriteJournal
            )
            session = committed
            store.activeBlindCuppingSession = committed
            successHapticTrigger &+= 1

            var completedParts: [String] = []
            if writeArchive {
                completedParts.append(strings.bi("实验档案与快照", "archive & snapshots"))
            }
            if shouldWriteBean && committed.wroteBeanNotes {
                completedParts.append(strings.bi("豆单冲煮笔记", "bean brew notes"))
            }
            if shouldWriteJournal && committed.wroteJournalNotes {
                completedParts.append(strings.bi("各杯品鉴记录", "shot tasting notes"))
            }
            if completedParts.isEmpty {
                saveFeedbackMessage = strings.bi(
                    "已确认当前揭晓状态（未勾选额外写入项）。",
                    "Reveal confirmed (no additional writeback options selected)."
                )
            } else {
                let joined = completedParts.joined(separator: localeIsZh ? "、" : ", ")
                saveFeedbackMessage = strings.bi(
                    "已保存：\(joined)（重复保存自动去重，不覆盖原有笔记）。",
                    "Saved: \(joined) (idempotent — existing notes stay intact)."
                )
            }
        } catch {
            warningHapticTrigger &+= 1
            saveFeedbackIsError = true
            saveFeedbackMessage = strings.bi(
                "保存失败：\(error.localizedDescription)",
                "Save failed: \(error.localizedDescription)"
            )
        }
    }

    private func openAiReviewForRevealedSession() {
        guard let revealedSession = session, revealedSession.phase == .revealed else { return }
        selectionHapticTrigger &+= 1
        let targetStore = store
        onDismiss()
        Task { @MainActor in
            let delayNs: UInt64 = HoyiMotion.isDisabledForUITests ? 80_000_000 : 350_000_000
            try? await Task.sleep(nanoseconds: delayNs)
            targetStore.openAiBlindCuppingReview(for: revealedSession)
        }
    }

    // MARK: - Internal Helpers

    private func mutateActiveSession(
        persistImmediately: Bool = false,
        _ transform: (inout BlindCuppingSession) -> Void
    ) {
        guard var current = session else { return }
        transform(&current)
        session = current
        store.activeBlindCuppingSession = current
        if persistImmediately {
            let snapshotToSave = current
            Task { await store.saveBlindCuppingSession(snapshotToSave) }
        }
    }

    private func sanitizedNonSpoilingErrorMessage(
        rawBanner: String?,
        session: BlindCuppingSession
    ) -> String {
        let fallback = strings.bi(
            "咖啡机当前未就绪或存在拦截条件，可直接切换「历史挑杯盲评」或关联最近已完成萃取。",
            "Machine is unavailable or blocked right now. You can switch to Pick History Shots or link a recent completed shot."
        )
        guard let raw = rawBanner?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return fallback
        }
        // Defensive anti-spoiler filter: never echo a message that happens to contain any hidden label or curve name.
        for cup in session.cups {
            let label = cup.actualVariableLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty && raw.localizedCaseInsensitiveContains(label) {
                return fallback
            }
            if let curveId = cup.actualCurveId,
               let curveName = store.resolveCurveDisplayName(for: curveId)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !curveName.isEmpty,
               raw.localizedCaseInsensitiveContains(curveName) {
                return fallback
            }
        }
        return raw
    }

    private static func collectBeanOptions(store: AppShellStore) -> [BlindBeanOption] {
        var byId: [String: BlindBeanOption] = [:]
        for balance in store.beanBalances {
            let beanId = balance.batch.bean.id
            guard byId[beanId] == nil else { continue }
            let meta = store.beanMetadataSnapshot.beans[beanId]
            let customName = meta?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayName = customName.isEmpty ? balance.batch.bean.name : customName
            let roaster = meta?.roaster.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            byId[beanId] = BlindBeanOption(
                id: beanId,
                name: displayName,
                roaster: roaster,
                pinned: meta?.pinned == true
            )
        }
        for (beanId, meta) in store.beanMetadataSnapshot.beans where byId[beanId] == nil {
            let displayName = meta.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !displayName.isEmpty else { continue }
            byId[beanId] = BlindBeanOption(
                id: beanId,
                name: displayName,
                roaster: meta.roaster.trimmingCharacters(in: .whitespacesAndNewlines),
                pinned: meta.pinned
            )
        }
        return byId.values.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func collectCurveOptions(
        store: AppShellStore,
        localeIsZh: Bool
    ) -> [BlindCurveOption] {
        let singleItems = store.allCurveLibraryItems.filter { $0.sequenceDocument == nil }
        let sourceItems = singleItems.isEmpty ? store.allCurveLibraryItems : singleItems
        if !sourceItems.isEmpty {
            return sourceItems.map { item in
                let temp = item.factoryCurve?.temperatureC ?? item.customDocument?.temperatureC
                return BlindCurveOption(id: item.id, name: item.name, temperatureC: temp)
            }
        }
        if let factoryCurves = store.factoryCurveCatalog?.curves, !factoryCurves.isEmpty {
            return factoryCurves.map { curve in
                BlindCurveOption(id: curve.id, name: curve.name, temperatureC: curve.temperatureC)
            }
        }
        return [
            BlindCurveOption(id: "factory-v3-001", name: localeIsZh ? "标准意式 #1" : "Classic Espresso #1", temperatureC: 93),
            BlindCurveOption(id: "factory-v3-002", name: localeIsZh ? "平缓萃取 #2" : "Smooth Pull #2", temperatureC: 92),
            BlindCurveOption(id: "factory-v3-003", name: localeIsZh ? "分段变压 #3" : "Profiled Pull #3", temperatureC: 94),
        ]
    }

    private static func collectEligibleHistoryEntries(store: AppShellStore) -> [ShotHistoryEntry] {
        let visibleEnded = store.visibleHistoryEntries.filter { $0.status == .ended }
        if visibleEnded.count >= 2 {
            return visibleEnded.sorted(by: { $0.startedAtMs > $1.startedAtMs })
        }
        let visibleNonEmpty = store.visibleHistoryEntries.filter { $0.status != .notStarted && !$0.status.isUnsettled }
        if visibleNonEmpty.count >= 2 {
            return visibleNonEmpty.sorted(by: { $0.startedAtMs > $1.startedAtMs })
        }
        return store.historyEntries
            .filter { $0.status != .notStarted && !$0.status.isUnsettled }
            .sorted(by: { $0.startedAtMs > $1.startedAtMs })
    }
}

// MARK: - Top 4-Step Progress Strip

private struct BlindProgressStripView: View {
    let currentPhase: BlindSessionPhase
    let sourceMode: BlindSessionSourceMode
    let compactHeight: Bool
    let photoWallpaper: Bool
    let onSelectPhase: (BlindSessionPhase) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private static let orderedPhases: [BlindSessionPhase] = [.setup, .brewing, .tasting, .revealed]

    private var currentIndex: Int {
        Self.orderedPhases.firstIndex(of: currentPhase) ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Array(Self.orderedPhases.enumerated()), id: \.element) { idx, phase in
                    stepChip(index: idx, phase: phase)
                }
            }
            .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .padding(.vertical, compactHeight ? 4 : 6)
            .hoyiReadableContentWidth(enabled: true)

            HoyiHairlineDivider()
        }
        .background(photoWallpaper ? theme.surface.opacity(0.92) : theme.surface)
    }

    private func stepChip(index: Int, phase: BlindSessionPhase) -> some View {
        let isCurrent = (phase == currentPhase)
        let isCompleted = index < currentIndex
        let canTapBack = (currentPhase == .tasting && phase == .brewing)
        let badgeFill: Color = {
            if isCurrent { return theme.primary }
            if isCompleted { return theme.success.opacity(theme.isDark ? 0.25 : 0.16) }
            return theme.innerCellFill
        }()
        let textColor: Color = {
            if isCurrent { return theme.onPrimary }
            if isCompleted { return theme.success }
            return theme.muted
        }()

        return Button {
            if canTapBack {
                onSelectPhase(phase)
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: "\(index + 1)")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .monospacedDigit()
                Text(stepTitle(for: phase))
                    .hoyiTypography(.caption, weightOverride: isCurrent ? 700 : 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .foregroundStyle(textColor)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(badgeFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canTapBack)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("blind_step_\(index + 1)")
    }

    private func stepTitle(for phase: BlindSessionPhase) -> String {
        switch phase {
        case .setup:
            return strings.bi("设定变量", "Setup")
        case .brewing:
            return sourceMode == .liveBrew
                ? strings.bi("遮蔽萃取", "Brew")
                : strings.bi("遮蔽选杯", "Pick")
        case .tasting:
            return strings.bi("盲评打分", "Taste")
        case .revealed:
            return strings.bi("揭晓真相", "Reveal")
        }
    }
}

// MARK: - Anti-Spoiler Shield Banner

private struct BlindSpoilerShieldBanner: View {
    let controlVariable: BlindControlVariable
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var localeIsZh: Bool {
        strings.language == .chinese
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.primary)
                .frame(width: 32, height: 32)
                .background(
                    Circle().fill(theme.primary.opacity(theme.isDark ? 0.22 : 0.14))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(strings.bi(
                    "盲测防剧透已生效 · 隐藏曲线名与被测变量",
                    "Blind Shield Active · Variable & Recipe Hidden"
                ))
                .hoyiTypography(.auxiliary, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)

                Text(strings.bi(
                    "当前仅比对「\(controlVariable.displayTitle(localeIsZh: localeIsZh))」，揭晓前不显示具体参数。",
                    "Comparing \(controlVariable.displayTitle(localeIsZh: localeIsZh)) only — exact values stay masked until reveal."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.selectedCard, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("blind_spoiler_shield")
    }
}

// MARK: - Step 1: Setup View

private struct BlindSetupStepView: View {
    @Binding var draft: BlindSetupDraft
    let availableBeans: [BlindBeanOption]
    let availableCurves: [BlindCurveOption]
    let photoWallpaper: Bool
    let isCompactHeight: Bool
    let isWideLayout: Bool
    let onSelectionFeedback: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var localeIsZh: Bool {
        strings.language == .chinese
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompactHeight ? 10 : 14) {
                sourceModeSection
                    .hoyiTypeBoundary()

                controlVariableSection
                    .hoyiTypeBoundary()

                if isWideLayout {
                    HStack(alignment: .top, spacing: 14) {
                        beanAndBaselineSection
                            .frame(maxWidth: .infinity)
                            .hoyiTypeBoundary()
                        cupsAndSlotsSection
                            .frame(maxWidth: .infinity)
                            .hoyiTypeBoundary()
                    }
                } else {
                    cupsAndSlotsSection
                        .hoyiTypeBoundary()

                    beanAndBaselineSection
                        .hoyiTypeBoundary()
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: !isWideLayout)
        }
    }

    private var sourceModeSection: some View {
        HoyiGroupedSection(
            title: strings.bi("实验方式", "Blind Test Mode"),
            footer: draft.sourceMode == .liveBrew
                ? strings.bi(
                    "依次按杯位启动咖啡机萃取，全过程自动遮蔽真实曲线名与变量值。",
                    "Pull 2–3 masked cups sequentially on your machine with curve names and variable values hidden."
                )
                : strings.bi(
                    "从已有萃取记录挑选 2–3 杯匿名编号盲评，随时重温风味差异。",
                    "Assign 2–3 recorded shots to anonymous cup codes (A/B/C) for unbiased tasting review."
                ),
            photoWallpaper: photoWallpaper,
            spacing: 8
        ) {
            HStack(spacing: 8) {
                modeChip(
                    mode: .liveBrew,
                    title: strings.bi("现场顺序盲测", "Live Brew"),
                    icon: "flame.fill",
                    accessibilityId: "blind_mode_live"
                )
                modeChip(
                    mode: .historyPick,
                    title: strings.bi("历史挑杯盲评", "Pick History Shots"),
                    icon: "clock.arrow.circlepath",
                    accessibilityId: "blind_mode_history"
                )
            }
        }
    }

    private func modeChip(
        mode: BlindSessionSourceMode,
        title: String,
        icon: String,
        accessibilityId: String
    ) -> some View {
        let selected = (draft.sourceMode == mode)
        return Button {
            guard draft.sourceMode != mode else { return }
            draft.sourceMode = mode
            onSelectionFeedback()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)
            }
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected
            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .accessibilityIdentifier(accessibilityId)
    }

    private var controlVariableSection: some View {
        HoyiGroupedSection(
            title: strings.bi("单一控制变量", "Single Control Variable"),
            footer: strings.bi(
                "每次只改变一个变量，其余参数保持固定基准，品鉴结论更清晰。",
                "Change only one variable per experiment while keeping everything else fixed."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 8
        ) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    variableChip(.grind, icon: "dial.medium.fill", id: "blind_var_grind")
                    variableChip(.temperature, icon: "thermometer.medium", id: "blind_var_temperature")
                }
                HStack(spacing: 8) {
                    variableChip(.curve, icon: "waveform.path.ecg", id: "blind_var_curve")
                    variableChip(.ratio, icon: "scalemass.fill", id: "blind_var_ratio")
                }
            }
        }
    }

    private func variableChip(
        _ variable: BlindControlVariable,
        icon: String,
        id: String
    ) -> some View {
        let selected = (draft.controlVariable == variable)
        return Button {
            guard draft.controlVariable != variable else { return }
            draft.controlVariable = variable
            onSelectionFeedback()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(variable.displayTitle(localeIsZh: localeIsZh))
                    .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected
            ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .overlay(
            RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                .strokeBorder(selected ? theme.primary.opacity(0.85) : Color.clear, lineWidth: selected ? 1.25 : 0)
        )
        .accessibilityIdentifier(id)
    }

    private var cupsAndSlotsSection: some View {
        HoyiGroupedSection(
            title: strings.bi("盲测杯数与方案设定", "Cups & Hidden Variable Options"),
            footer: strings.bi(
                "开始后系统会将下列方案隐藏并映射到杯 A / B / C，揭晓前完全不可见。",
                "Once started, these options are hidden behind Cup A / B / C until you reveal."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            HStack(spacing: 8) {
                cupCountButton(count: 2, id: "blind_cup_count_2")
                cupCountButton(count: 3, id: "blind_cup_count_3")
            }

            HoyiHairlineDivider()

            VStack(spacing: 10) {
                ForEach(0..<draft.cupCount, id: \.self) { slotIndex in
                    slotInputRow(index: slotIndex)
                }
            }

            HoyiHairlineDivider()

            HoyiGroupedRow(
                title: strings.bi("随机打乱杯序（A / B / C）", "Shuffle Cup Order (A / B / C)"),
                subtitle: strings.bi(
                    "默认开启，避免记住顺序产生心理偏向。",
                    "On by default to eliminate order bias."
                ),
                systemImage: "shuffle",
                iconTint: theme.primary
            ) {
                Toggle("", isOn: $draft.shuffleOrder)
                    .labelsHidden()
                    .tint(theme.switchOn)
                    .accessibilityLabel(strings.bi("随机打乱杯序", "Shuffle Cup Order"))
                    .accessibilityIdentifier("blind_shuffle_toggle")
            }
        }
    }

    private func cupCountButton(count: Int, id: String) -> some View {
        let selected = (draft.cupCount == count)
        return Button {
            guard draft.cupCount != count else { return }
            draft.cupCount = count
            onSelectionFeedback()
        } label: {
            Text(strings.bi("\(count) 杯对比", "\(count) Cups"))
                .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 550, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected
            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func slotInputRow(index: Int) -> some View {
        let slotTitle = strings.bi("方案 \(index + 1)", "Option \(index + 1)")
        switch draft.controlVariable {
        case .temperature:
            HoyiNumericStepperRow(
                title: strings.bi("\(slotTitle) 水温", "\(slotTitle) Temp"),
                value: Binding(
                    get: { draft.temperaturesC[index] },
                    set: { draft.temperaturesC[index] = min(max($0, 75), 105) }
                ),
                range: 75...105,
                step: 1,
                format: .integer(unit: "°C"),
                accent: theme.temperature,
                accessibilityId: "blind_slot_\(index)_temp"
            )

        case .curve:
            let selectedId = draft.curveIds[index]
            let selectedCurve = availableCurves.first(where: { $0.id == selectedId })
                ?? availableCurves.first
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("\(slotTitle) 曲线配方", "\(slotTitle) Curve"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                Menu {
                    ForEach(availableCurves) { curve in
                        Button {
                            draft.curveIds[index] = curve.id
                            onSelectionFeedback()
                        } label: {
                            if let temp = curve.temperatureC {
                                Text("\(curve.name) (\(temp)°C)")
                            } else {
                                Text(curve.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(selectedCurve?.name ?? strings.bi("选择曲线", "Select Curve"))
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if let temp = selectedCurve?.temperatureC {
                            Text(verbatim: "\(temp)°C")
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.muted)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                }
                .accessibilityIdentifier("blind_slot_\(index)_curve")
            }

        case .grind:
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("\(slotTitle) 研磨度", "\(slotTitle) Grind"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                TextField(
                    BlindSetupDraft.defaultGrindLabel(index: index, localeIsZh: localeIsZh),
                    text: Binding(
                        get: { draft.grindLabels[index] },
                        set: {
                            draft.grindLabels[index] = $0
                            draft.didEditGrind = true
                        }
                    )
                )
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("blind_slot_\(index)_input")
            }

        case .ratio:
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("\(slotTitle) 粉水比", "\(slotTitle) Ratio"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                TextField(
                    BlindSetupDraft.defaultRatioLabel(index: index, localeIsZh: localeIsZh),
                    text: Binding(
                        get: { draft.ratioLabels[index] },
                        set: {
                            draft.ratioLabels[index] = $0
                            draft.didEditRatio = true
                        }
                    )
                )
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("blind_slot_\(index)_input")
            }
        }
    }

    private var beanAndBaselineSection: some View {
        let selectedBeanName: String = {
            if let beanId = draft.selectedBeanId,
               let matched = availableBeans.first(where: { $0.id == beanId }) {
                return matched.name
            }
            return strings.bi("不关联豆单（可选）", "No Bean Linked (Optional)")
        }()

        return HoyiGroupedSection(
            title: strings.bi("实验豆单与固定基准", "Bean & Fixed Baseline"),
            footer: strings.bi(
                "关联咖啡豆后，揭晓时可一键把盲测结论追加到该豆的冲煮笔记。",
                "Linking a bean lets you append the revealed conclusion directly into its brew notes."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("关联咖啡豆", "Coffee Bean"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                Menu {
                    Button {
                        draft.selectedBeanId = nil
                        onSelectionFeedback()
                    } label: {
                        Text(strings.bi("不关联豆单", "None"))
                    }
                    ForEach(availableBeans) { bean in
                        Button {
                            draft.selectedBeanId = bean.id
                            onSelectionFeedback()
                        } label: {
                            if bean.roaster.isEmpty {
                                Text(bean.name)
                            } else {
                                Text("\(bean.name) · \(bean.roaster)")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "leaf.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(draft.selectedBeanId == nil ? theme.muted : theme.coffee)
                        Text(selectedBeanName)
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                            .foregroundStyle(draft.selectedBeanId == nil ? theme.muted : theme.ink)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.muted)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                }
                .accessibilityIdentifier("blind_bean_picker")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("固定基准备注", "Fixed Baseline Summary"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                TextField(
                    strings.bi("如：18g 粉 · 93°C · 1:2 出液 36g", "e.g. 18g dose · 93°C · 1:2 (36g)"),
                    text: $draft.baselineSummary
                )
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("blind_baseline_summary_field")
            }
        }
    }
}

// MARK: - Step 2: Anti-Spoiler Brewing / History Pick View

/// STRICT ANTI-SPOILER VIEW: accepts ONLY `[MaskedBlindCupView]` projected by
/// `BlindCuppingPresentationModel.visibleCups(for:)` and neutral history timestamps/durations/weights.
private struct BlindBrewingStepView: View {
    let sourceMode: BlindSessionSourceMode
    let controlVariable: BlindControlVariable
    let maskedCups: [MaskedBlindCupView]
    let historySummaryById: [String: BlindHistoryCandidateSummary]
    let eligibleCandidates: [BlindHistoryCandidateSummary]
    let brewingCupId: String?
    let isMachineShotRunning: Bool
    let liveElapsedMs: Int64
    let isMachineReadyForLiveBrew: Bool
    let liveBrewNotice: String?
    @Binding var expandedPickerCupId: String?
    let photoWallpaper: Bool
    let isCompactHeight: Bool
    let onStartLiveBrewCup: (String) -> Void
    let onStopLiveBrew: () -> Void
    let onSwitchToHistoryPick: () -> Void
    let onSwitchToLiveBrew: () -> Void
    let onLinkLatestShot: () -> Void
    let onQuickBlindAssignHistory: () -> Void
    let onAssignHistoryShot: (String, String) -> Void
    let onSelectionFeedback: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var assignedCupCodeByShotId: [String: String] {
        var map: [String: String] = [:]
        for cup in maskedCups {
            if let shotId = cup.shotId {
                map[shotId] = cup.blindCode
            }
        }
        return map
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompactHeight ? 10 : 14) {
                BlindSpoilerShieldBanner(
                    controlVariable: controlVariable,
                    photoWallpaper: photoWallpaper
                )
                .hoyiTypeBoundary()

                if sourceMode == .liveBrew {
                    liveBrewTopGuidance
                        .hoyiTypeBoundary()
                } else {
                    historyPickQuickAssignSection
                        .hoyiTypeBoundary()
                }

                VStack(spacing: 10) {
                    ForEach(maskedCups) { cup in
                        cupCard(for: cup)
                            .hoyiTypeBoundary()
                    }
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
    }

    @ViewBuilder
    private var liveBrewTopGuidance: some View {
        if !isMachineReadyForLiveBrew || liveBrewNotice != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)

                    Text(liveBrewNotice ?? strings.bi(
                        "咖啡机当前未就绪，可直接切换「历史挑杯盲评」或关联最近已完成萃取。",
                        "Machine is not ready right now. Switch to Pick History Shots or link a recent completed shot."
                    ))
                    .hoyiTypography(.auxiliary, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button {
                        onSwitchToHistoryPick()
                    } label: {
                        Text(strings.bi("切换历史挑杯盲评", "Switch to History Pick"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("blind_switch_to_history_pick_button")

                    if !eligibleCandidates.isEmpty {
                        Button {
                            onLinkLatestShot()
                        } label: {
                            Text(strings.bi("关联最近已完成萃取", "Link Latest Shot"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.80)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .accessibilityIdentifier("blind_link_latest_shot_button")
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.semanticWarning)
            .accessibilityIdentifier("blind_live_unavailable_banner")
        }
    }

    @ViewBuilder
    private var historyPickQuickAssignSection: some View {
        if eligibleCandidates.count >= 2 {
            HoyiGroupedSection(
                title: strings.bi("历史萃取匿名配杯", "Anonymous History Assignment"),
                footer: strings.bi(
                    "配杯完成后仅显示时间戳、时长与液重，曲线名、豆单与被测变量全程遮蔽。",
                    "Assigned cups display only neutral timestamp, duration, and weight — curve & variable stay hidden."
                ),
                photoWallpaper: photoWallpaper,
                spacing: 8
            ) {
                Button {
                    onQuickBlindAssignHistory()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 15, weight: .semibold))
                        Text(strings.bi(
                            "从历史快速匿配（\(min(maskedCups.count, eligibleCandidates.count)) 杯）",
                            "Quick Blind Assign (\(min(maskedCups.count, eligibleCandidates.count)) Cups)"
                        ))
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("blind_quick_assign_history_button")
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.bi(
                    "历史记录不足 2 杯，暂无法挑杯盲评。可以先拉出 2 杯，或切换现场顺序盲测。",
                    "At least 2 completed history shots are needed. Pull 2 shots first or switch to Live Brew."
                ))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)

                Button {
                    onSwitchToLiveBrew()
                } label: {
                    Text(strings.bi("切换现场顺序盲测", "Switch to Live Brew"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.semanticWarning)
        }
    }

    private func cupCard(for cup: MaskedBlindCupView) -> some View {
        let isThisCupBrewing = (brewingCupId == cup.id && isMachineShotRunning)
        let statusTitle: String = {
            if isThisCupBrewing { return strings.bi("萃取中", "Brewing") }
            if cup.hasLinkedShot {
                return sourceMode == .liveBrew
                    ? strings.bi("已出杯", "Brewed")
                    : strings.bi("已匿配", "Assigned")
            }
            return sourceMode == .liveBrew
                ? strings.bi("待萃取", "Pending")
                : strings.bi("待选杯", "Unassigned")
        }()
        let statusColor: Color = {
            if isThisCupBrewing { return theme.pressure }
            if cup.hasLinkedShot { return theme.success }
            return theme.muted
        }()
        let linkedSummary = cup.shotId.flatMap { historySummaryById[$0] }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(strings.bi("杯 \(cup.blindCode)", "Cup \(cup.blindCode)"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.onPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule(style: .continuous).fill(theme.primary))

                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("盲测配方 #\(cup.blindCode)", "Blind Recipe #\(cup.blindCode)"))
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                    Text(strings.bi("参数已遮蔽 · 揭晓后显示", "Parameters hidden until reveal"))
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                }

                Spacer(minLength: 8)

                Text(statusTitle)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(statusColor.opacity(theme.isDark ? 0.22 : 0.12))
                    )
            }

            if let linkedSummary {
                neutralShotMetadataRow(summary: linkedSummary)
            }

            if sourceMode == .liveBrew {
                liveBrewCupControls(cup: cup, isThisCupBrewing: isThisCupBrewing)
            } else {
                historyPickCupControls(cup: cup)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
    }

    private func neutralShotMetadataRow(summary: BlindHistoryCandidateSummary) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.success)
            Text(verbatim: summary.formattedTimestamp)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
            if let duration = summary.formattedDuration {
                Text(verbatim: "· \(duration)")
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }
            if let weight = summary.formattedWeight {
                Text(verbatim: "· \(weight)")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.weight)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    @ViewBuilder
    private func liveBrewCupControls(cup: MaskedBlindCupView, isThisCupBrewing: Bool) -> some View {
        if isThisCupBrewing {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(verbatim: BlindLabFormatters.duration(ms: liveElapsedMs))
                        .hoyiNumericReadout(.action, weightOverride: 700)
                        .foregroundStyle(theme.pressure)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)

                Button {
                    onStopLiveBrew()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 14, weight: .bold))
                        Text(strings.bi("停止萃取", "Stop Brew"))
                            .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("blind_stop_brew_button")
            }
        } else {
            let buttonLabel = cup.hasLinkedShot
                ? strings.bi("重新萃取杯 \(cup.blindCode)", "Re-Brew Cup \(cup.blindCode)")
                : strings.bi("开始萃取杯 \(cup.blindCode)", "Brew Cup \(cup.blindCode)")
            Button {
                onStartLiveBrewCup(cup.id)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: cup.hasLinkedShot ? "arrow.clockwise" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text(buttonLabel)
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(cup.hasLinkedShot
                ? .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                : .hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .disabled(isMachineShotRunning || brewingCupId != nil)
            .accessibilityIdentifier("blind_brew_cup_\(cup.blindCode)")
        }
    }

    @ViewBuilder
    private func historyPickCupControls(cup: MaskedBlindCupView) -> some View {
        let isExpanded = (expandedPickerCupId == cup.id)
        Button {
            onSelectionFeedback()
            expandedPickerCupId = isExpanded ? nil : cup.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: cup.hasLinkedShot ? "arrow.triangle.2.circlepath" : "plus.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text(cup.hasLinkedShot
                    ? strings.bi("更换历史萃取", "Change Shot")
                    : strings.bi("挑选历史萃取（匿名化）", "Select History Shot"))
                    .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                Spacer(minLength: 4)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(cup.hasLinkedShot
            ? .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
            : .hoyiTinted(shape: .rounded(theme.innerCellRadius)))
        .accessibilityIdentifier("blind_pick_cup_\(cup.blindCode)")

        if isExpanded {
            VStack(spacing: 6) {
                ForEach(eligibleCandidates.prefix(12)) { candidate in
                    let assignedCode = assignedCupCodeByShotId[candidate.id]
                    let isAssignedToCurrent = (assignedCode == cup.blindCode)
                    let isAssignedToOther = (assignedCode != nil && !isAssignedToCurrent)

                    Button {
                        onAssignHistoryShot(candidate.id, cup.id)
                    } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: candidate.formattedTimestamp)
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .foregroundStyle(isAssignedToOther ? theme.muted : theme.ink)
                                .monospacedDigit()
                            if let dur = candidate.formattedDuration {
                                Text(verbatim: dur)
                                    .hoyiTypography(.caption, singleLine: true)
                                    .foregroundStyle(theme.muted)
                                    .monospacedDigit()
                            }
                            if let wt = candidate.formattedWeight {
                                Text(verbatim: wt)
                                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                    .foregroundStyle(isAssignedToOther ? theme.muted : theme.weight)
                                    .monospacedDigit()
                            }
                            Spacer(minLength: 4)
                            if let assignedCode {
                                Text(strings.bi("杯 \(assignedCode)", "Cup \(assignedCode)"))
                                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                    .foregroundStyle(isAssignedToCurrent ? theme.onPrimary : theme.muted)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isAssignedToCurrent ? theme.primary : theme.innerCellFill)
                                    )
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .hoyiSurface(isAssignedToCurrent ? .selectedCard : .innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                    }
                    .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
                    .disabled(isAssignedToOther)
                    .accessibilityIdentifier("blind_history_candidate_\(candidate.id)")
                }
            }
            .padding(.top, 2)
        }
    }
}

// MARK: - Step 3: Anti-Spoiler Blind Tasting View

/// STRICT ANTI-SPOILER VIEW: consumes ONLY `[MaskedBlindCupView]` projected by
/// `BlindCuppingPresentationModel.visibleCups(for:)`.
private struct BlindTastingStepView: View {
    let controlVariable: BlindControlVariable
    let maskedCups: [MaskedBlindCupView]
    let photoWallpaper: Bool
    let isCompactHeight: Bool
    let onTogglePreferred: (String) -> Void
    let onSelectRating: (String, Int) -> Void
    let onToggleFlavorTag: (String, String) -> Void
    let onUpdateTastingNote: (String, String) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompactHeight ? 10 : 14) {
                BlindSpoilerShieldBanner(
                    controlVariable: controlVariable,
                    photoWallpaper: photoWallpaper
                )
                .hoyiTypeBoundary()

                VStack(spacing: 12) {
                    ForEach(maskedCups) { cup in
                        BlindTastingCupCardView(
                            cup: cup,
                            photoWallpaper: photoWallpaper,
                            onTogglePreferred: { onTogglePreferred(cup.blindCode) },
                            onSelectRating: { score in onSelectRating(cup.id, score) },
                            onToggleFlavorTag: { tag in onToggleFlavorTag(cup.id, tag) },
                            onUpdateTastingNote: { note in onUpdateTastingNote(cup.id, note) }
                        )
                        .hoyiTypeBoundary()
                    }
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
    }
}

private struct BlindTastingCupCardView: View {
    let cup: MaskedBlindCupView
    let photoWallpaper: Bool
    let onTogglePreferred: () -> Void
    let onSelectRating: (Int) -> Void
    let onToggleFlavorTag: (String) -> Void
    let onUpdateTastingNote: (String) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var localeIsZh: Bool {
        strings.language == .chinese
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header + Preferred toggle
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 8) {
                    Text(strings.bi("杯 \(cup.blindCode)", "Cup \(cup.blindCode)"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.onPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule(style: .continuous).fill(cup.isPreferred ? theme.accent : theme.primary))

                    if cup.hasLinkedShot {
                        Text(strings.bi("已关联记录", "Linked"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                    }
                }

                Spacer(minLength: 6)

                Button(action: onTogglePreferred) {
                    HStack(spacing: 5) {
                        Image(systemName: cup.isPreferred ? "star.fill" : "star")
                            .font(.system(size: 13, weight: .semibold))
                        Text(cup.isPreferred
                            ? strings.bi("★ 最偏好这一杯", "★ Most Preferred")
                            : strings.bi("设为最偏好", "Mark Preferred"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(cup.isPreferred
                    ? .hoyiPrimary(shape: .capsule)
                    : .hoyiSubtle(shape: .capsule))
                .accessibilityIdentifier("blind_prefer_cup_\(cup.blindCode)")
            }

            // 3-tier barista rating (non-lazy HStack, >= 48x48pt)
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("风味直觉", "Cup Impression"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                HStack(spacing: 8) {
                    ratingButton(score: 1, label: strings.bi("偏弱", "Weak"))
                    ratingButton(score: 3, label: strings.bi("不错", "Good"))
                    ratingButton(score: 5, label: strings.bi("很棒", "Great"))
                }
            }

            // 7 quick flavor tags (strictly non-lazy 4 + 3 HStacks, zero LazyVGrid)
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("风味标签", "Flavor Tags"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        ForEach(BlindFlavorTag.firstRow) { tag in
                            flavorTagChip(tag)
                        }
                    }
                    HStack(spacing: 6) {
                        ForEach(BlindFlavorTag.secondRow) { tag in
                            flavorTagChip(tag)
                        }
                    }
                }
            }

            // Blind tasting note aligned with v0.12.1 terminology
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("个人盲测速记", "Blind Tasting Note"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                TextField(
                    strings.bi("记录香气、甜感、酸质或余韵…", "Note aroma, sweetness, acidity, or finish…"),
                    text: Binding(
                        get: { cup.tastingNote },
                        set: { onUpdateTastingNote($0) }
                    )
                )
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("blind_note_\(cup.blindCode)")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(cup.isPreferred ? .selectedCard : .card, photoWallpaper: photoWallpaper)
    }

    private func ratingButton(score: Int, label: String) -> some View {
        let selected = (cup.rating == score)
        return Button {
            onSelectRating(score)
        } label: {
            Text(label)
                .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 550, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected
            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .accessibilityIdentifier("blind_rating_\(cup.blindCode)_\(score)")
    }

    private func flavorTagChip(_ tag: BlindFlavorTag) -> some View {
        let displayText = tag.title(localeIsZh: localeIsZh)
        let selected = cup.flavorTags.contains(displayText)
            || cup.flavorTags.contains(tag.zh)
            || cup.flavorTags.contains(tag.en)
        return Button {
            onToggleFlavorTag(displayText)
        } label: {
            Text(displayText)
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.76)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected
            ? .hoyiTinted(shape: .capsule)
            : .hoyiSubtle(shape: .capsule))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(selected ? theme.primary.opacity(0.75) : Color.clear, lineWidth: selected ? 1.0 : 0)
        )
        .accessibilityIdentifier("blind_tag_\(cup.blindCode)_\(tag.id)")
    }
}

// MARK: - Step 4: Revealed Results, Writebacks & Single HOYI.AI Entry

private struct BlindRevealedStepView: View {
    let session: BlindCuppingSession
    let revealedCups: [MaskedBlindCupView]
    let resolvedCurveName: (String) -> String?
    let isHydratingSnapshots: Bool
    @Binding var conclusionSummary: String
    @Binding var writeArchive: Bool
    @Binding var writeBeanNotes: Bool
    @Binding var writeJournalNotes: Bool
    let isSavingReveal: Bool
    let saveFeedbackMessage: String?
    let saveFeedbackIsError: Bool
    let photoWallpaper: Bool
    let isCompactHeight: Bool
    let onSaveReveal: () -> Void
    let onOpenAiReview: () -> Void
    let onStartNewSession: () -> Void
    let onSelectionFeedback: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var localeIsZh: Bool {
        strings.language == .chinese
    }

    private var preferredCup: MaskedBlindCupView? {
        revealedCups.first(where: \.isPreferred)
    }

    private var hasLinkedShots: Bool {
        revealedCups.contains(where: \.hasLinkedShot)
    }

    private var beanNotePreviewLine: String {
        BlindCuppingPresentationModel.buildBeanNoteLine(session: session, localeIsZh: localeIsZh)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompactHeight ? 10 : 14) {
                revealHeaderCard
                    .hoyiTypeBoundary()

                revealedCupsSection
                    .hoyiTypeBoundary()

                writebackSection
                    .hoyiTypeBoundary()

                aiResultReviewCard
                    .hoyiTypeBoundary()

                Button(action: onStartNewSession) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 14, weight: .semibold))
                        Text(strings.bi("开始新一轮盲测", "Start New Blind Test"))
                            .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("blind_new_session_button")
                .hoyiTypeBoundary()
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
    }

    private var revealHeaderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "trophy.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 40, height: 40)
                    .background(
                        Circle().fill(theme.accent.opacity(theme.isDark ? 0.22 : 0.14))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("盲测真相已揭晓", "Blind Test Revealed"))
                        .hoyiTypography(.section, weightOverride: 700)
                        .foregroundStyle(theme.ink)

                    if let winner = preferredCup {
                        let winnerLabel = winner.revealedVariableLabel ?? ""
                        Text(strings.bi(
                            "最偏好：杯 \(winner.blindCode)\(winnerLabel.isEmpty ? "" : " · \(winnerLabel)")",
                            "Preferred: Cup \(winner.blindCode)\(winnerLabel.isEmpty ? "" : " · \(winnerLabel)")"
                        ))
                        .hoyiTypography(.auxiliary, weightOverride: 700)
                        .foregroundStyle(theme.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(strings.bi(
                            "控制变量：\(session.controlVariable.displayTitle(localeIsZh: true))（未勾选最偏好杯）",
                            "Variable: \(session.controlVariable.displayTitle(localeIsZh: false)) (no preferred cup marked)"
                        ))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                    }
                }

                Spacer(minLength: 4)

                Text(verbatim: "#\(session.shortId)")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    metaBadge(
                        label: session.controlVariable.displayTitle(localeIsZh: localeIsZh),
                        tint: theme.primary
                    )
                    if let beanName = session.beanName, !beanName.isEmpty {
                        metaBadge(label: beanName, tint: theme.coffee)
                    }
                    if !session.baselineSummary.isEmpty {
                        metaBadge(label: session.baselineSummary, tint: theme.muted)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("一句话实验结论（可选）", "One-Line Takeaway (Optional)"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                TextField(
                    strings.bi("例如：93°C 甜感最饱满，96°C 尾段略苦", "e.g. 93°C gave best sweetness; 96°C turned slightly bitter"),
                    text: $conclusionSummary
                )
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("blind_conclusion_field")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.selectedCard, photoWallpaper: photoWallpaper)
    }

    private func metaBadge(label: String, tint: Color) -> some View {
        Text(label)
            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(theme.isDark ? 0.18 : 0.10))
            )
    }

    private var revealedCupsSection: some View {
        HoyiGroupedSection(
            title: strings.bi("各杯揭晓对照", "Unmasked Cup Mapping"),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            if isHydratingSnapshots {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(strings.bi("正在读取各杯萃取指标快照…", "Loading cup extraction snapshots…"))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                }
            }

            VStack(spacing: 10) {
                ForEach(revealedCups) { cup in
                    revealedCupCard(cup)
                }
            }
        }
    }

    private func revealedCupCard(_ cup: MaskedBlindCupView) -> some View {
        let variableLabel = cup.revealedVariableLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedCurve = cup.revealedCurveId.flatMap { resolvedCurveName($0) }
        let showExtraCurve: Bool = {
            guard let resolvedCurve, !resolvedCurve.isEmpty else { return false }
            return resolvedCurve != variableLabel
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(strings.bi("杯 \(cup.blindCode)", "Cup \(cup.blindCode)"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.onPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule(style: .continuous).fill(cup.isPreferred ? theme.accent : theme.primary))

                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.muted)

                Text(variableLabel.isEmpty ? strings.bi("未标注变量", "Unspecified") : variableLabel)
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                if cup.isPreferred {
                    HStack(spacing: 4) {
                        Image(systemName: "trophy.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(strings.bi("最偏好", "Preferred"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    }
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.accent.opacity(theme.isDark ? 0.22 : 0.14))
                    )
                }
            }

            if showExtraCurve, let resolvedCurve {
                Text(strings.bi("配方：\(resolvedCurve)", "Curve: \(resolvedCurve)"))
                    .hoyiTypography(.caption, singleLine: true)
                    .foregroundStyle(theme.muted)
            }

            if let snapshot = cup.snapshot {
                snapshotMetricsRow(snapshot)
            } else if cup.hasLinkedShot {
                Text(strings.bi("已关联萃取记录（保存时将自动固化指标快照）", "Shot linked — metric snapshot freezes on save"))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
            }

            if cup.rating != nil || !cup.flavorTags.isEmpty || !cup.tastingNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HoyiHairlineDivider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if let rating = cup.rating {
                            Text(ratingDisplayLabel(rating))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.primary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(theme.primary.opacity(theme.isDark ? 0.22 : 0.12))
                                )
                        }
                        if !cup.flavorTags.isEmpty {
                            Text(cup.flavorTags.joined(separator: localeIsZh ? " · " : " · "))
                                .hoyiTypography(.caption, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    let trimmedNote = cup.tastingNote.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedNote.isEmpty {
                        Text(trimmedNote)
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(cup.isPreferred ? .selectedCard : .innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("blind_revealed_cup_\(cup.blindCode)")
    }

    private func snapshotMetricsRow(_ snapshot: BlindCupShotSnapshot) -> some View {
        HStack(spacing: 6) {
            if let elapsedMs = snapshot.elapsedMs {
                snapshotPill(
                    label: strings.bi("耗时", "Time"),
                    verbatimValue: BlindLabFormatters.duration(ms: elapsedMs),
                    accent: theme.ink
                )
            }
            if let weight = snapshot.finalWeightHundredthsGram {
                snapshotPill(
                    label: strings.bi("液重", "Yield"),
                    verbatimValue: BlindLabFormatters.weight(hundredthsGram: weight),
                    accent: theme.weight
                )
            }
            if let resistance = snapshot.meanResistance {
                snapshotPill(
                    label: strings.bi("阻力", "R"),
                    verbatimValue: BlindLabFormatters.decimal1(resistance),
                    accent: theme.pressure
                )
            }
            if let score = snapshot.consistencyScore {
                snapshotPill(
                    label: strings.bi("复现度", "Score"),
                    verbatimValue: "\(score)",
                    accent: theme.success
                )
            }
        }
    }

    private func snapshotPill(label: String, verbatimValue: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .hoyiTypography(.navBottomLabel, singleLine: true)
                .foregroundStyle(theme.muted)
            Text(verbatim: verbatimValue)
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(accent)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.surface.opacity(theme.isDark ? 0.72 : 0.92))
        )
    }

    private var writebackSection: some View {
        HoyiGroupedSection(
            title: strings.bi("保存与自动回写", "Archive & Writebacks"),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            writebackToggleRow(
                title: strings.bi("保存实验档案与各杯指标快照", "Save Archive & Cup Metric Snapshots"),
                subtitle: strings.bi(
                    "独立持久化至当前沙盒盲测目录，不受 30 天历史滚动裁剪影响。",
                    "Stored independently in this sandbox so archives survive 30-day history pruning."
                ),
                isOn: $writeArchive,
                enabled: true,
                accessibilityId: "blind_writeback_archive"
            )

            HoyiHairlineDivider()

            writebackToggleRow(
                title: strings.bi("追加结论摘要到豆单冲煮笔记", "Append Takeaway to Bean Brew Notes"),
                subtitle: session.beanId != nil
                    ? strings.bi("幂等追加单行记录，绝不覆盖原有冲煮笔记。", "Appends one idempotent line without overwriting existing notes.")
                    : strings.bi("本次实验未关联豆单，已自动跳过。", "No bean linked to this session."),
                isOn: Binding(
                    get: { session.beanId != nil && writeBeanNotes },
                    set: { writeBeanNotes = $0 }
                ),
                enabled: session.beanId != nil,
                accessibilityId: "blind_writeback_bean_notes"
            )

            if session.beanId != nil && writeBeanNotes {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("豆单追加预览", "Bean Note Preview"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Text(beanNotePreviewLine)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("blind_bean_note_preview")
            }

            HoyiHairlineDivider()

            writebackToggleRow(
                title: strings.bi("回写各杯历史品鉴评分与风味标签", "Write Ratings & Flavor Tags to Shot Notes"),
                subtitle: hasLinkedShots
                    ? strings.bi("仅补充空白评分并幂等追加盲测速记，保留既有笔记。", "Fills missing ratings and appends blind notes without clobbering existing entries.")
                    : strings.bi("暂无关联历史萃取记录。", "No linked extraction shots in this session."),
                isOn: Binding(
                    get: { hasLinkedShots && writeJournalNotes },
                    set: { writeJournalNotes = $0 }
                ),
                enabled: hasLinkedShots,
                accessibilityId: "blind_writeback_journal_notes"
            )

            if let saveFeedbackMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: saveFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(saveFeedbackIsError ? theme.alarm : theme.success)
                        .padding(.top, 2)
                    Text(saveFeedbackMessage)
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(saveFeedbackIsError ? theme.alarm : theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(saveFeedbackIsError ? .semanticAlarm : .innerCell, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("blind_save_feedback_banner")
            }

            Button(action: onSaveReveal) {
                HStack(spacing: 8) {
                    if isSavingReveal {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "tray.and.arrow.down.fill")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    Text(strings.bi("保存揭晓结果并执行回写", "Save Reveal & Apply Writebacks"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                }
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            .disabled(isSavingReveal)
            .accessibilityIdentifier("blind_save_reveal_button")
        }
    }

    private func writebackToggleRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        enabled: Bool,
        accessibilityId: String
    ) -> some View {
        Button {
            guard enabled else { return }
            isOn.wrappedValue.toggle()
            onSelectionFeedback()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: isOn.wrappedValue ? "checkmark.square.fill" : "square")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(enabled ? (isOn.wrappedValue ? theme.primary : theme.muted) : theme.disabled)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(enabled ? theme.ink : theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
        .accessibilityIdentifier(accessibilityId)
    }

    private var aiResultReviewCard: some View {
        HoyiGroupedSection(
            title: strings.bi("AI 实验复盘", "AI Experiment Review"),
            footer: strings.bi(
                "仅发送本次已揭晓的盲测结构化对比摘要，不会外泄任何本地密钥或未揭晓信息。",
                "Sends only this revealed structured comparison summary to HOYI.AI."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            Button(action: onOpenAiReview) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                    Text(strings.bi("用 HOYI.AI 深度解读本次盲测", "Interpret Blind Test with HOYI.AI"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                }
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.primaryActionRadius)))
            .accessibilityIdentifier("blind_ai_review_button")
        }
    }

    private func ratingDisplayLabel(_ score: Int) -> String {
        switch score {
        case ...1:
            return strings.bi("偏弱", "Weak")
        case 2...3:
            return strings.bi("不错", "Good")
        default:
            return strings.bi("很棒", "Great")
        }
    }
}

// MARK: - Saved Archives Drawer View

private struct BlindSavedArchivesView: View {
    let sessions: [BlindCuppingSession]
    let activeSessionId: String?
    let photoWallpaper: Bool
    let isCompactHeight: Bool
    let onOpenSession: (BlindCuppingSession) -> Void
    let onDeleteSession: (String) -> Void
    let onStartNewSession: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var localeIsZh: Bool {
        strings.language == .chinese
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompactHeight ? 10 : 14) {
                Button(action: onStartNewSession) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text(strings.bi("新建一场盲测实验", "Start New Blind Test"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("blind_saved_new_session_button")
                .hoyiTypeBoundary()

                if sessions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(strings.bi("还没有保存的盲测实验", "No Saved Blind Tests Yet"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Text(strings.bi(
                            "完成 2–3 杯对比盲评并揭晓后，实验档案和各杯指标快照会长期保留在这里，随时可查阅或交给 HOYI.AI 复盘。",
                            "Completed blind tests and their frozen cup snapshots stay archived here for review or HOYI.AI analysis."
                        ))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.card, photoWallpaper: photoWallpaper)
                    .hoyiTypeBoundary()
                } else {
                    VStack(spacing: 10) {
                        ForEach(sessions) { item in
                            archiveRow(item)
                                .hoyiTypeBoundary()
                        }
                    }
                }
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
    }

    private func archiveRow(_ item: BlindCuppingSession) -> some View {
        let isRevealed = (item.phase == .revealed)
        let isCurrent = (item.id == activeSessionId)
        let visible = BlindCuppingPresentationModel.visibleCups(for: item)
        let preferredSummary: String = {
            guard isRevealed else {
                return strings.bi("进行中 · 变量仍处于防剧透遮蔽", "In progress · variables still masked")
            }
            if let winner = visible.first(where: \.isPreferred) {
                let label = winner.revealedVariableLabel ?? ""
                return strings.bi(
                    "最偏好：杯 \(winner.blindCode)\(label.isEmpty ? "" : " · \(label)")",
                    "Preferred: Cup \(winner.blindCode)\(label.isEmpty ? "" : " · \(label)")"
                )
            }
            return strings.bi("已揭晓 · \(visible.count) 杯对照", "Revealed · \(visible.count) cups")
        }()

        return HStack(spacing: 8) {
            Button {
                onOpenSession(item)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(item.controlVariable.displayTitle(localeIsZh: localeIsZh))
                            .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)

                        if let beanName = item.beanName, !beanName.isEmpty {
                            Text(beanName)
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.coffee)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Text(isRevealed
                            ? strings.bi("已揭晓", "Revealed")
                            : strings.bi("进行中", "Active"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(isRevealed ? theme.success : theme.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill((isRevealed ? theme.success : theme.primary).opacity(theme.isDark ? 0.20 : 0.12))
                            )
                    }

                    Text(preferredSummary)
                        .hoyiTypography(.caption, weightOverride: isRevealed ? 550 : 500)
                        .foregroundStyle(isRevealed ? theme.ink : theme.muted)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        Text(verbatim: BlindLabFormatters.timestamp(ms: item.revealedAtMs ?? item.createdAtMs))
                            .hoyiTypography(.navBottomLabel, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                        Text(verbatim: "· #\(item.shortId)")
                            .hoyiTypography(.navBottomLabel, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.hoyiRow(cornerRadius: theme.cardRadius))
            .accessibilityIdentifier("blind_archive_row_\(item.shortId)")

            Button {
                onDeleteSession(item.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .semibold))
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
            .padding(.trailing, 8)
            .accessibilityLabel(strings.bi("删除盲测记录", "Delete Blind Test"))
        }
        .hoyiSurface(isCurrent ? .selectedCard : .card, photoWallpaper: photoWallpaper)
    }
}

// MARK: - Setup Draft & Auxiliary Value Types

private struct BlindSetupDraft: Equatable {
    var sourceMode: BlindSessionSourceMode = .liveBrew
    var controlVariable: BlindControlVariable = .grind
    var selectedBeanId: String? = nil
    var baselineSummary: String = ""
    var cupCount: Int = 2
    var shuffleOrder: Bool = true

    var grindLabels: [String] = ["偏细 (-1 格)", "标准基准", "偏粗 (+1 格)"]
    var ratioLabels: [String] = ["1:1.8 (偏浓)", "1:2.0 (标准)", "1:2.3 (拉长)"]
    var temperaturesC: [Int] = [90, 93, 96]
    var curveIds: [String] = ["", "", ""]

    var didEditGrind: Bool = false
    var didEditRatio: Bool = false

    mutating func seedDefaults(
        localeIsZh: Bool,
        beans: [BlindBeanOption],
        defaultBeanId: String?,
        curves: [BlindCurveOption],
        activeCurveId: String?
    ) {
        grindLabels = (0..<3).map { Self.defaultGrindLabel(index: $0, localeIsZh: localeIsZh) }
        ratioLabels = (0..<3).map { Self.defaultRatioLabel(index: $0, localeIsZh: localeIsZh) }
        temperaturesC = [90, 93, 96]

        if let defaultBeanId, beans.contains(where: { $0.id == defaultBeanId }) {
            selectedBeanId = defaultBeanId
        } else {
            selectedBeanId = nil
        }

        var orderedCurveIds: [String] = []
        if let activeCurveId, curves.contains(where: { $0.id == activeCurveId }) {
            orderedCurveIds.append(activeCurveId)
        }
        for c in curves where !orderedCurveIds.contains(c.id) {
            orderedCurveIds.append(c.id)
            if orderedCurveIds.count >= 3 { break }
        }
        while orderedCurveIds.count < 3 {
            orderedCurveIds.append(orderedCurveIds.first ?? "factory-v3-001")
        }
        curveIds = Array(orderedCurveIds.prefix(3))
    }

    mutating func refreshLocalizedDefaultsIfUntouched(localeIsZh: Bool) {
        if !didEditGrind {
            grindLabels = (0..<3).map { Self.defaultGrindLabel(index: $0, localeIsZh: localeIsZh) }
        }
        if !didEditRatio {
            ratioLabels = (0..<3).map { Self.defaultRatioLabel(index: $0, localeIsZh: localeIsZh) }
        }
    }

    static func defaultGrindLabel(index: Int, localeIsZh: Bool) -> String {
        switch index {
        case 0: return localeIsZh ? "偏细 (-1 格)" : "Finer (-1)"
        case 1: return localeIsZh ? "标准基准" : "Baseline"
        default: return localeIsZh ? "偏粗 (+1 格)" : "Coarser (+1)"
        }
    }

    static func defaultRatioLabel(index: Int, localeIsZh: Bool) -> String {
        switch index {
        case 0: return localeIsZh ? "1:1.8 (偏浓)" : "1:1.8 (Ristretto)"
        case 1: return localeIsZh ? "1:2.0 (标准)" : "1:2.0 (Standard)"
        default: return localeIsZh ? "1:2.3 (拉长)" : "1:2.3 (Lungo)"
        }
    }
}

private struct BlindBeanOption: Identifiable, Equatable {
    let id: String
    let name: String
    let roaster: String
    let pinned: Bool
}

private struct BlindCurveOption: Identifiable, Equatable {
    let id: String
    let name: String
    let temperatureC: Int?
}

/// Strictly neutral summary of a recorded shot for Step 2 history selection (no curve or bean names).
private struct BlindHistoryCandidateSummary: Identifiable, Equatable {
    let id: String
    let startedAtMs: Int64
    let elapsedMs: Int64?
    let weightHundredthsGram: Int?

    init(entry: ShotHistoryEntry) {
        self.id = entry.id
        self.startedAtMs = entry.startedAtMs
        self.elapsedMs = entry.elapsedMs
        self.weightHundredthsGram = entry.weightHundredthsGram
    }

    var formattedTimestamp: String {
        BlindLabFormatters.timestamp(ms: startedAtMs)
    }

    var formattedDuration: String? {
        guard let elapsedMs, elapsedMs > 0 else { return nil }
        return BlindLabFormatters.duration(ms: elapsedMs)
    }

    var formattedWeight: String? {
        guard let weightHundredthsGram else { return nil }
        return BlindLabFormatters.weight(hundredthsGram: weightHundredthsGram)
    }
}

private struct BlindFlavorTag: Identifiable, Equatable {
    let id: String
    let zh: String
    let en: String

    func title(localeIsZh: Bool) -> String {
        localeIsZh ? zh : en
    }

    static let firstRow: [BlindFlavorTag] = [
        BlindFlavorTag(id: "balanced", zh: "均衡", en: "Balanced"),
        BlindFlavorTag(id: "sweet", zh: "甜感", en: "Sweet"),
        BlindFlavorTag(id: "clean", zh: "干净", en: "Clean"),
        BlindFlavorTag(id: "body", zh: "醇厚", en: "Full-bodied"),
    ]

    static let secondRow: [BlindFlavorTag] = [
        BlindFlavorTag(id: "sour", zh: "偏酸", en: "Sour"),
        BlindFlavorTag(id: "bitter", zh: "偏苦", en: "Bitter"),
        BlindFlavorTag(id: "astringent", zh: "涩感", en: "Astringent"),
    ]

    static let all: [BlindFlavorTag] = firstRow + secondRow
}

private enum BlindLabFormatters {
    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let gregorian = Calendar(identifier: .gregorian)

    static func duration(ms: Int64) -> String {
        let seconds = max(0.0, Double(ms) / 1_000.0)
        return String(format: "%.1fs", locale: posix, seconds)
    }

    static func weight(hundredthsGram: Int) -> String {
        let grams = Double(hundredthsGram) / 100.0
        return String(format: "%.1fg", locale: posix, grams)
    }

    static func decimal1(_ value: Double) -> String {
        String(format: "%.1f", locale: posix, value)
    }

    static func timestamp(ms: Int64) -> String {
        guard ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1_000.0)
        let comps = gregorian.dateComponents([.month, .day, .hour, .minute], from: date)
        let month = comps.month ?? 0
        let day = comps.day ?? 0
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        return String(format: "%02d-%02d %02d:%02d", locale: posix, month, day, hour, minute)
    }
}

private extension Bool {
    func ifTrue<T>(_ value: @autoclosure () -> T) -> T? {
        self ? value() : nil
    }
}

private extension View {
    @ViewBuilder
    func blindLabPagePresentationSizing() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.page)
        } else {
            self
        }
    }
}
