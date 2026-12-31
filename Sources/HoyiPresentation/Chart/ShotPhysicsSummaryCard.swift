import Foundation
import HoyiData

/// Semantic tone for physics diagnostic summary tiles and channeling badges.
public enum ShotPhysicsBadgeTone: String, Equatable, Sendable {
    case neutral
    case positive
    case warning
    case muted
}

/// Single formatted KPI cell inside the history single-shot physics diagnostics summary card.
/// Missing or scale-absent metrics always render `"—"` honestly without fabrication.
public struct ShotPhysicsMetricTileModel: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let valueText: String
    public let footnote: String?
    public let tone: ShotPhysicsBadgeTone

    public init(
        id: String,
        title: String,
        valueText: String,
        footnote: String? = nil,
        tone: ShotPhysicsBadgeTone = .neutral
    ) {
        self.id = id
        self.title = title
        self.valueText = valueText
        self.footnote = footnote
        self.tone = tone
    }
}

/// Formatted software-estimated stage row inside the physics diagnostics summary card.
public struct ShotPhysicsStageRowModel: Equatable, Identifiable, Sendable {
    public let stageIndex: Int
    public let modeLabel: String
    public let targetText: String
    public let thresholdText: String
    public let windowText: String
    public let meanPressureText: String
    public let meanFlowText: String
    public let meanTempText: String
    public let sampleCount: Int

    public var id: Int { stageIndex }

    public init(
        stageIndex: Int,
        modeLabel: String,
        targetText: String,
        thresholdText: String,
        windowText: String,
        meanPressureText: String,
        meanFlowText: String,
        meanTempText: String,
        sampleCount: Int
    ) {
        self.stageIndex = stageIndex
        self.modeLabel = modeLabel
        self.targetText = targetText
        self.thresholdText = thresholdText
        self.windowText = windowText
        self.meanPressureText = meanPressureText
        self.meanFlowText = meanFlowText
        self.meanTempText = meanTempText
        self.sampleCount = sampleCount
    }
}

/// Chart overlay projection for puck resistance `R(t)` and conductance derivative `dC/dt`,
/// plus zero-interpolation scrub lookup for `HorizontalChartScrubOverlay`.
public struct ShotPhysicsOverlayProjection: Equatable, Sendable {
    public struct SpikeMarker: Equatable, Identifiable, Sendable {
        public let elapsedMs: Int64
        public let resistanceBarPerMlS: Double?
        public let conductanceDerivative: Double

        public var id: Int64 { elapsedMs }
        public var elapsedSeconds: Double { Double(elapsedMs) / 1_000.0 }

        public init(
            elapsedMs: Int64,
            resistanceBarPerMlS: Double?,
            conductanceDerivative: Double
        ) {
            self.elapsedMs = elapsedMs
            self.resistanceBarPerMlS = resistanceBarPerMlS
            self.conductanceDerivative = conductanceDerivative
        }
    }

    public struct ScrubReadout: Equatable, Sendable {
        public let pointIndex: Int
        public let elapsedMs: Int64
        public let smoothedPressureBar: Double
        public let smoothedWaterFlowMlPerSec: Double
        public let inEffectiveZone: Bool
        public let puckResistanceBarPerMlS: Double?
        public let conductanceMlSPerBar: Double?
        public let conductanceDerivative: Double?
        public let isChannelSpike: Bool

        public var elapsedSeconds: Double { Double(elapsedMs) / 1_000.0 }

        public init(
            pointIndex: Int,
            elapsedMs: Int64,
            smoothedPressureBar: Double,
            smoothedWaterFlowMlPerSec: Double,
            inEffectiveZone: Bool,
            puckResistanceBarPerMlS: Double?,
            conductanceMlSPerBar: Double?,
            conductanceDerivative: Double?,
            isChannelSpike: Bool
        ) {
            self.pointIndex = pointIndex
            self.elapsedMs = elapsedMs
            self.smoothedPressureBar = smoothedPressureBar
            self.smoothedWaterFlowMlPerSec = smoothedWaterFlowMlPerSec
            self.inEffectiveZone = inEffectiveZone
            self.puckResistanceBarPerMlS = puckResistanceBarPerMlS
            self.conductanceMlSPerBar = conductanceMlSPerBar
            self.conductanceDerivative = conductanceDerivative
            self.isChannelSpike = isChannelSpike
        }
    }

