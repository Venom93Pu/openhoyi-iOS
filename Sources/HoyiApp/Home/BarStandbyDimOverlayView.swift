import HoyiData
import HoyiPresentation
import SwiftUI

/// Pure-black (`#000000`) 5×7 LED dot-matrix OLED dim standby overlay for `BarStandbyDashboardView`.
///
/// Visual & hardware safety invariants:
/// - Renders strictly on `#000000` with `showOffDots: false` (`< 3%` lit pixels).
/// - Displays dual boiler LED readouts (`#D6D3CD` brew, `#78756F` steam) while respecting
///   `0x80` steam-byte isolation (never fabricates stale steam temperatures).
/// - Shifts content smoothly within `±4pt` every 60 seconds via `BarStandbyDimPolicy.pixelShiftOffset(step:)`
///   to mitigate OLED burn-in.
/// - Every static section is guarded with `.hoyiTypeBoundary()` for real-device 1 MB stack safety.
struct BarStandbyDimOverlayView: View {
    let readings: MachineHomeReadings
    let isWithinReadbackGrace: Bool
    let preheatEtaSnapshot: PreheatEtaSnapshot
    let isAsleep: Bool
    let scaleConnected: Bool
    let cupWakeEnabled: Bool
    let beanDisplay: BarStandbyBeanDisplay
    let onTapScreen: () -> Void

    @State private var pixelShiftAnchorDate: Date = Date()
    @State private var scaleBreathPhase: Bool = false

    @Environment(\.hoyiStrings) private var strings
    @Environment(\.hoyiIsPortrait) private var isPortrait

    private static let brewInk = Color(.sRGB, red: 0xD6 / 255.0, green: 0xD3 / 255.0, blue: 0xCD / 255.0, opacity: 1.0)
    private static let steamInk = Color(.sRGB, red: 0x78 / 255.0, green: 0x75 / 255.0, blue: 0x6F / 255.0, opacity: 1.0)
    private static let subtleInk = Color(.sRGB, red: 0x6E / 255.0, green: 0x6B / 255.0, blue: 0x66 / 255.0, opacity: 1.0)
    private static let softLabelInk = Color(.sRGB, red: 0x57 / 255.0, green: 0x54 / 255.0, blue: 0x50 / 255.0, opacity: 1.0)
    private static let warmAmberInk = Color(.sRGB, red: 0xB8 / 255.0, green: 0x8F / 255.0, blue: 0x4E / 255.0, opacity: 1.0)
    private static let calmGreenInk = Color(.sRGB, red: 0x46 / 255.0, green: 0x9B / 255.0, blue: 0x68 / 255.0, opacity: 1.0)
    private static let coolBlueInk = Color(.sRGB, red: 0x5D / 255.0, green: 0x8A / 255.0, blue: 0xA8 / 255.0, opacity: 1.0)

    private var brewDigitsText: String {
        guard readings.isFresh || isWithinReadbackGrace else {
            return MachineHomeReadings.placeholder
        }
        return Self.normalizedDigits(from: readings.brewTemperature)
    }

    private var steamDigitsText: String {
        guard readings.isFresh || isWithinReadbackGrace else {
            return MachineHomeReadings.placeholder
        }
        if readings.steamPausedDuringExtraction {
            let digits = Self.normalizedDigits(from: readings.steamTemperature)
            return Self.isNumericDigits(digits) ? digits : MachineHomeReadings.placeholder
        }
        return Self.normalizedDigits(from: readings.steamTemperature)
    }

