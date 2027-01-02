@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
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

    // MARK: - Bottomless Shot Video Keyframes for AI Long Poster

    /// Returns `true` when `shotId` has a locally ready `.mp4` bottomless clip on disk.
    func hasReadyShotVideo(forShotId shotId: String) -> Bool {
        guard let record = mediaRecord(forShotId: shotId),
              record.transferState == .ready,
              let videoURL = shotVideoFileURL(forShotId: shotId) else {
            return false
        }
        return FileManager.default.fileExists(atPath: videoURL.path)
    }

    /// Stable signature of a shot's locally ready video clip (including calibration & display rotation)
    /// used by share workbenches to invalidate cached keyframes when clip state changes.
    func readyShotVideoSignature(forShotId shotId: String) -> String? {
        guard let record = mediaRecord(forShotId: shotId),
              record.transferState == .ready,
              let videoURL = shotVideoFileURL(forShotId: shotId),
              FileManager.default.fileExists(atPath: videoURL.path) else {
            return nil
        }
        return "\(record.sha256)|\(record.calibrationState.rawValue)|\(record.effectiveVideoStartOffsetMs)|\(record.displayRotationDegrees)"
    }

    /// Extracts up to `maxCount` (default 4) upright-oriented bottomless extraction video keyframes
    /// for embedding into the 1080px AI report long poster.
    ///
    /// Honesty contract:
    /// - When the clip timeline is `.calibrated`, extracts moments from `[reportText]`, puck physics,
    ///   and stage markers via `ShotReviewMomentExtractor` and selects up to `maxCount` frames via
    ///   `AiReportPosterKeyframeSpec.selectPosterKeyframes`.
    /// - When the clip timeline is `.uncalibrated`, samples evenly across `[15%, 40%, 65%, 85%]` of
    ///   the clip duration with `V+XX.Xs` badges (`isAnomaly: false`) and NEVER fabricates shot seconds.
    func extractPosterShotVideoKeyframes(
        shotId: String,
        reportText: String,
        maxCount: Int = 4,
        isChinese: Bool,
        samples providedSamples: [ShotPoint]? = nil,
        physicsSummary providedPhysicsSummary: ShotPhysicsSummary? = nil
    ) async -> [AiReportPosterKeyframeImage] {
        guard maxCount > 0,
              let record = mediaRecord(forShotId: shotId),
              record.transferState == .ready,
              let videoURL = shotVideoFileURL(forShotId: shotId),
              FileManager.default.fileExists(atPath: videoURL.path) else {
            return []
        }

        let isTimelineCalibrated = (record.calibrationState == .calibrated)
        let recordClipDurationMs = record.durationMs
        let effectiveVideoStartOffsetMs = record.effectiveVideoStartOffsetMs
        let displayRotationDegrees = record.displayRotationDegrees

        let resolvedPhysicsSummary: ShotPhysicsSummary?
        let resolvedStageMarkers: [ShotStageMarker]
        let resolvedShotDurationMs: Int64

        if isTimelineCalibrated {
            let samples: [ShotPoint]
            if let providedSamples, !providedSamples.isEmpty {
                samples = providedSamples
            } else {
                samples = await loadShotSamples(shotId: shotId)
            }
            if Task.isCancelled { return [] }

            if let providedPhysicsSummary {
                resolvedPhysicsSummary = providedPhysicsSummary
            } else if !samples.isEmpty, let entry = historyEntries.first(where: { $0.id == shotId }) {
                resolvedPhysicsSummary = ShotPhysicsDiagnostics.analyze(
                    points: samples,
                    curve: physicsCurveReference(for: entry.curveId)
                ).summary
            } else {
                resolvedPhysicsSummary = nil
            }

            resolvedStageMarkers = await loadStageMarkers(forShotId: shotId)
            if Task.isCancelled { return [] }

            if let entry = historyEntries.first(where: { $0.id == shotId }),
               let elapsed = entry.elapsedMs, elapsed > 0 {
                resolvedShotDurationMs = elapsed
            } else {
                resolvedShotDurationMs = samples.map(\.elapsedMs).max() ?? 0
            }
        } else {
            resolvedPhysicsSummary = nil
            resolvedStageMarkers = []
            resolvedShotDurationMs = 0
        }

        return await Self.extractPosterKeyframesOnWorker(
            videoURL: videoURL,
            recordClipDurationMs: recordClipDurationMs,
            effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs,
            isTimelineCalibrated: isTimelineCalibrated,
            displayRotationDegrees: displayRotationDegrees,
            reportText: reportText,
            shotDurationMs: resolvedShotDurationMs,
            physicsSummary: resolvedPhysicsSummary,
            stageMarkers: resolvedStageMarkers,
            maxCount: maxCount,
            isChinese: isChinese
        )
    }

    private nonisolated static func extractPosterKeyframesOnWorker(
        videoURL: URL,
        recordClipDurationMs: Int64,
        effectiveVideoStartOffsetMs: Int64,
        isTimelineCalibrated: Bool,
        displayRotationDegrees: Int,
        reportText: String,
        shotDurationMs: Int64,
        physicsSummary: ShotPhysicsSummary?,
        stageMarkers: [ShotStageMarker],
        maxCount: Int,
        isChinese: Bool
    ) async -> [AiReportPosterKeyframeImage] {
        guard !Task.isCancelled else { return [] }
        let asset = AVURLAsset(url: videoURL)
        guard let assetDuration = try? await asset.load(.duration) else {
            return []
        }
        let durationSeconds = CMTimeGetSeconds(assetDuration)
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            return []
        }

        let assetDurationMs = Int64((durationSeconds * 1_000.0).rounded(.down))
        guard assetDurationMs > 0 else { return [] }

        let effectiveClipDurationMs = recordClipDurationMs > 0 ? recordClipDurationMs : assetDurationMs
        let boundedClipSpanMs = min(effectiveClipDurationMs, assetDurationMs)

        let targets: [PosterKeyframeDecodeTarget]
        if isTimelineCalibrated {
            let moments = ShotReviewMomentExtractor.extractMoments(
                fromTexts: [reportText],
                shotDurationMs: shotDurationMs,
                clipDurationMs: effectiveClipDurationMs,
                effectiveVideoStartOffsetMs: effectiveVideoStartOffsetMs,
                isTimelineCalibrated: true,
                physicsSummary: physicsSummary,
                stageMarkers: stageMarkers,
                maxCount: max(maxCount, 6),
                isChinese: isChinese
            )
            let specs = AiReportPosterKeyframeSpec.selectPosterKeyframes(
                from: moments,
                maxCount: maxCount
            )
            if !specs.isEmpty {
                targets = specs.map { spec in
                    PosterKeyframeDecodeTarget(
                        videoTimeMs: spec.videoTimeMs,
                        badgeText: spec.badgeText,
                        isAnomaly: spec.isAnomaly
                    )
                }
            } else {
                targets = evenlySpacedFallbackTargets(
                    clipDurationMs: boundedClipSpanMs,
                    maxCount: maxCount,
                    calibratedOffsetMs: effectiveVideoStartOffsetMs,
                    shotDurationMs: shotDurationMs
                )
            }
        } else {
            targets = evenlySpacedFallbackTargets(
                clipDurationMs: boundedClipSpanMs,
                maxCount: maxCount,
                calibratedOffsetMs: nil,
                shotDurationMs: 0
            )
        }

        guard !targets.isEmpty, !Task.isCancelled else { return [] }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let tolerance = CMTime(seconds: 0.15, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        generator.maximumSize = CGSize(width: 720, height: 720)

        let maxSeekMs = max(Int64(0), assetDurationMs - 33)
        let normalizedRotation = ShotMediaRecord.normalizedDisplayRotationDegrees(displayRotationDegrees)

        var results: [AiReportPosterKeyframeImage] = []
        results.reserveCapacity(targets.count)

        for target in targets {
            guard !Task.isCancelled else { return [] }
            let clampedMs = max(Int64(0), min(maxSeekMs, target.videoTimeMs))
            let requestTime = CMTime(value: clampedMs, timescale: 1_000)

            let decodedImage: CGImage?
            if let primary = try? await generator.image(at: requestTime) {
                decodedImage = primary.image
            } else if clampedMs > 0 {
                let fallbackTime = CMTime(value: max(Int64(0), clampedMs - 200), timescale: 1_000)
                decodedImage = (try? await generator.image(at: fallbackTime))?.image
            } else {
                decodedImage = nil
            }

            guard let rawCG = decodedImage else { continue }
            let upright = ShotVideoContactSheetRenderer.rotateImageClockwiseIfNeeded(
                rawCG,
                degrees: normalizedRotation
            )
            results.append(
                AiReportPosterKeyframeImage(
                    cgImage: upright,
                    badgeText: target.badgeText,
                    isAnomaly: target.isAnomaly
                )
            )
        }

        return results
    }

    private nonisolated static func evenlySpacedFallbackTargets(
        clipDurationMs: Int64,
        maxCount: Int,
        calibratedOffsetMs: Int64?,
        shotDurationMs: Int64
    ) -> [PosterKeyframeDecodeTarget] {
        guard clipDurationMs > 0, maxCount > 0 else { return [] }
        let fractions: [Double]
        switch min(4, maxCount) {
        case 1:
            fractions = [0.50]
        case 2:
            fractions = [0.30, 0.70]
        case 3:
            fractions = [0.15, 0.50, 0.85]
        default:
            fractions = [0.15, 0.40, 0.65, 0.85]
        }

        let posix = Locale(identifier: "en_US_POSIX")
        var targets: [PosterKeyframeDecodeTarget] = []
        var seenVideoTimes = Set<Int64>()
        targets.reserveCapacity(fractions.count)

        for fraction in fractions {
            let videoMs = max(Int64(0), min(clipDurationMs, Int64((Double(clipDurationMs) * fraction).rounded())))
            guard seenVideoTimes.insert(videoMs).inserted else { continue }

            let badge: String
            if let offsetMs = calibratedOffsetMs {
                let shotMs = offsetMs + videoMs
                if shotMs >= 0 && (shotDurationMs <= 0 || shotMs <= shotDurationMs) {
                    badge = String(format: "%.1fs", locale: posix, Double(shotMs) / 1_000.0)
                } else {
                    badge = String(format: "V+%.1fs", locale: posix, Double(videoMs) / 1_000.0)
                }
            } else {
                badge = String(format: "V+%.1fs", locale: posix, Double(videoMs) / 1_000.0)
            }

            targets.append(
                PosterKeyframeDecodeTarget(
                    videoTimeMs: videoMs,
                    badgeText: badge,
                    isAnomaly: false
                )
            )
        }
        return targets
    }
}

private struct PosterKeyframeDecodeTarget: Sendable {
    let videoTimeMs: Int64
    let badgeText: String
    let isAnomaly: Bool
}
