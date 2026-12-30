#if canImport(AppIntents)
import AppIntents
import Foundation

// MARK: - 1. Read-Only Live Bean Inventory Query

struct CheckBeanInventoryIntent: AppIntent {
    static let title: LocalizedStringResource = "查看咖啡豆余量"
    static let description = IntentDescription(
        "从正式库只读查询当前默认咖啡豆（或全库在库咖啡豆）的剩余克数与预估杯数，不修改任何本地数据。"
    )
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let summary = await AppIntentLiveBridge.shared.readLiveBeanInventorySummary()
        return .result(dialog: IntentDialog(stringLiteral: summary))
    }
}

// MARK: - 2. Read-Only Latest Ended Shot & AI Review Query

struct GetLatestShotReviewIntent: AppIntent {
    static let title: LocalizedStringResource = "查看最近一杯萃取点评"
    static let description = IntentDescription(
        "从正式库只读查询最近一杯已完成萃取的曲线、耗时、出液量以及三行 AI 自动点评。"
    )
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let summary = await AppIntentLiveBridge.shared.readLiveLatestShotReviewSummary()
        return .result(dialog: IntentDialog(stringLiteral: summary))
    }
}

// MARK: - 3. Open HOYI.AI Advisor Scoped to Latest Shot

struct OpenHoyiAdvisorIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 HOYI.AI 顾问"
    static let description = IntentDescription(
        "切回 OpenHOYI 前台并打开 HOYI.AI 咖啡顾问，自动定位到最近一杯已完成萃取进行深入分析。"
    )
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let language = await AppIntentLiveBridge.shared.currentPreferredLanguage()
        await AppIntentLiveBridge.shared.requestOpenAiLatestShot()
        let dialogText = language == .chinese
            ? "正在为你打开 OpenHOYI 的 HOYI.AI 顾问。"
            : "Opening HOYI.AI Advisor in OpenHOYI."
        return .result(dialog: IntentDialog(stringLiteral: dialogText))
    }
}

// MARK: - 4. Conservative 12-Gate Live Coffee Machine Sleep

struct SleepCoffeeMachineIntent: AppIntent {
    static let title: LocalizedStringResource = "咖啡机安全休眠"
    static let description = IntentDescription(
        "仅在正式模式且通过全部 12 项保守硬件安全门禁时，向已连接的空闲咖啡机发送休眠指令；不会取消预热、不会触碰加热或萃取控制。"
    )
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await AppIntentLiveBridge.shared.requestConservativeSleep()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

// MARK: - App Shortcuts Registration (Siri / Shortcuts / Action Button)

struct OpenHoyiAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckBeanInventoryIntent(),
            phrases: [
                "在 \(.applicationName) 查看豆仓余量",
                "用 \(.applicationName) 查默认豆余量",
                "Check bean inventory in \(.applicationName)",
                "Check coffee beans in \(.applicationName)",
            ],
            shortTitle: "查咖啡豆余量",
            systemImageName: "leaf.fill"
        )
        AppShortcut(
            intent: GetLatestShotReviewIntent(),
            phrases: [
                "在 \(.applicationName) 查看最近一杯点评",
                "用 \(.applicationName) 听最近一杯萃取点评",
                "Get latest shot review in \(.applicationName)",
                "Read last coffee review in \(.applicationName)",
            ],
            shortTitle: "最近一杯点评",
            systemImageName: "cup.and.saucer.fill"
        )
        AppShortcut(
            intent: OpenHoyiAdvisorIntent(),
            phrases: [
                "打开 \(.applicationName) AI 顾问",
                "用 \(.applicationName) 分析最近一杯",
                "Open AI advisor in \(.applicationName)",
                "Analyze latest shot in \(.applicationName)",
            ],
            shortTitle: "打开 HOYI.AI",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: SleepCoffeeMachineIntent(),
            phrases: [
                "用 \(.applicationName) 让咖啡机休眠",
                "在 \(.applicationName) 休眠咖啡机",
                "Sleep coffee machine with \(.applicationName)",
                "Put coffee machine to sleep in \(.applicationName)",
            ],
            shortTitle: "咖啡机休眠",
            systemImageName: "moon.zzz.fill"
        )
    }
}
#endif
