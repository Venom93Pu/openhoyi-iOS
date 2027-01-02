import HoyiData
import HoyiPresentation
import SwiftUI

/// Readonly CoffeeHub v1 card displayed inside Bean Detail showing:
/// - Synced LEBREW RoastSee Fusion lab measurements (whole/ground Agtron, ΔAgtron, moisture, density, water activity)
/// - Synced Kaffelogic Nano 7 home-roast summary (profile, weight loss %, DTR %, drop temp, timings)
/// - Same-device deep link button (`beanhub://bean/<batchId>`) to view the bean in BeanHub.
///
/// Layout & stack-depth invariants:
/// - Strictly non-generic shallow SwiftUI view tree ending with `.hoyiTypeBoundary()`.
/// - Zero `LazyVGrid` and zero `GeometryReader` height branching.
/// - Every numeric metric uses `Text(verbatim:)` + `.monospacedDigit()`.
/// - All tappable controls enforce `>= 48×48pt` (`hoyiTouchTarget`).
struct BeanCoffeeHubLabRoastCard: View {
    let batchId: String
    let measurement: CoffeeHubBeanLabMeasurement?
    let roast: CoffeeHubRoastRecord?
    let photoWallpaper: Bool
    let onOpenInBeanHub: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let measurement {
                labMeasurementBlock(measurement)
                    .hoyiTypeBoundary()
            }

            if measurement != nil && roast != nil {
                HoyiHairlineDivider()
            }

            if let roast {
                roastSummaryBlock(roast)
                    .hoyiTypeBoundary()
            }

            if measurement != nil || roast != nil {
                HoyiHairlineDivider()
            }

            openInBeanHubButton
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("beans_detail_coffeehub_lab_roast_card")
        .hoyiTypeBoundary()
    }

    // MARK: - RoastSee Fusion Lab Measurement Block

    private func labMeasurementBlock(_ m: CoffeeHubBeanLabMeasurement) -> some View {
        let cells = buildLabMetricCells(m)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(
                    strings.bi("物性检测", "Lab Measurement"),
                    systemImage: "waveform.path.ecg.rectangle"
                )
                .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)

                Spacer(minLength: 6)

                Text(verbatim: m.deviceModel)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            metricRows(cells)
        }
    }

    private func buildLabMetricCells(_ m: CoffeeHubBeanLabMeasurement) -> [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let whole = m.wholeBeanAgtron {
            rows.append((strings.bi("豆表 Agtron", "Whole Agtron"), String(format: "%.1f", whole)))
        }
        if let ground = m.groundAgtron {
            rows.append((strings.bi("粉表 Agtron", "Ground Agtron"), String(format: "%.1f", ground)))
        }
        if let delta = m.deltaAgtron {
            let sign = delta >= 0 ? "+" : ""
            rows.append((strings.bi("Δ色差", "ΔAgtron"), "\(sign)\(String(format: "%.1f", delta))"))
        }
        if let moisture = m.moisturePct {
            rows.append((strings.bi("含水率", "Moisture"), String(format: "%.1f%%", moisture)))
        }
        if let density = m.densityGramsPerLiter {
            rows.append((strings.bi("密度", "Density"), "\(Int(density.rounded())) g/L"))
        }
        if let aw = m.waterActivity {
            rows.append((strings.bi("水活度", "Water Activity"), String(format: "%.2f aw", aw)))
        }
        return rows
    }

    // MARK: - Kaffelogic Home Roast Summary Block

    private func roastSummaryBlock(_ r: CoffeeHubRoastRecord) -> some View {
        let cells = buildRoastMetricCells(r)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(
                    strings.bi("自烘记录", "Home Roast"),
                    systemImage: "flame"
                )
                .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)

                Spacer(minLength: 6)

                let subtitle = r.profileName.isEmpty
                    ? r.roasterModel
                    : "\(r.roasterModel) · \(r.profileName)"
                Text(verbatim: subtitle)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            metricRows(cells)
        }
    }

    private func buildRoastMetricCells(_ r: CoffeeHubRoastRecord) -> [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let loss = r.weightLossPct {
            rows.append((strings.bi("失重率", "Weight Loss"), String(format: "%.1f%%", loss)))
        }
        if let dtr = r.dtrPct {
            rows.append((strings.bi("发展率 DTR", "DTR"), String(format: "%.1f%%", dtr)))
        }
        if let drop = r.dropTempC {
            rows.append((strings.bi("下豆温度", "Drop Temp"), String(format: "%.1f°C", drop)))
        }
        if let total = r.totalDurationSec, total > 0 {
            rows.append((strings.bi("总时长", "Total Time"), formatDuration(total)))
        }
        if let fc = r.firstCrackSec, fc > 0 {
            rows.append((strings.bi("一爆", "1st Crack"), formatDuration(fc)))
        }
        if let greenMg = r.greenWeightMg, let roastedMg = r.roastedWeightMg, greenMg > 0, roastedMg > 0 {
            let greenG = BeanQuantity.formatGrams(greenMg)
            let roastedG = BeanQuantity.formatGrams(roastedMg)
            rows.append((strings.bi("生豆→熟豆", "Green → Roasted"), "\(greenG)g → \(roastedG)g"))
        }
        return rows
    }

    // MARK: - Non-Lazy 3-Column Metric Grid (`VStack` + `HStack`)

    private func metricRows(_ cells: [(label: String, value: String)]) -> some View {
        let rowCount = (cells.count + 2) / 3
        return VStack(spacing: 8) {
            ForEach(0..<rowCount, id: \.self) { rowIdx in
                let start = rowIdx * 3
                let end = min(start + 3, cells.count)
                HStack(spacing: 8) {
                    ForEach(start..<end, id: \.self) { idx in
                        let item = cells[idx]
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.label)
                                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(verbatim: item.value)
                                .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.ink)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                    }
                    if end - start < 3 {
                        ForEach(0..<(3 - (end - start)), id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity, minHeight: 1)
                        }
                    }
                }
            }
        }
    }

    private var openInBeanHubButton: some View {
        Button(action: onOpenInBeanHub) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 14, weight: .semibold))
                Text(strings.bi("在 BeanHub 查看", "Open in BeanHub"))
                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                Spacer(minLength: 6)
                Text(verbatim: batchId)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 120, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .accessibilityIdentifier("beans_detail_open_beanhub_button")
    }

    private func formatDuration(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
