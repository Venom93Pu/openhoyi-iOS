import Foundation
import HoyiData

/// Pure presentation policy for the M6b Bar Standby Studio Dashboard and
/// in-process `AppIntents` natural-language dialogs (Siri / Shortcuts / Action Button).
public enum BarStandbyPolicy {
    /// Returns `true` whenever ANY hardware safety alert, downlink failure,
    /// active/unsettled extraction (including passive left/right lever), or
    /// safety recovery banner is active — Bar Standby Dashboard MUST immediately
    /// auto-dismiss and never obscure safety alerts.
    public static func mustDismiss(
        hasBlockingAlarm: Bool,
        controlUnresponsive: Bool,
        isShotActiveOrUnsettled: Bool,
        hasSafetyRecoveryBanner: Bool
    ) -> Bool {
        hasBlockingAlarm
            || controlUnresponsive
            || isShotActiveOrUnsettled
            || hasSafetyRecoveryBanner
    }

    /// Combines `IdleTimerPolicy` with Bar Standby Dashboard visibility so the
    /// screen stays awake while standby is shown in the foreground (respecting
    /// the master `keepScreenAwakeEnabled` preference).
    public static func shouldKeepScreenAwake(
        isStandbyVisible: Bool,
        keepScreenAwakeEnabled: Bool,
        isForeground: Bool,
        baseShouldDisableIdleTimer: Bool
    ) -> Bool {
        guard isForeground else { return false }
        if isStandbyVisible && keepScreenAwakeEnabled {
            return true
        }
        return baseShouldDisableIdleTimer
    }

    // MARK: - AppIntents Natural Dialog Formatters

    /// Formats a spoken/visual bean inventory summary for `CheckBeanInventoryIntent`.
    /// Read-only intents strictly read `StorageSandbox.live`; when the app is currently
    /// running in Mock mode, an honest note clarifies that Live inventory was read.
    public static func formatBeanInventorySummary(
        beanName: String?,
        remainingGrams: Double?,
        estimatedCups: Int?,
        isUnderOneCup: Bool,
        isMockActive: Bool,
        language: AppLanguage = .chinese
    ) -> String {
        let trimmedName = beanName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasName = trimmedName.map { !$0.isEmpty } ?? false
        let safeGrams = remainingGrams.map { max(0, $0) }
        let safeCups = estimatedCups.map { max(0, $0) }

        let body: String
        switch language {
        case .chinese:
            if hasName, let name = trimmedName {
                if let grams = safeGrams {
                    let gramsText = formatDecimal(grams)
                    if grams <= 0 && !isUnderOneCup && (safeCups ?? 0) == 0 {
                        body = "默认咖啡豆「\(name)」已耗尽（剩余 0g）。"
                    } else if isUnderOneCup {
                        body = "默认咖啡豆「\(name)」剩余 \(gramsText)g，不足 1 杯，建议准备新豆。"
                    } else if let cups = safeCups {
                        body = "默认咖啡豆「\(name)」剩余 \(gramsText)g，约可冲煮 \(cups) 杯。"
                    } else {
                        body = "默认咖啡豆「\(name)」剩余 \(gramsText)g。"
                    }
                } else if isUnderOneCup {
                    body = "默认咖啡豆「\(name)」余量不足 1 杯，建议准备新豆。"
                } else if let cups = safeCups {
                    body = "默认咖啡豆「\(name)」约可冲煮 \(cups) 杯。"
                } else {
                    body = "默认咖啡豆「\(name)」当前暂无可用余量。"
                }
            } else if let grams = safeGrams, grams > 0 {
                let gramsText = formatDecimal(grams)
                if isUnderOneCup {
                    body = "当前未设置默认咖啡豆；正式豆仓在库总余量 \(gramsText)g，不足 1 杯。"
                } else if let cups = safeCups {
                    body = "当前未设置默认咖啡豆；正式豆仓在库总余量 \(gramsText)g，约可冲煮 \(cups) 杯。"
                } else {
                    body = "当前未设置默认咖啡豆；正式豆仓在库总余量 \(gramsText)g。"
                }
            } else {
                body = "当前未设置默认咖啡豆，正式豆仓暂无在库余量。"
            }

            if isMockActive {
                return "\(body)（当前 App 处于 Mock 演示模式，已安全读取正式库数据）"
            }
            return body

        case .english:
            if hasName, let name = trimmedName {
                if let grams = safeGrams {
                    let gramsText = formatDecimal(grams)
                    if grams <= 0 && !isUnderOneCup && (safeCups ?? 0) == 0 {
                        body = "Default bean \"\(name)\" is depleted (0g remaining)."
                    } else if isUnderOneCup {
                        body = "Default bean \"\(name)\" has \(gramsText)g remaining (less than 1 cup)."
                    } else if let cups = safeCups {
                        let unit = cups == 1 ? "cup" : "cups"
                        body = "Default bean \"\(name)\" has \(gramsText)g remaining (about \(cups) \(unit))."
                    } else {
                        body = "Default bean \"\(name)\" has \(gramsText)g remaining."
                    }
                } else if isUnderOneCup {
                    body = "Default bean \"\(name)\" has less than 1 cup remaining."
                } else if let cups = safeCups {
                    let unit = cups == 1 ? "cup" : "cups"
                    body = "Default bean \"\(name)\" has about \(cups) \(unit) remaining."
                } else {
                    body = "Default bean \"\(name)\" currently has no active stock."
                }
            } else if let grams = safeGrams, grams > 0 {
                let gramsText = formatDecimal(grams)
                if isUnderOneCup {
                    body = "No default bean is set. Live inventory total is \(gramsText)g (less than 1 cup)."
                } else if let cups = safeCups {
                    let unit = cups == 1 ? "cup" : "cups"
                    body = "No default bean is set. Live inventory total is \(gramsText)g (about \(cups) \(unit))."
                } else {
                    body = "No default bean is set. Live inventory total is \(gramsText)g."
                }
            } else {
                body = "No default bean is set and Live bean inventory has no active stock."
            }

            if isMockActive {
                return "\(body) (App is in Mock mode; read from Live inventory only.)"
            }
            return body
        }
    }

