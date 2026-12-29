import CryptoKit
import Foundation
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Exact Milligram Quantity Codec

public enum BeanQuantityError: Error, Equatable, Sendable {
    case invalidFormat(String)
    case overflow(String)
}

/// Exact decimal-gram <-> milligram (`Int64`) codec matching Android `BeanQuantity`.
/// Uses strict integer arithmetic (no floating point) and trims trailing fractional zeros.
public struct BeanQuantity: Sendable {
    private static let pattern = try! NSRegularExpression(
        pattern: #"\A(?:[0-9]+(?:\.[0-9]{1,3})?|\.[0-9]{1,3})\z"#
    )

    public static func parseGrams(_ value: String) throws -> Int64 {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        guard !normalized.isEmpty,
              pattern.firstMatch(in: normalized, options: [], range: range) != nil else {
            throw BeanQuantityError.invalidFormat(value)
        }

        let parts = normalized.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let wholePart = parts[0]
        var fracPart = parts.count == 2 ? String(parts[1]) : ""
        while fracPart.count < 3 {
            fracPart.append("0")
        }

        var result: Int64 = 0
        for scalar in wholePart.unicodeScalars {
            let digit = Int64(scalar.value - 0x30)
            let (mul, mulOverflow) = result.multipliedReportingOverflow(by: 10)
            guard !mulOverflow else { throw BeanQuantityError.overflow(value) }
            let (sum, addOverflow) = mul.addingReportingOverflow(digit)
            guard !addOverflow else { throw BeanQuantityError.overflow(value) }
            result = sum
        }
        for scalar in fracPart.unicodeScalars {
            let digit = Int64(scalar.value - 0x30)
            let (mul, mulOverflow) = result.multipliedReportingOverflow(by: 10)
            guard !mulOverflow else { throw BeanQuantityError.overflow(value) }
            let (sum, addOverflow) = mul.addingReportingOverflow(digit)
            guard !addOverflow else { throw BeanQuantityError.overflow(value) }
            result = sum
        }
        return result
    }

    public static func formatGrams(_ mg: Int64) -> String {
        if mg == 0 { return "0" }
        let sign = mg < 0 ? "-" : ""
        let magnitude = mg.magnitude
        let whole = magnitude / 1_000
        let frac = magnitude % 1_000
        if frac == 0 {
            return "\(sign)\(whole)"
        }
        var fracDigits = String(frac)
        while fracDigits.count < 3 {
            fracDigits.insert("0", at: fracDigits.startIndex)
        }
        while fracDigits.last == "0" {
            fracDigits.removeLast()
        }
        return "\(sign)\(whole).\(fracDigits)"
    }
}

// MARK: - Proleptic Gregorian Calendar Day Helper

/// Timezone-free proleptic Gregorian calendar date <-> `epochDay` (`LocalDate.toEpochDay()`) converter.
public enum BeanCalendarDay {
    /// Exact Java `LocalDate.MIN` (`-999999999-01-01`) and `LocalDate.MAX` (`+999999999-12-31`).
    public static let minEpochDay: Int64 = -365_243_219_162
    public static let maxEpochDay: Int64 = 365_241_780_471
    public static let validEpochDayRange: ClosedRange<Int64> = minEpochDay...maxEpochDay

