import CryptoKit
import Foundation
import HoyiData
import HoyiProtocol
import HoyiSession

// MARK: - 1. OpenMcpClientStore (CredentialVault-Only, Zero Disk Copy)

public enum OpenMcpStoreError: Error, Equatable, Sendable {
    case vaultWriteFailed(String)
    case persistenceFailed(String)
    case invalidCard(String)
}

/// Manages the Open MCP `serverId` and authorized client records strictly inside the injected
/// `CredentialVault` (`.live` Keychain, `.mock` `InMemoryCredentialVault`) with ZERO disk copy.
/// Raw bearer tokens are never persisted — only lowercase SHA-256 hex digests and redacted previews.
public actor OpenMcpClientStore {
    public static let vaultKey = "open_mcp_clients_v1"

    public enum ClientOrigin: String, Codable, Equatable, Hashable, Sendable {
        case paired
        case manual
    }

    public struct ClientRecord: Equatable, Hashable, Sendable {
        public let clientId: String
        public let clientName: String
        public let clientAppId: String
        public let origin: ClientOrigin
        public let tokenSha256: String
        public let tokenPreview: String
        public let scopes: Set<OpenMcpScope>
        public let createdAtMs: Int64
        public let lastUsedAtMs: Int64

        public init(
            clientId: String,
            clientName: String,
            clientAppId: String = "",
            origin: ClientOrigin = .manual,
            tokenSha256: String,
            tokenPreview: String,
            scopes: Set<OpenMcpScope>,
            createdAtMs: Int64,
            lastUsedAtMs: Int64 = 0
        ) {
            self.clientId = clientId
            self.clientName = clientName
            self.clientAppId = clientAppId
            self.origin = origin
            self.tokenSha256 = tokenSha256
            self.tokenPreview = tokenPreview
            self.scopes = scopes
            self.createdAtMs = createdAtMs
            self.lastUsedAtMs = lastUsedAtMs
        }
    }

    private let vault: any CredentialVault
    private let clock: @Sendable () -> Int64
    private var cachedServerId: String = ""
    private var clientOrder: [String] = []
    private var clients: [String: ClientRecord] = [:]

    public init(
        vault: any CredentialVault,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        self.vault = vault
        self.clock = clock
        let loaded = Self.loadFromVaultSync(vault)
        self.cachedServerId = loaded.serverId
        self.clientOrder = loaded.order
        self.clients = loaded.clients
    }

    public func reloadFromVault() {
        let loaded = Self.loadFromVaultSync(vault)
        self.cachedServerId = loaded.serverId
        self.clientOrder = loaded.order
        self.clients = loaded.clients
    }

    public func serverId() -> String {
        if cachedServerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cachedServerId = LanDeviceIdentityStore.generateServerId(for: .openMcp)
            try? persistLocked()
        }
        return cachedServerId
    }

    public func listClients() -> [ClientRecord] {
        clientOrder.compactMap { clients[$0] }
    }

    public func findClient(clientId: String) -> ClientRecord? {
        clients[clientId]
    }

    /// Authenticates a raw Bearer token via full-table constant-time SHA-256 comparison.
    public func authenticate(rawToken: String) -> ClientRecord? {
        let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let digest = OpenMcpProtocol.sha256Hex(trimmed)
        var matched: ClientRecord?
        for id in clientOrder {
            if let record = clients[id],
               OpenMcpProtocol.constantTimeEquals(record.tokenSha256, digest) {
                matched = record
            }
        }
        return matched
    }

    @discardableResult
    public func registerClient(
        clientId: String,
        clientName: String,
        clientAppId: String = "",
        origin: ClientOrigin,
        rawToken: String,
        scopes: Set<OpenMcpScope>,
        createdAtMs: Int64? = nil
    ) throws -> ClientRecord {
        let trimmedId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanId = trimmedId.isEmpty ? "mcp-\(UUID().uuidString.prefix(8).lowercased())" : String(trimmedId.prefix(80))
        let trimmedName = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = String((trimmedName.isEmpty ? cleanId : trimmedName).prefix(64))
        let cleanAppId = String(clientAppId.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let effectiveScopes = scopes.union([.read])
        let record = ClientRecord(
            clientId: cleanId,
            clientName: cleanName,
            clientAppId: cleanAppId,
            origin: origin,
            tokenSha256: OpenMcpProtocol.sha256Hex(rawToken),
            tokenPreview: OpenMcpProtocol.redactTokenPreview(rawToken),
            scopes: effectiveScopes,
            createdAtMs: createdAtMs ?? clock(),
            lastUsedAtMs: 0
        )
        if clients[cleanId] == nil {
            clientOrder.append(cleanId)
        }
        clients[cleanId] = record
        try persistLocked()
        return record
    }

    public func createManualClient(
        clientName: String,
        scopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes
    ) throws -> (record: ClientRecord, rawToken: String) {
        let clientId = "manual-\(UUID().uuidString.prefix(8).lowercased())"
        let rawToken = OpenMcpProtocol.generateBearerToken()
        let record = try registerClient(
            clientId: clientId,
            clientName: clientName,
            clientAppId: "manual",
            origin: .manual,
            rawToken: rawToken,
            scopes: scopes
        )
        return (record, rawToken)
    }

    @discardableResult
    public func updateScopes(clientId: String, scopes: Set<OpenMcpScope>) throws -> ClientRecord? {
        guard let existing = clients[clientId] else { return nil }
        let updated = ClientRecord(
            clientId: existing.clientId,
            clientName: existing.clientName,
            clientAppId: existing.clientAppId,
            origin: existing.origin,
            tokenSha256: existing.tokenSha256,
            tokenPreview: existing.tokenPreview,
            scopes: scopes.union([.read]),
            createdAtMs: existing.createdAtMs,
            lastUsedAtMs: existing.lastUsedAtMs
        )
        clients[clientId] = updated
        try persistLocked()
        return updated
    }

    public func recordActivity(clientId: String, atMs: Int64? = nil) {
        guard let existing = clients[clientId] else { return }
        let now = atMs ?? clock()
        let updated = ClientRecord(
            clientId: existing.clientId,
            clientName: existing.clientName,
            clientAppId: existing.clientAppId,
            origin: existing.origin,
            tokenSha256: existing.tokenSha256,
            tokenPreview: existing.tokenPreview,
            scopes: existing.scopes,
            createdAtMs: existing.createdAtMs,
            lastUsedAtMs: now
        )
        clients[clientId] = updated
        if now - existing.lastUsedAtMs >= 15_000 {
            try? persistLocked()
        }
    }

    @discardableResult
    public func revokeClient(clientId: String) throws -> Bool {
        guard clients.removeValue(forKey: clientId) != nil else { return false }
        clientOrder.removeAll { $0 == clientId }
        try persistLocked()
        return true
    }

    // MARK: - Vault Codec

    private func persistLocked() throws {
        let clientItems: [OpenMcpJSONValue] = clientOrder.compactMap { id -> OpenMcpJSONValue? in
            guard let c = clients[id] else { return nil }
            return .object([
                "clientId": .string(c.clientId),
                "clientName": .string(c.clientName),
                "clientAppId": .string(c.clientAppId),
                "source": .string(c.origin.rawValue),
                "tokenHash": .string(c.tokenSha256),
                "tokenPreview": .string(c.tokenPreview),
                "scopes": .array(OpenMcpScope.sortedWires(c.scopes).map(OpenMcpJSONValue.string)),
                "createdAtMs": .int(c.createdAtMs),
                "lastUsedAtMs": .int(c.lastUsedAtMs),
            ])
        }
        let root: OpenMcpJSONValue = .object([
            "schema": .int(1),
            "serverId": .string(cachedServerId),
            "clients": .array(clientItems),
        ])
        do {
            let data = try root.encodeData()
            try vault.write(data, forKey: Self.vaultKey)
        } catch {
            throw OpenMcpStoreError.vaultWriteFailed(String(describing: error))
        }
    }

    private static func loadFromVaultSync(
        _ vault: any CredentialVault
    ) -> (serverId: String, order: [String], clients: [String: ClientRecord]) {
        guard let data = try? vault.read(key: Self.vaultKey),
              !data.isEmpty,
              let root = try? OpenMcpJSONValue.parse(data: data),
              case .object(let dict) = root else {
            return ("", [], [:])
        }
        let sid = dict["serverId"]?.stringValue ?? ""
        var order: [String] = []
        var map: [String: ClientRecord] = [:]
        if let arr = dict["clients"]?.arrayValue {
            for item in arr {
                guard let cid = item["clientId"]?.stringValue, !cid.isEmpty,
                      let hash = item["tokenHash"]?.stringValue, !hash.isEmpty else {
                    continue
                }
                let rawScopes = item["scopes"]?.arrayValue?.compactMap(\.stringValue) ?? []
                // Strictly parse saved scopes without ever implicitly granting non-read scopes.
                let scopes = OpenMcpScope.parseList(rawScopes)
                let origin = ClientOrigin(rawValue: item["source"]?.stringValue ?? "") ?? .manual
                let record = ClientRecord(
                    clientId: cid,
                    clientName: item["clientName"]?.stringValue ?? cid,
                    clientAppId: item["clientAppId"]?.stringValue ?? "",
                    origin: origin,
                    tokenSha256: hash.lowercased(),
                    tokenPreview: item["tokenPreview"]?.stringValue ?? "ohmcp_...",
                    scopes: scopes,
                    createdAtMs: item["createdAtMs"]?.int64Value ?? 0,
                    lastUsedAtMs: item["lastUsedAtMs"]?.int64Value ?? 0
                )
                if map[cid] == nil {
                    order.append(cid)
                }
                map[cid] = record
            }
        }
        return (sid, order, map)
    }
}

