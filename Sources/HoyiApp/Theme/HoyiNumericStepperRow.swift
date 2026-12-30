import HoyiPresentation
import SwiftUI

/// Formatting and parsing specification for `HoyiNumericStepperRow`.
enum HoyiNumericInputFormat: Equatable, Sendable {
    /// Whole-number value with optional trailing unit (e.g. `"°C"`, `"ml"`, `"s"`) and optional prefix (e.g. `"#"`, `"×"`).
    case integer(unit: String, prefix: String = "")
    /// Fixed 1-decimal value stored as integer tenths (e.g. `90` -> `"9.0"` with unit `"bar"`, `"ml/s"`, `"g"`).
    case tenths(unit: String, signed: Bool = false)

    var unit: String {
        switch self {
        case .integer(let unit, _): return unit
        case .tenths(let unit, _): return unit
        }
    }

    var prefix: String {
        switch self {
        case .integer(_, let prefix): return prefix
        case .tenths: return ""
        }
    }

    var isDecimal: Bool {
        switch self {
        case .integer: return false
        case .tenths: return true
        }
    }

    var isSigned: Bool {
        switch self {
        case .integer: return false
        case .tenths(_, let signed): return signed
        }
    }

    func formattedDraft(_ value: Int) -> String {
        switch self {
        case .integer:
            return "\(value)"
        case .tenths:
            return String(
                format: "%.1f",
                locale: Locale(identifier: "en_US_POSIX"),
                Double(value) / 10.0
            )
        }
    }

    func parse(_ raw: String) -> Int? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if !prefix.isEmpty, cleaned.hasPrefix(prefix) {
            cleaned.removeFirst(prefix.count)
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Normalize full-width / Chinese / European decimal separators and Unicode minus signs.
        cleaned = cleaned
            .replacingOccurrences(of: "，", with: ".")
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "．", with: ".")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "＋", with: "+")

        guard let parsed = Double(cleaned), parsed.isFinite else {
            return nil
        }

        switch self {
        case .integer:
            return Int(parsed.rounded())
        case .tenths:
            return Int((parsed * 10.0).rounded())
        }
    }

    fileprivate var pillWidth: CGFloat {
        if unit.isEmpty {
            return 72
        }
        if unit == "ml/s" || isSigned {
            return 104
        }
        return 94
    }
}

