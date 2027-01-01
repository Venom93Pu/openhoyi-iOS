import Foundation
import HoyiProtocol
import HoyiSession

/// Strict 9-tier priority order matching upstream v0.10.0 `ExtractionIslandQueue.Priority`
/// (adds rank 3 `p1AdvancedScaleDisconnected` and rank 6 `p2AdvancedScaleRequired`).
public enum ExtractionIslandPriority: Int, Comparable, CaseIterable, Equatable, Hashable, Sendable {
    case p1CriticalAlarm = 1
    case p1ControlUnresponsive = 2
    case p1AdvancedScaleDisconnected = 3
    case p1StartUnresponsive = 4
    case p2UnknownWrite = 5
    case p2AdvancedScaleRequired = 6
    case p3UnconfirmedDose = 7
    case p4CoolingGuide = 8
    case p5ReconnectedNotice = 9

    public var rank: Int { rawValue }

    public static func < (lhs: ExtractionIslandPriority, rhs: ExtractionIslandPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum ExtractionIslandTone: String, Equatable, Hashable, Sendable {
    case crit
    case warn
    case cool
    case calm
}

public enum ExtractionIslandUnknownWriteKind: String, Equatable, Hashable, Sendable {
    case preheat
    case sleep
    case setting
    case generic
}

public enum ExtractionIslandItem: Equatable, Hashable, Identifiable, Sendable {
    case criticalAlarm(code: String, shortLabel: String, isWaterTankEmpty: Bool, detail: String)
    case controlUnresponsive
    case advancedScaleDisconnected
    case startUnresponsive
    case unknownWrite(isPreheatRecovery: Bool, detail: String, kind: ExtractionIslandUnknownWriteKind)
    case advancedScaleRequired
    case unconfirmedDose(beanName: String, amountMg: Int64)
    case coolingGuide(correctedHundredthsC: Int, targetTempC: Int)
    case reconnectedNotice

    public var id: String {
        switch self {
        case .criticalAlarm: return "alarm"
        case .controlUnresponsive: return "downlink_unresponsive"
        case .advancedScaleDisconnected: return "advanced_scale_disconnected"
        case .startUnresponsive: return "start_unresponsive"
        case .unknownWrite: return "unknown"
        case .advancedScaleRequired: return "advanced_scale_required"
        case .unconfirmedDose: return "dose"
        case .coolingGuide: return "cooling"
        case .reconnectedNotice: return "downlink_reconnected"
        }
    }

    public var priority: ExtractionIslandPriority {
        switch self {
        case .criticalAlarm: return .p1CriticalAlarm
        case .controlUnresponsive: return .p1ControlUnresponsive
        case .advancedScaleDisconnected: return .p1AdvancedScaleDisconnected
        case .startUnresponsive: return .p1StartUnresponsive
        case .unknownWrite: return .p2UnknownWrite
        case .advancedScaleRequired: return .p2AdvancedScaleRequired
        case .unconfirmedDose: return .p3UnconfirmedDose
        case .coolingGuide: return .p4CoolingGuide
        case .reconnectedNotice: return .p5ReconnectedNotice
        }
    }

    public var tone: ExtractionIslandTone {
        switch self {
        case .criticalAlarm, .controlUnresponsive, .advancedScaleDisconnected:
            return .crit
        case .startUnresponsive, .unknownWrite, .advancedScaleRequired, .unconfirmedDose:
            return .warn
        case .coolingGuide:
            return .cool
        case .reconnectedNotice:
            return .calm
        }
    }

    public var dismissible: Bool {
        switch self {
        case .criticalAlarm,
             .controlUnresponsive,
             .advancedScaleDisconnected,
             .startUnresponsive,
             .unknownWrite,
             .advancedScaleRequired:
            return false
        case .unconfirmedDose, .coolingGuide, .reconnectedNotice:
            return true
        }
    }

    public var formattedCurrentC: String? {
        guard case .coolingGuide(let hundredths, _) = self else { return nil }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(hundredths) / 100.0)
    }

    public var formattedGrams: String? {
        guard case .unconfirmedDose(_, let amountMg) = self else { return nil }
        let grams = Double(amountMg) / 1_000.0
        if amountMg % 1_000 == 0 {
            return String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), grams)
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), grams)
    }
}

