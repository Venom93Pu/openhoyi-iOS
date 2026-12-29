import HoyiPresentation
import SwiftUI

/// Circular boiler temperature instrument face with strict in-place target readback.
/// Never renders a confirmation banner, toast, or reserved hint row below the dial,
/// preventing layout shifts while awaiting device readback.
struct BoilerTemperatureDialView: View {
    let title: String
    let currentTemperatureC: Double?
    let currentTemperatureText: String
    let pressureText: String
    let targetTemperatureC: Int?
    let heatingEnabled: Bool
    let steam: Bool
    let controlsEnabled: Bool
    let diameter: CGFloat
    let onAdjustTarget: (Int) -> Void
    let onToggleHeating: (Bool) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var range: ClosedRange<Int> {
        steam ? BoilerDialReadbackPolicy.steamRangeC : BoilerDialReadbackPolicy.brewRangeC
    }

    private var progressFraction: Double {
        guard let current = currentTemperatureC, let target = targetTemperatureC else { return 0 }
        let span = Double(range.upperBound - range.lowerBound)
        guard span > 0 else { return 0 }
        let clamped = min(max(current, Double(range.lowerBound) - 10), Double(range.upperBound) + 5)
        let ratio = (clamped - Double(range.lowerBound) + 10) / max(Double(target - range.lowerBound) + 10, 1)
        return min(max(ratio, 0), 1)
    }

    private var targetReadbackText: String {
        BoilerDialReadbackPolicy.displayTargetText(
            targetC: targetTemperatureC,
            heatingEnabled: heatingEnabled
        )
    }

    private var canDecrease: Bool {
        guard controlsEnabled, let target = targetTemperatureC else { return false }
        return target > range.lowerBound
    }

    private var canIncrease: Bool {
        guard controlsEnabled, let target = targetTemperatureC else { return false }
        return target < range.upperBound
    }

    var body: some View {
        ZStack {
            // Circular instrument face
            Circle()
                .fill(theme.surface)
                .overlay(
                    Circle()
                        .stroke(theme.homeDialBorder, lineWidth: 1.5)
                )

            // Sweep track & progress arc (Canvas avoids animated frame reflow)
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let strokeWidth = max(6, size.width * 0.038)
                let radius = (min(size.width, size.height) - strokeWidth) / 2 - 6
                let startAngle = Angle.degrees(140)
                let totalSweep = 260.0

                var track = Path()
                track.addArc(
                    center: center,
                    radius: radius,
                    startAngle: startAngle,
                    endAngle: Angle.degrees(140 + totalSweep),
                    clockwise: false
                )
                context.stroke(
                    track,
                    with: .color(theme.homeDialTrack),
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                )

                if progressFraction > 0.001 {
                    var active = Path()
                    active.addArc(
                        center: center,
                        radius: radius,
                        startAngle: startAngle,
                        endAngle: Angle.degrees(140 + totalSweep * progressFraction),
                        clockwise: false
                    )
                    context.stroke(
                        active,
                        with: .color(heatingEnabled ? theme.homeDialProgress : theme.muted),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )
                }
            }
            .allowsHitTesting(false)

            // Centered readouts & strict in-place target step controls
            VStack(spacing: 4) {
                Text(title)
                    .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                // Current boiler reading ("—" when stale)
                Text(currentTemperatureText)
                    .hoyiTypography(diameter < 210 ? .title : .largeValue, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(maxWidth: diameter * 0.78)

                // In-place target readback row flanked by 48×48pt step buttons
                HStack(spacing: 4) {
                    Button {
                        guard let target = targetTemperatureC else { return }
                        onAdjustTarget(BoilerDialReadbackPolicy.clampedTarget(target - 1, steam: steam))
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(canDecrease ? theme.ink : theme.onDisabled)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Circle().fill(canDecrease ? theme.selected : theme.disabled.opacity(0.6)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canDecrease)
                    .accessibilityLabel(strings.format("home_boiler_target_decrease", title))

                    Text(targetReadbackText)
                        .hoyiTypography(.compactMetric, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(minWidth: 56)

                    Button {
                        guard let target = targetTemperatureC else { return }
                        onAdjustTarget(BoilerDialReadbackPolicy.clampedTarget(target + 1, steam: steam))
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(canIncrease ? theme.ink : theme.onDisabled)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Circle().fill(canIncrease ? theme.selected : theme.disabled.opacity(0.6)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canIncrease)
                    .accessibilityLabel(strings.format("home_boiler_target_increase", title))
                }

                Text(pressureText)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)

                Button {
                    onToggleHeating(!heatingEnabled)
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(heatingEnabled ? theme.homeDialProgress : theme.muted)
                            .frame(width: 8, height: 8)
                        Text(heatingEnabled ? strings.bi("加热开", "Heat On") : strings.bi("加热关", "Heat Off"))
                            .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                            .foregroundStyle(controlsEnabled ? theme.ink : theme.onDisabled)
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(Capsule().fill(heatingEnabled ? theme.homeSelected : theme.disabled.opacity(0.65)))
                    .overlay(Capsule().stroke(heatingEnabled ? theme.homeDialProgress.opacity(0.45) : theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!controlsEnabled)
                .accessibilityLabel(strings(steam ? "machine_settings_steam_heating_toggle" : "machine_settings_brew_heating_toggle"))
            }
            .padding(.horizontal, 12)
        }
        .frame(width: diameter, height: diameter)
        // Strict zero layout shift: no reserved hint/toast/confirmation row below the dial.
        .accessibilityElement(children: .contain)
    }
}