/// Reusable numeric control combining `>=48×48pt` `−`/`+` steppers with a directly editable
/// keyboard numeric field that clamps on commit and reverts safely on invalid input.
struct HoyiNumericStepperRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let format: HoyiNumericInputFormat
    let accent: Color
    var accessibilityId: String? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var draftText: String
    @State private var hapticTrigger: Int = 0
    @FocusState private var isFocused: Bool

    init(
        title: String,
        value: Binding<Int>,
        range: ClosedRange<Int>,
        step: Int,
        format: HoyiNumericInputFormat,
        accent: Color,
        accessibilityId: String? = nil
    ) {
        self.title = title
        self._value = value
        self.range = range
        self.step = step
        self.format = format
        self.accent = accent
        self.accessibilityId = accessibilityId
        self._draftText = State(initialValue: format.formattedDraft(value.wrappedValue))
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                minusButton
                valueFieldPill
                plusButton
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
        .hoyiHaptic(.selection, trigger: hapticTrigger)
        .onChange(of: value) { _, newValue in
            if !isFocused {
                draftText = format.formattedDraft(newValue)
            }
        }
        .onChange(of: format) { _, newFormat in
            if !isFocused {
                draftText = newFormat.formattedDraft(value)
            }
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                draftText = format.formattedDraft(value)
            } else {
                commitDraft()
            }
        }
        .toolbar {
            if isFocused {
                ToolbarItemGroup(placement: .keyboard) {
                    if format.isSigned {
                        Button {
                            toggleSign()
                        } label: {
                            Text("±")
                                .hoyiTypography(.action, weightOverride: 700)
                                .frame(minWidth: 44, minHeight: 36)
                        }
                        .accessibilityLabel(strings.bi("切换正负号", "Toggle Sign"))
                    }
                    Spacer()
                    Button {
                        commitAndDismiss()
                    } label: {
                        Text(strings.bi("完成", "Done"))
                            .hoyiTypography(.action, weightOverride: 700)
                    }
                }
            }
        }
    }

    private var minusButton: some View {
        Button {
            stepValue(by: -step)
        } label: {
            Image(systemName: "minus")
                .font(.system(size: 15, weight: .medium))
                .hoyiTouchTarget()
        }
        .buttonStyle(.hoyiTinted(shape: .circle))
        .disabled(value <= range.lowerBound)
        .accessibilityLabel(strings.bi("减少 \(title)", "Decrease \(title)"))
        .accessibilityIdentifier(accessibilityId.map { "\($0)_minus" } ?? "")
    }

    private var plusButton: some View {
        Button {
            stepValue(by: step)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .medium))
                .hoyiTouchTarget()
        }
        .buttonStyle(.hoyiTinted(shape: .circle))
        .disabled(value >= range.upperBound)
        .accessibilityLabel(strings.bi("增加 \(title)", "Increase \(title)"))
        .accessibilityIdentifier(accessibilityId.map { "\($0)_plus" } ?? "")
    }

    private var valueFieldPill: some View {
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
        let fillColor = isFocused ? theme.surface : theme.innerCellFill
        let borderColor = isFocused ? accent : theme.inputBorderStroke
        let borderWidth: CGFloat = isFocused ? 1.5 : 0.5

        return HStack(spacing: 3) {
            if !format.prefix.isEmpty {
                Text(format.prefix)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(accent.opacity(0.85))
                    .onTapGesture {
                        isFocused = true
                    }
            }

            TextField("", text: $draftText)
                .focused($isFocused)
                .keyboardType(format.isDecimal ? .decimalPad : .numberPad)
                .textFieldStyle(.plain)
                .hoyiTypography(.compactMetric, weightOverride: 700, rounded: true, singleLine: true)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .foregroundStyle(accent)
                .submitLabel(.done)
                .onSubmit {
                    commitAndDismiss()
                }
                .frame(minWidth: 36, maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel(title)
                .accessibilityIdentifier(accessibilityId ?? "")

            if !format.unit.isEmpty {
                Text(format.unit)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: true, vertical: false)
                    .onTapGesture {
                        isFocused = true
                    }
            }
        }
        .padding(.horizontal, 8)
        .frame(width: format.pillWidth, height: 44)
        .background(shape.fill(fillColor))
        .overlay(shape.strokeBorder(borderColor, lineWidth: borderWidth))
        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
    }

    private func stepValue(by delta: Int) {
        if isFocused {
            commitDraft()
            isFocused = false
        }
        let next = min(max(value + delta, range.lowerBound), range.upperBound)
        if next != value {
            value = next
            hapticTrigger &+= 1
        }
        draftText = format.formattedDraft(next)
    }

    private func toggleSign() {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("-") {
            draftText = String(trimmed.dropFirst())
        } else if trimmed.hasPrefix("−") || trimmed.hasPrefix("－") {
            draftText = String(trimmed.dropFirst())
        } else if trimmed.hasPrefix("+") {
            draftText = "-" + String(trimmed.dropFirst())
        } else {
            draftText = "-" + trimmed
        }
    }

    private func commitAndDismiss() {
        commitDraft()
        isFocused = false
    }

    private func commitDraft() {
        if let parsed = format.parse(draftText) {
            let clamped = min(max(parsed, range.lowerBound), range.upperBound)
            if clamped != value {
                value = clamped
                hapticTrigger &+= 1
            }
            draftText = format.formattedDraft(clamped)
        } else {
            draftText = format.formattedDraft(value)
        }
    }
}