// MARK: - 2. OpenEventLog (<root>/network/open_mcp_events_v1.json, F_FULLFSYNC, 200 items)

public struct OpenMcpEvent: Equatable, Hashable, Sendable {
    public let seq: Int64
    public let type: String
    public let occurredAtMs: Int64
    public let shotId: String?
    public let proposalId: String?
    public let summary: OpenMcpJSONValue

    public init(
        seq: Int64,
        type: String,
        occurredAtMs: Int64,
        shotId: String? = nil,
        proposalId: String? = nil,
        summary: OpenMcpJSONValue = .object([:])
    ) {
        self.seq = seq
        self.type = type
        self.occurredAtMs = occurredAtMs
        self.shotId = shotId
        self.proposalId = proposalId
        if case .object = summary {
            self.summary = summary
        } else {
            self.summary = .object([:])
        }
    }

    public func toJSONValue() -> OpenMcpJSONValue {
        .object([
            "seq": .int(seq),
            "type": .string(type),
            "occurredAtMs": .int(occurredAtMs),
            "shotId": shotId.map(OpenMcpJSONValue.string) ?? .null,
            "proposalId": proposalId.map(OpenMcpJSONValue.string) ?? .null,
            "summary": summary,
        ])
    }

    public static func fromJSONValue(_ value: OpenMcpJSONValue) -> OpenMcpEvent? {
        guard let seq = value["seq"]?.int64Value,
              let type = value["type"]?.stringValue, !type.isEmpty,
              let occurredAtMs = value["occurredAtMs"]?.int64Value else {
            return nil
        }
        let shotId = value["shotId"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let proposalId = value["proposalId"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let summary = value["summary"] ?? .object([:])
        return OpenMcpEvent(
            seq: seq,
            type: type,
            occurredAtMs: occurredAtMs,
            shotId: shotId,
            proposalId: proposalId,
            summary: summary
        )
    }
}

/// Bounded monotonic event log persisted atomically via `DurableFileStore.writeAtomicDurable` (`F_FULLFSYNC`)
/// at `<root>/network/open_mcp_events_v1.json`. Backs SSE `Last-Event-ID` replay and `list_recent_events`.
public actor OpenEventLog {
    public static let fileName = "open_mcp_events_v1.json"

    public nonisolated let fileURL: URL?
    public nonisolated let maxSize: Int
    private let clock: @Sendable () -> Int64
    private var nextSeq: Int64 = 1
    private var events: [OpenMcpEvent] = []

    public init(
        sandbox: StorageSandbox,
        maxSize: Int = OpenMcpProtocol.maxEventLogSize,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        self.init(
            fileURL: sandbox.networkDirectory.appendingPathComponent(Self.fileName),
            maxSize: maxSize,
            clock: clock
        )
    }

    public init(
        fileURL: URL? = nil,
        maxSize: Int = OpenMcpProtocol.maxEventLogSize,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        self.fileURL = fileURL?.standardizedFileURL
        self.maxSize = max(1, maxSize)
        self.clock = clock
        let loaded = Self.loadFromDiskSync(at: self.fileURL, maxSize: self.maxSize)
        self.nextSeq = loaded.nextSeq
        self.events = loaded.events
    }

    public func reloadFromDisk() {
        let loaded = Self.loadFromDiskSync(at: fileURL, maxSize: maxSize)
        self.nextSeq = loaded.nextSeq
        self.events = loaded.events
    }

    @discardableResult
    public func append(
        type: String,
        shotId: String? = nil,
        proposalId: String? = nil,
        summary: OpenMcpJSONValue = .object([:]),
        occurredAtMs: Int64? = nil
    ) -> OpenMcpEvent {
        let ev = OpenMcpEvent(
            seq: nextSeq,
            type: type,
            occurredAtMs: occurredAtMs ?? clock(),
            shotId: shotId,
            proposalId: proposalId,
            summary: summary
        )
        nextSeq += 1
        events.append(ev)
        if events.count > maxSize {
            events.removeFirst(events.count - maxSize)
        }
        persistLocked()
        return ev
    }

    public func since(afterSeq: Int64, limit: Int = 50) -> [OpenMcpEvent] {
        let bounded = max(1, min(limit, maxSize))
        return Array(events.filter { $0.seq > afterSeq }.prefix(bounded))
    }

    public func latest(limit: Int = 20) -> [OpenMcpEvent] {
        let bounded = max(1, min(limit, maxSize))
        if events.count <= bounded {
            return events
        }
        return Array(events.suffix(bounded))
    }

    public func latestSeq() -> Int64 {
        max(0, nextSeq - 1)
    }

    private func persistLocked() {
        guard let fileURL else { return }
        let root: OpenMcpJSONValue = .object([
            "schema": .int(1),
            "nextSeq": .int(nextSeq),
            "events": .array(events.map { $0.toJSONValue() }),
        ])
        if let data = try? root.encodeData() {
            _ = DurableFileStore.writeAtomicDurable(data: data, to: fileURL)
        }
    }

    private static func loadFromDiskSync(
        at url: URL?,
        maxSize: Int
    ) -> (nextSeq: Int64, events: [OpenMcpEvent]) {
        guard let url,
              let data = try? DurableFileStore.readData(at: url),
              let root = try? OpenMcpJSONValue.parse(data: data),
              case .object(let dict) = root else {
            return (1, [])
        }
        let storedNext = dict["nextSeq"]?.int64Value ?? 1
        var loaded: [OpenMcpEvent] = []
        var maxSeen: Int64 = 0
        if let arr = dict["events"]?.arrayValue {
            for item in arr {
                guard let ev = OpenMcpEvent.fromJSONValue(item) else { continue }
                loaded.append(ev)
                if ev.seq > maxSeen { maxSeen = ev.seq }
            }
        }
        if loaded.count > maxSize {
            loaded.removeFirst(loaded.count - maxSize)
        }
        let next = max(storedNext, maxSeen + 1, 1)
        return (next, loaded)
    }
}

// MARK: - 3. OpenMcpCurveProposalCard & OpenMcpProposalInbox (<root>/network/open_mcp_proposals_v1.json)

/// SHA-256 fingerprinted JSON codec for persisting `DomainCustomCurveProposal` inside `OpenMcpProposalInbox`.
public enum OpenMcpCurveProposalCard {
    public static func encode(_ proposal: DomainCustomCurveProposal) throws -> String {
        let afterRaw = try proposal.after.encode()
        let beforeRaw = try proposal.before?.encode()
        let fingerprintInput = [
            proposal.operation.rawValue,
            String(proposal.expectedRevision),
            afterRaw,
            beforeRaw ?? "",
            proposal.factorySourceId ?? "",
            proposal.factorySourceFingerprint ?? "",
        ].joined(separator: "\n")
        let digest = OpenMcpProtocol.sha256Hex(fingerprintInput)
        let root: OpenMcpJSONValue = .object([
            "schema": .int(1),
            "operation": .string(proposal.operation.rawValue),
            "expectedRevision": .int(proposal.expectedRevision),
            "after": .string(afterRaw),
            "before": beforeRaw.map(OpenMcpJSONValue.string) ?? .null,
            "factorySourceId": proposal.factorySourceId.map(OpenMcpJSONValue.string) ?? .null,
            "factorySourceFingerprint": proposal.factorySourceFingerprint.map(OpenMcpJSONValue.string) ?? .null,
            "sourceAttachmentId": proposal.sourceAttachmentId.map(OpenMcpJSONValue.string) ?? .null,
            "fingerprint": .string(digest),
        ])
        return root.encodeString()
    }

    public static func decode(_ rawJSON: String) throws -> DomainCustomCurveProposal {
        guard let root = try? OpenMcpJSONValue.parse(string: rawJSON),
              root["schema"]?.int64Value == 1,
              let opStr = root["operation"]?.stringValue,
              let operation = DomainCustomCurveProposal.Operation(rawValue: opStr),
              let expectedRevision = root["expectedRevision"]?.int64Value,
              let afterRaw = root["after"]?.stringValue,
              let fingerprint = root["fingerprint"]?.stringValue else {
            throw OpenMcpStoreError.invalidCard("Malformed curve proposal card")
        }
        let beforeRaw = root["before"]?.stringValue
        let factorySourceId = root["factorySourceId"]?.stringValue
        let factorySourceFingerprint = root["factorySourceFingerprint"]?.stringValue
        let sourceAttachmentId = root["sourceAttachmentId"]?.stringValue

        let fingerprintInput = [
            operation.rawValue,
            String(expectedRevision),
            afterRaw,
            beforeRaw ?? "",
            factorySourceId ?? "",
            factorySourceFingerprint ?? "",
        ].joined(separator: "\n")
        let expectedDigest = OpenMcpProtocol.sha256Hex(fingerprintInput)
        guard OpenMcpProtocol.constantTimeEquals(fingerprint, expectedDigest) else {
            throw OpenMcpStoreError.invalidCard("Curve proposal card fingerprint mismatch")
        }

        let afterDoc: CustomCurveDocument
        let beforeDoc: CustomCurveDocument?
        do {
            afterDoc = try CustomCurveDocument.decode(afterRaw)
            beforeDoc = try beforeRaw.map { try CustomCurveDocument.decode($0) }
        } catch {
            throw OpenMcpStoreError.invalidCard("Invalid curve document inside card: \(error)")
        }

        return DomainCustomCurveProposal(
            operation: operation,
            before: beforeDoc,
            after: afterDoc,
            expectedRevision: expectedRevision,
            factorySourceId: factorySourceId,
            factorySourceFingerprint: factorySourceFingerprint,
            sourceAttachmentId: sourceAttachmentId
        )
    }
}

/// Bounded (20-item) atomic inbox for external Open MCP proposals awaiting explicit user confirmation
/// in native editors. Stored at `<root>/network/open_mcp_proposals_v1.json` (excluded from backups).
public actor OpenMcpProposalInbox {
    public static let fileName = "open_mcp_proposals_v1.json"

    public enum Domain: String, Codable, Equatable, Hashable, Sendable {
        case curve = "CURVE"
        case bean = "BEAN"
        case sequence = "SEQUENCE"
        case brewReview = "BREW_REVIEW"

        public var wireLowercase: String {
            switch self {
            case .curve: return "curve"
            case .bean: return "bean"
            case .sequence: return "sequence"
            case .brewReview: return "brew_review"
            }
        }
    }

    public enum Status: String, Codable, Equatable, Hashable, Sendable {
        case pending = "PENDING"
        case accepted = "ACCEPTED"
        case dismissed = "DISMISSED"
        case expired = "EXPIRED"

        public var wire: String { rawValue.lowercased() }
    }

    public struct Entry: Equatable, Hashable, Sendable {
        public let proposalId: String
        public let domain: Domain
        public let operation: String
        public let title: String
        public let summary: String
        public let clientId: String
        public let clientName: String
        public let cardJSON: String
        public let status: Status
        public let createdAtMs: Int64
        public let resolvedAtMs: Int64?

        public init(
            proposalId: String,
            domain: Domain,
            operation: String,
            title: String,
            summary: String,
            clientId: String,
            clientName: String,
            cardJSON: String,
            status: Status,
            createdAtMs: Int64,
            resolvedAtMs: Int64? = nil
        ) {
            self.proposalId = proposalId
            self.domain = domain
            self.operation = operation
            self.title = title
            self.summary = summary
            self.clientId = clientId
            self.clientName = clientName
            self.cardJSON = cardJSON
            self.status = status
            self.createdAtMs = createdAtMs
            self.resolvedAtMs = resolvedAtMs
        }

        public func decodeCurveProposal() throws -> DomainCustomCurveProposal? {
            guard domain == .curve else { return nil }
            return try OpenMcpCurveProposalCard.decode(cardJSON)
        }

        public func decodeBeanProposal() throws -> DomainBeanProposal? {
            guard domain == .bean else { return nil }
            return try DomainActionCard.decode(cardJSON).beanProposal()
        }

        public func decodeSequenceProposal(expectedRevision: Int64 = 0) throws -> DomainSequenceProposal? {
            guard domain == .sequence else { return nil }
            return try DomainActionCard.decode(cardJSON).sequenceProposal(expectedRevision: expectedRevision)
        }

        public func decodeReviewProposal() throws -> DomainBrewReviewProposal? {
            guard domain == .brewReview else { return nil }
            return try DomainActionCard.decode(cardJSON).reviewProposal()
        }
    }

    public nonisolated let fileURL: URL?
    public nonisolated let maxItems: Int
    private let clock: @Sendable () -> Int64
    private var entryOrder: [String] = []
    private var entries: [String: Entry] = [:]

    public init(
        sandbox: StorageSandbox,
        maxItems: Int = OpenMcpProtocol.maxProposalInboxSize,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        self.init(
            fileURL: sandbox.networkDirectory.appendingPathComponent(Self.fileName),
            maxItems: maxItems,
            clock: clock
        )
    }

    public init(
        fileURL: URL? = nil,
        maxItems: Int = OpenMcpProtocol.maxProposalInboxSize,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        self.fileURL = fileURL?.standardizedFileURL
        self.maxItems = max(1, maxItems)
        self.clock = clock
        let loaded = Self.loadFromDiskSync(at: self.fileURL, maxItems: self.maxItems)
        self.entryOrder = loaded.order
        self.entries = loaded.entries
    }

    public func reloadFromDisk() {
        let loaded = Self.loadFromDiskSync(at: fileURL, maxItems: maxItems)
        self.entryOrder = loaded.order
        self.entries = loaded.entries
    }

    @discardableResult
    public func enqueue(
        domain: Domain,
        operation: String,
        title: String,
        summary: String,
        clientId: String,
        clientName: String,
        cardJSON: String
    ) -> Entry {
        let id = "prop-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))"
        let entry = Entry(
            proposalId: id,
            domain: domain,
            operation: operation,
            title: String(title.prefix(120)),
            summary: String(summary.prefix(300)),
            clientId: clientId,
            clientName: String(clientName.prefix(64)),
            cardJSON: cardJSON,
            status: .pending,
            createdAtMs: clock(),
            resolvedAtMs: nil
        )
        entryOrder.append(id)
        entries[id] = entry
        trimLocked()
        persistLocked()
        return entry
    }

    public func find(proposalId: String) -> Entry? {
        entries[proposalId]
    }

    public func pendingEntries() -> [Entry] {
        entryOrder.compactMap { entries[$0] }
            .filter { $0.status == .pending }
            .sorted { $0.createdAtMs > $1.createdAtMs }
    }

    public func allEntries() -> [Entry] {
        entryOrder.compactMap { entries[$0] }
            .sorted { $0.createdAtMs > $1.createdAtMs }
    }

    @discardableResult
    public func markResolved(proposalId: String, status: Status) -> Entry? {
        guard status != .pending, let existing = entries[proposalId] else { return nil }
        guard existing.status == .pending else { return existing }
        let updated = Entry(
            proposalId: existing.proposalId,
            domain: existing.domain,
            operation: existing.operation,
            title: existing.title,
            summary: existing.summary,
            clientId: existing.clientId,
            clientName: existing.clientName,
            cardJSON: existing.cardJSON,
            status: status,
            createdAtMs: existing.createdAtMs,
            resolvedAtMs: clock()
        )
        entries[proposalId] = updated
        persistLocked()
        return updated
    }

    /// Revalidates every `.pending` proposal against live/restored domain stores (e.g. after backup restore)
    /// and marks any proposal whose revision, target, or baseline no longer matches as `.expired`.
    @discardableResult
    public func expireStaleProposals(
        customCurveStore: CustomCurveStore,
        curveSequenceStore: CurveSequenceStore,
        beanInventoryStore: BeanInventoryStore,
        beanMetadataStore: BeanMetadataStore,
        brewJournalStore: BrewJournalStore,
        resolveFactory: @Sendable (String) async -> FactoryCurve? = { _ in nil },
        resolveAdvancedPreset: @Sendable (String) async -> CustomCurveDocument? = { id in
            guard DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id),
                  let spec = AdvancedCurveCatalog.template(for: id) else {
                return nil
            }
            return try? AdvancedCurveCatalog.toDocument(spec)
        }
    ) async -> [Entry] {
        let pending = pendingEntries()
        guard !pending.isEmpty else { return [] }

        let batches = await beanInventoryStore.batches()
        let allBeanMeta = await beanMetadataStore.all()
        let allBatchMeta = await beanMetadataStore.allBatches()
        let curveRevision = await customCurveStore.revision
        let seqRevision = await curveSequenceStore.revision

        var newlyExpired: [Entry] = []

        for entry in pending {
            let valid: Bool
            switch entry.domain {
            case .curve:
                if let proposal = try? entry.decodeCurveProposal() {
                    if proposal.expectedRevision != curveRevision {
                        valid = false
                    } else if proposal.operation == .replace {
                        let current = await customCurveStore.find(id: proposal.after.id)
                        valid = (current == proposal.before)
                    } else {
                        let exists = await customCurveStore.find(id: proposal.after.id) != nil
                        if exists {
                            valid = false
                        } else if let sourceId = proposal.factorySourceId,
                                  let expectedFP = proposal.factorySourceFingerprint {
                            if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(sourceId) {
                                if let preset = await resolveAdvancedPreset(sourceId),
                                   preset.id == sourceId,
                                   preset.isBuiltInPreset,
                                   preset.isAdvancedMode,
                                   let base = try? CustomCurveDocument.fromAdvancedPreset(preset, id: proposal.after.id),
                                   let actualFP = try? CustomCurveFingerprint.of(base) {
                                    valid = (actualFP == expectedFP)
                                } else {
                                    valid = false
                                }
                            } else if let factory = await resolveFactory(sourceId),
                                      let base = try? CustomCurveDocument.fromFactory(factory, id: proposal.after.id),
                                      let actualFP = try? CustomCurveFingerprint.of(base) {
                                valid = (actualFP == expectedFP)
                            } else {
                                valid = false
                            }
                        } else {
                            valid = true
                        }
                    }
                } else {
                    valid = false
                }

            case .sequence:
                if let proposal = try? entry.decodeSequenceProposal(expectedRevision: seqRevision) {
                    if proposal.operation == "replace" {
                        let current = await curveSequenceStore.find(id: proposal.after.id)
                        valid = (current == proposal.before)
                    } else {
                        valid = (await curveSequenceStore.find(id: proposal.after.id) == nil)
                    }
                } else {
                    valid = false
                }

            case .bean:
                if let proposal = try? entry.decodeBeanProposal() {
                    if proposal.operation == "edit_bean_batch" {
                        if let batchId = proposal.batchId,
                           let baseline = proposal.editBaseline,
                           let batch = batches.first(where: { $0.batch.id == batchId })?.batch {
                            let live = DomainBeanEditSnapshot.from(
                                batch: batch,
                                beanMeta: allBeanMeta[batch.bean.id] ?? BeanMetadata(),
                                batchMeta: allBatchMeta[batch.id] ?? BatchMetadata()
                            )
                            valid = (live == baseline)
                        } else {
                            valid = false
                        }
                    } else if let beanId = proposal.beanId {
                        let exists = batches.contains(where: { $0.batch.bean.id == beanId })
                        if !exists {
                            valid = false
                        } else if proposal.flavorNotes != nil {
                            let liveFlavor = allBeanMeta[beanId]?.flavorNotes ?? ""
                            valid = (liveFlavor == (proposal.previousFlavor ?? ""))
                        } else {
                            valid = true
                        }
                    } else {
                        valid = true
                    }
                } else {
                    valid = false
                }

            case .brewReview:
                if let proposal = try? entry.decodeReviewProposal(),
                   let current = await brewJournalStore.find(id: proposal.shotId) {
                    valid = (current.notes == proposal.before)
                } else {
                    valid = false
                }
            }

            if !valid, let resolved = markResolved(proposalId: entry.proposalId, status: .expired) {
                newlyExpired.append(resolved)
            }
        }
        return newlyExpired
    }

    private func trimLocked() {
        while entryOrder.count > maxItems {
            if let resolvedIdx = entryOrder.firstIndex(where: { id in
                guard let entry = entries[id] else { return true }
                return entry.status != .pending
            }) {
                let victim = entryOrder.remove(at: resolvedIdx)
                entries.removeValue(forKey: victim)
            } else {
                let victim = entryOrder.removeFirst()
                entries.removeValue(forKey: victim)
            }
        }
    }

    private func persistLocked() {
        guard let fileURL else { return }
        let items: [OpenMcpJSONValue] = entryOrder.compactMap { id -> OpenMcpJSONValue? in
            guard let e = entries[id] else { return nil }
            return .object([
                "proposalId": .string(e.proposalId),
                "domain": .string(e.domain.rawValue),
                "operation": .string(e.operation),
                "title": .string(e.title),
                "summary": .string(e.summary),
                "clientId": .string(e.clientId),
                "clientName": .string(e.clientName),
                "cardJson": .string(e.cardJSON),
                "status": .string(e.status.rawValue),
                "createdAtMs": .int(e.createdAtMs),
                "resolvedAtMs": e.resolvedAtMs.map(OpenMcpJSONValue.int) ?? .null,
            ])
        }
        let root: OpenMcpJSONValue = .object([
            "schema": .int(1),
            "entries": .array(items),
        ])
        if let data = try? root.encodeData() {
            _ = DurableFileStore.writeAtomicDurable(data: data, to: fileURL)
        }
    }

    private static func loadFromDiskSync(
        at url: URL?,
        maxItems: Int
    ) -> (order: [String], entries: [String: Entry]) {
        guard let url,
              let data = try? DurableFileStore.readData(at: url),
              let root = try? OpenMcpJSONValue.parse(data: data),
              let arr = root["entries"]?.arrayValue else {
            return ([], [:])
        }
        var order: [String] = []
        var map: [String: Entry] = [:]
        for o in arr {
            guard let id = o["proposalId"]?.stringValue, !id.isEmpty,
                  let domainStr = o["domain"]?.stringValue, let domain = Domain(rawValue: domainStr) else {
                continue
            }
            let status = Status(rawValue: o["status"]?.stringValue ?? "") ?? .pending
            let entry = Entry(
                proposalId: id,
                domain: domain,
                operation: o["operation"]?.stringValue ?? "",
                title: o["title"]?.stringValue ?? "",
                summary: o["summary"]?.stringValue ?? "",
                clientId: o["clientId"]?.stringValue ?? "",
                clientName: o["clientName"]?.stringValue ?? "",
                cardJSON: o["cardJson"]?.stringValue ?? "",
                status: status,
                createdAtMs: o["createdAtMs"]?.int64Value ?? 0,
                resolvedAtMs: o["resolvedAtMs"]?.int64Value
            )
            if map[id] == nil {
                order.append(id)
            }
            map[id] = entry
        }
        while order.count > maxItems {
            if let resolvedIdx = order.firstIndex(where: { map[$0]?.status != .pending }) {
                let victim = order.remove(at: resolvedIdx)
                map.removeValue(forKey: victim)
            } else {
                let victim = order.removeFirst()
                map.removeValue(forKey: victim)
            }
        }
        return (order, map)
    }
}

// MARK: - 4. OpenMcpAuditLog (<root>/network/open_mcp_audit_v1.json, F_FULLFSYNC, 200 items, zero raw token)

public actor OpenMcpAuditLog {
    public static let fileName = "open_mcp_audit_v1.json"
    private static let tokenRedactionRegex = try! NSRegularExpression(pattern: #"ohmcp_[0-9a-fA-F]{12,}"#)

    public struct Entry: Codable, Equatable, Hashable, Sendable {
        public let timestampMs: Int64
        public let clientId: String
        public let clientName: String
        public let scope: String
        public let toolName: String
        public let targetId: String
        public let summary: String
        public let outcome: String

        public init(
            timestampMs: Int64,
            clientId: String,
            clientName: String,
            scope: String,
            toolName: String,
            targetId: String,
            summary: String,
            outcome: String
        ) {
            self.timestampMs = timestampMs
            self.clientId = clientId
            self.clientName = clientName
            self.scope = scope
            self.toolName = toolName
            self.targetId = targetId
            self.summary = summary
            self.outcome = outcome
        }
    }

    public nonisolated let fileURL: URL?
    public nonisolated let maxEntries: Int
    private let clock: @Sendable () -> Int64
    private var entries: [Entry] = []

    public init(
        sandbox: StorageSandbox,
        maxEntries: Int = OpenMcpProtocol.maxAuditLogSize,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        self.init(
            fileURL: sandbox.networkDirectory.appendingPathComponent(Self.fileName),
            maxEntries: maxEntries,
            clock: clock
        )
    }

    public init(
        fileURL: URL? = nil,
        maxEntries: Int = OpenMcpProtocol.maxAuditLogSize,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        self.fileURL = fileURL?.standardizedFileURL
        self.maxEntries = max(1, maxEntries)
        self.clock = clock
        self.entries = Self.loadFromDiskSync(at: self.fileURL, maxEntries: self.maxEntries)
    }

    public func reloadFromDisk() {
        self.entries = Self.loadFromDiskSync(at: fileURL, maxEntries: maxEntries)
    }

    @discardableResult
    public func record(
        clientId: String,
        clientName: String,
        scope: OpenMcpScope,
        toolName: String,
        targetId: String,
        summary: String,
        outcome: String
    ) -> Entry {
        let entry = Entry(
            timestampMs: clock(),
            clientId: Self.sanitizeSecretTokens(String(clientId.prefix(80))),
            clientName: Self.sanitizeSecretTokens(String(clientName.prefix(64))),
            scope: scope.wire,
            toolName: String(toolName.prefix(64)),
            targetId: Self.sanitizeSecretTokens(String(targetId.prefix(80))),
            summary: Self.sanitizeSecretTokens(String(summary.prefix(200))),
            outcome: String(outcome.prefix(40))
        )
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        persistLocked()
        return entry
    }

    public func recent(limit: Int = 50) -> [Entry] {
        let bounded = max(1, min(limit, maxEntries))
        return Array(entries.reversed().prefix(bounded))
    }

    private static func sanitizeSecretTokens(_ text: String) -> String {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return tokenRedactionRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: nsRange,
            withTemplate: "ohmcp_[REDACTED]"
        )
    }

    private func persistLocked() {
        guard let fileURL else { return }
        let items: [OpenMcpJSONValue] = entries.map { e in
            .object([
                "timestampMs": .int(e.timestampMs),
                "clientId": .string(e.clientId),
                "clientName": .string(e.clientName),
                "scope": .string(e.scope),
                "toolName": .string(e.toolName),
                "targetId": .string(e.targetId),
                "summary": .string(e.summary),
                "outcome": .string(e.outcome),
            ])
        }
        let root: OpenMcpJSONValue = .object([
            "schema": .int(1),
            "entries": .array(items),
        ])
        if let data = try? root.encodeData() {
            _ = DurableFileStore.writeAtomicDurable(data: data, to: fileURL)
        }
    }

    private static func loadFromDiskSync(at url: URL?, maxEntries: Int) -> [Entry] {
        guard let url,
              let data = try? DurableFileStore.readData(at: url),
              let root = try? OpenMcpJSONValue.parse(data: data),
              let arr = root["entries"]?.arrayValue else {
            return []
        }
        var loaded: [Entry] = arr.map { o in
            Entry(
                timestampMs: o["timestampMs"]?.int64Value ?? 0,
                clientId: sanitizeSecretTokens(o["clientId"]?.stringValue ?? ""),
                clientName: sanitizeSecretTokens(o["clientName"]?.stringValue ?? ""),
                scope: o["scope"]?.stringValue ?? "",
                toolName: o["toolName"]?.stringValue ?? "",
                targetId: sanitizeSecretTokens(o["targetId"]?.stringValue ?? ""),
                summary: sanitizeSecretTokens(o["summary"]?.stringValue ?? ""),
                outcome: o["outcome"]?.stringValue ?? ""
            )
        }
        if loaded.count > maxEntries {
            loaded.removeFirst(loaded.count - maxEntries)
        }
        return loaded
    }
}
