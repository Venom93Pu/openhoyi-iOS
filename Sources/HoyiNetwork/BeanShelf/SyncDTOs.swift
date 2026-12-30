import Foundation

/// Centralized JSON codec for BeanShelf wire DTOs (sorted keys, unescaped slashes, explicit `null` vs omitted fidelity).
public enum SyncDTOCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        return try decoder.decode(type, from: data)
    }
}

// MARK: - Resilient Decoding & Explicit-Null Encoding Helpers

private extension KeyedEncodingContainer {
    mutating func encodeExplicitNullable<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }

    mutating func encodeIfNonEmpty(_ value: String?, forKey key: Key) throws {
        if let value, !value.isEmpty {
            try encode(value, forKey: key)
        }
    }
}

private extension KeyedDecodingContainer {
    func decodeStringOrEmpty(forKey key: Key) -> String {
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            return s
        }
        if let i = try? decodeIfPresent(Int64.self, forKey: key) {
            return String(i)
        }
        if let b = try? decodeIfPresent(Bool.self, forKey: key) {
            return b ? "true" : "false"
        }
        return ""
    }

    func decodeOptionalString(forKey key: Key) -> String? {
        guard contains(key) else { return nil }
        if (try? decodeNil(forKey: key)) == true { return nil }
        if let s = try? decode(String.self, forKey: key) { return s }
        if let i = try? decode(Int64.self, forKey: key) { return String(i) }
        return nil
    }

    func decodeOptionalInt64(forKey key: Key) -> Int64? {
        guard contains(key) else { return nil }
        if (try? decodeNil(forKey: key)) == true { return nil }
        if let v = try? decode(Int64.self, forKey: key) { return v }
        if let d = try? decode(Double.self, forKey: key), d.isFinite { return Int64(d) }
        if let s = try? decode(String.self, forKey: key), let v = Int64(s.trimmingCharacters(in: .whitespaces)) {
            return v
        }
        return nil
    }

    func decodeInt64OrZero(forKey key: Key) -> Int64 {
        decodeOptionalInt64(forKey: key) ?? 0
    }

    func decodeOptionalInt(forKey key: Key) -> Int? {
        decodeOptionalInt64(forKey: key).flatMap { Int(exactly: $0) }
    }

    func decodeIntOrZero(forKey key: Key) -> Int {
        decodeOptionalInt(forKey: key) ?? 0
    }

    func decodeBool(forKey key: Key, default defaultValue: Bool) -> Bool {
        if let b = try? decodeIfPresent(Bool.self, forKey: key) {
            return b
        }
        return defaultValue
    }

    func decodeNonEmptyStrings(forKey key: Key) -> [String] {
        guard let arr = try? decodeIfPresent([String?].self, forKey: key) else { return [] }
        return arr.compactMap { item in
            guard let item, !item.isEmpty else { return nil }
            return item
        }
    }

    func decodeTimestampMap(forKey key: Key) -> [String: Int64] {
        guard let raw = try? decodeIfPresent([String: Int64?].self, forKey: key) else { return [:] }
        var out: [String: Int64] = [:]
        out.reserveCapacity(raw.count)
        for (k, v) in raw {
            if let v, v >= 0 {
                out[k] = v
            }
        }
        return out
    }
}

// MARK: - Error Envelope

public struct SyncErrorResponse: Equatable, Codable, Sendable {
    public var errorCode: String
    public var message: String
    public var serverTimeMs: Int64
    public var retryAfterSeconds: Int

    public init(
        errorCode: String,
        message: String = "",
        serverTimeMs: Int64 = 0,
        retryAfterSeconds: Int = 0
    ) {
        self.errorCode = errorCode
        self.message = message
        self.serverTimeMs = serverTimeMs
        self.retryAfterSeconds = retryAfterSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case errorCode, message, serverTimeMs, retryAfterSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.errorCode = c.decodeStringOrEmpty(forKey: .errorCode)
        self.message = c.decodeStringOrEmpty(forKey: .message)
        self.serverTimeMs = c.decodeInt64OrZero(forKey: .serverTimeMs)
        self.retryAfterSeconds = c.decodeIntOrZero(forKey: .retryAfterSeconds)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(errorCode, forKey: .errorCode)
        try c.encode(message, forKey: .message)
        try c.encode(serverTimeMs, forKey: .serverTimeMs)
        if retryAfterSeconds > 0 {
            try c.encode(retryAfterSeconds, forKey: .retryAfterSeconds)
        }
    }
}

// MARK: - 1. GET /v1/hello

public struct HelloResponse: Equatable, Codable, Sendable {
    public var protocolVersion: Int
    public var minCompatibleVersion: Int
    public var serverId: String
    public var serverAppId: String
    public var serverBuildType: String
    public var serverVersionName: String
    public var deviceName: String
    public var serverTimeMs: Int64
    public var capabilities: [String]
    public var requiresPairing: Bool
    public var pairedWithClient: Bool

    public init(
        protocolVersion: Int = SyncProtocol.protocolVersion,
        minCompatibleVersion: Int = SyncProtocol.minCompatibleVersion,
        serverId: String = "",
        serverAppId: String = "",
        serverBuildType: String = "",
        serverVersionName: String = "",
        deviceName: String = "",
        serverTimeMs: Int64 = 0,
        capabilities: [String] = SyncProtocol.defaultCapabilities,
        requiresPairing: Bool = true,
        pairedWithClient: Bool = false
    ) {
        self.protocolVersion = protocolVersion
        self.minCompatibleVersion = minCompatibleVersion
        self.serverId = serverId
        self.serverAppId = serverAppId
        self.serverBuildType = serverBuildType
        self.serverVersionName = serverVersionName
        self.deviceName = deviceName
        self.serverTimeMs = serverTimeMs
        self.capabilities = capabilities
        self.requiresPairing = requiresPairing
        self.pairedWithClient = pairedWithClient
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion, minCompatibleVersion, serverId, serverAppId, serverBuildType
        case serverVersionName, deviceName, serverTimeMs, capabilities, requiresPairing, pairedWithClient
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.protocolVersion = c.decodeIntOrZero(forKey: .protocolVersion)
        self.minCompatibleVersion = c.decodeIntOrZero(forKey: .minCompatibleVersion)
        self.serverId = c.decodeStringOrEmpty(forKey: .serverId)
        self.serverAppId = c.decodeStringOrEmpty(forKey: .serverAppId)
        self.serverBuildType = c.decodeStringOrEmpty(forKey: .serverBuildType)
        self.serverVersionName = c.decodeStringOrEmpty(forKey: .serverVersionName)
        self.deviceName = c.decodeStringOrEmpty(forKey: .deviceName)
        self.serverTimeMs = c.decodeInt64OrZero(forKey: .serverTimeMs)
        self.capabilities = c.decodeNonEmptyStrings(forKey: .capabilities)
        self.requiresPairing = c.decodeBool(forKey: .requiresPairing, default: true)
        self.pairedWithClient = c.decodeBool(forKey: .pairedWithClient, default: false)
    }
}

// MARK: - 2 & 3. /v1/pair/request & /v1/pair/poll

public struct PairRequest: Equatable, Codable, Sendable {
    public var clientId: String
    public var clientAppId: String
    public var clientVersionName: String
    public var clientDeviceName: String
    public var pin: String?

