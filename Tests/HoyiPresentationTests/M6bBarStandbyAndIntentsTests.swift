import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation

@Suite("M6b Bar Standby Policy & AppIntents Dialog Formatters")
struct M6bBarStandbyAndIntentsTests {
    // MARK: - BarStandbyPolicy.mustDismiss

    @Test("mustDismiss returns false only when all four safety flags are clear")
    func mustDismissAllClear() {
        #expect(
            BarStandbyPolicy.mustDismiss(
                hasBlockingAlarm: false,
                controlUnresponsive: false,
                isShotActiveOrUnsettled: false,
                hasSafetyRecoveryBanner: false
            ) == false
        )
    }

    @Test("mustDismiss triggers immediately on blocking alarm")
    func mustDismissOnBlockingAlarm() {
        #expect(
            BarStandbyPolicy.mustDismiss(
                hasBlockingAlarm: true,
                controlUnresponsive: false,
                isShotActiveOrUnsettled: false,
                hasSafetyRecoveryBanner: false
            ) == true
        )
    }

    @Test("mustDismiss triggers immediately on downlink control unresponsive")
    func mustDismissOnControlUnresponsive() {
        #expect(
            BarStandbyPolicy.mustDismiss(
                hasBlockingAlarm: false,
                controlUnresponsive: true,
                isShotActiveOrUnsettled: false,
                hasSafetyRecoveryBanner: false
            ) == true
        )
    }

    @Test("mustDismiss triggers immediately on active or unsettled extraction including passive lever")
    func mustDismissOnActiveOrUnsettledShot() {
        #expect(
            BarStandbyPolicy.mustDismiss(
                hasBlockingAlarm: false,
                controlUnresponsive: false,
                isShotActiveOrUnsettled: true,
                hasSafetyRecoveryBanner: false
            ) == true
        )
    }

    @Test("mustDismiss triggers immediately on safety recovery banner")
    func mustDismissOnSafetyRecoveryBanner() {
        #expect(
            BarStandbyPolicy.mustDismiss(
                hasBlockingAlarm: false,
                controlUnresponsive: false,
                isShotActiveOrUnsettled: false,
                hasSafetyRecoveryBanner: true
            ) == true
        )
    }

    @Test("mustDismiss remains true for every non-empty subset of safety triggers")
    func mustDismissEveryCombination() {
        for mask in 1..<16 {
            let result = BarStandbyPolicy.mustDismiss(
                hasBlockingAlarm: (mask & 1) != 0,
                controlUnresponsive: (mask & 2) != 0,
                isShotActiveOrUnsettled: (mask & 4) != 0,
                hasSafetyRecoveryBanner: (mask & 8) != 0
            )
            #expect(result == true)
        }
    }

    // MARK: - BarStandbyPolicy.shouldKeepScreenAwake

    @Test("shouldKeepScreenAwake keeps display awake while standby is shown in foreground when master toggle enabled")
    func standbyScreenAwakePolicy() {
        // Disconnected standby still keeps screen awake in foreground when user allows screen-awake.
        #expect(
            BarStandbyPolicy.shouldKeepScreenAwake(
                isStandbyVisible: true,
                keepScreenAwakeEnabled: true,
                isForeground: true,
                baseShouldDisableIdleTimer: false
            ) == true
        )
        // Respects master keepScreenAwakeEnabled == false.
        #expect(
            BarStandbyPolicy.shouldKeepScreenAwake(
                isStandbyVisible: true,
                keepScreenAwakeEnabled: false,
                isForeground: true,
                baseShouldDisableIdleTimer: false
            ) == false
        )
        // Never disables idle timer in background.
        #expect(
            BarStandbyPolicy.shouldKeepScreenAwake(
                isStandbyVisible: true,
                keepScreenAwakeEnabled: true,
                isForeground: false,
                baseShouldDisableIdleTimer: true
            ) == false
        )
        // Falls back to base IdleTimerPolicy when standby is closed.
        #expect(
            BarStandbyPolicy.shouldKeepScreenAwake(
                isStandbyVisible: false,
                keepScreenAwakeEnabled: true,
                isForeground: true,
                baseShouldDisableIdleTimer: true
            ) == true
        )
        #expect(
            BarStandbyPolicy.shouldKeepScreenAwake(
                isStandbyVisible: false,
                keepScreenAwakeEnabled: true,
                isForeground: true,
                baseShouldDisableIdleTimer: false
            ) == false
        )
    }

    // MARK: - formatBeanInventorySummary

    @Test("formatBeanInventorySummary formats healthy default bean in Chinese and English")
    func beanInventorySummaryNormal() {
        let zh = BarStandbyPolicy.formatBeanInventorySummary(
            beanName: "埃塞俄比亚耶加雪菲",
            remainingGrams: 180.0,
            estimatedCups: 10,
            isUnderOneCup: false,
            isMockActive: false
        )
        #expect(zh.contains("埃塞俄比亚耶加雪菲"))
        #expect(zh.contains("180g"))
        #expect(zh.contains("10 杯"))
        #expect(!zh.contains("Mock"))

        let en = BarStandbyPolicy.formatBeanInventorySummary(
            beanName: "Ethiopia Yirgacheffe",
            remainingGrams: 18.5,
            estimatedCups: 1,
            isUnderOneCup: false,
            isMockActive: false,
            language: .english
        )
        #expect(en.contains("Ethiopia Yirgacheffe"))
        #expect(en.contains("18.5g"))
        #expect(en.contains("1 cup"))
        #expect(!en.contains("1 cups"))
    }

    @Test("formatBeanInventorySummary flags under-one-cup and Mock live-only notice")
    func beanInventorySummaryUnderOneCupAndMock() {
        let zh = BarStandbyPolicy.formatBeanInventorySummary(
            beanName: "瑰夏水洗",
            remainingGrams: 12.4,
            estimatedCups: 0,
            isUnderOneCup: true,
            isMockActive: true
        )
        #expect(zh.contains("瑰夏水洗"))
        #expect(zh.contains("12.4g"))
        #expect(zh.contains("不足 1 杯"))
        #expect(zh.contains("Mock"))
        #expect(zh.contains("正式库"))

        let en = BarStandbyPolicy.formatBeanInventorySummary(
            beanName: "Geisha Washed",
            remainingGrams: 12.4,
            estimatedCups: 0,
            isUnderOneCup: true,
            isMockActive: true,
            language: .english
        )
        #expect(en.contains("less than 1 cup"))
        #expect(en.contains("Mock"))
        #expect(en.contains("Live"))
    }

    @Test("formatBeanInventorySummary handles missing default bean and empty inventory")
    func beanInventorySummaryEmptyAndFallbackTotal() {
        let emptyZh = BarStandbyPolicy.formatBeanInventorySummary(
            beanName: nil,
            remainingGrams: nil,
            estimatedCups: nil,
            isUnderOneCup: false,
            isMockActive: false
        )
        #expect(emptyZh.contains("未设置默认咖啡豆"))
        #expect(emptyZh.contains("暂无"))

        let totalZh = BarStandbyPolicy.formatBeanInventorySummary(
            beanName: nil,
            remainingGrams: 250.0,
            estimatedCups: 13,
            isUnderOneCup: false,
            isMockActive: false
        )
        #expect(totalZh.contains("250g"))
        #expect(totalZh.contains("13 杯"))

        let depletedEn = BarStandbyPolicy.formatBeanInventorySummary(
            beanName: "House Blend",
            remainingGrams: 0,
            estimatedCups: 0,
            isUnderOneCup: false,
            isMockActive: false,
            language: .english
        )
        #expect(depletedEn.contains("depleted"))
    }

    // MARK: - formatLatestShotSummary

    @Test("formatLatestShotSummary formats curve metrics and caps AI review at 3 lines")
    func latestShotSummaryWithReview() {
        let zh = BarStandbyPolicy.formatLatestShotSummary(
            curveName: "经典 9 Bar 意式",
            durationSeconds: 29,
            yieldGrams: 36.4,
            aiReviewLines: [
                "萃取节奏稳定，甜感与醇厚度均衡。",
                "后段流速略快，可能轻微细粉迁移。",
                "下一杯可微调磨豆细 0.2 格。",
                "第四行应被忽略以维持三行点评上限。"
            ],
            isMockActive: false
        )
        #expect(zh.contains("经典 9 Bar 意式"))
        #expect(zh.contains("29 秒"))
        #expect(zh.contains("36.4g"))
        #expect(zh.contains("萃取节奏稳定"))
        #expect(zh.contains("下一杯可微调"))
        #expect(!zh.contains("第四行应被忽略"))

        let en = BarStandbyPolicy.formatLatestShotSummary(
            curveName: "Classic 9 Bar",
            durationSeconds: 28,
            yieldGrams: 36.0,
            aiReviewLines: ["Balanced sweetness.", "Slight channeling at tail.", "Grind 1 click finer."],
            isMockActive: true,
            language: .english
        )
        #expect(en.contains("Classic 9 Bar"))
        #expect(en.contains("28s"))
        #expect(en.contains("36g yield"))
        #expect(en.contains("AI Review:"))
        #expect(en.contains("Live history"))
    }

    @Test("formatLatestShotSummary handles missing review and empty history honestly")
    func latestShotSummaryNoReviewOrEmpty() {
        let noReviewZh = BarStandbyPolicy.formatLatestShotSummary(
            curveName: "中烘平衡",
            durationSeconds: 31,
            yieldGrams: nil,
            aiReviewLines: [],
            isMockActive: false
        )
        #expect(noReviewZh.contains("中烘平衡"))
        #expect(noReviewZh.contains("31 秒"))
        #expect(noReviewZh.contains("暂无 AI 自动点评"))

        let emptyZh = BarStandbyPolicy.formatLatestShotSummary(
            curveName: nil,
            durationSeconds: nil,
            yieldGrams: nil,
            aiReviewLines: nil,
            isMockActive: false
        )
        #expect(emptyZh.contains("暂无已完成的萃取记录"))

        let emptyEn = BarStandbyPolicy.formatLatestShotSummary(
            curveName: nil,
            durationSeconds: nil,
            yieldGrams: nil,
            aiReviewLines: nil,
            isMockActive: true,
            language: .english
        )
        #expect(emptyEn.contains("No completed extraction records"))
        #expect(emptyEn.contains("Mock"))
    }

    // MARK: - formatSleepRefusal

    @Test("formatSleepRefusal prioritizes Mock refusal and disconnected refusal")
    func sleepRefusalMockAndDisconnected() {
        let mockZh = BarStandbyPolicy.formatSleepRefusal(
            reasonCode: "not_idle",
            isMockActive: true,
            isConnected: true
        )
        #expect(mockZh.contains("Mock"))
        #expect(mockZh.contains("未发送"))

        let mockEn = BarStandbyPolicy.formatSleepRefusal(
            reasonCode: nil,
            isMockActive: true,
            isConnected: false,
            language: .english
        )
        #expect(mockEn.contains("Mock mode"))
        #expect(mockEn.contains("Live mode"))

        let disconnectedZh = BarStandbyPolicy.formatSleepRefusal(
            reasonCode: "not_connected",
            isMockActive: false,
            isConnected: false
        )
        #expect(disconnectedZh.contains("未连接"))

        let disconnectedEn = BarStandbyPolicy.formatSleepRefusal(
            reasonCode: "service_unavailable",
            isMockActive: false,
            isConnected: false,
            language: .english
        )
        #expect(disconnectedEn.contains("not connected"))
    }

    @Test("formatSleepRefusal covers all 12-gate safety refusal reasons honestly")
    func sleepRefusalAllGates() {
        let casesZh: [(String, String)] = [
            ("already_asleep", "已处于休眠"),
            ("blocking_alarm", "阻断级硬件告警"),
            ("extraction_active", "正在萃取"),
            ("manual_extraction_active", "正在萃取"),
            ("preheat_active", "正在预热"),
            ("recovery_required", "未确认"),
            ("firmware_unsupported", "1.1.3–1.1.6"),
            ("telemetry_stale", "遥测已过期"),
            ("not_idle", "遥测已过期"),
            ("sleep_state_unknown", "遥测已过期"),
            ("sleep_in_progress", "蓝牙控制写入"),
            ("machine_write_busy", "蓝牙控制写入"),
            ("sleep_rejected", "保守休眠安全条件"),
        ]
        for (code, expectedSubstring) in casesZh {
            let msg = BarStandbyPolicy.formatSleepRefusal(
                reasonCode: code,
                isMockActive: false,
                isConnected: true,
                language: .chinese
            )
            #expect(msg.contains(expectedSubstring), "Expected '\(expectedSubstring)' for reason '\(code)', got '\(msg)'")
        }

        let casesEn: [(String, String)] = [
            ("already_asleep", "already asleep"),
            ("blocking_alarm", "blocking hardware alarm"),
            ("extraction_active", "extraction is active"),
            ("preheat_active", "preheating is active"),
            ("recovery_required", "in-app confirmation"),
            ("firmware_unsupported", "1.1.3–1.1.6"),
            ("telemetry_stale", "stale"),
            ("machine_write_busy", "in progress"),
        ]
        for (code, expectedSubstring) in casesEn {
            let msg = BarStandbyPolicy.formatSleepRefusal(
                reasonCode: code,
                isMockActive: false,
                isConnected: true,
                language: .english
            )
            #expect(msg.contains(expectedSubstring), "Expected '\(expectedSubstring)' for reason '\(code)', got '\(msg)'")
        }
    }
}