public struct ExtractionIslandFacts: Equatable, Sendable {
    public let extracting: Bool
    public let observeOnly: Bool
    public let running: Bool
    public let alarmBits: UInt16?
    public let primaryAlarmShortLabel: String?
    public let alarmDetail: String?
    public let preheatRecoveryUnknown: Bool
    public let genericWriteUnknown: Bool
    public let unknownDetail: String?
    public let unknownKind: ExtractionIslandUnknownWriteKind?
    public let unconfirmedDoseBeanName: String?
    public let unconfirmedDoseAmountMg: Int64?
    public let studio: Bool
    public let targetTempC: Int?
    public let correctedTempHundredthsC: Int?
    public let controlUnresponsive: Bool
    public let startUnresponsive: Bool
    public let reconnectedNotice: Bool
    public let advancedScaleDisconnected: Bool
    public let advancedScaleRequired: Bool

    public init(
        extracting: Bool = false,
        observeOnly: Bool = false,
        running: Bool = false,
        alarmBits: UInt16? = nil,
        primaryAlarmShortLabel: String? = nil,
        alarmDetail: String? = nil,
        preheatRecoveryUnknown: Bool = false,
        genericWriteUnknown: Bool = false,
        unknownDetail: String? = nil,
        unknownKind: ExtractionIslandUnknownWriteKind? = nil,
        unconfirmedDoseBeanName: String? = nil,
        unconfirmedDoseAmountMg: Int64? = nil,
        studio: Bool = true,
        targetTempC: Int? = nil,
        correctedTempHundredthsC: Int? = nil,
        controlUnresponsive: Bool = false,
        startUnresponsive: Bool = false,
        reconnectedNotice: Bool = false,
        advancedScaleDisconnected: Bool = false,
        advancedScaleRequired: Bool = false
    ) {
        self.extracting = extracting
        self.observeOnly = observeOnly
        self.running = running
        self.alarmBits = alarmBits
        self.primaryAlarmShortLabel = primaryAlarmShortLabel
        self.alarmDetail = alarmDetail
        self.preheatRecoveryUnknown = preheatRecoveryUnknown
        self.genericWriteUnknown = genericWriteUnknown
        self.unknownDetail = unknownDetail
        self.unknownKind = unknownKind
        self.unconfirmedDoseBeanName = unconfirmedDoseBeanName
        self.unconfirmedDoseAmountMg = unconfirmedDoseAmountMg
        self.studio = studio
        self.targetTempC = targetTempC
        self.correctedTempHundredthsC = correctedTempHundredthsC
        self.controlUnresponsive = controlUnresponsive
        self.startUnresponsive = startUnresponsive
        self.reconnectedNotice = reconnectedNotice
        self.advancedScaleDisconnected = advancedScaleDisconnected
        self.advancedScaleRequired = advancedScaleRequired
    }
}

public struct ExtractionIslandEvaluation: Equatable, Sendable {
    public let items: [ExtractionIslandItem]

    public var primaryPill: ExtractionIslandItem? { items.first }
    public var overflowCount: Int { max(0, items.count - 1) }
    public var isVisible: Bool { !items.isEmpty }
    public var preferredHeightPt: Double {
        items.isEmpty ? 0 : ExtractionIslandPolicy.capsuleMinHeightPt
    }

    public init(items: [ExtractionIslandItem]) {
        self.items = items
    }
}

/// Pure Swift 9-tier Dynamic Island priority policy (zero UIKit/SwiftUI/CoreBluetooth imports).
/// Normal idle produces 0 items and 0pt height. At most 1 primary pill renders at a time;
/// remaining alerts fold into `+N ▾`.
public enum ExtractionIslandPolicy {
    public static let capsuleMinHeightPt: Double = 48

    public static func evaluate(_ facts: ExtractionIslandFacts) -> ExtractionIslandEvaluation {
        ExtractionIslandEvaluation(items: build(facts))
    }

