import Foundation
import Testing
@testable import HoyiProtocol

@Suite("M7 Eco-Care: Multi-Format Community Curve Approximator")
struct ExternalCurveImporterTests {
    private static let fixedDraftId = "draft-11111111-2222-3333-4444-555555555555"

    private func assertWireExecutable(_ doc: CustomCurveDocument) throws {
        try doc.validate()
        let noScale = CustomCurveAdapter.profile(doc, scaleConnected: false)
        let withScale = CustomCurveAdapter.profile(doc, scaleConnected: true)
        #expect(noScale != nil, "Mapped curve must adapt without scale")
        #expect(withScale != nil, "Mapped curve must adapt with scale")
        if let noScale {
            let cmd = try CoffeeCommands.start(noScale.parameters)
            #expect(OutboundWritePolicy.authorizeCoffeeWrite(cmd.frame).isAllowed)
        }
        if let withScale {
            let cmd = try CoffeeCommands.start(withScale.parameters)
            #expect(OutboundWritePolicy.authorizeCoffeeWrite(cmd.frame).isAllowed)
        }
    }

    @Test("Decent .tcl 6-stage variable-temp profile compresses to <=4 stages with full lossy warnings")
    func decentTclMultiStageCompressionAndWarnings() throws {
        let tcl = """
        # Decent Espresso blooming profile
        profile_title {Blooming Light Roast}
        author {Community Barista}
        espresso_temperature 93.0
        final_desired_shot_weight 40.0
        final_desired_shot_volume 85.0
        advanced_shot {
          {name {Fill} temperature 94.0 sensor coffee pump flow transition fast flow 4.5 pressure 2.0 seconds 12.0 volume 100 exit_if 1 exit_type pressure_over exit_pressure_over 3.5 max_flow_or_pressure 4.0}
          {name {Bloom} temperature 93.5 sensor coffee pump pressure transition fast pressure 1.5 flow 0.0 seconds 15.0 volume 100 exit_if 0}
          {name {Ramp} temperature 92.0 sensor coffee pump pressure transition smooth pressure 8.5 flow 0.0 seconds 6.0 volume 100 exit_if 0}
          {name {Peak} temperature 91.0 sensor coffee pump pressure transition fast pressure 9.0 flow 0.0 seconds 10.0 volume 100 exit_if 0 max_flow_or_pressure 3.0}
          {name {Mid Decline} temperature 90.0 sensor coffee pump pressure transition smooth pressure 7.0 flow 0.0 seconds 8.0 volume 100 exit_if 0}
          {name {Tail} temperature 88.0 sensor coffee pump pressure transition smooth pressure 5.0 flow 0.0 seconds 8.0 volume 100 exit_if 0}
        }
        """

        #expect(ExternalCurveImporter.detectFormat(tcl) == .decentTCL)
        let result = try ExternalCurveImporter.importCurve(tcl, draftId: Self.fixedDraftId)

        #expect(result.sourceFormat == .decentTCL)
        #expect(result.sourceTitle == "Blooming Light Roast")
        #expect(result.sourceAuthor == "Community Barista")
        #expect(result.originalStageCount == 6)
        #expect((2...4).contains(result.document.stages.count))
        #expect(result.document.targetHundredthsGram == 4000)
        // Average of [94.0, 93.5, 92.0, 91.0, 90.0, 88.0] = 91.416 -> 91°C
        #expect(result.document.temperatureC == 91)

        // Verify mandatory lossy warnings
        #expect(result.lossyWarnings.contains { $0.contains("6 段") && $0.contains("4 段") })
        #expect(result.lossyWarnings.contains { $0.contains("变温") })
        #expect(result.lossyWarnings.contains { $0.contains("条件跳步") })
        #expect(result.lossyWarnings.contains { $0.contains("限幅") })
        #expect(result.lossyWarnings.contains { $0.contains("斜坡") })

        try assertWireExecutable(result.document)
    }

