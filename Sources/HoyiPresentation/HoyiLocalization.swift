import Foundation
import HoyiData

/// Safe 64-bit string formatter that widens Android-originated `%d` / `%N$d` integer specifiers
/// to `%lld` / `%N$lld` so `String(format:)` cannot truncate or crash on 64-bit Apple platforms.
public enum HoyiStringFormatter {
    private static let intConversionChars: Set<Character> = ["d", "i", "u", "x", "X", "o"]
    private static let flagChars: Set<Character> = ["+", "-", " ", "0", "#"]
    private static let lengthStartChars: Set<Character> = ["h", "l", "q", "z", "t", "j"]

    public static func convertIntegerSpecifiers(_ format: String) -> String {
        let chars = Array(format)
        var out = String()
        out.reserveCapacity(chars.count + 8)
        var i = 0

        while i < chars.count {
            if chars[i] != "%" {
                out.append(chars[i])
                i += 1
                continue
            }
            if i + 1 < chars.count && chars[i + 1] == "%" {
                out.append("%%")
                i += 2
                continue
            }

            var cursor = i + 1
            // Optional positional index: `\d+$`
            let posStart = cursor
            while cursor < chars.count && chars[cursor].isNumber {
                cursor += 1
            }
            if cursor > posStart && cursor < chars.count && chars[cursor] == "$" {
                cursor += 1
            } else {
                cursor = i + 1
            }

            // Optional flags
            while cursor < chars.count && flagChars.contains(chars[cursor]) {
                cursor += 1
            }
            // Optional width
            while cursor < chars.count && chars[cursor].isNumber {
                cursor += 1
            }
            // Optional precision
            if cursor < chars.count && chars[cursor] == "." {
                cursor += 1
                while cursor < chars.count && chars[cursor].isNumber {
                    cursor += 1
                }
            }

            // Optional length modifier
            let hasLengthModifier: Bool
            if cursor < chars.count && lengthStartChars.contains(chars[cursor]) {
                hasLengthModifier = true
                if cursor + 1 < chars.count && chars[cursor] == chars[cursor + 1]
                    && (chars[cursor] == "h" || chars[cursor] == "l") {
                    cursor += 2
                } else {
                    cursor += 1
                }
            } else {
                hasLengthModifier = false
            }

            if cursor < chars.count {
                let spec = chars[cursor]
                out.append(contentsOf: chars[i..<cursor])
                if !hasLengthModifier && intConversionChars.contains(spec) {
                    out.append("ll")
                }
                out.append(spec)
                i = cursor + 1
            } else {
                out.append(contentsOf: chars[i..<chars.count])
                break
            }
        }
        return out
    }

    public static func format(_ pattern: String, language: AppLanguage, _ arguments: CVarArg...) -> String {
        format(pattern, language: language, arguments: arguments)
    }

    public static func format(_ pattern: String, language: AppLanguage, arguments: [CVarArg]) -> String {
        let safePattern = convertIntegerSpecifiers(pattern)
        guard !arguments.isEmpty else { return safePattern }
        let widened: [CVarArg] = arguments.map { arg in
            switch arg {
            case let value as Int:
                return Int64(value)
            case let value as Int32:
                return Int64(value)
            case let value as Int16:
                return Int64(value)
            case let value as Int8:
                return Int64(value)
            case let value as UInt:
                return UInt64(value)
            case let value as UInt32:
                return UInt64(value)
            case let value as UInt16:
                return UInt64(value)
            case let value as UInt8:
                return UInt64(value)
            default:
                return arg
            }
        }
        return String(format: safePattern, locale: Locale(identifier: language.rawValue), arguments: widened)
    }
}

/// Pure JSON loader for `Localizable.xcstrings`, enabling runtime `zh-Hans`/`en` lookup both in
/// SwiftPM tests and when raw `.xcstrings` is bundled alongside compiled `.lproj` tables.
public struct HoyiLocalizationCatalog: Sendable {
    private let entries: [String: [String: String]]

    public init(entries: [String: [String: String]]) {
        self.entries = entries
    }

    public static func load(xcstringsURL: URL) throws -> HoyiLocalizationCatalog {
        let data = try Data(contentsOf: xcstringsURL)
        return try load(xcstringsData: data)
    }

