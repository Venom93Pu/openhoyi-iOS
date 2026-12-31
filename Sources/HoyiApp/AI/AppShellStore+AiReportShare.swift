import Foundation
import HoyiAI
import HoyiData
import HoyiPresentation
import HoyiProtocol

// MARK: - AI Report Share & Cross-Branch Associated Reports Bridge

extension AppShellStore {
    /// Resolves all AI reviews and analysis reports associated with `shotId`, seamlessly uniting:
    /// 1. Standalone persisted & iCloud-synced `AiAnalysisReportStore` records (readable even with zero API keys),
    /// 2. Optional externally injected `persistedReports`,
    /// 3. Active HOYI.AI session assistant replies scoped to this exact shot (deduplicated against saved reports),
    /// 4. Automatic 3-line shot review persisted by `ShotReviewAttemptsStore`.
    func associatedAiReports(
        forShotId shotId: String,
        persistedReports: [AiAssociatedReportItem] = []
    ) -> [AiAssociatedReportItem] {
        var collected: [AiAssociatedReportItem] = []
        var seenIds = Set<String>()
        var seenBodies = Set<String>()

        func appendUnique(_ item: AiAssociatedReportItem) {
            let trimmedBody = item.markdownBody.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty,
                  !seenIds.contains(item.id),
                  !seenBodies.contains(trimmedBody) else {
                return
            }
            seenIds.insert(item.id)
            seenBodies.insert(trimmedBody)
            collected.append(item)
        }

        // 1. Standalone persisted & iCloud-synced AI analysis reports from `AiAnalysisReportStore`
        for report in aiAnalysisReports(forShotId: shotId) {
            appendUnique(
                AiAssociatedReportItem(
                    id: report.id,
                    shotId: report.shotId,
                    title: report.title,
                    markdownBody: report.markdownBody,
                    modelLabel: friendlyAiModelLabel(for: report.modelId),
                    createdAtMs: report.updatedAtMs,
                    source: .analysisReport
                )
            )
        }

        // 2. Caller-provided persisted reports (override/supplement hook)
        for item in persistedReports where item.shotId == shotId {
            appendUnique(item)
        }

        // 3. Active HOYI.AI session assistant replies when scoped to this exact shot
        if let coordinator = aiCoordinator, coordinator.activeContextShotId == shotId {
            let modelLabel = resolvedActiveAiModelLabel(coordinator: coordinator)
            let fallbackTitle = language == .chinese ? "HOYI.AI 深度分析" : "HOYI.AI Deep Analysis"
            for msg in coordinator.transcript.reversed() where msg.role == .assistant {
                let body = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else { continue }
                let savedReportId = AiAnalysisReport.reportId(forMessageId: msg.id)
                if seenIds.contains(savedReportId) { continue }
                let title = AiReportMarkdownParser.suggestReportTitle(from: body, fallback: fallbackTitle)
                appendUnique(
                    AiAssociatedReportItem(
                        id: "session-\(msg.id)",
                        shotId: shotId,
                        title: title,
                        markdownBody: body,
                        modelLabel: modelLabel,
                        createdAtMs: msg.createdAtMs,
                        source: .analysisReport
                    )
                )
            }
        }

        // 4. Automatic single-shot review from ShotReviewAttemptsStore
        if let review = shotReviewResult(for: shotId),
           review.status == .ready,
           let rawText = review.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawText.isEmpty {
            let formattedMarkdown = AiReportMarkdownParser.formatAutoShotReviewMarkdown(
                rawText: rawText,
                language: language
            )
            let entryStartedMs = historyEntries.first(where: { $0.id == shotId })?.startedAtMs ?? 0
            let modelLabel: String? = isAiMockMode
                ? (language == .chinese ? "演示点评" : "Demo Review")
                : aiCoordinator?.effectiveShotReviewProfile.name
            appendUnique(
                AiAssociatedReportItem(
                    id: "auto-review-\(shotId)",
                    shotId: shotId,
                    title: language == .chinese ? "AI 自动单杯点评" : "AI Auto Shot Review",
                    markdownBody: formattedMarkdown,
                    modelLabel: modelLabel,
                    createdAtMs: entryStartedMs,
                    source: .autoShotReview
                )
            )
        }

        // Sort: in-depth analysis reports first (newest -> oldest), followed by automatic shot review.
        return collected.sorted { lhs, rhs in
            if lhs.source != rhs.source {
                return lhs.source == .analysisReport
            }
            if lhs.createdAtMs != rhs.createdAtMs {
                return lhs.createdAtMs > rhs.createdAtMs
            }
            return lhs.id < rhs.id
        }
    }

