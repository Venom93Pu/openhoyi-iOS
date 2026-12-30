import Foundation
import HoyiSession

public enum BeanSyncLinkStoreError: Error, Equatable, Sendable {
    case invalidLink(String)
    case corruptedDocument(String)
    case persistenceFailed(String)
}

public struct BeanSyncLink: Equatable, Hashable, Sendable {
    public let linkId: String
    public let localBeanId: String
    public let localBatchId: String
    public let externalBeanId: String
    public let peerId: String
    public let linkedAtMs: Int64

    public init(
        linkId: String,
        localBeanId: String,
        localBatchId: String,
        externalBeanId: String = "",
        peerId: String = "",
        linkedAtMs: Int64 = 0
    ) {
        self.linkId = linkId
        self.localBeanId = localBeanId
        self.localBatchId = localBatchId
        self.externalBeanId = externalBeanId
        self.peerId = peerId
        self.linkedAtMs = linkedAtMs
    }
}

public struct PeerShotState: Equatable, Hashable, Sendable {
    public let shotId: String
    public let linkId: String
    public let syncedAtMs: Int64
    public let revertedPushed: Bool
    public let lastNotesUpdatedAtMs: Int64

    public init(
        shotId: String,
        linkId: String,
        syncedAtMs: Int64,
        revertedPushed: Bool = false,
        lastNotesUpdatedAtMs: Int64 = 0
    ) {
        self.shotId = shotId
        self.linkId = linkId
        self.syncedAtMs = syncedAtMs
        self.revertedPushed = revertedPushed
        self.lastNotesUpdatedAtMs = lastNotesUpdatedAtMs
    }
}

public struct PeerLinkBaseline: Equatable, Hashable, Sendable {
    public let linkId: String
    public let baselineEventIndex: Int
    public let baselineEventIds: Set<String>
    public let baselineShotIds: Set<String>
    public let linkedAtMs: Int64

    public init(
        linkId: String,
        baselineEventIndex: Int,
        baselineEventIds: Set<String> = [],
        baselineShotIds: Set<String> = [],
        linkedAtMs: Int64 = 0
    ) {
        self.linkId = linkId
        self.baselineEventIndex = baselineEventIndex
        self.baselineEventIds = baselineEventIds
        self.baselineShotIds = baselineShotIds
        self.linkedAtMs = linkedAtMs
    }
}

public struct PeerSyncCursor: Equatable, Sendable {
    public let peerId: String
    public let lastEventSeq: Int64
    public let lastBrewSeq: Int64
    public let lastSyncMs: Int64
    public let lastSyncSummary: String
    public let syncedShots: [String: PeerShotState]
    public let linkBaselines: [String: PeerLinkBaseline]

    public init(
        peerId: String,
        lastEventSeq: Int64 = 0,
        lastBrewSeq: Int64 = 0,
        lastSyncMs: Int64 = 0,
        lastSyncSummary: String = "",
        syncedShots: [String: PeerShotState] = [:],
        linkBaselines: [String: PeerLinkBaseline] = [:]
    ) {
        self.peerId = peerId
        self.lastEventSeq = lastEventSeq
        self.lastBrewSeq = lastBrewSeq
        self.lastSyncMs = lastSyncMs
        self.lastSyncSummary = lastSyncSummary
        self.syncedShots = syncedShots
        self.linkBaselines = linkBaselines
    }
}

public struct BeanSyncLinksSnapshot: Equatable, Sendable {
    public let links: [String: BeanSyncLink]
    public let peers: [String: PeerSyncCursor]
    public let serverEventSeq: Int64
    public let serverBrewSeq: Int64

    public init(
        links: [String: BeanSyncLink] = [:],
        peers: [String: PeerSyncCursor] = [:],
        serverEventSeq: Int64 = 0,
        serverBrewSeq: Int64 = 0
    ) {
        self.links = links
        self.peers = peers
        self.serverEventSeq = serverEventSeq
        self.serverBrewSeq = serverBrewSeq
    }
}

