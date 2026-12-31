import Foundation
import HoyiData
import HoyiProtocol
import Testing
@testable import HoyiNetwork

@Suite("M7 Eco-Care: Visualizer.coffee Shot JSON & Upload Client")
struct VisualizerUploadClientTests {
    private static let fixedEpochMs: Int64 = 1_750_000_000_000

    private func makeSampleInput(
        rating: Int? = 5,
        includeBeverageNetWeight: Bool = true,
        includeRawWeight: Bool = true
    ) -> VisualizerShotPayloadInput {
        let entry = ShotHistoryEntry(
            id: "shot-2026-test-01",
            curveId: "draft-11111111-2222-3333-4444-555555555555",
            startedAtMs: Self.fixedEpochMs,
            endedAtMs: Self.fixedEpochMs + 28_000,
            elapsedMs: 28_000,
            status: .ended,
            reason: "target_weight",
            weightHundredthsGram: includeRawWeight ? 3_620 : nil,
            slot: 7,
            observedRunning: true
        )
        let samples: [ShotPoint] = [
            ShotPoint(
                elapsedMs: 0,
                pressureTenthsBar: 10,
                machineFlowTenthsMlPerSecond: 30,
                waterTenthsMl: 50,
                temperatureHundredthsC: 9_310,
                weightHundredthsGram: includeRawWeight ? 12_000 : nil,
                scaleFlowHundredths: includeRawWeight ? 0 : nil,
                brewing: true,
                beverageHundredthsGram: includeBeverageNetWeight ? 0 : nil,
                beverageSource: includeBeverageNetWeight ? .confirmed : nil,
                beverageSegmentId: includeBeverageNetWeight ? 0 : nil,
                brewCompensationTenthsC: 0
            ),
            ShotPoint(
                elapsedMs: 10_000,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 18,
                waterTenthsMl: 350,
                temperatureHundredthsC: 9_320,
                weightHundredthsGram: includeRawWeight ? 13_800 : nil,
                scaleFlowHundredths: includeRawWeight ? 185 : nil,
                brewing: true,
                beverageHundredthsGram: includeBeverageNetWeight ? 1_800 : nil,
                beverageSource: includeBeverageNetWeight ? .confirmed : nil,
                beverageSegmentId: includeBeverageNetWeight ? 0 : nil,
                brewCompensationTenthsC: 0
            ),
            ShotPoint(
                elapsedMs: 28_000,
                pressureTenthsBar: 75,
                machineFlowTenthsMlPerSecond: 14,
                waterTenthsMl: 720,
                temperatureHundredthsC: 9_290,
                weightHundredthsGram: includeRawWeight ? 15_620 : nil,
                scaleFlowHundredths: includeRawWeight ? 120 : nil,
                brewing: false,
                beverageHundredthsGram: includeBeverageNetWeight ? 3_620 : nil,
                beverageSource: includeBeverageNetWeight ? .confirmed : nil,
                beverageSegmentId: includeBeverageNetWeight ? 0 : nil,
                brewCompensationTenthsC: 0
            ),
        ]
        let curve = CustomCurveDocument(
            id: "draft-11111111-2222-3333-4444-555555555555",
            name: "Shallow Light Floral",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .flow,
            stages: [
                CustomCurveDocument.Stage(target: 25, waterTenthsMl: 200),
                CustomCurveDocument.Stage(target: 20, waterTenthsMl: 520),
            ],
            totalWaterLimitMl: 72,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 0,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: [
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                ]
            )
        )
        let notes = BrewJournalNotes(
            beanId: "bean-1",
            beanName: "Ethiopia Guji",
            doseMg: 18_500,
            grind: "18.5",
            curveExpectation: "Juicy",
            taste: "甜感, 干净",
            nextAdjustment: "Keep",
            rating: rating
        )
        let beanMeta = BeanMetadata(
            flavorNotes: "Jasmine, Peach",
            displayName: "Ethiopia Guji",
            roaster: "Sample Roaster",
            roastLevel: "Light"
        )
        return VisualizerShotPayloadInput(
            entry: entry,
            samples: samples,
            curveTitle: curve.name,
            customCurve: curve,
            journalNotes: notes,
            beanMetadata: beanMeta,
            batchRoastDate: "2026-05-01",
            appVersion: "1.0.0"
        )
    }

    @Test("Serializer emits standard Visualizer Shot JSON with net weight, curve, bean, and 1/3/5 enjoyment mapping")
    func serializerPayloadAndEnjoymentMapping() throws {
        #expect(VisualizerShotSerializer.enjoymentScore(fromRating: 1) == 20)
        #expect(VisualizerShotSerializer.enjoymentScore(fromRating: 3) == 60)
        #expect(VisualizerShotSerializer.enjoymentScore(fromRating: 5) == 100)
        #expect(VisualizerShotSerializer.enjoymentScore(fromRating: nil) == nil)

        let data = try VisualizerShotSerializer.serializeJSONData(makeSampleInput(rating: 3))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect((root["version"] as? Int) == 2)
        #expect((root["espresso_enjoyment"] as? Int) == 60)
        #expect((root["bean_brand"] as? String) == "Sample Roaster")
        #expect((root["bean_type"] as? String) == "Ethiopia Guji")
        #expect((root["grinder_setting"] as? String) == "18.5")
        #expect((root["grinder_dose_weight"] as? Double) == 18.5)
        #expect((root["drink_weight"] as? Double) == 36.2)
        #expect((root["profile_title"] as? String) == "Shallow Light Floral")

        let elapsed = try #require(root["elapsed"] as? [Double])
        #expect(elapsed == [0.0, 10.0, 28.0])

        let totals = try #require(root["totals"] as? [String: Any])
        let netWeights = try #require(totals["weight"] as? [Double])
        // Uses net beverage sidecar [0.0, 18.0, 36.2], NOT raw gross [120, 138, 156.2]
        #expect(netWeights == [0.0, 18.0, 36.2])

        let profile = try #require(root["profile"] as? [String: Any])
        let steps = try #require(profile["steps"] as? [[String: Any]])
        #expect(steps.count == 2)
    }

    @Test("Serializer never fabricates net weight when scale data is absent")
    func serializerNoFabricatedWeight() throws {
        let data = try VisualizerShotSerializer.serializeJSONData(
            makeSampleInput(rating: 5, includeBeverageNetWeight: false, includeRawWeight: false)
        )
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let totals = try #require(root["totals"] as? [String: Any])
        #expect(totals["weight"] == nil)
        #expect(root["drink_weight"] == nil)
    }

    @Test("Mock sandbox mode simulates upload locally with zero outbound network traffic")
    func mockModeZeroOutboundNetwork() async throws {
        let transportCalled = LockedFlag()
        let client = VisualizerUploadClient { _ in
            transportCalled.setTrue()
            Issue.record("Outbound HTTP transport MUST NEVER be invoked in .mock sandbox mode")
            return VisualizerHTTPResponse(statusCode: 500, body: Data())
        }

        let result = try await client.upload(
            input: makeSampleInput(),
            credentials: nil,
            runtimeMode: .mock
        )
        #expect(!transportCalled.value)
        #expect(result.isSimulatedMock)
        #expect(result.shotId == "mock-shot-2026-test-01")
        #expect(result.shareURL.absoluteString == "https://visualizer.coffee/shots/mock-shot-2026-test-01")
    }

    @Test("Live mode sends Basic Auth multipart upload and echoes Visualizer share URL")
    func liveModeBasicAuthUploadSuccess() async throws {
        let captured = LockedRequestBox()
        let client = VisualizerUploadClient { req in
            captured.store(req)
            let body = Data(#"{"id":"vis-998877"}"#.utf8)
            return VisualizerHTTPResponse(statusCode: 200, body: body)
        }
        let creds = VisualizerCredentials(username: "barista@example.com", password: "s3cr3t-password")
        #expect(!creds.description.contains("s3cr3t-password"))
        #expect(creds.description.contains("[REDACTED]"))

        let result = try await client.upload(
            input: makeSampleInput(),
            credentials: creds,
            runtimeMode: .live
        )
        #expect(!result.isSimulatedMock)
        #expect(result.shotId == "vis-998877")
        #expect(result.shareURL.absoluteString == "https://visualizer.coffee/shots/vis-998877")

        let req = try #require(captured.load())
        #expect(req.url == VisualizerUploadClient.uploadEndpoint)
        #expect(req.method == "POST")
        #expect(req.headers["Authorization"] == creds.basicAuthorizationHeaderValue())
        let bodyString = String(decoding: req.body, as: UTF8.self)
        #expect(bodyString.contains("name=\"file\""))
        #expect(bodyString.contains("Shallow Light Floral"))
    }

    @Test("Live mode rejects missing credentials and maps 401/429 errors without leaking secrets")
    func liveModeErrorMapping() async throws {
        let client401 = VisualizerUploadClient { _ in
            VisualizerHTTPResponse(statusCode: 401, body: Data())
        }
        let creds = VisualizerCredentials(username: "u@example.com", password: "top-secret-password")

        await #expect(throws: VisualizerUploadError.missingCredentials) {
            try await client401.upload(input: makeSampleInput(), credentials: nil, runtimeMode: .live)
        }
        await #expect(throws: VisualizerUploadError.authenticationFailed) {
            try await client401.upload(input: makeSampleInput(), credentials: creds, runtimeMode: .live)
        }
        #expect(!VisualizerUploadError.authenticationFailed.description.contains("top-secret-password"))

        let client429 = VisualizerUploadClient { _ in
            VisualizerHTTPResponse(statusCode: 429, body: Data())
        }
        await #expect(throws: VisualizerUploadError.rateLimited) {
            try await client429.upload(input: makeSampleInput(), credentials: creds, runtimeMode: .live)
        }
    }

    @Test("CredentialStore persists and clears Visualizer Basic Auth inside CredentialVault only")
    func credentialVaultRoundtrip() throws {
        let vault = InMemoryCredentialVault()
        #expect(!VisualizerCredentialStore.hasCredentials(in: vault))

        let creds = VisualizerCredentials(username: "user@example.com", password: "pw")
        try VisualizerCredentialStore.save(creds, to: vault)
        #expect(VisualizerCredentialStore.hasCredentials(in: vault))
        #expect(VisualizerCredentialStore.load(from: vault) == creds)
        #expect((try vault.allKeys()) == [VisualizerCredentialStore.vaultKey])

        try VisualizerCredentialStore.clear(from: vault)
        #expect(!VisualizerCredentialStore.hasCredentials(in: vault))
        #expect(VisualizerCredentialStore.load(from: vault) == nil)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.withLock { flag }
    }

    func setTrue() {
        lock.withLock { flag = true }
    }
}

private final class LockedRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: VisualizerHTTPRequest?

    func store(_ req: VisualizerHTTPRequest) {
        lock.withLock { request = req }
    }

    func load() -> VisualizerHTTPRequest? {
        lock.withLock { request }
    }
}