    @Test("Decent .tcl legacy simple keys parse cleanly into executable HOYI curve")
    func decentTclLegacyKeys() throws {
        let tcl = """
        profile_title "Classic 9 Bar"
        espresso_temperature 93.0
        settings_profile_type settings_2a
        preinfusion_time 8
        preinfusion_flow_rate 3.5
        preinfusion_stop_pressure 3.0
        espresso_hold_time 20
        espresso_pressure 9.0
        espresso_decline_time 8
        pressure_end 6.0
        final_desired_shot_weight 36.0
        """

        #expect(ExternalCurveImporter.detectFormat(tcl) == .decentTCL)
        let result = try ExternalCurveImporter.importCurve(tcl, draftId: Self.fixedDraftId)
        #expect(result.document.name == "Classic 9 Bar")
        #expect(result.document.stages.count == 3)
        #expect(result.document.temperatureC == 93)
        #expect(result.document.targetHundredthsGram == 3600)
        #expect(!result.lossyWarnings.isEmpty)
        try assertWireExecutable(result.document)
    }

    @Test("Decent JSON v2 hybrid profile preserves HOYI Stage-1 pressure + Stage-2..3 flow without mode loss")
    func decentJsonHybridPreservation() throws {
        let json = """
        {
          "title": "Hybrid Flow Decline",
          "author": "Tester",
          "beverage_type": "espresso",
          "target_weight": 38.5,
          "target_volume": 80,
          "steps": [
            {
              "name": "Pre-wet",
              "temperature": 93.0,
              "sensor": "coffee",
              "pump": "pressure",
              "transition": "fast",
              "pressure": 2.5,
              "flow": 0,
              "volume": 20,
              "seconds": 8
            },
            {
              "name": "Main Flow",
              "temperature": 93.0,
              "sensor": "coffee",
              "pump": "flow",
              "transition": "fast",
              "pressure": 0,
              "flow": 2.4,
              "volume": 35,
              "seconds": 15,
              "limiter": { "value": 9.0, "range": 0.5 }
            },
            {
              "name": "Finish Flow",
              "temperature": 93.0,
              "sensor": "coffee",
              "pump": "flow",
              "transition": "smooth",
              "pressure": 0,
              "flow": 1.6,
              "volume": 25,
              "seconds": 12,
              "exit": { "type": "weight", "condition": "over", "value": 38.5 }
            }
          ]
        }
        """

        #expect(ExternalCurveImporter.detectFormat(json) == .decentJSON)
        let result = try ExternalCurveImporter.importCurve(json, draftId: Self.fixedDraftId)
        #expect(result.sourceFormat == .decentJSON)
        #expect(result.document.controlMode == .flow)
        #expect(result.document.configuration?.variableFlowLogic == true)
        #expect(result.document.configuration?.firstSegmentFlowMode == false)
        #expect(result.document.stages.count == 3)
        #expect(result.document.stages[0].target == 25) // 2.5 bar
        #expect(result.document.stages[1].target == 24) // 2.4 ml/s
        #expect(result.document.stages[2].target == 16) // 1.6 ml/s
        #expect(result.document.targetHundredthsGram == 3850)
        #expect(result.lossyWarnings.contains { $0.contains("限幅") })
        #expect(result.lossyWarnings.contains { $0.contains("条件跳步") })
        try assertWireExecutable(result.document)
    }

    @Test("GaggiMate JSON with adaptive transition & gravimetric targets maps with explicit warnings")
    func gaggiMateJsonImport() throws {
        let json = """
        {
          "label": "GaggiMate Turbo",
          "type": "pro",
          "temperature": 92.0,
          "phases": [
            {
              "name": "Preinfusion",
              "phase": "preinfusion",
              "duration": 6,
              "pump": { "target": "flow", "flow": 3.0, "pressure": 3.0 },
              "transition": { "type": "linear", "duration": 2, "adaptive": true },
              "targets": [{ "type": "pressure", "operator": "gte", "value": 2.5 }]
            },
            {
              "name": "Turbo Pull",
              "phase": "brew",
              "duration": 18,
              "pump": { "target": "pressure", "pressure": 6.0, "flow": 4.5 },
              "transition": { "type": "instant", "duration": 0, "adaptive": false },
              "targets": [{ "type": "weight", "operator": "gte", "value": 45.0 }]
            }
          ]
        }
        """

        #expect(ExternalCurveImporter.detectFormat(json) == .gaggiMateJSON)
        let result = try ExternalCurveImporter.importCurve(json, draftId: Self.fixedDraftId)
        #expect(result.sourceFormat == .gaggiMateJSON)
        #expect(result.document.name == "GaggiMate Turbo")
        #expect(result.document.temperatureC == 92)
        #expect(result.document.targetHundredthsGram == 4500)
        #expect(result.lossyWarnings.contains { $0.contains("自适应") })
        #expect(result.lossyWarnings.contains { $0.contains("条件跳步") })
        #expect(result.lossyWarnings.contains { $0.contains("首段流速") })
        try assertWireExecutable(result.document)
    }

