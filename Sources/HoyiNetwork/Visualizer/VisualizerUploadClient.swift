import Foundation
import HoyiData
import HoyiProtocol

// MARK: - Visualizer Credentials (Strictly Keychain-Only via CredentialVault)

public struct VisualizerCredentials: Codable, Equatable, Sendable, CustomStringConvertible {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
    }

    public var isValid: Bool {
        !username.isEmpty && !password.isEmpty
    }

    /// Never exposes plaintext password in logs or diagnostics.
    public var description: String {
        "VisualizerCredentials(username: \(username), password: [REDACTED])"
    }

    public func basicAuthorizationHeaderValue() -> String {
        let raw = "\(username):\(password)"
        let encoded = Data(raw.utf8).base64EncodedString()
        return "Basic \(encoded)"
    }
}

public enum VisualizerCredentialStore {
    /// Excluded from `AppBackupSpec` ZIP backups and strictly stored in `CredentialVault` (Keychain in `.live`, in-memory in `.mock`).
    public static let vaultKey = "visualizer_credentials_v1"

    public static func load(from vault: any CredentialVault) -> VisualizerCredentials? {
        guard let data = try? vault.read(key: vaultKey),
              let decoded = try? JSONDecoder().decode(VisualizerCredentials.self, from: data),
              decoded.isValid else {
            return nil
        }
        return decoded
    }

    public static func save(_ credentials: VisualizerCredentials, to vault: any CredentialVault) throws {
        guard credentials.isValid else {
            throw VisualizerUploadError.missingCredentials
        }
        let data = try JSONEncoder().encode(credentials)
        try vault.write(data, forKey: vaultKey)
    }

    public static func clear(from vault: any CredentialVault) throws {
        try vault.delete(key: vaultKey)
    }

    public static func hasCredentials(in vault: any CredentialVault) -> Bool {
        load(from: vault) != nil
    }
}

// MARK: - Visualizer Shot JSON Payload Input & Serializer

public struct VisualizerShotPayloadInput: Equatable, Sendable {
    public let entry: ShotHistoryEntry
    public let samples: [ShotPoint]
    public let curveTitle: String
    public let customCurve: CustomCurveDocument?
    public let factoryCurve: FactoryCurve?
    public let journalNotes: BrewJournalNotes?
    public let beanMetadata: BeanMetadata?
    public let batchRoastDate: String?
    public let appVersion: String

    public init(
        entry: ShotHistoryEntry,
        samples: [ShotPoint],
        curveTitle: String,
        customCurve: CustomCurveDocument? = nil,
        factoryCurve: FactoryCurve? = nil,
        journalNotes: BrewJournalNotes? = nil,
        beanMetadata: BeanMetadata? = nil,
        batchRoastDate: String? = nil,
        appVersion: String = "1.0.0"
    ) {
        self.entry = entry
        self.samples = samples
        self.curveTitle = curveTitle
        self.customCurve = customCurve
        self.factoryCurve = factoryCurve
        self.journalNotes = journalNotes
        self.beanMetadata = beanMetadata
        self.batchRoastDate = batchRoastDate
        self.appVersion = appVersion
    }
}

public enum VisualizerShotSerializer {
    /// Maps OpenHOYI 1..5 brew journal ratings (primary 1/3/5 tiers, preserving synced 2/4)
    /// into Visualizer's canonical `0...100` `espresso_enjoyment` integer scale (`1 -> 20`, `3 -> 60`, `5 -> 100`).
    public static func enjoymentScore(fromRating rating: Int?) -> Int? {
        guard let rating, (1...5).contains(rating) else { return nil }
        return min(max(rating * 20, 0), 100)
    }