    public static func load(xcstringsData: Data) throws -> HoyiLocalizationCatalog {
        let decoded = try JSONDecoder().decode(XCStringsDocument.self, from: xcstringsData)
        var table: [String: [String: String]] = [:]
        table.reserveCapacity(decoded.strings.count)
        for (key, item) in decoded.strings {
            guard let localizations = item.localizations else { continue }
            var map: [String: String] = [:]
            for (lang, localization) in localizations {
                if let value = localization.stringUnit?.value {
                    map[lang] = value
                }
            }
            if !map.isEmpty {
                table[key] = map
            }
        }
        return HoyiLocalizationCatalog(entries: table)
    }

    public func string(forKey key: String, language: AppLanguage, fallback: String? = nil) -> String {
        if let exact = entries[key]?[language.rawValue] {
            return exact
        }
        if let builtInExact = HoyiV010Strings.builtInEntries[key]?[language.rawValue] {
            return builtInExact
        }
        if let chinese = entries[key]?[AppLanguage.chinese.rawValue] {
            return chinese
        }
        if let english = entries[key]?[AppLanguage.english.rawValue] {
            return english
        }
        if let builtInChinese = HoyiV010Strings.builtInEntries[key]?[AppLanguage.chinese.rawValue] {
            return builtInChinese
        }
        if let builtInEnglish = HoyiV010Strings.builtInEntries[key]?[AppLanguage.english.rawValue] {
            return builtInEnglish
        }
        return fallback ?? key
    }

    public func format(key: String, language: AppLanguage, _ arguments: CVarArg...) -> String {
        let pattern = string(forKey: key, language: language)
        return HoyiStringFormatter.format(pattern, language: language, arguments: arguments)
    }

    public func format(key: String, language: AppLanguage, arguments: [CVarArg]) -> String {
        let pattern = string(forKey: key, language: language)
        return HoyiStringFormatter.format(pattern, language: language, arguments: arguments)
    }

    private struct XCStringsDocument: Decodable {
        let strings: [String: Entry]

        struct Entry: Decodable {
            let localizations: [String: Localization]?
        }

        struct Localization: Decodable {
            let stringUnit: StringUnit?
        }

        struct StringUnit: Decodable {
            let value: String
        }
    }
}