    @Test("Meticulous JSON with power stage, multi-point dynamics & limits maps safely with warnings")
    func meticulousJsonImport() throws {
        let json = """
        {
          "name": "Meticulous Lever Decline",
          "author": "Meticulous Lab",
          "temperature": 94.0,
          "final_weight": 36.0,
          "stages": [
            {
              "name": "Motor Fill",
              "key": "fill",
              "type": "power",
              "dynamics": { "points": [[0, 40], [5, 45]], "over": "time", "interpolation": "linear" },
              "exit_triggers": [{ "type": "pressure", "value": 3.0, "comparison": "over" }],
              "limits": [{ "type": "flow", "value": 4.0 }]
            },
            {
              "name": "Peak",
              "key": "peak",
              "type": "pressure",
              "dynamics": { "points": [[0, 9.0], [10, 8.8]], "over": "time", "interpolation": "linear" },
              "exit_triggers": [{ "type": "time", "value": 10 }]
            },
            {
              "name": "Decline",
              "key": "decline",
              "type": "pressure",
              "dynamics": { "points": [[0, 8.5], [15, 4.5]], "over": "time", "interpolation": "curve" },
              "exit_triggers": [{ "type": "weight", "value": 36.0 }]
            }
          ]
        }
        """

        #expect(ExternalCurveImporter.detectFormat(json) == .meticulousJSON)
        let result = try ExternalCurveImporter.importCurve(json, draftId: Self.fixedDraftId)
        #expect(result.sourceFormat == .meticulousJSON)
        #expect(result.document.name == "Meticulous Lever Decline")
        #expect(result.document.temperatureC == 94)
        #expect(result.document.targetHundredthsGram == 3600)
        #expect(result.lossyWarnings.contains { $0.contains("功率") })
        #expect(result.lossyWarnings.contains { $0.contains("斜坡") || $0.contains("多点") })
        #expect(result.lossyWarnings.contains { $0.contains("限幅") })
        #expect(result.lossyWarnings.contains { $0.contains("条件跳步") })
        try assertWireExecutable(result.document)
    }

    @Test("Clamps out-of-range temperature/pressure and splits single-stage flow into 2 valid stages")
    func clampingAndSingleFlowSplit() throws {
        let json = """
        {
          "name": "Extreme Single Flow",
          "temperature": 112.0,
          "final_weight": 40.0,
          "stages": [
            {
              "name": "High Flow",
              "key": "s1",
              "type": "flow",
              "dynamics": { "points": [[0, 14.0], [12, 14.0]], "over": "time" },
              "exit_triggers": [{ "type": "time", "value": 12 }]
            }
          ]
        }
        """

        let result = try ExternalCurveImporter.importCurve(json, draftId: Self.fixedDraftId)
        #expect(result.document.temperatureC == 105)
        #expect(result.document.stages.count == 2)
        #expect(result.document.stages.allSatisfy { $0.target == 100 }) // clamped to 10.0 ml/s
        #expect(result.lossyWarnings.contains { $0.contains("75–105°C") })
        #expect(result.lossyWarnings.contains { $0.contains("拆分为 2 段") })
        #expect(result.lossyWarnings.contains { $0.contains("钳位") })
        try assertWireExecutable(result.document)
    }

    @Test("Does not hijack native OpenHOYI local-curve JSON and rejects invalid payloads")
    func nativeExclusionAndErrorHandling() throws {
        let nativeJson = """
        {
          "schema": 1,
          "kind": "openhoyi.local-curve",
          "id": "draft-11111111-2222-3333-4444-555555555555",
          "name": "Native",
          "temperatureC": 93,
          "targetHundredthsGram": 3600,
          "controlMode": "pressure",
          "stages": [{"target": 90, "waterTenthsMl": 600}]
        }
        """
        #expect(ExternalCurveImporter.detectFormat(nativeJson) == nil)
        #expect(throws: ExternalCurveImportError.emptyPayload) {
            try ExternalCurveImporter.importCurve("   ")
        }
        #expect(throws: ExternalCurveImportError.unrecognizedFormat) {
            try ExternalCurveImporter.importCurve("{\"hello\":\"world\"}")
        }
    }
}