    /// Formats a spoken/visual summary of the latest ended shot and up to 3 lines of AI review
    /// for `GetLatestShotReviewIntent`.
    public static func formatLatestShotSummary(
        curveName: String?,
        durationSeconds: Int?,
        yieldGrams: Double?,
        aiReviewLines: [String]?,
        isMockActive: Bool,
        language: AppLanguage = .chinese
    ) -> String {
        let cleanedCurve = curveName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCurve = cleanedCurve.map { !$0.isEmpty } ?? false
        let cleanedReviewLines: [String] = (aiReviewLines ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3)
            .map { $0 }

        let hasAnyShotData = hasCurve || durationSeconds != nil || yieldGrams != nil || !cleanedReviewLines.isEmpty

        switch language {
        case .chinese:
            guard hasAnyShotData else {
                let empty = "正式库中暂无已完成的萃取记录。"
                return isMockActive ? "\(empty)（当前 App 处于 Mock 演示模式，已安全读取正式库数据）" : empty
            }

            let resolvedCurve = hasCurve ? cleanedCurve! : "未命名曲线"
            var metricParts: [String] = []
            if let duration = durationSeconds, duration >= 0 {
                metricParts.append("耗时 \(duration) 秒")
            }
            if let yield = yieldGrams, yield >= 0 {
                metricParts.append("出液 \(formatDecimal(yield))g")
            }
            let header = metricParts.isEmpty
                ? "最近一杯使用「\(resolvedCurve)」。"
                : "最近一杯使用「\(resolvedCurve)」，\(metricParts.joined(separator: "，"))。"

            let reviewSection: String
            if cleanedReviewLines.isEmpty {
                reviewSection = "暂无 AI 自动点评。"
            } else {
                reviewSection = "AI 点评：\n" + cleanedReviewLines.joined(separator: "\n")
            }

            let combined = "\(header)\n\(reviewSection)"
            if isMockActive {
                return "\(combined)\n（当前 App 处于 Mock 演示模式，已安全读取正式库数据）"
            }
            return combined

        case .english:
            guard hasAnyShotData else {
                let empty = "No completed extraction records were found in Live history."
                return isMockActive ? "\(empty) (App is in Mock mode; read from Live history only.)" : empty
            }

            let resolvedCurve = hasCurve ? cleanedCurve! : "Unnamed curve"
            var metricParts: [String] = []
            if let duration = durationSeconds, duration >= 0 {
                metricParts.append("\(duration)s")
            }
            if let yield = yieldGrams, yield >= 0 {
                metricParts.append("\(formatDecimal(yield))g yield")
            }
            let header = metricParts.isEmpty
                ? "Latest shot used \"\(resolvedCurve)\"."
                : "Latest shot used \"\(resolvedCurve)\" (\(metricParts.joined(separator: ", ")))."

            let reviewSection: String
            if cleanedReviewLines.isEmpty {
                reviewSection = "No automatic AI review is recorded yet."
            } else {
                reviewSection = "AI Review:\n" + cleanedReviewLines.joined(separator: "\n")
            }

            let combined = "\(header)\n\(reviewSection)"
            if isMockActive {
                return "\(combined)\n(App is in Mock mode; read from Live history only.)"
            }
            return combined
        }
    }