    public init(
        clientId: String = "",
        clientAppId: String = "",
        clientVersionName: String = "",
        clientDeviceName: String = "",
        pin: String? = nil
    ) {
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientVersionName = clientVersionName
        self.clientDeviceName = clientDeviceName
        self.pin = pin
    }

    private enum CodingKeys: String, CodingKey {
        case clientId, clientAppId, clientVersionName, clientDeviceName, pin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.clientId = c.decodeStringOrEmpty(forKey: .clientId)
        self.clientAppId = c.decodeStringOrEmpty(forKey: .clientAppId)
        self.clientVersionName = c.decodeStringOrEmpty(forKey: .clientVersionName)
        self.clientDeviceName = c.decodeStringOrEmpty(forKey: .clientDeviceName)
        self.pin = c.decodeOptionalString(forKey: .pin)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clientId, forKey: .clientId)
        try c.encode(clientAppId, forKey: .clientAppId)
        try c.encode(clientVersionName, forKey: .clientVersionName)
        try c.encode(clientDeviceName, forKey: .clientDeviceName)
        try c.encodeIfNonEmpty(pin, forKey: .pin)
    }
}

public struct PairPollRequest: Equatable, Codable, Sendable {
    public var clientId: String
    public var pairSessionId: String

    public init(clientId: String = "", pairSessionId: String = "") {
        self.clientId = clientId
        self.pairSessionId = pairSessionId
    }

    private enum CodingKeys: String, CodingKey {
        case clientId, pairSessionId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.clientId = c.decodeStringOrEmpty(forKey: .clientId)
        self.pairSessionId = c.decodeStringOrEmpty(forKey: .pairSessionId)
    }
}

public struct PairResponse: Equatable, Codable, Sendable {
    public var pairSessionId: String
    public var status: String
    public var expiresInSeconds: Int
    public var authToken: String?
    public var message: String?
    public var retryAfterSeconds: Int

    public init(
        pairSessionId: String = "",
        status: String = "",
        expiresInSeconds: Int = 0,
        authToken: String? = nil,
        message: String? = nil,
        retryAfterSeconds: Int = 0
    ) {
        self.pairSessionId = pairSessionId
        self.status = status
        self.expiresInSeconds = expiresInSeconds
        self.authToken = authToken
        self.message = message
        self.retryAfterSeconds = retryAfterSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case pairSessionId, status, expiresInSeconds, authToken, message, retryAfterSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pairSessionId = c.decodeStringOrEmpty(forKey: .pairSessionId)
        self.status = c.decodeStringOrEmpty(forKey: .status)
        self.expiresInSeconds = c.decodeIntOrZero(forKey: .expiresInSeconds)
        self.authToken = c.decodeOptionalString(forKey: .authToken)
        self.message = c.decodeOptionalString(forKey: .message)
        self.retryAfterSeconds = c.decodeIntOrZero(forKey: .retryAfterSeconds)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pairSessionId, forKey: .pairSessionId)
        try c.encode(status, forKey: .status)
        try c.encode(expiresInSeconds, forKey: .expiresInSeconds)
        try c.encodeExplicitNullable(authToken, forKey: .authToken)
        try c.encodeIfNonEmpty(message, forKey: .message)
        if retryAfterSeconds > 0 {
            try c.encode(retryAfterSeconds, forKey: .retryAfterSeconds)
        }
    }
}

// MARK: - 4. POST /v1/sync/session/begin

public struct SessionBeginRequest: Equatable, Codable, Sendable {
    public var peerId: String
    public var clientAppId: String
    public var clientVersionName: String
    public var clientDeviceName: String
    public var lastServerEventSeq: Int64
    public var lastServerBrewSeq: Int64
    public var lastSyncMs: Int64

    public init(
        peerId: String = "",
        clientAppId: String = "",
        clientVersionName: String = "",
        clientDeviceName: String = "",
        lastServerEventSeq: Int64 = 0,
        lastServerBrewSeq: Int64 = 0,
        lastSyncMs: Int64 = 0
    ) {
        self.peerId = peerId
        self.clientAppId = clientAppId
        self.clientVersionName = clientVersionName
        self.clientDeviceName = clientDeviceName
        self.lastServerEventSeq = lastServerEventSeq
        self.lastServerBrewSeq = lastServerBrewSeq
        self.lastSyncMs = lastSyncMs
    }

    private enum CodingKeys: String, CodingKey {
        case peerId, clientAppId, clientVersionName, clientDeviceName
        case lastServerEventSeq, lastServerBrewSeq, lastSyncMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.peerId = c.decodeStringOrEmpty(forKey: .peerId)
        self.clientAppId = c.decodeStringOrEmpty(forKey: .clientAppId)
        self.clientVersionName = c.decodeStringOrEmpty(forKey: .clientVersionName)
        self.clientDeviceName = c.decodeStringOrEmpty(forKey: .clientDeviceName)
        self.lastServerEventSeq = c.decodeInt64OrZero(forKey: .lastServerEventSeq)
        self.lastServerBrewSeq = c.decodeInt64OrZero(forKey: .lastServerBrewSeq)
        self.lastSyncMs = c.decodeInt64OrZero(forKey: .lastSyncMs)
    }
}

public struct ServerBeanSummary: Equatable, Codable, Sendable {
    public var linkId: String
    public var localBeanId: String
    public var localBatchId: String
    public var name: String
    public var roastDateIso: String
    public var initialMg: Int64
    public var balanceMg: Int64
    public var archived: Bool
    public var storageStatus: String

    public init(
        linkId: String = "",
        localBeanId: String = "",
        localBatchId: String = "",
        name: String = "",
        roastDateIso: String = "",
        initialMg: Int64 = 0,
        balanceMg: Int64 = 0,
        archived: Bool = false,
        storageStatus: String = SyncProtocol.statusStock
    ) {
        self.linkId = linkId
        self.localBeanId = localBeanId
        self.localBatchId = localBatchId
        self.name = name
        self.roastDateIso = roastDateIso
        self.initialMg = initialMg
        self.balanceMg = balanceMg
        self.archived = archived
        self.storageStatus = storageStatus
    }

    private enum CodingKeys: String, CodingKey {
        case linkId, localBeanId, localBatchId, name, roastDateIso
        case initialMg, balanceMg, archived, storageStatus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.linkId = c.decodeStringOrEmpty(forKey: .linkId)
        self.localBeanId = c.decodeStringOrEmpty(forKey: .localBeanId)
        self.localBatchId = c.decodeStringOrEmpty(forKey: .localBatchId)
        self.name = c.decodeStringOrEmpty(forKey: .name)
        self.roastDateIso = c.decodeStringOrEmpty(forKey: .roastDateIso)
        self.initialMg = c.decodeInt64OrZero(forKey: .initialMg)
        self.balanceMg = c.decodeInt64OrZero(forKey: .balanceMg)
        self.archived = c.decodeBool(forKey: .archived, default: false)
        self.storageStatus = c.decodeStringOrEmpty(forKey: .storageStatus)
    }
}

public struct SessionBeginResponse: Equatable, Codable, Sendable {
    public var sessionId: String
    public var serverTimeMs: Int64
    public var isInitialLink: Bool
    public var serverEventSeq: Int64
    public var serverBrewSeq: Int64
    public var linkedCount: Int
    public var activeUnlinkedBeans: [ServerBeanSummary]