    public static func build(_ facts: ExtractionIslandFacts) -> [ExtractionIslandItem] {
        var items: [ExtractionIslandItem] = []
        items.reserveCapacity(9)

        // P1 (rank 1): Blocking hardware alarm (C1..C14, unknown bit15; C16 bit14 is advisory & non-blocking).
        if facts.running, let bits = facts.alarmBits, !CoffeeAlarmPolicy.permitsNewControl(bits) {
            let firstBit = CoffeeAlarmPolicy.firstBlockingBit(for: bits)
            let code = firstBit.map { CoffeeAlarmCatalog.code(forBit: $0) } ?? ""
            let cleanedLabel = facts.primaryAlarmShortLabel?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let shortLabel = (cleanedLabel?.isEmpty == false) ? cleanedLabel! : code
            let isWaterTankEmpty = (firstBit == 9 || firstBit == 10) // C10 / C11
            items.append(
                .criticalAlarm(
                    code: code,
                    shortLabel: shortLabel,
                    isWaterTankEmpty: isWaterTankEmpty,
                    detail: facts.alarmDetail ?? ""
                )
            )
        }

        // P1 (rank 2): Confirmed BLE downlink control unresponsive.
        if !facts.observeOnly && facts.running && facts.controlUnresponsive {
            items.append(.controlUnresponsive)
        }

        // P1 (rank 3): Active advanced curve aborted due to Bluetooth scale disconnect.
        if !facts.observeOnly && facts.running && facts.advancedScaleDisconnected {
            items.append(.advancedScaleDisconnected)
        }

        // P1 (rank 4): Start command sent, zero 0x80 response past threshold.
        if !facts.observeOnly && facts.running && !facts.controlUnresponsive && facts.startUnresponsive {
            items.append(.startUnresponsive)
        }

        // P2 (rank 5): Unknown write / disconnect protection recovery.
        // Quiet non-safety writes (.setting / .sleep) never surface an orange P2 capsule;
        // safety-critical .preheat (unconsumed BREW_WAIT) and .generic (SHOT / SPLIT / corrupted UNKNOWN) remain visible.
        if !facts.observeOnly && facts.running && (facts.preheatRecoveryUnknown || facts.genericWriteUnknown) {
            let resolvedKind: ExtractionIslandUnknownWriteKind = facts.unknownKind
                ?? (facts.preheatRecoveryUnknown ? .preheat : .generic)
            if resolvedKind != .setting && resolvedKind != .sleep {
                items.append(
                    .unknownWrite(
                        isPreheatRecovery: facts.preheatRecoveryUnknown || resolvedKind == .preheat,
                        detail: facts.unknownDetail ?? "",
                        kind: resolvedKind
                    )
                )
            }
        }

        // P2 (rank 6): Selected advanced curve requires a Bluetooth scale before starting.
        if !facts.observeOnly && facts.running && !facts.extracting
            && !facts.advancedScaleDisconnected && facts.advancedScaleRequired {
            items.append(.advancedScaleRequired)
        }

        // P3: Unconfirmed prepared dose (auto-hidden when EXTRACTING).
        if !facts.observeOnly && !facts.extracting, let amountMg = facts.unconfirmedDoseAmountMg {
            items.append(
                .unconfirmedDose(
                    beanName: facts.unconfirmedDoseBeanName ?? "",
                    amountMg: amountMg
                )
            )
        }

        // P4: Overheat cooling guide (Studio idle strictly > target + 1.00°C).
        if !facts.observeOnly && !facts.extracting && facts.studio,
           let target = facts.targetTempC,
           let current = facts.correctedTempHundredthsC,
           isOverheatedForCooling(correctedHundredthsC: current, targetTempC: target) {
            items.append(
                .coolingGuide(
                    correctedHundredthsC: current,
                    targetTempC: target
                )
            )
        }

        // P5: Lightweight reconnected notice (auto-hidden when EXTRACTING).
        if !facts.observeOnly && facts.running && !facts.extracting
            && !facts.controlUnresponsive && !facts.startUnresponsive && facts.reconnectedNotice {
            items.append(.reconnectedNotice)
        }

        return items
    }

    public static func isOverheatedForCooling(correctedHundredthsC: Int, targetTempC: Int) -> Bool {
        correctedHundredthsC > targetTempC * 100 + 100
    }
}