/// Durable cross-app BeanShelf sync link & watermark store (`files/bean_sync_links_v1.json`).
///
/// Strictly aligns with Android `BeanSyncLinkStore` Schema 1 + `CanonicalJSONChecksum` SHA-256,
/// validates every read/write through `PassthroughDocumentValidator.validateBeanSyncLinks`, and
/// writes atomically with `F_FULLFSYNC`. Contains ZERO auth tokens or pairing secrets.
public actor BeanSyncLinkStore {
    public static let schemaVersion = 1
    public static let fileName = PassthroughDocumentValidator.beanSyncLinksFileName

    public nonisolated let fileURL: URL
    private var state: BeanSyncLinksSnapshot

    public init(sandbox: StorageSandbox) throws {
        try self.init(fileURL: sandbox.filesDirectory.appendingPathComponent(Self.fileName))
    }

    public init(fileURL: URL) throws {
        self.fileURL = fileURL.standardizedFileURL
        self.state = try Self.loadSnapshot(from: self.fileURL)
    }

    // MARK: - Queries & Reload

    public func snapshot() -> BeanSyncLinksSnapshot {
        state
    }

    public func reloadFromDisk() throws {
        state = try Self.loadSnapshot(from: fileURL)
    }

    public func allLinks() -> [BeanSyncLink] {
        state.links.keys.sorted().compactMap { state.links[$0] }
    }

    public func findLink(linkId: String) -> BeanSyncLink? {
        state.links[linkId]
    }

    public func findLink(byBatchId localBatchId: String) -> BeanSyncLink? {
        guard !localBatchId.isEmpty else { return nil }
        return state.links.keys.sorted().compactMap { state.links[$0] }.first { $0.localBatchId == localBatchId }
    }

    public func findLink(byExternalBeanId externalBeanId: String) -> BeanSyncLink? {
        guard !externalBeanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return state.links.keys.sorted().compactMap { state.links[$0] }.first { $0.externalBeanId == externalBeanId }
    }

    public func peerCursor(peerId: String) -> PeerSyncCursor {
        state.peers[peerId] ?? PeerSyncCursor(peerId: peerId)
    }

    public func allPeerCursors() -> [PeerSyncCursor] {
        state.peers.keys.sorted().compactMap { state.peers[$0] }
    }

    public func allSyncedShots(peerId: String) -> [String: PeerShotState] {
        state.peers[peerId]?.syncedShots ?? [:]
    }

    public func currentEventSeq() -> Int64 {
        state.serverEventSeq
    }

    public func currentBrewSeq() -> Int64 {
        state.serverBrewSeq
    }

    // MARK: - Mutations

    public func upsertLink(_ link: BeanSyncLink) throws {
        guard !link.linkId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !link.localBeanId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !link.localBatchId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BeanSyncLinkStoreError.invalidLink("linkId, localBeanId, and localBatchId must be non-empty")
        }
        var nextLinks = state.links
        nextLinks[link.linkId] = link
        try commit(BeanSyncLinksSnapshot(
            links: nextLinks,
            peers: state.peers,
            serverEventSeq: state.serverEventSeq,
            serverBrewSeq: state.serverBrewSeq
        ))
    }

    public func unlinkPeer(peerId: String) throws {
        guard state.peers[peerId] != nil else { return }
        var nextPeers = state.peers
        nextPeers.removeValue(forKey: peerId)
        try commit(BeanSyncLinksSnapshot(
            links: state.links,
            peers: nextPeers,
            serverEventSeq: state.serverEventSeq,
            serverBrewSeq: state.serverBrewSeq
        ))
    }

    public func nextEventSeq(minValue: Int64) throws -> Int64 {
        let next = max(state.serverEventSeq, minValue)
        if next != state.serverEventSeq {
            try commit(BeanSyncLinksSnapshot(
                links: state.links,
                peers: state.peers,
                serverEventSeq: next,
                serverBrewSeq: state.serverBrewSeq
            ))
        }
        return next
    }

    public func bumpBrewSeq() throws -> Int64 {
        let next = state.serverBrewSeq + 1
        try commit(BeanSyncLinksSnapshot(
            links: state.links,
            peers: state.peers,
            serverEventSeq: state.serverEventSeq,
            serverBrewSeq: next
        ))
        return next
    }

    public func recordBaseline(peerId: String, baseline: PeerLinkBaseline) throws {
        guard !peerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !baseline.linkId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let current = state.peers[peerId] ?? PeerSyncCursor(peerId: peerId)
        guard current.linkBaselines[baseline.linkId] == nil else { return }
        var nextBaselines = current.linkBaselines
        nextBaselines[baseline.linkId] = baseline
        var nextPeers = state.peers
        nextPeers[peerId] = PeerSyncCursor(
            peerId: peerId,
            lastEventSeq: current.lastEventSeq,
            lastBrewSeq: current.lastBrewSeq,
            lastSyncMs: current.lastSyncMs,
            lastSyncSummary: current.lastSyncSummary,
            syncedShots: current.syncedShots,
            linkBaselines: nextBaselines
        )
        try commit(BeanSyncLinksSnapshot(
            links: state.links,
            peers: nextPeers,
            serverEventSeq: state.serverEventSeq,
            serverBrewSeq: state.serverBrewSeq
        ))
    }

    public func recordPeerShotsSynced(
        peerId: String,
        synced: [PeerShotState],
        revertedShotIds: [String]
    ) throws {
        guard !peerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard !synced.isEmpty || !revertedShotIds.isEmpty else { return }
        let current = state.peers[peerId] ?? PeerSyncCursor(peerId: peerId)
        var nextShots = current.syncedShots
        for shot in synced {
            nextShots[shot.shotId] = shot
        }
        for shotId in revertedShotIds {
            if let existing = nextShots[shotId], !existing.revertedPushed {
                nextShots[shotId] = PeerShotState(
                    shotId: existing.shotId,
                    linkId: existing.linkId,
                    syncedAtMs: existing.syncedAtMs,
                    revertedPushed: true,
                    lastNotesUpdatedAtMs: existing.lastNotesUpdatedAtMs
                )
            }
        }
        var nextPeers = state.peers
        nextPeers[peerId] = PeerSyncCursor(
            peerId: peerId,
            lastEventSeq: current.lastEventSeq,
            lastBrewSeq: current.lastBrewSeq,
            lastSyncMs: current.lastSyncMs,
            lastSyncSummary: current.lastSyncSummary,
            syncedShots: nextShots,
            linkBaselines: current.linkBaselines
        )
        try commit(BeanSyncLinksSnapshot(
            links: state.links,
            peers: nextPeers,
            serverEventSeq: state.serverEventSeq,
            serverBrewSeq: state.serverBrewSeq
        ))
    }

    public func commitPeerSync(
        peerId: String,
        eventSeq: Int64,
        brewSeq: Int64,
        syncedAtMs: Int64,
        summary: String = "",
        syncedShots: [PeerShotState] = [],
        revertedShotIds: [String] = []
    ) throws {
        guard !peerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let current = state.peers[peerId] ?? PeerSyncCursor(peerId: peerId)
        var nextShots = current.syncedShots
        for shot in syncedShots {
            nextShots[shot.shotId] = shot
        }
        for shotId in revertedShotIds {
            if let existing = nextShots[shotId], !existing.revertedPushed {
                nextShots[shotId] = PeerShotState(
                    shotId: existing.shotId,
                    linkId: existing.linkId,
                    syncedAtMs: existing.syncedAtMs,
                    revertedPushed: true,
                    lastNotesUpdatedAtMs: existing.lastNotesUpdatedAtMs
                )
            }
        }
        var nextPeers = state.peers
        nextPeers[peerId] = PeerSyncCursor(
            peerId: peerId,
            lastEventSeq: max(current.lastEventSeq, eventSeq),
            lastBrewSeq: max(current.lastBrewSeq, brewSeq),
            lastSyncMs: syncedAtMs,
            lastSyncSummary: summary.isEmpty ? current.lastSyncSummary : summary,
            syncedShots: nextShots,
            linkBaselines: current.linkBaselines
        )
        try commit(BeanSyncLinksSnapshot(
            links: state.links,
            peers: nextPeers,
            serverEventSeq: max(state.serverEventSeq, eventSeq),
            serverBrewSeq: max(state.serverBrewSeq, brewSeq)
        ))
    }

    // MARK: - Codec (Schema 1 + Canonical SHA-256)

    public static func encode(_ snapshot: BeanSyncLinksSnapshot) throws -> Data {
        var linksObj: [String: Any] = [:]
        linksObj.reserveCapacity(snapshot.links.count)
        for linkId in snapshot.links.keys.sorted() {
            guard let link = snapshot.links[linkId] else { continue }
            guard !linkId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !link.localBeanId.isEmpty,
                  !link.localBatchId.isEmpty else {
                throw BeanSyncLinkStoreError.invalidLink("invalid link entry \(linkId)")
            }
            linksObj[linkId] = [
                "localBeanId": link.localBeanId,
                "localBatchId": link.localBatchId,
                "externalBeanId": link.externalBeanId,
                "peerId": link.peerId,
                "linkedAtMs": NSNumber(value: link.linkedAtMs),
            ] as [String: Any]
        }

        var peersObj: [String: Any] = [:]
        peersObj.reserveCapacity(snapshot.peers.count)
        for peerId in snapshot.peers.keys.sorted() {
            guard let peer = snapshot.peers[peerId] else { continue }
            var shotsObj: [String: Any] = [:]
            shotsObj.reserveCapacity(peer.syncedShots.count)
            for shotId in peer.syncedShots.keys.sorted() {
                guard let shot = peer.syncedShots[shotId] else { continue }
                shotsObj[shotId] = [
                    "linkId": shot.linkId,
                    "syncedAtMs": NSNumber(value: shot.syncedAtMs),
                    "revertedPushed": shot.revertedPushed,
                    "lastNotesUpdatedAtMs": NSNumber(value: shot.lastNotesUpdatedAtMs),
                ] as [String: Any]
            }

            var peerDict: [String: Any] = [
                "lastEventSeq": NSNumber(value: peer.lastEventSeq),
                "lastBrewSeq": NSNumber(value: peer.lastBrewSeq),
                "lastSyncMs": NSNumber(value: peer.lastSyncMs),
                "lastSyncSummary": peer.lastSyncSummary,
                "syncedShots": shotsObj,
            ]

            if !peer.linkBaselines.isEmpty {
                var baselinesObj: [String: Any] = [:]
                baselinesObj.reserveCapacity(peer.linkBaselines.count)
                for linkId in peer.linkBaselines.keys.sorted() {
                    guard let baseline = peer.linkBaselines[linkId] else { continue }
                    baselinesObj[linkId] = [
                        "baselineEventIndex": NSNumber(value: baseline.baselineEventIndex),
                        "baselineEventIds": baseline.baselineEventIds.sorted(),
                        "baselineShotIds": baseline.baselineShotIds.sorted(),
                        "linkedAtMs": NSNumber(value: baseline.linkedAtMs),
                    ] as [String: Any]
                }
                peerDict["linkBaselines"] = baselinesObj
            }
            peersObj[peerId] = peerDict
        }

        let payload: [String: Any] = [
            "links": linksObj,
            "peers": peersObj,
            "serverEventSeq": NSNumber(value: snapshot.serverEventSeq),
            "serverBrewSeq": NSNumber(value: snapshot.serverBrewSeq),
        ]

        let checksum: String
        do {
            checksum = try CanonicalJSONChecksum.sha256Hex(payload)
        } catch {
            throw BeanSyncLinkStoreError.persistenceFailed("canonical checksum failed")
        }

        let root: [String: Any] = [
            "schema": NSNumber(value: schemaVersion),
            "payload": payload,
            "checksum": checksum,
        ]
        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        } catch {
            throw BeanSyncLinkStoreError.persistenceFailed("JSON serialization failed")
        }

        do {
            try PassthroughDocumentValidator.validateBeanSyncLinks(data)
        } catch {
            throw BeanSyncLinkStoreError.persistenceFailed("encoded bean_sync_links failed validation: \(error)")
        }
        return data
    }

    public static func decode(_ data: Data) throws -> BeanSyncLinksSnapshot {
        do {
            try PassthroughDocumentValidator.validateBeanSyncLinks(data)
        } catch {
            throw BeanSyncLinkStoreError.corruptedDocument("bean_sync_links validation failed: \(error)")
        }

        guard let text = String(data: data, encoding: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: []),
              let root = parsed as? [String: Any],
              let payload = root["payload"] as? [String: Any],
              let linksObj = payload["links"] as? [String: Any],
              let peersObj = payload["peers"] as? [String: Any] else {
            throw BeanSyncLinkStoreError.corruptedDocument("malformed bean_sync_links structure")
        }

        var links: [String: BeanSyncLink] = [:]
        links.reserveCapacity(linksObj.count)
        for linkId in linksObj.keys.sorted() {
            guard let raw = linksObj[linkId] as? [String: Any],
                  let localBeanId = raw["localBeanId"] as? String, !localBeanId.isEmpty,
                  let localBatchId = raw["localBatchId"] as? String, !localBatchId.isEmpty else {
                throw BeanSyncLinkStoreError.corruptedDocument("invalid link entry \(linkId)")
            }
            let externalBeanId = try optionalString(raw["externalBeanId"], label: "externalBeanId") ?? ""
            let peerId = try optionalString(raw["peerId"], label: "peerId") ?? ""
            let linkedAtMs = try optionalInt64(raw["linkedAtMs"], label: "linkedAtMs") ?? 0
            links[linkId] = BeanSyncLink(
                linkId: linkId,
                localBeanId: localBeanId,
                localBatchId: localBatchId,
                externalBeanId: externalBeanId,
                peerId: peerId,
                linkedAtMs: linkedAtMs
            )
        }

        var peers: [String: PeerSyncCursor] = [:]
        peers.reserveCapacity(peersObj.count)
        for peerId in peersObj.keys.sorted() {
            guard let raw = peersObj[peerId] as? [String: Any] else {
                throw BeanSyncLinkStoreError.corruptedDocument("invalid peer entry \(peerId)")
            }
            let lastEventSeq = try optionalInt64(raw["lastEventSeq"], label: "lastEventSeq") ?? 0
            let lastBrewSeq = try optionalInt64(raw["lastBrewSeq"], label: "lastBrewSeq") ?? 0
            let lastSyncMs = try optionalInt64(raw["lastSyncMs"], label: "lastSyncMs") ?? 0
            let lastSyncSummary = try optionalString(raw["lastSyncSummary"], label: "lastSyncSummary") ?? ""

            var syncedShots: [String: PeerShotState] = [:]
            if let rawShots = raw["syncedShots"], !(rawShots is NSNull) {
                guard let shotsObj = rawShots as? [String: Any] else {
                    throw BeanSyncLinkStoreError.corruptedDocument("invalid syncedShots for \(peerId)")
                }
                syncedShots.reserveCapacity(shotsObj.count)
                for shotId in shotsObj.keys.sorted() {
                    guard let so = shotsObj[shotId] as? [String: Any] else {
                        throw BeanSyncLinkStoreError.corruptedDocument("invalid syncedShot \(shotId)")
                    }
                    let linkId = try optionalString(so["linkId"], label: "linkId") ?? ""
                    let syncedAtMs = try optionalInt64(so["syncedAtMs"], label: "syncedAtMs") ?? 0
                    let revertedPushed = try optionalBool(so["revertedPushed"], label: "revertedPushed") ?? false
                    let lastNotesUpdatedAtMs = try optionalInt64(so["lastNotesUpdatedAtMs"], label: "lastNotesUpdatedAtMs") ?? 0
                    syncedShots[shotId] = PeerShotState(
                        shotId: shotId,
                        linkId: linkId,
                        syncedAtMs: syncedAtMs,
                        revertedPushed: revertedPushed,
                        lastNotesUpdatedAtMs: lastNotesUpdatedAtMs
                    )
                }
            }

            var baselines: [String: PeerLinkBaseline] = [:]
            if let rawBaselines = raw["linkBaselines"], !(rawBaselines is NSNull) {
                guard let baselinesObj = rawBaselines as? [String: Any] else {
                    throw BeanSyncLinkStoreError.corruptedDocument("invalid linkBaselines for \(peerId)")
                }
                baselines.reserveCapacity(baselinesObj.count)
                for linkId in baselinesObj.keys.sorted() {
                    guard let bo = baselinesObj[linkId] as? [String: Any] else {
                        throw BeanSyncLinkStoreError.corruptedDocument("invalid baseline \(linkId)")
                    }
                    let eventIndex64 = try optionalInt64(bo["baselineEventIndex"], label: "baselineEventIndex") ?? 0
                    guard let eventIndex = Int(exactly: eventIndex64) else {
                        throw BeanSyncLinkStoreError.corruptedDocument("baselineEventIndex out of range")
                    }
                    let evIds = try optionalStringSet(bo["baselineEventIds"], label: "baselineEventIds")
                    let shotIds = try optionalStringSet(bo["baselineShotIds"], label: "baselineShotIds")
                    let linkedAtMs = try optionalInt64(bo["linkedAtMs"], label: "linkedAtMs") ?? 0
                    baselines[linkId] = PeerLinkBaseline(
                        linkId: linkId,
                        baselineEventIndex: eventIndex,
                        baselineEventIds: evIds,
                        baselineShotIds: shotIds,
                        linkedAtMs: linkedAtMs
                    )
                }
            }

            peers[peerId] = PeerSyncCursor(
                peerId: peerId,
                lastEventSeq: lastEventSeq,
                lastBrewSeq: lastBrewSeq,
                lastSyncMs: lastSyncMs,
                lastSyncSummary: lastSyncSummary,
                syncedShots: syncedShots,
                linkBaselines: baselines
            )
        }

        let serverEventSeq = try optionalInt64(payload["serverEventSeq"], label: "serverEventSeq") ?? 0
        let serverBrewSeq = try optionalInt64(payload["serverBrewSeq"], label: "serverBrewSeq") ?? 0

        return BeanSyncLinksSnapshot(
            links: links,
            peers: peers,
            serverEventSeq: serverEventSeq,
            serverBrewSeq: serverBrewSeq
        )
    }

    // MARK: - Private Helpers

    private func commit(_ next: BeanSyncLinksSnapshot) throws {
        guard next != state else { return }
        let data = try Self.encode(next)
        guard DurableFileStore.writeAtomicDurable(data: data, to: fileURL) else {
            throw BeanSyncLinkStoreError.persistenceFailed("atomic durable write failed for \(fileURL.lastPathComponent)")
        }
        state = next
    }

    private static func loadSnapshot(from fileURL: URL) throws -> BeanSyncLinksSnapshot {
        let data: Data?
        do {
            data = try DurableFileStore.readData(at: fileURL)
        } catch {
            throw BeanSyncLinkStoreError.corruptedDocument("unable to read \(fileURL.lastPathComponent): \(error)")
        }
        guard let data else {
            return BeanSyncLinksSnapshot()
        }
        return try decode(data)
    }

    private static func optionalString(_ raw: Any?, label: String) throws -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        do {
            return try StrictJSON.requireString(raw, label: label)
        } catch {
            throw BeanSyncLinkStoreError.corruptedDocument("invalid \(label)")
        }
    }

    private static func optionalInt64(_ raw: Any?, label: String) throws -> Int64? {
        do {
            return try StrictJSON.optionalExactInt64(raw, label: label)
        } catch {
            throw BeanSyncLinkStoreError.corruptedDocument("invalid \(label)")
        }
    }

    private static func optionalBool(_ raw: Any?, label: String) throws -> Bool? {
        do {
            return try StrictJSON.optionalExactBool(raw, label: label)
        } catch {
            throw BeanSyncLinkStoreError.corruptedDocument("invalid \(label)")
        }
    }

    private static func optionalStringSet(_ raw: Any?, label: String) throws -> Set<String> {
        guard let raw, !(raw is NSNull) else { return [] }
        guard let arr = raw as? [Any] else {
            throw BeanSyncLinkStoreError.corruptedDocument("invalid \(label) array")
        }
        var result = Set<String>()
        result.reserveCapacity(arr.count)
        for item in arr {
            let value = try optionalString(item, label: label)
            if let value, !value.isEmpty {
                result.insert(value)
            }
        }
        return result
    }
}
