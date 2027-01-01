import Foundation
import HoyiData

/// Validated strict 3-slot automatic shot review (`good`, `deviation`, `nextCup`).
public struct ShotReviewThreeSlot: Equatable, Hashable, Sendable {
    public let good: String
    public let deviation: String
    public let nextCup: String
    public let joinedText: String

    public init(good: String, deviation: String, nextCup: String, joinedText: String) {
        self.good = good
        self.deviation = deviation
        self.nextCup = nextCup
        self.joinedText = joinedText
    }
}

/// Measured-telemetry-only wire payload sent to the active/designated model for automatic 3-line shot review.
/// Strictly contains ZERO user notes, bean names, dose, curve names, shot IDs, timestamps, or lever opening data.
public struct ShotReviewWirePayload: Equatable, Sendable, CustomStringConvertible {
    public let jsonString: String
    public let thinnedPointCount: Int
    public let originalPointCount: Int
    public let systemPrompt: String
    public let userPrompt: String

    public init(
        jsonString: String,
        thinnedPointCount: Int,
        originalPointCount: Int,
        systemPrompt: String,
        userPrompt: String
    ) {
        self.jsonString = jsonString
        self.thinnedPointCount = thinnedPointCount
        self.originalPointCount = originalPointCount
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
    }

    public var description: String {
        "ShotReviewWirePayload(points=\(thinnedPointCount)/\(originalPointCount), bytes=\(jsonString.utf8.count))"
    }
}

/// Pure eligibility, non-interpolated thinning (`<= 96` measured points), zero-PII wire encoding,
/// and strict 3-slot JSON parsing for multi-provider automatic shot reviews.
public enum ShotReviewWire {
    public static let maxPoints = 96
    public static let maxSlotChars = ShotReviewAttemptsStore.maxSlotChars // 115
    public static let maxTotalChars = ShotReviewAttemptsStore.maxResponseChars // 360

    private static let requiredKeys: Set<String> = ["good", "deviation", "nextCup"]

    public static let systemPrompt: String = systemPrompt(localeIsZh: false)

    /// Returns the strict 3-slot automatic shot review system prompt aligned with the app's UI language.
    public static func systemPrompt(localeIsZh: Bool) -> String {
        systemPrompt(
            localeIsZh: localeIsZh,
            includesVisualContactSheet: false,
            visualTimelineCalibrated: true
        )
    }

    /// Returns the strict 3-slot automatic shot review system prompt with optional bottomless-portafilter
    /// contact-sheet guidance aligned with the app's UI language.
    public static func systemPrompt(
        localeIsZh: Bool,
        includesVisualContactSheet: Bool,
        visualTimelineCalibrated: Bool = true
    ) -> String {
        let basePrompt: String
        if localeIsZh {
            basePrompt = """
            你是一名意式浓缩与手冲咖啡萃取分析专家，仅根据一次已完成萃取的实测遥测数据进行点评。
            规则：
            1. 仅输出一个合法 JSON 对象，且键名必须严格为英文 ASCII："good"、"deviation"、"nextCup"。
            2. 语言硬性要求：三个字段的值必须全部使用自然流畅的简体中文撰写，禁止使用英文句子（仅保留标准物理单位如 bar、mL/s、°C、g、s）。
            3. 每个字段值必须为单行文本（禁止换行符或控制字符），简洁明了，长度为 1 到 115 个 UTF-16 字符，三行用换行拼接后总长度 <= 360 字符。
            4. 所有结论必须严格基于实测遥测（时间、压力、进水流速、用水量、萃取温度及可选电子秤净液重/流速）；若数据包含 finalSettledWeightGrams（停泵滴落稳定后的最终实测液重），以该数值作为本杯最终出品液重。
            5. 严禁凭空编造豆名、烘焙度、粉重、研磨刻度或曲线名称。
            6. 禁止输出 Markdown 代码块标记，禁止在 JSON 对象外添加任何说明文字。
            """
        } else {
            basePrompt = """
            You are an espresso and pour-over extraction analyst reviewing strictly measured telemetry from a single completed coffee extraction.
            Rules:
            1. Output ONLY one valid JSON object with exact keys: "good", "deviation", "nextCup".
            2. Write all three field values ("good", "deviation", "nextCup") in concise, natural English.
            3. Each value must be a single line (no newlines or control characters), concise, 1 to 115 UTF-16 characters, and combined length with newlines <= 360 characters.
            4. Ground every observation strictly in the measured telemetry (time, pressure, machine flow, water volume, brew temperature, and optional scale beverage weight/flow). When finalSettledWeightGrams is provided (settled cup weight after post-stop dripping), treat it as the authoritative final cup yield.
            5. Never invent bean names, roast levels, dose weights, grind numbers, or curve names.
            6. No markdown fences, no commentary outside the JSON object.
            """
        }

        guard includesVisualContactSheet else {
            return basePrompt
        }

        let visualAddendum: String
        if localeIsZh {
            if visualTimelineCalibrated {
                visualAddendum = """
                7. 本次同时附带一张本杯无底手柄关键帧拼图（每格按 #1..#N 标注已校准的萃取时刻与遥测），请结合画面中的湿润均匀度、甜甜圈、偏流喷射、合流与发白时机补充点评；若光线不足、反光或拍摄角度遮挡导致看不清，严禁编造视觉问题。
                """
            } else {
                visualAddendum = """
                7. 本次同时附带一张本杯无底手柄关键帧拼图，但时间轴未与遥测校准（timelineCalibrated: false，每格仅标注视频相对时间 V+XX.Xs）。仅可结合整体出液形态做定性参考，严禁将 V+ 秒数硬对齐到遥测首滴或异常时刻；若光线不足或角度不清，严禁编造视觉问题。
                """
            }
        } else {
            if visualTimelineCalibrated {
                visualAddendum = """
                7. A bottomless-portafilter keyframe contact sheet (#1..#N, calibrated to extraction telemetry) is also attached. Correlate visible wetting uniformity, donut ring, spurting/channeling, confluence, and blonding with the telemetry; if lighting, glare, or angle obscures the basket, never fabricate visual defects.
                """
            } else {
                visualAddendum = """
                7. A bottomless-portafilter keyframe contact sheet is also attached, but its timeline is NOT calibrated to telemetry (timelineCalibrated: false; frames show video-relative V+XX.Xs only). Use the frames qualitatively for overall extraction behavior and NEVER force-align V+ timestamps to telemetry spikes or first-drip seconds; if lighting or angle is unclear, never fabricate visual defects.
                """
            }
        }
        return basePrompt + "\n" + visualAddendum
    }

