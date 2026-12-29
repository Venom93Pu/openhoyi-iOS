import HoyiPresentation
import SwiftUI

/// Circular boiler temperature instrument face with strict in-place target readback.
/// - Inside the circle: heading, current temperature (`"—"` when stale), in-place target readback, and pressure only,
///   guaranteeing generous arc clearance even at compact diameters and `1.1×` large font scale.
/// - Outside the circle: compact `>=48×48pt` `−` / heating toggle / `+` controls.
/// - Never renders a confirmation banner, toast, or reserved hint row below the dial (zero layout shift).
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

    private var innerCirclePadding: CGFloat {
        max(22, diameter * 0.145)
    }

    var body: some View {
        let trackColor = theme.homeDialTrack
        let activeArcColor = heatingEnabled ? theme.homeDialProgress : theme.muted
        let progress = progressFraction

        VStack(spacing: 10) {
            ZStack {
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
                        with: .color(trackColor),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )

                    if progress > 0.001 {
                        var active = Path()
                        active.addArc(
                            center: center,
                            radius: radius,
                            startAngle: startAngle,
                            endAngle: Angle.degrees(140 + totalSweep * progress),
                            clockwise: false
                        )
                        context.stroke(
                            active,
                            with: .color(activeArcColor),
                            style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                        )
                    }
                }
                .allowsHitTesting(false)

                // Readouts strictly inside the inner circle safe area (no 48pt buttons colliding with the arc).
                VStack(spacing: 4) {
                    Text(title)
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Text(currentTemperatureText)
                        .hoyiTypography(diameter < 196 ? .title : .largeValue, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    // Strict in-place target temperature readback (no confirmation/toast/hint row).
                    Text(targetReadbackText)
                        .hoyiTypography(.compactMetric, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityIdentifier(steam ? "steam_dial_target_text" : "brew_dial_target_text")

                    Text(pressureText)
                        .hoyiTypography(.navBottomLabel, weightOverride: 500)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, innerCirclePadding)
                .padding(.vertical, innerCirclePadding)
            }
            .frame(width: diameter, height: diameter)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(steam ? "steam_dial_face" : "brew_dial_face")

            // Compact external control cluster (all hit targets >= 48×48pt, zero reserved feedback row).
            HStack(spacing: 8) {
                Button {
                    guard let target = targetTemperatureC else { return }
                    onAdjustTarget(BoilerDialReadbackPolicy.clampedTarget(target - 1, steam: steam))
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(canDecrease ? theme.ink : theme.onDisabled)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(Circle().fill(canDecrease ? theme.selected : theme.disabled.opacity(0.65)))
                }
                .buttonStyle(.plain)
                .disabled(!canDecrease)
                .accessibilityLabel(strings.format("home_boiler_target_decrease", title))
                .accessibilityIdentifier(steam ? "steam_dial_minus" : "brew_dial_minus")

                Button {
                    onToggleHeating(!heatingEnabled)
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(heatingEnabled ? theme.homeDialProgress : theme.muted)
                            .frame(width: 8, height: 8)
                        Text(heatingEnabled ? strings.bi("开", "On") : strings.bi("关", "Off"))
                            .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                            .foregroundStyle(controlsEnabled ? theme.ink : theme.onDisabled)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(Capsule().fill(heatingEnabled ? theme.homeSelected : theme.disabled.opacity(0.65)))
                    .overlay(Capsule().stroke(heatingEnabled ? theme.homeDialProgress.opacity(0.45) : theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!controlsEnabled)
                .accessibilityLabel(strings(steam ? "machine_settings_steam_heating_toggle" : "machine_settings_brew_heating_toggle"))
                .accessibilityIdentifier(steam ? "steam_dial_heating_toggle" : "brew_dial_heating_toggle")

                Button {
                    guard let target = targetTemperatureC else { return }
                    onAdjustTarget(BoilerDialReadbackPolicy.clampedTarget(target + 1, steam: steam))
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(canIncrease ? theme.ink : theme.onDisabled)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(Circle().fill(canIncrease ? theme.selected : theme.disabled.opacity(0.65)))
                }
                .buttonStyle(.plain)
                .disabled(!canIncrease)
                .accessibilityLabel(strings.format("home_boiler_target_increase", title))
                .accessibilityIdentifier(steam ? "steam_dial_plus" : "brew_dial_plus")
            }
        }
        .accessibilityElement(children: .contain)
    }
}