    public init(
        sessionId: String = "",
        serverTimeMs: Int64 = 0,
        isInitialLink: Bool = false,
        serverEventSeq: Int64 = 0,
        serverBrewSeq: Int64 = 0,
        linkedCount: Int = 0,
        activeUnlinkedBeans: [ServerBeanSummary] = []
    ) {
        self.sessionId = sessionId
        self.serverTimeMs = serverTimeMs
        self.isInitialLink = isInitialLink
        self.serverEventSeq = serverEventSeq
        self.serverBrewSeq = serverBrewSeq
        self.linkedCount = linkedCount
        self.activeUnlinkedBeans = activeUnlinkedBeans
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, serverTimeMs, isInitialLink, serverEventSeq, serverBrewSeq
        case linkedCount, activeUnlinkedBeans
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = c.decodeStringOrEmpty(forKey: .sessionId)
        self.serverTimeMs = c.decodeInt64OrZero(forKey: .serverTimeMs)
        self.isInitialLink = c.decodeBool(forKey: .isInitialLink, default: false)
        self.serverEventSeq = c.decodeInt64OrZero(forKey: .serverEventSeq)
        self.serverBrewSeq = c.decodeInt64OrZero(forKey: .serverBrewSeq)
        self.linkedCount = c.decodeIntOrZero(forKey: .linkedCount)
        self.activeUnlinkedBeans = (try? c.decodeIfPresent([ServerBeanSummary].self, forKey: .activeUnlinkedBeans)) ?? []
    }
}

// MARK: - 5. POST /v1/sync/reconcile-links

public struct UnlinkedCellarBean: Equatable, Codable, Sendable {
    public var externalBeanId: String
    public var name: String
    public var roastDateIso: String
    public var initialMg: Int64
    public var balanceMg: Int64
    public var status: String

    public init(
        externalBeanId: String = "",
        name: String = "",
        roastDateIso: String = "",
        initialMg: Int64 = 0,
        balanceMg: Int64 = 0,
        status: String = SyncProtocol.statusStock
    ) {
        self.externalBeanId = externalBeanId
        self.name = name
        self.roastDateIso = roastDateIso
        self.initialMg = initialMg
        self.balanceMg = balanceMg
        self.status = status
    }

    private enum CodingKeys: String, CodingKey {
        case externalBeanId, name, roastDateIso, initialMg, balanceMg, status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.externalBeanId = c.decodeStringOrEmpty(forKey: .externalBeanId)
        self.name = c.decodeStringOrEmpty(forKey: .name)
        self.roastDateIso = c.decodeStringOrEmpty(forKey: .roastDateIso)
        self.initialMg = c.decodeInt64OrZero(forKey: .initialMg)
        self.balanceMg = c.decodeInt64OrZero(forKey: .balanceMg)
        let st = c.decodeStringOrEmpty(forKey: .status)
        self.status = st.isEmpty ? SyncProtocol.statusStock : st
    }
}

public struct ReconcileLinksRequest: Equatable, Codable, Sendable {
    public var peerId: String
    public var sessionId: String
    public var unlinkedCellarBeans: [UnlinkedCellarBean]

    public init(
        peerId: String = "",
        sessionId: String = "",
        unlinkedCellarBeans: [UnlinkedCellarBean] = []
    ) {
        self.peerId = peerId
        self.sessionId = sessionId
        self.unlinkedCellarBeans = unlinkedCellarBeans
    }

    private enum CodingKeys: String, CodingKey {
        case peerId, sessionId, unlinkedCellarBeans
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.peerId = c.decodeStringOrEmpty(forKey: .peerId)
        self.sessionId = c.decodeStringOrEmpty(forKey: .sessionId)
        self.unlinkedCellarBeans = (try? c.decodeIfPresent([UnlinkedCellarBean].self, forKey: .unlinkedCellarBeans)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(peerId, forKey: .peerId)
        try c.encodeIfNonEmpty(sessionId, forKey: .sessionId)
        try c.encode(unlinkedCellarBeans, forKey: .unlinkedCellarBeans)
    }
}

public struct MatchedLink: Equatable, Codable, Sendable {
    public var linkId: String
    public var externalBeanId: String
    public var localBeanId: String
    public var localBatchId: String
    public var reconcileEventId: String?
    public var reconcileDeltaMg: Int64
    public var alignedBalanceMg: Int64

    public init(
        linkId: String = "",
        externalBeanId: String = "",
        localBeanId: String = "",
        localBatchId: String = "",
        reconcileEventId: String? = nil,
        reconcileDeltaMg: Int64 = 0,
        alignedBalanceMg: Int64 = 0
    ) {
        self.linkId = linkId
        self.externalBeanId = externalBeanId
        self.localBeanId = localBeanId
        self.localBatchId = localBatchId
        self.reconcileEventId = reconcileEventId
        self.reconcileDeltaMg = reconcileDeltaMg
        self.alignedBalanceMg = alignedBalanceMg
    }

    private enum CodingKeys: String, CodingKey {
        case linkId, externalBeanId, localBeanId, localBatchId
        case reconcileEventId, reconcileDeltaMg, alignedBalanceMg
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.linkId = c.decodeStringOrEmpty(forKey: .linkId)
        self.externalBeanId = c.decodeStringOrEmpty(forKey: .externalBeanId)
        self.localBeanId = c.decodeStringOrEmpty(forKey: .localBeanId)
        self.localBatchId = c.decodeStringOrEmpty(forKey: .localBatchId)
        self.reconcileEventId = c.decodeOptionalString(forKey: .reconcileEventId)
        self.reconcileDeltaMg = c.decodeInt64OrZero(forKey: .reconcileDeltaMg)
        self.alignedBalanceMg = c.decodeInt64OrZero(forKey: .alignedBalanceMg)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(linkId, forKey: .linkId)
        try c.encode(externalBeanId, forKey: .externalBeanId)
        try c.encode(localBeanId, forKey: .localBeanId)
        try c.encode(localBatchId, forKey: .localBatchId)
        try c.encodeExplicitNullable(reconcileEventId, forKey: .reconcileEventId)
        try c.encode(reconcileDeltaMg, forKey: .reconcileDeltaMg)
        try c.encode(alignedBalanceMg, forKey: .alignedBalanceMg)
    }
}

public struct ReconcileLinksResponse: Equatable, Codable, Sendable {
    public var matchedLinks: [MatchedLink]
    public var unmatchedCellarBeanIds: [String]

    public init(matchedLinks: [MatchedLink] = [], unmatchedCellarBeanIds: [String] = []) {
        self.matchedLinks = matchedLinks
        self.unmatchedCellarBeanIds = unmatchedCellarBeanIds
    }