/// Stateful controller managing collapse / expand / popover behavior for the single-pill island.
public struct ExtractionIslandController: Equatable, Sendable {
    public struct State: Equatable, Sendable {
        public let items: [ExtractionIslandItem]
        public let collapsed: Bool
        public let popoverOpen: Bool

        public var isVisible: Bool { !items.isEmpty }
        public var primaryPill: ExtractionIslandItem? { items.first }
        public var overflowCount: Int { max(0, items.count - 1) }
        public var showInlineConfirm: Bool {
            if !collapsed && overflowCount == 0, case .unconfirmedDose = primaryPill {
                return true
            }
            return false
        }

        public init(items: [ExtractionIslandItem], collapsed: Bool, popoverOpen: Bool) {
            self.items = items
            self.collapsed = collapsed
            self.popoverOpen = popoverOpen
        }
    }

    private var collapsedItemId: String?
    private var popoverOpen: Bool = false
    private var lastItems: [ExtractionIslandItem] = []

    public init() {}

    @discardableResult
    public mutating func update(_ items: [ExtractionIslandItem]) -> State {
        lastItems = items
        guard let top = items.first else {
            collapsedItemId = nil
            popoverOpen = false
            return State(items: [], collapsed: false, popoverOpen: false)
        }
        if items.count > 1 || !top.dismissible || collapsedItemId != top.id {
            collapsedItemId = nil
        }
        return State(
            items: items,
            collapsed: collapsedItemId == top.id && top.dismissible && items.count == 1,
            popoverOpen: popoverOpen
        )
    }

    @discardableResult
    public mutating func collapseTop() -> State {
        if let top = lastItems.first, top.dismissible, lastItems.count == 1 {
            collapsedItemId = top.id
            popoverOpen = false
        }
        return update(lastItems)
    }

    @discardableResult
    public mutating func expandFromMini() -> State {
        collapsedItemId = nil
        return update(lastItems)
    }

    @discardableResult
    public mutating func togglePopover() -> State {
        guard !lastItems.isEmpty else { return update([]) }
        if collapsedItemId != nil {
            collapsedItemId = nil
            popoverOpen = false
            return update(lastItems)
        }
        popoverOpen.toggle()
        return update(lastItems)
    }

    @discardableResult
    public mutating func closePopover() -> State {
        popoverOpen = false
        return update(lastItems)
    }

    public mutating func reset() {
        collapsedItemId = nil
        popoverOpen = false
        lastItems = []
    }
}

public struct ExtractionIslandColorToken: Equatable, Sendable {
    public let hex: HoyiColorHex
    public let alpha: Double

    public init(_ hex: String, alpha: Double = 1.0) {
        self.hex = HoyiColorHex(hex)
        self.alpha = alpha
    }
}

public struct ExtractionIslandPalette: Equatable, Sendable {
    public let fill: ExtractionIslandColorToken
    public let border: ExtractionIslandColorToken
    public let ink: ExtractionIslandColorToken
    public let dot: ExtractionIslandColorToken
    public let dotHalo: ExtractionIslandColorToken
    public let quickBtnFill: ExtractionIslandColorToken
    public let quickBtnInk: ExtractionIslandColorToken
    public let popoverFill: ExtractionIslandColorToken
}

