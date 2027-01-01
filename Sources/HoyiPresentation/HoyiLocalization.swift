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
        if let v011Exact = HoyiV011Strings.builtInEntries[key]?[language.rawValue] {
            return v011Exact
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
        if let v011Chinese = HoyiV011Strings.builtInEntries[key]?[AppLanguage.chinese.rawValue] {
            return v011Chinese
        }
        if let v011English = HoyiV011Strings.builtInEntries[key]?[AppLanguage.english.rawValue] {
            return v011English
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

/// Shared v0.11.0 bilingual (`zh-Hans` / `en`) natural copy table for Barista Presence
/// (preheat ETA, optional soak, ready alerts, acoustic radar, OLED dim standby, cup wake)
/// and upstream-aligned Advanced Curve Editor wording.
public enum HoyiV011Strings: Sendable {
    public static let builtInEntries: [String: [String: String]] = [
        // MARK: - Module A: Preheat ETA, Soak & Ready Alert
        "preheat_phase_cooling": [
            AppLanguage.chinese.rawValue: "降温中 · 当前 %1$@°C → %2$d°C",
            AppLanguage.english.rawValue: "Cooling · %1$@°C → %2$d°C",
        ],
        "preheat_phase_estimating": [
            AppLanguage.chinese.rawValue: "预热中 · 估算中",
            AppLanguage.english.rawValue: "Heating · Estimating",
        ],
        "preheat_phase_heating": [
            AppLanguage.chinese.rawValue: "预热中 · 约 %1$@ 到温",
            AppLanguage.english.rawValue: "Heating · ~%1$@",
        ],
        "preheat_phase_stabilizing": [
            AppLanguage.chinese.rawValue: "锅炉稳温中 · 剩 %1$ds",
            AppLanguage.english.rawValue: "Stabilizing · %1$ds",
        ],
        "preheat_phase_soaking": [
            AppLanguage.chinese.rawValue: "锅炉已稳 · 冲煮头热透 %1$@",
            AppLanguage.english.rawValue: "Boiler Ready · Soak %1$@",
        ],
        "preheat_phase_ready": [
            AppLanguage.chinese.rawValue: "已就绪 · %1$@°C",
            AppLanguage.english.rawValue: "Ready · %1$@°C",
        ],
        "preheat_secondary_rate": [
            AppLanguage.chinese.rawValue: "· 约 %1$@°C/分",
            AppLanguage.english.rawValue: "· ~%1$@°C/min",
        ],
        "preheat_secondary_stabilizing": [
            AppLanguage.chinese.rawValue: "· 温度正在收稳",
            AppLanguage.english.rawValue: "· Settling at target",
        ],
        "preheat_secondary_soaking": [
            AppLanguage.chinese.rawValue: "· 可随时跳过直接冲",
            AppLanguage.english.rawValue: "· Skip anytime to brew",
        ],
        "preheat_secondary_ready_boiler_only": [
            AppLanguage.chinese.rawValue: "· 锅炉温稳（冲煮头未另计热透）",
            AppLanguage.english.rawValue: "· Boiler stable (grouphead soak off)",
        ],
        "preheat_secondary_ready_soaked": [
            AppLanguage.chinese.rawValue: "· 锅炉已稳且热透完成",
            AppLanguage.english.rawValue: "· Boiler stable & soak complete",
        ],
        "preheat_soak_skip": [
            AppLanguage.chinese.rawValue: "跳过",
            AppLanguage.english.rawValue: "Skip",
        ],
        "preheat_soak_setting_title": [
            AppLanguage.chinese.rawValue: "冲煮头热透计时",
            AppLanguage.english.rawValue: "Grouphead Soak Timer",
        ],
        "preheat_soak_off": [
            AppLanguage.chinese.rawValue: "关闭",
            AppLanguage.english.rawValue: "Off",
        ],
        "preheat_soak_minutes_format": [
            AppLanguage.chinese.rawValue: "%1$d 分钟",
            AppLanguage.english.rawValue: "%1$d min",
        ],
        "preheat_alert_setting_title": [
            AppLanguage.chinese.rawValue: "到点提醒",
            AppLanguage.english.rawValue: "Ready Alert",
        ],
        "preheat_alert_chime": [
            AppLanguage.chinese.rawValue: "轻音风铃",
            AppLanguage.english.rawValue: "Soft Chime",
        ],
        "preheat_alert_chime_voice": [
            AppLanguage.chinese.rawValue: "风铃 + 轻声语音",
            AppLanguage.english.rawValue: "Chime + Voice",
        ],
        "preheat_alert_off": [
            AppLanguage.chinese.rawValue: "关闭",
            AppLanguage.english.rawValue: "Off",
        ],
        "preheat_alert_preview": [
            AppLanguage.chinese.rawValue: "试听提醒音",
            AppLanguage.english.rawValue: "Preview Chime",
        ],
        "preheat_notification_denied_note": [
            AppLanguage.chinese.rawValue: "系统通知未开启，后台将不会推送提醒",
            AppLanguage.english.rawValue: "System notifications are off; background alerts will not be delivered.",
        ],
        "preheat_notification_title": [
            AppLanguage.chinese.rawValue: "OpenHOYI · 预热已就绪",
            AppLanguage.english.rawValue: "OpenHOYI · Ready to Brew",
        ],
        "preheat_notification_body_boiler": [
            AppLanguage.chinese.rawValue: "冲煮锅炉已稳定在 %1$@°C，可以开始萃取",
            AppLanguage.english.rawValue: "Brew boiler is stable at %1$@°C and ready to brew.",
        ],
        "preheat_notification_body_soaked": [
            AppLanguage.chinese.rawValue: "冲煮锅炉已稳定在 %1$@°C 且热透完成，可以开始萃取",
            AppLanguage.english.rawValue: "Brew boiler is stable at %1$@°C with soak complete. Ready to brew.",
        ],
        "preheat_voice_ready": [
            AppLanguage.chinese.rawValue: "冲煮锅炉 %1$@ 度已就绪",
            AppLanguage.english.rawValue: "Brew boiler at %1$@ degrees is ready",
        ],

        // MARK: - Module B: Brew Acoustic Radar
        "radar_setting_title": [
            AppLanguage.chinese.rawValue: "听音辨萃",
            AppLanguage.english.rawValue: "Acoustic Radar",
        ],
        "radar_pill_key_events": [
            AppLanguage.chinese.rawValue: "雷达 · 关键点",
            AppLanguage.english.rawValue: "Radar · Key",
        ],
        "radar_pill_full": [
            AppLanguage.chinese.rawValue: "雷达 · 完整",
            AppLanguage.english.rawValue: "Radar · Full",
        ],
        "radar_pill_off": [
            AppLanguage.chinese.rawValue: "雷达 · 静音",
            AppLanguage.english.rawValue: "Radar · Off",
        ],
        "radar_mode_key_events": [
            AppLanguage.chinese.rawValue: "仅关键点",
            AppLanguage.english.rawValue: "Key Events",
        ],
        "radar_mode_full": [
            AppLanguage.chinese.rawValue: "完整提示",
            AppLanguage.english.rawValue: "Full Radar",
        ],
        "radar_mode_off": [
            AppLanguage.chinese.rawValue: "静音",
            AppLanguage.english.rawValue: "Muted",
        ],

        // MARK: - Module C: OLED Dim Standby & Cup Wake
        "bar_presence_settings_section": [
            AppLanguage.chinese.rawValue: "吧台体验与提醒",
            AppLanguage.english.rawValue: "Bar Presence & Audio",
        ],
        "bar_standby_dim_button": [
            AppLanguage.chinese.rawValue: "暗屏",
            AppLanguage.english.rawValue: "Dim",
        ],
        "bar_standby_dim_timeout_title": [
            AppLanguage.chinese.rawValue: "吧台看板自动暗屏",
            AppLanguage.english.rawValue: "Standby Auto-Dim",
        ],
        "bar_standby_dim_off": [
            AppLanguage.chinese.rawValue: "关闭",
            AppLanguage.english.rawValue: "Off",
        ],
        "bar_standby_dim_minutes_format": [
            AppLanguage.chinese.rawValue: "%1$d 分钟",
            AppLanguage.english.rawValue: "%1$d min",
        ],
        "bar_standby_cup_wake_title": [
            AppLanguage.chinese.rawValue: "蓝牙秤放杯唤醒",
            AppLanguage.english.rawValue: "Scale Cup-Drop Wake",
        ],
        "bar_standby_cup_wake_destination_title": [
            AppLanguage.chinese.rawValue: "放杯唤醒去向",
            AppLanguage.english.rawValue: "Cup-Wake Destination",
        ],
        "bar_standby_cup_wake_dest_home": [
            AppLanguage.chinese.rawValue: "首页中控",
            AppLanguage.english.rawValue: "Home Dashboard",
        ],
        "bar_standby_cup_wake_dest_extraction": [
            AppLanguage.chinese.rawValue: "萃取页",
            AppLanguage.english.rawValue: "Extraction View",
        ],
        "bar_standby_dim_scale_online": [
            AppLanguage.chinese.rawValue: "电子秤在线",
            AppLanguage.english.rawValue: "Scale Ready",
        ],

        // MARK: - Module D: Advanced Curve Editor Copy (Upstream Aligned)
        "curve_editor_mode_traditional": [
            AppLanguage.chinese.rawValue: "传统",
            AppLanguage.english.rawValue: "Classic",
        ],
        "curve_editor_mode_advanced": [
            AppLanguage.chinese.rawValue: "高级",
            AppLanguage.english.rawValue: "Advanced",
        ],
        "curve_editor_uncategorized": [
            AppLanguage.chinese.rawValue: "未分类",
            AppLanguage.english.rawValue: "Uncategorized",
        ],
        "curve_editor_apply_template_pill": [
            AppLanguage.chinese.rawValue: "套用模板 ▾",
            AppLanguage.english.rawValue: "Templates ▾",
        ],
        "curve_editor_app_only_badge": [
            AppLanguage.chinese.rawValue: "仅 App",
            AppLanguage.english.rawValue: "App Only",
        ],
        "curve_editor_app_only_pill": [
            AppLanguage.chinese.rawValue: "仅 App ⓘ",
            AppLanguage.english.rawValue: "App Only ⓘ",
        ],
        "curve_editor_app_only_title": [
            AppLanguage.chinese.rawValue: "仅支持 App 实时运行",
            AppLanguage.english.rawValue: "App-Only Live Control",
        ],
        "curve_editor_app_only_body": [
            AppLanguage.chinese.rawValue: "高级曲线由 App 按液重、时长或水量实时切换阶段，不会写入咖啡机本机档位，也不支持物理拨杆直接启动。",
            AppLanguage.english.rawValue: "Advanced profiles switch stages live from the app by weight, time, or water. They are never written to the machine lever and cannot be started from the physical lever.",
        ],
        "curve_editor_lever_blocked_hint": [
            AppLanguage.chinese.rawValue: "高级曲线仅支持在 App 内启动，不支持物理拨杆直启",
            AppLanguage.english.rawValue: "Advanced profiles run from the app only and cannot start from the physical lever.",
        ],
        "curve_editor_template_replace_title": [
            AppLanguage.chinese.rawValue: "套用内置模板",
            AppLanguage.english.rawValue: "Apply Preset Template",
        ],
        "curve_editor_template_replace_message": [
            AppLanguage.chinese.rawValue: "套用「%1$@」将替换当前全部阶段，是否继续？",
            AppLanguage.english.rawValue: "Applying \"%1$@\" will replace all current stages. Continue?",
        ],
        "curve_editor_template_replace_confirm": [
            AppLanguage.chinese.rawValue: "确认替换",
            AppLanguage.english.rawValue: "Replace Stages",
        ],
        "curve_editor_bento_temperature": [
            AppLanguage.chinese.rawValue: "设定温度",
            AppLanguage.english.rawValue: "Brew Temp",
        ],
        "curve_editor_bento_single_temp_note": [
            AppLanguage.chinese.rawValue: "咖啡机硬件整杯共用唯一水温，萃取中途不切温",
            AppLanguage.english.rawValue: "The machine uses one brew temperature for the whole shot; temperature does not change mid-shot.",
        ],
        "curve_editor_bento_stage_count": [
            AppLanguage.chinese.rawValue: "阶段数",
            AppLanguage.english.rawValue: "Stages",
        ],
        "curve_editor_bento_cut_mode": [
            AppLanguage.chinese.rawValue: "切段方式",
            AppLanguage.english.rawValue: "Stage Cuts",
        ],
        "curve_editor_cut_mode_weight_first": [
            AppLanguage.chinese.rawValue: "液重优先",
            AppLanguage.english.rawValue: "Weight-First",
        ],
        "curve_editor_cut_mode_time_water": [
            AppLanguage.chinese.rawValue: "时间/水量",
            AppLanguage.english.rawValue: "Time / Water",
        ],
        "curve_editor_bento_shot_target": [
            AppLanguage.chinese.rawValue: "本杯目标",
            AppLanguage.english.rawValue: "Shot Target",
        ],
        "curve_editor_target_final_time": [
            AppLanguage.chinese.rawValue: "末段 %1$d s",
            AppLanguage.english.rawValue: "Final %1$d s",
        ],
        "curve_editor_target_final_water": [
            AppLanguage.chinese.rawValue: "末段 %1$d mL",
            AppLanguage.english.rawValue: "Final %1$d mL",
        ],
        "curve_editor_stage_header": [
            AppLanguage.chinese.rawValue: "第 %1$d / %2$d 段",
            AppLanguage.english.rawValue: "Stage %1$d / %2$d",
        ],
        "curve_editor_duplicate_stage": [
            AppLanguage.chinese.rawValue: "复制本段",
            AppLanguage.english.rawValue: "Duplicate",
        ],
        "curve_editor_delete_stage": [
            AppLanguage.chinese.rawValue: "删除本段",
            AppLanguage.english.rawValue: "Delete",
        ],
        "curve_editor_stage_action_label": [
            AppLanguage.chinese.rawValue: "本段动作",
            AppLanguage.english.rawValue: "Stage Action",
        ],
        "curve_editor_action_pressure_constant": [
            AppLanguage.chinese.rawValue: "恒压",
            AppLanguage.english.rawValue: "Constant",
        ],
        "curve_editor_action_pressure_follow": [
            AppLanguage.chinese.rawValue: "跟随",
            AppLanguage.english.rawValue: "Follow",
        ],
        "curve_editor_action_flow": [
            AppLanguage.chinese.rawValue: "恒流",
            AppLanguage.english.rawValue: "Flow",
        ],
        "curve_editor_action_bloom": [
            AppLanguage.chinese.rawValue: "闷蒸",
            AppLanguage.english.rawValue: "Bloom",
        ],
        "curve_editor_action_meta_pressure_constant": [
            AppLanguage.chinese.rawValue: "压力闭环恒定",
            AppLanguage.english.rawValue: "Closed-loop constant pressure",
        ],
        "curve_editor_action_meta_pressure_follow": [
            AppLanguage.chinese.rawValue: "平滑线性过渡",
            AppLanguage.english.rawValue: "Smooth linear pressure ramp",
        ],
        "curve_editor_action_meta_flow": [
            AppLanguage.chinese.rawValue: "泵流速闭环恒定",
            AppLanguage.english.rawValue: "Closed-loop constant pump flow",
        ],
        "curve_editor_action_meta_bloom": [
            AppLanguage.chinese.rawValue: "停泵静置排气",
            AppLanguage.english.rawValue: "Pump paused for degassing",
        ],
        "curve_editor_target_pressure": [
            AppLanguage.chinese.rawValue: "目标压力",
            AppLanguage.english.rawValue: "Target Pressure",
        ],
        "curve_editor_target_flow": [
            AppLanguage.chinese.rawValue: "目标流速",
            AppLanguage.english.rawValue: "Target Flow",
        ],
        "curve_editor_target_bloom_paused": [
            AppLanguage.chinese.rawValue: "停泵静置",
            AppLanguage.english.rawValue: "Pump Paused",
        ],
        "curve_editor_bloom_notice": [
            AppLanguage.chinese.rawValue: "停水静置闷蒸：水泵暂停且三通阀不泄压，按设定时长自动进入下一段。",
            AppLanguage.english.rawValue: "Bloom soak: pump pauses while the 3-way valve stays closed, advancing automatically when the timer ends.",
        ],
        "curve_editor_exit_header_next": [
            AppLanguage.chinese.rawValue: "满足以下条件切入下一段",
            AppLanguage.english.rawValue: "Advance to next stage when",
        ],
        "curve_editor_exit_header_final": [
            AppLanguage.chinese.rawValue: "满足以下条件结束萃取",
            AppLanguage.english.rawValue: "End extraction when",
        ],
        "curve_editor_exit_type_weight": [
            AppLanguage.chinese.rawValue: "出液重 g",
            AppLanguage.english.rawValue: "Weight g",
        ],
        "curve_editor_exit_type_time": [
            AppLanguage.chinese.rawValue: "时长 s",
            AppLanguage.english.rawValue: "Time s",
        ],
        "curve_editor_exit_type_water": [
            AppLanguage.chinese.rawValue: "注水量 mL",
            AppLanguage.english.rawValue: "Water mL",
        ],
        "curve_editor_stepper_stop_target": [
            AppLanguage.chinese.rawValue: "停机目标",
            AppLanguage.english.rawValue: "Stop Target",
        ],
        "curve_editor_stepper_cumulative_weight": [
            AppLanguage.chinese.rawValue: "累计出液重",
            AppLanguage.english.rawValue: "Cumulative Weight",
        ],
        "curve_editor_stepper_duration": [
            AppLanguage.chinese.rawValue: "持续时长",
            AppLanguage.english.rawValue: "Stage Duration",
        ],
        "curve_editor_stepper_bloom_duration": [
            AppLanguage.chinese.rawValue: "闷蒸静置时长",
            AppLanguage.english.rawValue: "Bloom Hold Time",
        ],
        "curve_editor_stepper_stage_water": [
            AppLanguage.chinese.rawValue: "本段注水",
            AppLanguage.english.rawValue: "Stage Water",
        ],
        "curve_editor_hint_final_weight": [
            AppLanguage.chinese.rawValue: "末段出液重即本杯自动停机目标，避免双重冲突",
            AppLanguage.english.rawValue: "Final stage weight serves as the shot stop target to avoid conflicting limits.",
        ],
        "curve_editor_hint_first_drop": [
            AppLanguage.chinese.rawValue: "≤ 2.0g 作为首滴/见液触发，润湿后自动转入主萃取",
            AppLanguage.english.rawValue: "≤ 2.0g triggers on first drops, shifting into main extraction once wet.",
        ],
        "curve_editor_hint_monotonic_floor": [
            AppLanguage.chinese.rawValue: "累计出液重自动大于前段（最低 %1$@g）",
            AppLanguage.english.rawValue: "Cumulative weight stays above the previous stage (min %1$@g).",
        ],
        "curve_editor_safety_status_auto": [
            AppLanguage.chinese.rawValue: "自动兜底",
            AppLanguage.english.rawValue: "Auto",
        ],
        "curve_editor_safety_status_adjusted": [
            AppLanguage.chinese.rawValue: "已微调",
            AppLanguage.english.rawValue: "Adjusted",
        ],
        "curve_editor_safety_summary": [
            AppLanguage.chinese.rawValue: "安全兜底：超时 %1$ds / 上限 %2$dmL（%3$@） · 微调 ▾",
            AppLanguage.english.rawValue: "Safety Fallback: Timeout %1$ds / Cap %2$dmL (%3$@) · Tune ▾",
        ],
        "curve_editor_safety_summary_with_comp": [
            AppLanguage.chinese.rawValue: "安全兜底：超时 %1$ds / 上限 %2$dmL / 补偿 %3$@（%4$@） · 微调 ▾",
            AppLanguage.english.rawValue: "Safety Fallback: Timeout %1$ds / Cap %2$dmL / Offset %3$@ (%4$@) · Tune ▾",
        ],
        "curve_editor_safety_timeout_label": [
            AppLanguage.chinese.rawValue: "单段安全超时",
            AppLanguage.english.rawValue: "Stage Safety Timeout",
        ],
        "curve_editor_safety_water_label": [
            AppLanguage.chinese.rawValue: "单段安全水量上限",
            AppLanguage.english.rawValue: "Stage Safety Water Cap",
        ],
        "curve_editor_safety_reset_auto": [
            AppLanguage.chinese.rawValue: "恢复自动推算",
            AppLanguage.english.rawValue: "Reset to Auto",
        ],
        "curve_editor_final_compensation_label": [
            AppLanguage.chinese.rawValue: "末段液重补偿",
            AppLanguage.english.rawValue: "Final Weight Offset",
        ],
        "curve_editor_action_create": [
            AppLanguage.chinese.rawValue: "创建曲线",
            AppLanguage.english.rawValue: "Create Curve",
        ],
        "curve_editor_action_save": [
            AppLanguage.chinese.rawValue: "保存",
            AppLanguage.english.rawValue: "Save",
        ],
        "curve_editor_action_save_and_use": [
            AppLanguage.chinese.rawValue: "保存并使用 →",
            AppLanguage.english.rawValue: "Save & Use →",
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