    private enum CodingKeys: String, CodingKey {
        case matchedLinks, unmatchedCellarBeanIds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.matchedLinks = (try? c.decodeIfPresent([MatchedLink].self, forKey: .matchedLinks)) ?? []
        self.unmatchedCellarBeanIds = c.decodeNonEmptyStrings(forKey: .unmatchedCellarBeanIds)
    }
}

// MARK: - 6. POST /v1/sync/beans

public struct BeanSnapshotDto: Equatable, Codable, Sendable {
    public var linkId: String
    public var externalBeanId: String
    public var localBeanId: String
    public var localBatchId: String
    public var name: String
    public var roaster: String
    public var country: String
    public var region: String
    public var farm: String
    public var process: String
    public var variety: String
    public var altitude: String
    public var lotCode: String
    public var roastLevel: String
    public var agtron: Int?
    public var roastDateIso: String
    public var roastDateCleared: Bool
    public var purchasedDateIso: String
    public var openedOnIso: String
    public var restDays: Int?
    public var peakDays: Int?
    public var initialMg: Int64
    public var balanceMg: Int64
    public var defaultDoseMg: Int64?
    public var priceCents: Int64?
    public var currency: String
    public var storageStatus: String
    public var archived: Bool
    public var brewStyle: String
    public var rating: Int?
    public var pinned: Bool
    public var flavorNotes: [String]
    public var brewNotes: String
    public var remark: String
    public var defaultCurveName: String
    public var lastGrind: String
    public var fieldUpdatedAtMs: [String: Int64]

    public init(
        linkId: String = "",
        externalBeanId: String = "",
        localBeanId: String = "",
        localBatchId: String = "",
        name: String = "",
        roaster: String = "",
        country: String = "",
        region: String = "",
        farm: String = "",
        process: String = "",
        variety: String = "",
        altitude: String = "",
        lotCode: String = "",
        roastLevel: String = "",
        agtron: Int? = nil,
        roastDateIso: String = "",
        roastDateCleared: Bool = false,
        purchasedDateIso: String = "",
        openedOnIso: String = "",
        restDays: Int? = nil,
        peakDays: Int? = nil,
        initialMg: Int64 = 0,
        balanceMg: Int64 = 0,
        defaultDoseMg: Int64? = nil,
        priceCents: Int64? = nil,
        currency: String = "CNY",
        storageStatus: String = SyncProtocol.statusStock,
        archived: Bool = false,
        brewStyle: String = "",
        rating: Int? = nil,
        pinned: Bool = false,
        flavorNotes: [String] = [],
        brewNotes: String = "",
        remark: String = "",
        defaultCurveName: String = "",
        lastGrind: String = "",
        fieldUpdatedAtMs: [String: Int64] = [:]
    ) {
        self.linkId = linkId
        self.externalBeanId = externalBeanId
        self.localBeanId = localBeanId
        self.localBatchId = localBatchId
        self.name = name
        self.roaster = roaster
        self.country = country
        self.region = region
        self.farm = farm
        self.process = process
        self.variety = variety
        self.altitude = altitude
        self.lotCode = lotCode
        self.roastLevel = roastLevel
        self.agtron = agtron
        self.roastDateIso = roastDateIso
        self.roastDateCleared = roastDateCleared
        self.purchasedDateIso = purchasedDateIso
        self.openedOnIso = openedOnIso
        self.restDays = restDays
        self.peakDays = peakDays
        self.initialMg = initialMg
        self.balanceMg = balanceMg
        self.defaultDoseMg = defaultDoseMg
        self.priceCents = priceCents
        self.currency = currency
        self.storageStatus = storageStatus
        self.archived = archived
        self.brewStyle = brewStyle
        self.rating = rating
        self.pinned = pinned
        self.flavorNotes = flavorNotes
        self.brewNotes = brewNotes
        self.remark = remark
        self.defaultCurveName = defaultCurveName
        self.lastGrind = lastGrind
        self.fieldUpdatedAtMs = fieldUpdatedAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case linkId, externalBeanId, localBeanId, localBatchId
        case name, roaster, country, region, farm, process, variety, altitude, lotCode, roastLevel
        case agtron, roastDateIso, roastDateCleared, purchasedDateIso, openedOnIso
        case restDays, peakDays, initialMg, balanceMg, defaultDoseMg, priceCents
        case currency, storageStatus, archived, brewStyle, rating, pinned
        case flavorNotes, brewNotes, remark, defaultCurveName, lastGrind, fieldUpdatedAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.linkId = c.decodeStringOrEmpty(forKey: .linkId)
        self.externalBeanId = c.decodeStringOrEmpty(forKey: .externalBeanId)
        self.localBeanId = c.decodeStringOrEmpty(forKey: .localBeanId)
        self.localBatchId = c.decodeStringOrEmpty(forKey: .localBatchId)
        self.name = c.decodeStringOrEmpty(forKey: .name)
        self.roaster = c.decodeStringOrEmpty(forKey: .roaster)
        self.country = c.decodeStringOrEmpty(forKey: .country)
        self.region = c.decodeStringOrEmpty(forKey: .region)
        self.farm = c.decodeStringOrEmpty(forKey: .farm)
        self.process = c.decodeStringOrEmpty(forKey: .process)
        self.variety = c.decodeStringOrEmpty(forKey: .variety)
        self.altitude = c.decodeStringOrEmpty(forKey: .altitude)
        self.lotCode = c.decodeStringOrEmpty(forKey: .lotCode)
        self.roastLevel = c.decodeStringOrEmpty(forKey: .roastLevel)
        self.agtron = c.decodeOptionalInt(forKey: .agtron)
        self.roastDateIso = c.decodeStringOrEmpty(forKey: .roastDateIso)
        self.roastDateCleared = c.decodeBool(forKey: .roastDateCleared, default: false)
        self.purchasedDateIso = c.decodeStringOrEmpty(forKey: .purchasedDateIso)
        self.openedOnIso = c.decodeStringOrEmpty(forKey: .openedOnIso)
        self.restDays = c.decodeOptionalInt(forKey: .restDays)
        self.peakDays = c.decodeOptionalInt(forKey: .peakDays)
        self.initialMg = c.decodeInt64OrZero(forKey: .initialMg)
        self.balanceMg = c.decodeInt64OrZero(forKey: .balanceMg)
        self.defaultDoseMg = c.decodeOptionalInt64(forKey: .defaultDoseMg)
        self.priceCents = c.decodeOptionalInt64(forKey: .priceCents)
        let cur = c.decodeStringOrEmpty(forKey: .currency)
        self.currency = cur.isEmpty ? "CNY" : cur
        let st = c.decodeStringOrEmpty(forKey: .storageStatus)
        self.storageStatus = st.isEmpty ? SyncProtocol.statusStock : st
        self.archived = c.decodeBool(forKey: .archived, default: SyncProtocol.isArchivedStorageStatus(self.storageStatus))
        self.brewStyle = c.decodeStringOrEmpty(forKey: .brewStyle)
        self.rating = c.decodeOptionalInt(forKey: .rating)
        self.pinned = c.decodeBool(forKey: .pinned, default: false)
        self.flavorNotes = c.decodeNonEmptyStrings(forKey: .flavorNotes)
        self.brewNotes = c.decodeStringOrEmpty(forKey: .brewNotes)
        self.remark = c.decodeStringOrEmpty(forKey: .remark)
        self.defaultCurveName = c.decodeStringOrEmpty(forKey: .defaultCurveName)
        self.lastGrind = c.decodeStringOrEmpty(forKey: .lastGrind)
        self.fieldUpdatedAtMs = c.decodeTimestampMap(forKey: .fieldUpdatedAtMs)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(linkId, forKey: .linkId)
        try c.encodeIfNonEmpty(externalBeanId, forKey: .externalBeanId)
        try c.encodeIfNonEmpty(localBeanId, forKey: .localBeanId)
        try c.encodeIfNonEmpty(localBatchId, forKey: .localBatchId)
        try c.encode(name, forKey: .name)
        try c.encode(roaster, forKey: .roaster)
        try c.encode(country, forKey: .country)
        try c.encode(region, forKey: .region)
        try c.encode(farm, forKey: .farm)
        try c.encode(process, forKey: .process)
        try c.encode(variety, forKey: .variety)
        try c.encode(altitude, forKey: .altitude)
        try c.encode(lotCode, forKey: .lotCode)
        try c.encode(roastLevel, forKey: .roastLevel)
        try c.encodeExplicitNullable(agtron, forKey: .agtron)
        try c.encode(roastDateIso, forKey: .roastDateIso)
        if roastDateCleared {
            try c.encode(true, forKey: .roastDateCleared)
        }
        try c.encode(purchasedDateIso, forKey: .purchasedDateIso)
        try c.encodeIfNonEmpty(openedOnIso, forKey: .openedOnIso)
        try c.encodeExplicitNullable(restDays, forKey: .restDays)
        try c.encodeExplicitNullable(peakDays, forKey: .peakDays)
        try c.encode(initialMg, forKey: .initialMg)
        try c.encode(balanceMg, forKey: .balanceMg)
        try c.encodeExplicitNullable(defaultDoseMg, forKey: .defaultDoseMg)
        try c.encodeExplicitNullable(priceCents, forKey: .priceCents)
        try c.encode(currency, forKey: .currency)
        try c.encode(storageStatus, forKey: .storageStatus)
        try c.encode(archived, forKey: .archived)
        try c.encode(brewStyle, forKey: .brewStyle)
        try c.encodeExplicitNullable(rating, forKey: .rating)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(flavorNotes, forKey: .flavorNotes)
        try c.encode(brewNotes, forKey: .brewNotes)
        try c.encode(remark, forKey: .remark)
        try c.encodeIfNonEmpty(defaultCurveName, forKey: .defaultCurveName)
        try c.encodeIfNonEmpty(lastGrind, forKey: .lastGrind)
        try c.encode(fieldUpdatedAtMs, forKey: .fieldUpdatedAtMs)
    }
}

public struct SyncBeansRequest: Equatable, Codable, Sendable {
    public var peerId: String
    public var sessionId: String
    public var sinceMs: Int64
    public var beans: [BeanSnapshotDto]

