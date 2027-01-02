import Foundation

/// Authentication header strategy per native wire protocol.
public enum AiAuthHeaderStyle: Equatable, Sendable {
    /// `Authorization: Bearer <key>` (DeepSeek Official & OpenAI-compatible).
    case bearer
    /// `x-api-key: <key>` + `anthropic-version: 2023-06-01` (Anthropic Native).
    case anthropicApiKey
    /// `x-goog-api-key: <key>` header ONLY — NEVER URL query (Gemini Native).
    case geminiApiKey
}

/// Ephemeral, redirect-blocking, credential-scrubbing HTTP transport shared by all four
/// native wire-protocol adapters and DeepSeek auxiliary clients.
///
/// Security invariants:
/// - `URLSessionConfiguration.ephemeral` (nil URLCache, CookieStorage, CredentialStorage, TLS 1.2+).
/// - Unconditionally blocks ALL `3xx` redirects (`willPerformHTTPRedirection -> nil`).
/// - Injects credential header ONLY after `keyStore.isCurrent(revision:)` and `sendPermit()`,
///   scrubbing temporary key bytes with `memset_s`.
/// - Omits `Authorization` cleanly ONLY when `openAICompatible && allowLocalNetworkHTTP` and the
///   profile's Keychain slot is empty; enforces `8...512` visible ASCII keys for all HTTPS cloud profiles.
/// - Reads ZERO body bytes on HTTP `!= 400`, reads `<= 4,096 B` under `2s` watchdog on HTTP `400`.
/// - Retries ONLY on pre-write connect failures (`<= 5`, `1..16s`), immediately cancelled on key/profile mutation.
public final class AiSafeTransport: Sendable {
    public static let anthropicAPIVersion = "2023-06-01"

    public let keyStore: AiKeyStore
    public let diagnostics: AiDiagnosticRecorder
    public let retryPolicy: AiRetryPolicy

    private let protocolClasses: [AnyClass]?
    private let extraStaticHeaders: [String: String]

    public init(
        keyStore: AiKeyStore,
        diagnostics: AiDiagnosticRecorder = AiDiagnosticRecorder(),
        protocolClasses: [AnyClass]? = nil,
        extraStaticHeaders: [String: String] = [:],
        retryPolicy: AiRetryPolicy = AiRetryPolicy()
    ) {
        self.keyStore = keyStore
        self.diagnostics = diagnostics
        self.protocolClasses = protocolClasses
        self.extraStaticHeaders = extraStaticHeaders
        self.retryPolicy = retryPolicy
    }

    /// Executes a streaming HTTP 200 request, delivering raw wire chunks to `onChunk` and
    /// applying pre-write connect-only retries when `allowPreWriteRetry == true`.
    public func executeStream(
        baseRequest: URLRequest,
        profileId: String,
        protocolKind: AiProviderProtocol,
        authStyle: AiAuthHeaderStyle,
        allowEmptyApiKey: Bool,
        expectedRevision: UInt64,
        timeoutSeconds: TimeInterval,
        readTimeoutSeconds: TimeInterval? = nil,
        maxWireBytes: Int = AiChatPolicy.maxWireStreamBytes,
        allowPreWriteRetry: Bool,
        usedResponsesAPI: Bool? = nil,
        replayedReasoningCount: Int? = nil,
        sendPermit: @escaping @Sendable () -> Bool,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        let retryState = AiRetryState(policy: retryPolicy, wallBudgetSeconds: timeoutSeconds)
        var attempt = 0

        while true {
            attempt += 1
            guard !Task.isCancelled,
                  keyStore.isCurrent(revision: expectedRevision),
                  sendPermit() else {
                throw AiFailure(kind: .cancelled)
            }

            let authorizedRequest = try buildAuthorizedRequest(
                baseRequest: baseRequest,
                profileId: profileId,
                protocolKind: protocolKind,
                authStyle: authStyle,
                allowEmptyApiKey: allowEmptyApiKey,
                expectedRevision: expectedRevision,
                sendPermit: sendPermit
            )

            diagnostics.record(
                .requestStarted,
                protocolKind: protocolKind,
                attempt: attempt,
                usedResponsesAPI: usedResponsesAPI,
                replayedReasoningCount: replayedReasoningCount
            )

            let remaining = await retryState.remainingBudgetSeconds()
            let attemptTimeout = max(1, min(timeoutSeconds, remaining > 0 ? remaining : timeoutSeconds))

            do {
                try await runSingleStreamAttempt(
                    request: authorizedRequest,
                    protocolKind: protocolKind,
                    expectedRevision: expectedRevision,
                    timeoutSeconds: attemptTimeout,
                    readTimeoutSeconds: readTimeoutSeconds,
                    maxWireBytes: maxWireBytes,
                    retryState: retryState,
                    sendPermit: sendPermit,
                    onChunk: onChunk
                )
                diagnostics.record(.requestCompleted, protocolKind: protocolKind, httpStatus: 200, attempt: attempt)
                return
            } catch let failure as AiFailure {
                diagnostics.record(
                    .requestFailed,
                    protocolKind: protocolKind,
                    failureKind: failure.kind,
                    providerReason: failure.providerReason,
                    providerParameter: failure.providerParameter,
                    httpStatus: failure.httpStatus,
                    attempt: attempt
                )
                let shouldRetry = try await retryState.waitForNextRetryIfAllowed(
                    after: failure,
                    allowPreWriteRetry: allowPreWriteRetry,
                    keyStore: keyStore,
                    expectedRevision: expectedRevision,
                    sendPermit: sendPermit,
                    diagnostics: diagnostics,
                    protocolKind: protocolKind
                )
                if !shouldRetry {
                    throw failure
                }
            } catch is CancellationError {
                throw AiFailure(kind: .cancelled)
            } catch {
                throw AiFailure(kind: .network)
            }
        }
    }