    private static let isoRegex = try! NSRegularExpression(pattern: #"\A(\d{4})-(\d{2})-(\d{2})\z"#)

    public static func isValidEpochDay(_ epochDay: Int64) -> Bool {
        validEpochDayRange.contains(epochDay)
    }

    public static func parseISO(_ string: String) -> Int64? {
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        guard let match = isoRegex.firstMatch(in: string, options: [], range: range),
              let yRange = Range(match.range(at: 1), in: string),
              let mRange = Range(match.range(at: 2), in: string),
              let dRange = Range(match.range(at: 3), in: string),
              let year = Int(string[yRange]),
              let month = Int(string[mRange]),
              let day = Int(string[dRange]),
              (1...12).contains(month),
              (1...daysInMonth(year: year, month: month)).contains(day) else {
            return nil
        }
        return daysFromCivil(year: year, month: month, day: day)
    }

    public static func formatISO(epochDay: Int64) -> String {
        let (year, month, day) = civilFromDays(epochDay)
        let yearString: String
        if year >= 0 {
            yearString = zeroPad(year, width: 4)
        } else {
            yearString = "-" + zeroPad(-year, width: 4)
        }
        return "\(yearString)-\(zeroPad(month, width: 2))-\(zeroPad(day, width: 2))"
    }

    public static func todayEpochDay(
        nowMs: Int64 = BeanClock.defaultEpochMs(),
        timeZone: TimeZone = .current
    ) -> Int64 {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let date = Date(timeIntervalSince1970: Double(nowMs) / 1_000.0)
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return daysFromCivil(
            year: components.year ?? 1970,
            month: components.month ?? 1,
            day: components.day ?? 1
        )
    }

    /// Howard Hinnant's `days_from_civil` algorithm (exact for proleptic Gregorian calendar).
    public static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(month <= 2 ? year - 1 : year)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let m = Int64(month)
        let d = Int64(day)
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Howard Hinnant's `civil_from_days` algorithm, returning `nil` outside `LocalDate` bounds.
    public static func checkedCivilFromDays(_ z: Int64) -> (year: Int, month: Int, day: Int)? {
        guard isValidEpochDay(z) else { return nil }
        return computeCivilFromDays(z)
    }

    /// Howard Hinnant's `civil_from_days` algorithm (exact inverse of `daysFromCivil`).
    /// Clamps out-of-range inputs to `minEpochDay...maxEpochDay` so arithmetic never traps.
    public static func civilFromDays(_ z: Int64) -> (year: Int, month: Int, day: Int) {
        let clamped = min(max(z, minEpochDay), maxEpochDay)
        return computeCivilFromDays(clamped)
    }

    private static func computeCivilFromDays(_ z: Int64) -> (year: Int, month: Int, day: Int) {
        let shifted = z + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = shifted - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp + (mp < 10 ? 3 : -9))
        let year = Int(y + (month <= 2 ? 1 : 0))
        return (year, month, day)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    private static func zeroPad(_ value: Int, width: Int) -> String {
        var result = String(value)
        while result.count < width {
            result.insert("0", at: result.startIndex)
        }
        return result
    }
}

public enum BeanClock {
    public static func defaultEpochMs() -> Int64 {
        var ts = timespec()
        if clock_gettime(CLOCK_REALTIME, &ts) == 0 {
            return Int64(ts.tv_sec) * 1_000 + Int64(ts.tv_nsec / 1_000_000)
        }
        return Int64((Date().timeIntervalSince1970 * 1_000.0).rounded(.towardZero))
    }
}

// MARK: - Domain Models

public struct Bean: Equatable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct BeanBatch: Equatable, Hashable, Sendable {
    public let id: String
    public let bean: Bean
    public let initialMg: Int64
    public let purchasedOnEpochDay: Int64?
    public let roastedOnEpochDay: Int64?
    public let openedOnEpochDay: Int64?

    public init(
        id: String,
        bean: Bean,
        initialMg: Int64,
        purchasedOnEpochDay: Int64? = nil,
        roastedOnEpochDay: Int64? = nil,
        openedOnEpochDay: Int64? = nil
    ) {
        self.id = id
        self.bean = bean
        self.initialMg = initialMg
        self.purchasedOnEpochDay = purchasedOnEpochDay
        self.roastedOnEpochDay = roastedOnEpochDay
        self.openedOnEpochDay = openedOnEpochDay
    }
}

public struct BatchBalance: Equatable, Sendable {
    public let batch: BeanBatch
    public let balanceMg: Int64

    public init(batch: BeanBatch, balanceMg: Int64) {
        self.batch = batch
        self.balanceMg = balanceMg
    }
}

public enum InventoryEventKind: UInt8, Equatable, Sendable {
    case add = 0
    case consume = 1
    case adjust = 2
}

public struct InventoryEvent: Equatable, Sendable {
    public let eventId: String
    public let batchId: String
    public let deltaMg: Int64
    public let balanceMg: Int64
    public let kind: InventoryEventKind
    public let reason: String?
    public let occurredAtEpochMs: Int64?

