import Foundation
import Testing
import HoyiData
import HoyiProtocol
import HoyiSession
@testable import HoyiNetwork

@Suite("M7 Open MCP Physics Diagnostics 1:1 Read-Only Projection")
struct OpenMcpPhysicsDiagnosticsTests {

    private final class StubDeviceBridge: HoyiNetworkDeviceBridge, @unchecked Sendable {
        func readDeviceSafetySnapshot() async -> McpRawDeviceSafetySnapshot {
            McpRawDeviceSafetySnapshot(nowMonotonicMs: 1_000)
        }

        func readStatusAndContextSnapshot() async -> (
            status: DomainReadOnlyQuery.MachineStatusSnapshot,
            scale: DomainReadOnlyQuery.ScaleStatusSnapshot,
            context: DomainReadOnlyQuery.MachineContextSnapshot
        ) {
            (
                DomainReadOnlyQuery.MachineStatusSnapshot(connectionStatus: "disconnected", connectionState: "DISCONNECTED"),
                DomainReadOnlyQuery.ScaleStatusSnapshot(connectionStatus: "disconnected", connectionState: "DISCONNECTED"),
                DomainReadOnlyQuery.MachineContextSnapshot(serviceBound: false, connectionStatus: "disconnected", connectionState: "DISCONNECTED")
            )
        }

        func readLiveTelemetrySourceSnapshot() async -> McpLiveTelemetrySourceSnapshot? { nil }
        func disconnectCoffeeForMcp() async -> Result<Void, McpControlError> { .success(()) }
        func disconnectScaleForMcp() async -> Result<Void, McpControlError> { .success(()) }
        func sleepCoffeeMachineForMcp() async -> Result<String, McpControlError> { .success("WAITING_ASLEEP") }
    }

    private func parseJSON(_ raw: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
        return try #require(obj as? [String: Any])
    }