    public let series: [ShotPhysicsSeriesPoint]
    public let resistanceSegments: [[ChartValue]]
    public let conductanceDerivativeSegments: [[ChartValue]]
    public let spikeMarkers: [SpikeMarker]
    public let resistanceRange: ChartRange
    public let derivativeRange: ChartRange
    public let timeStartMs: Int64
    public let timeEndMs: Int64

    public var hasDiagnosticCurves: Bool {
        !resistanceSegments.isEmpty || !conductanceDerivativeSegments.isEmpty
    }

    public init(
        series: [ShotPhysicsSeriesPoint],
        resistanceSegments: [[ChartValue]],
        conductanceDerivativeSegments: [[ChartValue]],
        spikeMarkers: [SpikeMarker],
        resistanceRange: ChartRange,
        derivativeRange: ChartRange,
        timeStartMs: Int64,
        timeEndMs: Int64
    ) {
        self.series = series
        self.resistanceSegments = resistanceSegments
        self.conductanceDerivativeSegments = conductanceDerivativeSegments
        self.spikeMarkers = spikeMarkers
        self.resistanceRange = resistanceRange
        self.derivativeRange = derivativeRange
        self.timeStartMs = timeStartMs
        self.timeEndMs = timeEndMs
    }

    public static func build(from analysis: ShotPhysicsAnalysis) -> ShotPhysicsOverlayProjection {
        let series = analysis.series
        let maxGapMs = ShotPhysicsDiagnostics.continuousGapMaxMs

        var rSegs: [[ChartValue]] = []
        var activeR: [ChartValue] = []
        var prevRMs: Int64?

        var dSegs: [[ChartValue]] = []
        var activeD: [ChartValue] = []
        var prevDMs: Int64?

        var spikes: [SpikeMarker] = []
        var maxR = 0.0
        var maxAbsD = 0.0

        for pt in series {
            if let r = pt.puckResistanceBarPerMlS, r.isFinite {
                if let prev = prevRMs, pt.elapsedMs - prev > maxGapMs, !activeR.isEmpty {
                    rSegs.append(activeR)
                    activeR.removeAll(keepingCapacity: true)
                }
                activeR.append(ChartValue(elapsedMs: pt.elapsedMs, value: r))
                prevRMs = pt.elapsedMs
                maxR = max(maxR, r)
            } else {
                if !activeR.isEmpty {
                    rSegs.append(activeR)
                    activeR.removeAll(keepingCapacity: true)
                }
                prevRMs = nil
            }

            if let d = pt.conductanceDerivative, d.isFinite {
                if let prev = prevDMs, pt.elapsedMs - prev > maxGapMs, !activeD.isEmpty {
                    dSegs.append(activeD)
                    activeD.removeAll(keepingCapacity: true)
                }
                activeD.append(ChartValue(elapsedMs: pt.elapsedMs, value: d))
                prevDMs = pt.elapsedMs
                maxAbsD = max(maxAbsD, abs(d))
                if pt.isChannelSpike {
                    spikes.append(
                        SpikeMarker(
                            elapsedMs: pt.elapsedMs,
                            resistanceBarPerMlS: pt.puckResistanceBarPerMlS,
                            conductanceDerivative: d
                        )
                    )
                }
            } else {
                if !activeD.isEmpty {
                    dSegs.append(activeD)
                    activeD.removeAll(keepingCapacity: true)
                }
                prevDMs = nil
            }
        }
        if !activeR.isEmpty { rSegs.append(activeR) }
        if !activeD.isEmpty { dSegs.append(activeD) }

        let rHigh = min(
            ShotPhysicsDiagnostics.maxPuckResistanceBarPerMlS,
            max(12.0, ceil((maxR * 1.15) / 3.0) * 3.0)
        )
        let dBound = min(
            2.0,
            max(0.30, ceil((maxAbsD * 1.25) * 10.0) / 10.0)
        )

        let maxElapsed = series.last?.elapsedMs ?? 0
        let timeEndMs = ChartAxisScale.timeAxis(
            timeEndMs: max(10_000, maxElapsed),
            roundUp: true
        ).endMs

        return ShotPhysicsOverlayProjection(
            series: series,
            resistanceSegments: rSegs,
            conductanceDerivativeSegments: dSegs,
            spikeMarkers: spikes,
            resistanceRange: ChartRange(low: 0.0, high: rHigh),
            derivativeRange: ChartRange(low: -dBound, high: dBound),
            timeStartMs: 0,
            timeEndMs: timeEndMs
        )
    }