    public init(
        eventId: String,
        batchId: String,
        deltaMg: Int64,
        balanceMg: Int64,
        kind: InventoryEventKind,
        reason: String? = nil,
        occurredAtEpochMs: Int64? = nil
    ) {
        self.eventId = eventId
        self.batchId = batchId
        self.deltaMg = deltaMg
        self.balanceMg = balanceMg
        self.kind = kind
        self.reason = reason
        self.occurredAtEpochMs = occurredAtEpochMs
    }
}

public struct InventoryCorruptionError: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

public enum BeanInventoryError: Error, Equatable, Sendable {
    case invalidArgument(String)
    case conflictingEventId(String)
    case duplicateBatch(String)
    case conflictingBeanName(beanId: String)
    case batchNotFound(String)
    case insufficientStock(batchId: String, balanceMg: Int64, deltaMg: Int64)
    case stockOverflow(batchId: String)
    case persistenceFailed(String)
    case mutf8Error(ModifiedUTF8Error)
}

// MARK: - Binary Ledger Actor

/// Byte-compatible Swift port of Android `io.openhoyi.bean.BeanInventory` (`files/bean_inventory_v1.bin`).
///
/// Format:
/// - Big-Endian magic `0x484F5949`, version `1` or `2` (always writes `2`), event count `Int32`.
/// - Records: `kind(UInt8)`, `eventId(MUTF-8)`, `batchId(MUTF-8)`, `deltaMg(Int64 BE)`,
///   `balanceMg(Int64 BE)`, optional `ADD`/`ADJUST` payload, optional v2 `epochMs` marker + `Int64 BE`.
/// - Trailing 32-byte SHA-256 digest over payload, compared in constant time; trailing bytes rejected.
/// - Atomic durable write strictly precedes in-memory state mutation; corruption preserves disk bytes.
public actor BeanInventoryStore {
    public static let fileName = "bean_inventory_v1.bin"
    public static let magic: UInt32 = 0x484F_5949
    public static let versionV1: Int32 = 1
    public static let versionV2: Int32 = 2
    public static let maxIdLengthUTF16 = 256
    public static let maxTextLengthUTF16 = 4_096

    typealias Writer = @Sendable (Data, URL) -> Bool

    private struct Command: Equatable, Sendable {
        let eventId: String
        let batchId: String
        let kind: InventoryEventKind
        let deltaMg: Int64
        let batch: BeanBatch?
        let reason: String?
    }

    private struct Entry: Equatable, Sendable {
        let command: Command
        let result: InventoryEvent
    }

    private struct ReplayState: Sendable {
        var batchOrder: [String] = []
        var balances: [String: BatchBalance] = [:]
        var entryOrder: [String] = []
        var entries: [String: Entry] = [:]
    }

    public let fileURL: URL
    public private(set) var revision: Int64 = 0

    private let clock: @Sendable () -> Int64
    private let writer: Writer
    private var state: ReplayState

    public init(
        sandbox: StorageSandbox,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) throws {
        try self.init(
            fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName),
            clock: clock
        )
    }

    public init(
        fileURL: URL,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) throws {
        try self.init(
            fileURL: fileURL,
            clock: clock,
            writer: { data, url in DurableFileStore.writeAtomicDurable(data: data, to: url) }
        )
    }

    init(
        fileURL: URL,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        writer: @escaping Writer
    ) throws {
        self.fileURL = fileURL.standardizedFileURL
        self.clock = clock
        self.writer = writer

        if let rawData = try DurableFileStore.readData(at: self.fileURL) {
            self.state = try Self.loadAndReplay(rawData)
        } else {
            self.state = ReplayState()
        }
    }

    // MARK: - Queries

    public func batches() -> [BatchBalance] {
        state.batchOrder.compactMap { state.balances[$0] }
    }

    public func batch(id: String) -> BatchBalance? {
        state.balances[id]
    }

    public func events() -> [InventoryEvent] {
        state.entryOrder.compactMap { state.entries[$0]?.result }
    }

    // MARK: - Mutations

    public func addBatch(eventId: String, batch: BeanBatch) throws -> InventoryEvent {
        try addBatch(eventId: eventId, batch: batch, occurredAtEpochMs: clock())
    }

    public func addBatch(
        eventId: String,
        batch: BeanBatch,
        occurredAtEpochMs: Int64?
    ) throws -> InventoryEvent {
        let command = Command(
            eventId: eventId,
            batchId: batch.id,
            kind: .add,
            deltaMg: batch.initialMg,
            batch: batch,
            reason: nil
        )
        return try commit(command, occurredAtEpochMs: occurredAtEpochMs)
    }

