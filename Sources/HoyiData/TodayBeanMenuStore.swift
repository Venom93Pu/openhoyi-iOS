import Foundation

public struct TodayBeanMenuSnapshot: Equatable, Sendable {
    public let barSignature: String
    public let customBarSignature: String?
    public let sharedShopSignature: String?
    public let hiddenBatchIds: Set<String>
    public let shownHoldBatchIds: Set<String>
    public let showCardGrind: Bool

    public init(
        barSignature: String,
        customBarSignature: String?,
        sharedShopSignature: String?,
        hiddenBatchIds: Set<String>,
        shownHoldBatchIds: Set<String>,
        showCardGrind: Bool = true
    ) {
        self.barSignature = barSignature
        self.customBarSignature = customBarSignature
        self.sharedShopSignature = sharedShopSignature
        self.hiddenBatchIds = hiddenBatchIds
        self.shownHoldBatchIds = shownHoldBatchIds
        self.showCardGrind = showCardGrind
    }
}

/// Typed curation wrapper over `prefs/today_bean_menu.json`, aligned 1:1 with Android
/// `TodayMenuPreferences`. Isolated from `BeanMetadataStore` so hiding a batch on the bar menu
/// never mutates its inventory archived state.
///
/// Bar signature priority:
/// 1. Custom `bar_signature` saved in `today_bean_menu`
/// 2. Shared `shop_signature` from `shot_print_preferences`
/// 3. Default fallback `HOYI BAR`
public actor TodayBeanMenuStore {
    public static let keyBarSignature = "bar_signature"
    public static let keyHiddenBatchIds = "hidden_batch_ids"
    public static let keyShownHoldBatchIds = "shown_hold_batch_ids"
    public static let keyShowCardGrind = "show_card_grind"
    public static let keySharedShopSignature = "shop_signature"
    public static let defaultBarSignature = "HOYI BAR"
    public static let defaultShowCardGrind = true
    public static let maxSignatureChars = 40

    private static let whitespaceCollapseRegex = try! NSRegularExpression(pattern: #"\s+"#)

    private let preferences: PreferencesStore

    public init(sandbox: StorageSandbox) {
        self.preferences = PreferencesStore(sandbox: sandbox)
    }

    public init(preferences: PreferencesStore) {
        self.preferences = preferences
    }

    // MARK: - Snapshot & Signature

    public func snapshot() async throws -> TodayBeanMenuSnapshot {
        let entries = try await preferences.readEntries(group: .todayBeanMenu)
        let custom = Self.extractString(entries, key: Self.keyBarSignature).flatMap(Self.cleanOptionalSignature)
        let shared = await sharedShopSignature()
        let effective = custom ?? shared ?? Self.defaultBarSignature
        return TodayBeanMenuSnapshot(
            barSignature: effective,
            customBarSignature: custom,
            sharedShopSignature: shared,
            hiddenBatchIds: Self.extractCleanedSet(entries, key: Self.keyHiddenBatchIds),
            shownHoldBatchIds: Self.extractCleanedSet(entries, key: Self.keyShownHoldBatchIds),
            showCardGrind: Self.extractBool(entries, key: Self.keyShowCardGrind) ?? Self.defaultShowCardGrind
        )
    }

    // MARK: - Card Grind Display Toggle

    public func showCardGrind() async throws -> Bool {
        let entries = try await preferences.readEntries(group: .todayBeanMenu)
        return Self.extractBool(entries, key: Self.keyShowCardGrind) ?? Self.defaultShowCardGrind
    }

    @discardableResult
    public func setShowCardGrind(_ show: Bool) async throws -> Bool {
        var entries = try await preferences.readEntries(group: .todayBeanMenu)
        entries[Self.keyShowCardGrind] = .bool(show)
        try await preferences.writeEntries(entries, group: .todayBeanMenu)
        return show
    }

    public func customBarSignature() async throws -> String? {
        let entries = try await preferences.readEntries(group: .todayBeanMenu)
        return Self.extractString(entries, key: Self.keyBarSignature).flatMap(Self.cleanOptionalSignature)
    }

    public func sharedShopSignature() async -> String? {
        guard let entries = try? await preferences.readEntries(group: .shotPrintPreferences) else {
            return nil
        }
        return Self.extractString(entries, key: Self.keySharedShopSignature).flatMap(Self.cleanOptionalSignature)
    }

    public func fallbackBarSignature() async -> String {
        await sharedShopSignature() ?? Self.defaultBarSignature
    }

    public func barSignature() async throws -> String {
        if let custom = try await customBarSignature() {
            return custom
        }
        return await fallbackBarSignature()
    }

    @discardableResult
    public func setBarSignature(_ raw: String) async throws -> String {
        let cleaned = Self.cleanOptionalSignature(raw)
        var entries = try await preferences.readEntries(group: .todayBeanMenu)
        entries[Self.keyBarSignature] = .string(cleaned ?? "")
        try await preferences.writeEntries(entries, group: .todayBeanMenu)
        if let cleaned {
            return cleaned
        }
        return await fallbackBarSignature()
    }

    // MARK: - Hidden Batches

    public func hiddenBatchIds() async throws -> Set<String> {
        let entries = try await preferences.readEntries(group: .todayBeanMenu)
        return Self.extractCleanedSet(entries, key: Self.keyHiddenBatchIds)
    }

    public func isBatchHidden(_ batchId: String) async throws -> Bool {
        try await hiddenBatchIds().contains(batchId)
    }

    @discardableResult
    public func setBatchHidden(_ batchId: String, hidden: Bool) async throws -> Set<String> {
        var entries = try await preferences.readEntries(group: .todayBeanMenu)
        var next = Self.extractCleanedSet(entries, key: Self.keyHiddenBatchIds)
        let key = batchId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return next }
        if hidden {
            next.insert(key)
        } else {
            next.remove(key)
        }
        entries[Self.keyHiddenBatchIds] = .stringSet(next)
        try await preferences.writeEntries(entries, group: .todayBeanMenu)
        return next
    }

    @discardableResult
    public func clearHiddenBatches() async throws -> Set<String> {
        var entries = try await preferences.readEntries(group: .todayBeanMenu)
        entries[Self.keyHiddenBatchIds] = .stringSet([])
        try await preferences.writeEntries(entries, group: .todayBeanMenu)
        return []
    }

    // MARK: - Shown Hold Batches (TRANSIT / FROZEN)

    public func shownHoldBatchIds() async throws -> Set<String> {
        let entries = try await preferences.readEntries(group: .todayBeanMenu)
        return Self.extractCleanedSet(entries, key: Self.keyShownHoldBatchIds)
    }

    public func isHoldBatchShown(_ batchId: String) async throws -> Bool {
        try await shownHoldBatchIds().contains(batchId)
    }

    @discardableResult
    public func setHoldBatchShown(_ batchId: String, shown: Bool) async throws -> Set<String> {
        var entries = try await preferences.readEntries(group: .todayBeanMenu)
        var next = Self.extractCleanedSet(entries, key: Self.keyShownHoldBatchIds)
        let key = batchId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return next }
        if shown {
            next.insert(key)
        } else {
            next.remove(key)
        }
        entries[Self.keyShownHoldBatchIds] = .stringSet(next)
        try await preferences.writeEntries(entries, group: .todayBeanMenu)
        return next
    }

    @discardableResult
    public func clearShownHoldBatches() async throws -> Set<String> {
        var entries = try await preferences.readEntries(group: .todayBeanMenu)
        entries[Self.keyShownHoldBatchIds] = .stringSet([])
        try await preferences.writeEntries(entries, group: .todayBeanMenu)
        return []
    }

    // MARK: - Normalization Helpers

    public static func cleanOptionalSignature(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let noTabs = raw.replacingOccurrences(of: "\t", with: " ")
        let stripped = BeanMetadataStore.stripControlChars(noTabs, allowNewline: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
        let collapsed = whitespaceCollapseRegex.stringByReplacingMatches(
            in: stripped,
            options: [],
            range: range,
            withTemplate: " "
        )
        let capped = prefixUTF16(collapsed, maxUnits: maxSignatureChars)
        return capped.isEmpty ? nil : capped
    }

    public static func sanitizeSignature(_ raw: String?) -> String {
        cleanOptionalSignature(raw) ?? defaultBarSignature
    }

    private static func prefixUTF16(_ value: String, maxUnits: Int) -> String {
        guard value.utf16.count > maxUnits else { return value }
        var out = ""
        var used = 0
        for scalar in value.unicodeScalars {
            let cost = scalar.utf16.count
            if used + cost > maxUnits { break }
            out.unicodeScalars.append(scalar)
            used += cost
        }
        return out
    }

    private static func extractString(_ entries: [String: PreferenceValue], key: String) -> String? {
        if case .string(let value) = entries[key] {
            return value
        }
        return nil
    }

    private static func extractBool(_ entries: [String: PreferenceValue], key: String) -> Bool? {
        if case .bool(let value) = entries[key] {
            return value
        }
        return nil
    }

    private static func extractCleanedSet(_ entries: [String: PreferenceValue], key: String) -> Set<String> {
        guard case .stringSet(let values) = entries[key] else {
            return []
        }
        return Set(values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }
}
