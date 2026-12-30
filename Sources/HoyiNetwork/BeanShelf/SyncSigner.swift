import CryptoKit
import Foundation
import Security

/// HMAC-SHA256 request signing & constant-time verification, 6-digit pairing PIN generation,
/// 256-bit Base64URL auth token generation, and ±300s clock-skew validation.
public enum SyncSigner {

    /// Generates an unbiased cryptographically random 6-digit pairing PIN (`"000000"..."999999"`).
    public static func generatePin() -> String {
        let range: UInt32 = 1_000_000
        let limit = UInt32.max - (UInt32.max % range)
        while true {
            let candidate = randomUInt32()
            if candidate < limit {
                return String(format: "%06u", candidate % range)
            }
        }
    }

    /// Alias matching upstream `SyncSigner.generatePin6()`.
    public static func generatePin6() -> String {
        generatePin()
    }

    /// Generates a 256-bit random auth token encoded as 43-char Base64URL without `=` padding.
    public static func generateAuthToken() -> String {
        base64UrlEncode(randomBytes(count: 32))
    }

    /// Generates a 16-byte random lowercase hex nonce (32 characters).
    public static func generateNonceHex() -> String {
        toLowerHex(randomBytes(count: 16))
    }

    public static func sha256Hex(_ utf8: String) -> String {
        sha256Hex(Data(utf8.utf8))
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return toLowerHex(digest)
    }

    public static func hmacSha256Hex(secret: String, payload: String) -> String {
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: key)
        return toLowerHex(mac)
    }

    /// Builds the 5-line canonical signing input:
    /// `<UPPER_METHOD>\n<PATH_NO_QUERY>\n<TIMESTAMP_MS>\n<NONCE>\n<LOWER_SHA256_RAW_BODY>`
    public static func canonicalSigningInput(
        method: String,
        path: String,
        timestampMs: Int64,
        nonce: String,
        bodySha256Hex: String
    ) -> String {
        let upperMethod = method.uppercased()
        let pathNoQuery: String
        if let qIdx = path.firstIndex(of: "?") {
            pathNoQuery = String(path[..<qIdx])
        } else {
            pathNoQuery = path
        }
        return "\(upperMethod)\n\(pathNoQuery)\n\(timestampMs)\n\(nonce)\n\(bodySha256Hex.lowercased())"
    }

    public static func signRequest(
        authToken: String,
        method: String,
        path: String,
        timestampMs: Int64,
        nonce: String,
        body: Data
    ) -> String {
        let input = canonicalSigningInput(
            method: method,
            path: path,
            timestampMs: timestampMs,
            nonce: nonce,
            bodySha256Hex: sha256Hex(body)
        )
        return hmacSha256Hex(secret: authToken, payload: input)
    }

    public static func verifyRequest(
        authToken: String,
        method: String,
        path: String,
        timestampMs: Int64,
        nonce: String,
        body: Data,
        providedSignatureHex: String
    ) -> Bool {
        guard !authToken.isEmpty, !providedSignatureHex.isEmpty else {
            return false
        }
        let expected = signRequest(
            authToken: authToken,
            method: method,
            path: path,
            timestampMs: timestampMs,
            nonce: nonce,
            body: body
        )
        return constantTimeEquals(expected, providedSignatureHex.lowercased())
    }

    /// Checks whether `|requestTimestampMs - nowMs| <= maxSkewMs` safely without `Int64.min` overflow.
    public static func isTimestampWithinWindow(
        requestTimestampMs: Int64,
        nowMs: Int64,
        maxSkewMs: Int64 = SyncProtocol.clockSkewMaxMs
    ) -> Bool {
        guard maxSkewMs >= 0 else { return false }
        let (diff, overflow) = requestTimestampMs.subtractingReportingOverflow(nowMs)
        if overflow || diff == Int64.min {
            return false
        }
        return abs(diff) <= maxSkewMs
    }

    /// Constant-time UTF-8 byte comparison to eliminate signature/PIN timing side channels.
    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let lhs = Array(a.utf8)
        let rhs = Array(b.utf8)
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<lhs.count {
            diff |= lhs[index] ^ rhs[index]
        }
        return diff == 0
    }

    /// Base64URL encoding without `=` padding (RFC 4648 §5).
    public static func base64UrlEncode(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Private Cryptographic Helpers

    private static let hexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)

    private static func toLowerHex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var out: [UInt8] = []
        for byte in bytes {
            out.append(hexAlphabet[Int(byte >> 4)])
            out.append(hexAlphabet[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: max(1, count))
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // Cryptographically safe fallback using Swift's SystemRandomNumberGenerator (arc4random_buf on Darwin).
            var rng = SystemRandomNumberGenerator()
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...UInt8.max, using: &rng)
            }
        }
        return Data(bytes)
    }

    private static func randomUInt32() -> UInt32 {
        var value: UInt32 = 0
        let status = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
        if status == errSecSuccess {
            return value
        }
        var rng = SystemRandomNumberGenerator()
        return rng.next()
    }
}