    public func consume(eventId: String, batchId: String, amountMg: Int64) throws -> InventoryEvent {
        try consume(eventId: eventId, batchId: batchId, amountMg: amountMg, occurredAtEpochMs: clock())
    }

    public func consume(
        eventId: String,
        batchId: String,
        amountMg: Int64,
        occurredAtEpochMs: Int64?
    ) throws -> InventoryEvent {
        guard amountMg > 0 else {
            throw BeanInventoryError.invalidArgument("Consumption must be positive mg")
        }
        let command = Command(
            eventId: eventId,
            batchId: batchId,
            kind: .consume,
            deltaMg: -amountMg,
            batch: nil,
            reason: nil
        )
        return try commit(command, occurredAtEpochMs: occurredAtEpochMs)
    }

    public func adjust(
        eventId: String,
        batchId: String,
        deltaMg: Int64,
        reason: String
    ) throws -> InventoryEvent {
        try adjust(eventId: eventId, batchId: batchId, deltaMg: deltaMg, reason: reason, occurredAtEpochMs: clock())
    }

    public func adjust(
        eventId: String,
        batchId: String,
        deltaMg: Int64,
        reason: String,
        occurredAtEpochMs: Int64?
    ) throws -> InventoryEvent {
        let command = Command(
            eventId: eventId,
            batchId: batchId,
            kind: .adjust,
            deltaMg: deltaMg,
            batch: nil,
            reason: reason
        )
        return try commit(command, occurredAtEpochMs: occurredAtEpochMs)
    }

    // MARK: - Stateless Binary Validation Helper

    public static func decodeSnapshot(from data: Data) throws -> (batches: [BatchBalance], events: [InventoryEvent]) {
        let replayed = try loadAndReplay(data)
        return (
            batches: replayed.batchOrder.compactMap { replayed.balances[$0] },
            events: replayed.entryOrder.compactMap { replayed.entries[$0]?.result }
        )
    }

    // MARK: - Internals

    private func commit(_ command: Command, occurredAtEpochMs: Int64?) throws -> InventoryEvent {
        if let existing = state.entries[command.eventId] {
            guard existing.command == command else {
                throw BeanInventoryError.conflictingEventId(command.eventId)
            }
            return existing.result
        }

        let (nextBalances, nextBatchOrder, result) = try Self.apply(
            command,
            balances: state.balances,
            batchOrder: state.batchOrder,
            occurredAtEpochMs: occurredAtEpochMs
        )

        var nextEntries = state.entries
        var nextEntryOrder = state.entryOrder
        nextEntryOrder.append(command.eventId)
        nextEntries[command.eventId] = Entry(command: command, result: result)

        let orderedEntries = nextEntryOrder.compactMap { nextEntries[$0] }
        let encoded = try Self.encode(orderedEntries)
        guard writer(encoded, fileURL) else {
            throw BeanInventoryError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }

        state = ReplayState(
            batchOrder: nextBatchOrder,
            balances: nextBalances,
            entryOrder: nextEntryOrder,
            entries: nextEntries
        )
        revision += 1
        return result
    }

    private static func loadAndReplay(_ bytes: Data) throws -> ReplayState {
        let decodedEntries: [Entry]
        do {
            decodedEntries = try decodeEntries(bytes)
        } catch let corruption as InventoryCorruptionError {
            throw corruption
        } catch {
            throw InventoryCorruptionError(String(describing: error))
        }

        var replayed = ReplayState()
        for entry in decodedEntries {
            guard replayed.entries[entry.command.eventId] == nil else {
                throw InventoryCorruptionError("Duplicate stored event")
            }
            do {
                let (nextBalances, nextBatchOrder, computed) = try apply(
                    entry.command,
                    balances: replayed.balances,
                    batchOrder: replayed.batchOrder,
                    occurredAtEpochMs: entry.result.occurredAtEpochMs
                )
                guard computed == entry.result else {
                    throw InventoryCorruptionError("Inconsistent stored balance")
                }
                replayed.balances = nextBalances
                replayed.batchOrder = nextBatchOrder
                replayed.entryOrder.append(entry.command.eventId)
                replayed.entries[entry.command.eventId] = entry
            } catch let corruption as InventoryCorruptionError {
                throw corruption
            } catch {
                throw InventoryCorruptionError("Replay failed: \(error)")
            }
        }
        return replayed
    }