/// Frosted translucent island palette matching upstream `ExtractionIslandColors`.
public enum ExtractionIslandColors {
    public static func resolve(
        tone: ExtractionIslandTone,
        studio: Bool,
        dark: Bool,
        photoWallpaper: Bool = false
    ) -> ExtractionIslandPalette {
        let popoverFill: ExtractionIslandColorToken
        if photoWallpaper && studio && dark {
            popoverFill = ExtractionIslandColorToken("#1E1A18", alpha: 0.96)
        } else if dark {
            popoverFill = ExtractionIslandColorToken("#1A1A1E", alpha: 0.96)
        } else if !studio {
            popoverFill = ExtractionIslandColorToken("#FFFFFF", alpha: 0.98)
        } else {
            popoverFill = ExtractionIslandColorToken("#FFFFFF", alpha: 0.96)
        }

        let fillAlpha = photoWallpaper && studio
            ? (dark ? 0.93 : 0.95)
            : (dark ? (studio ? 0.90 : 0.92) : (studio ? 0.92 : 0.94))

        switch tone {
        case .crit:
            return ExtractionIslandPalette(
                fill: ExtractionIslandColorToken(dark ? "#2C1819" : "#FFF1F0", alpha: fillAlpha),
                border: ExtractionIslandColorToken(dark ? "#8A3331" : "#E5A3A2"),
                ink: ExtractionIslandColorToken(dark ? "#F08A88" : "#B5302D"),
                dot: ExtractionIslandColorToken(dark ? "#FF7772" : "#C73D38"),
                dotHalo: ExtractionIslandColorToken("#C73D38", alpha: 0.18),
                quickBtnFill: ExtractionIslandColorToken(dark ? "#F5A63A" : "#E58517"),
                quickBtnInk: ExtractionIslandColorToken(dark ? "#16120D" : "#FFFFFF"),
                popoverFill: popoverFill
            )
        case .warn:
            return ExtractionIslandPalette(
                fill: ExtractionIslandColorToken(dark ? "#382F22" : "#FFF5E8", alpha: fillAlpha),
                border: ExtractionIslandColorToken(dark ? "#A78B52" : "#D7B782"),
                ink: ExtractionIslandColorToken(dark ? "#EACB87" : "#795119"),
                dot: ExtractionIslandColorToken(dark ? "#F5A63A" : "#E58517"),
                dotHalo: ExtractionIslandColorToken("#E58517", alpha: 0.18),
                quickBtnFill: ExtractionIslandColorToken(dark ? "#F5A63A" : "#E58517"),
                quickBtnInk: ExtractionIslandColorToken(dark ? "#16120D" : "#FFFFFF"),
                popoverFill: popoverFill
            )
        case .cool:
            return ExtractionIslandPalette(
                fill: ExtractionIslandColorToken(dark ? "#162638" : "#EEF5FF", alpha: fillAlpha),
                border: ExtractionIslandColorToken(dark ? "#345C88" : "#97BFE9"),
                ink: ExtractionIslandColorToken(dark ? "#8DC3FF" : "#185296"),
                dot: ExtractionIslandColorToken(dark ? "#6EA8FF" : "#2574DB"),
                dotHalo: ExtractionIslandColorToken("#2574DB", alpha: 0.18),
                quickBtnFill: ExtractionIslandColorToken(dark ? "#6EA8FF" : "#2574DB"),
                quickBtnInk: ExtractionIslandColorToken("#FFFFFF"),
                popoverFill: popoverFill
            )
        case .calm:
            return ExtractionIslandPalette(
                fill: ExtractionIslandColorToken(dark ? "#172922" : "#EEF8F2", alpha: fillAlpha),
                border: ExtractionIslandColorToken(dark ? "#35634E" : "#9AC9B0"),
                ink: ExtractionIslandColorToken(dark ? "#98D8B7" : "#1F5D40"),
                dot: ExtractionIslandColorToken(dark ? "#5CCB92" : "#2E8B5B"),
                dotHalo: ExtractionIslandColorToken("#2E8B5B", alpha: 0.18),
                quickBtnFill: ExtractionIslandColorToken(dark ? "#5CCB92" : "#2E8B5B"),
                quickBtnInk: ExtractionIslandColorToken("#FFFFFF"),
                popoverFill: popoverFill
            )
        }
    }
}

/// Freshness-checked machine readings matching upstream `MachineHomeReadings.kt`.
/// Expired (`>1500ms`), future-skewed, or missing telemetry renders `"—"`.
public struct MachineHomeReadings: Equatable, Sendable {
    public static let placeholder = "—"
    public static let readbackGapMaxAgeMs: Int64 = 4_000
    public static let readbackGapCoffeeMaxAgeMs: Int64 = 5_000

    public let brewTemperature: String
    public let brewPressure: String
    public let steamTemperature: String
    public let steamPressure: String
    public let correctedBrewTempC: Double?
    public let steamTempC: Double?
    public let isFresh: Bool
    public let steamPausedDuringExtraction: Bool

