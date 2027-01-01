import Foundation
import HoyiProtocol
import HoyiSession

// MARK: - Pure Deterministic CoffeeHub v1 Merge Engine

public struct CoffeeHubMergedLedgerResult: Equatable, Sendable {
    public let events: [CoffeeHubInventoryLedgerEvent]
    public let remainingMassMgByLot: [String: Int64]

    public init(events: [CoffeeHubInventoryLedgerEvent], remainingMassMgByLot: [String: Int64]) {
        self.events = events
        self.remainingMassMgByLot = remainingMassMgByLot
    }
}

/// Pure, commutative, associative merge primitives conforming 1:1 to `Contracts/coffee-hub-v1/`.
public enum CoffeeHubSyncMerge {
    // MARK: - Deterministic LWW Tie-Breaker

    /// Returns `true` if `lhs` strictly beats `rhs`:
    /// 1) Higher timestamp wins;
    /// 2) Lexicographically greater `deviceId` (UTF-16 order) wins;
    /// 3) Higher canonical JSON SHA-256 hex digest wins.
    public static func shouldPrefer(
        lhsTs: Int64,
        lhsDeviceId: String,
        lhsSha256: String,
        rhsTs: Int64,
        rhsDeviceId: String,
        rhsSha256: String
    ) -> Bool {
        if lhsTs != rhsTs {
            return lhsTs > rhsTs
        }
        if lhsDeviceId != rhsDeviceId {
            return rhsDeviceId.utf16.lexicographicallyPrecedes(lhsDeviceId.utf16)
        }
        return rhsSha256.utf16.lexicographicallyPrecedes(lhsSha256.utf16)
    }

    private struct FreezeTuple: Encodable, Equatable {
        let storageStatus: String
        let frozenSinceISO: String?
        let accumulatedFrozenDays: Int
    }

    // MARK: - BeanLot Per-Field LWW + Atomic `freezeState` + Tombstone Anti-Resurrection

    public static func mergeBeanLots(
        _ documents: [CoffeeHubBeansDeviceDocument]
    ) -> [CoffeeHubBeanLot] {
        struct Candidate {
            let deviceId: String
            let docUpdatedAtMs: Int64
            let lot: CoffeeHubBeanLot
        }

        var grouped: [String: [Candidate]] = [:]
        for doc in documents {
            for lot in doc.lots where !lot.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                grouped[lot.id, default: []].append(
                    Candidate(deviceId: doc.deviceId, docUpdatedAtMs: doc.updatedAtMs, lot: lot)
                )
            }
        }

        var mergedLots: [CoffeeHubBeanLot] = []
        mergedLots.reserveCapacity(grouped.count)

        for lotId in grouped.keys.sorted() {
            guard let candidates = grouped[lotId], !candidates.isEmpty else { continue }

            func pickField<Value: Encodable>(
                _ key: String,
                extract: (CoffeeHubBeanLot) -> Value
            ) -> (value: Value, clockTs: Int64?) {
                let anyExplicit = candidates.contains { $0.lot.fieldUpdatedAtMs[key] != nil }
                var best = candidates[0]
                var bestValue = extract(best.lot)
                var bestTs: Int64 = anyExplicit
                    ? (best.lot.fieldUpdatedAtMs[key] ?? -1)
                    : best.docUpdatedAtMs
                var bestSha = CoffeeHubSyncSpec.canonicalSha256Hex(bestValue)

                for cand in candidates.dropFirst() {
                    let candValue = extract(cand.lot)
                    let candTs: Int64 = anyExplicit
                        ? (cand.lot.fieldUpdatedAtMs[key] ?? -1)
                        : cand.docUpdatedAtMs
                    let candSha = CoffeeHubSyncSpec.canonicalSha256Hex(candValue)
                    if shouldPrefer(
                        lhsTs: candTs,
                        lhsDeviceId: cand.deviceId,
                        lhsSha256: candSha,
                        rhsTs: bestTs,
                        rhsDeviceId: best.deviceId,
                        rhsSha256: bestSha
                    ) {
                        best = cand
                        bestValue = candValue
                        bestTs = candTs
                        bestSha = candSha
                    }
                }
                return (bestValue, best.lot.fieldUpdatedAtMs[key])
            }

            var mergedClocks: [String: Int64] = [:]
            func mergeField<Value: Encodable>(
                _ key: String,
                extract: (CoffeeHubBeanLot) -> Value
            ) -> Value {
                let (val, ts) = pickField(key, extract: extract)
                if let ts {
                    mergedClocks[key] = ts
                }
                return val
            }

            let openHoyiBeanId = mergeField("openHoyiBeanId") { $0.openHoyiBeanId }
            let name = mergeField("name") { $0.name }
            let roaster = mergeField("roaster") { $0.roaster }
            let originCountry = mergeField("originCountry") { $0.originCountry }
            let region = mergeField("region") { $0.region }
            let farm = mergeField("farm") { $0.farm }
            let process = mergeField("process") { $0.process }
            let variety = mergeField("variety") { $0.variety }
            let altitude = mergeField("altitude") { $0.altitude }
            let blendComponents = mergeField("blendComponents") { $0.blendComponents }
            let roastLevel = mergeField("roastLevel") { $0.roastLevel }
            let roastDateISO = mergeField("roastDateISO") { $0.roastDateISO }
            let purchaseDateISO = mergeField("purchaseDateISO") { $0.purchaseDateISO }
            let openedDateISO = mergeField("openedDateISO") { $0.openedDateISO }
            let lotCode = mergeField("lotCode") { $0.lotCode }
            let restDays = mergeField("restDays") { $0.restDays }
            let peakDays = mergeField("peakDays") { $0.peakDays }

            // Atomic freezeState tuple governed exclusively by `fieldUpdatedAtMs["freezeState"]`.
            let freezeTuple = mergeField("freezeState") {
                FreezeTuple(
                    storageStatus: $0.storageStatus,
                    frozenSinceISO: $0.frozenSinceISO,
                    accumulatedFrozenDays: max(0, $0.accumulatedFrozenDays)
                )
            }

            let brewStyle = mergeField("brewStyle") { $0.brewStyle }
            let initialMassMg = mergeField("initialMassMg") { $0.initialMassMg }
            let priceCents = mergeField("priceCents") { $0.priceCents }
            let currency = mergeField("currency") { $0.currency }
            let flavorTags = mergeField("flavorTags") { $0.flavorTags }
            let notes = mergeField("notes") { $0.notes }
            let rating = mergeField("rating") { $0.rating }
            let pinned = mergeField("pinned") { $0.pinned }
            let photoAssetSha256s = mergeField("photoAssetSha256s") { $0.photoAssetSha256s }
            let defaultDoseMg = mergeField("defaultDoseMg") { $0.defaultDoseMg }
            let lastGrind = mergeField("lastGrind") { $0.lastGrind }
            let defaultOpenHoyiCurveId = mergeField("defaultOpenHoyiCurveId") { $0.defaultOpenHoyiCurveId }
            let sourceKind = mergeField("sourceKind") { $0.sourceKind }
            let greenBeanLotId = mergeField("greenBeanLotId") { $0.greenBeanLotId }
            let legacyBeanShelfId = mergeField("legacyBeanShelfId") { $0.legacyBeanShelfId }

            let createdAtMs = candidates.map(\.lot.createdAtMs).min() ?? 0

            // Soft-delete tombstone anti-resurrection rule.
            let (deletedAtMs, deletedClockTs) = resolveTombstone(
                candidates: candidates.map { cand in
                    (
                        deletedAtMs: cand.lot.deletedAtMs,
                        fieldClockTs: cand.lot.fieldUpdatedAtMs["deletedAtMs"],
                        deviceId: cand.deviceId
                    )
                }
            )
            if let deletedClockTs {
                mergedClocks["deletedAtMs"] = deletedClockTs
            }

            mergedLots.append(CoffeeHubBeanLot(
                id: lotId,
                openHoyiBeanId: openHoyiBeanId,
                name: name,
                roaster: roaster,
                originCountry: originCountry,
                region: region,
                farm: farm,
                process: process,
                variety: variety,
                altitude: altitude,
                blendComponents: blendComponents,
                roastLevel: roastLevel,
                roastDateISO: roastDateISO,
                purchaseDateISO: purchaseDateISO,
                openedDateISO: openedDateISO,
                lotCode: lotCode,
                restDays: restDays,
                peakDays: peakDays,
                storageStatus: freezeTuple.storageStatus,
                frozenSinceISO: freezeTuple.frozenSinceISO,
                accumulatedFrozenDays: freezeTuple.accumulatedFrozenDays,
                brewStyle: brewStyle,
                initialMassMg: initialMassMg,
                priceCents: priceCents,
                currency: currency,
                flavorTags: flavorTags,
                notes: notes,
                rating: rating,
                pinned: pinned,
                photoAssetSha256s: photoAssetSha256s,
                defaultDoseMg: defaultDoseMg,
                lastGrind: lastGrind,
                defaultOpenHoyiCurveId: defaultOpenHoyiCurveId,
                sourceKind: sourceKind,
                greenBeanLotId: greenBeanLotId,
                legacyBeanShelfId: legacyBeanShelfId,
                fieldUpdatedAtMs: mergedClocks,
                createdAtMs: createdAtMs,
                deletedAtMs: deletedAtMs
            ))
        }