    /// Formats a stored model identifier into a concise user-facing label.
    func friendlyAiModelLabel(for rawModelId: String?) -> String? {
        guard let trimmed = rawModelId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if let curated = AiDeepSeekModel.fromWire(trimmed) {
            return curated.displayName
        }
        return trimmed
    }

    /// Friendly display label for the currently active HOYI.AI model.
    func resolvedActiveAiModelLabel(coordinator: AppAiCoordinator? = nil) -> String? {
        guard let coord = coordinator ?? aiCoordinator else { return nil }
        if coord.isMockMode {
            return language == .chinese ? "HOYI.AI 演示" : "HOYI.AI Demo"
        }
        let profile = coord.activeProfile
        if profile.protocolKind == .deepseekOfficial,
           let curated = AiDeepSeekModel.fromWire(profile.modelId) {
            return curated.displayName
        }
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let modelId = profile.modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        return modelId.isEmpty ? nil : modelId
    }

    /// Canonical builder producing `ShotShareRenderInput` (including `#378` display smoothing,
    /// bean/tasting metadata, recipe QR payload, and optional embedded AI analysis report).
    func buildShotShareRenderInput(
        for entry: ShotHistoryEntry,
        samples: [ShotPoint],
        shopSignature: String?,
        aiReportTitle: String? = nil,
        aiReportMarkdown: String? = nil,
        aiReportModelLabel: String? = nil
    ) -> ShotShareRenderInput {
        let curveItem = allCurveLibraryItems.first(where: { $0.id == entry.curveId })
        let curveName = factoryCurveCatalog?.curve(id: entry.curveId)?.name
            ?? curveItem?.name
            ?? entry.curveId

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let dateDisplayText = formatter.string(
            from: Date(timeIntervalSince1970: Double(entry.startedAtMs) / 1_000.0)
        )

        let summary = ComparisonDifferences.summarize(status: entry.status, points: samples)
        let notes = brewJournalEntries[entry.id]?.notes
        let beanMeta = notes?.beanId.flatMap { beanMetadataSnapshot.beans[$0] }
        let doseText = notes?.doseMg.map { "\(BeanQuantity.formatGrams($0)) g" }
        let yieldText = entry.weightHundredthsGram.map { String(format: "%.1f g", Double($0) / 100.0) }
        let ratioText: String? = {
            guard let doseMg = notes?.doseMg, doseMg > 0,
                  let weightH = entry.weightHundredthsGram, weightH > 0 else {
                return nil
            }
            let ratio = (Double(weightH) / 100.0) / (Double(doseMg) / 1_000.0)
            return String(format: "1:%.1f", ratio)
        }()
        let durationText = entry.elapsedMs.map { String(format: "%.1f s", Double($0) / 1_000.0) }
        let peakPressureText: String? = {
            guard case .value(let tenths) = summary[.pressure] else { return nil }
            return String(format: "%.1f bar", Double(tenths) / 10.0)
        }()
        let waterText: String? = {
            guard case .value(let tenths) = summary[.water] else { return nil }
            return String(format: "%.1f ml", Double(tenths) / 10.0)
        }()
        let temperatureText: String? = {
            guard case .value(let tenths) = summary[.temperature] else { return nil }
            return String(format: "%.1f °C", Double(tenths) / 10.0)
        }()

        let qrPayload: String? = {
            if let doc = curveItem?.customDocument {
                return try? CurveShareCodec.encodeShareUrl(doc)
            }
            if let seq = curveItem?.sequenceDocument {
                return try? CurveShareCodec.encodeShareUrl(seq)
            }
            return nil
        }()

        let posterSamples = Self.smoothedPosterSamples(samples, using: chartDisplaySmoother)
        let trimmedSig = shopSignature?.trimmingCharacters(in: .whitespacesAndNewlines)

        return ShotShareRenderInput(
            curveName: curveName,
            dateText: dateDisplayText,
            status: entry.status == .unknown ? (language == .chinese ? "结果未确认" : "Unconfirmed") : nil,
            doseText: doseText,
            yieldText: yieldText,
            ratioText: ratioText,
            durationText: durationText,
            peakPressureText: peakPressureText,
            waterText: waterText,
            temperatureText: temperatureText,
            samples: posterSamples,
            beanName: notes?.beanName,
            roaster: beanMeta?.roaster.isEmpty == false ? beanMeta?.roaster : nil,
            flavorNotes: beanMeta?.flavorNotes.isEmpty == false ? beanMeta?.flavorNotes : nil,
            tastingNote: notes?.taste.isEmpty == false ? notes?.taste : nil,
            grindSetting: notes?.grind.isEmpty == false ? notes?.grind : nil,
            rating: notes?.rating,
            shopSignature: (trimmedSig?.isEmpty == false) ? trimmedSig : nil,
            qrPayload: qrPayload,
            language: language,
            aiReportTitle: aiReportTitle,
            aiReportMarkdown: aiReportMarkdown,
            aiReportModelLabel: aiReportModelLabel
        )
    }