    public init(
        peerId: String = "",
        sessionId: String = "",
        sinceMs: Int64 = 0,
        beans: [BeanSnapshotDto] = []
    ) {
        self.peerId = peerId
        self.sessionId = sessionId
        self.sinceMs = sinceMs
        self.beans = beans
    }

    private enum CodingKeys: String, CodingKey {
        case peerId, sessionId, sinceMs, beans
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.peerId = c.decodeStringOrEmpty(forKey: .peerId)
        self.sessionId = c.decodeStringOrEmpty(forKey: .sessionId)
        self.sinceMs = c.decodeInt64OrZero(forKey: .sinceMs)
        self.beans = (try? c.decodeIfPresent([BeanSnapshotDto].self, forKey: .beans)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(peerId, forKey: .peerId)
        try c.encodeIfNonEmpty(sessionId, forKey: .sessionId)
        try c.encode(sinceMs, forKey: .sinceMs)
        try c.encode(beans, forKey: .beans)
    }
}

public struct SyncBeansResponse: Equatable, Codable, Sendable {
    public var mergedBeans: [BeanSnapshotDto]
    public var newFromServer: [BeanSnapshotDto]

    public init(mergedBeans: [BeanSnapshotDto] = [], newFromServer: [BeanSnapshotDto] = []) {
        self.mergedBeans = mergedBeans
        self.newFromServer = newFromServer
    }

    private enum CodingKeys: String, CodingKey {
        case mergedBeans, newFromServer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mergedBeans = (try? c.decodeIfPresent([BeanSnapshotDto].self, forKey: .mergedBeans)) ?? []
        self.newFromServer = (try? c.decodeIfPresent([BeanSnapshotDto].self, forKey: .newFromServer)) ?? []
    }
}

// MARK: - 7. POST /v1/sync/ledger

public struct LedgerEventDto: Equatable, Codable, Sendable {
    public var eventId: String
    public var linkId: String
    public var kind: String
    public var deltaMg: Int64
    public var occurredAtMs: Int64
    public var shotId: String?
    public var reason: String?

    public init(
        eventId: String = "",
        linkId: String = "",
        kind: String = "",
        deltaMg: Int64 = 0,
        occurredAtMs: Int64 = 0,
        shotId: String? = nil,
        reason: String? = nil
    ) {
        self.eventId = eventId
        self.linkId = linkId
        self.kind = kind
        self.deltaMg = deltaMg
        self.occurredAtMs = occurredAtMs
        self.shotId = shotId
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case eventId, linkId, kind, deltaMg, occurredAtMs, shotId, reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.eventId = c.decodeStringOrEmpty(forKey: .eventId)
        self.linkId = c.decodeStringOrEmpty(forKey: .linkId)
        self.kind = c.decodeStringOrEmpty(forKey: .kind)
        self.deltaMg = c.decodeInt64OrZero(forKey: .deltaMg)
        self.occurredAtMs = c.decodeInt64OrZero(forKey: .occurredAtMs)
        self.shotId = c.decodeOptionalString(forKey: .shotId)
        self.reason = c.decodeOptionalString(forKey: .reason)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(eventId, forKey: .eventId)
        try c.encode(linkId, forKey: .linkId)
        try c.encode(kind, forKey: .kind)
        try c.encode(deltaMg, forKey: .deltaMg)
        try c.encode(occurredAtMs, forKey: .occurredAtMs)
        try c.encodeExplicitNullable(shotId, forKey: .shotId)
        try c.encodeExplicitNullable(reason, forKey: .reason)
    }
}

public struct SyncWarningDto: Equatable, Codable, Sendable {
    public var code: String
    public var linkId: String
    public var eventId: String
    public var message: String

    public init(code: String = "", linkId: String = "", eventId: String = "", message: String = "") {
        self.code = code
        self.linkId = linkId
        self.eventId = eventId
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case code, linkId, eventId, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.code = c.decodeStringOrEmpty(forKey: .code)
        self.linkId = c.decodeStringOrEmpty(forKey: .linkId)
        self.eventId = c.decodeStringOrEmpty(forKey: .eventId)
        self.message = c.decodeStringOrEmpty(forKey: .message)
    }
}

public struct SyncLedgerRequest: Equatable, Codable, Sendable {
    public var peerId: String
    public var sessionId: String
    public var sinceServerEventSeq: Int64
    public var clientEvents: [LedgerEventDto]

    public init(
        peerId: String = "",
        sessionId: String = "",
        sinceServerEventSeq: Int64 = 0,
        clientEvents: [LedgerEventDto] = []
    ) {
        self.peerId = peerId
        self.sessionId = sessionId
        self.sinceServerEventSeq = sinceServerEventSeq
        self.clientEvents = clientEvents
    }