    public static let stale = MachineHomeReadings(
        brewTemperature: placeholder,
        brewPressure: placeholder,
        steamTemperature: placeholder,
        steamPressure: placeholder,
        correctedBrewTempC: nil,
        steamTempC: nil,
        isFresh: false,
        steamPausedDuringExtraction: false
    )

    public init(
        brewTemperature: String,
        brewPressure: String,
        steamTemperature: String,
        steamPressure: String,
        correctedBrewTempC: Double?,
        steamTempC: Double?,
        isFresh: Bool,
        steamPausedDuringExtraction: Bool = false
    ) {
        self.brewTemperature = brewTemperature
        self.brewPressure = brewPressure
        self.steamTemperature = steamTemperature
        self.steamPressure = steamPressure
        self.correctedBrewTempC = correctedBrewTempC
        self.steamTempC = steamTempC
        self.isFresh = isFresh
        self.steamPausedDuringExtraction = steamPausedDuringExtraction
    }

    /// Bounded post-`0x01` readback idle grace window (`gapAtMs <= 4_000ms`, `coffeeAtMs <= 5_000ms`).
    /// Kept strictly separate from `TelemetryFreshness` (`1500ms`) so expired safety telemetry is never falsified.
    public static func isWithinReadbackGrace(
        gapAtMs: Int64?,
        coffeeAtMs: Int64?,
        nowMs: Int64
    ) -> Bool {
        guard let gapAtMs, let coffeeAtMs,
              gapAtMs >= 0, coffeeAtMs >= 0,
              nowMs >= gapAtMs, nowMs >= coffeeAtMs else {
            return false
        }
        return (nowMs - gapAtMs) <= readbackGapMaxAgeMs
            && (nowMs - coffeeAtMs) <= readbackGapCoffeeMaxAgeMs
    }

    public static func from(
        frame: HoyiMessage?,
        receivedAtMs: Int64?,
        nowMs: Int64,
        brewCompensationTenthsC: Int? = nil,
        maxAgeMs: Int64 = TelemetryFreshness.defaultMaxAgeMs
    ) -> MachineHomeReadings {
        guard let frame,
              TelemetryFreshness.isFresh(atMs: receivedAtMs, nowMs: nowMs, maxAgeMs: maxAgeMs) else {
            return .stale
        }
        let locale = Locale(identifier: "en_US_POSIX")
        func fmtTemp(_ hundredths: Int) -> String {
            String(format: "%.2f °C", locale: locale, Double(hundredths) / 100.0)
        }
        func fmtPressure(_ tenths: Int) -> String {
            String(format: "%.1f bar", locale: locale, Double(tenths) / 10.0)
        }

        switch frame {
        case .idle(let idle):
            let corrected = BrewTemperaturePolicy.correctedTemperatureOrRaw(
                rawHundredthsC: idle.brewTemperatureHundredthsC,
                compensationTenthsC: brewCompensationTenthsC
            )
            return MachineHomeReadings(
                brewTemperature: fmtTemp(corrected),
                brewPressure: fmtPressure(idle.brewPressureTenthsBar),
                steamTemperature: fmtTemp(idle.steamTemperatureHundredthsC),
                steamPressure: fmtPressure(idle.steamPressureTenthsBar),
                correctedBrewTempC: Double(corrected) / 100.0,
                steamTempC: Double(idle.steamTemperatureHundredthsC) / 100.0,
                isFresh: true,
                steamPausedDuringExtraction: false
            )
        case .extraction(let ext):
            let corrected = BrewTemperaturePolicy.correctedTemperatureOrRaw(
                rawHundredthsC: ext.brewTemperatureHundredthsC,
                compensationTenthsC: brewCompensationTenthsC
            )
            return MachineHomeReadings(
                brewTemperature: fmtTemp(corrected),
                brewPressure: fmtPressure(ext.pressureTenthsBar),
                steamTemperature: placeholder,
                steamPressure: placeholder,
                correctedBrewTempC: Double(corrected) / 100.0,
                steamTempC: nil,
                isFresh: true,
                steamPausedDuringExtraction: true
            )
        case .settings, .sleepPart:
            return .stale
        }
    }