    private static func apply(
        _ command: Command,
        balances: [String: BatchBalance],
        batchOrder: [String],
        occurredAtEpochMs: Int64?
    ) throws -> ([String: BatchBalance], [String], InventoryEvent) {
        try validateText(command.eventId, maxUTF16: maxIdLengthUTF16, label: "Event ID")
        try validateText(command.batchId, maxUTF16: maxIdLengthUTF16, label: "Batch ID")
        if let ts = occurredAtEpochMs, ts < 0 {
            throw BeanInventoryError.invalidArgument("Event timestamp must be non-negative")
        }

        let resolvedBatch: BeanBatch
        let nextBalance: Int64

        switch command.kind {
        case .add:
            guard let batch = command.batch,
                  batch.id == command.batchId,
                  command.deltaMg == batch.initialMg,
                  command.reason == nil else {
                throw BeanInventoryError.invalidArgument("Invalid ADD command payload")
            }
            try validateText(batch.bean.id, maxUTF16: maxIdLengthUTF16, label: "Bean ID")
            try validateText(batch.bean.name, maxUTF16: maxTextLengthUTF16, label: "Bean name")
            for optionalDay in [batch.purchasedOnEpochDay, batch.roastedOnEpochDay, batch.openedOnEpochDay] {
                if let day = optionalDay, !BeanCalendarDay.isValidEpochDay(day) {
                    throw BeanInventoryError.invalidArgument("Date epochDay out of range: \(day)")
                }
            }
            guard batch.initialMg > 0 else {
                throw BeanInventoryError.invalidArgument("Initial stock must be positive mg")
            }
            guard balances[batch.id] == nil else {
                throw BeanInventoryError.duplicateBatch(batch.id)
            }
            if balances.values.contains(where: { $0.batch.bean.id == batch.bean.id && $0.batch.bean != batch.bean }) {
                throw BeanInventoryError.conflictingBeanName(beanId: batch.bean.id)
            }
            resolvedBatch = batch
            nextBalance = batch.initialMg

        case .consume, .adjust:
            guard command.batch == nil else {
                throw BeanInventoryError.invalidArgument("Batch payload not allowed for \(command.kind)")
            }
            if command.kind == .consume {
                guard command.deltaMg < 0, command.deltaMg != Int64.min, command.reason == nil else {
                    throw BeanInventoryError.invalidArgument("Invalid CONSUME delta or reason")
                }
            } else {
                guard command.deltaMg != 0 else {
                    throw BeanInventoryError.invalidArgument("Adjustment must be nonzero")
                }
                guard let reason = command.reason else {
                    throw BeanInventoryError.invalidArgument("Adjustment reason required")
                }
                try validateText(reason, maxUTF16: maxTextLengthUTF16, label: "Adjustment reason")
            }
            guard let previous = balances[command.batchId] else {
                throw BeanInventoryError.batchNotFound(command.batchId)
            }
            let (sum, overflow) = previous.balanceMg.addingReportingOverflow(command.deltaMg)
            guard !overflow else {
                throw BeanInventoryError.stockOverflow(batchId: command.batchId)
            }
            guard sum >= 0 else {
                throw BeanInventoryError.insufficientStock(
                    batchId: command.batchId,
                    balanceMg: previous.balanceMg,
                    deltaMg: command.deltaMg
                )
            }
            resolvedBatch = previous.batch
            nextBalance = sum
        }

        var nextBalances = balances
        var nextOrder = batchOrder
        if nextBalances[resolvedBatch.id] == nil {
            nextOrder.append(resolvedBatch.id)
        }
        nextBalances[resolvedBatch.id] = BatchBalance(batch: resolvedBatch, balanceMg: nextBalance)
        let event = InventoryEvent(
            eventId: command.eventId,
            batchId: resolvedBatch.id,
            deltaMg: command.deltaMg,
            balanceMg: nextBalance,
            kind: command.kind,
            reason: command.reason,
            occurredAtEpochMs: occurredAtEpochMs
        )
        return (nextBalances, nextOrder, event)
    }

    private static func validateText(_ value: String, maxUTF16: Int, label: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf16.count <= maxUTF16 else {
            throw BeanInventoryError.invalidArgument("\(label) must be nonblank and at most \(maxUTF16) characters")
        }
    }

