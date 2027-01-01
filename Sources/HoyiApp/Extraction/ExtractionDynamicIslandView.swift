import HoyiPresentation
import SwiftUI

private extension ExtractionIslandColorToken {
    var color: Color {
        Color(.sRGB, red: hex.red, green: hex.green, blue: hex.blue, opacity: alpha)
    }
}

/// 9-tier Dynamic Island micro-capsule for the Live Extraction screen.
/// Strict invariants:
/// - `0pt` height when idle (`!state.isVisible`).
/// - At most 1 primary pill renders at a time; remaining alerts fold into `+N ▾`.
/// - Popover explanations never hard-truncate actionable text.
struct ExtractionDynamicIslandView: View {
    @Bindable var store: AppShellStore
    let compact: Bool
    var onRequestReconnect: () -> Void = {}

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let state = store.islandState
        if let primary = state.primaryPill {
            let palette = ExtractionIslandColors.resolve(
                tone: primary.tone,
                studio: theme.isStudio,
                dark: theme.isDark,
                photoWallpaper: store.pageBackgroundConfig.isPhoto
            )

            Group {
                if state.collapsed && primary.dismissible {
                    Button {
                        store.expandIslandFromMini()
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(palette.dot.color)
                                .frame(width: 8, height: 8)
                            Text(miniLabel(for: primary))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .foregroundStyle(palette.ink.color)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(Capsule(style: .continuous).fill(palette.fill.color))
                        .overlay(Capsule(style: .continuous).strokeBorder(palette.border.color, lineWidth: 1))
                    }
                    .buttonStyle(.hoyiChrome)
                } else {
                    HStack(spacing: 8) {
                        Button {
                            store.toggleIslandPopover()
                        } label: {
                            HStack(spacing: 8) {
                                ZStack {
                                    Circle()
                                        .fill(palette.dotHalo.color)
                                        .frame(width: 18, height: 18)
                                    Circle()
                                        .fill(palette.dot.color)
                                        .frame(width: 8, height: 8)
                                }
                                Text(pillLabel(for: primary))
                                    .hoyiTypography(compact ? .caption : .auxiliary, weightOverride: 500, singleLine: true)
                                    .foregroundStyle(palette.ink.color)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 8)
                            .frame(minHeight: CGFloat(ExtractionIslandPolicy.capsuleMinHeightPt))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.hoyiChrome)

                        if state.overflowCount > 0 {
                            Button {
                                store.toggleIslandPopover()
                            } label: {
                                Text("+\(state.overflowCount) ▾")
                                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                    .foregroundStyle(palette.ink.color)
                                    .padding(.horizontal, 10)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                    .background(Capsule(style: .continuous).fill(palette.ink.color.opacity(0.10)))
                            }
                            .buttonStyle(.hoyiChrome)
                            .accessibilityLabel(strings.format("island_more_desc", state.overflowCount))
                        } else if primary.dismissible {
                            Button {
                                store.collapseIslandTop()
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.ink.color)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiChrome)
                            .accessibilityLabel(strings("island_collapse_desc"))
                        }
                    }
                    .padding(.trailing, 4)
                    .background(Capsule(style: .continuous).fill(palette.fill.color))
                    .overlay(Capsule(style: .continuous).strokeBorder(palette.border.color, lineWidth: 1))
                }
            }
            .popover(
                isPresented: Binding(
                    get: { store.islandState.popoverOpen },
                    set: { isOpen in
                        if !isOpen {
                            store.closeIslandPopover()
                        }
                    }
                ),
                arrowEdge: .top
            ) {
                popoverContent(items: state.items, palette: palette)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private func popoverContent(
        items: [ExtractionIslandItem],
        palette: ExtractionIslandPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(strings.format("island_pop_header", items.count))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Spacer()
                Button {
                    store.closeIslandPopover()
                } label: {
                    Text(strings("island_pop_close"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items) { item in
                        popoverRow(for: item)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(16)
        .frame(minWidth: 260, idealWidth: 340, maxWidth: 380, alignment: .leading)
        .background(palette.popoverFill.color)
    }

    private func popoverRow(for item: ExtractionIslandItem) -> some View {
        let rowPalette = ExtractionIslandColors.resolve(
            tone: item.tone,
            studio: theme.isStudio,
            dark: theme.isDark,
            photoWallpaper: store.pageBackgroundConfig.isPhoto
        )
        let rowShape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(rowPalette.dot.color)
                    .frame(width: 8, height: 8)
                Text(popoverTitle(for: item))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(rowPalette.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Never hard-truncate actionable alert descriptions in popover.
            Text(popoverDetail(for: item))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)

            if let action = popoverAction(for: item) {
                Button(action: action.handler) {
                    Text(action.label)
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(rowPalette.quickBtnInk.color)
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(
                            RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                .fill(rowPalette.quickBtnFill.color)
                        )
                }
                .buttonStyle(.hoyiChrome)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowShape.fill(rowPalette.fill.color))
        .overlay(rowShape.strokeBorder(rowPalette.border.color, lineWidth: 1))
    }

    private func pillLabel(for item: ExtractionIslandItem) -> String {
        switch item {
        case .criticalAlarm(let code, let shortLabel, let isWaterTankEmpty, _):
            if compact && isWaterTankEmpty {
                return strings("island_alarm_phone_water")
            }
            if compact {
                return strings.format("island_alarm_phone", code)
            }
            return strings.format("island_alarm_tablet", code, shortLabel)
        case .controlUnresponsive:
            return strings(compact ? "island_downlink_unresponsive_narrow" : "island_downlink_unresponsive_tablet")
        case .advancedScaleDisconnected:
            return strings(compact ? "island_advanced_scale_disconnected_compact" : "island_advanced_scale_disconnected_pill")
        case .startUnresponsive:
            return strings("island_start_unresponsive_pill")
        case .unknownWrite(let isPreheat, _, _):
            if isPreheat {
                return strings(compact ? "island_unknown_preheat_phone" : "island_unknown_preheat_tablet")
            }
            return strings(compact ? "island_unknown_phone" : "island_unknown_generic_tablet")
        case .advancedScaleRequired:
            return strings(compact ? "island_advanced_scale_required_compact" : "island_advanced_scale_required_pill")
        case .unconfirmedDose(let beanName, _):
            let g = item.formattedGrams ?? "0"
            return compact
                ? strings.format("island_dose_phone", g)
                : strings.format("island_dose_tablet", beanName, g)
        case .coolingGuide(_, let targetTempC):
            let cur = item.formattedCurrentC ?? "—"
            return compact
                ? strings.format("island_cooling_phone", cur, targetTempC)
                : strings.format("island_cooling_tablet", cur, targetTempC)
        case .reconnectedNotice:
            return strings("island_downlink_reconnected_pill")
        }
    }

    private func miniLabel(for item: ExtractionIslandItem) -> String {
        switch item {
        case .coolingGuide:
            return strings.format("island_cooling_mini", item.formattedCurrentC ?? "—")
        case .unconfirmedDose:
            return strings.format("island_dose_mini", item.formattedGrams ?? "0")
        case .reconnectedNotice:
            return strings("island_downlink_reconnected_pill")
        default:
            return "!"
        }
    }

    private func popoverTitle(for item: ExtractionIslandItem) -> String {
        switch item {
        case .criticalAlarm(let code, _, _, _):
            return strings.format("island_alarm_pop_title", code)
        case .controlUnresponsive:
            return strings("island_downlink_unresponsive_pop_title")
        case .advancedScaleDisconnected:
            return strings("island_advanced_scale_disconnected_title")
        case .startUnresponsive:
            return strings("island_start_unresponsive_pop_title")
        case .unknownWrite(_, _, let kind):
            switch kind {
            case .preheat: return strings("island_unknown_pop_title_preheat")
            case .sleep: return strings("island_unknown_pop_title_sleep")
            case .setting: return strings("island_unknown_pop_title_setting")
            case .generic: return strings("island_unknown_pop_title")
            }
        case .advancedScaleRequired:
            return strings("island_advanced_scale_required_title")
        case .unconfirmedDose(let beanName, _):
            return strings.format("island_dose_pop_title", beanName, item.formattedGrams ?? "0")
        case .coolingGuide:
            return strings("island_cooling_pop_title")
        case .reconnectedNotice:
            return strings("island_downlink_reconnected_pop_title")
        }
    }

    private func popoverDetail(for item: ExtractionIslandItem) -> String {
        switch item {
        case .criticalAlarm(_, let shortLabel, _, let detail):
            return detail.isEmpty ? shortLabel : detail
        case .controlUnresponsive:
            return strings("island_downlink_unresponsive_pop_desc")
        case .advancedScaleDisconnected:
            return strings("island_advanced_scale_disconnected_desc")
        case .startUnresponsive:
            return strings("island_start_unresponsive_pop_desc")
        case .unknownWrite(_, let detail, let kind):
            if !detail.isEmpty { return detail }
            switch kind {
            case .preheat: return strings("island_unknown_pop_desc_preheat")
            case .sleep: return strings("island_unknown_pop_desc_sleep")
            case .setting: return strings("island_unknown_pop_desc_setting")
            case .generic: return strings("island_unknown_pop_desc")
            }
        case .advancedScaleRequired:
            return strings("island_advanced_scale_required_desc")
        case .unconfirmedDose:
            return strings("island_dose_pop_desc")
        case .coolingGuide(_, let targetTempC):
            return strings.format("island_cooling_pop_desc", item.formattedCurrentC ?? "—", targetTempC)
        case .reconnectedNotice:
            return strings("island_downlink_reconnected_pop_desc")
        }
    }

    private func popoverAction(for item: ExtractionIslandItem) -> (label: String, handler: () -> Void)? {
        switch item {
        case .unknownWrite:
            return (strings("island_unknown_pop_action"), {
                store.closeIslandPopover()
                Task { await store.acknowledgeUnknownOutcome() }
            })
        case .controlUnresponsive, .startUnresponsive:
            return (strings("island_downlink_action_reconnect"), {
                store.closeIslandPopover()
                onRequestReconnect()
            })
        case .advancedScaleDisconnected:
            return (strings.bi("重连电子秤", "Reconnect Scale"), {
                store.closeIslandPopover()
                onRequestReconnect()
            })
        case .advancedScaleRequired:
            return (strings.bi("连接电子秤", "Connect Scale"), {
                store.closeIslandPopover()
                onRequestReconnect()
            })
        case .coolingGuide:
            return (strings("island_cooling_pop_action"), {
                store.collapseIslandTop()
            })
        case .reconnectedNotice:
            return (strings("island_downlink_reconnected_pop_action"), {
                store.dismissReconnectedNotice()
            })
        case .criticalAlarm, .unconfirmedDose:
            return nil
        }
    }
}