    /// Formats a plain, honest refusal dialog when `SleepCoffeeMachineIntent` cannot
    /// execute conservative remote sleep (Mock mode, disconnected, or blocked by any of
    /// the 12 raw safety gates).
    public static func formatSleepRefusal(
        reasonCode: String?,
        isMockActive: Bool,
        isConnected: Bool,
        language: AppLanguage = .chinese
    ) -> String {
        let normalized = reasonCode?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        switch language {
        case .chinese:
            if isMockActive {
                return "当前处于 Mock 演示模式，快捷指令休眠仅在正式模式连接真机且空闲时可用，未发送任何硬件指令。"
            }
            if !isConnected || normalized == "not_connected" || normalized == "service_unavailable" {
                return "咖啡机未连接或尚未就绪，无法通过快捷指令发送休眠命令。请打开 OpenHOYI 确认蓝牙连接状态。"
            }
            switch normalized {
            case "already_asleep":
                return "咖啡机当前已处于休眠状态，无需重复发送休眠命令。"
            case "blocking_alarm":
                return "检测到咖啡机阻断级硬件告警，已安全拒绝休眠命令。请打开 OpenHOYI 查看告警详情。"
            case "extraction_active", "manual_extraction_active":
                return "咖啡机正在萃取或萃取状态尚未落稳，已拒绝休眠命令。"
            case "preheat_active":
                return "咖啡机正在预热中，快捷指令不会静默取消预热。请先在 OpenHOYI 中取消预热再休眠。"
            case "recovery_required":
                return "存在未确认的硬件写入或安全恢复状态，需先在 OpenHOYI 内确认后才可休眠。"
            case "firmware_unsupported":
                return "当前咖啡机固件版本不在安全控制白名单（1.1.3–1.1.6）内，已拒绝休眠命令。"
            case "telemetry_stale", "not_idle", "sleep_state_unknown":
                return "咖啡机空闲遥测已过期或未就绪，已安全拒绝休眠命令，请等待实时数据刷新。"
            case "sleep_in_progress", "machine_write_busy":
                return "咖啡机当前有蓝牙控制写入正在进行，请稍后重试。"
            default:
                return "咖啡机当前不满足保守休眠安全条件，已安全拒绝发送休眠命令。"
            }

        case .english:
            if isMockActive {
                return "Mock mode is active. Shortcut sleep is only allowed in Live mode on a connected idle machine; no hardware command was sent."
            }
            if !isConnected || normalized == "not_connected" || normalized == "service_unavailable" {
                return "Coffee machine is not connected and ready. Open OpenHOYI to verify the Bluetooth connection before sleeping."
            }
            switch normalized {
            case "already_asleep":
                return "Coffee machine is already asleep; no duplicate command was sent."
            case "blocking_alarm":
                return "Refused remote sleep because a blocking hardware alarm is active. Open OpenHOYI to inspect the alarm."
            case "extraction_active", "manual_extraction_active":
                return "Refused remote sleep while an extraction is active or unsettled."
            case "preheat_active":
                return "Refused remote sleep while preheating is active. Cancel preheating in OpenHOYI first."
            case "recovery_required":
                return "Unconfirmed machine write or safety recovery requires in-app confirmation before sleeping."
            case "firmware_unsupported":
                return "Current coffee machine firmware is outside the supported control range (1.1.3–1.1.6); remote sleep refused."
            case "telemetry_stale", "not_idle", "sleep_state_unknown":
                return "Coffee machine idle telemetry is stale or unavailable; remote sleep refused for safety."
            case "sleep_in_progress", "machine_write_busy":
                return "Another Bluetooth control write is currently in progress; try again shortly."
            default:
                return "Coffee machine does not satisfy conservative sleep safety gates; remote sleep refused."
            }
        }
    }

    private static func formatDecimal(_ value: Double) -> String {
        let rounded = (value * 10.0).rounded() / 10.0
        if abs(rounded.rounded() - rounded) < 0.001 {
            return String(Int(rounded.rounded()))
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
    }
}
