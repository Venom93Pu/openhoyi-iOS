import Foundation
import HoyiProtocol
import HoyiSession

public struct CurveUsageStats: Equatable, Sendable {
    public let count: Int64
    public let lastUsedAtMs: Int64?

    public init(count: Int64, lastUsedAtMs: Int64?) {
        self.count = count
        self.lastUsedAtMs = lastUsedAtMs
    }
}

public struct CurveUsage: Equatable, Sendable {
    public let shotId: String
    public let curveId: String
    public let startedAtMs: Int64
    public let fingerprint: String?

    public init(shotId: String, curveId: String, startedAtMs: Int64, fingerprint: String? = nil) {
        self.shotId = shotId
        self.curveId = curveId
        self.startedAtMs = startedAtMs
        self.fingerprint = fingerprint
    }
}

public enum CurveUsageLedgerError: Error, Equatable, Sendable {
    case corruptedLedger(String)
    case persistenceFailed(String)
    case invalidEntry(String)
    case conflictingIdentity(shotId: String)
    case invalidFingerprint(String)
    case fingerprintUnsupportedCurve(String)
    case conflictingFingerprint(shotId: String)
}

/// Permanent observed curve usage ledger (`curve_usage_v1.tsv`), independent of bounded shot history.
/// Wire format matches Android `CurveUsageLedger`:
/// `OPENHOYI_CURVE_USES_1\n<b64url(shotId)>\t<b64url(curveId)>\t<startedAtMs>[\t<sha256-hex>]`.
public actor CurveUsageLedger {
    public static let fileName = "curve_usage_v1.tsv"
    public static let header = "OPENHOYI_CURVE_USES_1"

    public let fileURL: URL
    public private(set) var revision: Int64 = 0

    private var useOrder: [String] = []
    private var uses: [String: CurveUsage] = [:]

    public init(sandbox: StorageSandbox) throws {
        try self.init(fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName))
    }

    public init(fileURL: URL) throws {
        self.fileURL = fileURL.standardizedFileURL
        if let rawData = try DurableFileStore.readData(at: self.fileURL) {
            guard let raw = String(data: rawData, encoding: .utf8) else {
                throw CurveUsageLedgerError.corruptedLedger("invalid UTF-8")
            }
            let decoded = try Self.decode(raw)
            self.useOrder = decoded.order
            self.uses = decoded.uses
        }
    }

    @discardableResult
    public func record(shotId: String, curveId: String, startedAtMs: Int64) throws -> Bool {
        guard Self.isValidIdentity(shotId: shotId, curveId: curveId, startedAtMs: startedAtMs) else {
            throw CurveUsageLedgerError.invalidEntry("invalid usage identity or timestamp")
        }
        if let existing = uses[shotId] {
            guard existing.shotId == shotId,
                  existing.curveId == curveId,
                  existing.startedAtMs == startedAtMs else {
                throw CurveUsageLedgerError.conflictingIdentity(shotId: shotId)
            }
            return false
        }
        var nextOrder = useOrder
        var nextUses = uses
        nextOrder.append(shotId)
        nextUses[shotId] = CurveUsage(shotId: shotId, curveId: curveId, startedAtMs: startedAtMs)
        try persist(order: nextOrder, uses: nextUses)
        useOrder = nextOrder
        uses = nextUses
        revision += 1
        return true
    }

    public func stats(curveId: String) -> CurveUsageStats {
        var count: Int64 = 0
        var latestAtMs: Int64?
        for id in useOrder {
            guard let use = uses[id], use.curveId == curveId else { continue }
            count += 1
            if let current = latestAtMs {
                latestAtMs = max(current, use.startedAtMs)
            } else {
                latestAtMs = use.startedAtMs
            }
        }
        return CurveUsageStats(count: count, lastUsedAtMs: latestAtMs)
    }

    public func latest() -> CurveUsage? {
        uses.values.max { lhs, rhs in
            if lhs.startedAtMs != rhs.startedAtMs {
                return lhs.startedAtMs < rhs.startedAtMs
            }
            return lhs.shotId.utf16.lexicographicallyPrecedes(rhs.shotId.utf16)
        }
    }

    public func allEntries() -> [CurveUsage] {
        useOrder.compactMap { uses[$0] }
    }

    @discardableResult
    public func attachFingerprint(shotId: String, fingerprint: String) throws -> Bool {
        guard Self.isValidFingerprint(fingerprint) else {
            throw CurveUsageLedgerError.invalidFingerprint(fingerprint)
        }
        guard let prior = uses[shotId] else {
            return false
        }
        guard Self.supportsFingerprint(curveId: prior.curveId) else {
            throw CurveUsageLedgerError.fingerprintUnsupportedCurve(prior.curveId)
        }
        if let existingFingerprint = prior.fingerprint {
            guard existingFingerprint == fingerprint else {
                throw CurveUsageLedgerError.conflictingFingerprint(shotId: shotId)
            }
            return false
        }
        var nextUses = uses
        nextUses[shotId] = CurveUsage(
            shotId: prior.shotId,
            curveId: prior.curveId,
            startedAtMs: prior.startedAtMs,
            fingerprint: fingerprint
        )
        try persist(order: useOrder, uses: nextUses)
        uses = nextUses
        revision += 1
        return true
    }

    private func persist(order: [String], uses: [String: CurveUsage]) throws {
        var lines: [String] = [Self.header]
        lines.reserveCapacity(order.count + 1)
        for id in order {
            guard let use = uses[id] else { continue }
            var row = "\(Self.encodeBase64URLNoPad(use.shotId))\t\(Self.encodeBase64URLNoPad(use.curveId))\t\(use.startedAtMs)"
            if let fp = use.fingerprint {
                row.append("\t\(fp)")
            }
            lines.append(row)
        }
        let encoded = Data(lines.joined(separator: "\n").utf8)
        guard DurableFileStore.writeAtomicDurable(data: encoded, to: fileURL) else {
            throw CurveUsageLedgerError.persistenceFailed("failed to write \(fileURL.lastPathComponent)")
        }
    }

    private static func decode(_ raw: String) throws -> (order: [String], uses: [String: CurveUsage]) {
        if raw.isEmpty {
            return ([], [:])
        }
        let rows = raw.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        guard rows.first == header else {
            throw CurveUsageLedgerError.corruptedLedger("Unsupported curve usage document header")
        }

        var order: [String] = []
        var result: [String: CurveUsage] = [:]
        for row in rows.dropFirst() {
            guard !row.isEmpty else {
                throw CurveUsageLedgerError.corruptedLedger("Incomplete curve usage row")
            }
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3 || fields.count == 4 else {
                throw CurveUsageLedgerError.corruptedLedger("Invalid curve usage field count")
            }
            guard let shotId = decodeBase64URLNoPad(fields[0]),
                  let curveId = decodeBase64URLNoPad(fields[1]),
                  let startedAtMs = Int64(fields[2]) else {
                throw CurveUsageLedgerError.corruptedLedger("Malformed curve usage row encoding")
            }
            let fingerprint = fields.count == 4 ? fields[3] : nil
            guard isValidIdentity(shotId: shotId, curveId: curveId, startedAtMs: startedAtMs) else {
                throw CurveUsageLedgerError.corruptedLedger("Invalid curve usage identity")
            }
            if let fingerprint {
                guard supportsFingerprint(curveId: curveId), isValidFingerprint(fingerprint) else {
                    throw CurveUsageLedgerError.corruptedLedger("Invalid curve usage fingerprint")
                }
            }
            guard result[shotId] == nil else {
                throw CurveUsageLedgerError.corruptedLedger("Duplicate curve usage identity: \(shotId)")
            }
            order.append(shotId)
            result[shotId] = CurveUsage(
                shotId: shotId,
                curveId: curveId,
                startedAtMs: startedAtMs,
                fingerprint: fingerprint
            )
        }
        return (order, result)
    }

    private static func isValidIdentity(shotId: String, curveId: String, startedAtMs: Int64) -> Bool {
        !shotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !curveId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && curveId != "manual"
            && startedAtMs >= 0
    }

    private static func supportsFingerprint(curveId: String) -> Bool {
        curveId.hasPrefix("draft-")
            || CurveSequenceDocument.isSequenceId(curveId)
            || AdvancedCurveProfile.isPresetId(curveId)
    }

    private static func isValidFingerprint(_ text: String) -> Bool {
        guard text.utf8.count == 64 else { return false }
        return text.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x61...0x66).contains(byte)
        }
    }

    private static func encodeBase64URLNoPad(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decodeBase64URLNoPad(_ text: String) -> String? {
        guard !text.isEmpty, text.count % 4 != 1 else { return nil }
        guard text.utf8.allSatisfy({ byte in
            (0x41...0x5A).contains(byte)
                || (0x61...0x7A).contains(byte)
                || (0x30...0x39).contains(byte)
                || byte == 0x2D
                || byte == 0x5F
        }) else {
            return nil
        }
        var standard = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder != 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: standard) else { return nil }
        let reencoded = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard reencoded == text else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
