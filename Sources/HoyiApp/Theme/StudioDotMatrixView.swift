import HoyiPresentation
import SwiftUI

/// Pure SwiftUI `Canvas` 5×7 circular LED dot-matrix renderer for Studio instrument faces.
/// - Active in Studio style (`theme.isStudio`) or when `forceMatrix` is true.
/// - Automatically falls back to crisp `SF Pro Rounded` tabular typography in Classic style.
/// - Supports `0-9`, `<`, `.`, `:`, `-`, `—`, `D`, `+`, `°`, `C`, `%`, and space.
/// - Preserves explicit colored ink (e.g. warm gold `#C97A10`/`#F5B23E`) without flattening to monochrome.
/// - Scales smoothly within narrow viewports so dot digits never clip at `1.1×` font scale.
struct StudioDotMatrixView: View {
    let text: String
    var dotStep: CGFloat = 5.0
    var dotRadius: CGFloat = 2.1
    var charGapSteps: CGFloat = 1.4
    var onColor: Color? = nil
    var offColor: Color? = nil
    var showOffDots: Bool = true
    var fallbackRole: HoyiTextRole = .metricHero
    var fallbackWeight: Int = 700
    var fallbackColor: Color? = nil
    var forceMatrix: Bool = false
    var horizontalAlignment: HorizontalAlignment = .center
    var accessibilityLabelText: String? = nil

    @Environment(\.hoyiTheme) private var theme

    private var useMatrix: Bool {
        forceMatrix || theme.isStudio
    }

    private var naturalColumns: CGFloat {
        Self.totalColumns(for: text, charGapSteps: charGapSteps)
    }

    var body: some View {
        Group {
            if useMatrix {
                let activeColor = onColor ?? theme.ink
                let dimColor: Color = {
                    if let offColor { return offColor }
                    if let onColor {
                        return onColor.opacity(theme.isDark ? 0.18 : 0.14)
                    }
                    return theme.ink.opacity(theme.isDark ? 0.08 : 0.07)
                }()
                let naturalWidth = max(1, naturalColumns * dotStep)
                let naturalHeight = max(1, CGFloat(Self.rowCount) * dotStep)

                Canvas(rendersAsynchronously: false) { context, size in
                    let scale = min(1.0, min(size.width / naturalWidth, size.height / naturalHeight))
                    let step = dotStep * scale
                    let radius = min(dotRadius * scale, step * 0.47)
                    let renderedWidth = naturalColumns * step
                    let renderedHeight = CGFloat(Self.rowCount) * step
                    let originX: CGFloat = {
                        switch horizontalAlignment {
                        case .leading:
                            return 0
                        case .trailing:
                            return max(0, size.width - renderedWidth)
                        default:
                            return max(0, (size.width - renderedWidth) / 2.0)
                        }
                    }()
                    let originY = max(0, (size.height - renderedHeight) / 2.0)
                    let activeShading = context.resolve(.color(activeColor))
                    let dimShading = context.resolve(.color(dimColor))

                    var cursorCol: CGFloat = 0
                    let characters = Array(text)
                    for (index, ch) in characters.enumerated() {
                        let glyph = Self.glyph(for: ch)
                        for (rowIndex, rowBits) in glyph.rows.enumerated() {
                            for colIndex in 0..<glyph.width {
                                let bitMask = 1 << (glyph.width - 1 - colIndex)
                                let isOn = (rowBits & bitMask) != 0
                                if !isOn && !showOffDots { continue }
                                let cx = originX + (cursorCol + CGFloat(colIndex) + 0.5) * step
                                let cy = originY + (CGFloat(rowIndex) + 0.5) * step
                                let dotRect = CGRect(
                                    x: cx - radius,
                                    y: cy - radius,
                                    width: radius * 2.0,
                                    height: radius * 2.0
                                )
                                context.fill(
                                    Path(ellipseIn: dotRect),
                                    with: isOn ? activeShading : dimShading
                                )
                            }
                        }
                        cursorCol += CGFloat(glyph.width)
                        if index + 1 < characters.count {
                            cursorCol += charGapSteps
                        }
                    }
                }
                .frame(maxWidth: naturalWidth, minHeight: naturalHeight, maxHeight: naturalHeight)
            } else {
                Text(text)
                    .hoyiNumericReadout(fallbackRole, weightOverride: fallbackWeight, rounded: true)
                    .foregroundStyle(fallbackColor ?? onColor ?? theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText ?? text)
    }

    // MARK: - 5×7 LED Glyph Definitions

    private static let rowCount = 7

    private struct Glyph: Sendable {
        let width: Int
        let rows: [Int]
    }

    private static func totalColumns(for text: String, charGapSteps: CGFloat) -> CGFloat {
        let chars = Array(text)
        guard !chars.isEmpty else { return 1 }
        var cols: CGFloat = 0
        for (idx, ch) in chars.enumerated() {
            cols += CGFloat(glyph(for: ch).width)
            if idx + 1 < chars.count {
                cols += charGapSteps
            }
        }
        return cols
    }

    private static func glyph(for character: Character) -> Glyph {
        switch character {
        case "0":
            return Glyph(width: 5, rows: [0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110])
        case "1":
            return Glyph(width: 5, rows: [0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110])
        case "2":
            return Glyph(width: 5, rows: [0b01110, 0b10001, 0b00001, 0b00110, 0b01000, 0b10000, 0b11111])
        case "3":
            return Glyph(width: 5, rows: [0b01110, 0b10001, 0b00001, 0b00110, 0b00001, 0b10001, 0b01110])
        case "4":
            return Glyph(width: 5, rows: [0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010])
        case "5":
            return Glyph(width: 5, rows: [0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110])
        case "6":
            return Glyph(width: 5, rows: [0b01110, 0b10000, 0b11110, 0b10001, 0b10001, 0b10001, 0b01110])
        case "7":
            return Glyph(width: 5, rows: [0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000])
        case "8":
            return Glyph(width: 5, rows: [0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110])
        case "9":
            return Glyph(width: 5, rows: [0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100])
        case "<":
            return Glyph(width: 4, rows: [0b0001, 0b0010, 0b0100, 0b1000, 0b0100, 0b0010, 0b0001])
        case ".":
            return Glyph(width: 2, rows: [0b00, 0b00, 0b00, 0b00, 0b00, 0b11, 0b11])
        case ":":
            return Glyph(width: 2, rows: [0b00, 0b11, 0b11, 0b00, 0b11, 0b11, 0b00])
        case "-":
            return Glyph(width: 4, rows: [0b0000, 0b0000, 0b0000, 0b1111, 0b0000, 0b0000, 0b0000])
        case "—", "–":
            return Glyph(width: 5, rows: [0b00000, 0b00000, 0b00000, 0b11111, 0b00000, 0b00000, 0b00000])
        case "D", "d":
            return Glyph(width: 5, rows: [0b11110, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b11110])
        case "+":
            return Glyph(width: 5, rows: [0b00000, 0b00100, 0b00100, 0b11111, 0b00100, 0b00100, 0b00000])
        case "°":
            return Glyph(width: 3, rows: [0b010, 0b101, 0b010, 0b000, 0b000, 0b000, 0b000])
        case "C", "c":
            return Glyph(width: 5, rows: [0b01110, 0b10001, 0b10000, 0b10000, 0b10000, 0b10001, 0b01110])
        case "%":
            return Glyph(width: 5, rows: [0b11001, 0b11010, 0b00100, 0b00100, 0b01011, 0b10011, 0b00000])
        default:
            return Glyph(width: 3, rows: [0, 0, 0, 0, 0, 0, 0])
        }
    }
}