    public static func formattedWeight(
        hundredthsGram: Int?,
        receivedAtMs: Int64?,
        nowMs: Int64,
        maxAgeMs: Int64 = TelemetryFreshness.defaultMaxAgeMs
    ) -> String {
        guard let hundredthsGram,
              ScaleReadingPolicy.isValidWeight(hundredthsGram),
              TelemetryFreshness.isFresh(atMs: receivedAtMs, nowMs: nowMs, maxAgeMs: maxAgeMs) else {
            return placeholder
        }
        return "\(formatTenths(fromHundredths: hundredthsGram)) g"
    }

    public static func formattedFlow(
        hundredthsPerSec: Int?,
        receivedAtMs: Int64?,
        nowMs: Int64,
        maxAgeMs: Int64 = TelemetryFreshness.defaultMaxAgeMs
    ) -> String {
        guard let hundredthsPerSec,
              TelemetryFreshness.isFresh(atMs: receivedAtMs, nowMs: nowMs, maxAgeMs: maxAgeMs) else {
            return placeholder
        }
        return "\(formatTenths(fromHundredths: hundredthsPerSec)) g/s"
    }

    private static func formatTenths(fromHundredths value: Int) -> String {
        let wide = Int64(value)
        let negative = wide < 0
        let magnitude = negative ? (wide == Int64.min ? UInt64.max : UInt64(-wide)) : UInt64(wide)
        let tenths = (magnitude / 10) + ((magnitude % 10) >= 5 ? 1 : 0)
        let whole = tenths / 10
        let frac = tenths % 10
        return negative && tenths > 0 ? "-\(whole).\(frac)" : "\(whole).\(frac)"
    }
}

/// Home boiler dial readback rules: target values update strictly in place from device readback.
/// Zero confirmation banners, zero toasts, zero reserved hint rows, zero layout shift.
public enum BoilerDialReadbackPolicy {
    public static let reservesConfirmationRow = false
    public static let emitsToastOnWrite = false
    public static let brewRangeC: ClosedRange<Int> = 75...105
    public static let steamRangeC: ClosedRange<Int> = 110...145

    public static func clampedTarget(_ targetC: Int, steam: Bool) -> Int {
        let range = steam ? steamRangeC : brewRangeC
        return min(max(targetC, range.lowerBound), range.upperBound)
    }

    public static func displayTargetText(targetC: Int?, heatingEnabled: Bool?) -> String {
        guard let targetC else { return MachineHomeReadings.placeholder }
        _ = heatingEnabled
        return "\(targetC) °C"
    }
}

/// Normalized stage sparkline point used by pure curve previews across Curves M1 picker.
public struct CurveSparklinePoint: Equatable, Sendable {
    public let x: Double // 0...1 cumulative water fraction
    public let y: Double // 0...1 target fraction
    public let stageIndex: Int
    public let isFlow: Bool

    public init(x: Double, y: Double, stageIndex: Int, isFlow: Bool) {
        self.x = x
        self.y = y
        self.stageIndex = stageIndex
        self.isFlow = isFlow
    }
}

public enum FactoryCurveSparklinePlanner {
    public static func points(for curve: FactoryCurve) -> [CurveSparklinePoint] {
        let count = min(max(curve.segmentCount, 1), 4)
        let flows = Array(curve.segmentFlowMl.prefix(count))
        let totalWater = max(flows.reduce(0, +), 1)
        let maxTarget: Double = curve.variableFlowLogic ? 100.0 : 120.0
        var result: [CurveSparklinePoint] = []
        var cursor = 0
        for index in 0..<count {
            let segWater = max(flows[index], 1)
            let startX = Double(cursor) / Double(totalWater)
            cursor += segWater
            let endX = Double(cursor) / Double(totalWater)
            let target = min(max(Double(curve.targets[index]) / maxTarget, 0), 1)
            let isFlow = curve.variableFlowLogic && index > 0
            result.append(CurveSparklinePoint(x: startX, y: target, stageIndex: index, isFlow: isFlow))
            result.append(CurveSparklinePoint(x: endX, y: target, stageIndex: index, isFlow: isFlow))
        }
        return result
    }
}
