import HoyiPresentation
import SwiftUI

/// Dual-style boiler temperature instrument with strict in-place target readback (`0pt` layout shift).
/// - **Studio style (`theme.isStudio`)**: Pure squircle instrument card featuring a 5×7 LED dot-matrix
///   current temperature readout (`StudioDotMatrixView`), slim thermal progress bar, `.caption` `theme.pressure`
///   readout, and an integrated Level-2 gray stepper trough (`−` | in-place target | `+`).
/// - **Classic style (`!theme.isStudio`)**: Refined circular sweep dial with `SF Pro Rounded` tabular readouts,
///   `.caption` `theme.pressure`, and a unified Level-2 external control cluster.
/// - Never renders a confirmation banner, toast, or reserved hint row (guaranteed `±0.5pt` `brew_dial_face` lock).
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
    var compact: Bool = false
    var photoWallpaper: Bool = false
    var pausedDuringExtraction: Bool = false
    let onAdjustTarget: (Int) -> Void
    let onToggleHeating: (Bool) -> Void

    @State private var stepperHapticTrigger: Int = 0
    @State private var heatingHapticTrigger: Int = 0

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

    /// Strips `"°C"` suffix for crisp Studio LED dot-matrix digits while preserving `"—"` on stale telemetry.
    private var matrixDigitsText: String {
        let trimmed = currentTemperatureText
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

    private var effectivePressureLineText: String {
        if isSteamBrewPaused {
            return strings.bi("萃取中暂停上报", "Paused while brewing")
        }
        return pressureText
    }

    private var innerCirclePadding: CGFloat {
        max(20, diameter * 0.14)
    }

    var body: some View {
        Group {
            if theme.isStudio {
                studioInstrumentCard
            } else {
                classicDialCard
            }
        }
        .hoyiHaptic(.selection, trigger: stepperHapticTrigger)
        .hoyiHaptic(.softImpact, trigger: heatingHapticTrigger)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Studio Instrument Card (5×7 LED Dot-Matrix + Integrated Stepper Trough)

    private var studioInstrumentCard: some View {
        let faceHeight: CGFloat = compact ? 102 : (diameter >= 196 ? 136 : 114)
        let dotStep: CGFloat = compact ? 3.8 : (diameter >= 196 ? 5.0 : 4.1)
        let dotRadius: CGFloat = compact ? 1.65 : (diameter >= 196 ? 2.15 : 1.78)
        let progress = progressFraction
        let trackColor = theme.homeDialTrack
        let activeBarColor = heatingEnabled ? theme.homeDialProgress : theme.muted

        return VStack(spacing: compact ? 8 : 10) {
            // Top header: title + compact tactile heating switch (`>=48×48pt` hit target)
            HStack(spacing: 6) {
                Text(title)
                    .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 4)

                studioHeatingToggle
            }
            .frame(minHeight: 48, maxHeight: 48)

            // Fixed-height central instrument face (`±0.5pt` vertical & height stability lock)
            VStack(spacing: compact ? 8 : 12) {
                Spacer(minLength: 0)

                HStack(alignment: .top, spacing: 3) {
                    StudioDotMatrixView(
                        text: matrixDigitsText,
                        dotStep: dotStep,
                        dotRadius: dotRadius,
                        onColor: theme.homeDialInk,
                        offColor: theme.homeDialInk.opacity(theme.isDark ? 0.08 : 0.07),
                        showOffDots: true,
                        fallbackRole: .metricHero,
                        fallbackWeight: 700,
                        accessibilityLabelText: currentTemperatureText
                    )
                    if hasNumericTemperature {
                        Text("°C")
                            .hoyiTypography(compact ? .caption : .auxiliary, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)

                // Slim thermal progress bar (`Canvas` prevents layout reflow)
                Canvas { context, size in
                    let barRect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
                    let trackPath = Path(roundedRect: barRect, cornerRadius: size.height / 2)
                    context.fill(trackPath, with: .color(trackColor))

                    if progress > 0.001 {
                        let fillWidth = max(size.height, size.width * CGFloat(progress))
                        let fillRect = CGRect(x: 0, y: 0, width: min(fillWidth, size.width), height: size.height)
                        let fillPath = Path(roundedRect: fillRect, cornerRadius: size.height / 2)
                        context.fill(fillPath, with: .color(activeBarColor))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 3.5)
                .allowsHitTesting(false)

                // Sole authoritative Home pressure readout (`.caption`, 12pt, 500, locked `theme.pressure`)
                // or calm brewing-pause cue when `0x80` extraction telemetry omits steam bytes.
                HStack(spacing: 5) {
                    Circle()
                        .fill(isSteamBrewPaused ? theme.muted.opacity(0.65) : theme.pressure)
                        .frame(width: 5, height: 5)
                    Text(effectivePressureLineText)
                        .hoyiNumericReadout(.caption, weightOverride: 500, rounded: true)
                        .foregroundStyle(isSteamBrewPaused ? theme.muted : theme.pressure)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: faceHeight, maxHeight: faceHeight)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(steam ? "steam_dial_face" : "brew_dial_face")

            // Bottom Level-2 gray stepper trough (`−` | in-place target | `+`)
            HStack(spacing: 0) {
                Button {
                    guard let target = targetTemperatureC else { return }
                    stepperHapticTrigger &+= 1
                    onAdjustTarget(BoilerDialReadbackPolicy.clampedTarget(target - 1, steam: steam))
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(canDecrease ? theme.ink : theme.onDisabled)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
                .disabled(!canDecrease)
                .accessibilityLabel(strings.format("home_boiler_target_decrease", title))
                .accessibilityIdentifier(steam ? "steam_dial_minus" : "brew_dial_minus")

                Spacer(minLength: 2)

                VStack(spacing: 1) {
                    Text(strings.bi("目标", "Target"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                    // Strict in-place target temperature readback (zero confirmation/toast/hint row).
                    Text(targetReadbackText)
                        .hoyiNumericReadout(compact ? .auxiliary : .action, weightOverride: 700, rounded: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityIdentifier(steam ? "steam_dial_target_text" : "brew_dial_target_text")
                }

                Spacer(minLength: 2)

                Button {
                    guard let target = targetTemperatureC else { return }
                    stepperHapticTrigger &+= 1
                    onAdjustTarget(BoilerDialReadbackPolicy.clampedTarget(target + 1, steam: steam))
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(canIncrease ? theme.ink : theme.onDisabled)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
                .disabled(!canIncrease)
                .accessibilityLabel(strings.format("home_boiler_target_increase", title))
                .accessibilityIdentifier(steam ? "steam_dial_plus" : "brew_dial_plus")
            }
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
            .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.top, compact ? 6 : 8)
        .padding(.bottom, compact ? 10 : 14)
        .frame(maxWidth: .infinity)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
    }

    private var studioHeatingToggle: some View {
        let trackFill: Color = {
            if !controlsEnabled { return theme.disabled }
            return heatingEnabled ? theme.switchOn : theme.switchOff
        }()
        let thumbFill: Color = heatingEnabled && theme.isStudio && theme.isDark
            ? Color(red: 0.08, green: 0.08, blue: 0.09)
            : .white
        return Button {
            heatingHapticTrigger &+= 1
            onToggleHeating(!heatingEnabled)
        } label: {
            ZStack(alignment: heatingEnabled ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(trackFill)
                    .frame(width: 42, height: 24)
                Circle()
                    .fill(thumbFill)
                    .frame(width: 20, height: 20)
                    .padding(.horizontal, 2)
                    .shadow(color: Color.black.opacity(0.14), radius: 2, x: 0, y: 1)
            }
            .animation(HoyiMotion.microPress, value: heatingEnabled)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiChrome)
        .disabled(!controlsEnabled)
        .accessibilityLabel(strings(steam ? "machine_settings_steam_heating_toggle" : "machine_settings_brew_heating_toggle"))
        .accessibilityValue(heatingEnabled ? strings.bi("开", "On") : strings.bi("关", "Off"))
        .accessibilityIdentifier(steam ? "steam_dial_heating_toggle" : "brew_dial_heating_toggle")
    }

    // MARK: - Classic Circular Dial Card (`SF Pro Rounded` + Tactile Stepper Cluster)

    private var classicDialCard: some View {
        let trackColor = theme.homeDialTrack
        let activeArcColor = heatingEnabled ? theme.homeDialProgress : theme.muted
        let progress = progressFraction

        return VStack(spacing: compact ? 8 : 10) {
            ZStack {
                Circle()
                    .fill(theme.innerCellFill)

                // Sweep track & progress arc (Canvas avoids animated frame reflow)
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let strokeWidth = max(6.5, size.width * 0.042)
                    let radius = (min(size.width, size.height) - strokeWidth) / 2 - 5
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

                // Readouts strictly inside the inner circle safe area
                VStack(spacing: 4) {
                    Text(title)
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Text(currentTemperatureText)
                        .hoyiNumericReadout(diameter < 196 ? .title : .metricHero, weightOverride: 700, rounded: true)
                        .foregroundStyle(theme.homeDialInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    // Strict in-place target temperature readback (zero confirmation/toast/hint row).
                    Text(targetReadbackText)
                        .hoyiNumericReadout(.compactMetric, weightOverride: 550, rounded: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityIdentifier(steam ? "steam_dial_target_text" : "brew_dial_target_text")

                    Text(effectivePressureLineText)
                        .hoyiNumericReadout(.caption, weightOverride: 500, rounded: true)
                        .foregroundStyle(isSteamBrewPaused ? theme.muted : theme.pressure)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, innerCirclePadding)
                .padding(.vertical, innerCirclePadding)
            }
            .frame(width: diameter, height: diameter)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(steam ? "steam_dial_face" : "brew_dial_face")

            // Compact external control cluster (all hit targets >= 48×48pt, zero reserved feedback row)
            HStack(spacing: 6) {
                Button {
                    guard let target = targetTemperatureC else { return }
                    stepperHapticTrigger &+= 1
                    onAdjustTarget(BoilerDialReadbackPolicy.clampedTarget(target - 1, steam: steam))
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 16, weight: .bold))
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .circle))
                .disabled(!canDecrease)
                .accessibilityLabel(strings.format("home_boiler_target_decrease", title))
                .accessibilityIdentifier(steam ? "steam_dial_minus" : "brew_dial_minus")

                Button {
                    heatingHapticTrigger &+= 1
                    onToggleHeating(!heatingEnabled)
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(heatingEnabled ? theme.homeDialProgress : theme.muted)
                            .frame(width: 8, height: 8)
                        Text(heatingEnabled ? strings.bi("开", "On") : strings.bi("关", "Off"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(heatingEnabled ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                .disabled(!controlsEnabled)
                .accessibilityLabel(strings(steam ? "machine_settings_steam_heating_toggle" : "machine_settings_brew_heating_toggle"))
                .accessibilityIdentifier(steam ? "steam_dial_heating_toggle" : "brew_dial_heating_toggle")

                Button {
                    guard let target = targetTemperatureC else { return }
                    stepperHapticTrigger &+= 1
                    onAdjustTarget(BoilerDialReadbackPolicy.clampedTarget(target + 1, steam: steam))
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .bold))
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .circle))
                .disabled(!canIncrease)
                .accessibilityLabel(strings.format("home_boiler_target_increase", title))
                .accessibilityIdentifier(steam ? "steam_dial_plus" : "brew_dial_plus")
            }
            .frame(minHeight: 48, maxHeight: 48)
        }
        .padding(compact ? 10 : 14)
        .frame(maxWidth: .infinity)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
    }
}