    private enum CodingKeys: String, CodingKey {
        case peerId, sessionId, sinceServerEventSeq, clientEvents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.peerId = c.decodeStringOrEmpty(forKey: .peerId)
        self.sessionId = c.decodeStringOrEmpty(forKey: .sessionId)
        self.sinceServerEventSeq = c.decodeInt64OrZero(forKey: .sinceServerEventSeq)
        self.clientEvents = (try? c.decodeIfPresent([LedgerEventDto].self, forKey: .clientEvents)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(peerId, forKey: .peerId)
        try c.encodeIfNonEmpty(sessionId, forKey: .sessionId)
        try c.encode(sinceServerEventSeq, forKey: .sinceServerEventSeq)
        try c.encode(clientEvents, forKey: .clientEvents)
    }
}

public struct SyncLedgerResponse: Equatable, Codable, Sendable {
    public var serverEventSeq: Int64
    public var appliedClientEventIds: [String]
    public var warnings: [SyncWarningDto]
    public var serverEvents: [LedgerEventDto]

    public init(
        serverEventSeq: Int64 = 0,
        appliedClientEventIds: [String] = [],
        warnings: [SyncWarningDto] = [],
        serverEvents: [LedgerEventDto] = []
    ) {
        self.serverEventSeq = serverEventSeq
        self.appliedClientEventIds = appliedClientEventIds
        self.warnings = warnings
        self.serverEvents = serverEvents
    }

    private enum CodingKeys: String, CodingKey {
        case serverEventSeq, appliedClientEventIds, warnings, serverEvents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.serverEventSeq = c.decodeInt64OrZero(forKey: .serverEventSeq)
        self.appliedClientEventIds = c.decodeNonEmptyStrings(forKey: .appliedClientEventIds)
        self.warnings = (try? c.decodeIfPresent([SyncWarningDto].self, forKey: .warnings)) ?? []
        self.serverEvents = (try? c.decodeIfPresent([LedgerEventDto].self, forKey: .serverEvents)) ?? []
    }
}

// MARK: - 8. POST /v1/sync/brews

public struct BrewNoteUpdateDto: Equatable, Codable, Sendable {
    public var shotId: String
    public var rating: Int?
    public var taste: String
    public var grind: String
    public var curveExpectation: String
    public var nextAdjustment: String
    public var notesUpdatedAtMs: Int64

    public init(
        shotId: String = "",
        rating: Int? = nil,
        taste: String = "",
        grind: String = "",
        curveExpectation: String = "",
        nextAdjustment: String = "",
        notesUpdatedAtMs: Int64 = 0
    ) {
        self.shotId = shotId
        self.rating = rating
        self.taste = taste
        self.grind = grind
        self.curveExpectation = curveExpectation
        self.nextAdjustment = nextAdjustment
        self.notesUpdatedAtMs = notesUpdatedAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case shotId, rating, taste, grind, curveExpectation, nextAdjustment, notesUpdatedAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shotId = c.decodeStringOrEmpty(forKey: .shotId)
        self.rating = c.decodeOptionalInt(forKey: .rating)
        self.taste = c.decodeStringOrEmpty(forKey: .taste)
        self.grind = c.decodeStringOrEmpty(forKey: .grind)
        self.curveExpectation = c.decodeStringOrEmpty(forKey: .curveExpectation)
        self.nextAdjustment = c.decodeStringOrEmpty(forKey: .nextAdjustment)
        self.notesUpdatedAtMs = c.decodeInt64OrZero(forKey: .notesUpdatedAtMs)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shotId, forKey: .shotId)
        try c.encodeExplicitNullable(rating, forKey: .rating)
        try c.encode(taste, forKey: .taste)
        try c.encode(grind, forKey: .grind)
        try c.encodeIfNonEmpty(curveExpectation, forKey: .curveExpectation)
        try c.encodeIfNonEmpty(nextAdjustment, forKey: .nextAdjustment)
        try c.encode(notesUpdatedAtMs, forKey: .notesUpdatedAtMs)
    }
}

public struct BrewRecordDto: Equatable, Codable, Sendable {
    public var shotId: String
    public var linkId: String
    public var reverted: Bool
    public var deductEventId: String?
    public var startedAtMs: Int64
    public var endedAtMs: Int64
    public var mode: String
    public var curveId: String
    public var curveName: String
    public var recipeShareUrl: String
    public var doseMg: Int64
    public var deductedDoseMg: Int64?
    public var stockAlreadySettled: Bool
    public var historicalBackfill: Bool
    public var yieldHundredthsGram: Int?
    public var totalWaterTenthsMl: Int?
    public var durationSeconds: Int
    public var durationSource: String
    public var targetTempC: Int?
    public var measuredTempAvgHundredthsC: Int?
    public var measuredTempEndHundredthsC: Int?
    public var tempCompensated: Bool
    public var peakPressureTenthsBar: Int?
    public var avgPressureTenthsBar: Int?
    public var avgMachineFlowTenthsMlPerSec: Int?
    public var avgCupFlowHundredthsGps: Int?
    public var firstDropMs: Int64?
    public var grind: String
    public var taste: String
    public var curveExpectation: String
    public var nextAdjustment: String
    public var rating: Int?
    public var notesUpdatedAtMs: Int64?