    var body: some View {
        let interval = TimeInterval(BarStandbyDimPolicy.pixelShiftIntervalSeconds)

        TimelineView(.periodic(from: pixelShiftAnchorDate, by: interval)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(pixelShiftAnchorDate))
            let step = Int(elapsed / interval)
            let shift = BarStandbyDimPolicy.pixelShiftOffset(step: step)

            GeometryReader { geometry in
                let wideLandscape = !isPortrait && geometry.size.width >= 600
                let compactHeight = geometry.size.height <= 460
                let horizontalPad: CGFloat = wideLandscape ? 36 : 24
                let availableWidth = max(240, geometry.size.width - horizontalPad * 2)
                let brewDotStep: CGFloat = {
                    if wideLandscape {
                        return compactHeight
                            ? 5.6
                            : min(10.0, max(6.8, availableWidth / 124.0))
                    }
                    return min(8.2, max(6.0, availableWidth / 50.0))
                }()
                let steamDotStep: CGFloat = wideLandscape
                    ? brewDotStep
                    : max(5.2, brewDotStep * 0.86)

                ZStack {
                    Color.black
                        .ignoresSafeArea()

                    VStack(spacing: compactHeight ? 12 : 24) {
                        BarStandbyDimTopLine(
                            preheatEtaSnapshot: preheatEtaSnapshot,
                            isAsleep: isAsleep,
                            scaleConnected: scaleConnected,
                            cupWakeEnabled: cupWakeEnabled,
                            scaleBreathPhase: scaleBreathPhase
                        )
                        .hoyiTypeBoundary()

                        Spacer(minLength: 8)

                        BarStandbyDimBoilersSection(
                            brewDigits: brewDigitsText,
                            steamDigits: steamDigitsText,
                            brewAccessibilityText: readings.brewTemperature,
                            steamAccessibilityText: readings.steamTemperature,
                            steamPausedDuringExtraction: readings.steamPausedDuringExtraction,
                            wideLandscape: wideLandscape,
                            compactHeight: compactHeight,
                            brewDotStep: brewDotStep,
                            steamDotStep: steamDotStep
                        )
                        .hoyiTypeBoundary()

                        Spacer(minLength: 8)

                        BarStandbyDimBottomLine(
                            date: context.date,
                            beanDisplay: beanDisplay
                        )
                        .hoyiTypeBoundary()
                    }
                    .padding(.horizontal, horizontalPad)
                    .padding(.vertical, compactHeight ? 14 : 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(x: CGFloat(shift.x), y: CGFloat(shift.y))
                    .animation(
                        HoyiMotion.isDisabledForUITests ? nil : .easeInOut(duration: 0.75),
                        value: step
                    )
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    onTapScreen()
                }
            }
        }
        .onAppear {
            pixelShiftAnchorDate = Date()
            if !HoyiMotion.isDisabledForUITests {
                withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                    scaleBreathPhase = true
                }
            }
        }
        .hoyiTypeBoundary()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(strings.bi("护眼暗屏，轻点返回吧台看板", "OLED Dim Standby, tap to brighten"))
        .accessibilityIdentifier("bar_standby_dim_overlay")
    }

    private static func normalizedDigits(from temperatureText: String) -> String {
        let trimmed = temperatureText
            .replacingOccurrences(of: "°C", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? MachineHomeReadings.placeholder : trimmed
    }

    fileprivate static func isNumericDigits(_ text: String) -> Bool {
        text != MachineHomeReadings.placeholder && text != "-" && text != "--"
    }

    fileprivate static func phaseAccentColor(for phase: PreheatPhase) -> Color {
        switch phase {
        case .heating, .estimating, .stabilizing, .soaking:
            return warmAmberInk
        case .ready:
            return calmGreenInk
        case .cooling:
            return coolBlueInk
        case .unavailable:
            return subtleInk
        }
    }

    fileprivate static var brewColor: Color { brewInk }
    fileprivate static var steamColor: Color { steamInk }
    fileprivate static var subtleColor: Color { subtleInk }
    fileprivate static var softLabelColor: Color { softLabelInk }
    fileprivate static var greenColor: Color { calmGreenInk }
}

// MARK: - Isolated Static Subviews (1 MB Real-Device Stack Safety)

private struct BarStandbyDimTopLine: View {
    let preheatEtaSnapshot: PreheatEtaSnapshot
    let isAsleep: Bool
    let scaleConnected: Bool
    let cupWakeEnabled: Bool
    let scaleBreathPhase: Bool

    @Environment(\.hoyiStrings) private var strings

