import HoyiPresentation
import HoyiSession
import SwiftUI

/// Minimal 2-state status card enforcing a strict `0pt` geometry invariant between `.standby`
/// (including `holdingReady`) and `.warming`: fixed height, padding, background, and border.
/// Only the status dot turns amber (`● 预热`) and the trailing button swaps to `取消预热`.
struct PreheatShellStatusCard: View {
    enum LayoutVariant {
        case rail
        case compactChip
    }

    let snapshot: PreheatShellSnapshot
    let coffeeState: DeviceState
    let sleepRaw: Int?
    let isBrewing: Bool
    let variant: LayoutVariant
    var compact: Bool = false
    var etaInlineText: String? = nil
    let onAction: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private static let railCardHeight: CGFloat = 90
    private static let compactRailCardHeight: CGFloat = 82
    private static let actionSlotHeight: CGFloat = 48
    private static let compactActionSlotHeight: CGFloat = 48

    private var statusDotColor: Color {
        if snapshot.isWarming {
            return PreheatShellPolicy.amberDotColor(dark: theme.isDark).color
        }
        if isBrewing {
            return theme.pressure
        }
        if coffeeState == .ready && sleepRaw == 1 {
            return theme.muted
        }
        if coffeeState == .ready {
            return theme.success
        }
        return theme.muted
    }

    private var normalizedEtaInlineText: String? {
        guard let raw = etaInlineText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var statusLabel: String {
        if snapshot.isWarming {
            return normalizedEtaInlineText ?? strings("preheat_nav_status_warming")
        }
        if isBrewing {
            return strings("task_shell_machine_extraction")
        }
        if coffeeState == .ready && sleepRaw == 1 {
            return strings("task_shell_machine_asleep")
        }
        if coffeeState == .ready {
            return normalizedEtaInlineText ?? strings("task_shell_machine_awake")
        }
        return strings("task_shell_machine_unavailable")
    }

    private var actionLabel: String {
        if snapshot.isWarming {
            return strings("preheat_nav_cancel")
        }
        if coffeeState == .ready && sleepRaw == 1 {
            return strings("task_shell_action_wake_on_machine")
        }
        return strings("task_shell_action_sleep")
    }

    private var actionDisabled: Bool {
        if snapshot.isWarming {
            return !snapshot.canCancel
        }
        return coffeeState != .ready || sleepRaw == 1 || isBrewing
    }

    var body: some View {
        switch variant {
        case .rail:
            railCard
        case .compactChip:
            compactChip
        }
    }

    private var railCard: some View {
        let cardHeight = compact ? Self.compactRailCardHeight : Self.railCardHeight
        let buttonHeight = compact ? Self.compactActionSlotHeight : Self.actionSlotHeight
        let statusRowHeight: CGFloat = compact ? 18 : 20
        let cardInset: CGFloat = compact ? 6 : 7
        let cardShape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        let actionRadius = max(8, theme.cardRadius - cardInset)
        let actionShape = RoundedRectangle(cornerRadius: actionRadius, style: .continuous)
        return VStack(alignment: .center, spacing: compact ? 4 : 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Text(statusLabel)
                    .hoyiTypography(compact ? .navBottomLabel : .caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
            }
            .frame(maxWidth: .infinity, minHeight: statusRowHeight, maxHeight: statusRowHeight, alignment: .center)

            Button(action: onAction) {
                Text(actionLabel)
                    .hoyiTypography(compact ? .navBottomLabel : .navRailCompactLabel, weightOverride: 550, singleLine: true)
                    .foregroundStyle(actionDisabled ? theme.onDisabled : theme.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: buttonHeight, maxHeight: buttonHeight)
                    .background(
                        actionShape.fill(actionDisabled ? theme.disabled : theme.selected)
                    )
            }
            .buttonStyle(.hoyiChrome)
            .disabled(actionDisabled)
            .accessibilityLabel(actionLabel)
            .accessibilityIdentifier("preheat_rail_action")
        }
        .padding(cardInset)
        .frame(maxWidth: .infinity, minHeight: cardHeight, maxHeight: cardHeight, alignment: .center)
        .background(cardShape.fill(theme.surface))
        .overlay(cardShape.strokeBorder(theme.cardBorderStroke, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preheat_rail_card")
    }

    @ViewBuilder
    private var compactChip: some View {
        // Secondary header chip stays hidden unless actively warming (`0pt` footprint otherwise).
        if snapshot.showsSecondaryChip {
            Button(action: onAction) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 8, height: 8)
                    Text(statusLabel)
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("· \(strings("preheat_nav_cancel"))")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.surface)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
                )
            }
            .buttonStyle(.hoyiChrome)
            .disabled(!snapshot.canCancel)
            .accessibilityIdentifier("preheat_compact_chip")
        }
    }
}