    public init(
        shotId: String = "",
        linkId: String = "",
        reverted: Bool = false,
        deductEventId: String? = nil,
        startedAtMs: Int64 = 0,
        endedAtMs: Int64 = 0,
        mode: String = SyncProtocol.brewModeEspresso,
        curveId: String = "",
        curveName: String = "",
        recipeShareUrl: String = "",
        doseMg: Int64 = 0,
        deductedDoseMg: Int64? = nil,
        stockAlreadySettled: Bool = false,
        historicalBackfill: Bool = false,
        yieldHundredthsGram: Int? = nil,
        totalWaterTenthsMl: Int? = nil,
        durationSeconds: Int = 0,
        durationSource: String = SyncProtocol.durationSourceMachine,
        targetTempC: Int? = nil,
        measuredTempAvgHundredthsC: Int? = nil,
        measuredTempEndHundredthsC: Int? = nil,
        tempCompensated: Bool = false,
        peakPressureTenthsBar: Int? = nil,
        avgPressureTenthsBar: Int? = nil,
        avgMachineFlowTenthsMlPerSec: Int? = nil,
        avgCupFlowHundredthsGps: Int? = nil,
        firstDropMs: Int64? = nil,
        grind: String = "",
        taste: String = "",
        curveExpectation: String = "",
        nextAdjustment: String = "",
        rating: Int? = nil,
        notesUpdatedAtMs: Int64? = nil
    ) {
        self.shotId = shotId
        self.linkId = linkId
        self.reverted = reverted
        self.deductEventId = deductEventId
        self.startedAtMs = startedAtMs
        self.endedAtMs = endedAtMs
        self.mode = mode
        self.curveId = curveId
        self.curveName = curveName
        self.recipeShareUrl = recipeShareUrl
        self.doseMg = doseMg
        self.deductedDoseMg = deductedDoseMg
        self.stockAlreadySettled = stockAlreadySettled
        self.historicalBackfill = historicalBackfill
        self.yieldHundredthsGram = yieldHundredthsGram
        self.totalWaterTenthsMl = totalWaterTenthsMl
        self.durationSeconds = durationSeconds
        self.durationSource = durationSource
        self.targetTempC = targetTempC
        self.measuredTempAvgHundredthsC = measuredTempAvgHundredthsC
        self.measuredTempEndHundredthsC = measuredTempEndHundredthsC
        self.tempCompensated = tempCompensated
        self.peakPressureTenthsBar = peakPressureTenthsBar
        self.avgPressureTenthsBar = avgPressureTenthsBar
        self.avgMachineFlowTenthsMlPerSec = avgMachineFlowTenthsMlPerSec
        self.avgCupFlowHundredthsGps = avgCupFlowHundredthsGps
        self.firstDropMs = firstDropMs
        self.grind = grind
        self.taste = taste
        self.curveExpectation = curveExpectation
        self.nextAdjustment = nextAdjustment
        self.rating = rating
        self.notesUpdatedAtMs = notesUpdatedAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case shotId, linkId, reverted, deductEventId, startedAtMs, endedAtMs
        case mode, curveId, curveName, recipeShareUrl, doseMg, deductedDoseMg
        case stockAlreadySettled, historicalBackfill, yieldHundredthsGram, totalWaterTenthsMl
        case durationSeconds, durationSource, targetTempC
        case measuredTempAvgHundredthsC, measuredTempEndHundredthsC, tempCompensated
        case peakPressureTenthsBar, avgPressureTenthsBar, avgMachineFlowTenthsMlPerSec
        case avgCupFlowHundredthsGps, firstDropMs
        case grind, taste, curveExpectation, nextAdjustment, rating, notesUpdatedAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shotId = c.decodeStringOrEmpty(forKey: .shotId)
        self.linkId = c.decodeStringOrEmpty(forKey: .linkId)
        self.reverted = c.decodeBool(forKey: .reverted, default: false)
        self.deductEventId = c.decodeOptionalString(forKey: .deductEventId)
        self.startedAtMs = c.decodeInt64OrZero(forKey: .startedAtMs)
        self.endedAtMs = c.decodeInt64OrZero(forKey: .endedAtMs)
        let m = c.decodeStringOrEmpty(forKey: .mode)
        self.mode = m.isEmpty ? SyncProtocol.brewModeEspresso : m
        self.curveId = c.decodeStringOrEmpty(forKey: .curveId)
        self.curveName = c.decodeStringOrEmpty(forKey: .curveName)
        self.recipeShareUrl = c.decodeStringOrEmpty(forKey: .recipeShareUrl)
        self.doseMg = c.decodeInt64OrZero(forKey: .doseMg)
        self.deductedDoseMg = c.decodeOptionalInt64(forKey: .deductedDoseMg)
        self.stockAlreadySettled = c.decodeBool(forKey: .stockAlreadySettled, default: false)
        self.historicalBackfill = c.decodeBool(forKey: .historicalBackfill, default: false)
        self.yieldHundredthsGram = c.decodeOptionalInt(forKey: .yieldHundredthsGram)
        self.totalWaterTenthsMl = c.decodeOptionalInt(forKey: .totalWaterTenthsMl)
        self.durationSeconds = c.decodeIntOrZero(forKey: .durationSeconds)
        let ds = c.decodeStringOrEmpty(forKey: .durationSource)
        self.durationSource = ds.isEmpty ? SyncProtocol.durationSourceMachine : ds
        self.targetTempC = c.decodeOptionalInt(forKey: .targetTempC)
        self.measuredTempAvgHundredthsC = c.decodeOptionalInt(forKey: .measuredTempAvgHundredthsC)
        self.measuredTempEndHundredthsC = c.decodeOptionalInt(forKey: .measuredTempEndHundredthsC)
        self.tempCompensated = c.decodeBool(forKey: .tempCompensated, default: false)
        self.peakPressureTenthsBar = c.decodeOptionalInt(forKey: .peakPressureTenthsBar)
        self.avgPressureTenthsBar = c.decodeOptionalInt(forKey: .avgPressureTenthsBar)
        self.avgMachineFlowTenthsMlPerSec = c.decodeOptionalInt(forKey: .avgMachineFlowTenthsMlPerSec)
        self.avgCupFlowHundredthsGps = c.decodeOptionalInt(forKey: .avgCupFlowHundredthsGps)
        self.firstDropMs = c.decodeOptionalInt64(forKey: .firstDropMs)
        self.grind = c.decodeStringOrEmpty(forKey: .grind)
        self.taste = c.decodeStringOrEmpty(forKey: .taste)
        self.curveExpectation = c.decodeStringOrEmpty(forKey: .curveExpectation)
        self.nextAdjustment = c.decodeStringOrEmpty(forKey: .nextAdjustment)
        self.rating = c.decodeOptionalInt(forKey: .rating)
        self.notesUpdatedAtMs = c.decodeOptionalInt64(forKey: .notesUpdatedAtMs)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shotId, forKey: .shotId)
        try c.encode(linkId, forKey: .linkId)
        try c.encode(reverted, forKey: .reverted)
        try c.encodeExplicitNullable(deductEventId, forKey: .deductEventId)
        try c.encode(startedAtMs, forKey: .startedAtMs)
        try c.encode(endedAtMs, forKey: .endedAtMs)
        try c.encode(mode, forKey: .mode)
        try c.encode(curveId, forKey: .curveId)
        try c.encode(curveName, forKey: .curveName)
        try c.encodeIfNonEmpty(recipeShareUrl, forKey: .recipeShareUrl)
        try c.encode(doseMg, forKey: .doseMg)
        try c.encodeExplicitNullable(deductedDoseMg, forKey: .deductedDoseMg)
        if stockAlreadySettled {
            try c.encode(true, forKey: .stockAlreadySettled)
        }
        if historicalBackfill {
            try c.encode(true, forKey: .historicalBackfill)
        }
        try c.encodeExplicitNullable(yieldHundredthsGram, forKey: .yieldHundredthsGram)
        try c.encodeExplicitNullable(totalWaterTenthsMl, forKey: .totalWaterTenthsMl)
        try c.encode(durationSeconds, forKey: .durationSeconds)
        try c.encode(durationSource, forKey: .durationSource)
        try c.encodeExplicitNullable(targetTempC, forKey: .targetTempC)
        try c.encodeExplicitNullable(measuredTempAvgHundredthsC, forKey: .measuredTempAvgHundredthsC)
        try c.encodeExplicitNullable(measuredTempEndHundredthsC, forKey: .measuredTempEndHundredthsC)
        try c.encode(tempCompensated, forKey: .tempCompensated)
        try c.encodeExplicitNullable(peakPressureTenthsBar, forKey: .peakPressureTenthsBar)
        try c.encodeExplicitNullable(avgPressureTenthsBar, forKey: .avgPressureTenthsBar)
        try c.encodeExplicitNullable(avgMachineFlowTenthsMlPerSec, forKey: .avgMachineFlowTenthsMlPerSec)
        try c.encodeExplicitNullable(avgCupFlowHundredthsGps, forKey: .avgCupFlowHundredthsGps)
        try c.encodeExplicitNullable(firstDropMs, forKey: .firstDropMs)
        try c.encode(grind, forKey: .grind)
        try c.encode(taste, forKey: .taste)
        try c.encode(curveExpectation, forKey: .curveExpectation)
        try c.encode(nextAdjustment, forKey: .nextAdjustment)
        try c.encodeExplicitNullable(rating, forKey: .rating)
        try c.encodeExplicitNullable(notesUpdatedAtMs, forKey: .notesUpdatedAtMs)
    }
}

public struct RevertedShotDto: Equatable, Codable, Sendable {
    public var shotId: String
    public var revertEventId: String
    public var revertedAtMs: Int64

