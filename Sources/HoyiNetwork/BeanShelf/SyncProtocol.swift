import Foundation

/// Wire protocol constants, 9 routes, headers, error codes, capabilities, and domain helpers
/// for the OpenHOYI <-> BeanShelf LAN bidirectional sync protocol (v1).
public enum SyncProtocol {
    public static let protocolVersion: Int = 1
    public static let minCompatibleVersion: Int = 1

    public static let defaultPortRelease: UInt16 = LanWireIdentity.liveBeanShelfPort
    public static let defaultPortMock: UInt16 = LanWireIdentity.mockBeanShelfPort

    /// Apple Bonjour / DNS-SD service type (without trailing dot, matching `NSBonjourServices`).
    public static let serviceType = "_openhoyi-sync._tcp"
    /// Android NSD service type with trailing dot.
    public static let nsdServiceType = "_openhoyi-sync._tcp."
    public static let serviceNamePrefix = "OpenHOYI-"

    // MARK: - Bonjour / NSD TXT Keys

    public static let txtVersion = "v"
    public static let txtServerId = "sid"
    public static let txtAppId = "app"
    public static let txtBuildType = "bt"
    public static let txtDeviceName = "dn"

    // MARK: - Wire App IDs (decoupled from self-signed Bundle ID)

    public static let appIdOpenHoyi = LanWireIdentity.liveServerAppId
    public static let appIdOpenHoyiMock = LanWireIdentity.mockServerAppId
    public static let appIdBeanShelf = "com.cjz.beanshelf"

    // MARK: - Limits & Security Windows

    public static let maxBodyBytes: Int = 4 * 1024 * 1024
    public static let connectTimeoutMs: Int64 = 5_000
    public static let readTimeoutMs: Int64 = 15_000

    public static let clockSkewMaxMs: Int64 = 300_000
    public static let nonceWindowMs: Int64 = 300_000
    public static let nonceMaxEntries: Int = 4_096
    public static let minNonceLength: Int = 8
    public static let maxNonceLength: Int = 128

    public static let pairPinTTLMs: Int64 = 60_000
    public static let pairMaxFailures: Int = 5
    public static let pairLockoutMs: Int64 = 300_000
    public static let sessionRetentionMs: Int64 = 600_000
    public static let balanceEpsilonMg: Int64 = 50

    // MARK: - HTTP Headers

    public static let headerProtocol = "X-Sync-Protocol"
    public static let headerClientId = "X-Client-Id"
    public static let headerTimestampMs = "X-Timestamp-Ms"
    public static let headerNonce = "X-Nonce"
    public static let headerSignature = "X-Signature"

    // MARK: - 9 Wire Endpoints

    public static let pathHello = "/v1/hello"
    public static let pathPairRequest = "/v1/pair/request"
    public static let pathPairPoll = "/v1/pair/poll"
    public static let pathSessionBegin = "/v1/sync/session/begin"
    public static let pathReconcileLinks = "/v1/sync/reconcile-links"
    public static let pathSyncBeans = "/v1/sync/beans"
    public static let pathSyncLedger = "/v1/sync/ledger"
    public static let pathSyncBrews = "/v1/sync/brews"
    public static let pathSessionCommit = "/v1/sync/session/commit"

    public static let allPaths: [String] = [
        pathHello,
        pathPairRequest,
        pathPairPoll,
        pathSessionBegin,
        pathReconcileLinks,
        pathSyncBeans,
        pathSyncLedger,
        pathSyncBrews,
        pathSessionCommit,
    ]

    public static let syncPaths: Set<String> = [
        pathSessionBegin,
        pathReconcileLinks,
        pathSyncBeans,
        pathSyncLedger,
        pathSyncBrews,
        pathSessionCommit,
    ]

    // MARK: - Error Codes

    public static let errBadRequest = "BAD_REQUEST"
    public static let errUnauthorized = "UNAUTHORIZED"
    public static let errClockSkew = "CLOCK_SKEW"
    public static let errReplayNonce = "REPLAY_NONCE"
    public static let errRateLimited = "RATE_LIMITED"
    public static let errNotFound = "NOT_FOUND"
    public static let errPayloadTooLarge = "PAYLOAD_TOO_LARGE"
    public static let errIncompatibleVersion = "INCOMPATIBLE_VERSION"
    public static let errServiceUnavailable = "SERVICE_UNAVAILABLE"
    public static let errInternal = "INTERNAL_ERROR"

    // MARK: - Pairing Statuses