/// Sliding-window anti-replay nonce cache (`clientId:nonce`, nonce length 8...128, 5m window, 4096 cap).
/// Prunes expired entries first, then evicts the oldest FIFO entry when at capacity.
public struct NonceCache: Sendable {
    private struct Entry: Sendable {
        let key: String
        let timestampMs: Int64
    }

    public let windowMs: Int64
    public let maxEntries: Int

    private var seen: [String: Int64] = [:]
    private var order: [Entry] = []
    private var head: Int = 0

    public var count: Int {
        seen.count
    }

    public init(
        windowMs: Int64 = SyncProtocol.nonceWindowMs,
        maxEntries: Int = SyncProtocol.nonceMaxEntries
    ) {
        self.windowMs = max(1, windowMs)
        self.maxEntries = max(1, maxEntries)
    }

    /// Returns `true` if the nonce is valid and fresh (recording it); returns `false` if invalid or replayed.
    public mutating func checkAndRecord(clientId: String, nonce: String, nowMs: Int64) -> Bool {
        guard !clientId.isEmpty,
              nonce.count >= SyncProtocol.minNonceLength,
              nonce.count <= SyncProtocol.maxNonceLength else {
            return false
        }

        evictExpired(nowMs: nowMs)
        let key = "\(clientId):\(nonce)"
        if seen[key] != nil {
            return false
        }

        while seen.count >= maxEntries {
            if !evictOldestActive() {
                seen.removeAll()
                order.removeAll(keepingCapacity: true)
                head = 0
                break
            }
        }

        seen[key] = nowMs
        order.append(Entry(key: key, timestampMs: nowMs))
        compactIfNeeded()
        return true
    }

    public mutating func clear() {
        seen.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
        head = 0
    }

    private mutating func evictExpired(nowMs: Int64) {
        while head < order.count {
            let entry = order[head]
            guard let recordedTs = seen[entry.key], recordedTs == entry.timestampMs else {
                head += 1
                continue
            }
            if nowMs - entry.timestampMs > windowMs {
                seen.removeValue(forKey: entry.key)
                head += 1
            } else {
                break
            }
        }
        compactIfNeeded()
    }

    @discardableResult
    private mutating func evictOldestActive() -> Bool {
        while head < order.count {
            let entry = order[head]
            head += 1
            if let recordedTs = seen[entry.key], recordedTs == entry.timestampMs {
                seen.removeValue(forKey: entry.key)
                return true
            }
        }
        return false
    }

    private mutating func compactIfNeeded() {
        if head > 1_024 && head * 2 >= order.count {
            order.removeFirst(head)
            head = 0
        }
    }
}

/// Dual-dimension pairing brute-force limiter tracking both `clientId` and `ip:<remoteAddress>`.
/// Locks either dimension for 5 minutes after 5 consecutive failures.
public struct PinRateLimiter: Sendable {
    private struct FailureState: Sendable {
        var failureCount: Int = 0
        var lockedUntilMs: Int64 = 0
    }