    public static func serializeJSONData(_ input: VisualizerShotPayloadInput) throws -> Data {
        guard !input.samples.isEmpty else {
            throw VisualizerUploadError.emptySamples
        }

        let sortedSamples = input.samples.sorted { $0.elapsedMs < $1.elapsedMs }
        let startEpochSeconds = max(0, input.entry.startedAtMs / 1_000)

        let hasNetBeverage = sortedSamples.contains { $0.beverageHundredthsGram != nil }
        let hasAnyRawWeight = sortedSamples.contains { $0.weightHundredthsGram != nil }
        let hasScaleFlow = sortedSamples.contains { $0.scaleFlowHundredths != nil }
        let curveTargetTempC: Int? = input.customCurve?.temperatureC ?? input.factoryCurve?.temperatureC

        var elapsedArr: [Double] = []
        var pressureArr: [Double] = []
        var flowArr: [Double] = []
        var scaleFlowArr: [Double] = []
        var waterDispensedArr: [Double] = []
        var weightArr: [Double] = []
        var tempBasketArr: [Double] = []
        var tempGoalArr: [Double] = []

        elapsedArr.reserveCapacity(sortedSamples.count)
        pressureArr.reserveCapacity(sortedSamples.count)
        flowArr.reserveCapacity(sortedSamples.count)
        waterDispensedArr.reserveCapacity(sortedSamples.count)
        tempBasketArr.reserveCapacity(sortedSamples.count)

        var lastObservedWeightGrams: Double?
        var lastKnownWeightForSeries: Double = 0.0

        for pt in sortedSamples {
            elapsedArr.append(round3(Double(max(0, pt.elapsedMs)) / 1_000.0))
            pressureArr.append(round2(Double(pt.pressureTenthsBar) / 10.0))
            flowArr.append(round2(Double(pt.machineFlowTenthsMlPerSecond) / 10.0))
            waterDispensedArr.append(round2(Double(pt.waterTenthsMl) / 10.0))
            tempBasketArr.append(round2(Double(pt.displayTemperatureHundredthsC) / 100.0))

            if let goalC = curveTargetTempC {
                tempGoalArr.append(Double(goalC))
            }
            if hasScaleFlow {
                let sf = pt.scaleFlowHundredths.map { round2(Double($0) / 100.0) } ?? 0.0
                scaleFlowArr.append(sf)
            }
            if hasNetBeverage {
                if let net = pt.beverageHundredthsGram {
                    let g = round2(Double(max(0, net)) / 100.0)
                    lastObservedWeightGrams = g
                    lastKnownWeightForSeries = g
                }
                weightArr.append(lastKnownWeightForSeries)
            } else if hasAnyRawWeight {
                if let raw = pt.weightHundredthsGram {
                    let g = round2(Double(max(0, raw)) / 100.0)
                    lastObservedWeightGrams = g
                    lastKnownWeightForSeries = g
                }
                weightArr.append(lastKnownWeightForSeries)
            }
        }

        let finalDrinkWeight: Double? = lastObservedWeightGrams
            ?? input.entry.weightHundredthsGram.map { round2(Double(max(0, $0)) / 100.0) }

        let weightSource: String
        if hasNetBeverage {
            weightSource = "net_beverage"
        } else if hasAnyRawWeight || input.entry.weightHundredthsGram != nil {
            weightSource = "raw_scale"
        } else {
            weightSource = "none"
        }

        var totalsObj: [String: Any] = [
            "water_dispensed": waterDispensedArr,
        ]
        if !weightArr.isEmpty {
            totalsObj["weight"] = weightArr
        }

        var flowObj: [String: Any] = [
            "flow": flowArr,
        ]
        if !scaleFlowArr.isEmpty {
            flowObj["by_weight"] = scaleFlowArr
        }

        var tempObj: [String: Any] = [
            "basket": tempBasketArr,
            "mix": tempBasketArr,
        ]
        if !tempGoalArr.isEmpty {
            tempObj["goal"] = tempGoalArr
        }

        let profileObj = buildProfileObject(input)

        // Notes, bean metadata & enjoyment mapping
        let notes = input.journalNotes
        let bean = input.beanMetadata
        let enjoyment = enjoymentScore(fromRating: notes?.rating)
        let doseGrams: Double? = notes?.doseMg.map { round2(Double($0) / 1_000.0) }
        let beanBrand = nonEmpty(bean?.roaster)
        let beanType = nonEmpty(notes?.beanName) ?? nonEmpty(bean?.displayName)
        let roastLevel = nonEmpty(bean?.roastLevel)
        let roastDate = nonEmpty(input.batchRoastDate)
        let beanNotes = nonEmpty(bean?.flavorNotes) ?? nonEmpty(bean?.brewNotes)
        let grinderSetting = nonEmpty(notes?.grind)
        let shotNotes = combinedShotNotes(notes)
        let durationSec = round2(Double(input.entry.elapsedMs ?? (sortedSamples.last?.elapsedMs ?? 0)) / 1_000.0)

        var settingsDict: [String: Any] = [
            "profile_title": input.curveTitle,
        ]
        if let beanBrand { settingsDict["bean_brand"] = beanBrand }
        if let beanType { settingsDict["bean_type"] = beanType }
        if let roastLevel { settingsDict["roast_level"] = roastLevel }
        if let roastDate { settingsDict["roast_date"] = roastDate }
        if let beanNotes { settingsDict["bean_notes"] = beanNotes }
        if let grinderSetting { settingsDict["grinder_setting"] = grinderSetting }
        if let doseGrams { settingsDict["grinder_dose_weight"] = doseGrams }
        if let finalDrinkWeight { settingsDict["drink_weight"] = finalDrinkWeight }
        if let enjoyment { settingsDict["espresso_enjoyment"] = enjoyment }
        if let shotNotes { settingsDict["espresso_notes"] = shotNotes }

        var beanMeta: [String: Any] = [:]
        if let beanBrand { beanMeta["brand"] = beanBrand }
        if let beanType { beanMeta["type"] = beanType }
        if let roastLevel { beanMeta["roast_level"] = roastLevel }
        if let roastDate { beanMeta["roast_date"] = roastDate }
        if let beanNotes { beanMeta["notes"] = beanNotes }

        var shotMeta: [String: Any] = [:]
        if let enjoyment { shotMeta["enjoyment"] = enjoyment }
        if let shotNotes { shotMeta["notes"] = shotNotes }

        var grinderMeta: [String: Any] = [:]
        if let grinderSetting { grinderMeta["setting"] = grinderSetting }

        var metaObj: [String: Any] = [
            "bean": beanMeta,
            "shot": shotMeta,
            "grinder": grinderMeta,
            "time": durationSec,
        ]
        if let doseGrams { metaObj["in"] = doseGrams }
        if let finalDrinkWeight { metaObj["out"] = finalDrinkWeight }

        var openHoyiMeta: [String: Any] = [
            "shot_id": input.entry.id,
            "curve_id": input.entry.curveId,
            "weight_source": weightSource,
        ]
        if let slot = input.entry.slot {
            openHoyiMeta["slot"] = slot
        }
        if let reason = nonEmpty(input.entry.reason) {
            openHoyiMeta["stop_reason"] = reason
        }

        var root: [String: Any] = [
            "version": 2,
            "clock": startEpochSeconds,
            "timestamp": startEpochSeconds,
            "elapsed": elapsedArr,
            "totals": totalsObj,
            "pressure": [
                "pressure": pressureArr,
            ],
            "flow": flowObj,
            "temperature": tempObj,
            "profile": profileObj,
            "meta": metaObj,
            "profile_title": input.curveTitle,
            "app": [
                "app_name": "OpenHOYI",
                "app_version": input.appVersion,
                "data": [
                    "settings": settingsDict,
                    "openhoyi": openHoyiMeta,
                ],
            ],
        ]

        // Mirror standard top-level fields expected by Visualizer parsers
        if let enjoyment { root["espresso_enjoyment"] = enjoyment }
        if let beanBrand { root["bean_brand"] = beanBrand }
        if let beanType { root["bean_type"] = beanType }
        if let roastLevel { root["roast_level"] = roastLevel }
        if let roastDate { root["roast_date"] = roastDate }
        if let beanNotes { root["bean_notes"] = beanNotes }
        if let grinderSetting { root["grinder_setting"] = grinderSetting }
        if let doseGrams { root["grinder_dose_weight"] = doseGrams }
        if let finalDrinkWeight { root["drink_weight"] = finalDrinkWeight }
        if let shotNotes { root["espresso_notes"] = shotNotes }

        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    public static func serializeJSONString(_ input: VisualizerShotPayloadInput) throws -> String {
        let data = try serializeJSONData(input)
        guard let text = String(data: data, encoding: .utf8) else {
            throw VisualizerUploadError.invalidResponse("Failed to UTF-8 encode shot JSON")
        }
        return text
    }

    private static func buildProfileObject(_ input: VisualizerShotPayloadInput) -> [String: Any] {
        var steps: [[String: Any]] = []
        var targetWeightG: Double = 0
        var targetVolumeMl: Double = 0

        if let custom = input.customCurve {
            targetWeightG = round2(Double(custom.targetHundredthsGram) / 100.0)
            targetVolumeMl = Double(custom.totalWaterLimitMl ?? (custom.assignedWaterTenthsMl / 10))
            for (idx, stage) in custom.stages.enumerated() {
                let isFlow = custom.isFlowStage(index: idx)
                let targetVal = round2(Double(stage.target) / 10.0)
                let volMl = round2(Double(stage.waterTenthsMl) / 10.0)
                steps.append([
                    "name": "Stage \(idx + 1)",
                    "temperature": Double(custom.temperatureC),
                    "sensor": "coffee",
                    "pump": isFlow ? "flow" : "pressure",
                    "transition": "fast",
                    "pressure": isFlow ? 0.0 : targetVal,
                    "flow": isFlow ? targetVal : 0.0,
                    "volume": volMl,
                    "seconds": 0.0,
                    "weight": 0.0,
                ])
            }
        } else if let factory = input.factoryCurve {
            targetWeightG = round2(Double(factory.weightTenthsGram) / 10.0)
            targetVolumeMl = Double(factory.flowMl)
            let count = min(max(factory.segmentCount, 1), 4)
            for idx in 0..<count {
                let isFlow = factory.variableFlowLogic && idx > 0
                let targetVal = round2(Double(factory.targets[idx]) / 10.0)
                let volMl = Double(factory.segmentFlowMl[idx])
                steps.append([
                    "name": "Stage \(idx + 1)",
                    "temperature": Double(factory.temperatureC),
                    "sensor": "coffee",
                    "pump": isFlow ? "flow" : "pressure",
                    "transition": "fast",
                    "pressure": isFlow ? 0.0 : targetVal,
                    "flow": isFlow ? targetVal : 0.0,
                    "volume": volMl,
                    "seconds": idx == 0 ? Double(factory.firstDurationSeconds) : 0.0,
                    "weight": 0.0,
                ])
            }
        }

        return [
            "title": input.curveTitle,
            "author": "OpenHOYI",
            "beverage_type": "espresso",
            "target_weight": targetWeightG,
            "target_volume": targetVolumeMl,
            "tank_temperature": 0,
            "steps": steps,
        ]
    }

    private static func combinedShotNotes(_ notes: BrewJournalNotes?) -> String? {
        guard let notes else { return nil }
        let parts = [
            nonEmpty(notes.taste),
            nonEmpty(notes.nextAdjustment).map { "Next: \($0)" },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " | ")
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100.0).rounded() / 100.0
    }

