import CryptoKit
import Foundation
import HoyiData
import Testing
@testable import HoyiNetwork

@Suite("BeanShelf SyncProtocol, Signer, QR, DTOs, Matcher & Secrets")
struct BeanShelfSyncSignerAndMatcherTests {

    // MARK: - Protocol Constants

    @Test("Protocol constants, 9 routes, 5 capabilities, and prefix helpers match wire contract")
    func protocolConstantsAndHelpersMatchWireContract() {
        #expect(SyncProtocol.protocolVersion == 1)
        #expect(SyncProtocol.minCompatibleVersion == 1)
        #expect(SyncProtocol.serviceType == "_openhoyi-sync._tcp")
        #expect(SyncProtocol.defaultPortRelease == 19731)
        #expect(SyncProtocol.defaultPortMock == 19732)
        #expect(SyncProtocol.clockSkewMaxMs == 300_000)
        #expect(SyncProtocol.nonceWindowMs == 300_000)
        #expect(SyncProtocol.nonceMaxEntries == 4096)
        #expect(SyncProtocol.pairPinTTLMs == 60_000)
        #expect(SyncProtocol.pairMaxFailures == 5)
        #expect(SyncProtocol.pairLockoutMs == 300_000)

        #expect(SyncProtocol.allPaths.count == 9)
        #expect(SyncProtocol.allPaths == [
            "/v1/hello",
            "/v1/pair/request",
            "/v1/pair/poll",
            "/v1/sync/session/begin",
            "/v1/sync/reconcile-links",
            "/v1/sync/beans",
            "/v1/sync/ledger",
            "/v1/sync/brews",
            "/v1/sync/session/commit",
        ])
        #expect(SyncProtocol.defaultCapabilities == [
            "bean_v3",
            "ledger_v1",
            "brew_v1",
            "brew_revert_v1",
            "telemetry_summary_v1",
        ])

        #expect(SyncProtocol.beanShelfLinkId("1001") == "bs:1001")
        #expect(SyncProtocol.openHoyiLinkId("batch-1") == "hy:batch-1")
        #expect(SyncProtocol.reconcileEventId("bs:1001") == "sync-reconcile:bs:1001:1")
        #expect(SyncProtocol.syncAddEventId(peerId: "cli-1", externalBeanId: "1001") == "sync-add:cli-1:1001")
        #expect(SyncProtocol.floorClampEventId("cellar-log:9") == "sync-floor-clamp:cellar-log:9")

        #expect(SyncProtocol.isInternalSyncEventId("sync-reconcile:bs:1:1"))
        #expect(SyncProtocol.isInternalSyncEventId("sync-add:cli:1"))
        #expect(SyncProtocol.isInternalSyncEventId("sync-floor-clamp:ev1"))
        #expect(SyncProtocol.isInternalSyncEventId("cellar-log:42"))
        #expect(!SyncProtocol.isInternalSyncEventId("shot-dose:s1"))
        #expect(!SyncProtocol.isInternalSyncEventId("manual-adj-1"))

        #expect(SyncProtocol.extractShotId(from: "shot-dose:shot-42") == "shot-42")
        #expect(SyncProtocol.extractShotId(from: "shot-revert:shot-42") == "shot-42")
        #expect(SyncProtocol.extractShotId(from: "shot-dose:") == nil)
        #expect(SyncProtocol.extractShotId(from: "adj-1") == nil)

        #expect(SyncProtocol.isArchivedStorageStatus("DONE"))
        #expect(SyncProtocol.isArchivedStorageStatus("FROZEN"))
        #expect(!SyncProtocol.isArchivedStorageStatus("STOCK"))
        #expect(SyncProtocol.isSyncEligibleNewCellarStatus("STOCK"))
        #expect(SyncProtocol.isSyncEligibleNewCellarStatus("CHILLED"))
        #expect(!SyncProtocol.isSyncEligibleNewCellarStatus("TRANSIT"))
        #expect(!SyncProtocol.isSyncEligibleNewCellarStatus("DONE"))
        #expect(!SyncProtocol.isSyncEligibleNewCellarStatus("FROZEN"))
    }

    // MARK: - HMAC-SHA256 Signing & Verification

    @Test("HMAC-SHA256 5-line canonical vector verifies and rejects any tampering")
    func hmacGoldenVectorAndTamperRejection() {
        let token = SyncSigner.generateAuthToken()
        #expect(token.count == 43)
        #expect(!token.contains("+"))
        #expect(!token.contains("/"))
        #expect(!token.contains("="))

        let nonce = SyncSigner.generateNonceHex()
        #expect(nonce.count == 32)
        #expect(nonce.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) })

        // Independent golden vector verification against CryptoKit directly
        let fixedToken = "test-secret-token-0123456789abcdef"
        let body = Data("{\"hello\":\"世界\"}".utf8)
        let ts: Int64 = 1_766_218_000_000
        let fixedNonce = "0123456789abcdef0123456789abcdef"

        let expectedBodySha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let expectedCanonical = "POST\n/v1/sync/beans\n1766218000000\n\(fixedNonce)\n\(expectedBodySha)"
        #expect(SyncSigner.canonicalSigningInput(
            method: "post",
            path: "/v1/sync/beans?ignored=1",
            timestampMs: ts,
            nonce: fixedNonce,
            bodySha256Hex: expectedBodySha.uppercased()
        ) == expectedCanonical)

        let expectedMac = HMAC<SHA256>.authenticationCode(
            for: Data(expectedCanonical.utf8),
            using: SymmetricKey(data: Data(fixedToken.utf8))
        ).map { String(format: "%02x", $0) }.joined()

        let sig = SyncSigner.signRequest(
            authToken: fixedToken,
            method: "POST",
            path: "/v1/sync/beans",
            timestampMs: ts,
            nonce: fixedNonce,
            body: body
        )
        #expect(sig.count == 64)
        #expect(sig == expectedMac)

        #expect(SyncSigner.verifyRequest(
            authToken: fixedToken,
            method: "POST",
            path: "/v1/sync/beans",
            timestampMs: ts,
            nonce: fixedNonce,
            body: body,
            providedSignatureHex: sig
        ))
        #expect(SyncSigner.verifyRequest(
            authToken: fixedToken,
            method: "post",
            path: "/v1/sync/beans",
            timestampMs: ts,
            nonce: fixedNonce,
            body: body,
            providedSignatureHex: sig.uppercased()
        ))

        // Any single field mutation must fail verification
        #expect(!SyncSigner.verifyRequest(authToken: fixedToken, method: "GET", path: "/v1/sync/beans", timestampMs: ts, nonce: fixedNonce, body: body, providedSignatureHex: sig))
        #expect(!SyncSigner.verifyRequest(authToken: fixedToken, method: "POST", path: "/v1/sync/ledger", timestampMs: ts, nonce: fixedNonce, body: body, providedSignatureHex: sig))
        #expect(!SyncSigner.verifyRequest(authToken: fixedToken, method: "POST", path: "/v1/sync/beans", timestampMs: ts + 1, nonce: fixedNonce, body: body, providedSignatureHex: sig))
        #expect(!SyncSigner.verifyRequest(authToken: fixedToken, method: "POST", path: "/v1/sync/beans", timestampMs: ts, nonce: fixedNonce + "0", body: body, providedSignatureHex: sig))
        #expect(!SyncSigner.verifyRequest(authToken: fixedToken, method: "POST", path: "/v1/sync/beans", timestampMs: ts, nonce: fixedNonce, body: Data("{}".utf8), providedSignatureHex: sig))
        #expect(!SyncSigner.verifyRequest(authToken: "wrong-token", method: "POST", path: "/v1/sync/beans", timestampMs: ts, nonce: fixedNonce, body: body, providedSignatureHex: sig))
        #expect(!SyncSigner.verifyRequest(authToken: "", method: "POST", path: "/v1/sync/beans", timestampMs: ts, nonce: fixedNonce, body: body, providedSignatureHex: sig))
        #expect(!SyncSigner.verifyRequest(authToken: fixedToken, method: "POST", path: "/v1/sync/beans", timestampMs: ts, nonce: fixedNonce, body: body, providedSignatureHex: ""))

        #expect(SyncSigner.constantTimeEquals("abc123", "abc123"))
        #expect(!SyncSigner.constantTimeEquals("abc123", "abc124"))
        #expect(!SyncSigner.constantTimeEquals("abc123", "abc12"))
    }

    // MARK: - PIN, Clock Skew, NonceCache & Dual-Dimension Rate Limiter

    @Test("PIN format, ±300s clock skew window, and 4096-entry 5m sliding NonceCache")
    func pinClockSkewAndNonceCache4096Eviction() {
        for _ in 0..<20 {
            let pin = SyncSigner.generatePin()
            #expect(pin.count == 6)
            #expect(pin.allSatisfy { ("0"..."9").contains($0) })
        }

        let now: Int64 = 1_766_218_000_000
        #expect(SyncSigner.isTimestampWithinWindow(requestTimestampMs: now, nowMs: now))
        #expect(SyncSigner.isTimestampWithinWindow(requestTimestampMs: now + 300_000, nowMs: now))
        #expect(SyncSigner.isTimestampWithinWindow(requestTimestampMs: now - 300_000, nowMs: now))
        #expect(!SyncSigner.isTimestampWithinWindow(requestTimestampMs: now + 300_001, nowMs: now))
        #expect(!SyncSigner.isTimestampWithinWindow(requestTimestampMs: now - 300_001, nowMs: now))
        #expect(!SyncSigner.isTimestampWithinWindow(requestTimestampMs: Int64.min, nowMs: now))

        var cache = NonceCache(windowMs: SyncProtocol.nonceWindowMs, maxEntries: 4096)
        // Length bounds: 8...128
        let emptyClientOk = cache.checkAndRecord(clientId: "", nonce: "12345678", nowMs: now)
        let shortNonceOk = cache.checkAndRecord(clientId: "cli-1", nonce: "1234567", nowMs: now)
        let longNonceOk = cache.checkAndRecord(clientId: "cli-1", nonce: String(repeating: "a", count: 129), nowMs: now)
        let firstValidOk = cache.checkAndRecord(clientId: "cli-1", nonce: "12345678", nowMs: now)
        let replaySameClientOk = cache.checkAndRecord(clientId: "cli-1", nonce: "12345678", nowMs: now + 1_000)
        // Different client can reuse identical nonce string
        let otherClientOk = cache.checkAndRecord(clientId: "cli-2", nonce: "12345678", nowMs: now + 1_000)
        // After 5m sliding window expires, original client nonce is accepted again
        let expiredReuseOk = cache.checkAndRecord(clientId: "cli-1", nonce: "12345678", nowMs: now + 300_001)

        #expect(!emptyClientOk)
        #expect(!shortNonceOk)
        #expect(!longNonceOk)
        #expect(firstValidOk)
        #expect(!replaySameClientOk)
        #expect(otherClientOk)
        #expect(expiredReuseOk)

        // 4096 capacity FIFO eviction
        cache.clear()
        let baseTs: Int64 = now + 1_000_000
        for idx in 0..<4096 {
            let n = String(format: "nonce-%06d", idx)
            let ok = cache.checkAndRecord(clientId: "cli-cap", nonce: n, nowMs: baseTs + Int64(idx))
            #expect(ok)
        }
        #expect(cache.count == 4096)
        // 4097th entry evicts nonce-000000 while nonce-000001 remains rejected
        let entry4096Ok = cache.checkAndRecord(clientId: "cli-cap", nonce: "nonce-004096", nowMs: baseTs + 4096)
        #expect(entry4096Ok)
        #expect(cache.count == 4096)
        let replayEntry1Ok = cache.checkAndRecord(clientId: "cli-cap", nonce: "nonce-000001", nowMs: baseTs + 4097)
        let evictedEntry0Ok = cache.checkAndRecord(clientId: "cli-cap", nonce: "nonce-000000", nowMs: baseTs + 4098)
        #expect(!replayEntry1Ok)
        #expect(evictedEntry0Ok)
    }

    @Test("PinRateLimiter enforces dual clientId + ip:<addr> 5-failure 5-minute lockout")
    func pinRateLimiterDualClientAndIpFiveFailLockout() {
        var limiter = PinRateLimiter()
        let t0: Int64 = 1_766_218_000_000

        // 1) Rotating clientId from the SAME IP locks ip:<addr> on 5th attempt
        for idx in 1...4 {
            let outcome = limiter.recordFailure(clientId: "rot-cli-\(idx)", remoteAddress: "192.168.1.50", nowMs: t0)
            #expect(!outcome.locked)
            #expect(outcome.retryAfterSeconds == 0)
        }
        let fifthIp = limiter.recordFailure(clientId: "rot-cli-5", remoteAddress: "192.168.1.50", nowMs: t0)
        #expect(fifthIp.locked)
        #expect(fifthIp.retryAfterSeconds == 300)

        // Brand-new clientId from same locked IP is blocked
        let sameIpRetry = limiter.lockedRetryAfterSeconds(clientId: "brand-new-cli", remoteAddress: "192.168.1.50", nowMs: t0 + 10_000)
        #expect(sameIpRetry == 290)
        // Different clientId from a clean IP is NOT blocked
        let cleanIpRetry = limiter.lockedRetryAfterSeconds(clientId: "brand-new-cli", remoteAddress: "192.168.1.51", nowMs: t0 + 10_000)
        #expect(cleanIpRetry == 0)

        // 2) Rotating IP from the SAME clientId locks clientId on 5th attempt
        for idx in 1...4 {
            let outcome = limiter.recordFailure(clientId: "fixed-cli", remoteAddress: "10.0.0.\(idx)", nowMs: t0)
            #expect(!outcome.locked)
        }
        let fifthClient = limiter.recordFailure(clientId: "fixed-cli", remoteAddress: "10.0.0.5", nowMs: t0)
        #expect(fifthClient.locked)
        #expect(fifthClient.retryAfterSeconds == 300)
        let sameClientRetry = limiter.lockedRetryAfterSeconds(clientId: "fixed-cli", remoteAddress: "10.0.0.99", nowMs: t0 + 5_000)
        #expect(sameClientRetry == 295)

        // 3) After 5 minutes lockout expires cleanly
        let expiredRetry = limiter.lockedRetryAfterSeconds(clientId: "fixed-cli", remoteAddress: "192.168.1.50", nowMs: t0 + 300_001)
        #expect(expiredRetry == 0)

        // 4) Clear resets failures
        _ = limiter.recordFailure(clientId: "clear-me", remoteAddress: "192.168.1.77", nowMs: t0 + 400_000)
        limiter.clear(clientId: "clear-me", remoteAddress: "192.168.1.77")
        for _ in 1...4 {
            let outcome = limiter.recordFailure(clientId: "clear-me", remoteAddress: "192.168.1.77", nowMs: t0 + 400_000)
            #expect(!outcome.locked)
        }
    }

    // MARK: - Pairing QR Codec

    @Test("SyncPairingQRCodec roundtrips UTF-8 device names and validates malformed URIs")
    func pairingQRCodecRoundTripAndValidation() throws {
        let payload = SyncPairingQRPayload(
            protocolVersion: 1,
            host: "192.168.31.108",
            port: 19731,
            pin: "482916",
            serverId: "hoyi-srv-1234",
            serverAppId: "io.openhoyi.mobile",
            serverBuildType: "release",
            deviceName: "吧台平板 OpenHOYI iPad"
        )
        let uri = try SyncPairingQRCodec.encode(payload)
        #expect(uri.hasPrefix("openhoyi://sync-pair?v=1&"))

        let decoded = try #require(SyncPairingQRCodec.decode(uri))
        #expect(decoded == payload)

        // Android URLEncoder uses '+' for spaces in query values
        let androidEncoded = "openhoyi://sync-pair?v=1&host=192.168.31.108&port=19731&pin=482916&sid=hoyi-srv-1234&app=io.openhoyi.mobile&bt=release&dn=OpenHOYI+iPad"
        let androidDecoded = try #require(SyncPairingQRCodec.decode(androidEncoded))
        #expect(androidDecoded.deviceName == "OpenHOYI iPad")

        #expect(SyncPairingQRCodec.decode("https://example.com") == nil)
        #expect(SyncPairingQRCodec.decode("openhoyi://mcp-pair?v=1&host=192.168.1.2&port=19733&sid=abc") == nil)
        #expect(SyncPairingQRCodec.decode("openhoyi://sync-pair?v=1&host=192.168.1.2&port=99999&sid=abc") == nil)
        #expect(SyncPairingQRCodec.decode("openhoyi://sync-pair?v=1&host=&port=19731&sid=abc") == nil)
        #expect(SyncPairingQRCodec.decode("openhoyi://sync-pair?v=0&host=192.168.1.2&port=19731&sid=abc") == nil)
    }

    // MARK: - Wire DTO Explicit Null vs Omitted Semantics

    @Test("SyncDTOs preserve explicit JSON null vs omitted fields matching Android wire codec")
    func dtoWireEncodingPreservesExplicitNullVsOmittedFields() throws {
        // PairResponse: authToken MUST be explicit null when nil; message & retryAfterSeconds omitted when nil/0
        let pairResp = PairResponse(
            pairSessionId: "ps-1",
            status: SyncProtocol.pairStatusPending,
            expiresInSeconds: 58,
            authToken: nil,
            message: nil,
            retryAfterSeconds: 0
        )
        let pairData = try SyncDTOCodec.encode(pairResp)
        let pairJSON = try #require(try JSONSerialization.jsonObject(with: pairData) as? [String: Any])
        #expect(pairJSON["authToken"] is NSNull)
        #expect(pairJSON["message"] == nil)
        #expect(pairJSON["retryAfterSeconds"] == nil)
        #expect(try SyncDTOCodec.decode(PairResponse.self, from: pairData) == pairResp)

        // MatchedLink: reconcileEventId explicit null
        let matched = MatchedLink(
            linkId: "bs:1001",
            externalBeanId: "1001",
            localBeanId: "b1",
            localBatchId: "bat1",
            reconcileEventId: nil,
            reconcileDeltaMg: 0,
            alignedBalanceMg: 150_000
        )
        let matchedData = try SyncDTOCodec.encode(matched)
        let matchedJSON = try #require(try JSONSerialization.jsonObject(with: matchedData) as? [String: Any])
        #expect(matchedJSON["reconcileEventId"] is NSNull)

        // BeanSnapshotDto: explicit nulls for nullable numbers, omit empty IDs and false roastDateCleared
        let bean = BeanSnapshotDto(linkId: "hy:bat1", name: "瑰夏", initialMg: 200_000, balanceMg: 180_000)
        let beanData = try SyncDTOCodec.encode(bean)
        let beanJSON = try #require(try JSONSerialization.jsonObject(with: beanData) as? [String: Any])
        #expect(beanJSON["agtron"] is NSNull)
        #expect(beanJSON["restDays"] is NSNull)
        #expect(beanJSON["peakDays"] is NSNull)
        #expect(beanJSON["defaultDoseMg"] is NSNull)
        #expect(beanJSON["priceCents"] is NSNull)
        #expect(beanJSON["rating"] is NSNull)
        #expect(beanJSON["externalBeanId"] == nil)
        #expect(beanJSON["roastDateCleared"] == nil)
        #expect(beanJSON["openedOnIso"] == nil)
        #expect(try SyncDTOCodec.decode(BeanSnapshotDto.self, from: beanData) == bean)

        // BrewRecordDto: explicit nulls for optional telemetry, omit recipeShareUrl when empty, emit backfill flags when true
        let brew = BrewRecordDto(
            shotId: "shot-1",
            linkId: "bs:1001",
            deductEventId: nil,
            startedAtMs: 1_000,
            endedAtMs: 29_000,
            doseMg: 18_000,
            deductedDoseMg: 0,
            stockAlreadySettled: true,
            historicalBackfill: true,
            durationSeconds: 28
        )
        let brewData = try SyncDTOCodec.encode(brew)
        let brewJSON = try #require(try JSONSerialization.jsonObject(with: brewData) as? [String: Any])
        #expect(brewJSON["deductEventId"] is NSNull)
        #expect(brewJSON["firstDropMs"] is NSNull)
        #expect(brewJSON["rating"] is NSNull)
        #expect(brewJSON["recipeShareUrl"] == nil)
        #expect((brewJSON["historicalBackfill"] as? Bool) == true)
        #expect((brewJSON["stockAlreadySettled"] as? Bool) == true)
        #expect(try SyncDTOCodec.decode(BrewRecordDto.self, from: brewData) == brew)
    }

    // MARK: - SyncMatcher

    @Test("SyncMatcher normalizes Chinese/English names, bridges flavor delimiters, and matches 1:1 with ±1d tolerance")
    func syncMatcherNormalizationFlavorBridgeAndAutoClaiming() {
        #expect(SyncMatcher.normalizeName(" 埃塞 · 班莎 - ＳＯＥ ") == "埃塞班莎soe")
        #expect(SyncMatcher.normalizeName("Dukes_Blend / ") == "dukesblend")

        let notes = SyncMatcher.splitFlavorNotes("草莓、柑橘，红茶;白桃\n蜂蜜")
        #expect(notes == ["草莓", "柑橘", "红茶", "白桃", "蜂蜜"])
        #expect(SyncMatcher.joinFlavorForOpenHoyi(notes, maxChars: 300) == "草莓 · 柑橘 · 红茶 · 白桃 · 蜂蜜")
        #expect(SyncMatcher.joinFlavorForOpenHoyi(notes, maxChars: 7) == "草莓 · 柑橘")
        #expect(SyncMatcher.joinFlavorForBeanShelf(notes) == "草莓、柑橘、红茶、白桃、蜂蜜")

        let c1 = UnlinkedCellarBean(externalBeanId: "1001", name: "埃塞-班莎 日晒", roastDateIso: "2026-12-01", initialMg: 250_000, balanceMg: 160_000, status: SyncProtocol.statusStock)
        let c2 = UnlinkedCellarBean(externalBeanId: "1002", name: "在途瑰夏", roastDateIso: "2026-12-10", initialMg: 100_000, balanceMg: 100_000, status: SyncProtocol.statusTransit)
        let c3 = UnlinkedCellarBean(externalBeanId: "1003", name: "Dukes Blend", roastDateIso: "", initialMg: 500_000, balanceMg: 400_000, status: SyncProtocol.statusChilled)
        let c4 = UnlinkedCellarBean(externalBeanId: "1004", name: "日期差两天", roastDateIso: "2026-12-05", initialMg: 200_000, balanceMg: 200_000, status: SyncProtocol.statusStock)

        let s1Archived = ServerBeanSummary(linkId: "", localBeanId: "b-1", localBatchId: "batch-1-archived", name: "埃塞 班莎 日晒", roastDateIso: "2026-12-01", initialMg: 250_000, balanceMg: 160_000, archived: true, storageStatus: SyncProtocol.statusDone)
        let s1Active = ServerBeanSummary(linkId: "", localBeanId: "b-1", localBatchId: "batch-1-active", name: "埃塞 · 班莎 日晒", roastDateIso: "2026-12-02", initialMg: 250_000, balanceMg: 180_000, archived: false, storageStatus: SyncProtocol.statusStock)
        let s2Transit = ServerBeanSummary(linkId: "", localBeanId: "b-2", localBatchId: "batch-2", name: "在途瑰夏", roastDateIso: "2026-12-10", initialMg: 100_000, balanceMg: 100_000, archived: false, storageStatus: SyncProtocol.statusStock)
        let s3NoDate = ServerBeanSummary(linkId: "", localBeanId: "b-3", localBatchId: "batch-3", name: "dukes_blend", roastDateIso: "", initialMg: 503_000, balanceMg: 400_000, archived: false, storageStatus: SyncProtocol.statusStock)
        let s4FarDate = ServerBeanSummary(linkId: "", localBeanId: "b-4", localBatchId: "batch-4", name: "日期差两天", roastDateIso: "2026-12-07", initialMg: 200_000, balanceMg: 200_000, archived: false, storageStatus: SyncProtocol.statusStock)

        let pairs = SyncMatcher.matchExistingBeans(
            cellarBeans: [c1, c2, c3, c4],
            serverBeans: [s1Archived, s1Active, s2Transit, s3NoDate, s4FarDate]
        )
        #expect(pairs.count == 2)
        #expect(pairs[0].cellarBean.externalBeanId == "1001")
        #expect(pairs[0].serverBean.localBatchId == "batch-1-active")
        #expect(pairs[0].roastDayDiff == 1)
        #expect(pairs[1].cellarBean.externalBeanId == "1003")
        #expect(pairs[1].serverBean.localBatchId == "batch-3")
    }

    @Test("SyncMatcher field-level LWW merge and positive-first >=0g floor convergence")
    func syncMatcherFieldLwwAndBalanceFloorConvergence() {
        var local = BeanSnapshotDto(
            linkId: "bs:1001",
            localBeanId: "local-b1",
            localBatchId: "local-batch-1",
            name: "埃塞 班莎",
            roastLevel: "",
            openedOnIso: "2026-12-10",
            defaultDoseMg: 19_000,
            storageStatus: SyncProtocol.statusStock,
            flavorNotes: ["柑橘"],
            defaultCurveName: "经典 9 bar",
            lastGrind: "DF64 12.5"
        )
        local.fieldUpdatedAtMs = ["defaultDoseMg": 2000, "flavorNotes": 1000]

        var remote = BeanSnapshotDto(
            linkId: "bs:1001",
            externalBeanId: "1001",
            name: "埃塞 班莎",
            roaster: "治光师",
            roastLevel: "",
            defaultDoseMg: 18_000,
            storageStatus: SyncProtocol.statusDone,
            archived: true,
            flavorNotes: ["草莓", "红茶"]
        )
        remote.fieldUpdatedAtMs = [
            "defaultDoseMg": 1000,
            "flavorNotes": 3000,
            "roaster": 3000,
            "storageStatus": 3000,
        ]

        let res = SyncMatcher.mergeBeanFieldsLww(local: local, remote: remote)
        #expect(res.localChanged)
        #expect(res.remoteChanged)
        #expect(res.merged.defaultDoseMg == 19_000)
        #expect(res.merged.flavorNotes == ["草莓", "红茶"])
        #expect(res.merged.roaster == "治光师")
        #expect(res.merged.storageStatus == SyncProtocol.statusDone)
        #expect(res.merged.archived)
        #expect(res.merged.roastLevel == "")
        #expect(res.merged.defaultCurveName == "经典 9 bar")
        #expect(res.merged.lastGrind == "DF64 12.5")
        #expect(res.merged.openedOnIso == "2026-12-10")

        // Positive-first convergence avoids spurious floor clamp
        let neg = LedgerEventDto(eventId: "cellar-log:1", linkId: "bs:1", kind: SyncProtocol.ledgerKindOut, deltaMg: -15_000, occurredAtMs: 1_000)
        let pos = LedgerEventDto(eventId: "cellar-log:2", linkId: "bs:1", kind: SyncProtocol.ledgerKindIn, deltaMg: 20_000, occurredAtMs: 2_000)
        let plan1 = SyncMatcher.planBalanceConvergence(initialBalanceMg: 5_000, incomingEvents: [neg, pos])
        #expect(plan1.warnings.isEmpty)
        #expect(plan1.steps.map(\.eventId) == ["cellar-log:2", "cellar-log:1"])
        #expect(plan1.finalBalanceMg == 10_000)

        // True concurrent over-deduction inserts sync-floor-clamp:<eventId> and lands on 0mg
        let overdraw = LedgerEventDto(eventId: "cellar-log:99", linkId: "bs:1", kind: SyncProtocol.ledgerKindBrewManual, deltaMg: -15_000, occurredAtMs: 3_000, reason: "手冲 V60")
        let plan2 = SyncMatcher.planBalanceConvergence(initialBalanceMg: 2_000, incomingEvents: [overdraw])
        #expect(plan2.warnings.count == 1)
        #expect(plan2.warnings[0].code == SyncProtocol.warnBalanceFloorClamped)
        #expect(plan2.steps.count == 2)
        #expect(plan2.steps[0].isFloorClamp)
        #expect(plan2.steps[0].eventId == "sync-floor-clamp:cellar-log:99")
        #expect(plan2.steps[0].deltaMg == 13_000)
        #expect(!plan2.steps[1].isFloorClamp)
        #expect(plan2.steps[1].eventId == "cellar-log:99")
        #expect(plan2.steps[1].deltaMg == -15_000)
        #expect(plan2.finalBalanceMg == 0)
    }

    // MARK: - BeanSyncSecretsStore Vault Isolation

    @Test("BeanSyncSecretsStore stores serverId and peer tokens strictly in CredentialVault with zero disk files")
    func secretsStoreIsolatesToCredentialVaultWithZeroDiskCopy() async throws {
        let env = try TempNetworkSandbox(mode: .mock, prefix: "beanshelf-secrets")
        defer { env.cleanup() }

        let vault = InMemoryCredentialVault()
        let store = try BeanSyncSecretsStore(vault: vault) { "hoyi-srv-fixed-test" }
        #expect(await store.serverId() == "hoyi-srv-fixed-test")

        let device = BeanSyncPairedDevice(
            clientId: "cli-1",
            clientAppId: SyncProtocol.appIdBeanShelf,
            clientVersionName: "5.64.27",
            clientDeviceName: "Pixel 9",
            authToken: SyncSigner.generateAuthToken(),
            pairedAtMs: 1_000,
            lastConnectedAtMs: 1_000
        )
        try await store.savePairedDevice(device)
        try await store.touchLastConnected(clientId: "cli-1", nowMs: 2_500)

        // Reload in a brand-new actor from the same vault
        let reopened = try BeanSyncSecretsStore(vault: vault)
        #expect(await reopened.serverId() == "hoyi-srv-fixed-test")
        #expect(await reopened.authToken(for: "cli-1") == device.authToken)
        #expect(await reopened.findDevice(clientId: "cli-1")?.lastConnectedAtMs == 2_500)

        // Unpair removes token from vault
        #expect(try await reopened.unpairDevice(clientId: "cli-1"))
        #expect(await reopened.authToken(for: "cli-1") == nil)

        // Verify ZERO disk files leaked into sandbox files/ or network/
        let filesEntries = try FileManager.default.contentsOfDirectory(atPath: env.sandbox.filesDirectory.path)
        let networkEntries = try FileManager.default.contentsOfDirectory(atPath: env.sandbox.networkDirectory.path)
        #expect(filesEntries.isEmpty)
        #expect(networkEntries.isEmpty)
    }
}