    // MARK: - Binary Codec (Big-Endian + MUTF-8 + Trailing SHA-256)

    private static func encode(_ records: [Entry]) throws -> Data {
        var payload = Data()
        payload.reserveCapacity(12 + records.count * 64)
        appendBE(magic, to: &payload)
        appendBE(versionV2, to: &payload)
        guard let count = Int32(exactly: records.count) else {
            throw BeanInventoryError.invalidArgument("Event count exceeds Int32")
        }
        appendBE(count, to: &payload)

        for entry in records {
            let command = entry.command
            payload.append(command.kind.rawValue)
            try appendUTF(command.eventId, to: &payload)
            try appendUTF(command.batchId, to: &payload)
            appendBE(command.deltaMg, to: &payload)
            appendBE(entry.result.balanceMg, to: &payload)

            switch command.kind {
            case .add:
                guard let batch = command.batch else {
                    throw BeanInventoryError.invalidArgument("Missing batch for ADD")
                }
                try appendUTF(batch.bean.id, to: &payload)
                try appendUTF(batch.bean.name, to: &payload)
                appendOptionalInt64(batch.purchasedOnEpochDay, to: &payload)
                appendOptionalInt64(batch.roastedOnEpochDay, to: &payload)
                appendOptionalInt64(batch.openedOnEpochDay, to: &payload)
            case .adjust:
                guard let reason = command.reason else {
                    throw BeanInventoryError.invalidArgument("Missing reason for ADJUST")
                }
                try appendUTF(reason, to: &payload)
            case .consume:
                break
            }
            appendOptionalInt64(entry.result.occurredAtEpochMs, to: &payload)
        }

        let digest = Data(SHA256.hash(data: payload))
        var result = payload
        result.append(digest)
        return result
    }

    private static func decodeEntries(_ bytes: Data) throws -> [Entry] {
        guard bytes.count >= 44 else {
            throw InventoryCorruptionError("Truncated inventory")
        }
        let payloadEnd = bytes.count - 32
        let payload = bytes.prefix(payloadEnd)
        let storedHash = bytes.suffix(32)
        let computedHash = Data(SHA256.hash(data: payload))
        guard constantTimeEqual(computedHash, storedHash) else {
            throw InventoryCorruptionError("Inventory checksum mismatch")
        }

        var reader = BigEndianReader(bytes: Array(payload))
        let fileMagic = try reader.readUInt32()
        guard fileMagic == magic else {
            throw InventoryCorruptionError("Unknown inventory format")
        }
        let version = try reader.readInt32()
        guard version == versionV1 || version == versionV2 else {
            throw InventoryCorruptionError("Unknown inventory format")
        }
        let count = try reader.readInt32()
        guard count >= 0, Int(count) <= payload.count / 23 else {
            throw InventoryCorruptionError("Invalid event count")
        }

        var entries: [Entry] = []
        entries.reserveCapacity(Int(count))
        for _ in 0..<Int(count) {
            let rawKind = try reader.readUInt8()
            guard let kind = InventoryEventKind(rawValue: rawKind) else {
                throw InventoryCorruptionError("Unknown event type")
            }
            let eventId = try reader.readUTF()
            let batchId = try reader.readUTF()
            let deltaMg = try reader.readInt64()
            let balanceMg = try reader.readInt64()

            let batch: BeanBatch?
            if kind == .add {
                let beanId = try reader.readUTF()
                let beanName = try reader.readUTF()
                let purchased = try reader.readOptionalDate()
                let roasted = try reader.readOptionalDate()
                let opened = try reader.readOptionalDate()
                batch = BeanBatch(
                    id: batchId,
                    bean: Bean(id: beanId, name: beanName),
                    initialMg: deltaMg,
                    purchasedOnEpochDay: purchased,
                    roastedOnEpochDay: roasted,
                    openedOnEpochDay: opened
                )
            } else {
                batch = nil
            }

            let reason: String? = (kind == .adjust) ? try reader.readUTF() : nil
            let occurredAtEpochMs: Int64?
            if version >= versionV2 {
                occurredAtEpochMs = try reader.readOptionalInt64(label: "timestamp")
                if let ts = occurredAtEpochMs, ts < 0 {
                    throw InventoryCorruptionError("Invalid timestamp")
                }
            } else {
                occurredAtEpochMs = nil
            }

            entries.append(Entry(
                command: Command(
                    eventId: eventId,
                    batchId: batchId,
                    kind: kind,
                    deltaMg: deltaMg,
                    batch: batch,
                    reason: reason
                ),
                result: InventoryEvent(
                    eventId: eventId,
                    batchId: batchId,
                    deltaMg: deltaMg,
                    balanceMg: balanceMg,
                    kind: kind,
                    reason: reason,
                    occurredAtEpochMs: occurredAtEpochMs
                )
            ))
        }

        guard reader.remaining == 0 else {
            throw InventoryCorruptionError("Trailing inventory data")
        }
        return entries
    }