    nonisolated static func smoothedPosterSamples(
        _ rawSamples: [ShotPoint],
        using smoother: any ChartDisplaySmoothingPolicy
    ) -> [ShotPoint] {
        guard smoother.isEnabled, rawSamples.count >= 3 else { return rawSamples }
        let sorted = rawSamples.filter { $0.elapsedMs >= 0 }.sorted { $0.elapsedMs < $1.elapsedMs }
        guard sorted.count >= 3 else { return rawSamples }

        let validTempRangeC: ClosedRange<Double> = 40.0...120.0
        let maxGapMs: Int64 = LiveChartProjection.maxGapMs

        func smoothChannel(
            metric: LiveChartMetric,
            extract: (ShotPoint) -> Double?
        ) -> [Int: Double] {
            var smoothedByIndex: [Int: Double] = [:]
            var segIndices: [Int] = []
            var segValues: [ChartValue] = []
            var prevMs: Int64?

            func flush() {
                defer {
                    segIndices.removeAll(keepingCapacity: true)
                    segValues.removeAll(keepingCapacity: true)
                }
                guard !segValues.isEmpty else { return }
                let smoothed = smoother.smoothStaticSegment(segValues, metric: metric, decimate: false)
                guard smoothed.count == segIndices.count else { return }
                for (offset, idx) in segIndices.enumerated() {
                    smoothedByIndex[idx] = smoothed[offset].value
                }
            }

            for (idx, pt) in sorted.enumerated() {
                guard let val = extract(pt), val.isFinite else {
                    flush()
                    prevMs = nil
                    continue
                }
                if let prior = prevMs, pt.elapsedMs - prior > maxGapMs {
                    flush()
                }
                segIndices.append(idx)
                segValues.append(ChartValue(elapsedMs: pt.elapsedMs, value: val))
                prevMs = pt.elapsedMs
            }
            flush()
            return smoothedByIndex
        }

        let pressureMap = smoothChannel(metric: .pressure) { $0.chartPressureBar.flatMap { $0 >= 0 ? $0 : nil } }
        let waterFlowMap = smoothChannel(metric: .waterFlow) { $0.chartWaterFlowMlPerSecond }
        let scaleFlowMap = smoothChannel(metric: .flow) { $0.scaleFlowHundredths.map { Double($0) / 100.0 } }
        let weightMap = smoothChannel(metric: .weight) { $0.weightHundredthsGram.map { Double($0) / 100.0 } }
        let tempMap = smoothChannel(metric: .temperature) {
            let t = $0.displayTemperatureC
            return validTempRangeC.contains(t) ? t : nil
        }

        return sorted.enumerated().map { idx, pt in
            let pTenths = pressureMap[idx].map { max(0, Int(($0 * 10.0).rounded())) } ?? pt.pressureTenthsBar
            let wfTenths = waterFlowMap[idx].map { max(0, Int(($0 * 10.0).rounded())) } ?? pt.machineFlowTenthsMlPerSecond
            let sfHundredths = scaleFlowMap[idx].map { Int(($0 * 100.0).rounded()) } ?? pt.scaleFlowHundredths
            let wHundredths = weightMap[idx].map { Int(($0 * 100.0).rounded()) } ?? pt.weightHundredthsGram
            let smoothedTemp = tempMap[idx]
            let tempHundredths = smoothedTemp.map { Int(($0 * 100.0).rounded()) } ?? pt.temperatureHundredthsC
            let compensation = smoothedTemp != nil ? nil : pt.brewCompensationTenthsC

            return ShotPoint(
                elapsedMs: pt.elapsedMs,
                pressureTenthsBar: pTenths,
                machineFlowTenthsMlPerSecond: wfTenths,
                waterTenthsMl: pt.waterTenthsMl,
                temperatureHundredthsC: tempHundredths,
                weightHundredthsGram: wHundredths,
                scaleFlowHundredths: sfHundredths,
                brewing: pt.brewing,
                statusBits: pt.statusBits,
                beverageHundredthsGram: pt.beverageHundredthsGram,
                beverageSource: pt.beverageSource,
                beverageSegmentId: pt.beverageSegmentId,
                brewCompensationTenthsC: compensation,
                leverOpeningPercent: pt.leverOpeningPercent
            )
        }
    }
}