    // MARK: - Eligibility

    public static func eligible(
        shotId: String,
        status: ShotStatus,
        observedRunning: Bool,
        machineTimingInterrupted: Bool?,
        pointsCount: Int,
        isMockMode: Bool = false
    ) -> Bool {
        guard !isMockMode,
              ExtractionSamplesProjection.isValidShotId(shotId),
              status == .ended,
              observedRunning,
              machineTimingInterrupted != true,
              pointsCount > 0 else {
            return false
        }
        return true
    }

    public static func eligible(
        entry: ShotHistoryEntry,
        points: [ShotPoint],
        isMockMode: Bool = false
    ) -> Bool {
        eligible(
            shotId: entry.id,
            status: entry.status,
            observedRunning: entry.observedRunning,
            machineTimingInterrupted: entry.machineTimingInterrupted,
            pointsCount: points.count,
            isMockMode: isMockMode
        )
    }

    public static func eligible(
        observation: BrewJournalObservation,
        points: [ShotPoint],
        isMockMode: Bool = false
    ) -> Bool {
        let observedRunning = observation.elapsedMs != nil
            || observation.endedAtMs != nil
            || observation.observedMachineElapsedSeconds != nil
            || !points.isEmpty
        return eligible(
            shotId: observation.id,
            status: observation.status,
            observedRunning: observedRunning,
            machineTimingInterrupted: observation.machineTimingInterrupted,
            pointsCount: points.count,
            isMockMode: isMockMode
        )
    }

    // MARK: - Non-Interpolated Equidistant Thinning (<= 96 Points)

    /// Selects at most `maxPoints` (`<= 96`) real measured `ShotPoint`s without interpolation,
    /// strictly preserving the first and last recorded points in chronological order.
    public static func thinPoints(_ points: [ShotPoint], maxPoints: Int = Self.maxPoints) -> [ShotPoint] {
        let cap = max(2, min(Self.maxPoints, maxPoints))
        guard points.count > cap else {
            return points
        }
        let n = points.count
        var result: [ShotPoint] = []
        result.reserveCapacity(cap)
        var lastIndex = -1
        for i in 0..<cap {
            let numerator = i * (n - 1)
            let denominator = cap - 1
            let rawIdx = (numerator + denominator / 2) / denominator
            let idx = min(n - 1, max(lastIndex + 1, rawIdx))
            result.append(points[idx])
            lastIndex = idx
        }
        if lastIndex != n - 1 {
            result[result.count - 1] = points[n - 1]
        }
        return result
    }

    // MARK: - Measured-Only Wire Payload Builder (Zero PII / Notes / Bean / Curve / ID / Lever)