    /// Snaps `rawTimeMs` to the nearest observed series point without interpolating values.
    public func scrubReadout(near rawTimeMs: Int64) -> ScrubReadout? {
        guard !series.isEmpty else { return nil }
        var lo = 0
        var hi = series.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if series[mid].elapsedMs < rawTimeMs {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let bestIndex: Int
        if lo > 0 {
            let currDist = abs(series[lo].elapsedMs - rawTimeMs)
            let prevDist = abs(series[lo - 1].elapsedMs - rawTimeMs)
            bestIndex = prevDist <= currDist ? (lo - 1) : lo
        } else {
            bestIndex = lo
        }
        let pt = series[bestIndex]
        return ScrubReadout(
            pointIndex: bestIndex,
            elapsedMs: pt.elapsedMs,
            smoothedPressureBar: pt.smoothedPressureBar,
            smoothedWaterFlowMlPerSec: pt.smoothedWaterFlowMlPerSec,
            inEffectiveZone: pt.inEffectiveZone,
            puckResistanceBarPerMlS: pt.puckResistanceBarPerMlS,
            conductanceMlSPerBar: pt.conductanceMlSPerBar,
            conductanceDerivative: pt.conductanceDerivative,
            isChannelSpike: pt.isChannelSpike
        )
    }
}

/// Complete presentation model for the collapsible single-shot Physics Diagnostics Summary Card.
public struct ShotPhysicsSummaryCardModel: Equatable, Sendable {
    public static let missingPlaceholder = "—"

    public let headlineTitle: String
    public let channelBadgeText: String
    public let channelBadgeTone: ShotPhysicsBadgeTone
    public let tiles: [ShotPhysicsMetricTileModel]
    public let stageRows: [ShotPhysicsStageRowModel]
    public let stageTableNotice: String
    public let methodologyFootnote: String
    public let hasScaleEvidence: Bool
    public let hasEffectiveData: Bool
    public let overlay: ShotPhysicsOverlayProjection

    public init(
        headlineTitle: String,
        channelBadgeText: String,
        channelBadgeTone: ShotPhysicsBadgeTone,
        tiles: [ShotPhysicsMetricTileModel],
        stageRows: [ShotPhysicsStageRowModel],
        stageTableNotice: String,
        methodologyFootnote: String,
        hasScaleEvidence: Bool,
        hasEffectiveData: Bool,
        overlay: ShotPhysicsOverlayProjection
    ) {
        self.headlineTitle = headlineTitle
        self.channelBadgeText = channelBadgeText
        self.channelBadgeTone = channelBadgeTone
        self.tiles = tiles
        self.stageRows = stageRows
        self.stageTableNotice = stageTableNotice
        self.methodologyFootnote = methodologyFootnote
        self.hasScaleEvidence = hasScaleEvidence
        self.hasEffectiveData = hasEffectiveData
        self.overlay = overlay
    }

