import Foundation

public struct DefaultBeanConfig: Equatable, Sendable {
    public let beanId: String
    public let preferredBatchId: String?
    public let doseMg: Int64?

    public init(
        beanId: String,
        preferredBatchId: String? = nil,
        doseMg: Int64? = nil
    ) {
        self.beanId = beanId
        self.preferredBatchId = preferredBatchId
        self.doseMg = doseMg
    }
}

public enum DefaultBeanPreferenceError: Error, Equatable, Sendable {
    case invalidBeanId
    case invalidPreferredBatchId
    case invalidDoseMg
}

/// Local device preference store for the persistent default extraction coffee bean (`prefs/default_bean.json`).
///
/// Included in 23-group local app backups (omitted when empty for 22-group compatibility) and
/// strictly excluded from LAN BeanShelf sync. `skipNextShot` is process-memory only so an app
/// restart or a completed real extraction automatically returns to the default bean.
public actor DefaultBeanPreferenceStore {
    public static let keyBeanId = "bean_id"
    public static let keyPreferredBatchId = "preferred_batch_id"
    public static let keyDoseMg = "dose_mg"
    public static let fallbackDoseMg: Int64 = 18_000

    private let preferences: PreferencesStore
    private var skipNextShotFlag: Bool = false
    public private(set) var revision: UInt64 = 0

    public init(sandbox: StorageSandbox) {
        self.preferences = PreferencesStore(sandbox: sandbox)
    }

    public init(preferences: PreferencesStore) {
        self.preferences = preferences
    }

    public func current() async throws -> DefaultBeanConfig? {
        let entries = try await preferences.readEntries(group: .defaultBean)
        guard case .string(let rawBeanId) = entries[Self.keyBeanId] else {
            return nil
        }
        let beanId = rawBeanId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !beanId.isEmpty else { return nil }

        let preferredBatchId: String?
        if case .string(let rawBatchId) = entries[Self.keyPreferredBatchId] {
            let trimmed = rawBatchId.trimmingCharacters(in: .whitespacesAndNewlines)
            preferredBatchId = trimmed.isEmpty ? nil : trimmed
        } else {
            preferredBatchId = nil
        }

        let doseMg: Int64?
        switch entries[Self.keyDoseMg] {
        case .long(let value) where (1...BeanMetadataStore.maxDoseMg).contains(value):
            doseMg = value
        case .int(let value) where (1...BeanMetadataStore.maxDoseMg).contains(Int64(value)):
            doseMg = Int64(value)
        default:
            doseMg = nil
        }

        return DefaultBeanConfig(
            beanId: beanId,
            preferredBatchId: preferredBatchId,
            doseMg: doseMg
        )
    }

    public func isDefaultBean(_ beanId: String?) async throws -> Bool {
        guard let id = beanId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return false
        }
        return try await current()?.beanId == id
    }

    public func isSkippingNextShot() async throws -> Bool {
        guard skipNextShotFlag else { return false }
        return try await current() != nil
    }

    public func set(
        beanId: String,
        preferredBatchId: String? = nil,
        doseMg: Int64? = nil
    ) async throws {
        let cleanBeanId = beanId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanBeanId.isEmpty, cleanBeanId.utf16.count <= BeanMetadataStore.maxBeanIdChars else {
            throw DefaultBeanPreferenceError.invalidBeanId
        }
        let cleanBatchId: String?
        if let preferredBatchId {
            let trimmed = preferredBatchId.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                cleanBatchId = nil
            } else {
                guard trimmed.utf16.count <= BeanMetadataStore.maxBeanIdChars else {
                    throw DefaultBeanPreferenceError.invalidPreferredBatchId
                }
                cleanBatchId = trimmed
            }
        } else {
            cleanBatchId = nil
        }
        if let doseMg, !(1...BeanMetadataStore.maxDoseMg).contains(doseMg) {
            throw DefaultBeanPreferenceError.invalidDoseMg
        }

        let previous = try await current()
        let hadSkip = skipNextShotFlag
        let next = DefaultBeanConfig(beanId: cleanBeanId, preferredBatchId: cleanBatchId, doseMg: doseMg)
        if previous != next || hadSkip {
            try await writeConfig(next)
            skipNextShotFlag = false
            revision += 1
        }
    }

    @discardableResult
    public func updateDoseIfMatches(beanId: String, doseMg: Int64) async throws -> Bool {
        guard (1...BeanMetadataStore.maxDoseMg).contains(doseMg) else {
            throw DefaultBeanPreferenceError.invalidDoseMg
        }
        guard let existing = try await current() else { return false }
        guard existing.beanId == beanId.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        guard existing.doseMg != doseMg else { return false }
        try await writeConfig(
            DefaultBeanConfig(
                beanId: existing.beanId,
                preferredBatchId: existing.preferredBatchId,
                doseMg: doseMg
            )
        )
        revision += 1
        return true
    }

    @discardableResult
    public func updatePreferredBatchIfMatches(beanId: String, batchId: String?) async throws -> Bool {
        guard let existing = try await current() else { return false }
        guard existing.beanId == beanId.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        let cleanBatchId: String?
        if let batchId {
            let trimmed = batchId.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                cleanBatchId = nil
            } else {
                guard trimmed.utf16.count <= BeanMetadataStore.maxBeanIdChars else {
                    throw DefaultBeanPreferenceError.invalidPreferredBatchId
                }
                cleanBatchId = trimmed
            }
        } else {
            cleanBatchId = nil
        }
        guard existing.preferredBatchId != cleanBatchId else { return false }
        try await writeConfig(
            DefaultBeanConfig(
                beanId: existing.beanId,
                preferredBatchId: cleanBatchId,
                doseMg: existing.doseMg
            )
        )
        revision += 1
        return true
    }

    public func clear() async throws {
        let hadConfig = try await current() != nil
        let hadSkip = skipNextShotFlag
        if hadConfig || hadSkip {
            try await preferences.writeEntries([:], group: .defaultBean)
            skipNextShotFlag = false
            revision += 1
        }
    }

    @discardableResult
    public func skipNextShot() async throws -> Bool {
        guard try await current() != nil else { return false }
        guard !skipNextShotFlag else { return false }
        skipNextShotFlag = true
        revision += 1
        return true
    }

    @discardableResult
    public func restoreAfterSkip() -> Bool {
        guard skipNextShotFlag else { return false }
        skipNextShotFlag = false
        revision += 1
        return true
    }

    public func reloadAfterExternalChange() async {
        let exists = (try? await current()) != nil
        if !exists {
            skipNextShotFlag = false
        }
        revision += 1
    }

    private func writeConfig(_ config: DefaultBeanConfig) async throws {
        var entries: [String: PreferenceValue] = [
            Self.keyBeanId: .string(config.beanId),
        ]
        if let preferredBatchId = config.preferredBatchId, !preferredBatchId.isEmpty {
            entries[Self.keyPreferredBatchId] = .string(preferredBatchId)
        }
        if let doseMg = config.doseMg, doseMg > 0 {
            entries[Self.keyDoseMg] = .long(doseMg)
        }
        try await preferences.writeEntries(entries, group: .defaultBean)
    }
}