    public static let pairStatusPending = "PENDING_APPROVAL"
    public static let pairStatusApproved = "APPROVED"
    public static let pairStatusRejected = "REJECTED"
    public static let pairStatusExpired = "EXPIRED"
    public static let pairStatusRateLimited = "RATE_LIMITED"

    // MARK: - Link & Event Prefixes

    public static let linkPrefixBeanShelf = "bs:"
    public static let linkPrefixOpenHoyi = "hy:"

    public static let eventPrefixSyncReconcile = "sync-reconcile:"
    public static let eventPrefixSyncAdd = "sync-add:"
    public static let eventPrefixSyncFloorClamp = "sync-floor-clamp:"
    public static let eventPrefixCellarLog = "cellar-log:"
    public static let eventPrefixShotDose = "shot-dose:"
    public static let eventPrefixShotRevert = "shot-revert:"

    // MARK: - Warning Codes

    public static let warnBalanceFloorClamped = "BALANCE_FLOOR_CLAMPED"

    // MARK: - Domain Statuses & Enums

    public static let statusStock = "STOCK"
    public static let statusChilled = "CHILLED"
    public static let statusFrozen = "FROZEN"
    public static let statusTransit = "TRANSIT"
    public static let statusDone = "DONE"

    public static let styleHand = "HAND"
    public static let styleEsp = "ESP"
    public static let styleOmni = "OMNI"

    public static let ledgerKindIn = "IN"
    public static let ledgerKindOut = "OUT"
    public static let ledgerKindBrewManual = "BREW_MANUAL"
    public static let ledgerKindConsume = "CONSUME"
    public static let ledgerKindAdjust = "ADJUST"

    public static let brewModeEspresso = "ESPRESSO"
    public static let brewModeAutoPour = "AUTO_POUR"
    public static let brewModeCustomGroup = "CUSTOM_GROUP"
    public static let brewModeManualLever = "MANUAL_LEVER"
    public static let brewModeRightLever = "RIGHT_LEVER"

    public static let durationSourceMachine = "MACHINE"
    public static let durationSourceSampleCoverage = "SAMPLE_COVERAGE"

    // MARK: - Capabilities (5)

    public static let capBeanV3 = "bean_v3"
    public static let capLedgerV1 = "ledger_v1"
    public static let capBrewV1 = "brew_v1"
    public static let capBrewRevertV1 = "brew_revert_v1"
    public static let capTelemetrySummaryV1 = "telemetry_summary_v1"

    public static let defaultCapabilities: [String] = [
        capBeanV3,
        capLedgerV1,
        capBrewV1,
        capBrewRevertV1,
        capTelemetrySummaryV1,
    ]

    // MARK: - Deterministic ID & Classification Helpers

    public static func beanShelfLinkId(_ externalBeanId: String) -> String {
        "\(linkPrefixBeanShelf)\(externalBeanId)"
    }

    public static func openHoyiLinkId(_ localBatchId: String) -> String {
        "\(linkPrefixOpenHoyi)\(localBatchId)"
    }

    public static func reconcileEventId(_ linkId: String) -> String {
        "\(eventPrefixSyncReconcile)\(linkId):1"
    }

    public static func syncAddEventId(peerId: String, externalBeanId: String) -> String {
        "\(eventPrefixSyncAdd)\(peerId):\(externalBeanId)"
    }

    public static func floorClampEventId(_ sourceEventId: String) -> String {
        "\(eventPrefixSyncFloorClamp)\(sourceEventId)"
    }

    public static func isInternalSyncEventId(_ eventId: String?) -> Bool {
        guard let eventId else { return false }
        return eventId.hasPrefix(eventPrefixSyncReconcile)
            || eventId.hasPrefix(eventPrefixSyncAdd)
            || eventId.hasPrefix(eventPrefixSyncFloorClamp)
            || eventId.hasPrefix(eventPrefixCellarLog)
    }

    public static func isArchivedStorageStatus(_ status: String) -> Bool {
        status == statusDone || status == statusFrozen
    }

    public static func isSyncEligibleNewCellarStatus(_ status: String) -> Bool {
        status == statusStock || status == statusChilled
    }

    public static func extractShotId(from eventId: String) -> String? {
        if eventId.hasPrefix(eventPrefixShotDose) {
            let stripped = String(eventId.dropFirst(eventPrefixShotDose.count))
            return stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : stripped
        }
        if eventId.hasPrefix(eventPrefixShotRevert) {
            let stripped = String(eventId.dropFirst(eventPrefixShotRevert.count))
            return stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : stripped
        }
        return nil
    }
}