    public let maxFailures: Int
    public let lockoutMs: Int64

    private var states: [String: FailureState] = [:]

    public init(
        maxFailures: Int = SyncProtocol.pairMaxFailures,
        lockoutMs: Int64 = SyncProtocol.pairLockoutMs
    ) {
        self.maxFailures = max(1, maxFailures)
        self.lockoutMs = max(1_000, lockoutMs)
    }

    /// Returns remaining lockout seconds (`> 0`) if either `clientId` or `ip:<remoteAddress>` is locked, else `0`.
    public mutating func lockedRetryAfterSeconds(
        clientId: String,
        remoteAddress: String,
        nowMs: Int64
    ) -> Int {
        var maxRetry = 0
        if !clientId.isEmpty {
            maxRetry = max(maxRetry, retrySeconds(forKey: clientId, nowMs: nowMs))
        }
        if !remoteAddress.isEmpty {
            maxRetry = max(maxRetry, retrySeconds(forKey: "ip:\(remoteAddress)", nowMs: nowMs))
        }
        return maxRetry
    }

    /// Records a failed pairing attempt against both `clientId` and `ip:<remoteAddress>`.
    public mutating func recordFailure(
        clientId: String,
        remoteAddress: String,
        nowMs: Int64
    ) -> (locked: Bool, retryAfterSeconds: Int) {
        var clientLocked = false
        if !clientId.isEmpty {
            clientLocked = recordFailure(forKey: clientId, nowMs: nowMs)
        }
        var ipLocked = false
        if !remoteAddress.isEmpty {
            ipLocked = recordFailure(forKey: "ip:\(remoteAddress)", nowMs: nowMs)
        }
        let locked = clientLocked || ipLocked
        let retrySec = locked ? lockedRetryAfterSeconds(clientId: clientId, remoteAddress: remoteAddress, nowMs: nowMs) : 0
        return (locked, retrySec)
    }

    /// Records a failure strictly on `clientId` (e.g. manual rejection of an interactive pair request).
    @discardableResult
    public mutating func recordClientFailure(clientId: String, nowMs: Int64) -> Bool {
        guard !clientId.isEmpty else { return false }
        return recordFailure(forKey: clientId, nowMs: nowMs)
    }

    /// Clears failure counters for `clientId` and (when non-empty) `ip:<remoteAddress>` upon successful pair.
    public mutating func clear(clientId: String, remoteAddress: String = "") {
        if !clientId.isEmpty {
            states.removeValue(forKey: clientId)
        }
        if !remoteAddress.isEmpty {
            states.removeValue(forKey: "ip:\(remoteAddress)")
        }
    }

    public mutating func clearAll() {
        states.removeAll()
    }

    private mutating func retrySeconds(forKey key: String, nowMs: Int64) -> Int {
        guard var entry = states[key] else { return 0 }
        if entry.lockedUntilMs > nowMs {
            let remainingMs = entry.lockedUntilMs - nowMs
            return Int(max(1, (remainingMs + 999) / 1_000))
        }
        if entry.lockedUntilMs > 0 {
            entry.lockedUntilMs = 0
            entry.failureCount = 0
            states[key] = entry
        }
        return 0
    }

    private mutating func recordFailure(forKey key: String, nowMs: Int64) -> Bool {
        var entry = states[key] ?? FailureState()
        if entry.lockedUntilMs > 0 && entry.lockedUntilMs <= nowMs {
            entry.lockedUntilMs = 0
            entry.failureCount = 0
        }
        if entry.lockedUntilMs > nowMs {
            states[key] = entry
            return true
        }
        entry.failureCount += 1
        if entry.failureCount >= maxFailures {
            entry.lockedUntilMs = nowMs + lockoutMs
            entry.failureCount = 0
            states[key] = entry
            return true
        }
        states[key] = entry
        return false
    }
}