    @Test("openMcpListHistoryAndGetSamplesExposeIdenticalPhysicsDiagnosticsReadOnly")
    func openMcpListHistoryAndGetSamplesExposeIdenticalPhysicsDiagnosticsReadOnly() async throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-m7-mcp-phys-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let sandbox = StorageSandbox(mode: .mock, baseDirectory: baseDir)
        try sandbox.prepareDirectories()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)

        let beanInventory = try BeanInventoryStore(sandbox: sandbox, clock: { nowMs })
        let beanMetadata = try BeanMetadataStore(sandbox: sandbox, clock: { nowMs })
        let beanPreparation = try BeanPreparationStore(sandbox: sandbox, clock: { nowMs })
        let shotHistory = try ShotHistoryStore(sandbox: sandbox, nowMs: { nowMs })
        let brewJournal = try BrewJournalStore(sandbox: sandbox, clock: { nowMs })
        let shotReviews = ShotReviewAttemptsStore(sandbox: sandbox)
        let customCurves = try CustomCurveStore(sandbox: sandbox)
        let curveSequences = try CurveSequenceStore(sandbox: sandbox)
        let factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()
        let eventLog = OpenEventLog(sandbox: sandbox, clock: { nowMs })
        let proposalInbox = OpenMcpProposalInbox(sandbox: sandbox, clock: { nowMs })
        let auditLog = OpenMcpAuditLog(sandbox: sandbox, clock: { nowMs })

        let shotId = try await shotHistory.begin(curveId: "factory-v3-001", atMs: nowMs - 30_000, slot: 1)
        let samples: [ShotPoint] = (0..<25).map { i in
            let bev = i >= 6 ? (i - 5) * 180 : 0
            return ShotPoint(
                elapsedMs: Int64(i) * 500,
                pressureTenthsBar: i < 4 ? 30 : 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: i * 25,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: bev,
                brewing: true,
                beverageHundredthsGram: bev,
                beverageSource: .confirmed,
                beverageSegmentId: 0
            )
        }
        try await shotHistory.saveSamples(id: shotId, points: samples)
        try await shotHistory.transition(
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_600,
            atMs: nowMs - 15_000,
            timing: ShotTimingEvidence(shotId: shotId, seconds: 12, sampleCoverageMs: 12_000, interrupted: false)
        )

        let registry = OpenMcpToolRegistry(
            bridge: StubDeviceBridge(),
            beanInventory: beanInventory,
            beanMetadata: beanMetadata,
            beanPreparation: beanPreparation,
            shotHistory: shotHistory,
            brewJournal: brewJournal,
            shotReviews: shotReviews,
            customCurves: customCurves,
            curveSequences: curveSequences,
            factoryCatalog: factoryCatalog,
            eventLog: eventLog,
            proposalInbox: proposalInbox,
            auditLog: auditLog,
            clock: { nowMs }
        )

        // Confirm read-only annotations remain strictly intact
        let descriptors = await registry.listTools(for: [.read])
        let listHistDesc = try #require(descriptors.first(where: { $0.name == "list_extraction_history" }))
        let getSamplesDesc = try #require(descriptors.first(where: { $0.name == "get_extraction_samples" }))
        #expect(listHistDesc.annotations.readOnlyHint == true && !listHistDesc.isMutating)
        #expect(getSamplesDesc.annotations.readOnlyHint == true && !getSamplesDesc.isMutating)

        let readCtx = McpCallContext(clientId: "c1", clientName: "TestMCP", grantedScopes: [.read])

        let histRes = try await registry.callTool(
            name: "list_extraction_history",
            arguments: .object(["limit": .int(10)]),
            context: readCtx
        )
        #expect(!histRes.isError)
        let histRoot = try parseJSON(histRes.contentText)
        let items = try #require(histRoot["items"] as? [[String: Any]])
        let item = try #require(items.first(where: { ($0["shotId"] as? String) == shotId }))
        let histPhys = try #require(item[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])

        let sampleRes = try await registry.callTool(
            name: "get_extraction_samples",
            arguments: .object(["shotId": .string(shotId)]),
            context: readCtx
        )
        #expect(!sampleRes.isError)
        let sampleRoot = try parseJSON(sampleRes.contentText)
        let cols = try #require(sampleRoot["columns"] as? [String])
        #expect(cols.count == 12)
        let samplePhys = try #require(sampleRoot[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])

        #expect(Set(histPhys.keys) == Set(samplePhys.keys))
        #expect((histPhys["firstDripSeconds"] as? NSNumber)?.doubleValue == (samplePhys["firstDripSeconds"] as? NSNumber)?.doubleValue)
        #expect((histPhys["machinePlusPuckRetentionMl"] as? NSNumber)?.doubleValue == (samplePhys["machinePlusPuckRetentionMl"] as? NSNumber)?.doubleValue)
        #expect((histPhys["meanPuckResistance"] as? NSNumber)?.doubleValue == (samplePhys["meanPuckResistance"] as? NSNumber)?.doubleValue)
        #expect((histPhys["hasScaleNetBeverageEvidence"] as? Bool) == true)

        // Add a second same-curve shot with matching 15s duration to verify exact `shotId` filtering and `consistencyReport` scoring parity.
        let shotId2 = try await shotHistory.begin(curveId: "factory-v3-001", atMs: nowMs - 17_000, slot: 1)
        try await shotHistory.saveSamples(id: shotId2, points: samples)
        try await shotHistory.transition(
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_600,
            atMs: nowMs - 2_000,
            timing: ShotTimingEvidence(shotId: shotId2, seconds: 12, sampleCoverageMs: 12_000, interrupted: false)
        )
        await registry.setPinnedGhostShotIdProvider { shotId }

        let singleShotRes = try await registry.callTool(
            name: "list_extraction_history",
            arguments: .object(["shotId": .string(shotId2)]),
            context: readCtx
        )
        #expect(!singleShotRes.isError)
        let singleRoot = try parseJSON(singleShotRes.contentText)
        let singleItems = try #require(singleRoot["items"] as? [[String: Any]])
        #expect(singleItems.count == 1)
        #expect(singleItems[0]["shotId"] as? String == shotId2)
        let consistency = try #require(singleItems[0][ShotConsistencyReport.JSONKey.consistencyReport] as? [String: Any])
        #expect(consistency[ShotConsistencyReport.JSONKey.baselineKind] as? String == ConsistencyBaselineKind.pinnedGhost.rawValue)
        #expect((consistency[ShotConsistencyReport.JSONKey.score] as? NSNumber)?.intValue == 100)
    }
}
