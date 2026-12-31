import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// Full-screen Studio industrial Bar Standby Dashboard overlay designed for distance legibility
/// across an espresso bar on both iPad 11"/13" landscape and iPhone 18 Pro Max portrait/landscape.
///
/// Safety invariants:
/// - Automatically dismissed by `AdaptiveRootShell` whenever `BarStandbyPolicy.mustDismiss(...)`
///   becomes `true` (blocking alarm `0xBFFF`, downlink unresponsive, active/passive shot, or any
///   safety recovery banner) so hardware safety notices are NEVER obscured.
/// - Honestly respects `0x80` steam-byte isolation (never fabricates stale steam temperatures).
/// - All static section boundaries apply `.hoyiTypeBoundary()` to preserve the iOS 1 MB real-device
///   main-thread stack margin, and all controls meet `>= 48×48pt` touch targets.
struct BarStandbyDashboardView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision
    let onExit: () -> Void

    @State private var softHapticTrigger: Int = 0
    @State private var mediumHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiIsPortrait) private var isPortrait

    private var machineActionBlocked: Bool {
        store.coffeeState != .ready
            || store.sleepRaw == 1
            || store.isShotActiveOrUnsettled
            || store.manualShotActive
            || store.rightLeverAutoActive
            || store.isUnknownOutcomeActive
            || store.hasBlockingAlarm
            || store.controlUnresponsive
    }

    private var cancelPreheatDisabled: Bool {
        store.coffeeState != .ready
            || store.sleepRaw == 1
            || store.isShotActiveOrUnsettled
            || store.manualShotActive
            || store.rightLeverAutoActive
            || store.controlUnresponsive
    }

    private var activeTargetC: Int {
        store.activeCurveTemperatureC ?? 93
    }

    private var standbyBeanDisplay: BarStandbyBeanDisplay {
        resolveBeanDisplay()
    }

    private var canvasBackground: Color {
        theme.isDark ? Color(red: 0.047, green: 0.051, blue: 0.059) : theme.homePage
    }

    var body: some View {
        let readings = store.machineHomeReadings
        let settings = store.latestSettings

        GeometryReader { geometry in
            let wideLandscape = !isPortrait && geometry.size.width >= 600
            let compactHeight = geometry.size.height <= 460
            let horizontalPad: CGFloat = wideLandscape ? (compactHeight ? 16 : 28) : 16
            let verticalGap: CGFloat = compactHeight ? 10 : (wideLandscape ? 18 : 14)

            ZStack {
                canvasBackground
                    .ignoresSafeArea()

                VStack(spacing: verticalGap) {
                    BarStandbyTopHeader(
                        curveName: store.activeCurveDisplayName,
                        preheatSnapshot: store.preheatSnapshot,
                        isMock: store.runtimeMode == .mock,
                        isAsleep: store.sleepRaw == 1,
                        compact: compactHeight || !wideLandscape
                    )
                    .hoyiTypeBoundary()

                    if !readings.isFresh && !store.isWithinReadbackTelemetryGrace {
                        BarStandbyStaleTelemetryStrip()
                            .hoyiTypeBoundary()
                    }

                    if wideLandscape {
                        landscapeDialContent(
                            readings: readings,
                            settings: settings,
                            availableWidth: max(320, geometry.size.width - horizontalPad * 2),
                            compactHeight: compactHeight
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .hoyiTypeBoundary()
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: verticalGap) {
                                BarStandbyBoilerDialCard(
                                    title: strings("home_brew_boiler"),
                                    temperatureText: readings.brewTemperature,
                                    pressureText: readings.brewPressure,
                                    targetTemperatureC: store.effectiveBrewTargetC ?? settings?.brewTemperatureC,
                                    currentTemperatureC: readings.correctedBrewTempC,
                                    heatingEnabled: settings?.brewHeating ?? false,
                                    steam: false,
                                    pausedDuringExtraction: false,
                                    dotStep: 6.2,
                                    dotRadius: 2.65,
                                    compact: false
                                )
                                .hoyiTypeBoundary()

                                BarStandbyBoilerDialCard(
                                    title: strings("home_steam_boiler"),
                                    temperatureText: readings.steamTemperature,
                                    pressureText: readings.steamPressure,
                                    targetTemperatureC: store.effectiveSteamTargetC ?? settings?.steamTemperatureC,
                                    currentTemperatureC: readings.steamTempC,
                                    heatingEnabled: settings?.steamHeating ?? false,
                                    steam: true,
                                    pausedDuringExtraction: readings.steamPausedDuringExtraction,
                                    dotStep: 6.2,
                                    dotRadius: 2.65,
                                    compact: false
                                )
                                .hoyiTypeBoundary()

                                BarStandbyStatusAndBeanStrip(
                                    coffeeConnected: store.coffeeState == .ready,
                                    coffeeAsleep: store.sleepRaw == 1,
                                    scaleConnected: store.scaleState == .ready,
                                    scaleWeightText: store.freshWeightText,
                                    scaleBatteryPercent: store.latestScaleBatteryPercent,
                                    beanDisplay: standbyBeanDisplay,
                                    stacked: true
                                )
                                .hoyiTypeBoundary()
                            }
                            .padding(.vertical, 2)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    BarStandbyBottomActionBar(
                        preheatSnapshot: store.preheatSnapshot,
                        activeTargetC: activeTargetC,
                        preheatTargetC: store.preheatTargetC,
                        machineActionBlocked: machineActionBlocked,
                        cancelPreheatDisabled: cancelPreheatDisabled,
                        compact: compactHeight || !wideLandscape,
                        onStartPreheat: {
                            mediumHapticTrigger &+= 1
                            Task {
                                await store.startPreheat(
                                    targetC: activeTargetC,
                                    curveName: store.activeCurveDisplayName
                                )
                            }
                        },
                        onCancelPreheat: {
                            mediumHapticTrigger &+= 1
                            Task { await store.cancelPreheat() }
                        },
                        onSleep: {
                            softHapticTrigger &+= 1
                            Task { await store.sleepNow() }
                        },
                        onExit: {
                            softHapticTrigger &+= 1
                            onExit()
                        }
                    )
                    .hoyiTypeBoundary()
                }
                .padding(.horizontal, horizontalPad)
                .padding(.top, compactHeight ? 8 : 14)
                .padding(.bottom, compactHeight ? 8 : 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .hoyiTypeBoundary()
        .hoyiHaptic(.softImpact, trigger: softHapticTrigger)
        .hoyiHaptic(.mediumImpact, trigger: mediumHapticTrigger)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bar_standby_dashboard")
    }

    private func landscapeDialContent(
        readings: MachineHomeReadings,
        settings: CoffeeSettings?,
        availableWidth: CGFloat,
        compactHeight: Bool
    ) -> some View {
        let dotStep: CGFloat = compactHeight
            ? 5.0
            : min(8.6, max(6.2, availableWidth / 136.0))
        let dotRadius: CGFloat = dotStep * 0.43

        return VStack(spacing: compactHeight ? 10 : 18) {
            HStack(spacing: compactHeight ? 12 : 20) {
                BarStandbyBoilerDialCard(
                    title: strings("home_brew_boiler"),
                    temperatureText: readings.brewTemperature,
                    pressureText: readings.brewPressure,
                    targetTemperatureC: store.effectiveBrewTargetC ?? settings?.brewTemperatureC,
                    currentTemperatureC: readings.correctedBrewTempC,
                    heatingEnabled: settings?.brewHeating ?? false,
                    steam: false,
                    pausedDuringExtraction: false,
                    dotStep: dotStep,
                    dotRadius: dotRadius,
                    compact: compactHeight
                )
                .hoyiTypeBoundary()

                BarStandbyBoilerDialCard(
                    title: strings("home_steam_boiler"),
                    temperatureText: readings.steamTemperature,
                    pressureText: readings.steamPressure,
                    targetTemperatureC: store.effectiveSteamTargetC ?? settings?.steamTemperatureC,
                    currentTemperatureC: readings.steamTempC,
                    heatingEnabled: settings?.steamHeating ?? false,
                    steam: true,
                    pausedDuringExtraction: readings.steamPausedDuringExtraction,
                    dotStep: dotStep,
                    dotRadius: dotRadius,
                    compact: compactHeight
                )
                .hoyiTypeBoundary()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            BarStandbyStatusAndBeanStrip(
                coffeeConnected: store.coffeeState == .ready,
                coffeeAsleep: store.sleepRaw == 1,
                scaleConnected: store.scaleState == .ready,
                scaleWeightText: store.freshWeightText,
                scaleBatteryPercent: store.latestScaleBatteryPercent,
                beanDisplay: standbyBeanDisplay,
                stacked: false
            )
            .hoyiTypeBoundary()
        }
    }

    private func resolveBeanDisplay() -> BarStandbyBeanDisplay {
        switch store.effectiveBeanState {
        case .defaultReady(let batchId, _, let beanName, _):
            if let batch = store.beanBalances.first(where: { $0.batch.id == batchId }) {
                let estimate = store.cupEstimate(for: batch)
                return BarStandbyBeanDisplay(
                    name: beanName,
                    gramsText: "\(BeanQuantity.formatGrams(max(0, batch.balanceMg))) g",
                    cupsDisplay: estimate?.remainingCupsDisplay,
                    isLessThanOneCup: estimate?.isLessThanOneCup ?? false,
                    useSingularCupUnit: estimate?.useSingularUnit ?? false
                )
            }
            return BarStandbyBeanDisplay(name: beanName, gramsText: nil, cupsDisplay: nil, isLessThanOneCup: false, useSingularCupUnit: false)

        case .defaultInsufficient(let batchId, _, let beanName, let remainingMg, _):
            let grams = "\(BeanQuantity.formatGrams(max(0, remainingMg))) g"
            let batch = store.beanBalances.first(where: { $0.batch.id == batchId })
            let estimate = batch.flatMap { store.cupEstimate(for: $0) }
            return BarStandbyBeanDisplay(
                name: beanName,
                gramsText: grams,
                cupsDisplay: remainingMg > 0 ? "<1" : (estimate?.remainingCupsDisplay ?? "0"),
                isLessThanOneCup: remainingMg > 0,
                useSingularCupUnit: true
            )

        case .skippedForNextShot(_, let beanName, _, let batchId):
            if let batch = store.beanBalances.first(where: { $0.batch.id == batchId }) {
                let estimate = store.cupEstimate(for: batch)
                return BarStandbyBeanDisplay(
                    name: beanName,
                    gramsText: "\(BeanQuantity.formatGrams(max(0, batch.balanceMg))) g",
                    cupsDisplay: estimate?.remainingCupsDisplay,
                    isLessThanOneCup: estimate?.isLessThanOneCup ?? false,
                    useSingularCupUnit: estimate?.useSingularUnit ?? false
                )
            }
            return BarStandbyBeanDisplay(name: beanName, gramsText: nil, cupsDisplay: nil, isLessThanOneCup: false, useSingularCupUnit: false)

        case .explicitOverride(let dose, _, _):
            if let batch = store.beanBalances.first(where: { $0.batch.id == dose.batchId }) {
                let estimate = store.cupEstimate(for: batch)
                return BarStandbyBeanDisplay(
                    name: dose.beanName,
                    gramsText: "\(BeanQuantity.formatGrams(max(0, batch.balanceMg))) g",
                    cupsDisplay: estimate?.remainingCupsDisplay,
                    isLessThanOneCup: estimate?.isLessThanOneCup ?? false,
                    useSingularCupUnit: estimate?.useSingularUnit ?? false
                )
            }
            return BarStandbyBeanDisplay(name: dose.beanName, gramsText: nil, cupsDisplay: nil, isLessThanOneCup: false, useSingularCupUnit: false)

        case .defaultDepleted(_, let beanName), .defaultArchived(_, let beanName):
            return BarStandbyBeanDisplay(name: beanName, gramsText: "0 g", cupsDisplay: "0", isLessThanOneCup: false, useSingularCupUnit: false)

        case .defaultMissing(_, let beanName):
            return BarStandbyBeanDisplay(
                name: beanName ?? strings.bi("未设置默认豆", "No default bean"),
                gramsText: nil,
                cupsDisplay: nil,
                isLessThanOneCup: false,
                useSingularCupUnit: false
            )

        case .none:
            if let summary = store.beanInventoryCupSummary {
                return BarStandbyBeanDisplay(
                    name: strings.bi("在库咖啡豆总余量", "Active Bean Stock"),
                    gramsText: nil,
                    cupsDisplay: summary.isLessThanOneCup ? "<1" : String(summary.totalRemainingCups),
                    isLessThanOneCup: summary.isLessThanOneCup,
                    useSingularCupUnit: summary.isLessThanOneCup || summary.totalRemainingCups == 1
                )
            }
            return BarStandbyBeanDisplay(
                name: strings.bi("未设置默认豆", "No default bean"),
                gramsText: nil,
                cupsDisplay: nil,
                isLessThanOneCup: false,
                useSingularCupUnit: false
            )
        }
    }
}

// MARK: - Subviews (Isolated with `.hoyiTypeBoundary()` for 1 MB Real-Device Stack Safety)

private struct BarStandbyBeanDisplay: Equatable {
    let name: String
    let gramsText: String?
    let cupsDisplay: String?
    let isLessThanOneCup: Bool
    let useSingularCupUnit: Bool
}

private struct BarStandbyTopHeader: View {
    let curveName: String?
    let preheatSnapshot: PreheatShellSnapshot
    let isMock: Bool
    let isAsleep: Bool
    let compact: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("OpenHOYI")
                        .hoyiTypography(compact ? .section : .title, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)

                    Text(strings.bi("吧台看板", "Bar Standby"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                }

                if let curveName, !curveName.isEmpty {
                    Text(curveName)
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if preheatSnapshot.isWarming {
                HStack(spacing: 5) {
                    Circle()
                        .fill(theme.preheatAmber)
                        .frame(width: 7, height: 7)
                    Text(strings.bi(
                        "预热 \(preheatSnapshot.targetC.map { "\($0)°C" } ?? "")",
                        "Warming \(preheatSnapshot.targetC.map { "\($0)°C" } ?? "")"
                    ))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(theme.warningSurface))
                .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder, lineWidth: 0.75))
            } else if preheatSnapshot.holdingReady {
                HStack(spacing: 5) {
                    Circle()
                        .fill(theme.success)
                        .frame(width: 7, height: 7)
                    Text(strings.bi(
                        "保温就绪 \(preheatSnapshot.targetC.map { "\($0)°C" } ?? "")",
                        "Ready \(preheatSnapshot.targetC.map { "\($0)°C" } ?? "")"
                    ))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(theme.innerCellFill))
            } else if isAsleep {
                HStack(spacing: 5) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.muted)
                    Text(strings.bi("休眠中", "Asleep"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(theme.innerCellFill))
            }

            if isMock {
                HStack(spacing: 4) {
                    Circle()
                        .fill(theme.preheatAmber)
                        .frame(width: 6, height: 6)
                    Text(strings.bi("模拟沙盒", "Demo"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule(style: .continuous).fill(theme.warningSurface))
                .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder.opacity(0.75), lineWidth: 0.5))
            }
        }
    }
}

private struct BarStandbyStaleTelemetryStrip: View {
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
            Text(strings.bi("设备数据超过 1.5s 未更新，暂显示 —", "Machine data paused (>1.5s); showing —"))
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: false)
    }
}