    private static func appendUTF(_ string: String, to data: inout Data) throws {
        let encoded: Data
        do {
            encoded = try ModifiedUTF8.encode(string)
        } catch let error as ModifiedUTF8Error {
            throw BeanInventoryError.mutf8Error(error)
        }
        guard encoded.count <= Int(UInt16.max) else {
            throw BeanInventoryError.mutf8Error(.payloadTooLong(encoded.count))
        }
        appendBE(UInt16(encoded.count), to: &data)
        data.append(encoded)
    }

    private static func appendOptionalInt64(_ value: Int64?, to data: inout Data) {
        if let value {
            data.append(1)
            appendBE(value, to: &data)
        } else {
            data.append(0)
        }
    }

    private static func appendBE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendBE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendBE(_ value: Int32, to data: inout Data) {
        appendBE(UInt32(bitPattern: value), to: &data)
    }

    private static func appendBE(_ value: Int64, to data: inout Data) {
        let bits = UInt64(bitPattern: value)
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((bits >> shift) & 0xFF))
        }
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= a ^ b
        }
        return diff == 0
    }

    private struct BigEndianReader {
        let bytes: [UInt8]
        var cursor: Int = 0

        var remaining: Int { bytes.count - cursor }

        mutating func readUInt8() throws -> UInt8 {
            guard remaining >= 1 else {
                throw InventoryCorruptionError("Truncated inventory")
            }
            let value = bytes[cursor]
            cursor += 1
            return value
        }

        mutating func readUInt16() throws -> UInt16 {
            guard remaining >= 2 else {
                throw InventoryCorruptionError("Truncated inventory")
            }
            let value = (UInt16(bytes[cursor]) << 8) | UInt16(bytes[cursor + 1])
            cursor += 2
            return value
        }

        mutating func readUInt32() throws -> UInt32 {
            guard remaining >= 4 else {
                throw InventoryCorruptionError("Truncated inventory")
            }
            let value = (UInt32(bytes[cursor]) << 24)
                | (UInt32(bytes[cursor + 1]) << 16)
                | (UInt32(bytes[cursor + 2]) << 8)
                | UInt32(bytes[cursor + 3])
            cursor += 4
            return value
        }

        mutating func readInt32() throws -> Int32 {
            Int32(bitPattern: try readUInt32())
        }

        mutating func readInt64() throws -> Int64 {
            guard remaining >= 8 else {
                throw InventoryCorruptionError("Truncated inventory")
            }
            var value: UInt64 = 0
            for i in 0..<8 {
                value = (value << 8) | UInt64(bytes[cursor + i])
            }
            cursor += 8
            return Int64(bitPattern: value)
        }

        mutating func readUTF() throws -> String {
            let length = Int(try readUInt16())
            guard remaining >= length else {
                throw InventoryCorruptionError("Truncated MUTF-8 string")
            }
            let slice = Data(bytes[cursor..<(cursor + length)])
            cursor += length
            return try ModifiedUTF8.decode(slice)
        }

        mutating func readOptionalInt64(label: String) throws -> Int64? {
            let marker = try readUInt8()
            switch marker {
            case 0: return nil
            case 1: return try readInt64()
            default: throw InventoryCorruptionError("Invalid \(label) marker")
            }
        }

        mutating func readOptionalDate() throws -> Int64? {
            guard let day = try readOptionalInt64(label: "date") else { return nil }
            guard BeanCalendarDay.isValidEpochDay(day) else {
                throw InventoryCorruptionError("Invalid date")
            }
            return day
        }
    }
}