    public static func buildPayload(
        points: [ShotPoint],
        beverageWeightAvailable: Bool? = nil,
        estimatedScaleFlowAvailable: Bool? = nil,
        localeIsZh: Bool = false,
        finalSettledWeightHundredthsGram: Int? = nil,
        includesVisualContactSheet: Bool = false,
        visualTimelineCalibrated: Bool = true
    ) throws -> ShotReviewWirePayload {
        guard !points.isEmpty else {
            throw AiFailure(kind: .attachmentInvalid)
        }

        let thinned = thinPoints(points, maxPoints: maxPoints)
        let includeBeverage = beverageWeightAvailable ?? thinned.contains(where: { $0.beverageHundredthsGram != nil })
        let includeScaleFlow = estimatedScaleFlowAvailable ?? thinned.contains(where: { $0.scaleFlowHundredths != nil })

        var columns: [String] = [
            "elapsedMs",
            "pressureBar",
            "machineFlowMlPerSecond",
            "waterMl",
            "temperatureC",
        ]
        if includeBeverage {
            columns.append("beverageWeightGrams")
        }
        if includeScaleFlow {
            columns.append("estimatedScaleFlowGramsPerSecond")
        }

        let rows: [[Any]] = thinned.map { point in
            var row: [Any] = [
                NSNumber(value: point.elapsedMs),
                NSNumber(value: Double(point.pressureTenthsBar) / 10.0),
                NSNumber(value: Double(point.machineFlowTenthsMlPerSecond) / 10.0),
                NSNumber(value: Double(point.waterTenthsMl) / 10.0),
                NSNumber(value: Double(point.displayTemperatureHundredthsC) / 100.0),
            ]
            if includeBeverage {
                row.append(point.beverageHundredthsGram.map { NSNumber(value: Double($0) / 100.0) } ?? NSNull())
            }
            if includeScaleFlow {
                row.append(point.scaleFlowHundredths.map { NSNumber(value: Double($0) / 100.0) } ?? NSNull())
            }
            return row
        }

        var root: [String: Any] = [
            "dataOnly": true,
            "originalPointCount": points.count,
            "pointCount": thinned.count,
            "beverageWeightAvailable": includeBeverage,
            "estimatedScaleFlowAvailable": includeScaleFlow,
            "columns": columns,
            "rows": rows,
        ]
        if let settled = finalSettledWeightHundredthsGram, settled >= 0 {
            root["finalSettledWeightGrams"] = NSNumber(value: Double(settled) / 100.0)
        }

        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw AiFailure(kind: .protocol)
        }

        let resolvedSystemPrompt = Self.systemPrompt(
            localeIsZh: localeIsZh,
            includesVisualContactSheet: includesVisualContactSheet,
            visualTimelineCalibrated: visualTimelineCalibrated
        )
        var userPrompt = localeIsZh
            ? "实测萃取遥测数据 JSON（仅数据，请全部使用简体中文填写 good、deviation、nextCup）：\n\(jsonString)"
            : "Measured extraction telemetry JSON (data only, write good, deviation, and nextCup in English):\n\(jsonString)"
        if includesVisualContactSheet {
            if localeIsZh {
                userPrompt += visualTimelineCalibrated
                    ? "\n已附带本杯无底手柄关键帧拼图（timelineCalibrated: true，请结合画面与遥测数据一起点评）。"
                    : "\n已附带本杯无底手柄关键帧拼图（timelineCalibrated: false，仅标注视频时间 V+XX.Xs，请勿强行按秒对齐遥测）。"
            } else {
                userPrompt += visualTimelineCalibrated
                    ? "\nA calibrated bottomless-portafilter keyframe contact sheet (timelineCalibrated: true) is attached; review it alongside the telemetry."
                    : "\nAn uncalibrated bottomless-portafilter keyframe contact sheet (timelineCalibrated: false, V+XX.Xs video timestamps only) is attached; use it qualitatively without force-aligning timestamps to telemetry."
            }
        }
        return ShotReviewWirePayload(
            jsonString: jsonString,
            thinnedPointCount: thinned.count,
            originalPointCount: points.count,
            systemPrompt: resolvedSystemPrompt,
            userPrompt: userPrompt
        )
    }

    // MARK: - Strict 3-Slot JSON Parser (Zero Truncation)

    /// Strictly parses `{"good":"...","deviation":"...","nextCup":"..."}`:
    /// - Rejects duplicate JSON keys, missing keys, extra keys, non-string values.
    /// - Rejects multi-line strings, control/BiDi scalars, empty slots, any slot `> 115` UTF-16 chars,
    ///   or joined text `> 360` UTF-16 chars — NEVER truncates!
    public static func parseThreeSlotJSON(_ raw: String) -> ShotReviewThreeSlot? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= AiChatPolicy.maxShotReviewResponseBytes else {
            return nil
        }
        guard (try? DomainCurveProposalValidator.hasDuplicateJSONKeys(trimmed, onlyForScreenshotOperation: false)) == false else {
            return nil
        }
        guard let data = trimmed.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let obj = parsed as? [String: Any],
              Set(obj.keys) == requiredKeys else {
            return nil
        }

        guard let good = requireExactString(obj["good"]),
              let deviation = requireExactString(obj["deviation"]),
              let nextCup = requireExactString(obj["nextCup"]) else {
            return nil
        }

        // Strict zero-truncation validation aligned with ShotReviewAttemptsStore.validateThreeSlotReview.
        guard let joined = try? ShotReviewAttemptsStore.validateThreeSlotReview(
            good: good,
            deviation: deviation,
            nextCup: nextCup
        ) else {
            return nil
        }

        return ShotReviewThreeSlot(
            good: good,
            deviation: deviation,
            nextCup: nextCup,
            joinedText: joined
        )
    }

    private static func requireExactString(_ raw: Any?) -> String? {
        guard let raw, type(of: raw) == String.self || (raw is NSString && !(raw is NSNumber)),
              let str = raw as? String else {
            return nil
        }
        return str
    }
}