    public static func build(
        analysis: ShotPhysicsAnalysis,
        localeIsZh: Bool
    ) -> ShotPhysicsSummaryCardModel {
        let s = analysis.summary
        let dash = missingPlaceholder
        let hasEffective = s.effectiveSampleCount > 0

        let channelBadgeText: String
        let channelBadgeTone: ShotPhysicsBadgeTone
        if !hasEffective {
            channelBadgeText = localeIsZh ? "有效萃取样本不足" : "Insufficient effective-zone samples"
            channelBadgeTone = .muted
        } else if s.transientChannelSpikeCount == 0 {
            channelBadgeText = localeIsZh ? "未检出瞬态通道尖峰" : "No transient channeling spikes"
            channelBadgeTone = .positive
        } else if let peak = s.peakChannelSpikeSeconds {
            let peakStr = String(format: "%.1fs", peak)
            channelBadgeText = localeIsZh
                ? "检出 \(s.transientChannelSpikeCount) 次通道尖峰（峰值 @ \(peakStr)）"
                : "\(s.transientChannelSpikeCount) transient spike\(s.transientChannelSpikeCount == 1 ? "" : "s") (peak @ \(peakStr))"
            channelBadgeTone = .warning
        } else {
            channelBadgeText = localeIsZh
                ? "检出 \(s.transientChannelSpikeCount) 次瞬态通道尖峰"
                : "\(s.transientChannelSpikeCount) transient spike\(s.transientChannelSpikeCount == 1 ? "" : "s")"
            channelBadgeTone = .warning
        }

        let firstDripText = s.firstDripSeconds.map { String(format: "%.1f s", $0) } ?? dash
        let retentionText = s.machinePlusPuckRetentionMl.map { String(format: "%.1f mL", $0) } ?? dash
        let meanRText = s.meanPuckResistance.map { String(format: "%.2f", $0) } ?? dash
        let slopeRText = s.resistanceSlopePerSec.map { String(format: "%+.3f/s", $0) } ?? dash
        let tempMeanText = s.steadyStateTempMeanC.map { String(format: "%.1f °C", $0) } ?? dash
        let tempDriftText = s.steadyStateTempDriftC.map { String(format: "%+.2f °C", $0) } ?? dash

        let scaleAbsenceNote = s.hasScaleNetBeverageEvidence
            ? nil
            : (localeIsZh ? "需连秤净液重" : "Requires scale net weight")

        let tiles: [ShotPhysicsMetricTileModel] = [
            ShotPhysicsMetricTileModel(
                id: "first_drip",
                title: localeIsZh ? "首滴时间" : "First Drip",
                valueText: firstDripText,
                footnote: scaleAbsenceNote,
                tone: s.firstDripSeconds != nil ? .neutral : .muted
            ),
            ShotPhysicsMetricTileModel(
                id: "retention_trend",
                title: localeIsZh ? "管路+粉饼滞留趋势" : "Plumbing + Puck Retention",
                valueText: retentionText,
                footnote: s.machinePlusPuckRetentionMl != nil
                    ? (localeIsZh ? "max(进水)−终液重" : "max(V_in) − net yield")
                    : scaleAbsenceNote,
                tone: s.machinePlusPuckRetentionMl != nil ? .neutral : .muted
            ),
            ShotPhysicsMetricTileModel(
                id: "mean_resistance",
                title: localeIsZh ? "均粉饼阻力 R" : "Mean Resistance R",
                valueText: meanRText,
                footnote: s.meanPuckResistance != nil ? "bar/(mL/s)" : nil,
                tone: s.meanPuckResistance != nil ? .neutral : .muted
            ),
            ShotPhysicsMetricTileModel(
                id: "resistance_slope",
                title: localeIsZh ? "稳态阻力斜率" : "Resistance Slope",
                valueText: slopeRText,
                footnote: s.resistanceSlopePerSec.map { slope in
                    if slope < -0.08 {
                        return localeIsZh ? "侵蚀较快" : "Fast erosion"
                    } else if slope > 0.05 {
                        return localeIsZh ? "细粉堵塞趋势" : "Fines migration"
                    }
                    return localeIsZh ? "侵蚀平稳" : "Steady erosion"
                },
                tone: {
                    guard let slope = s.resistanceSlopePerSec else { return .muted }
                    return slope < -0.12 ? .warning : .neutral
                }()
            ),
            ShotPhysicsMetricTileModel(
                id: "steady_temp",
                title: localeIsZh ? "稳态均温" : "Steady Temp",
                valueText: tempMeanText,
                footnote: s.steadyStateTempDriftC != nil
                    ? (localeIsZh ? "漂移 \(tempDriftText)" : "Drift \(tempDriftText)")
                    : nil,
                tone: {
                    guard let drift = s.steadyStateTempDriftC else { return .muted }
                    return abs(drift) >= 1.5 ? .warning : .neutral
                }()
            ),
            ShotPhysicsMetricTileModel(
                id: "channel_spikes",
                title: localeIsZh ? "瞬态通道尖峰" : "Channel Spikes",
                valueText: hasEffective ? "\(s.transientChannelSpikeCount)" : dash,
                footnote: s.peakChannelSpikeSeconds.map {
                    localeIsZh
                        ? String(format: "峰值 @ %.1fs", $0)
                        : String(format: "Peak @ %.1fs", $0)
                },
                tone: !hasEffective ? .muted : (s.transientChannelSpikeCount > 0 ? .warning : .positive)
            ),
        ]

        let stageRows: [ShotPhysicsStageRowModel] = s.estimatedStageTransitions.map { item in
            let isFlow = item.controlMode == "flow"
            let modeLabel = isFlow
                ? (localeIsZh ? "限流" : "Flow")
                : (localeIsZh ? "限压" : "Press.")
            let targetText = isFlow
                ? String(format: "%.1f mL/s", item.targetValue)
                : String(format: "%.1f bar", item.targetValue)
            let thresholdText = String(format: "%.0f mL", item.thresholdWaterMl)
            let windowText = String(format: "%.1f–%.1fs", item.startSeconds, item.endSeconds)
            let pText = item.meanPressureBar.map { String(format: "%.1f bar", $0) } ?? dash
            let qText = item.meanWaterFlowMlPerSec.map { String(format: "%.1f mL/s", $0) } ?? dash
            let tText = item.meanTemperatureC.map { String(format: "%.1f °C", $0) } ?? dash
            return ShotPhysicsStageRowModel(
                stageIndex: item.stageIndex,
                modeLabel: modeLabel,
                targetText: targetText,
                thresholdText: thresholdText,
                windowText: windowText,
                meanPressureText: pText,
                meanFlowText: qText,
                meanTempText: tText,
                sampleCount: item.sampleCount
            )
        }

        let stageTableNotice = localeIsZh
            ? "注：以下各段起止时刻依据累计进水量与配方水量门槛纯软件反推估算，非机器硬件段切事件。"
            : "Note: Stage windows are software-estimated from cumulative water volume thresholds, not hardware stage events."

        let methodologyFootnote = localeIsZh
            ? "基于 0x80（0.1 bar / 0.1 mL/s 步进）居中 Savitzky-Golay 平滑，仅在主萃取有效区（P ≥ 1.5 bar 且进水 ≥ 0.3 mL/s）计算阻力与 dC/dt；滞留趋势包含机内管路与粉饼总滞留。"
            : "Smoothed via centered Savitzky-Golay on 0x80 0.1-step telemetry inside the effective zone (P ≥ 1.5 bar, Q_in ≥ 0.3 mL/s); retention reflects combined machine-plumbing + puck trend."

        return ShotPhysicsSummaryCardModel(
            headlineTitle: localeIsZh ? "粉饼物理诊断" : "Puck Physics Diagnostics",
            channelBadgeText: channelBadgeText,
            channelBadgeTone: channelBadgeTone,
            tiles: tiles,
            stageRows: stageRows,
            stageTableNotice: stageTableNotice,
            methodologyFootnote: methodologyFootnote,
            hasScaleEvidence: s.hasScaleNetBeverageEvidence,
            hasEffectiveData: hasEffective,
            overlay: ShotPhysicsOverlayProjection.build(from: analysis)
        )
    }
}