        return mergedLots
    }

    // MARK: - BeanLabMeasurement Record-Level LWW + Tombstone Anti-Resurrection

    public static func mergeMeasurements(
        _ documents: [CoffeeHubMeasurementsDeviceDocument]
    ) -> [CoffeeHubBeanLabMeasurement] {
        mergeRecordLWW(
            items: documents.flatMap { doc in
                doc.measurements.map { (deviceId: doc.deviceId, record: $0) }
            },
            id: \.id,
            updatedAtMs: \.updatedAtMs,
            deletedAtMs: \.deletedAtMs
        )
    }

    public static func openHoyiCompatAgtronByLot(
        from measurements: [CoffeeHubBeanLabMeasurement]
    ) -> [String: Int] {
        var bestByLot: [String: CoffeeHubBeanLabMeasurement] = [:]
        for meas in measurements where meas.deletedAtMs == nil {
            guard meas.openHoyiCompatAgtron != nil else { continue }
            if let existing = bestByLot[meas.beanLotId] {
                if meas.measuredAtMs > existing.measuredAtMs
                    || (meas.measuredAtMs == existing.measuredAtMs && meas.updatedAtMs > existing.updatedAtMs)
                    || (meas.measuredAtMs == existing.measuredAtMs && meas.updatedAtMs == existing.updatedAtMs && meas.id < existing.id) {
                    bestByLot[meas.beanLotId] = meas
                }
            } else {
                bestByLot[meas.beanLotId] = meas
            }
        }
        var out: [String: Int] = [:]
        for (lotId, meas) in bestByLot {
            if let agtron = meas.openHoyiCompatAgtron {
                out[lotId] = agtron
            }
        }
        return out
    }

    // MARK: - RoastRecord Record-Level LWW + Tombstone Anti-Resurrection

    public static func mergeRoasts(
        _ documents: [CoffeeHubRoastsDeviceDocument]
    ) -> [CoffeeHubRoastRecord] {
        mergeRecordLWW(
            items: documents.flatMap { doc in
                doc.roasts.map { (deviceId: doc.deviceId, record: $0) }
            },
            id: \.id,
            updatedAtMs: \.updatedAtMs,
            deletedAtMs: \.deletedAtMs
        )
    }

    // MARK: - InventoryLedgerEvent Anti-Double-Deduction Union + Positive-First Replay

    public static func mergeLedger(
        _ documents: [CoffeeHubLedgerDeviceDocument]
    ) -> CoffeeHubMergedLedgerResult {
        struct Entry {
            let deviceId: String
            let event: CoffeeHubInventoryLedgerEvent
            let sha256: String
        }

        var uniqueById: [String: Entry] = [:]
        for doc in documents {
            for ev in doc.events where !ev.eventId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let candidate = Entry(
                    deviceId: doc.deviceId,
                    event: ev,
                    sha256: CoffeeHubSyncSpec.canonicalSha256Hex(ev)
                )
                if let existing = uniqueById[ev.eventId] {
                    // Duplicate eventId tie-break: lower occurredAtMs, then greater deviceId, then higher sha256.
                    let preferCandidate: Bool
                    if candidate.event.occurredAtMs != existing.event.occurredAtMs {
                        preferCandidate = candidate.event.occurredAtMs < existing.event.occurredAtMs
                    } else if candidate.deviceId != existing.deviceId {
                        preferCandidate = existing.deviceId.utf16.lexicographicallyPrecedes(candidate.deviceId.utf16)
                    } else {
                        preferCandidate = existing.sha256.utf16.lexicographicallyPrecedes(candidate.sha256.utf16)
                    }
                    if preferCandidate {
                        uniqueById[ev.eventId] = candidate
                    }
                } else {
                    uniqueById[ev.eventId] = candidate
                }
            }
        }

        let orderedEvents = uniqueById.values.map(\.event).sorted { lhs, rhs in
            if lhs.occurredAtMs != rhs.occurredAtMs {
                return lhs.occurredAtMs < rhs.occurredAtMs
            }
            let lPos = lhs.deltaMg > 0 ? 0 : 1
            let rPos = rhs.deltaMg > 0 ? 0 : 1
            if lPos != rPos {
                return lPos < rPos
            }
            return lhs.eventId.utf8.lexicographicallyPrecedes(rhs.eventId.utf8)
        }

        var balances: [String: Int64] = [:]
        for ev in orderedEvents {
            let current = balances[ev.beanLotId] ?? 0
            let (sum, overflow) = current.addingReportingOverflow(ev.deltaMg)
            if overflow {
                balances[ev.beanLotId] = ev.deltaMg > 0 ? Int64.max : 0
            } else {
                balances[ev.beanLotId] = max(0, sum)
            }
        }

        return CoffeeHubMergedLedgerResult(
            events: orderedEvents,
            remainingMassMgByLot: balances
        )
    }

    // MARK: - BrewOverlay Per-Field LWW + `brewDeletedAtMs` Anti-Resurrection

    public static func mergeBrewOverlays(
        _ documents: [CoffeeHubBrewOverlaysDeviceDocument]
    ) -> [CoffeeHubBrewOverlay] {
        struct Candidate {
            let deviceId: String
            let docUpdatedAtMs: Int64
            let overlay: CoffeeHubBrewOverlay
        }

        var grouped: [String: [Candidate]] = [:]
        for doc in documents {
            for overlay in doc.overlays where !overlay.brewId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                grouped[overlay.brewId, default: []].append(
                    Candidate(deviceId: doc.deviceId, docUpdatedAtMs: doc.updatedAtMs, overlay: overlay)
                )
            }
        }

        var mergedOverlays: [CoffeeHubBrewOverlay] = []
        mergedOverlays.reserveCapacity(grouped.count)

        for brewId in grouped.keys.sorted() {
            guard let candidates = grouped[brewId], !candidates.isEmpty else { continue }
            var mergedClocks: [String: Int64] = [:]

            func mergeOptionalField<Value: Encodable>(
                _ key: String,
                extract: (CoffeeHubBrewOverlay) -> Value?
            ) -> Value? {
                let explicitCandidates = candidates.filter { $0.overlay.fieldUpdatedAtMs[key] != nil }
                if !explicitCandidates.isEmpty {
                    var best = explicitCandidates[0]
                    var bestVal = extract(best.overlay)
                    var bestTs = best.overlay.fieldUpdatedAtMs[key] ?? -1
                    var bestSha = CoffeeHubSyncSpec.canonicalSha256Hex(bestVal)
                    for cand in explicitCandidates.dropFirst() {
                        let candVal = extract(cand.overlay)
                        let candTs = cand.overlay.fieldUpdatedAtMs[key] ?? -1
                        let candSha = CoffeeHubSyncSpec.canonicalSha256Hex(candVal)
                        if shouldPrefer(
                            lhsTs: candTs,
                            lhsDeviceId: cand.deviceId,
                            lhsSha256: candSha,
                            rhsTs: bestTs,
                            rhsDeviceId: best.deviceId,
                            rhsSha256: bestSha
                        ) {
                            best = cand
                            bestVal = candVal
                            bestTs = candTs
                            bestSha = candSha
                        }
                    }
                    if let ts = best.overlay.fieldUpdatedAtMs[key] {
                        mergedClocks[key] = ts
                    }
                    return bestVal
                }

                // Fallback when no peer recorded a field clock for `key`: preserve non-nil if any exists.
                let nonNilCandidates = candidates.filter { extract($0.overlay) != nil }
                guard var best = nonNilCandidates.first else { return nil }
                var bestVal = extract(best.overlay)
                var bestSha = CoffeeHubSyncSpec.canonicalSha256Hex(bestVal)
                for cand in nonNilCandidates.dropFirst() {
                    let candVal = extract(cand.overlay)
                    let candSha = CoffeeHubSyncSpec.canonicalSha256Hex(candVal)
                    if shouldPrefer(
                        lhsTs: cand.docUpdatedAtMs,
                        lhsDeviceId: cand.deviceId,
                        lhsSha256: candSha,
                        rhsTs: best.docUpdatedAtMs,
                        rhsDeviceId: best.deviceId,
                        rhsSha256: bestSha
                    ) {
                        best = cand
                        bestVal = candVal
                        bestSha = candSha
                    }
                }
                return bestVal
            }

            let aiShortReview = mergeOptionalField("aiShortReview") { $0.aiShortReview }
            let beanLotIdOverride = mergeOptionalField("beanLotIdOverride") { $0.beanLotIdOverride }
            let doseMgOverride = mergeOptionalField("doseMgOverride") { $0.doseMgOverride }
            let yieldMgOverride = mergeOptionalField("yieldMgOverride") { $0.yieldMgOverride }
            let grindSettingOverride = mergeOptionalField("grindSettingOverride") { $0.grindSettingOverride }
            let waterTempCOverride = mergeOptionalField("waterTempCOverride") { $0.waterTempCOverride }
            let rating = mergeOptionalField("rating") { $0.rating }
            let tasteNotes = mergeOptionalField("tasteNotes") { $0.tasteNotes }
            let nextAdjustment = mergeOptionalField("nextAdjustment") { $0.nextAdjustment }
            let curveExpectation = mergeOptionalField("curveExpectation") { $0.curveExpectation }

            let (brewDeletedAtMs, deletedClockTs) = resolveTombstone(
                candidates: candidates.map { cand in
                    (
                        deletedAtMs: cand.overlay.brewDeletedAtMs,
                        fieldClockTs: cand.overlay.fieldUpdatedAtMs["brewDeletedAtMs"],
                        deviceId: cand.deviceId
                    )
                }
            )
            if let deletedClockTs {
                mergedClocks["brewDeletedAtMs"] = deletedClockTs
            }

            mergedOverlays.append(CoffeeHubBrewOverlay(
                brewId: brewId,
                aiShortReview: aiShortReview,
                beanLotIdOverride: beanLotIdOverride,
                doseMgOverride: doseMgOverride,
                yieldMgOverride: yieldMgOverride,
                grindSettingOverride: grindSettingOverride,
                waterTempCOverride: waterTempCOverride,
                rating: rating,
                tasteNotes: tasteNotes,
                nextAdjustment: nextAdjustment,
                curveExpectation: curveExpectation,
                brewDeletedAtMs: brewDeletedAtMs,
                fieldUpdatedAtMs: mergedClocks
            ))
        }

        return mergedOverlays
    }

    public static func visibleBrewIds(
        brews: [CoffeeHubBrewRecord],
        overlays: [CoffeeHubBrewOverlay]
    ) -> [String] {
        let deletedIds = Set(overlays.compactMap { $0.brewDeletedAtMs != nil ? $0.brewId : nil })
        return Set(brews.map(\.brewId))
            .filter { !deletedIds.contains($0) }
            .sorted()
    }

    // MARK: - SharedAiProviderProfile Merge (Built-in Protection + Independent `keyRevision`)

    public static func mergeAiProfiles(
        _ documents: [CoffeeHubAiProfilesDeviceDocument]
    ) -> [CoffeeHubSharedAiProviderProfile] {
        struct Candidate {
            let deviceId: String
            let profile: CoffeeHubSharedAiProviderProfile
            let sha256: String
        }

        var grouped: [String: [Candidate]] = [:]
        for doc in documents {
            for profile in doc.profiles where CoffeeHubSyncSpec.isValidProfileId(profile.id) {
                grouped[profile.id, default: []].append(
                    Candidate(
                        deviceId: doc.deviceId,
                        profile: profile,
                        sha256: CoffeeHubSyncSpec.canonicalSha256Hex(profile)
                    )
                )
            }
        }

        var mergedProfiles: [CoffeeHubSharedAiProviderProfile] = []
        mergedProfiles.reserveCapacity(grouped.count)

        for profileId in grouped.keys.sorted() {
            guard let candidates = grouped[profileId], !candidates.isEmpty else { continue }

            let isBuiltIn = (profileId == CoffeeHubSyncSpec.builtInDeepSeekProfileId)
                || candidates.contains(where: { $0.profile.isBuiltInDefault })

            // 1. Metadata winner (with built-in protection & tombstone anti-resurrection for custom profiles).
            var winner: CoffeeHubSharedAiProviderProfile
            if isBuiltIn {
                var best = candidates[0]
                for cand in candidates.dropFirst() {
                    if shouldPrefer(
                        lhsTs: cand.profile.updatedAtMs,
                        lhsDeviceId: cand.deviceId,
                        lhsSha256: cand.sha256,
                        rhsTs: best.profile.updatedAtMs,
                        rhsDeviceId: best.deviceId,
                        rhsSha256: best.sha256
                    ) {
                        best = cand
                    }
                }
                winner = best.profile
                winner.isBuiltInDefault = true
                winner.deletedAtMs = nil
            } else {
                let tombstones = candidates.filter { $0.profile.deletedAtMs != nil }
                let nonDeleted = candidates.filter { $0.profile.deletedAtMs == nil }

                var bestTomb: Candidate?
                for cand in tombstones {
                    guard let existing = bestTomb else {
                        bestTomb = cand
                        continue
                    }
                    let candClock = max(cand.profile.deletedAtMs ?? 0, cand.profile.updatedAtMs)
                    let existClock = max(existing.profile.deletedAtMs ?? 0, existing.profile.updatedAtMs)
                    if shouldPrefer(
                        lhsTs: candClock,
                        lhsDeviceId: cand.deviceId,
                        lhsSha256: cand.sha256,
                        rhsTs: existClock,
                        rhsDeviceId: existing.deviceId,
                        rhsSha256: existing.sha256
                    ) {
                        bestTomb = cand
                    }
                }

                var bestAlive: Candidate?
                for cand in nonDeleted {
                    guard let existing = bestAlive else {
                        bestAlive = cand
                        continue
                    }
                    if shouldPrefer(
                        lhsTs: cand.profile.updatedAtMs,
                        lhsDeviceId: cand.deviceId,
                        lhsSha256: cand.sha256,
                        rhsTs: existing.profile.updatedAtMs,
                        rhsDeviceId: existing.deviceId,
                        rhsSha256: existing.sha256
                    ) {
                        bestAlive = cand
                    }
                }

                if let tomb = bestTomb {
                    let tombTs = tomb.profile.deletedAtMs ?? tomb.profile.updatedAtMs
                    if let alive = bestAlive, alive.profile.updatedAtMs > tombTs {
                        winner = alive.profile
                        winner.deletedAtMs = nil
                    } else {
                        winner = tomb.profile
                    }
                } else if let alive = bestAlive {
                    winner = alive.profile
                } else {
                    continue
                }
            }

            // 2. Independent `(keyRevision, keyUpdatedAtMs)` tracking regardless of metadata winner.
            var bestKey = candidates[0]
            for cand in candidates.dropFirst() {
                if shouldPrefer(
                    lhsTs: cand.profile.keyUpdatedAtMs,
                    lhsDeviceId: cand.deviceId,
                    lhsSha256: cand.profile.keyRevision,
                    rhsTs: bestKey.profile.keyUpdatedAtMs,
                    rhsDeviceId: bestKey.deviceId,
                    rhsSha256: bestKey.profile.keyRevision
                ) {
                    bestKey = cand
                }
            }
            winner.keyRevision = bestKey.profile.keyRevision
            winner.keyUpdatedAtMs = bestKey.profile.keyUpdatedAtMs

            mergedProfiles.append(winner)
        }

        return mergedProfiles
    }

    // MARK: - Internal Shared Merge Helpers

    private static func resolveTombstone(
        candidates: [(deletedAtMs: Int64?, fieldClockTs: Int64?, deviceId: String)]
    ) -> (deletedAtMs: Int64?, fieldClockTs: Int64?) {
        var bestTomb: (deletedAtMs: Int64, clock: Int64, deviceId: String)?
        var bestRestore: (clock: Int64, deviceId: String)?

        for cand in candidates {
            if let del = cand.deletedAtMs {
                let clock = max(del, cand.fieldClockTs ?? 0)
                if let existing = bestTomb {
                    let prefer: Bool
                    if clock != existing.clock {
                        prefer = clock > existing.clock
                    } else if del != existing.deletedAtMs {
                        prefer = del > existing.deletedAtMs
                    } else {
                        prefer = existing.deviceId.utf16.lexicographicallyPrecedes(cand.deviceId.utf16)
                    }
                    if prefer {
                        bestTomb = (del, clock, cand.deviceId)
                    }
                } else {
                    bestTomb = (del, clock, cand.deviceId)
                }
            } else if let explicitRestoreClock = cand.fieldClockTs {
                if let existing = bestRestore {
                    let prefer: Bool
                    if explicitRestoreClock != existing.clock {
                        prefer = explicitRestoreClock > existing.clock
                    } else {
                        prefer = existing.deviceId.utf16.lexicographicallyPrecedes(cand.deviceId.utf16)
                    }
                    if prefer {
                        bestRestore = (explicitRestoreClock, cand.deviceId)
                    }
                } else {
                    bestRestore = (explicitRestoreClock, cand.deviceId)
                }
            }
        }

        if let tomb = bestTomb {
            if let restore = bestRestore {
                let restoreWins = restore.clock > tomb.clock
                    || (restore.clock == tomb.clock
                        && tomb.deviceId.utf16.lexicographicallyPrecedes(restore.deviceId.utf16))
                if restoreWins {
                    return (nil, restore.clock)
                }
            }
            return (tomb.deletedAtMs, tomb.clock)
        }
        if let restore = bestRestore {
            return (nil, restore.clock)
        }
        return (nil, nil)
    }

    private struct RecordCandidate<Record> {
        let deviceId: String
        let record: Record
        let sha256: String
    }

    private static func mergeRecordLWW<Record: Encodable & Equatable>(
        items: [(deviceId: String, record: Record)],
        id: (Record) -> String,
        updatedAtMs: (Record) -> Int64,
        deletedAtMs: (Record) -> Int64?
    ) -> [Record] {
        var grouped: [String: [RecordCandidate<Record>]] = [:]
        for item in items {
            let key = id(item.record)
            guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            grouped[key, default: []].append(
                RecordCandidate(
                    deviceId: item.deviceId,
                    record: item.record,
                    sha256: CoffeeHubSyncSpec.canonicalSha256Hex(item.record)
                )
            )
        }

        var results: [Record] = []
        results.reserveCapacity(grouped.count)

        for key in grouped.keys.sorted() {
            guard let candidates = grouped[key], !candidates.isEmpty else { continue }
            let tombstones = candidates.filter { deletedAtMs($0.record) != nil }
            let alive = candidates.filter { deletedAtMs($0.record) == nil }

            var bestTomb: RecordCandidate<Record>?
            for cand in tombstones {
                guard let existing = bestTomb else {
                    bestTomb = cand
                    continue
                }
                let candClock = max(deletedAtMs(cand.record) ?? 0, updatedAtMs(cand.record))
                let existClock = max(deletedAtMs(existing.record) ?? 0, updatedAtMs(existing.record))
                if shouldPrefer(
                    lhsTs: candClock,
                    lhsDeviceId: cand.deviceId,
                    lhsSha256: cand.sha256,
                    rhsTs: existClock,
                    rhsDeviceId: existing.deviceId,
                    rhsSha256: existing.sha256
                ) {
                    bestTomb = cand
                }
            }

            var bestAlive: RecordCandidate<Record>?
            for cand in alive {
                guard let existing = bestAlive else {
                    bestAlive = cand
                    continue
                }
                if shouldPrefer(
                    lhsTs: updatedAtMs(cand.record),
                    lhsDeviceId: cand.deviceId,
                    lhsSha256: cand.sha256,
                    rhsTs: updatedAtMs(existing.record),
                    rhsDeviceId: existing.deviceId,
                    rhsSha256: existing.sha256
                ) {
                    bestAlive = cand
                }
            }

            if let tomb = bestTomb {
                let tombTs = deletedAtMs(tomb.record) ?? updatedAtMs(tomb.record)
                if let aliveCand = bestAlive, updatedAtMs(aliveCand.record) > tombTs {
                    results.append(aliveCand.record)
                } else {
                    results.append(tomb.record)
                }
            } else if let aliveCand = bestAlive {
                results.append(aliveCand.record)
            }
        }

        return results
    }
}