    private static func round3(_ value: Double) -> Double {
        (value * 1_000.0).rounded() / 1_000.0
    }
}

// MARK: - HTTP Transport & Upload Client

public struct VisualizerHTTPRequest: Equatable, Sendable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data
    public let timeout: TimeInterval

    public init(
        url: URL,
        method: String = "POST",
        headers: [String: String],
        body: Data,
        timeout: TimeInterval = 30
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct VisualizerHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

public typealias VisualizerHTTPTransport = @Sendable (VisualizerHTTPRequest) async throws -> VisualizerHTTPResponse

public enum VisualizerUploadError: Error, Equatable, Sendable, CustomStringConvertible {
    case missingCredentials
    case emptySamples
    case authenticationFailed
    case rateLimited
    case httpStatus(Int)
    case invalidResponse(String)
    case networkFailure(String)

    public var description: String {
        switch self {
        case .missingCredentials:
            return "Missing Visualizer.coffee username or password"
        case .emptySamples:
            return "Shot contains no telemetry samples to export"
        case .authenticationFailed:
            return "Visualizer.coffee authentication failed (check email/password)"
        case .rateLimited:
            return "Visualizer.coffee rate limit reached; retry later"
        case .httpStatus(let code):
            return "Visualizer.coffee upload failed (HTTP \(code))"
        case .invalidResponse(let detail):
            return "Unexpected Visualizer.coffee response: \(detail)"
        case .networkFailure(let detail):
            return "Network error uploading to Visualizer.coffee: \(detail)"
        }
    }
}

public struct VisualizerUploadResult: Equatable, Sendable {
    public let shotId: String
    public let shareURL: URL
    public let isSimulatedMock: Bool

    public init(shotId: String, shareURL: URL, isSimulatedMock: Bool) {
        self.shotId = shotId
        self.shareURL = shareURL
        self.isSimulatedMock = isSimulatedMock
    }
}

/// Uploads OpenHOYI shots to `https://visualizer.coffee/api/shots/upload` using HTTP Basic Auth
/// stored exclusively in `CredentialVault`. Strictly bypasses all outbound networking in `.mock` mode.
public final class VisualizerUploadClient: Sendable {
    public static let uploadEndpoint = URL(string: "https://visualizer.coffee/api/shots/upload")!
    public static let shareBaseURL = "https://visualizer.coffee/shots/"

    private let endpoint: URL
    private let transport: VisualizerHTTPTransport

    public init(
        endpoint: URL = uploadEndpoint,
        transport: VisualizerHTTPTransport? = nil
    ) {
        self.endpoint = endpoint
        self.transport = transport ?? Self.defaultTransport
    }

    public func upload(
        input: VisualizerShotPayloadInput,
        credentials: VisualizerCredentials?,
        runtimeMode: AppRuntimeMode
    ) async throws -> VisualizerUploadResult {
        // Always serialize & validate shot JSON first (including in Mock mode).
        let jsonData = try VisualizerShotSerializer.serializeJSONData(input)

        if runtimeMode == .mock {
            let safeSlug = sanitizeIdForURL(input.entry.id)
            let mockId = "mock-\(safeSlug)"
            let mockURL = URL(string: "\(Self.shareBaseURL)\(mockId)")!
            return VisualizerUploadResult(shotId: mockId, shareURL: mockURL, isSimulatedMock: true)
        }

        guard let credentials, credentials.isValid else {
            throw VisualizerUploadError.missingCredentials
        }

        let boundary = "OpenHOYI-Visualizer-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let filename = "openhoyi-shot-\(sanitizeIdForURL(input.entry.id)).json"
        let body = buildMultipartBody(jsonData: jsonData, filename: filename, boundary: boundary)

        let request = VisualizerHTTPRequest(
            url: endpoint,
            method: "POST",
            headers: [
                "Authorization": credentials.basicAuthorizationHeaderValue(),
                "Content-Type": "multipart/form-data; boundary=\(boundary)",
                "Accept": "application/json",
                "User-Agent": "OpenHOYI-iOS/\(input.appVersion)",
            ],
            body: body,
            timeout: 30
        )

        let response: VisualizerHTTPResponse
        do {
            response = try await transport(request)
        } catch let err as VisualizerUploadError {
            throw err
        } catch {
            throw VisualizerUploadError.networkFailure(error.localizedDescription)
        }

        switch response.statusCode {
        case 200...299:
            return try parseUploadSuccess(response.body)
        case 401, 403:
            throw VisualizerUploadError.authenticationFailed
        case 429:
            throw VisualizerUploadError.rateLimited
        default:
            throw VisualizerUploadError.httpStatus(response.statusCode)
        }
    }

    private func buildMultipartBody(jsonData: Data, filename: String, boundary: String) -> Data {
        var data = Data()
        data.append(Data("--\(boundary)\r\n".utf8))
        data.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
        data.append(Data("Content-Type: application/json\r\n\r\n".utf8))
        data.append(jsonData)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return data
    }

    private func parseUploadSuccess(_ body: Data) throws -> VisualizerUploadResult {
        guard let parsed = try? JSONSerialization.jsonObject(with: body, options: []),
              let obj = parsed as? [String: Any] else {
            throw VisualizerUploadError.invalidResponse("Response is not a JSON object")
        }
        guard let rawId = obj["id"] as? String else {
            throw VisualizerUploadError.invalidResponse("Missing shot id in response")
        }
        let shotId = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shotId.isEmpty else {
            throw VisualizerUploadError.invalidResponse("Empty shot id in response")
        }

        let shareURL: URL
        if let rawURL = obj["url"] as? String,
           let parsedURL = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsedURL.scheme?.lowercased() == "https",
           parsedURL.host?.lowercased() == "visualizer.coffee" {
            shareURL = parsedURL
        } else {
            let safeId = sanitizeIdForURL(shotId)
            guard let constructed = URL(string: "\(Self.shareBaseURL)\(safeId)") else {
                throw VisualizerUploadError.invalidResponse("Unable to build share URL")
            }
            shareURL = constructed
        }

        return VisualizerUploadResult(shotId: shotId, shareURL: shareURL, isSimulatedMock: false)
    }

    private func sanitizeIdForURL(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let filtered = raw.unicodeScalars.filter { allowed.contains($0) }
        let out = String(String.UnicodeScalarView(filtered))
        return out.isEmpty ? "shot" : String(out.prefix(64))
    }

    private static let defaultTransport: VisualizerHTTPTransport = { request in
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = request.timeout
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw VisualizerUploadError.networkFailure("Non-HTTP response")
        }
        return VisualizerHTTPResponse(statusCode: http.statusCode, body: data)
    }
}
