import Foundation

public struct AiWebSearchResult: Codable, Equatable, Hashable, Sendable {
    public let title: String
    public let url: String
    public let snippet: String

    public init(title: String, url: String, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }
}

/// Public URL filter shared by `AiWebSearchClient` and `AiMarkdown`.
public enum AiWebSearch {
    public static let maxQueryChars = 512
    public static let maxResults = 10

    /// Permits only public `http`/`https` URLs on default ports (`80`/`443`) with zero userinfo
    /// and strictly rejects IP literals, `localhost`, `.local`, `.internal`, and single-label hosts.
    public static func safeUrl(_ raw: String) -> URL? {
        AiEndpointPolicy.isPublicHttpOrHttpsURL(raw)
    }
}

/// DeepSeek Official-only web search client targeting hardcoded `https://api.deepseek.com/v1/tools/search`.
public struct AiWebSearchClient: Sendable {
    private let transport: AiSafeTransport

    public init(transport: AiSafeTransport) {
        self.transport = transport
    }

    public func search(
        query: String,
        maxResults: Int = 5,
        profileId: String = AiProviderPresetCatalog.builtInDeepSeekProfileId,
        expectedRevision: UInt64,
        timeoutSeconds: TimeInterval = AiChatPolicy.readTimeoutSeconds,
        sendPermit: @escaping @Sendable () -> Bool
    ) async throws -> [AiWebSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= AiWebSearch.maxQueryChars else {
            throw AiFailure(kind: .badRequest, providerReason: .invalidRequest)
        }
        let clampedCount = min(max(1, maxResults), AiWebSearch.maxResults)

        let url = try AiEndpointPolicy.assertDeepSeekOfficialURL(
            AiEndpointPolicy.deepSeekWebSearchURL,
            expected: AiEndpointPolicy.deepSeekWebSearchURLString
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try AiWireJSON.encodeJSONObject([
            "query": trimmed,
            "max_results": clampedCount,
        ])

        let data = try await transport.executeData(
            baseRequest: request,
            profileId: profileId,
            protocolKind: .deepseekOfficial,
            authStyle: .bearer,
            allowEmptyApiKey: false,
            expectedRevision: expectedRevision,
            timeoutSeconds: timeoutSeconds,
            maxResponseBytes: AiChatPolicy.maxResponseBytes,
            allowPreWriteRetry: true,
            sendPermit: sendPermit
        )

        guard let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any] else {
            throw AiFailure(kind: .protocol)
        }
        let rawItems = (root["results"] as? [Any]) ?? (root["items"] as? [Any]) ?? []
        var filtered: [AiWebSearchResult] = []
        filtered.reserveCapacity(min(rawItems.count, clampedCount))

        for rawItem in rawItems {
            guard filtered.count < clampedCount,
                  let item = rawItem as? [String: Any],
                  let rawURL = item["url"] as? String,
                  let safe = AiWebSearch.safeUrl(rawURL) else {
                continue
            }
            let title = ((item["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = ((item["snippet"] as? String) ?? (item["content"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            filtered.append(AiWebSearchResult(title: title, url: safe.absoluteString, snippet: snippet))
        }
        return filtered
    }
}