// MARK: - CoffeeHubBridgeEngine Actor

/// Full bidirectional sync engine bridging OpenHOYI's local `HoyiData` stores with the
/// shared `coffee-hub/v1/` contract inside the paid private-scope iCloud Ubiquity Container.
///
/// Guarantees:
/// - Strictly refuses `.mock` sandbox (`CoffeeHubBridgeError.mockSandboxForbidden`).
/// - Strictly pauses while `isShotActiveOrUnsettled() == true` (`CoffeeHubBridgeError.shotActiveOrUnsettled`).
/// - Fails closed without overwriting `manifest.json` when `.manifest.json.icloud` is evicted and unmaterialized.
/// - Quarantines corrupt JSON, symlinks, unknown schemas, and secret-key-leaking peer files without
///   wiping local data or other valid peers.
/// - Projects `BeanLot.id == batchId` 1:1 while preserving `openHoyiBeanId`, `openedDateISO`, `lotCode`,
///   `legacyBeanShelfId` (populated from `BeanSyncLinkStore` `bs:<id>`), and freeze-paused aging.
/// - Performs first-sync `legacyBeanShelfId` deduplication without double-init or double-deduct.
/// - Writes immutable `brews/<brewId>.json` strictly write-once AND ONLY for settled shots.
/// - Publishes mutable `brew_overlays.json` (`aiShortReview`, `curveExpectation`, edits, `brewDeletedAtMs`).
/// - Emits `CoffeeHubRemoteAiProfileChangeSignal` whenever remote `keyRevision` or `baseURL` changes
///   so `HoyiAI.AiKeyStore` rotates `credentialEpoch` and invalidates `ShotReviewPreferences` Grant v2.
public actor CoffeeHubBridgeEngine {
    public let sandbox: StorageSandbox
    public let deviceId: String
    public let transport: any CoffeeHubContainerTransport
    private let aiProfileBridge: (any CoffeeHubAiProfileSyncBridge)?
    private let nowMs: @Sendable () -> Int64

    public init(
        sandbox: StorageSandbox,
        deviceId: String,
        transport: any CoffeeHubContainerTransport,
        aiProfileBridge: (any CoffeeHubAiProfileSyncBridge)? = nil,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.sandbox = sandbox
        self.deviceId = deviceId
        self.transport = transport
        self.aiProfileBridge = aiProfileBridge
        self.nowMs = nowMs
    }

    /// Executes one full bidirectional `coffee-hub/v1/` bridge sync cycle.
    ///
    /// - Parameters:
    ///   - isShotActiveOrUnsettled: Returns `true` during any active extraction or pending `PostStopDripObserver` window.
    ///   - unsettledShotIds: Optional explicit set of shot IDs still awaiting drip-settle final weight;
    ///     such shots are never published to write-once `brews/<brewId>.json`.
    public func synchronize(
        isShotActiveOrUnsettled: @Sendable () -> Bool = { false },
        unsettledShotIds: Set<String> = []
    ) async throws -> CoffeeHubSyncOutcome {
        guard sandbox.mode == .live else {
            throw CoffeeHubBridgeError.mockSandboxForbidden
        }
        guard CoffeeHubSyncSpec.isValidDeviceId(deviceId) else {
            throw CoffeeHubBridgeError.invalidDeviceId(deviceId)
        }
        guard !isShotActiveOrUnsettled() else {
            throw CoffeeHubBridgeError.shotActiveOrUnsettled
        }

        try sandbox.prepareDirectories()
        let syncTimestampMs = max(0, nowMs())

        let rootPrefix = CoffeeHubSyncSpec.containerSubpath
        let manifestRelPath = "\(rootPrefix)/\(CoffeeHubSyncSpec.manifestFileName)"
        let devicesRelPath = "\(rootPrefix)/\(CoffeeHubSyncSpec.devicesDirectoryName)"
        let brewsRelPath = "\(rootPrefix)/\(CoffeeHubSyncSpec.brewsDirectoryName)"
        let ownDeviceRelPath = "\(devicesRelPath)/\(deviceId)"

        // 1. Fail-closed manifest verification BEFORE any writes or mutations.
        let manifestExists: Bool
        switch try await transport.readFile(relativePath: manifestRelPath, maxBytes: CoffeeHubSyncSpec.maxJsonFileBytes) {
        case .pendingDownload:
            throw CoffeeHubBridgeError.manifestEvictedPendingDownload
        case .data(let manifestData):
            let manifest: CoffeeHubManifest
            do {
                manifest = try JSONDecoder().decode(CoffeeHubManifest.self, from: manifestData)
            } catch {
                throw CoffeeHubBridgeError.corruptedManifest("failed to decode manifest.json")
            }
            guard manifest.format == CoffeeHubSyncSpec.format else {
                throw CoffeeHubBridgeError.corruptedManifest("unexpected manifest format \(manifest.format)")
            }
            guard manifest.schemaVersion == CoffeeHubSyncSpec.schemaVersion else {
                throw CoffeeHubBridgeError.unsupportedSchemaVersion(manifest.schemaVersion)
            }
            manifestExists = true
        case .missing:
            manifestExists = false
        }

        // 2. Discover and safely read remote peer snapshots + immutable brews (quarantining corrupt/symlink/secret peers).
        var quarantined: [CoffeeHubQuarantinedPeer] = []
        var pendingCloudDownloads = 0

        var peerBeansDocs: [CoffeeHubBeansDeviceDocument] = []
        var peerLedgerDocs: [CoffeeHubLedgerDeviceDocument] = []
        var peerMeasurementDocs: [CoffeeHubMeasurementsDeviceDocument] = []
        var peerRoastDocs: [CoffeeHubRoastsDeviceDocument] = []
        var peerOverlayDocs: [CoffeeHubBrewOverlaysDeviceDocument] = []
        var peerAiProfileDocs: [CoffeeHubAiProfilesDeviceDocument] = []

        let deviceEntries: [CoffeeHubDirectoryEntry]
        do {
            deviceEntries = try await transport.listEntries(in: devicesRelPath)
        } catch CoffeeHubBridgeError.symlinkDetected(let name) {
            throw CoffeeHubBridgeError.symlinkDetected(name)
        }

        var peerCount = 0
        var scannedDeviceCount = 0
        for entry in deviceEntries {
            let peerId = entry.logicalName
            if peerId == deviceId { continue }
            scannedDeviceCount += 1
            if scannedDeviceCount > CoffeeHubSyncSpec.maxDeviceDirectories { break }

            guard CoffeeHubSyncSpec.isValidDeviceId(peerId) else {
                quarantined.append(CoffeeHubQuarantinedPeer(
                    peerId: peerId,
                    relativePath: entry.relativePath,
                    reason: .invalidDeviceId,
                    detail: "invalid peer deviceId"
                ))
                continue
            }

            // Check symlink on peer directory itself before descending.
            do {
                _ = try await transport.listEntries(in: entry.relativePath)
            } catch CoffeeHubBridgeError.symlinkDetected(let detail) {
                quarantined.append(CoffeeHubQuarantinedPeer(
                    peerId: peerId,
                    relativePath: entry.relativePath,
                    reason: .symlinkDetected,
                    detail: detail
                ))
                continue
            } catch {
                continue
            }

            guard entry.isDirectory else { continue }
            peerCount += 1

            if let doc: CoffeeHubBeansDeviceDocument = await readPeerSnapshot(
                peerId: peerId,
                relativePath: "\(entry.relativePath)/\(CoffeeHubSyncSpec.beansFileName)",
                checkSecrets: false,
                quarantined: &quarantined,
                pendingCounter: &pendingCloudDownloads,
                extractHeader: { ($0.format, $0.schemaVersion) }
            ) {
                peerBeansDocs.append(doc)
            }

            if let doc: CoffeeHubLedgerDeviceDocument = await readPeerSnapshot(
                peerId: peerId,
                relativePath: "\(entry.relativePath)/\(CoffeeHubSyncSpec.ledgerFileName)",
                checkSecrets: false,
                quarantined: &quarantined,
                pendingCounter: &pendingCloudDownloads,
                extractHeader: { ($0.format, $0.schemaVersion) }
            ) {
                peerLedgerDocs.append(doc)
            }

            if let doc: CoffeeHubMeasurementsDeviceDocument = await readPeerSnapshot(
                peerId: peerId,
                relativePath: "\(entry.relativePath)/\(CoffeeHubSyncSpec.measurementsFileName)",
                checkSecrets: false,
                quarantined: &quarantined,
                pendingCounter: &pendingCloudDownloads,
                extractHeader: { ($0.format, $0.schemaVersion) }
            ) {
                peerMeasurementDocs.append(doc)
            }

            if let doc: CoffeeHubRoastsDeviceDocument = await readPeerSnapshot(
                peerId: peerId,
                relativePath: "\(entry.relativePath)/\(CoffeeHubSyncSpec.roastsFileName)",
                checkSecrets: false,
                quarantined: &quarantined,
                pendingCounter: &pendingCloudDownloads,
                extractHeader: { ($0.format, $0.schemaVersion) }
            ) {
                peerRoastDocs.append(doc)
            }

            if let doc: CoffeeHubBrewOverlaysDeviceDocument = await readPeerSnapshot(
                peerId: peerId,
                relativePath: "\(entry.relativePath)/\(CoffeeHubSyncSpec.brewOverlaysFileName)",
                checkSecrets: false,
                quarantined: &quarantined,
                pendingCounter: &pendingCloudDownloads,
                extractHeader: { ($0.format, $0.schemaVersion) }
            ) {
                peerOverlayDocs.append(doc)
            }

            if let doc: CoffeeHubAiProfilesDeviceDocument = await readPeerSnapshot(
                peerId: peerId,
                relativePath: "\(entry.relativePath)/\(CoffeeHubSyncSpec.aiProfilesFileName)",
                checkSecrets: true,
                quarantined: &quarantined,
                pendingCounter: &pendingCloudDownloads,
                extractHeader: { ($0.format, $0.schemaVersion) }
            ) {
                peerAiProfileDocs.append(doc)
            }
        }

        // Read existing immutable brews/<brewId>.json shards.
        var remoteBrewsById: [String: CoffeeHubBrewRecord] = [:]
        let brewEntries = (try? await transport.listEntries(in: brewsRelPath)) ?? []
        var brewReadCount = 0
        for entry in brewEntries where entry.logicalName.hasSuffix(".json") {
            let brewId = String(entry.logicalName.dropLast(".json".count))
            guard CoffeeHubSyncSpec.isValidBrewId(brewId) else { continue }
            brewReadCount += 1
            if brewReadCount > CoffeeHubSyncSpec.maxBrewShards { break }
            do {
                let outcome = try await transport.readFile(
                    relativePath: entry.relativePath,
                    maxBytes: CoffeeHubSyncSpec.maxJsonFileBytes
                )
                switch outcome {
                case .data(let data):
                    if let record = try? JSONDecoder().decode(CoffeeHubBrewRecord.self, from: data),
                       record.brewId == brewId {
                        remoteBrewsById[brewId] = record
                    } else {
                        quarantined.append(CoffeeHubQuarantinedPeer(
                            peerId: "brews",
                            relativePath: entry.relativePath,
                            reason: .corruptJSON,
                            detail: "corrupt brew shard \(brewId)"
                        ))
                    }
                case .missing:
                    break
                case .pendingDownload:
                    pendingCloudDownloads += 1
                }
            } catch CoffeeHubBridgeError.symlinkDetected(let detail) {
                quarantined.append(CoffeeHubQuarantinedPeer(
                    peerId: "brews",
                    relativePath: entry.relativePath,
                    reason: .symlinkDetected,
                    detail: detail
                ))
            } catch {
                quarantined.append(CoffeeHubQuarantinedPeer(
                    peerId: "brews",
                    relativePath: entry.relativePath,
                    reason: .corruptJSON,
                    detail: error.localizedDescription
                ))
            }
        }

        // 3. Capture local OpenHOYI stores and build own CoffeeHub v1 device documents
        //    with first-sync `legacyBeanShelfId` deduplication.
        let cacheStore = try CoffeeHubLabRoastCacheStore(sandbox: sandbox)
        let previousCache = await cacheStore.snapshot()

        let remoteLotsPreMerged = CoffeeHubSyncMerge.mergeBeanLots(peerBeansDocs)
        var remoteLotIdByLegacyId: [String: String] = [:]
        for lot in remoteLotsPreMerged {
            if let legacy = lot.legacyBeanShelfId?.trimmingCharacters(in: .whitespacesAndNewlines),
               !legacy.isEmpty,
               remoteLotIdByLegacyId[legacy] == nil {
                remoteLotIdByLegacyId[legacy] = lot.id
            }
        }
        var remoteInitializedLotIds = Set<String>()
        for doc in peerLedgerDocs {
            for ev in doc.events {
                if ev.kind == "initial"
                    || ev.eventId.hasPrefix("init:")
                    || ev.eventId.hasSuffix(":init") {
                    remoteInitializedLotIds.insert(ev.beanLotId)
                }
            }
        }

        let localCapture = try await captureLocalSnapshot(
            previousCache: previousCache,
            remoteLotIdByLegacyId: remoteLotIdByLegacyId,
            remoteInitializedLotIds: remoteInitializedLotIds,
            unsettledShotIds: unsettledShotIds,
            syncTimestampMs: syncTimestampMs
        )

        guard !isShotActiveOrUnsettled() else {
            throw CoffeeHubBridgeError.shotActiveOrUnsettled
        }

        // 4. Publish container structure, manifest (if new), write-once settled brews, and own device snapshots.
        try await transport.ensureDirectory(relativePath: rootPrefix)
        try await transport.ensureDirectory(relativePath: devicesRelPath)
        try await transport.ensureDirectory(relativePath: brewsRelPath)
        try await transport.ensureDirectory(relativePath: ownDeviceRelPath)

        if !manifestExists {
            let manifest = CoffeeHubManifest(
                updatedAtMs: syncTimestampMs,
                updatedByDeviceId: deviceId
            )
            let manifestBytes = try CoffeeHubSyncSpec.canonicalEncodedData(manifest, pretty: true)
            try await transport.writeFileAtomic(manifestBytes, relativePath: manifestRelPath)
        }

        // Compute pre-publish remote deleted brew IDs so we don't re-publish a brew deleted by a peer.
        let preMergedOverlays = CoffeeHubSyncMerge.mergeBrewOverlays(peerOverlayDocs + [localCapture.overlaysDoc])
        let preDeletedBrewIds = Set(preMergedOverlays.compactMap { $0.brewDeletedAtMs != nil ? $0.brewId : nil })

        var brewsPublished = 0
        for brew in localCapture.settledBrews {
            guard !preDeletedBrewIds.contains(brew.brewId),
                  CoffeeHubSyncSpec.isValidBrewId(brew.brewId) else {
                continue
            }
            let relPath = "\(brewsRelPath)/\(brew.brewId).json"
            let encoded = try CoffeeHubSyncSpec.canonicalEncodedData(brew, pretty: true)
            let written = try await transport.writeFileIfMissing(encoded, relativePath: relPath)
            if written {
                brewsPublished += 1
            }
            if remoteBrewsById[brew.brewId] == nil {
                remoteBrewsById[brew.brewId] = brew
            }
        }

        // Write own per-device snapshots atomically.
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(localCapture.beansDoc, pretty: true),
            relativePath: "\(ownDeviceRelPath)/\(CoffeeHubSyncSpec.beansFileName)"
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(localCapture.ledgerDoc, pretty: true),
            relativePath: "\(ownDeviceRelPath)/\(CoffeeHubSyncSpec.ledgerFileName)"
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(localCapture.measurementsDoc, pretty: true),
            relativePath: "\(ownDeviceRelPath)/\(CoffeeHubSyncSpec.measurementsFileName)"
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(localCapture.roastsDoc, pretty: true),
            relativePath: "\(ownDeviceRelPath)/\(CoffeeHubSyncSpec.roastsFileName)"
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(localCapture.overlaysDoc, pretty: true),
            relativePath: "\(ownDeviceRelPath)/\(CoffeeHubSyncSpec.brewOverlaysFileName)"
        )
        try await transport.writeFileAtomic(
            try CoffeeHubSyncSpec.canonicalEncodedData(localCapture.aiProfilesDoc, pretty: true),
            relativePath: "\(ownDeviceRelPath)/\(CoffeeHubSyncSpec.aiProfilesFileName)"
        )

        // 5. Deterministic merge across self + all valid remote peers.
        let mergedLots = CoffeeHubSyncMerge.mergeBeanLots([localCapture.beansDoc] + peerBeansDocs)
        let mergedLedger = CoffeeHubSyncMerge.mergeLedger([localCapture.ledgerDoc] + peerLedgerDocs)
        let mergedMeasurements = CoffeeHubSyncMerge.mergeMeasurements([localCapture.measurementsDoc] + peerMeasurementDocs)
        let mergedRoasts = CoffeeHubSyncMerge.mergeRoasts([localCapture.roastsDoc] + peerRoastDocs)
        let mergedOverlays = CoffeeHubSyncMerge.mergeBrewOverlays([localCapture.overlaysDoc] + peerOverlayDocs)
        let mergedAiProfiles = CoffeeHubSyncMerge.mergeAiProfiles([localCapture.aiProfilesDoc] + peerAiProfileDocs)
        let compatAgtronByLot = CoffeeHubSyncMerge.openHoyiCompatAgtronByLot(from: mergedMeasurements)

        // 6. Compute remote AI profile `(profileId, keyRevision, baseURL)` change signals for Grant v2 invalidation.
        let remoteAiSignals = computeRemoteAiProfileChangeSignals(
            mergedProfiles: mergedAiProfiles,
            localExportedProfiles: localCapture.aiProfilesDoc.profiles,
            previousCachedProfiles: previousCache.aiProfilesById
        )

        // 7. Re-verify extraction/drip safety BEFORE mutating any local OpenHOYI stores.
        guard !isShotActiveOrUnsettled() else {
            throw CoffeeHubBridgeError.shotActiveOrUnsettled
        }

        var localChangesApplied = false

        let beansApplied = try await applyMergedBeansAndLedger(
            mergedLots: mergedLots,
            mergedLedger: mergedLedger,
            compatAgtronByLot: compatAgtronByLot,
            localBatches: localCapture.localBatches,
            localEvents: localCapture.localEvents,
            localBeanMeta: localCapture.localBeanMeta,
            localBatchMeta: localCapture.localBatchMeta,
            syncTimestampMs: syncTimestampMs
        )
        if beansApplied {
            localChangesApplied = true
        }

        let overlaysApplied = try await applyMergedBrewOverlays(
            mergedOverlays: mergedOverlays,
            mergedLotsById: Dictionary(uniqueKeysWithValues: mergedLots.map { ($0.id, $0) }),
            remoteBrewsById: remoteBrewsById,
            localJournalById: localCapture.localJournalById,
            localReviewsById: localCapture.localReviewsById,
            localHistoryById: Dictionary(uniqueKeysWithValues: localCapture.localHistoryEntries.map { ($0.id, $0) })
        )
        if overlaysApplied {
            localChangesApplied = true
        }

        if let aiProfileBridge {
            let aiChanged = try await aiProfileBridge.applyMergedSharedProfiles(
                mergedAiProfiles,
                changeSignals: remoteAiSignals,
                nowMs: syncTimestampMs
            )
            if aiChanged {
                localChangesApplied = true
            }
        }

        // 8. Persist converged cache under `<sandbox>/coffeehub_cache/lab_roast_cache_v1.json`.
        let deletedBrewIds = Set(mergedOverlays.compactMap { $0.brewDeletedAtMs != nil ? $0.brewId : nil })
        var nextKnownShots = Set(localCapture.localHistoryEntries.map(\.id))
            .union(localCapture.localJournalById.keys)
        nextKnownShots.subtract(deletedBrewIds)

        let nextCache = CoffeeHubLabRoastCacheSnapshot(
            schemaVersion: CoffeeHubSyncSpec.schemaVersion,
            updatedAtMs: syncTimestampMs,
            lotsByBatchId: Dictionary(uniqueKeysWithValues: mergedLots.map { ($0.id, CoffeeHubSyncedLotMetadata(from: $0)) }),
            measurementsById: Dictionary(uniqueKeysWithValues: mergedMeasurements.map { ($0.id, $0) }),
            roastsById: Dictionary(uniqueKeysWithValues: mergedRoasts.map { ($0.id, $0) }),
            aiProfilesById: Dictionary(uniqueKeysWithValues: mergedAiProfiles.map { ($0.id, $0) }),
            ledgerEventsById: Dictionary(uniqueKeysWithValues: mergedLedger.events.map { ($0.eventId, $0) }),
            brewOverlaysById: Dictionary(uniqueKeysWithValues: mergedOverlays.map { ($0.brewId, $0) }),
            knownOpenHoyiShotIds: nextKnownShots,
            legacyBatchRemap: localCapture.legacyBatchRemap
        )
        if nextCache != previousCache {
            try await cacheStore.replaceSnapshot(nextCache)
            if nextCache.measurementsById != previousCache.measurementsById
                || nextCache.roastsById != previousCache.roastsById
                || nextCache.aiProfilesById != previousCache.aiProfilesById {
                localChangesApplied = true
            }
        }

        let deletedBrewTombstones = mergedOverlays.compactMap { overlay -> SyncTombstone? in
            guard let deletedAtMs = overlay.brewDeletedAtMs else { return nil }
            return SyncTombstone(
                id: overlay.brewId,
                deletedAtMs: deletedAtMs,
                deletedByDeviceId: deviceId
            )
        }.sorted { $0.id < $1.id }

        return CoffeeHubSyncOutcome(
            syncedAtMs: syncTimestampMs,
            peerDeviceCount: peerCount,
            lotsMerged: mergedLots.count,
            ledgerEventsMerged: mergedLedger.events.count,
            measurementsMerged: mergedMeasurements.count,
            roastsMerged: mergedRoasts.count,
            brewsPublished: brewsPublished,
            brewsObserved: remoteBrewsById.count,
            overlaysMerged: mergedOverlays.count,
            aiProfilesMerged: mergedAiProfiles.count,
            pendingCloudDownloads: pendingCloudDownloads,
            localChangesApplied: localChangesApplied,
            quarantinedPeers: quarantined,
            remoteAiProfileChanges: remoteAiSignals,
            deletedBrewTombstones: deletedBrewTombstones
        )
    }

    // MARK: - Peer Snapshot Safe Reader (Quarantine Engine)

    private func readPeerSnapshot<T: Decodable>(
        peerId: String,
        relativePath: String,
        checkSecrets: Bool,
        quarantined: inout [CoffeeHubQuarantinedPeer],
        pendingCounter: inout Int,
        extractHeader: (T) -> (format: String, schemaVersion: Int)
    ) async -> T? {
        do {
            let outcome = try await transport.readFile(
                relativePath: relativePath,
                maxBytes: CoffeeHubSyncSpec.maxJsonFileBytes
            )
            switch outcome {
            case .missing:
                return nil
            case .pendingDownload:
                pendingCounter += 1
                return nil
            case .data(let data):
                if checkSecrets && CoffeeHubSyncSpec.containsForbiddenSecretMaterial(in: data) {
                    quarantined.append(CoffeeHubQuarantinedPeer(
                        peerId: peerId,
                        relativePath: relativePath,
                        reason: .forbiddenSecretMaterial,
                        detail: "peer file contains forbidden secret key or leaked API key"
                    ))
                    return nil
                }
                let decoded: T
                do {
                    decoded = try JSONDecoder().decode(T.self, from: data)
                } catch {
                    quarantined.append(CoffeeHubQuarantinedPeer(
                        peerId: peerId,
                        relativePath: relativePath,
                        reason: .corruptJSON,
                        detail: "failed to decode \(relativePath)"
                    ))
                    return nil
                }
                let header = extractHeader(decoded)
                guard header.format == CoffeeHubSyncSpec.format else {
                    quarantined.append(CoffeeHubQuarantinedPeer(
                        peerId: peerId,
                        relativePath: relativePath,
                        reason: .invalidFormat,
                        detail: "unexpected format \(header.format)"
                    ))
                    return nil
                }
                guard header.schemaVersion == CoffeeHubSyncSpec.schemaVersion else {
                    quarantined.append(CoffeeHubQuarantinedPeer(
                        peerId: peerId,
                        relativePath: relativePath,
                        reason: .unsupportedSchemaVersion,
                        detail: "unsupported schemaVersion \(header.schemaVersion)"
                    ))
                    return nil
                }
                return decoded
            }
        } catch CoffeeHubBridgeError.symlinkDetected(let detail) {
            quarantined.append(CoffeeHubQuarantinedPeer(
                peerId: peerId,
                relativePath: relativePath,
                reason: .symlinkDetected,
                detail: detail
            ))
            return nil
        } catch CoffeeHubBridgeError.ioError(let detail) where detail.contains("exceeds") {
            quarantined.append(CoffeeHubQuarantinedPeer(
                peerId: peerId,
                relativePath: relativePath,
                reason: .oversizedFile,
                detail: detail
            ))
            return nil
        } catch {
            quarantined.append(CoffeeHubQuarantinedPeer(
                peerId: peerId,
                relativePath: relativePath,
                reason: .corruptJSON,
                detail: error.localizedDescription
            ))
            return nil
        }
    }

    // MARK: - Local OpenHOYI Capture & Projection

    private struct LocalCapture {
        let localBatches: [BatchBalance]
        let localEvents: [InventoryEvent]
        let localBeanMeta: [String: BeanMetadata]
        let localBatchMeta: [String: BatchMetadata]
        let localHistoryEntries: [ShotHistoryEntry]
        let localJournalById: [String: BrewJournalEntry]
        let localReviewsById: [String: ShotReviewResult]
        let legacyBatchRemap: [String: String]
        let settledBrews: [CoffeeHubBrewRecord]

        let beansDoc: CoffeeHubBeansDeviceDocument
        let ledgerDoc: CoffeeHubLedgerDeviceDocument
        let measurementsDoc: CoffeeHubMeasurementsDeviceDocument
        let roastsDoc: CoffeeHubRoastsDeviceDocument
        let overlaysDoc: CoffeeHubBrewOverlaysDeviceDocument
        let aiProfilesDoc: CoffeeHubAiProfilesDeviceDocument
    }

    private func captureLocalSnapshot(
        previousCache: CoffeeHubLabRoastCacheSnapshot,
        remoteLotIdByLegacyId: [String: String],
        remoteInitializedLotIds: Set<String>,
        unsettledShotIds: Set<String>,
        syncTimestampMs: Int64
    ) async throws -> LocalCapture {
        let beanInventory = try BeanInventoryStore(sandbox: sandbox)
        let localBatches = await beanInventory.batches()
        let localEvents = await beanInventory.events()
        let batchesById = Dictionary(uniqueKeysWithValues: localBatches.map { ($0.batch.id, $0.batch) })

        let beanMetaStore = try BeanMetadataStore(sandbox: sandbox)
        let localBeanMeta = await beanMetaStore.all()
        let localBatchMeta = await beanMetaStore.allBatches()

        let syncLinkStore = try? BeanSyncLinkStore(sandbox: sandbox)
        let allLinks = (await syncLinkStore?.allLinks()) ?? []
        var linkByBatchId: [String: BeanSyncLink] = [:]
        for link in allLinks where !link.localBatchId.isEmpty {
            if linkByBatchId[link.localBatchId] == nil {
                linkByBatchId[link.localBatchId] = link
            }
        }

        // First-sync BeanSyncLink legacy deduplication map (`localBatchId` -> canonical `BeanLot.id`).
        var legacyBatchRemap = previousCache.legacyBatchRemap
        var targetLotIdByLocalBatchId: [String: String] = [:]
        for bb in localBatches {
            let localBatchId = bb.batch.id
            let cachedMeta = previousCache.lotsByBatchId[localBatchId]
            let legacyId = Self.extractLegacyBeanShelfId(from: linkByBatchId[localBatchId])
                ?? cachedMeta?.legacyBeanShelfId
            if let existingRemap = legacyBatchRemap[localBatchId] {
                targetLotIdByLocalBatchId[localBatchId] = existingRemap
            } else if let legacyId,
                      let remoteLotId = remoteLotIdByLegacyId[legacyId],
                      remoteLotId != localBatchId {
                legacyBatchRemap[localBatchId] = remoteLotId
                targetLotIdByLocalBatchId[localBatchId] = remoteLotId
            } else {
                targetLotIdByLocalBatchId[localBatchId] = localBatchId
            }
        }

        // Build CoffeeHubBeanLots (1:1 BeanLot.id == batchId, or remapped legacy lotId).
        var ownLotsById: [String: CoffeeHubBeanLot] = [:]
        for bb in localBatches {
            let batch = bb.batch
            let targetLotId = targetLotIdByLocalBatchId[batch.id] ?? batch.id
            let beanMeta = localBeanMeta[batch.bean.id] ?? BeanMetadata()
            let batchMeta = localBatchMeta[batch.id] ?? BatchMetadata()
            let cached = previousCache.lotsByBatchId[targetLotId] ?? previousCache.lotsByBatchId[batch.id]
            let legacyId = Self.extractLegacyBeanShelfId(from: linkByBatchId[batch.id])
                ?? cached?.legacyBeanShelfId

            let effectiveRoastISO = BeanMetadataStore.effectiveRoastedOn(batch: batch, batchMeta: batchMeta)
                .map { BeanCalendarDay.formatISO(epochDay: $0) }
            let effectiveOpenedISO = BeanMetadataStore.effectiveOpenedOn(batch: batch, batchMeta: batchMeta)
                .map { BeanCalendarDay.formatISO(epochDay: $0) }
            let purchaseISO = batch.purchasedOnEpochDay.map { BeanCalendarDay.formatISO(epochDay: $0) }
                ?? cached?.purchaseDateISO

            let createdAtMs: Int64 = {
                if let cachedCreated = cached?.createdAtMs, cachedCreated > 0 {
                    return cachedCreated
                }
                if let addTs = localEvents.first(where: { $0.batchId == batch.id && $0.kind == .add })?.occurredAtEpochMs,
                   addTs > 0 {
                    return addTs
                }
                return syncTimestampMs
            }()

            let effectiveStatus = BeanMetadataStore.effectiveStorageStatus(batchMeta)
            let displayName = beanMeta.displayName.isEmpty ? batch.bean.name : beanMeta.displayName
            let flavorTags = Self.splitFlavorTags(beanMeta.flavorNotes)
            let mappedBrewStyle = Self.toCoffeeHubBrewStyle(beanMeta.brewStyle)
            let effectiveCurrency = batchMeta.currency.isEmpty ? BeanMetadataStore.defaultCurrency : batchMeta.currency
            let effectiveNotes = batchMeta.remark.isEmpty ? beanMeta.brewNotes : batchMeta.remark

            var clocks = cached?.fieldUpdatedAtMs ?? [:]
            let baseClock = createdAtMs
            func stamp(_ key: String, preferred: Int64?) {
                if let preferred, preferred > 0 {
                    clocks[key] = max(clocks[key] ?? 0, preferred)
                } else if clocks[key] == nil {
                    clocks[key] = baseClock
                }
            }

            stamp("openHoyiBeanId", preferred: nil)
            stamp("name", preferred: beanMeta.updatedAt["name"])
            stamp("roaster", preferred: beanMeta.updatedAt["roaster"])
            stamp("originCountry", preferred: beanMeta.updatedAt["country"])
            stamp("region", preferred: beanMeta.updatedAt["region"])
            stamp("farm", preferred: beanMeta.updatedAt["farm"])
            stamp("process", preferred: beanMeta.updatedAt["process"])
            stamp("variety", preferred: beanMeta.updatedAt["variety"])
            stamp("altitude", preferred: beanMeta.updatedAt["altitude"])
            stamp("blendComponents", preferred: nil)
            stamp("roastLevel", preferred: beanMeta.updatedAt["roastLevel"])
            stamp("roastDateISO", preferred: batchMeta.updatedAt["roastDateIso"])
            stamp("purchaseDateISO", preferred: nil)
            stamp("openedDateISO", preferred: batchMeta.updatedAt["openedOn"])
            stamp("lotCode", preferred: batchMeta.updatedAt["lotCode"])
            stamp("restDays", preferred: beanMeta.updatedAt["restDays"])
            stamp("peakDays", preferred: beanMeta.updatedAt["peakDays"])
            let freezeTs = batchMeta.updatedAt[BeanMetadataStore.freezeStateClockKey]
                ?? batchMeta.updatedAt["storageStatus"]
            stamp("freezeState", preferred: freezeTs)
            stamp("brewStyle", preferred: beanMeta.updatedAt["brewStyle"])
            stamp("initialMassMg", preferred: nil)
            stamp("priceCents", preferred: batchMeta.updatedAt["priceCents"])
            stamp("currency", preferred: batchMeta.updatedAt["currency"])
            stamp("flavorTags", preferred: beanMeta.updatedAt["flavorNotes"])
            stamp("notes", preferred: batchMeta.updatedAt["remark"] ?? beanMeta.updatedAt["brewNotes"])
            stamp("rating", preferred: beanMeta.updatedAt["rating"])
            stamp("pinned", preferred: beanMeta.updatedAt["pinned"])
            stamp("photoAssetSha256s", preferred: nil)
            stamp("defaultDoseMg", preferred: beanMeta.updatedAt["defaultDoseMg"])
            stamp("lastGrind", preferred: beanMeta.updatedAt["lastGrind"])
            stamp("defaultOpenHoyiCurveId", preferred: beanMeta.updatedAt["defaultCurveId"])
            stamp("sourceKind", preferred: nil)
            stamp("greenBeanLotId", preferred: nil)
            stamp("legacyBeanShelfId", preferred: nil)

            let deletedAtMs: Int64?
            if batchMeta.deleted {
                let delTs = batchMeta.deletedAtMs ?? batchMeta.updatedAt["storageStatus"] ?? syncTimestampMs
                deletedAtMs = delTs
                clocks["deletedAtMs"] = max(clocks["deletedAtMs"] ?? 0, delTs)
            } else {
                deletedAtMs = nil
                // If previously deleted in cache and now explicitly restored locally, stamp restore clock.
                if let prevDel = cached?.deletedAtMs {
                    let restoreTs = max(prevDel + 1, batchMeta.updatedAt["storageStatus"] ?? syncTimestampMs)
                    clocks["deletedAtMs"] = restoreTs
                }
            }

            let lot = CoffeeHubBeanLot(
                id: targetLotId,
                openHoyiBeanId: batch.bean.id,
                name: displayName,
                roaster: beanMeta.roaster,
                originCountry: beanMeta.country,
                region: beanMeta.region,
                farm: beanMeta.farm,
                process: beanMeta.process,
                variety: beanMeta.variety,
                altitude: beanMeta.altitude,
                blendComponents: cached?.blendComponents ?? [],
                roastLevel: beanMeta.roastLevel,
                roastDateISO: effectiveRoastISO,
                purchaseDateISO: purchaseISO,
                openedDateISO: effectiveOpenedISO,
                lotCode: batchMeta.lotCode,
                restDays: beanMeta.restDays,
                peakDays: beanMeta.peakDays,
                storageStatus: effectiveStatus,
                frozenSinceISO: effectiveStatus == BeanMetadataStore.statusFrozen ? batchMeta.frozenSinceISO : nil,
                accumulatedFrozenDays: max(0, batchMeta.accumulatedFrozenDays),
                brewStyle: mappedBrewStyle,
                initialMassMg: batch.initialMg,
                priceCents: batchMeta.priceCents,
                currency: effectiveCurrency,
                flavorTags: flavorTags,
                notes: effectiveNotes,
                rating: beanMeta.rating,
                pinned: beanMeta.pinned,
                photoAssetSha256s: cached?.photoAssetSha256s ?? [],
                defaultDoseMg: beanMeta.defaultDoseMg,
                lastGrind: beanMeta.lastGrind.isEmpty ? nil : beanMeta.lastGrind,
                defaultOpenHoyiCurveId: beanMeta.defaultCurveId.isEmpty ? nil : beanMeta.defaultCurveId,
                sourceKind: cached?.sourceKind ?? "PURCHASED",
                greenBeanLotId: cached?.greenBeanLotId,
                legacyBeanShelfId: legacyId,
                fieldUpdatedAtMs: clocks,
                createdAtMs: createdAtMs,
                deletedAtMs: deletedAtMs
            )
            ownLotsById[targetLotId] = lot
        }

        // Preserve any previously synced soft-deleted lots that had no BeanInventory batch locally.
        // Either re-emit the exact full preserved `deletedLotSnapshot` OR emit a tombstone-only stub
        // carrying ONLY `fieldUpdatedAtMs["deletedAtMs"]` so empty stub fields never out-tiebreak a peer!
        for (lotId, cachedMeta) in previousCache.lotsByBatchId where ownLotsById[lotId] == nil {
            if let delTs = cachedMeta.deletedAtMs {
                if let preserved = cachedMeta.deletedLotSnapshot {
                    ownLotsById[lotId] = preserved
                } else {
                    let tombClock = max(delTs, cachedMeta.fieldUpdatedAtMs["deletedAtMs"] ?? 0)
                    ownLotsById[lotId] = CoffeeHubBeanLot(
                        id: lotId,
                        openHoyiBeanId: cachedMeta.openHoyiBeanId,
                        name: "",
                        storageStatus: "DONE",
                        initialMassMg: 0,
                        legacyBeanShelfId: cachedMeta.legacyBeanShelfId,
                        fieldUpdatedAtMs: ["deletedAtMs": tombClock],
                        createdAtMs: cachedMeta.createdAtMs,
                        deletedAtMs: delTs
                    )
                }
            }
        }

        // Build CoffeeHubInventoryLedgerEvents (deduplicating against remote `init:` and preserving raw cached events).
        var ownLedgerEventsById: [String: CoffeeHubInventoryLedgerEvent] = previousCache.ledgerEventsById
        for ev in localEvents {
            let targetLotId = targetLotIdByLocalBatchId[ev.batchId] ?? ev.batchId
            let isAdoptedLegacyLot = (targetLotId != ev.batchId)

            switch ev.kind {
            case .add:
                // Never double-initialize if this lot was adopted from an existing remote BeanLot
                // via `legacyBeanShelfId` or already has an initial event in remote/cache.
                let alreadyInitialized = isAdoptedLegacyLot
                    || remoteInitializedLotIds.contains(targetLotId)
                    || ownLedgerEventsById.values.contains(where: {
                        $0.beanLotId == targetLotId && ($0.kind == "initial" || $0.eventId.hasPrefix("init:") || $0.eventId.hasSuffix(":init"))
                    })
                guard !alreadyInitialized else { continue }
                let canonicalInitId = "init:\(targetLotId)"
                if ownLedgerEventsById[canonicalInitId] == nil {
                    ownLedgerEventsById[canonicalInitId] = CoffeeHubInventoryLedgerEvent(
                        eventId: canonicalInitId,
                        beanLotId: targetLotId,
                        deltaMg: ev.deltaMg,
                        kind: "initial",
                        occurredAtMs: ev.occurredAtEpochMs ?? syncTimestampMs,
                        originApp: CoffeeHubSyncSpec.originAppOpenHoyi,
                        relatedBrewId: nil,
                        note: nil
                    )
                }

            case .consume:
                if ownLedgerEventsById[ev.eventId] == nil {
                    let relatedBrewId: String? = ev.eventId.hasPrefix(BeanLedgerReasonFormatter.shotDosePrefix)
                        ? String(ev.eventId.dropFirst(BeanLedgerReasonFormatter.shotDosePrefix.count))
                        : nil
                    let kind = relatedBrewId != nil ? "brew_deduction" : "quick_consume"
                    ownLedgerEventsById[ev.eventId] = CoffeeHubInventoryLedgerEvent(
                        eventId: ev.eventId,
                        beanLotId: targetLotId,
                        deltaMg: ev.deltaMg,
                        kind: kind,
                        occurredAtMs: ev.occurredAtEpochMs ?? syncTimestampMs,
                        originApp: CoffeeHubSyncSpec.originAppOpenHoyi,
                        relatedBrewId: relatedBrewId,
                        note: ev.reason
                    )
                }

            case .adjust:
                if ownLedgerEventsById[ev.eventId] == nil {
                    let isRevert = ev.eventId.hasPrefix("shot-revert:") || ev.eventId.hasPrefix("brew-revert:")
                    let relatedBrewId: String?
                    if ev.eventId.hasPrefix("shot-revert:") {
                        relatedBrewId = String(ev.eventId.dropFirst("shot-revert:".count))
                    } else if ev.eventId.hasPrefix("brew-revert:") {
                        relatedBrewId = String(ev.eventId.dropFirst("brew-revert:".count))
                    } else {
                        relatedBrewId = nil
                    }
                    ownLedgerEventsById[ev.eventId] = CoffeeHubInventoryLedgerEvent(
                        eventId: ev.eventId,
                        beanLotId: targetLotId,
                        deltaMg: ev.deltaMg,
                        kind: isRevert ? "brew_revert" : "manual_adjust",
                        occurredAtMs: ev.occurredAtEpochMs ?? syncTimestampMs,
                        originApp: CoffeeHubSyncSpec.originAppOpenHoyi,
                        relatedBrewId: relatedBrewId,
                        note: ev.reason
                    )
                }
            }
        }

        // Capture settled OpenHOYI shots -> immutable BrewRecord + mutable BrewOverlay.
        let historyStore = try ShotHistoryStore(sandbox: sandbox, nowMs: self.nowMs)
        let localHistoryEntries = await historyStore.allEntriesIncludingHiddenRinses()
        let historyById = Dictionary(uniqueKeysWithValues: localHistoryEntries.map { ($0.id, $0) })

        let journalStore = try BrewJournalStore(sandbox: sandbox)
        let localJournalEntries = await journalStore.entries()
        let localJournalById = Dictionary(uniqueKeysWithValues: localJournalEntries.map { ($0.observation.id, $0) })

        let reviewStore = ShotReviewAttemptsStore(sandbox: sandbox)
        let localReviewsById = (try? await reviewStore.allEntries()) ?? [:]

        // Map openHoyiBeanId -> preferred batchId for resolving journal notes bean references.
        var defaultLotIdByBeanId: [String: String] = [:]
        for bb in localBatches {
            let mapped = targetLotIdByLocalBatchId[bb.batch.id] ?? bb.batch.id
            if defaultLotIdByBeanId[bb.batch.bean.id] == nil {
                defaultLotIdByBeanId[bb.batch.bean.id] = mapped
            }
        }

        var settledBrews: [CoffeeHubBrewRecord] = []
        for entry in localHistoryEntries {
            guard entry.status != .notStarted,
                  !entry.status.isUnsettled,
                  !unsettledShotIds.contains(entry.id),
                  CoffeeHubSyncSpec.isValidBrewId(entry.id) else {
                continue
            }
            let journalEntry = localJournalById[entry.id]
            let rawBeanRef = journalEntry?.notes.beanId
            let resolvedLotId: String? = rawBeanRef.flatMap { ref in
                if let remapped = targetLotIdByLocalBatchId[ref] { return remapped }
                if batchesById[ref] != nil { return ref }
                return defaultLotIdByBeanId[ref] ?? ref
            }
            let beanNameSnapshot = journalEntry?.notes.beanName
                ?? resolvedLotId.flatMap { ownLotsById[$0]?.name }
                ?? ""
            let initialYieldMg: Int64? = entry.weightHundredthsGram.map { Int64($0) * 10 } // 0.01g = 10mg
            let sampleStats = await loadShotTelemetrySummary(historyStore: historyStore, shotId: entry.id)

            let slotLabel = entry.slot.map { slot -> String in
                if slot == ShotHistoryStore.rightLeverSlot { return "Lever" }
                return "M\(slot)"
            }
            let summary = CoffeeHubOpenHoyiBrewSummary(
                shotId: entry.id,
                slotLabel: slotLabel,
                stopReason: entry.reason,
                peakPressureBar: sampleStats.peakPressureBar,
                peakFlowMlPerSec: sampleStats.peakFlowMlPerSec,
                firstDropSec: sampleStats.firstDropSec,
                puckDiagnosticTags: []
            )
            settledBrews.append(CoffeeHubBrewRecord(
                brewId: entry.id,
                originApp: CoffeeHubSyncSpec.originAppOpenHoyi,
                brewMethod: "ESPRESSO",
                initialBeanLotId: resolvedLotId,
                beanNameSnapshot: beanNameSnapshot,
                startedAtMs: entry.startedAtMs,
                durationMs: entry.elapsedMs,
                initialDoseMg: journalEntry?.notes.doseMg,
                initialYieldMg: initialYieldMg,
                waterTempC: sampleStats.waterTempC,
                initialGrindSetting: journalEntry?.notes.grind.isEmpty == false ? journalEntry?.notes.grind : nil,
                recipeOrCurveName: entry.curveId,
                openHoyiSummary: summary,
                xBloomSummary: nil
            ))
        }

        // Build BrewOverlays for reviews, tasting edits, curveExpectation, and locally deleted shots.
        var overlaysById: [String: CoffeeHubBrewOverlay] = previousCache.brewOverlaysById
        let currentLocalShotIds = Set(historyById.keys).union(localJournalById.keys)

        // Locally deleted shots (previously known to bridge, now gone locally) emit `brewDeletedAtMs`.
        for knownId in previousCache.knownOpenHoyiShotIds where !currentLocalShotIds.contains(knownId) {
            var overlay = overlaysById[knownId] ?? CoffeeHubBrewOverlay(brewId: knownId)
            if overlay.brewDeletedAtMs == nil {
                overlay.brewDeletedAtMs = syncTimestampMs
                overlay.fieldUpdatedAtMs["brewDeletedAtMs"] = syncTimestampMs
                overlaysById[knownId] = overlay
            }
        }

        for (shotId, journalEntry) in localJournalById {
            guard !unsettledShotIds.contains(shotId),
                  journalEntry.observation.status != .notStarted,
                  !journalEntry.observation.status.isUnsettled else {
                continue
            }
            var overlay = overlaysById[shotId] ?? CoffeeHubBrewOverlay(brewId: shotId)
            let notes = journalEntry.notes
            let noteTs = notes.notesUpdatedAtMs ?? syncTimestampMs

            if let rating = notes.rating, overlay.rating != rating {
                overlay.rating = rating
                overlay.fieldUpdatedAtMs["rating"] = max(noteTs, (overlay.fieldUpdatedAtMs["rating"] ?? 0) + 1)
            }
            if !notes.taste.isEmpty, overlay.tasteNotes != notes.taste {
                overlay.tasteNotes = notes.taste
                overlay.fieldUpdatedAtMs["tasteNotes"] = max(noteTs, (overlay.fieldUpdatedAtMs["tasteNotes"] ?? 0) + 1)
            }
            if !notes.nextAdjustment.isEmpty, overlay.nextAdjustment != notes.nextAdjustment {
                overlay.nextAdjustment = notes.nextAdjustment
                overlay.fieldUpdatedAtMs["nextAdjustment"] = max(noteTs, (overlay.fieldUpdatedAtMs["nextAdjustment"] ?? 0) + 1)
            }
            if !notes.curveExpectation.isEmpty, overlay.curveExpectation != notes.curveExpectation {
                overlay.curveExpectation = notes.curveExpectation
                overlay.fieldUpdatedAtMs["curveExpectation"] = max(noteTs, (overlay.fieldUpdatedAtMs["curveExpectation"] ?? 0) + 1)
            }
            if !notes.grind.isEmpty, overlay.grindSettingOverride != notes.grind {
                overlay.grindSettingOverride = notes.grind
                overlay.fieldUpdatedAtMs["grindSettingOverride"] = max(noteTs, (overlay.fieldUpdatedAtMs["grindSettingOverride"] ?? 0) + 1)
            }
            if let doseMg = notes.doseMg, overlay.doseMgOverride != doseMg {
                overlay.doseMgOverride = doseMg
                overlay.fieldUpdatedAtMs["doseMgOverride"] = max(noteTs, (overlay.fieldUpdatedAtMs["doseMgOverride"] ?? 0) + 1)
            }
            if !overlay.fieldUpdatedAtMs.isEmpty {
                overlaysById[shotId] = overlay
            }
        }

        for (shotId, review) in localReviewsById where review.status == .ready {
            guard !unsettledShotIds.contains(shotId),
                  let text = review.text, !text.isEmpty else {
                continue
            }
            var overlay = overlaysById[shotId] ?? CoffeeHubBrewOverlay(brewId: shotId)
            if overlay.aiShortReview != text {
                overlay.aiShortReview = text
                overlay.fieldUpdatedAtMs["aiShortReview"] = max(
                    syncTimestampMs,
                    (overlay.fieldUpdatedAtMs["aiShortReview"] ?? 0) + 1
                )
                overlaysById[shotId] = overlay
            }
        }

        // Local AI profiles (strictly non-sensitive, zero API keys).
        let localAiProfiles: [CoffeeHubSharedAiProviderProfile]
        if let aiProfileBridge {
            localAiProfiles = try await aiProfileBridge.exportLocalSharedProfiles(
                deviceId: deviceId,
                nowMs: syncTimestampMs
            )
        } else {
            localAiProfiles = Array(previousCache.aiProfilesById.values).sorted { $0.id < $1.id }
        }

        let beansDoc = CoffeeHubBeansDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: syncTimestampMs,
            lots: ownLotsById.values.sorted { $0.id < $1.id }
        )
        let ledgerDoc = CoffeeHubLedgerDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: syncTimestampMs,
            events: ownLedgerEventsById.values.sorted { $0.eventId < $1.eventId }
        )
        let measurementsDoc = CoffeeHubMeasurementsDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: syncTimestampMs,
            measurements: previousCache.measurementsById.values.sorted { $0.id < $1.id }
        )
        let roastsDoc = CoffeeHubRoastsDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: syncTimestampMs,
            roasts: previousCache.roastsById.values.sorted { $0.id < $1.id }
        )
        let overlaysDoc = CoffeeHubBrewOverlaysDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: syncTimestampMs,
            overlays: overlaysById.values.sorted { $0.brewId < $1.brewId }
        )
        let aiProfilesDoc = CoffeeHubAiProfilesDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: syncTimestampMs,
            profiles: localAiProfiles.sorted { $0.id < $1.id }
        )

        return LocalCapture(
            localBatches: localBatches,
            localEvents: localEvents,
            localBeanMeta: localBeanMeta,
            localBatchMeta: localBatchMeta,
            localHistoryEntries: localHistoryEntries,
            localJournalById: localJournalById,
            localReviewsById: localReviewsById,
            legacyBatchRemap: legacyBatchRemap,
            settledBrews: settledBrews,
            beansDoc: beansDoc,
            ledgerDoc: ledgerDoc,
            measurementsDoc: measurementsDoc,
            roastsDoc: roastsDoc,
            overlaysDoc: overlaysDoc,
            aiProfilesDoc: aiProfilesDoc
        )
    }

    // MARK: - Remote AI Profile Signal Computation (Grant v2 Invalidation Hook)

    internal func computeRemoteAiProfileChangeSignals(
        mergedProfiles: [CoffeeHubSharedAiProviderProfile],
        localExportedProfiles: [CoffeeHubSharedAiProviderProfile],
        previousCachedProfiles: [String: CoffeeHubSharedAiProviderProfile]
    ) -> [CoffeeHubRemoteAiProfileChangeSignal] {
        let localById = Dictionary(uniqueKeysWithValues: localExportedProfiles.map { ($0.id, $0) })
        var signals: [CoffeeHubRemoteAiProfileChangeSignal] = []

        for merged in mergedProfiles where merged.deletedAtMs == nil {
            let baseline = localById[merged.id] ?? previousCachedProfiles[merged.id]
            let prevRev = baseline?.keyRevision
            let prevURL = baseline?.baseURL

            let revChanged: Bool
            if let baseline {
                revChanged = !merged.keyRevision.isEmpty && baseline.keyRevision != merged.keyRevision
            } else {
                revChanged = !merged.keyRevision.isEmpty
            }

            let urlChanged: Bool
            if let baseline {
                urlChanged = Self.normalizedBaseURL(baseline.baseURL) != Self.normalizedBaseURL(merged.baseURL)
            } else {
                urlChanged = false
            }

            if revChanged || urlChanged {
                signals.append(CoffeeHubRemoteAiProfileChangeSignal(
                    profileId: merged.id,
                    previousKeyRevision: prevRev,
                    newKeyRevision: merged.keyRevision,
                    keyUpdatedAtMs: merged.keyUpdatedAtMs,
                    previousBaseURL: prevURL,
                    newBaseURL: merged.baseURL,
                    keyRevisionChanged: revChanged,
                    baseURLChanged: urlChanged
                ))
            }
        }
        return signals.sorted { $0.profileId < $1.profileId }
    }

    private static func normalizedBaseURL(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    }

    // MARK: - Apply Converged State to OpenHOYI Local Stores

    private func applyMergedBeansAndLedger(
        mergedLots: [CoffeeHubBeanLot],
        mergedLedger: CoffeeHubMergedLedgerResult,
        compatAgtronByLot: [String: Int],
        localBatches: [BatchBalance],
        localEvents: [InventoryEvent],
        localBeanMeta: [String: BeanMetadata],
        localBatchMeta: [String: BatchMetadata],
        syncTimestampMs: Int64
    ) async throws -> Bool {
        var changed = false
        let lotsById = Dictionary(uniqueKeysWithValues: mergedLots.map { ($0.id, $0) })

        // Canonical bean name per openHoyiBeanId (BeanInventoryStore requires identical bean name per bean.id).
        var canonicalNameByBeanId: [String: String] = [:]
        for lot in mergedLots {
            let beanId = lot.openHoyiBeanId ?? lot.id
            let resolvedName = lot.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? lot.id
                : lot.name
            if canonicalNameByBeanId[beanId] == nil {
                canonicalNameByBeanId[beanId] = resolvedName
            }
        }

        // 1. Rebuild BeanInventoryStore from merged ledger + lots if any balance or batch set differs.
        // Build deterministic replay actions on a staged BeanInventoryStore.
        let tempDir = try makePrivateTempDirectory(prefix: "openhoyi-coffeehub-beans")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let stagedInvURL = tempDir.appendingPathComponent(BeanInventoryStore.fileName)
        let stagedInv = try BeanInventoryStore(fileURL: stagedInvURL, clock: self.nowMs)

        // Ensure every lot referenced by ledger or alive in mergedLots gets an ADD event first.
        var eventsByLot: [String: [CoffeeHubInventoryLedgerEvent]] = [:]
        for ev in mergedLedger.events {
            eventsByLot[ev.beanLotId, default: []].append(ev)
        }

        let allRelevantLotIds = Set(mergedLots.filter { $0.deletedAtMs == nil || eventsByLot[$0.id] != nil }.map(\.id))
            .union(eventsByLot.keys)
            .sorted()

        for lotId in allRelevantLotIds {
            let lot = lotsById[lotId]
            let beanId = lot?.openHoyiBeanId ?? lotId
            let beanName = canonicalNameByBeanId[beanId] ?? (lot?.name.isEmpty == false ? lot!.name : lotId)
            let lotEvents = eventsByLot[lotId] ?? []
            let firstInitEvent = lotEvents.first {
                $0.deltaMg > 0 && ($0.kind == "initial" || $0.eventId.hasPrefix("init:") || $0.eventId.hasSuffix(":init"))
            }
            let initMass = max(1, firstInitEvent?.deltaMg ?? lot?.initialMassMg ?? 1)
            let initEventId = firstInitEvent?.eventId ?? "init:\(lotId)"
            let initTs = firstInitEvent?.occurredAtMs ?? lot?.createdAtMs ?? syncTimestampMs

            let batch = BeanBatch(
                id: lotId,
                bean: Bean(id: beanId, name: beanName),
                initialMg: initMass,
                purchasedOnEpochDay: lot?.purchaseDateISO.flatMap(BeanCalendarDay.parseISO),
                roastedOnEpochDay: lot?.roastDateISO.flatMap(BeanCalendarDay.parseISO),
                openedOnEpochDay: lot?.openedDateISO.flatMap(BeanCalendarDay.parseISO)
            )
            _ = try await stagedInv.addBatch(eventId: initEventId, batch: batch, occurredAtEpochMs: initTs)
            var runningBalance = initMass

            for ev in lotEvents where ev.eventId != initEventId {
                if ev.deltaMg < 0 {
                    guard ev.deltaMg != Int64.min else { continue }
                    let deduct = min(runningBalance, -ev.deltaMg)
                    if deduct > 0 {
                        if ev.kind == "manual_adjust" || ev.kind == "legacy_reconcile" {
                            let reason = Self.sanitizeLedgerAdjustReason(ev.note, fallback: ev.kind)
                            _ = try await stagedInv.adjust(
                                eventId: ev.eventId,
                                batchId: lotId,
                                deltaMg: -deduct,
                                reason: reason,
                                occurredAtEpochMs: ev.occurredAtMs
                            )
                        } else {
                            _ = try await stagedInv.consume(
                                eventId: ev.eventId,
                                batchId: lotId,
                                amountMg: deduct,
                                occurredAtEpochMs: ev.occurredAtMs
                            )
                        }
                        runningBalance -= deduct
                    }
                } else if ev.deltaMg > 0 {
                    let reason = Self.sanitizeLedgerAdjustReason(ev.note, fallback: ev.kind)
                    _ = try await stagedInv.adjust(
                        eventId: ev.eventId,
                        batchId: lotId,
                        deltaMg: ev.deltaMg,
                        reason: reason,
                        occurredAtEpochMs: ev.occurredAtMs
                    )
                    let (sum, overflow) = runningBalance.addingReportingOverflow(ev.deltaMg)
                    runningBalance = overflow ? Int64.max : sum
                }
            }
        }

        let stagedEvents = await stagedInv.events()
        let stagedBatchBalances = await stagedInv.batches()
        if stagedBatchBalances != localBatches || stagedEvents != localEvents {
            let targetURL = sandbox.filesDirectory.appendingPathComponent(BeanInventoryStore.fileName)
            try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
            if stagedEvents.isEmpty {
                if !localEvents.isEmpty {
                    _ = DurableFileStore.removeDurable(at: targetURL)
                    changed = true
                }
            } else if let bytes = try DurableFileStore.readData(at: stagedInvURL) {
                guard DurableFileStore.writeAtomicDurable(data: bytes, to: targetURL) else {
                    throw CoffeeHubBridgeError.ioError("failed to persist merged bean inventory")
                }
                changed = true
            }
        }

        // 2. Project merged lots + compat Agtron into BeanMetadataStore.
        // Group by `beanId` so soft-deleted or older lots NEVER clobber an active/newer lot's shared BeanMetadata.
        var targetBeanMeta = localBeanMeta
        var targetBatchMeta = localBatchMeta

        var lotsByBeanId: [String: [CoffeeHubBeanLot]] = [:]
        for lot in mergedLots {
            let beanId = lot.openHoyiBeanId ?? lot.id
            lotsByBeanId[beanId, default: []].append(lot)
        }

        for beanId in lotsByBeanId.keys.sorted() {
            guard let group = lotsByBeanId[beanId], !group.isEmpty else { continue }
            let activeLots = group.filter { $0.deletedAtMs == nil }
            let cohort = activeLots.isEmpty ? group : activeLots

            func pickLot(forField key: String) -> CoffeeHubBeanLot {
                var best = cohort[0]
                var bestTs = best.fieldUpdatedAtMs[key] ?? -1
                for cand in cohort.dropFirst() {
                    let candTs = cand.fieldUpdatedAtMs[key] ?? -1
                    if candTs > bestTs
                        || (candTs == bestTs && best.id.utf16.lexicographicallyPrecedes(cand.id.utf16)) {
                        best = cand
                        bestTs = candTs
                    }
                }
                return best
            }

            var bMeta = targetBeanMeta[beanId] ?? BeanMetadata()
            let nameLot = pickLot(forField: "name")
            bMeta.displayName = nameLot.name
            if let ts = nameLot.fieldUpdatedAtMs["name"] { bMeta.updatedAt["name"] = ts }

            let roasterLot = pickLot(forField: "roaster")
            bMeta.roaster = roasterLot.roaster
            if let ts = roasterLot.fieldUpdatedAtMs["roaster"] { bMeta.updatedAt["roaster"] = ts }

            let countryLot = pickLot(forField: "originCountry")
            bMeta.country = countryLot.originCountry
            if let ts = countryLot.fieldUpdatedAtMs["originCountry"] { bMeta.updatedAt["country"] = ts }

            let regionLot = pickLot(forField: "region")
            bMeta.region = regionLot.region
            if let ts = regionLot.fieldUpdatedAtMs["region"] { bMeta.updatedAt["region"] = ts }

            let farmLot = pickLot(forField: "farm")
            bMeta.farm = farmLot.farm
            if let ts = farmLot.fieldUpdatedAtMs["farm"] { bMeta.updatedAt["farm"] = ts }

            let processLot = pickLot(forField: "process")
            bMeta.process = processLot.process
            if let ts = processLot.fieldUpdatedAtMs["process"] { bMeta.updatedAt["process"] = ts }

            let varietyLot = pickLot(forField: "variety")
            bMeta.variety = varietyLot.variety
            if let ts = varietyLot.fieldUpdatedAtMs["variety"] { bMeta.updatedAt["variety"] = ts }

            let altitudeLot = pickLot(forField: "altitude")
            bMeta.altitude = altitudeLot.altitude
            if let ts = altitudeLot.fieldUpdatedAtMs["altitude"] { bMeta.updatedAt["altitude"] = ts }

            let roastLevelLot = pickLot(forField: "roastLevel")
            bMeta.roastLevel = roastLevelLot.roastLevel
            if let ts = roastLevelLot.fieldUpdatedAtMs["roastLevel"] { bMeta.updatedAt["roastLevel"] = ts }

            let restLot = pickLot(forField: "restDays")
            bMeta.restDays = restLot.restDays.flatMap { (0...BeanMetadataStore.maxRestDays).contains($0) ? $0 : nil }
            if let ts = restLot.fieldUpdatedAtMs["restDays"] { bMeta.updatedAt["restDays"] = ts }

            let peakLot = pickLot(forField: "peakDays")
            bMeta.peakDays = peakLot.peakDays.flatMap { (0...BeanMetadataStore.maxPeakDays).contains($0) ? $0 : nil }
            if let ts = peakLot.fieldUpdatedAtMs["peakDays"] { bMeta.updatedAt["peakDays"] = ts }

            let styleLot = pickLot(forField: "brewStyle")
            bMeta.brewStyle = Self.fromCoffeeHubBrewStyle(styleLot.brewStyle)
            if let ts = styleLot.fieldUpdatedAtMs["brewStyle"] { bMeta.updatedAt["brewStyle"] = ts }

            let ratingLot = pickLot(forField: "rating")
            bMeta.rating = ratingLot.rating.flatMap { (1...5).contains($0) ? $0 : nil }
            if let ts = ratingLot.fieldUpdatedAtMs["rating"] { bMeta.updatedAt["rating"] = ts }

            let pinnedLot = pickLot(forField: "pinned")
            bMeta.pinned = pinnedLot.pinned
            if let ts = pinnedLot.fieldUpdatedAtMs["pinned"] { bMeta.updatedAt["pinned"] = ts }

            let flavorLot = pickLot(forField: "flavorTags")
            bMeta.flavorNotes = flavorLot.flavorTags.joined(separator: " · ")
            if let ts = flavorLot.fieldUpdatedAtMs["flavorTags"] { bMeta.updatedAt["flavorNotes"] = ts }

            let doseLot = pickLot(forField: "defaultDoseMg")
            bMeta.defaultDoseMg = doseLot.defaultDoseMg.flatMap { (1...BeanMetadataStore.maxDoseMg).contains($0) ? $0 : nil }
            if let ts = doseLot.fieldUpdatedAtMs["defaultDoseMg"] { bMeta.updatedAt["defaultDoseMg"] = ts }

            let grindLot = pickLot(forField: "lastGrind")
            bMeta.lastGrind = grindLot.lastGrind ?? ""
            if let ts = grindLot.fieldUpdatedAtMs["lastGrind"] { bMeta.updatedAt["lastGrind"] = ts }

            let curveLot = pickLot(forField: "defaultOpenHoyiCurveId")
            bMeta.defaultCurveId = curveLot.defaultOpenHoyiCurveId ?? ""
            if let ts = curveLot.fieldUpdatedAtMs["defaultOpenHoyiCurveId"] { bMeta.updatedAt["defaultCurveId"] = ts }

            let notesLot = pickLot(forField: "notes")
            if !notesLot.notes.isEmpty && bMeta.brewNotes.isEmpty {
                bMeta.brewNotes = notesLot.notes
            }

            // Pick latest non-deleted compatibility Agtron across the winning lot cohort.
            if let compatAgtron = cohort.sorted(by: { $0.createdAtMs > $1.createdAtMs })
                .compactMap({ compatAgtronByLot[$0.id] }).first {
                bMeta.agtron = compatAgtron
            }

            if let sanitizedBean = try? BeanMetadataStore.sanitizeBeanMetadata(bMeta), !sanitizedBean.isEmpty {
                targetBeanMeta[beanId] = sanitizedBean
            }
        }

        for lot in mergedLots {
            var batchMeta = targetBatchMeta[lot.id] ?? BatchMetadata()
            batchMeta.openedOn = lot.openedDateISO ?? ""
            batchMeta.openedOnCleared = (lot.openedDateISO == nil) && batchMeta.openedOnCleared
            batchMeta.lotCode = lot.lotCode
            batchMeta.roastedOnOverride = lot.roastDateISO ?? ""
            batchMeta.roastedOnCleared = (lot.roastDateISO == nil) && batchMeta.roastedOnCleared
            batchMeta.priceCents = lot.priceCents.flatMap { (0...BeanMetadataStore.maxPriceCents).contains($0) ? $0 : nil }
            batchMeta.currency = lot.priceCents != nil ? lot.currency : ""
            batchMeta.storageStatus = (try? BeanMetadataStore.normalizeStorageStatus(lot.storageStatus)) ?? BeanMetadataStore.statusStock
            batchMeta.frozenSinceISO = (batchMeta.storageStatus == BeanMetadataStore.statusFrozen) ? lot.frozenSinceISO : nil
            batchMeta.accumulatedFrozenDays = min(BeanMetadataStore.maxAccumulatedFrozenDays, max(0, lot.accumulatedFrozenDays))
            batchMeta.remark = lot.notes
            batchMeta.deleted = (lot.deletedAtMs != nil)
            batchMeta.deletedAtMs = lot.deletedAtMs
            batchMeta.archived = batchMeta.deleted
                || batchMeta.storageStatus == BeanMetadataStore.statusDone
                || batchMeta.storageStatus == BeanMetadataStore.statusFrozen
            if let ts = lot.fieldUpdatedAtMs["roastDateISO"] { batchMeta.updatedAt["roastDateIso"] = ts }
            if let ts = lot.fieldUpdatedAtMs["openedDateISO"] { batchMeta.updatedAt["openedOn"] = ts }
            if let ts = lot.fieldUpdatedAtMs["lotCode"] { batchMeta.updatedAt["lotCode"] = ts }
            if let ts = lot.fieldUpdatedAtMs["priceCents"] { batchMeta.updatedAt["priceCents"] = ts }
            if let ts = lot.fieldUpdatedAtMs["currency"] { batchMeta.updatedAt["currency"] = ts }
            if let ts = lot.fieldUpdatedAtMs["notes"] { batchMeta.updatedAt["remark"] = ts }
            if let ts = lot.fieldUpdatedAtMs[BeanMetadataStore.freezeStateClockKey] {
                batchMeta.updatedAt[BeanMetadataStore.freezeStateClockKey] = ts
                batchMeta.updatedAt["storageStatus"] = ts
            }
            if let sanitizedBatch = try? BeanMetadataStore.sanitizeBatchMetadata(batchMeta), !sanitizedBatch.isEmpty {
                targetBatchMeta[lot.id] = sanitizedBatch
            }
        }

        if targetBeanMeta != localBeanMeta || targetBatchMeta != localBatchMeta {
            let targetURL = sandbox.filesDirectory.appendingPathComponent(BeanMetadataStore.fileName)
            try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
            if targetBeanMeta.isEmpty && targetBatchMeta.isEmpty {
                _ = DurableFileStore.removeDurable(at: targetURL)
                changed = true
            } else {
                let stagedMetaURL = tempDir.appendingPathComponent(BeanMetadataStore.fileName)
                let stagedMeta = try BeanMetadataStore(fileURL: stagedMetaURL, clock: self.nowMs)
                for beanId in targetBeanMeta.keys.sorted() {
                    try await stagedMeta.putBeanMetadata(beanId: beanId, metadata: targetBeanMeta[beanId]!)
                }
                for batchId in targetBatchMeta.keys.sorted() {
                    try await stagedMeta.putBatchMetadata(batchId: batchId, metadata: targetBatchMeta[batchId]!)
                }
                if let bytes = try DurableFileStore.readData(at: stagedMetaURL) {
                    guard DurableFileStore.writeAtomicDurable(data: bytes, to: targetURL) else {
                        throw CoffeeHubBridgeError.ioError("failed to persist merged bean metadata")
                    }
                    changed = true
                }
            }
        }

        return changed
    }

    private func applyMergedBrewOverlays(
        mergedOverlays: [CoffeeHubBrewOverlay],
        mergedLotsById: [String: CoffeeHubBeanLot],
        remoteBrewsById: [String: CoffeeHubBrewRecord],
        localJournalById: [String: BrewJournalEntry],
        localReviewsById: [String: ShotReviewResult],
        localHistoryById: [String: ShotHistoryEntry]
    ) async throws -> Bool {
        var changed = false
        let overlaysById = Dictionary(uniqueKeysWithValues: mergedOverlays.map { ($0.brewId, $0) })
        let localHistoryIds = Set(localHistoryById.keys)

        // 1. Apply brew overlays & deletions to BrewJournalStore.
        // Synthesize missing BrewJournalEntry rows from ShotHistoryStore or OpenHOYI immutable brews
        // so cross-device journal notes/ratings/grind/dose/bean overrides never drop in `.nativePrivateUbiquity` mode.
        var targetJournal = localJournalById
        let candidateJournalBrewIds = Set(overlaysById.keys)
            .union(remoteBrewsById.values.filter { $0.originApp == CoffeeHubSyncSpec.originAppOpenHoyi }.map(\.brewId))
            .sorted()

        for brewId in candidateJournalBrewIds {
            let overlay = overlaysById[brewId]
            if overlay?.brewDeletedAtMs != nil {
                if targetJournal.removeValue(forKey: brewId) != nil {
                    changed = true
                }
                continue
            }

            let existingEntry = targetJournal[brewId]
            var entry: BrewJournalEntry
            var synthesized = false
            if let existingEntry {
                entry = existingEntry
            } else if let historyEntry = localHistoryById[brewId],
                      historyEntry.status != .notStarted,
                      !historyEntry.status.isUnsettled {
                let baseNotes = Self.seedJournalNotes(
                    from: remoteBrewsById[brewId],
                    mergedLotsById: mergedLotsById
                )
                entry = BrewJournalEntry(
                    observation: BrewJournalObservation(shotHistoryEntry: historyEntry),
                    notes: baseNotes
                )
                synthesized = true
            } else if let remoteBrew = remoteBrewsById[brewId],
                      remoteBrew.originApp == CoffeeHubSyncSpec.originAppOpenHoyi,
                      ShotHistoryStore.isValidShotId(brewId) {
                let obs = Self.synthesizeJournalObservation(from: remoteBrew)
                let baseNotes = Self.seedJournalNotes(
                    from: remoteBrew,
                    mergedLotsById: mergedLotsById
                )
                entry = BrewJournalEntry(observation: obs, notes: baseNotes)
                synthesized = true
            } else {
                continue
            }

            var notes = entry.notes
            var mutated = false
            if let overlay {
                if let rating = overlay.rating, (1...5).contains(rating), notes.rating != rating {
                    notes.rating = rating
                    mutated = true
                }
                if let taste = overlay.tasteNotes, !taste.isEmpty {
                    let clean = Self.clampUTF16(taste, maxUnits: 16_000)
                    if notes.taste != clean {
                        notes.taste = clean
                        mutated = true
                    }
                }
                if let nextAdj = overlay.nextAdjustment, !nextAdj.isEmpty {
                    let clean = Self.clampUTF16(nextAdj, maxUnits: 16_000)
                    if notes.nextAdjustment != clean {
                        notes.nextAdjustment = clean
                        mutated = true
                    }
                }
                if let exp = overlay.curveExpectation, !exp.isEmpty {
                    let clean = Self.clampUTF16(exp, maxUnits: 16_000)
                    if notes.curveExpectation != clean {
                        notes.curveExpectation = clean
                        mutated = true
                    }
                }
                if let grind = overlay.grindSettingOverride, !grind.isEmpty {
                    let clean = Self.clampUTF16(grind, maxUnits: 16_000)
                    if notes.grind != clean {
                        notes.grind = clean
                        mutated = true
                    }
                }
                if let dose = overlay.doseMgOverride, dose > 0, notes.doseMg != dose {
                    notes.doseMg = dose
                    mutated = true
                }
                if let lotOverride = overlay.beanLotIdOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !lotOverride.isEmpty {
                    let (resolvedId, resolvedName) = Self.resolveJournalBeanPair(
                        lotOrBeanId: lotOverride,
                        fallbackSnapshotName: remoteBrewsById[brewId]?.beanNameSnapshot ?? notes.beanName,
                        mergedLotsById: mergedLotsById
                    )
                    if notes.beanId != resolvedId || notes.beanName != resolvedName {
                        notes.beanId = resolvedId
                        notes.beanName = resolvedName
                        mutated = true
                    }
                }
                if mutated {
                    let latestOverlayTs = overlay.fieldUpdatedAtMs.values.max()
                    if let latestOverlayTs, latestOverlayTs > (notes.notesUpdatedAtMs ?? 0) {
                        notes.notesUpdatedAtMs = latestOverlayTs
                    }
                }
            }

            // Guarantee BrewJournalStore invariant: `(beanId == nil) == (beanName == nil)`.
            if let existingBeanId = notes.beanId?.trimmingCharacters(in: .whitespacesAndNewlines), !existingBeanId.isEmpty {
                let (_, resolvedName) = Self.resolveJournalBeanPair(
                    lotOrBeanId: existingBeanId,
                    fallbackSnapshotName: notes.beanName ?? remoteBrewsById[brewId]?.beanNameSnapshot,
                    mergedLotsById: mergedLotsById
                )
                notes.beanId = Self.clampUTF16(existingBeanId, maxUnits: 256)
                notes.beanName = resolvedName
            } else {
                notes.beanId = nil
                notes.beanName = nil
            }

            if mutated || (synthesized && (notes != BrewJournalNotes() || remoteBrewsById[brewId]?.originApp == CoffeeHubSyncSpec.originAppOpenHoyi)) {
                entry = BrewJournalEntry(observation: entry.observation, notes: notes)
                targetJournal[brewId] = entry
                changed = true
            }
        }

        if targetJournal != localJournalById {
            let targetURL = sandbox.filesDirectory.appendingPathComponent(BrewJournalStore.fileName)
            try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
            if targetJournal.isEmpty {
                _ = DurableFileStore.removeDurable(at: targetURL)
            } else {
                let tempDir = try makePrivateTempDirectory(prefix: "openhoyi-coffeehub-journal")
                defer { try? FileManager.default.removeItem(at: tempDir) }
                let stagedURL = tempDir.appendingPathComponent(BrewJournalStore.fileName)
                let stagedStore = try BrewJournalStore(fileURL: stagedURL)
                let ordered = targetJournal.values.sorted { lhs, rhs in
                    if lhs.observation.startedAtMs != rhs.observation.startedAtMs {
                        return lhs.observation.startedAtMs < rhs.observation.startedAtMs
                    }
                    return lhs.observation.id < rhs.observation.id
                }
                for entry in ordered {
                    do {
                        try await stagedStore.observe(entry.observation)
                        if entry.notes != BrewJournalNotes() {
                            try await stagedStore.edit(id: entry.observation.id, notes: entry.notes)
                        }
                    } catch {
                        continue
                    }
                }
                if let bytes = try DurableFileStore.readData(at: stagedURL) {
                    guard DurableFileStore.writeAtomicDurable(data: bytes, to: targetURL) else {
                        throw CoffeeHubBridgeError.ioError("failed to persist merged brew journal")
                    }
                }
            }
        }

        // 2. Apply `aiShortReview` & deletions to ShotReviewAttemptsStore.
        var targetReviews = localReviewsById
        for (brewId, overlay) in overlaysById {
            if overlay.brewDeletedAtMs != nil {
                if targetReviews.removeValue(forKey: brewId) != nil {
                    changed = true
                }
                continue
            }
            if let text = overlay.aiShortReview,
               !text.isEmpty,
               ShotHistoryStore.isValidShotId(brewId),
               (1...ShotReviewAttemptsStore.maxResponseChars).contains(text.utf16.count),
               (localHistoryIds.contains(brewId) || targetJournal[brewId] != nil || remoteBrewsById[brewId]?.originApp == CoffeeHubSyncSpec.originAppOpenHoyi) {
                let nextResult = ShotReviewResult(status: .ready, text: text)
                if targetReviews[brewId] != nextResult {
                    targetReviews[brewId] = nextResult
                    changed = true
                }
            }
        }

        if targetReviews != localReviewsById {
            let targetURL = sandbox.filesDirectory.appendingPathComponent(ShotReviewAttemptsStore.fileName)
            try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
            if targetReviews.isEmpty {
                _ = DurableFileStore.removeDurable(at: targetURL)
            } else {
                var root: [String: Any] = [:]
                for (id, result) in targetReviews {
                    var row: [String: Any] = ["status": result.status.rawValue]
                    if let text = result.text {
                        row["text"] = text
                    }
                    root[id] = row
                }
                let encoded = try JSONSerialization.data(
                    withJSONObject: root,
                    options: [.sortedKeys, .withoutEscapingSlashes]
                )
                if (try? PassthroughDocumentValidator.validateShotReviewAttempts(encoded)) != nil {
                    guard DurableFileStore.writeAtomicDurable(data: encoded, to: targetURL) else {
                        throw CoffeeHubBridgeError.ioError("failed to persist merged shot reviews")
                    }
                }
            }
        }

        // 3. Remove deleted shots from local ShotHistoryStore (and sample TSVs).
        let deletedLocalIds = overlaysById.values
            .filter { $0.brewDeletedAtMs != nil && localHistoryIds.contains($0.brewId) }
            .map(\.brewId)
        if !deletedLocalIds.isEmpty {
            let historyStore = try ShotHistoryStore(sandbox: sandbox, nowMs: self.nowMs)
            for shotId in deletedLocalIds where ShotHistoryStore.isValidShotId(shotId) {
                _ = try? await historyStore.delete(id: shotId)
                try? await historyStore.deleteSamples(id: shotId)
                changed = true
            }
        }

        return changed
    }

    // MARK: - Telemetry Summary & Field Mapping Helpers

    private struct TelemetrySummary {
        var peakPressureBar: Double?
        var peakFlowMlPerSec: Double?
        var firstDropSec: Double?
        var waterTempC: Double?
    }

    private func loadShotTelemetrySummary(
        historyStore: ShotHistoryStore,
        shotId: String
    ) async -> TelemetrySummary {
        let points = (try? await historyStore.loadSamples(id: shotId)) ?? []
        guard !points.isEmpty else { return TelemetrySummary() }
        var peakP: Int = 0
        var peakF: Int = 0
        var firstDropMs: Int64?
        var tempSum: Double = 0
        var tempCount: Int = 0

        for pt in points {
            if pt.pressureTenthsBar > peakP { peakP = pt.pressureTenthsBar }
            if pt.machineFlowTenthsMlPerSecond > peakF { peakF = pt.machineFlowTenthsMlPerSecond }
            if firstDropMs == nil {
                let weight = pt.beverageHundredthsGram ?? pt.weightHundredthsGram ?? 0
                if weight >= 50 { // >= 0.5 g first drop threshold
                    firstDropMs = pt.elapsedMs
                }
            }
            if pt.displayTemperatureHundredthsC > 0 {
                tempSum += Double(pt.displayTemperatureHundredthsC) / 100.0
                tempCount += 1
            }
        }

        return TelemetrySummary(
            peakPressureBar: peakP > 0 ? Double(peakP) / 10.0 : nil,
            peakFlowMlPerSec: peakF > 0 ? Double(peakF) / 10.0 : nil,
            firstDropSec: firstDropMs.map { Double($0) / 1_000.0 },
            waterTempC: tempCount > 0 ? ((tempSum / Double(tempCount)) * 10.0).rounded() / 10.0 : nil
        )
    }

    private static func synthesizeJournalObservation(from brew: CoffeeHubBrewRecord) -> BrewJournalObservation {
        let curveId: String = {
            let trimmed = brew.recipeOrCurveName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "unknown" : clampUTF16(trimmed, maxUnits: 256)
        }()
        let startedAt = max(0, brew.startedAtMs)
        let elapsed = brew.durationMs.map { max(0, $0) }
        let endedAt = elapsed.map { startedAt + $0 }
        let weightHundredths: Int? = brew.initialYieldMg.flatMap { mg in
            let hundredths = mg / 10
            guard hundredths >= Int64(Int32.min), hundredths <= Int64(Int32.max) else { return nil }
            return Int(hundredths)
        }
        let slot: Int? = brew.openHoyiSummary?.slotLabel.flatMap { label -> Int? in
            let upper = label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if upper == "LEVER" { return ShotHistoryStore.rightLeverSlot }
            if upper.hasPrefix("M"), let n = Int(upper.dropFirst()), (1...8).contains(n) {
                return n
            }
            return nil
        }
        let reason = brew.openHoyiSummary?.stopReason.map { clampUTF16($0, maxUnits: 16_000) }
        return BrewJournalObservation(
            id: clampUTF16(brew.brewId, maxUnits: 256),
            curveId: curveId,
            startedAtMs: startedAt,
            endedAtMs: endedAt,
            elapsedMs: elapsed,
            status: .ended,
            reason: reason,
            weightHundredthsGram: weightHundredths,
            slot: slot
        )
    }

    private static func seedJournalNotes(
        from brew: CoffeeHubBrewRecord?,
        mergedLotsById: [String: CoffeeHubBeanLot]
    ) -> BrewJournalNotes {
        guard let brew else { return BrewJournalNotes() }
        var notes = BrewJournalNotes()
        if let rawLotId = brew.initialBeanLotId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawLotId.isEmpty {
            let (resolvedId, resolvedName) = resolveJournalBeanPair(
                lotOrBeanId: rawLotId,
                fallbackSnapshotName: brew.beanNameSnapshot,
                mergedLotsById: mergedLotsById
            )
            notes.beanId = resolvedId
            notes.beanName = resolvedName
        }
        if let dose = brew.initialDoseMg, dose > 0 {
            notes.doseMg = dose
        }
        if let grind = brew.initialGrindSetting?.trimmingCharacters(in: .whitespacesAndNewlines), !grind.isEmpty {
            notes.grind = clampUTF16(grind, maxUnits: 16_000)
        }
        return notes
    }

    private static func resolveJournalBeanPair(
        lotOrBeanId: String,
        fallbackSnapshotName: String?,
        mergedLotsById: [String: CoffeeHubBeanLot]
    ) -> (beanId: String, beanName: String) {
        let trimmedInput = lotOrBeanId.trimmingCharacters(in: .whitespacesAndNewlines)
        let lot = mergedLotsById[trimmedInput]
            ?? mergedLotsById.values.first(where: { $0.openHoyiBeanId == trimmedInput && $0.deletedAtMs == nil })
            ?? mergedLotsById.values.first(where: { $0.openHoyiBeanId == trimmedInput })
        let resolvedBeanIdRaw = lot?.openHoyiBeanId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? lot!.openHoyiBeanId!.trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmedInput
        let resolvedBeanId = clampUTF16(resolvedBeanIdRaw, maxUnits: 256)

        let candidates: [String?] = [
            lot?.name,
            fallbackSnapshotName,
            resolvedBeanId,
        ]
        let chosenName = candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? resolvedBeanId
        return (resolvedBeanId, clampUTF16(chosenName, maxUnits: 4_096))
    }

    private static func sanitizeLedgerAdjustReason(_ raw: String?, fallback: String) -> String {
        let stripped = BeanMetadataStore.stripControlChars(raw ?? "", allowNewline: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = stripped.isEmpty ? (fallback.isEmpty ? "manual_adjust" : fallback) : stripped
        return clampUTF16(chosen, maxUnits: BeanInventoryStore.maxTextLengthUTF16)
    }

    private static func clampUTF16(_ raw: String, maxUnits: Int) -> String {
        guard maxUnits > 0, raw.utf16.count > maxUnits else { return raw }
        var count = 0
        var end = raw.startIndex
        for idx in raw.indices {
            let units = raw[idx].utf16.count
            if count + units > maxUnits { break }
            count += units
            end = raw.index(after: idx)
        }
        return String(raw[..<end])
    }

    public static func extractLegacyBeanShelfId(from link: BeanSyncLink?) -> String? {
        guard let link else { return nil }
        if link.linkId.hasPrefix("bs:") {
            let stripped = String(link.linkId.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { return stripped }
        }
        let ext = link.externalBeanId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ext.isEmpty {
            if ext.hasPrefix("bs:") {
                let stripped = String(ext.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                return stripped.isEmpty ? nil : stripped
            }
            return ext
        }
        return nil
    }

    private static func splitFlavorTags(_ raw: String) -> [String] {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return raw
            .components(separatedBy: " · ")
            .flatMap { $0.components(separatedBy: "\n") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func toCoffeeHubBrewStyle(_ openHoyiStyle: String) -> String {
        switch openHoyiStyle.uppercased() {
        case BeanMetadataStore.styleEsp: return "ESPRESSO"
        case BeanMetadataStore.styleHand: return "FILTER"
        case BeanMetadataStore.styleOmni: return "OMNI"
        default: return "OMNI"
        }
    }

    private static func fromCoffeeHubBrewStyle(_ coffeeHubStyle: String) -> String {
        switch coffeeHubStyle.uppercased() {
        case "ESPRESSO", BeanMetadataStore.styleEsp: return BeanMetadataStore.styleEsp
        case "FILTER", BeanMetadataStore.styleHand: return BeanMetadataStore.styleHand
        case "OMNI": return BeanMetadataStore.styleOmni
        default: return BeanMetadataStore.styleOmni
        }
    }

    private func makePrivateTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }
}