    /// Executes a bounded non-streaming HTTP 200 request returning the complete body (`<= maxResponseBytes`).
    public func executeData(
        baseRequest: URLRequest,
        profileId: String,
        protocolKind: AiProviderProtocol,
        authStyle: AiAuthHeaderStyle,
        allowEmptyApiKey: Bool,
        expectedRevision: UInt64,
        timeoutSeconds: TimeInterval,
        maxResponseBytes: Int,
        allowPreWriteRetry: Bool,
        sendPermit: @escaping @Sendable () -> Bool
    ) async throws -> Data {
        final class DataAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer = Data()
            private let limit: Int

            init(limit: Int) {
                self.limit = limit
            }

            func append(_ chunk: Data) throws {
                try lock.withLock {
                    if buffer.count + chunk.count > limit {
                        throw AiFailure(kind: .protocol)
                    }
                    buffer.append(chunk)
                }
            }

            func reset() {
                lock.withLock { buffer.removeAll(keepingCapacity: false) }
            }

            func finish() -> Data {
                lock.withLock { buffer }
            }
        }

        let accumulator = DataAccumulator(limit: maxResponseBytes)
        try await executeStream(
            baseRequest: baseRequest,
            profileId: profileId,
            protocolKind: protocolKind,
            authStyle: authStyle,
            allowEmptyApiKey: allowEmptyApiKey,
            expectedRevision: expectedRevision,
            timeoutSeconds: timeoutSeconds,
            maxWireBytes: maxResponseBytes,
            allowPreWriteRetry: allowPreWriteRetry,
            sendPermit: sendPermit
        ) { chunk in
            try accumulator.append(chunk)
        }
        return accumulator.finish()
    }

    /// Performs a minimal, non-redirect, zero-retry connection check for a provider profile
    /// without mutating any user conversation or usage counter.
    public func testConnection(
        profile: AiProviderProfile,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool
    ) async throws -> AiCanonicalCompletion {
        let adapter = AiWireAdapterFactory.makeAdapter(for: profile.protocolKind, transport: self)
        let pingRequest = AiCanonicalTurnRequest(
            profile: profile,
            modelId: profile.modelId,
            systemPrompt: nil,
            messages: [AiCanonicalMessage(role: .user, text: "Reply OK.")],
            tools: [],
            thinkingEnabled: false,
            reasoningEffort: .low,
            maxTokens: 256,
            timeoutSeconds: AiChatPolicy.testConnectionTimeoutSeconds,
            maxResponseBytes: 16_384,
            allowPreWriteRetry: false
        )
        return try await adapter.streamTurn(
            pingRequest,
            expectedRevision: expectedRevision,
            sendPermit: sendPermit,
            onEvent: { _ in }
        )
    }

    // MARK: - Ephemeral Session & Credential Injection

    private func buildAuthorizedRequest(
        baseRequest: URLRequest,
        profileId: String,
        protocolKind: AiProviderProtocol,
        authStyle: AiAuthHeaderStyle,
        allowEmptyApiKey: Bool,
        expectedRevision: UInt64,
        sendPermit: @escaping @Sendable () -> Bool
    ) throws -> URLRequest {
        guard keyStore.isCurrent(revision: expectedRevision), sendPermit() else {
            throw AiFailure(kind: .cancelled)
        }

        // Enforce strict Gemini header-only key policy: query MUST stay strictly `alt=sse` (zero `key=`).
        if protocolKind == .geminiNative {
            guard baseRequest.url?.query == "alt=sse" else {
                throw AiFailure(kind: .endpointBlocked)
            }
        }

        // Only opt-in LAN HTTP openAICompatible allows omitting API key.
        let effectiveAllowEmpty = (protocolKind == .openAICompatible) && allowEmptyApiKey

        var request = baseRequest
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        for (name, value) in extraStaticHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        // Strip any pre-existing auth headers to prevent leakage across adapters.
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "x-api-key")
        request.setValue(nil, forHTTPHeaderField: "x-goog-api-key")

        do {
            try keyStore.withCredentialBytes(
                forProfileId: profileId,
                expectedRevision: expectedRevision,
                allowEmpty: effectiveAllowEmpty
            ) { maybeKeyBytes in
                guard keyStore.isCurrent(revision: expectedRevision), sendPermit() else {
                    throw AiFailure(kind: .cancelled)
                }
                switch authStyle {
                case .bearer:
                    if let keyBytes = maybeKeyBytes {
                        var headerBytes = Array("Bearer ".utf8) + keyBytes
                        defer { AiKeyCodec.scrub(&headerBytes) }
                        guard let headerValue = String(bytes: headerBytes, encoding: .utf8) else {
                            throw AiFailure(kind: .key)
                        }
                        request.setValue(headerValue, forHTTPHeaderField: "Authorization")
                    } else {
                        // Explicitly omit Authorization header cleanly for empty-key LAN Ollama/LM Studio.
                        request.setValue(nil, forHTTPHeaderField: "Authorization")
                    }

                case .anthropicApiKey:
                    guard let keyBytes = maybeKeyBytes,
                          let keyString = String(bytes: keyBytes, encoding: .utf8) else {
                        throw AiFailure(kind: .key)
                    }
                    request.setValue(keyString, forHTTPHeaderField: "x-api-key")
                    request.setValue(Self.anthropicAPIVersion, forHTTPHeaderField: "anthropic-version")

                case .geminiApiKey:
                    guard let keyBytes = maybeKeyBytes,
                          let keyString = String(bytes: keyBytes, encoding: .utf8) else {
                        throw AiFailure(kind: .key)
                    }
                    request.setValue(keyString, forHTTPHeaderField: "x-goog-api-key")
                }
            }
        } catch let failure as AiFailure {
            throw failure
        } catch let keyError as AiKeyStoreError {
            switch keyError {
            case .staleRevision:
                throw AiFailure(kind: .cancelled)
            case .missingApiKey, .invalidApiKey, .invalidProfileId, .failedWrite, .vaultUnavailable:
                throw AiFailure(kind: .key)
            }
        } catch {
            throw AiFailure(kind: .key)
        }

        return request
    }

    internal func makeEphemeralConfiguration(
        timeoutSeconds: TimeInterval,
        readTimeoutSeconds: TimeInterval? = nil
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.httpAdditionalHeaders = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        let effectiveReadTimeout = readTimeoutSeconds.map { min(timeoutSeconds, max(1, $0)) }
            ?? min(AiChatPolicy.readTimeoutSeconds, timeoutSeconds)
        config.timeoutIntervalForRequest = effectiveReadTimeout
        config.timeoutIntervalForResource = timeoutSeconds
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        return config
    }

    private func runSingleStreamAttempt(
        request: URLRequest,
        protocolKind: AiProviderProtocol,
        expectedRevision: UInt64,
        timeoutSeconds: TimeInterval,
        readTimeoutSeconds: TimeInterval?,
        maxWireBytes: Int,
        retryState: AiRetryState,
        sendPermit: @escaping @Sendable () -> Bool,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        let delegate = SafeStreamSessionDelegate(
            maxWireBytes: maxWireBytes,
            diagnostics: diagnostics,
            protocolKind: protocolKind
        )
        let config = makeEphemeralConfiguration(
            timeoutSeconds: timeoutSeconds,
            readTimeoutSeconds: readTimeoutSeconds
        )
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "io.openhoyi.ai.transport"

        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
        let task = session.dataTask(with: request)

        let mutationObserver = keyStore.observeMutation { _ in
            delegate.cancelExternally()
            task.cancel()
            session.invalidateAndCancel()
        }

        let timeoutWorkItem = DispatchWorkItem {
            delegate.triggerTimeout()
            task.cancel()
            session.invalidateAndCancel()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWorkItem)

        defer {
            timeoutWorkItem.cancel()
            keyStore.removeObserver(mutationObserver)
            task.cancel()
            session.invalidateAndCancel()
        }

        if Task.isCancelled || !keyStore.isCurrent(revision: expectedRevision) || !sendPermit() {
            throw AiFailure(kind: .cancelled)
        }

        do {
            try await withTaskCancellationHandler {
                task.resume()
                for try await chunk in delegate.stream {
                    if !keyStore.isCurrent(revision: expectedRevision) || !sendPermit() {
                        delegate.cancelExternally()
                        task.cancel()
                        throw AiFailure(kind: .cancelled)
                    }
                    try onChunk(chunk)
                }
                if delegate.didCrossWriteBoundary {
                    await retryState.markWriteBoundaryCrossed()
                }
                // Swift's AsyncThrowingStream.Iterator.next() returns nil upon Task cancellation
                // rather than throwing; re-check cancellation and sendPermit after loop exit so
                // adapters never treat an aborted stream as a truncated 0-byte EOF (.protocol).
                if Task.isCancelled
                    || delegate.wasExternallyCancelled
                    || !keyStore.isCurrent(revision: expectedRevision)
                    || !sendPermit() {
                    throw AiFailure(kind: .cancelled)
                }
            } onCancel: {
                delegate.cancelExternally()
                task.cancel()
                session.invalidateAndCancel()
            }
        } catch {
            if delegate.didCrossWriteBoundary {
                await retryState.markWriteBoundaryCrossed()
            }
            throw error
        }
    }
}

