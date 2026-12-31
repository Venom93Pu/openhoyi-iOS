import Foundation
import HoyiData
import HoyiPresentation
import HoyiProtocol

// MARK: - AppShellStore M7 Ghost Reference Shot & Physics Curve Helper

extension AppShellStore {
    private static let ghostEnabledPrefKey = "ghost_reference_enabled"
    private static let ghostPinnedShotPrefKey = "ghost_pinned_shot_id"

    /// Active default or explicit-override bean ID used for Ghost auto-recommendation.
    var ghostDefaultBeanId: String? {
        switch effectiveBeanState {
        case .explicitOverride(let dose, _, _):
            return dose.beanId
        case .defaultReady(_, let beanId, _, _),
             .defaultInsufficient(_, let beanId, _, _, _):
            return beanId
        case .skippedForNextShot, .defaultDepleted, .defaultArchived, .defaultMissing, .none:
            return defaultBeanConfig?.beanId
        }
    }

    /// Current active curve ID (preferring active extraction curve, then selected curve item).
    var ghostTargetCurveId: String? {
        activeShotCurveId ?? activeCurveItem?.id ?? activeCurveId ?? activeCurve?.id
    }

    /// All non-`.notStarted` history shots projected into lightweight Ghost candidates.
    var ghostShotCandidates: [GhostShotCandidate] {
        baseVisibleHistoryEntries.map { entry in
            let notes = brewJournalEntries[entry.id]?.notes
            let beanId = notes?.beanId
            let beanName: String? = {
                if let beanId,
                   let display = beanMetadataSnapshot.beans[beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                   !display.isEmpty
                {
                    return display
                }
                let fallback = notes?.beanName?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (fallback?.isEmpty == false) ? fallback : nil
            }()
            let curveName: String = {
                if let found = allCurveLibraryItems.first(where: { $0.id == entry.curveId })?.name {
                    return found
                }
                if let factory = factoryCurveCatalog?.curve(id: entry.curveId)?.name {
                    return factory
                }
                if entry.curveId == ShotHistoryStore.manualCurveId {
                    return strings.bi("手动拉杆", "Manual Lever")
                }
                if entry.curveId == ShotHistoryStore.leverAutoCurveId {
                    return strings.bi("右拨杆自动", "Right Lever Auto")
                }
                return entry.curveId
            }()
            return GhostShotCandidate(
                shotId: entry.id,
                curveId: entry.curveId,
                curveName: curveName,
                beanId: beanId,
                beanName: beanName,
                startedAtMs: entry.startedAtMs,
                elapsedMs: entry.elapsedMs,
                rating: notes?.rating,
                status: entry.status,
                hasSamples: !emptySampleHistoryIds.contains(entry.id)
            )
        }
    }

    /// Pure-function resolved Ghost reference selection (pinned overrides auto-recommended 5★ match).
    var resolvedGhostSelection: GhostShotSelectionResult? {
        GhostShotProjection.recommend(
            candidates: ghostShotCandidates,
            activeCurveId: ghostTargetCurveId,
            defaultBeanId: ghostDefaultBeanId,
            pinnedShotId: pinnedGhostShotId
        )
    }

    /// Loads persisted Ghost toggle & pinned shot ID from the existing `.chartDisplay` preference group.
    func loadGhostPreferences() async {
        let currentSandbox = sandbox
        if let entries = try? await preferencesStore.readEntries(group: .chartDisplay) {
            guard sandbox == currentSandbox else { return }
            if case .bool(let flag) = entries[Self.ghostEnabledPrefKey] {
                ghostReferenceEnabled = flag
            } else {
                ghostReferenceEnabled = false
            }
            if case .string(let rawId) = entries[Self.ghostPinnedShotPrefKey] {
                let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
                pinnedGhostShotId = trimmed.isEmpty ? nil : trimmed
            } else {
                pinnedGhostShotId = nil
            }
        } else {
            ghostReferenceEnabled = false
            pinnedGhostShotId = nil
        }
        await refreshActiveGhostTrack()
    }

    func setGhostReferenceEnabled(_ enabled: Bool) async {
        let previous = ghostReferenceEnabled
        ghostReferenceEnabled = enabled
        do {
            try await persistGhostPreferences(enabled: enabled, pinnedShotId: pinnedGhostShotId)
            await refreshActiveGhostTrack()
        } catch {
            ghostReferenceEnabled = previous
            statusBannerMessage = error.localizedDescription
        }
    }

    func toggleGhostReference() async {
        await setGhostReferenceEnabled(!ghostReferenceEnabled)
    }

    /// Pins a specific historical shot as the live Ghost reference benchmark and turns Ghost overlay on.
    func pinGhostShot(id shotId: String) async {
        let trimmed = shotId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let prevPinned = pinnedGhostShotId
        let prevEnabled = ghostReferenceEnabled
        pinnedGhostShotId = trimmed
        ghostReferenceEnabled = true
        do {
            try await persistGhostPreferences(enabled: true, pinnedShotId: trimmed)
            await refreshActiveGhostTrack()
        } catch {
            pinnedGhostShotId = prevPinned
            ghostReferenceEnabled = prevEnabled
            statusBannerMessage = error.localizedDescription
        }
    }

    /// Clears the explicit Ghost pin and falls back to automatic 5★ recommendation.
    func unpinGhostShot() async {
        let prevPinned = pinnedGhostShotId
        pinnedGhostShotId = nil
        do {
            try await persistGhostPreferences(enabled: ghostReferenceEnabled, pinnedShotId: nil)
            await refreshActiveGhostTrack()
        } catch {
            pinnedGhostShotId = prevPinned
            statusBannerMessage = error.localizedDescription
        }
    }

    /// Recomputes `activeGhostTrack` from stored historical TSV samples (strictly read-only, zero BLE interaction).
    func refreshActiveGhostTrack() async {
        guard ghostReferenceEnabled, let selection = resolvedGhostSelection else {
            activeGhostTrack = nil
            return
        }
        let targetShotId = selection.candidate.shotId
        let currentSandbox = sandbox
        let samples = await loadHistorySamples(id: targetShotId)
        guard sandbox == currentSandbox else { return }
        guard ghostReferenceEnabled,
              resolvedGhostSelection?.candidate.shotId == targetShotId,
              !samples.isEmpty else {
            if resolvedGhostSelection?.candidate.shotId != targetShotId || !ghostReferenceEnabled {
                return
            }
            activeGhostTrack = nil
            return
        }

        let title: String = {
            if let bean = selection.candidate.beanName, !bean.isEmpty {
                return "\(bean) · \(selection.candidate.curveName)"
            }
            return selection.candidate.curveName
        }()

        let subtitle: String = {
            switch selection.matchTier {
            case .pinned:
                return strings.bi("已钉选标杆", "Pinned benchmark")
            case .beanAndCurveRating5:
                return strings.bi("自动匹配 · 同豆同曲线 5★", "Auto · Bean & curve 5★")
            case .curveRating5:
                return strings.bi("自动匹配 · 同曲线 5★", "Auto · Curve 5★")
            case .beanRating5:
                return strings.bi("自动匹配 · 同豆 5★", "Auto · Bean 5★")
            case .latestRating5:
                return strings.bi("自动匹配 · 最近 5★", "Auto · Latest 5★")
            }
        }()

        activeGhostTrack = GhostShotProjection.project(
            shotId: targetShotId,
            title: title,
            subtitle: subtitle,
            isPinned: selection.isPinned,
            matchTier: selection.matchTier,
            points: samples,
            smoothingPolicy: chartDisplaySmoother
        )
    }

    /// Resolves a read-only `ShotPhysicsCurveReference` for software water-threshold stage estimation.
    func physicsCurveReference(for curveId: String) -> ShotPhysicsCurveReference? {
        if let factory = factoryCurveCatalog?.curve(id: curveId) {
            return ShotPhysicsCurveReference(factoryCurve: factory)
        }
        if let custom = customCurves.first(where: { $0.id == curveId }) {
            return ShotPhysicsCurveReference(customDocument: custom)
        }
        if let item = allCurveLibraryItems.first(where: { $0.id == curveId }) {
            if let factory = item.factoryCurve {
                return ShotPhysicsCurveReference(factoryCurve: factory)
            }
            if let custom = item.customDocument {
                return ShotPhysicsCurveReference(customDocument: custom)
            }
        }
        return nil
    }

    private func persistGhostPreferences(enabled: Bool, pinnedShotId: String?) async throws {
        var entries = (try? await preferencesStore.readEntries(group: .chartDisplay)) ?? [:]
        entries[Self.ghostEnabledPrefKey] = .bool(enabled)
        if let pinnedShotId, !pinnedShotId.isEmpty {
            entries[Self.ghostPinnedShotPrefKey] = .string(pinnedShotId)
        } else {
            entries.removeValue(forKey: Self.ghostPinnedShotPrefKey)
        }
        try await preferencesStore.writeEntries(entries, group: .chartDisplay)
    }
}