private struct BarStandbyBoilerDialCard: View {
    let title: String
    let temperatureText: String
    let pressureText: String
    let targetTemperatureC: Int?
    let currentTemperatureC: Double?
    let heatingEnabled: Bool
    let steam: Bool
    let pausedDuringExtraction: Bool
    let dotStep: CGFloat
    let dotRadius: CGFloat
    let compact: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var matrixDigitsText: String {
        let trimmed = temperatureText
            .replacingOccurrences(of: "°C", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? MachineHomeReadings.placeholder : trimmed
    }

    private var hasNumericTemperature: Bool {
        matrixDigitsText != MachineHomeReadings.placeholder
            && matrixDigitsText != "-"
            && matrixDigitsText != "--"
    }

    private var isSteamBrewPaused: Bool {
        steam && pausedDuringExtraction && !hasNumericTemperature
    }

    private var progressFraction: Double {
        let range = steam ? BoilerDialReadbackPolicy.steamRangeC : BoilerDialReadbackPolicy.brewRangeC
        guard let current = currentTemperatureC, let target = targetTemperatureC else { return 0 }
        let clamped = min(max(current, Double(range.lowerBound) - 10), Double(range.upperBound) + 5)
        let ratio = (clamped - Double(range.lowerBound) + 10) / max(Double(target - range.lowerBound) + 10, 1)
        return min(max(ratio, 0), 1)
    }

    var body: some View {
        let trackColor = theme.homeDialTrack
        let activeBarColor = heatingEnabled ? theme.homeDialProgress : theme.muted
        let progress = progressFraction

        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            HStack(spacing: 8) {
                Text(title)
                    .hoyiTypography(compact ? .auxiliary : .section, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    Circle()
                        .fill(heatingEnabled ? theme.temperature : theme.muted.opacity(0.6))
                        .frame(width: 7, height: 7)
                    Text(heatingEnabled ? strings.bi("加热开", "Heat On") : strings.bi("加热关", "Heat Off"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(heatingEnabled ? theme.ink : theme.muted)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule(style: .continuous).fill(theme.innerCellFill))
            }

            Spacer(minLength: 0)

            HStack(alignment: .top, spacing: 5) {
                StudioDotMatrixView(
                    text: matrixDigitsText,
                    dotStep: dotStep,
                    dotRadius: dotRadius,
                    onColor: theme.homeDialInk,
                    offColor: theme.homeDialInk.opacity(theme.isDark ? 0.09 : 0.07),
                    showOffDots: true,
                    fallbackRole: .metricHero,
                    fallbackWeight: 700,
                    forceMatrix: true,
                    accessibilityLabelText: temperatureText
                )
                if hasNumericTemperature {
                    Text("°C")
                        .hoyiTypography(compact ? .auxiliary : .section, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            Spacer(minLength: 0)

            Canvas { context, size in
                let trackRect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
                context.fill(Path(roundedRect: trackRect, cornerRadius: size.height / 2), with: .color(trackColor))
                if progress > 0.001 {
                    let fillW = min(size.width, max(size.height, size.width * CGFloat(progress)))
                    let fillRect = CGRect(x: 0, y: 0, width: fillW, height: size.height)
                    context.fill(Path(roundedRect: fillRect, cornerRadius: size.height / 2), with: .color(activeBarColor))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 4 : 5)
            .allowsHitTesting(false)

            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isSteamBrewPaused ? theme.muted.opacity(0.65) : theme.pressure)
                        .frame(width: 6, height: 6)
                    Text(isSteamBrewPaused
                        ? strings.bi("萃取中暂停上报", "Paused while brewing")
                        : pressureText)
                        .hoyiNumericReadout(compact ? .caption : .auxiliary, weightOverride: 550, rounded: true)
                        .foregroundStyle(isSteamBrewPaused ? theme.muted : theme.pressure)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Text(strings.bi("目标", "Target"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Text(verbatim: targetTemperatureC.map { "\($0)°C" } ?? "—")
                        .hoyiNumericReadout(compact ? .caption : .auxiliary, weightOverride: 700, rounded: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                }
            }
        }
        .padding(compact ? 14 : 20)
        .frame(maxWidth: .infinity, minHeight: compact ? 156 : 210, maxHeight: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: false)
    }
}

private struct BarStandbyStatusAndBeanStrip: View {
    let coffeeConnected: Bool
    let coffeeAsleep: Bool
    let scaleConnected: Bool
    let scaleWeightText: String
    let scaleBatteryPercent: Int?
    let beanDisplay: BarStandbyBeanDisplay
    let stacked: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var warmGold: Color { theme.tokens.warmGold.color }

    var body: some View {
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        machinePill
                        scalePill
                    }
                    beanCard
                }
            } else {
                HStack(spacing: 12) {
                    machinePill
                    scalePill
                    beanCard
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var machinePill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(coffeeConnected ? (coffeeAsleep ? theme.preheatAmber : theme.success) : theme.muted)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(strings.bi("咖啡机", "Machine"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                Text(coffeeConnected
                    ? (coffeeAsleep ? strings.bi("休眠中", "Asleep") : strings("home_connected"))
                    : strings("task_shell_machine_unavailable"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius, photoWallpaper: false)
    }

    private var scalePill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(scaleConnected ? theme.success : theme.muted)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(strings("home_scale"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                    if scaleConnected, let battery = scaleBatteryPercent {
                        Text(verbatim: "\(battery)%")
                            .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                }
                Text(scaleConnected ? scaleWeightText : strings("scale_disconnected"))
                    .hoyiNumericReadout(.caption, weightOverride: 700, rounded: true)
                    .foregroundStyle(scaleConnected ? theme.weight : theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius, photoWallpaper: false)
    }

    private var beanCard: some View {
        let highlightColor: Color = beanDisplay.isLessThanOneCup ? warmGold : theme.ink
        let cupUnit = strings(beanDisplay.useSingularCupUnit ? "bean_detail_cup_unit_singular" : "bean_detail_cup_unit")

        return HStack(spacing: 10) {
            Image(systemName: "leaf.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(beanDisplay.isLessThanOneCup ? warmGold : theme.muted)

            VStack(alignment: .leading, spacing: 1) {
                Text(beanDisplay.name)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                if let grams = beanDisplay.gramsText {
                    Text(verbatim: grams)
                        .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(beanDisplay.isLessThanOneCup ? warmGold : theme.muted)
                        .monospacedDigit()
                }
            }

            Spacer(minLength: 4)

            if let cups = beanDisplay.cupsDisplay {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: cups)
                        .hoyiNumericReadout(.section, weightOverride: 700, rounded: true)
                        .foregroundStyle(highlightColor)
                    Text(cupUnit)
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(highlightColor)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(beanDisplay.isLessThanOneCup ? warmGold.opacity(theme.isDark ? 0.22 : 0.14) : theme.innerCellFill)
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.cardRadius, photoWallpaper: false)
    }
}

private struct BarStandbyBottomActionBar: View {
    let preheatSnapshot: PreheatShellSnapshot
    let activeTargetC: Int
    let preheatTargetC: Int?
    let machineActionBlocked: Bool
    let cancelPreheatDisabled: Bool
    let compact: Bool
    let onStartPreheat: () -> Void
    let onCancelPreheat: () -> Void
    let onSleep: () -> Void
    let onExit: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            if preheatSnapshot.isWarming || preheatSnapshot.holdingReady {
                Button(action: onCancelPreheat) {
                    HStack(spacing: 6) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(cancelPreheatDisabled ? theme.onDisabled : theme.preheatAmber)
                        Text(preheatSnapshot.isWarming
                            ? strings("preheat_nav_cancel")
                            : strings.bi("取消保温", "Cancel Hold"))
                            .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                            .foregroundStyle(cancelPreheatDisabled ? theme.onDisabled : theme.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .hoyiSurface(.semanticWarning, cornerRadius: theme.controlRadius, photoWallpaper: false)
                }
                .buttonStyle(.hoyiChrome)
                .disabled(cancelPreheatDisabled)
                .accessibilityIdentifier("bar_standby_cancel_preheat_button")
            } else {
                Button(action: onStartPreheat) {
                    HStack(spacing: 6) {
                        Image(systemName: "flame")
                            .font(.system(size: 14, weight: .semibold))
                        Text("\(strings("extraction_notice_cta_preheat")) \(activeTargetC)°C")
                            .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.controlRadius)))
                .disabled(machineActionBlocked)
                .accessibilityIdentifier("bar_standby_preheat_button")
            }

            Button(action: onSleep) {
                HStack(spacing: 6) {
                    Image(systemName: "moon.zzz")
                        .font(.system(size: 14, weight: .semibold))
                    Text(strings("task_shell_action_sleep"))
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.controlRadius)))
            .disabled(machineActionBlocked)
            .accessibilityIdentifier("bar_standby_sleep_button")

            Button(action: onExit) {
                HStack(spacing: 6) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                    Text(strings.bi("退出看板", "Exit"))
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.controlRadius)))
            .accessibilityLabel(strings.bi("退出吧台待机看板", "Exit Bar Standby Dashboard"))
            .accessibilityIdentifier("bar_standby_exit_button")
        }
        .frame(maxWidth: .infinity)
    }
}