/// Shared v0.10.0 bilingual (`zh-Hans` / `en`) string table for Advanced Curves,
/// 9-tier Dynamic Island scale alerts, stop reasons, and Today's Bean Menu grind UI.
/// Natural human-friendly copy with zero internal/debug terms, placeholders, RUM, or printer text.
public enum HoyiV010Strings: Sendable {
    public static let builtInEntries: [String: [String: String]] = [
        // Curve categories & mode badges
        "curve_category_all": [
            AppLanguage.chinese.rawValue: "全部",
            AppLanguage.english.rawValue: "All",
        ],
        "curve_category_advanced": [
            AppLanguage.chinese.rawValue: "高级曲线",
            AppLanguage.english.rawValue: "Advanced",
        ],
        "curve_category_sequence": [
            AppLanguage.chinese.rawValue: "手冲编排",
            AppLanguage.english.rawValue: "Sequences",
        ],
        "curve_category_dark": [
            AppLanguage.chinese.rawValue: "深烘",
            AppLanguage.english.rawValue: "Dark",
        ],
        "curve_category_medium": [
            AppLanguage.chinese.rawValue: "中烘",
            AppLanguage.english.rawValue: "Medium",
        ],
        "curve_category_light": [
            AppLanguage.chinese.rawValue: "浅烘",
            AppLanguage.english.rawValue: "Light",
        ],
        "curve_category_super": [
            AppLanguage.chinese.rawValue: "超萃",
            AppLanguage.english.rawValue: "Super",
        ],
        "curve_badge_advanced_preset": [
            AppLanguage.chinese.rawValue: "高级 · 预设",
            AppLanguage.english.rawValue: "Advanced · Preset",
        ],
        "curve_badge_advanced_custom": [
            AppLanguage.chinese.rawValue: "高级 · 自定义",
            AppLanguage.english.rawValue: "Advanced · Custom",
        ],
        "curve_badge_sequence_preset": [
            AppLanguage.chinese.rawValue: "编排 · 预设",
            AppLanguage.english.rawValue: "Sequence · Preset",
        ],
        "curve_badge_sequence_custom": [
            AppLanguage.chinese.rawValue: "编排 · 自定义",
            AppLanguage.english.rawValue: "Sequence · Custom",
        ],
        "curve_badge_factory": [
            AppLanguage.chinese.rawValue: "内置曲线",
            AppLanguage.english.rawValue: "Built-in",
        ],
        "curve_badge_custom": [
            AppLanguage.chinese.rawValue: "自定义",
            AppLanguage.english.rawValue: "Custom",
        ],
        "curve_mode_pressure_constant": [
            AppLanguage.chinese.rawValue: "恒压",
            AppLanguage.english.rawValue: "Constant pressure",
        ],
        "curve_mode_pressure_follow": [
            AppLanguage.chinese.rawValue: "跟随压",
            AppLanguage.english.rawValue: "Follow pressure",
        ],
        "curve_mode_flow": [
            AppLanguage.chinese.rawValue: "控流",
            AppLanguage.english.rawValue: "Flow",
        ],
        "curve_mode_bloom": [
            AppLanguage.chinese.rawValue: "闷蒸",
            AppLanguage.english.rawValue: "Bloom",
        ],
        "curve_mode_bloom_soak": [
            AppLanguage.chinese.rawValue: "停泵闷蒸",
            AppLanguage.english.rawValue: "Bloom soak",
        ],
        "curve_mode_mixed_label": [
            AppLanguage.chinese.rawValue: "压流混搭",
            AppLanguage.english.rawValue: "Pressure + Flow",
        ],
        "curve_mode_flow_label": [
            AppLanguage.chinese.rawValue: "流量模式",
            AppLanguage.english.rawValue: "Flow mode",
        ],
        "curve_mode_pressure_label": [
            AppLanguage.chinese.rawValue: "压力模式",
            AppLanguage.english.rawValue: "Pressure mode",
        ],
        "curve_mode_bloom_label": [
            AppLanguage.chinese.rawValue: "闷蒸模式",
            AppLanguage.english.rawValue: "Bloom mode",
        ],
        "curve_summary_short_mixed": [
            AppLanguage.chinese.rawValue: "压/流",
            AppLanguage.english.rawValue: "P/F",
        ],
        "curve_summary_short_flow": [
            AppLanguage.chinese.rawValue: "变流",
            AppLanguage.english.rawValue: "Flow",
        ],
        "curve_summary_short_pressure": [
            AppLanguage.chinese.rawValue: "变压",
            AppLanguage.english.rawValue: "Pressure",
        ],
        "curve_summary_short_bloom": [
            AppLanguage.chinese.rawValue: "闷蒸",
            AppLanguage.english.rawValue: "Bloom",
        ],
        "curve_stage_count_format": [
            AppLanguage.chinese.rawValue: "%1$d 段",
            AppLanguage.english.rawValue: "%1$d stages",
        ],
        "curve_stage_single": [
            AppLanguage.chinese.rawValue: "1 段",
            AppLanguage.english.rawValue: "1 stage",
        ],
        "curve_stage_cut_weight": [
            AppLanguage.chinese.rawValue: "达到 %1$@ g 切段",
            AppLanguage.english.rawValue: "Cut at %1$@ g",
        ],
        "curve_stage_stop_weight": [
            AppLanguage.chinese.rawValue: "达到 %1$@ g 停止",
            AppLanguage.english.rawValue: "Stop at %1$@ g",
        ],
        "curve_stage_cut_time": [
            AppLanguage.chinese.rawValue: "持续 %1$d s",
            AppLanguage.english.rawValue: "Hold %1$d s",
        ],
        "curve_stage_cut_water": [
            AppLanguage.chinese.rawValue: "出水 %1$@ mL 切段",
            AppLanguage.english.rawValue: "Cut at %1$@ mL",
        ],
        "curve_stage_stop_water": [
            AppLanguage.chinese.rawValue: "出水 %1$@ mL 停止",
            AppLanguage.english.rawValue: "Stop at %1$@ mL",
        ],
        "curve_stage_safety_guard": [
            AppLanguage.chinese.rawValue: "安全护栏 %1$d s · %2$d mL",
            AppLanguage.english.rawValue: "Guard %1$d s · %2$d mL",
        ],
        "curve_advanced_requires_scale": [
            AppLanguage.chinese.rawValue: "需连接蓝牙秤",
            AppLanguage.english.rawValue: "Bluetooth scale required",
        ],
        "curve_advanced_app_only_hint": [
            AppLanguage.chinese.rawValue: "高级曲线由 App 实时分段控制，不会写入咖啡机本机档位。",
            AppLanguage.english.rawValue: "Advanced profiles switch stages live from the app and are never written to the machine lever.",
        ],
        "curve_advanced_sequence_blocked": [
            AppLanguage.chinese.rawValue: "高级曲线暂不支持加入手冲编排",
            AppLanguage.english.rawValue: "Advanced profiles cannot be added to sequences",
        ],
        "curve_advanced_convert_to_advanced": [
            AppLanguage.chinese.rawValue: "转为高级曲线",
            AppLanguage.english.rawValue: "Convert to Advanced",
        ],
        "curve_advanced_convert_to_traditional": [
            AppLanguage.chinese.rawValue: "转为传统曲线",
            AppLanguage.english.rawValue: "Convert to Classic",
        ],
        "curve_advanced_copy_preset": [
            AppLanguage.chinese.rawValue: "复制为个人曲线",
            AppLanguage.english.rawValue: "Duplicate to My Curves",
        ],
        "curve_advanced_safety_water_budget": [
            AppLanguage.chinese.rawValue: "安全总水量 %1$d mL",
            AppLanguage.english.rawValue: "Safety water %1$d mL",
        ],
        "curve_advanced_compensation_label": [
            AppLanguage.chinese.rawValue: "液重补偿 %1$@ g",
            AppLanguage.english.rawValue: "Weight offset %1$@ g",
        ],
        "curve_advanced_end_by_stage": [
            AppLanguage.chinese.rawValue: "按阶段完成结束",
            AppLanguage.english.rawValue: "Ends after final stage",
        ],
        "curve_advanced_editor_title": [
            AppLanguage.chinese.rawValue: "高级曲线编辑",
            AppLanguage.english.rawValue: "Advanced Profile Editor",
        ],
        "curve_advanced_add_stage": [
            AppLanguage.chinese.rawValue: "添加阶段",
            AppLanguage.english.rawValue: "Add Stage",
        ],
        "curve_advanced_duplicate_stage": [
            AppLanguage.chinese.rawValue: "复制本段",
            AppLanguage.english.rawValue: "Duplicate Stage",
        ],
        "curve_advanced_delete_stage": [
            AppLanguage.chinese.rawValue: "删除本段",
            AppLanguage.english.rawValue: "Delete Stage",
        ],

        // Dynamic Island 9-tier scale alerts & extraction stop reasons
        "island_advanced_scale_disconnected_pill": [
            AppLanguage.chinese.rawValue: "电子秤已断开，萃取已停止",
            AppLanguage.english.rawValue: "Scale disconnected — shot stopped",
        ],
        "island_advanced_scale_disconnected_compact": [
            AppLanguage.chinese.rawValue: "断秤急停",
            AppLanguage.english.rawValue: "Scale lost",
        ],
        "island_advanced_scale_disconnected_title": [
            AppLanguage.chinese.rawValue: "蓝牙秤连接中断",
            AppLanguage.english.rawValue: "Bluetooth scale disconnected",
        ],
        "island_advanced_scale_disconnected_desc": [
            AppLanguage.chinese.rawValue: "当前高级曲线依赖液重切段，电子秤断连后已立即停止萃取，请重新连接电子秤后再试。",
            AppLanguage.english.rawValue: "This advanced profile switches stages by weight. Extraction stopped immediately when the scale disconnected. Reconnect your scale before brewing again.",
        ],
        "island_advanced_scale_required_pill": [
            AppLanguage.chinese.rawValue: "当前高级曲线需先连接蓝牙秤",
            AppLanguage.english.rawValue: "Connect a scale for this profile",
        ],
        "island_advanced_scale_required_compact": [
            AppLanguage.chinese.rawValue: "需连蓝牙秤",
            AppLanguage.english.rawValue: "Scale needed",
        ],
        "island_advanced_scale_required_title": [
            AppLanguage.chinese.rawValue: "此曲线需要蓝牙秤",
            AppLanguage.english.rawValue: "Bluetooth scale required",
        ],
        "island_advanced_scale_required_desc": [
            AppLanguage.chinese.rawValue: "该高级曲线包含按液重切段，请先连接并确认蓝牙秤在线后再开始萃取。",
            AppLanguage.english.rawValue: "This profile includes weight-based stage cuts. Connect a Bluetooth scale before starting extraction.",
        ],
        "extraction_stop_stage_complete": [
            AppLanguage.chinese.rawValue: "曲线阶段完成",
            AppLanguage.english.rawValue: "Profile stages complete",
        ],
        "extraction_stop_manual_label": [
            AppLanguage.chinese.rawValue: "手动停止",
            AppLanguage.english.rawValue: "Stopped manually",
        ],
        "extraction_stop_target_weight_label": [
            AppLanguage.chinese.rawValue: "达到目标液重",
            AppLanguage.english.rawValue: "Target weight reached",
        ],
        "extraction_stop_scale_unavailable_label": [
            AppLanguage.chinese.rawValue: "电子秤不可用",
            AppLanguage.english.rawValue: "Scale unavailable",
        ],
        "extraction_stop_tare_unconfirmed_label": [
            AppLanguage.chinese.rawValue: "去皮结果未确认",
            AppLanguage.english.rawValue: "Tare unconfirmed",
        ],
        "extraction_stop_start_conditions_changed_label": [
            AppLanguage.chinese.rawValue: "启动条件变化",
            AppLanguage.english.rawValue: "Start conditions changed",
        ],
        "extraction_stage_progress": [
            AppLanguage.chinese.rawValue: "第 %1$d / %2$d 段",
            AppLanguage.english.rawValue: "Stage %1$d / %2$d",
        ],

        // Today's Bean Menu & Grind Recommendation (PR #385)
        "home_bean_menu_entry": [
            AppLanguage.chinese.rawValue: "豆单",
            AppLanguage.english.rawValue: "Menu",
        ],
        "today_menu_card_grind_label": [
            AppLanguage.chinese.rawValue: "研磨",
            AppLanguage.english.rawValue: "Grind",
        ],
        "today_menu_detail_reference_grind": [
            AppLanguage.chinese.rawValue: "参考研磨",
            AppLanguage.english.rawValue: "Reference Grind",
        ],
        "today_menu_detail_next_cup": [
            AppLanguage.chinese.rawValue: "下杯调整：%1$@",
            AppLanguage.english.rawValue: "Next cup: %1$@",
        ],
        "today_menu_manage_show_card_grind": [
            AppLanguage.chinese.rawValue: "卡片显示研磨度",
            AppLanguage.english.rawValue: "Show grind on cards",
        ],
        "today_menu_manage_show_card_grind_desc": [
            AppLanguage.chinese.rawValue: "关闭后正面豆单卡片更简洁，点开豆款详情仍可查看参考研磨度。",
            AppLanguage.english.rawValue: "Hide grind on front cards for a cleaner board. Opening a bean still shows its reference grind.",
        ],
        "grind_source_frequent": [
            AppLanguage.chinese.rawValue: "近期常用 · %1$d次",
            AppLanguage.english.rawValue: "Often used · %1$dx",
        ],
        "grind_source_satisfied": [
            AppLanguage.chinese.rawValue: "近期满意",
            AppLanguage.english.rawValue: "Liked recently",
        ],
        "grind_source_recent": [
            AppLanguage.chinese.rawValue: "上次记录",
            AppLanguage.english.rawValue: "Last shot",
        ],
        "grind_source_initial_reference": [
            AppLanguage.chinese.rawValue: "参考刻度",
            AppLanguage.english.rawValue: "Reference",
        ],
        "bean_initial_reference_grind_label": [
            AppLanguage.chinese.rawValue: "起始参考研磨度",
            AppLanguage.english.rawValue: "Initial reference grind",
        ],
        "bean_initial_reference_grind_placeholder": [
            AppLanguage.chinese.rawValue: "如 1.8 / 22 格",
            AppLanguage.english.rawValue: "e.g. 1.8 / 22 clicks",
        ],
        "bean_initial_reference_grind_hint": [
            AppLanguage.chinese.rawValue: "记录几次冲煮笔记后，豆单会自动以近期常用和满意刻度为准。",
            AppLanguage.english.rawValue: "Once you log a few shots, the bean menu favors your recent and well-rated grind settings.",
        ],

        // Comparison & CSV export
        "comparison_stage_markers_legend": [
            AppLanguage.chinese.rawValue: "切段标记",
            AppLanguage.english.rawValue: "Stage cuts",
        ],
        "share_csv_extended_columns_hint": [
            AppLanguage.chinese.rawValue: "已按本次数据自动附带扩展列",
            AppLanguage.english.rawValue: "Extra recorded columns included automatically",
        ],
    ]

    public static func string(_ key: String, language: AppLanguage, fallback: String? = nil) -> String {
        if let exact = builtInEntries[key]?[language.rawValue] {
            return exact
        }
        if let chinese = builtInEntries[key]?[AppLanguage.chinese.rawValue] {
            return chinese
        }
        if let english = builtInEntries[key]?[AppLanguage.english.rawValue] {
            return english
        }
        return fallback ?? key
    }

    public static func format(_ key: String, language: AppLanguage, _ arguments: CVarArg...) -> String {
        let pattern = string(key, language: language)
        return HoyiStringFormatter.format(pattern, language: language, arguments: arguments)
    }
}