    public init(shotId: String = "", revertEventId: String = "", revertedAtMs: Int64 = 0) {
        self.shotId = shotId
        self.revertEventId = revertEventId
        self.revertedAtMs = revertedAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case shotId, revertEventId, revertedAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shotId = c.decodeStringOrEmpty(forKey: .shotId)
        self.revertEventId = c.decodeStringOrEmpty(forKey: .revertEventId)
        self.revertedAtMs = c.decodeInt64OrZero(forKey: .revertedAtMs)
    }
}

public struct SyncBrewsRequest: Equatable, Codable, Sendable {
    public var peerId: String
    public var sessionId: String
    public var sinceBrewSeq: Int64
    public var clientNoteUpdates: [BrewNoteUpdateDto]

    public init(
        peerId: String = "",
        sessionId: String = "",
        sinceBrewSeq: Int64 = 0,
        clientNoteUpdates: [BrewNoteUpdateDto] = []
    ) {
        self.peerId = peerId
        self.sessionId = sessionId
        self.sinceBrewSeq = sinceBrewSeq
        self.clientNoteUpdates = clientNoteUpdates
    }

    private enum CodingKeys: String, CodingKey {
        case peerId, sessionId, sinceBrewSeq, clientNoteUpdates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.peerId = c.decodeStringOrEmpty(forKey: .peerId)
        self.sessionId = c.decodeStringOrEmpty(forKey: .sessionId)
        self.sinceBrewSeq = c.decodeInt64OrZero(forKey: .sinceBrewSeq)
        self.clientNoteUpdates = (try? c.decodeIfPresent([BrewNoteUpdateDto].self, forKey: .clientNoteUpdates)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(peerId, forKey: .peerId)
        try c.encodeIfNonEmpty(sessionId, forKey: .sessionId)
        try c.encode(sinceBrewSeq, forKey: .sinceBrewSeq)
        try c.encode(clientNoteUpdates, forKey: .clientNoteUpdates)
    }
}

public struct SyncBrewsResponse: Equatable, Codable, Sendable {
    public var brewSeq: Int64
    public var brews: [BrewRecordDto]
    public var revertedShots: [RevertedShotDto]
    public var noteUpdatesFromServer: [BrewNoteUpdateDto]

    public init(
        brewSeq: Int64 = 0,
        brews: [BrewRecordDto] = [],
        revertedShots: [RevertedShotDto] = [],
        noteUpdatesFromServer: [BrewNoteUpdateDto] = []
    ) {
        self.brewSeq = brewSeq
        self.brews = brews
        self.revertedShots = revertedShots
        self.noteUpdatesFromServer = noteUpdatesFromServer
    }

    private enum CodingKeys: String, CodingKey {
        case brewSeq, brews, revertedShots, noteUpdatesFromServer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.brewSeq = c.decodeInt64OrZero(forKey: .brewSeq)
        self.brews = (try? c.decodeIfPresent([BrewRecordDto].self, forKey: .brews)) ?? []
        self.revertedShots = (try? c.decodeIfPresent([RevertedShotDto].self, forKey: .revertedShots)) ?? []
        self.noteUpdatesFromServer = (try? c.decodeIfPresent([BrewNoteUpdateDto].self, forKey: .noteUpdatesFromServer)) ?? []
    }
}

// MARK: - 9. POST /v1/sync/session/commit

public struct SessionCommitRequest: Equatable, Codable, Sendable {
    public var peerId: String
    public var sessionId: String
    public var ackedServerEventSeq: Int64
    public var ackedServerBrewSeq: Int64
    public var clientSyncMs: Int64
    public var ackedShotIds: [String]
    public var ackedRevertShotIds: [String]

    public init(
        peerId: String = "",
        sessionId: String = "",
        ackedServerEventSeq: Int64 = 0,
        ackedServerBrewSeq: Int64 = 0,
        clientSyncMs: Int64 = 0,
        ackedShotIds: [String] = [],
        ackedRevertShotIds: [String] = []
    ) {
        self.peerId = peerId
        self.sessionId = sessionId
        self.ackedServerEventSeq = ackedServerEventSeq
        self.ackedServerBrewSeq = ackedServerBrewSeq
        self.clientSyncMs = clientSyncMs
        self.ackedShotIds = ackedShotIds
        self.ackedRevertShotIds = ackedRevertShotIds
    }

    private enum CodingKeys: String, CodingKey {
        case peerId, sessionId, ackedServerEventSeq, ackedServerBrewSeq
        case clientSyncMs, ackedShotIds, ackedRevertShotIds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.peerId = c.decodeStringOrEmpty(forKey: .peerId)
        self.sessionId = c.decodeStringOrEmpty(forKey: .sessionId)
        self.ackedServerEventSeq = c.decodeInt64OrZero(forKey: .ackedServerEventSeq)
        self.ackedServerBrewSeq = c.decodeInt64OrZero(forKey: .ackedServerBrewSeq)
        self.clientSyncMs = c.decodeInt64OrZero(forKey: .clientSyncMs)
        self.ackedShotIds = c.decodeNonEmptyStrings(forKey: .ackedShotIds)
        self.ackedRevertShotIds = c.decodeNonEmptyStrings(forKey: .ackedRevertShotIds)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(peerId, forKey: .peerId)
        try c.encodeIfNonEmpty(sessionId, forKey: .sessionId)
        try c.encode(ackedServerEventSeq, forKey: .ackedServerEventSeq)
        try c.encode(ackedServerBrewSeq, forKey: .ackedServerBrewSeq)
        try c.encode(clientSyncMs, forKey: .clientSyncMs)
        try c.encode(ackedShotIds, forKey: .ackedShotIds)
        try c.encode(ackedRevertShotIds, forKey: .ackedRevertShotIds)
    }
}

public struct SessionCommitResponse: Equatable, Codable, Sendable {
    public var committed: Bool
    public var serverTimeMs: Int64
    public var committedEventSeq: Int64
    public var committedBrewSeq: Int64

    public init(
        committed: Bool = false,
        serverTimeMs: Int64 = 0,
        committedEventSeq: Int64 = 0,
        committedBrewSeq: Int64 = 0
    ) {
        self.committed = committed
        self.serverTimeMs = serverTimeMs
        self.committedEventSeq = committedEventSeq
        self.committedBrewSeq = committedBrewSeq
    }

    private enum CodingKeys: String, CodingKey {
        case committed, serverTimeMs, committedEventSeq, committedBrewSeq
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.committed = c.decodeBool(forKey: .committed, default: false)
        self.serverTimeMs = c.decodeInt64OrZero(forKey: .serverTimeMs)
        self.committedEventSeq = c.decodeInt64OrZero(forKey: .committedEventSeq)
        self.committedBrewSeq = c.decodeInt64OrZero(forKey: .committedBrewSeq)
    }
}