    private var statusText: String? {
        if let primary = preheatEtaSnapshot.primaryStatusText(language: strings.language) {
            return primary
        }
        if isAsleep {
            return strings.bi("休眠中", "Asleep")
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 12) {
            if let statusText {
                HStack(spacing: 6) {
                    Circle()
                        .fill(BarStandbyDimOverlayView.phaseAccentColor(for: preheatEtaSnapshot.phase))
                        .frame(width: 6, height: 6)
                    Text(statusText)
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(BarStandbyDimOverlayView.subtleColor)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
            }

            if statusText != nil && scaleConnected {
                Text("·")
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(BarStandbyDimOverlayView.softLabelColor)
            }

            if scaleConnected {
                HStack(spacing: 6) {
                    Circle()
                        .fill(BarStandbyDimOverlayView.greenColor)
                        .opacity(HoyiMotion.isDisabledForUITests ? 0.9 : (scaleBreathPhase ? 0.95 : 0.42))
                        .frame(width: 6, height: 6)
                    Text(
                        cupWakeEnabled
                            ? "\(HoyiV011Strings.string("bar_standby_dim_scale_online", language: strings.language)) · \(strings.bi("放杯唤醒", "Cup Wake"))"
                            : HoyiV011Strings.string("bar_standby_dim_scale_online", language: strings.language)
                    )
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(BarStandbyDimOverlayView.subtleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

private struct BarStandbyDimBoilersSection: View {
    let brewDigits: String
    let steamDigits: String
    let brewAccessibilityText: String
    let steamAccessibilityText: String
    let steamPausedDuringExtraction: Bool
    let wideLandscape: Bool
    let compactHeight: Bool
    let brewDotStep: CGFloat
    let steamDotStep: CGFloat

    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        Group {
            if wideLandscape {
                HStack(alignment: .center, spacing: compactHeight ? 32 : 56) {
                    boilerBlock(
                        label: strings("home_brew_boiler"),
                        digits: brewDigits,
                        accessibilityText: brewAccessibilityText,
                        ink: BarStandbyDimOverlayView.brewColor,
                        dotStep: brewDotStep,
                        pausedNote: nil
                    )
                    boilerBlock(
                        label: strings("home_steam_boiler"),
                        digits: steamDigits,
                        accessibilityText: steamAccessibilityText,
                        ink: BarStandbyDimOverlayView.steamColor,
                        dotStep: steamDotStep,
                        pausedNote: steamPausedDuringExtraction && !BarStandbyDimOverlayView.isNumericDigits(steamDigits)
                            ? strings.bi("萃取中暂停上报", "Paused while brewing")
                            : nil
                    )
                }
            } else {
                VStack(spacing: 32) {
                    boilerBlock(
                        label: strings("home_brew_boiler"),
                        digits: brewDigits,
                        accessibilityText: brewAccessibilityText,
                        ink: BarStandbyDimOverlayView.brewColor,
                        dotStep: brewDotStep,
                        pausedNote: nil
                    )
                    boilerBlock(
                        label: strings("home_steam_boiler"),
                        digits: steamDigits,
                        accessibilityText: steamAccessibilityText,
                        ink: BarStandbyDimOverlayView.steamColor,
                        dotStep: steamDotStep,
                        pausedNote: steamPausedDuringExtraction && !BarStandbyDimOverlayView.isNumericDigits(steamDigits)
                            ? strings.bi("萃取中暂停上报", "Paused while brewing")
                            : nil
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func boilerBlock(
        label: String,
        digits: String,
        accessibilityText: String,
        ink: Color,
        dotStep: CGFloat,
        pausedNote: String?
    ) -> some View {
        let hasNumber = BarStandbyDimOverlayView.isNumericDigits(digits)
        let dotRadius = dotStep * 0.42
        return VStack(spacing: compactHeight ? 8 : 12) {
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                .foregroundStyle(BarStandbyDimOverlayView.softLabelColor)
                .lineLimit(1)

            HStack(alignment: .top, spacing: 5) {
                StudioDotMatrixView(
                    text: digits,
                    dotStep: dotStep,
                    dotRadius: dotRadius,
                    onColor: ink,
                    offColor: .clear,
                    showOffDots: false,
                    fallbackRole: .metricHero,
                    fallbackWeight: 700,
                    fallbackColor: ink,
                    forceMatrix: true,
                    accessibilityLabelText: accessibilityText
                )
                if hasNumber {
                    Text("°C")
                        .hoyiTypography(compactHeight ? .caption : .auxiliary, weightOverride: 550, singleLine: true)
                        .foregroundStyle(ink.opacity(0.65))
                        .padding(.top, 2)
                }
            }

            if let pausedNote {
                Text(pausedNote)
                    .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                    .foregroundStyle(BarStandbyDimOverlayView.softLabelColor)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct BarStandbyDimBottomLine: View {
    let date: Date
    let beanDisplay: BarStandbyBeanDisplay

    @Environment(\.hoyiStrings) private var strings

    private var clockText: String {
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        return String(format: "%02d:%02d", locale: Locale(identifier: "en_US_POSIX"), hour, minute)
    }

    private var beanSummaryText: String {
        if let cups = beanDisplay.cupsDisplay {
            let unit = strings(beanDisplay.useSingularCupUnit ? "bean_detail_cup_unit_singular" : "bean_detail_cup_unit")
            return "\(beanDisplay.name) · \(cups) \(unit)"
        }
        return beanDisplay.name
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: clockText)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(BarStandbyDimOverlayView.subtleColor)
                .monospacedDigit()

            Text("·")
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(BarStandbyDimOverlayView.softLabelColor)

            Text(beanSummaryText)
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(BarStandbyDimOverlayView.subtleColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