/// `URLSessionDataDelegate` enforcing:
/// 1. Unconditional redirect blocking (`willPerformHTTPRedirection -> nil`).
/// 2. Immediate `completionHandler(.cancel)` on HTTP `!= 200 && != 400` (literally 0 body bytes read).
/// 3. Bounded `<= 4,096 B` / `2.0s` watchdog body read on HTTP `400` mapped to closed-set `AiFailure`.
/// 4. Accurate pre-write vs post-write tracking for safe connect-only retries.
private final class SafeStreamSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private enum Mode {
        case awaitingHeaders
        case streaming200
        case readingError400
        case finished
    }

    private let lock = NSLock()
    private let maxWireBytes: Int
    private let diagnostics: AiDiagnosticRecorder
    private let protocolKind: AiProviderProtocol

    private var mode: Mode = .awaitingHeaders
    private var totalWireBytes: Int = 0
    private var error400Buffer = Data()
    private var error400Watchdog: DispatchWorkItem?
    private var sawRedirect = false
    private var redirectStatusCode: Int?
    private var writeStarted = false
    private var responseReceived = false
    private var externallyCancelled = false
    private var timedOut = false
    private var streamContinuation: AsyncThrowingStream<Data, Error>.Continuation?

    let stream: AsyncThrowingStream<Data, Error>

    var didCrossWriteBoundary: Bool {
        lock.withLock { writeStarted || responseReceived }
    }

    var wasExternallyCancelled: Bool {
        lock.withLock { externallyCancelled }
    }

    init(
        maxWireBytes: Int,
        diagnostics: AiDiagnosticRecorder,
        protocolKind: AiProviderProtocol
    ) {
        self.maxWireBytes = maxWireBytes
        self.diagnostics = diagnostics
        self.protocolKind = protocolKind

        var captured: AsyncThrowingStream<Data, Error>.Continuation?
        self.stream = AsyncThrowingStream<Data, Error> { continuation in
            captured = continuation
        }
        self.streamContinuation = captured
        super.init()
    }

    func cancelExternally() {
        let continuation: AsyncThrowingStream<Data, Error>.Continuation? = lock.withLock {
            externallyCancelled = true
            error400Watchdog?.cancel()
            error400Watchdog = nil
            guard mode != .finished else { return nil }
            mode = .finished
            let c = streamContinuation
            streamContinuation = nil
            return c
        }
        continuation?.finish(throwing: AiFailure(kind: .cancelled))
    }

    func triggerTimeout() {
        let (continuation, retryable): (AsyncThrowingStream<Data, Error>.Continuation?, Bool) = lock.withLock {
            timedOut = true
            error400Watchdog?.cancel()
            error400Watchdog = nil
            guard mode != .finished else { return (nil, false) }
            let canRetry = !writeStarted && !responseReceived
            mode = .finished
            let c = streamContinuation
            streamContinuation = nil
            return (c, canRetry)
        }
        continuation?.finish(throwing: AiFailure(kind: .timeout, isRetryablePreWrite: retryable))
    }

    // MARK: - URLSessionTaskDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let status = response.statusCode
        let continuation: AsyncThrowingStream<Data, Error>.Continuation? = lock.withLock {
            sawRedirect = true
            redirectStatusCode = status
            responseReceived = true
            guard mode != .finished else { return nil }
            mode = .finished
            let c = streamContinuation
            streamContinuation = nil
            return c
        }
        diagnostics.record(.redirectBlocked, protocolKind: protocolKind, failureKind: .redirectBlocked, httpStatus: status)
        completionHandler(nil)
        task.cancel()
        continuation?.finish(throwing: AiFailure(kind: .redirectBlocked, httpStatus: status, isRetryablePreWrite: false))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        if bytesSent > 0 || totalBytesSent > 0 {
            lock.withLock { writeStarted = true }
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            let cont = finishLocked()
            completionHandler(.cancel)
            cont?.finish(throwing: AiFailure(kind: .protocol))
            return
        }

        let status = http.statusCode

        // Check if redirect already blocked or status is 3xx.
        let alreadyRedirected: Bool = lock.withLock {
            responseReceived = true
            return sawRedirect
        }
        if alreadyRedirected || (300...399).contains(status) {
            let cont = finishLocked()
            completionHandler(.cancel)
            cont?.finish(throwing: AiFailure(kind: .redirectBlocked, httpStatus: status, isRetryablePreWrite: false))
            return
        }

        if status == 200 {
            let shouldAllow: Bool = lock.withLock {
                guard mode == .awaitingHeaders else { return false }
                mode = .streaming200
                return true
            }
            completionHandler(shouldAllow ? .allow : .cancel)
            return
        }

        if status == 400 {
            let shouldAllow: Bool = lock.withLock {
                guard mode == .awaitingHeaders else { return false }
                mode = .readingError400
                let watchdog = DispatchWorkItem { [weak self, weak dataTask] in
                    guard let self else { return }
                    let (cont, body) = self.finishError400Locked()
                    dataTask?.cancel()
                    if let cont {
                        cont.finish(throwing: AiHttpErrorPolicy.makeBadRequestFailure(body: body))
                    }
                }
                error400Watchdog = watchdog
                DispatchQueue.global().asyncAfter(
                    deadline: .now() + AiChatPolicy.error400ReadTimeoutSeconds,
                    execute: watchdog
                )
                return true
            }
            completionHandler(shouldAllow ? .allow : .cancel)
            return
        }

        // HTTP != 200 and != 400: cancel immediately and read ZERO bytes!
        let cont = finishLocked()
        completionHandler(.cancel)
        dataTask.cancel()
        cont?.finish(throwing: AiHttpErrorPolicy.mapNon400Status(status))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        enum Action {
            case yield(AsyncThrowingStream<Data, Error>.Continuation, Data)
            case fail(AsyncThrowingStream<Data, Error>.Continuation, AiFailure)
            case finish400Cap(AsyncThrowingStream<Data, Error>.Continuation, Data)
            case ignore
        }

        let action: Action = lock.withLock {
            switch mode {
            case .streaming200:
                guard let cont = streamContinuation else { return .ignore }
                totalWireBytes += data.count
                if totalWireBytes > maxWireBytes {
                    mode = .finished
                    streamContinuation = nil
                    return .fail(cont, AiFailure(kind: .protocol))
                }
                return .yield(cont, data)

            case .readingError400:
                let remaining = AiChatPolicy.maxError400BodyBytes - error400Buffer.count
                if remaining > 0 {
                    error400Buffer.append(data.prefix(remaining))
                }
                if error400Buffer.count >= AiChatPolicy.maxError400BodyBytes {
                    error400Watchdog?.cancel()
                    error400Watchdog = nil
                    mode = .finished
                    let cont = streamContinuation
                    streamContinuation = nil
                    if let cont {
                        return .finish400Cap(cont, error400Buffer)
                    }
                }
                return .ignore

            case .awaitingHeaders, .finished:
                return .ignore
            }
        }

        switch action {
        case .yield(let cont, let chunk):
            cont.yield(chunk)
        case .fail(let cont, let failure):
            dataTask.cancel()
            cont.finish(throwing: failure)
        case .finish400Cap(let cont, let body):
            dataTask.cancel()
            cont.finish(throwing: AiHttpErrorPolicy.makeBadRequestFailure(body: body))
        case .ignore:
            break
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        enum CompletionAction {
            case finishOK(AsyncThrowingStream<Data, Error>.Continuation)
            case finishError(AsyncThrowingStream<Data, Error>.Continuation, AiFailure)
            case none
        }

        let action: CompletionAction = lock.withLock {
            error400Watchdog?.cancel()
            error400Watchdog = nil
            guard mode != .finished, let cont = streamContinuation else {
                return .none
            }
            let previousMode = mode
            mode = .finished
            streamContinuation = nil

            if sawRedirect {
                return .finishError(cont, AiFailure(kind: .redirectBlocked, httpStatus: redirectStatusCode))
            }
            if externallyCancelled {
                return .finishError(cont, AiFailure(kind: .cancelled))
            }
            if timedOut {
                return .finishError(cont, AiFailure(kind: .timeout, isRetryablePreWrite: !writeStarted && !responseReceived))
            }
            if previousMode == .readingError400 {
                return .finishError(cont, AiHttpErrorPolicy.makeBadRequestFailure(body: error400Buffer))
            }
            if let error {
                let nsError = error as NSError
                let retryablePreWrite = !writeStarted && !responseReceived && Self.isPreWriteConnectError(nsError)
                if nsError.domain == NSURLErrorDomain && nsError.code == URLError.cancelled.rawValue {
                    return .finishError(cont, AiFailure(kind: .cancelled))
                }
                if nsError.domain == NSURLErrorDomain && nsError.code == URLError.timedOut.rawValue {
                    return .finishError(cont, AiFailure(kind: .timeout, isRetryablePreWrite: retryablePreWrite))
                }
                return .finishError(cont, AiFailure(kind: .network, isRetryablePreWrite: retryablePreWrite))
            }
            return .finishOK(cont)
        }

        switch action {
        case .finishOK(let cont):
            cont.finish()
        case .finishError(let cont, let failure):
            cont.finish(throwing: failure)
        case .none:
            break
        }
    }

    private func finishLocked() -> AsyncThrowingStream<Data, Error>.Continuation? {
        lock.withLock {
            error400Watchdog?.cancel()
            error400Watchdog = nil
            guard mode != .finished else { return nil }
            mode = .finished
            let cont = streamContinuation
            streamContinuation = nil
            return cont
        }
    }

    private func finishError400Locked() -> (AsyncThrowingStream<Data, Error>.Continuation?, Data) {
        lock.withLock {
            error400Watchdog?.cancel()
            error400Watchdog = nil
            guard mode == .readingError400 else { return (nil, Data()) }
            mode = .finished
            let cont = streamContinuation
            streamContinuation = nil
            return (cont, error400Buffer)
        }
    }

    private static func isPreWriteConnectError(_ nsError: NSError) -> Bool {
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch URLError.Code(rawValue: nsError.code) {
        case .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .notConnectedToInternet,
             .networkConnectionLost,
             .timedOut,
             .internationalRoamingOff,
             .callIsActive,
             .dataNotAllowed:
            return true
        default:
            return false
        }
    }
}
