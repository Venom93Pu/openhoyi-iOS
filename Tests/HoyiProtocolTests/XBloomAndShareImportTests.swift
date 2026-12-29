import Foundation
import Testing
@testable import HoyiProtocol

@Suite("xBloom Link Parser, Recipe Mapper & Curve Import Router")
struct XBloomAndShareImportTests {
    private let sampleLightRoastJSON = """
    {
      "info": "Operation Successful",
      "result": "success",
      "recipeVo": {
        "tableId": 39703,
        "theName": "Light Roast",
        "cupType": 1,
        "cupTypeName": "XPOD",
        "dose": 15.0,
        "grandWater": 16.0,
        "grinderSize": 63.0,
        "isSetGrinderSize": 1,
        "rpm": 120,
        "isEnableBypassWater": 2,
        "bypassVolume": 5.0,
        "bypassTemp": 40.0,
        "pourCount": 4,
        "pourList": [
          {"theName": "Bloom", "volume": 50.0, "temperature": 93.0, "flowRate": 3.0, "pausing": 11, "pattern": 3, "isEnableVibrationBefore": 2, "isEnableVibrationAfter": 1},
          {"theName": "Pour1", "volume": 65.0, "temperature": 95.0, "flowRate": 3.5, "pausing": 10, "pattern": 2, "isEnableVibrationBefore": 2, "isEnableVibrationAfter": 2},
          {"theName": "Pour2", "volume": 65.0, "temperature": 94.0, "flowRate": 3.5, "pausing": 8, "pattern": 2, "isEnableVibrationBefore": 2, "isEnableVibrationAfter": 2},
          {"theName": "Pour3", "volume": 60.0, "temperature": 93.0, "flowRate": 3.5, "pausing": 5, "pattern": 3, "isEnableVibrationBefore": 2, "isEnableVibrationAfter": 2}
        ]
      }
    }
    """

    private func makeSampleSingleCurve() -> CustomCurveDocument {
        CustomCurveDocument(
            id: "draft-11111111-1111-3111-8111-111111111111",
            name: "测试单段",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: [CustomCurveDocument.Stage(target: 90, waterTenthsMl: 400)]
        )
    }

    private func makeSampleSequence() -> CurveSequenceDocument {
        CurveSequenceDocument(
            id: "seq-22222222-2222-3222-8222-222222222222",
            name: "测试序列",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: .init(pours: 4, waterPerPourMl: 50, flowTenthsMlPerSecond: 35, cycleEverySeconds: 30, startTemperatureC: 93, doseTenthsGram: 150)
        )
    }

    private func makeFutureVersionShareLink(version: UInt8, corruptCRC: Bool = false) -> String {
        var body: [UInt8] = [version, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09]
        var crc = CurveShareCodec.crc16(body)
        if corruptCRC {
            crc ^= 0x00FF
        }
        body.append(UInt8((crc >> 8) & 0xFF))
        body.append(UInt8(crc & 0xFF))
        let encoded = Data(body).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return CurveShareCodec.deepLinkPrefix + encoded
    }

    // MARK: - Review Focus #3: Link Parsing & Zero-SSRF Host Allowlist

    @Test("parseAcceptsBareAndChatEmbeddedOfficialXBloomLinks")
    func parseAcceptsBareAndChatEmbeddedOfficialXBloomLinks() {
        #expect(
            XBloomLinkParser.parse("https://share-h5.xbloom.com?id=yt6qpBQfZwsB0100lMbbkQ%3D%3D")
                == .shareId(id: "yt6qpBQfZwsB0100lMbbkQ==", region: .global)
        )
        #expect(
            XBloomLinkParser.parse("试试这个浅烘配方：https://share-h5.xbloom.com/?id=M5x%2FPZSbVGeaA2ho9fXXpg%3D%3D，味道不错！")
                == .shareId(id: "M5x/PZSbVGeaA2ho9fXXpg==", region: .global)
        )
        #expect(
            XBloomLinkParser.parse("https://share-h5.xbloomcoffee.cn?id=abc123%2B%2F%3D%3D")
                == .shareId(id: "abc123+/==", region: .china)
        )
        #expect(
            XBloomLinkParser.parse("国行配方分享：https://share-h5.xbloomcoffee.cn/?id=cnToken%3D%3D，推荐试冲。")
                == .shareId(id: "cnToken==", region: .china)
        )
        #expect(
            XBloomLinkParser.parse("https://collective.xbloom.com/recipe/12345")
                == .collectiveRecipeId(12345)
        )
        #expect(
            XBloomLinkParser.parse("Check this out: https://collective.xbloom.com/recipe/780826/).")
                == .collectiveRecipeId(780826)
        )
    }

    @Test("parseRejectsArbitraryHostsUserinfoSpoofsAndInvalidIds")
    func parseRejectsArbitraryHostsUserinfoSpoofsAndInvalidIds() {
        let rejected = [
            "http://127.0.0.1/recipe/1",
            "https://evil.com/xbloom.com?id=x",
            "https://share-h5.xbloom.com.evil.com/?id=abc",
            "https://notxbloom.com/?id=abc",
            "https://evil.com/?next=https://share-h5.xbloom.com/?id=abc",
            "https://user:pass@share-h5.xbloom.com/?id=abc",
            "https://share-h5.xbloom.com@evil.com/?id=abc",
            "https://collective.xbloom.com/recipe/0",
            "https://collective.xbloom.com/recipe/-5",
            "https://collective.xbloom.com/recipe/abc",
            "https://example.com/?id=abc",
            "openhoyi://curve#abc",
            "{\"schema\":1}",
            "",
        ]
        for candidate in rejected {
            #expect(XBloomLinkParser.parse(candidate) == nil, "Expected rejection for: \(candidate)")
        }
    }

    // MARK: - Review Focus #3: Recipe Validation & Deterministic Mapping

    @Test("mapRecipeDetailJSONRejectsTeaPourCountTempsSpanAndInvalidStages")
    func mapRecipeDetailJSONRejectsTeaPourCountTempsSpanAndInvalidStages() {
        let teaJSON = sampleLightRoastJSON.replacingOccurrences(of: "\"cupType\": 1", with: "\"cupType\": 4")
        #expect(throws: XBloomImportError.teaRecipeUnsupported) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(Data(teaJSON.utf8))
        }

        let lowTempJSON = sampleLightRoastJSON.replacingOccurrences(of: "\"temperature\": 93.0", with: "\"temperature\": 79.0")
        #expect(throws: XBloomImportError.temperatureTooLow) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(Data(lowTempJSON.utf8))
        }

        let highTempJSON = sampleLightRoastJSON.replacingOccurrences(of: "\"temperature\": 95.0", with: "\"temperature\": 106.0")
        #expect(throws: XBloomImportError.temperatureTooHigh) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(Data(highTempJSON.utf8))
        }

        let wideSpanJSON = """
        {
          "result": "success",
          "recipeVo": {
            "tableId": 1001,
            "theName": "Wide Temp Drop",
            "cupType": 2,
            "dose": 15.0,
            "pourCount": 2,
            "pourList": [
              {"theName": "Bloom", "volume": 50.0, "temperature": 94.0, "flowRate": 3.0, "pausing": 15, "pattern": 2},
              {"theName": "Pour1", "volume": 150.0, "temperature": 88.0, "flowRate": 3.5, "pausing": 5, "pattern": 2}
            ]
          }
        }
        """
        #expect(throws: XBloomImportError.temperatureSpanTooWide) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(Data(wideSpanJSON.utf8))
        }

        let elevenPours = (0..<11).map { idx in
            #"{"theName":"P\#(idx)","volume":20.0,"temperature":92.0,"flowRate":3.0,"pausing":5,"pattern":2}"#
        }.joined(separator: ",")
        let tooManyPoursJSON = #"{"result":"success","recipeVo":{"tableId":1,"cupType":2,"pourCount":11,"pourList":[\#(elevenPours)]}}"#
        #expect(throws: XBloomImportError.pourCountOutOfRange) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(Data(tooManyPoursJSON.utf8))
        }

        let zeroPoursJSON = #"{"result":"success","recipeVo":{"tableId":1,"cupType":2,"pourCount":0,"pourList":[]}}"#
        #expect(throws: XBloomImportError.pourCountOutOfRange) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(Data(zeroPoursJSON.utf8))
        }

        let badStageJSON = #"{"result":"success","recipeVo":{"tableId":1,"cupType":2,"pourCount":1,"pourList":[{"theName":"Main","volume":1.0,"temperature":92.0,"flowRate":3.0,"pausing":0}]}}"#
        #expect(throws: XBloomImportError.invalidStageParameter) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(Data(badStageJSON.utf8))
        }

        let invalidUTF8 = Data([0x7B, 0xFF, 0x7D])
        #expect(throws: XBloomImportError.self) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(invalidUTF8)
        }
    }

    @Test("mapRecipeDetailJSONHandlesExtremeFiniteDoublesWithoutCrashing")
    func mapRecipeDetailJSONHandlesExtremeFiniteDoublesWithoutCrashing() throws {
        func makeExtremeJSON(
            temperature: String = "92.0",
            volume: String = "50.0",
            flowRate: String = "3.0",
            pausing: String = "10",
            bypassEnabled: Int = 2,
            bypassVolume: String = "35.0",
            bypassTemp: String = "85.0"
        ) -> Data {
            let text = """
            {
              "result": "success",
              "recipeVo": {
                "tableId": 9001,
                "theName": "Extreme Double Test",
                "cupType": 2,
                "dose": 15.0,
                "isEnableBypassWater": \(bypassEnabled),
                "bypassVolume": \(bypassVolume),
                "bypassTemp": \(bypassTemp),
                "pourCount": 2,
                "pourList": [
                  {"theName": "Bloom", "volume": \(volume), "temperature": \(temperature), "flowRate": \(flowRate), "pausing": \(pausing), "pattern": 2},
                  {"theName": "Pour1", "volume": 100.0, "temperature": 92.0, "flowRate": 3.0, "pausing": 5, "pattern": 2}
                ]
              }
            }
            """
            return Data(text.utf8)
        }

        // temperature: 1e20, -1e20, 1e308
        #expect(throws: XBloomImportError.temperatureTooHigh) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(makeExtremeJSON(temperature: "1e20"))
        }
        #expect(throws: XBloomImportError.temperatureTooLow) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(makeExtremeJSON(temperature: "-1e20"))
        }
        #expect(throws: XBloomImportError.temperatureTooHigh) {
            _ = try XBloomLinkParser.mapRecipeDetailJSON(makeExtremeJSON(temperature: "1e308"))
        }

        // volume: 1e20, -1e20, 1e308
        for extreme in ["1e20", "-1e20", "1e308"] {
            #expect(throws: XBloomImportError.invalidStageParameter) {
                _ = try XBloomLinkParser.mapRecipeDetailJSON(makeExtremeJSON(volume: extreme))
            }
        }

        // flowRate: 1e20, -1e20, 1e308 (1e308 * 10.0 overflows to +.infinity)
        for extreme in ["1e20", "-1e20", "1e308"] {
            #expect(throws: XBloomImportError.invalidStageParameter) {
                _ = try XBloomLinkParser.mapRecipeDetailJSON(makeExtremeJSON(flowRate: extreme))
            }
        }

        // pausing: 1e20, 1e308 clamp to 180; -1e20 clamps to 4 and increments clampedPauseCount
        for highPause in ["1e20", "1e308"] {
            let mapped = try XBloomLinkParser.mapRecipeDetailJSON(makeExtremeJSON(pausing: highPause))
            guard case .sequence(let seq) = mapped.share else {
                Issue.record("Expected sequence for pausing=\(highPause)")
                return
            }
            #expect(seq.customGroup?.steps.first?.restAfterSeconds == 180)
            #expect(mapped.clampedPauseCount == 0)
        }
        let lowPauseMapped = try XBloomLinkParser.mapRecipeDetailJSON(makeExtremeJSON(pausing: "-1e20"))
        guard case .sequence(let lowPauseSeq) = lowPauseMapped.share else {
            Issue.record("Expected sequence for pausing=-1e20")
            return
        }
        #expect(lowPauseSeq.customGroup?.steps.first?.restAfterSeconds == 4)
        #expect(lowPauseMapped.clampedPauseCount == 1)

        // bypassVolume: 1e20, -1e20, 1e308 ignored cleanly
        for extreme in ["1e20", "-1e20", "1e308"] {
            let mapped = try XBloomLinkParser.mapRecipeDetailJSON(
                makeExtremeJSON(bypassEnabled: 1, bypassVolume: extreme, bypassTemp: "85.0")
            )
            #expect(mapped.bypassVolumeMl == nil)
            #expect(mapped.bypassTempC == nil)
            #expect(!mapped.persistedNote.contains("Bypass"))
        }

        // bypassTemp: 1e20, -1e20, 1e308 ignored cleanly without corrupting note
        for extreme in ["1e20", "-1e20", "1e308"] {
            let mapped = try XBloomLinkParser.mapRecipeDetailJSON(
                makeExtremeJSON(bypassEnabled: 1, bypassVolume: "35.0", bypassTemp: extreme)
            )
            #expect(mapped.bypassVolumeMl == 35)
            #expect(mapped.bypassTempC == nil)
            #expect(!mapped.persistedNote.contains("Bypass"))
        }
    }

    @Test("mapRecipeDetailJSONMapsSinglePourAndFourPourDeterministically")
    func mapRecipeDetailJSONMapsSinglePourAndFourPourDeterministically() throws {
        // 1-pour -> deterministic draft-<uuidv3> single flow curve
        let singleJSON = """
        {
          "result": "success",
          "recipeVo": {
            "tableId": 3003,
            "theName": "Single Pour",
            "cupType": 2,
            "dose": 15.0,
            "pourCount": 1,
            "pourList": [
              {"theName": "Main", "volume": 200.0, "temperature": 92.0, "flowRate": 3.2, "pausing": 0, "pattern": 2}
            ]
          }
        }
        """
        let singleA = try XBloomLinkParser.mapRecipeDetailJSON(Data(singleJSON.utf8))
        let singleB = try XBloomLinkParser.mapRecipeDetailJSON(Data(singleJSON.utf8))
        #expect(singleA == singleB)
        guard case .singleCurve(let singleDoc) = singleA.share else {
            Issue.record("Expected singleCurve for 1-pour recipe")
            return
        }
        #expect(singleDoc.id.hasPrefix("draft-"))
        #expect(singleDoc.id.dropFirst(19).hasPrefix("-3")) // RFC 4122 UUIDv3 version nibble
        #expect(singleDoc.controlMode == .flow)
        #expect(singleDoc.temperatureC == 92)
        #expect(singleDoc.totalWaterLimitMl == 200)
        #expect(singleDoc.stages == [.init(target: 32, waterTenthsMl: 1000), .init(target: 32, waterTenthsMl: 1000)])
        #expect(CustomCurveAdapter.profile(singleDoc, scaleConnected: false, slot: 7) != nil)

        // 4-pour -> deterministic seq-<uuidv3> customGroup sequence with exact note formatting
        let fourA = try XBloomLinkParser.mapRecipeDetailJSON(Data(sampleLightRoastJSON.utf8))
        let fourB = try XBloomLinkParser.mapRecipeDetailJSON(Data(sampleLightRoastJSON.utf8))
        #expect(fourA == fourB)
        guard case .sequence(let seqDoc) = fourA.share else {
            Issue.record("Expected sequence for 4-pour recipe")
            return
        }
        #expect(seqDoc.id.hasPrefix("seq-"))
        #expect(seqDoc.id.dropFirst(17).hasPrefix("-3")) // RFC 4122 UUIDv3 version nibble
        #expect(seqDoc.mode == .customGroup)
        #expect(seqDoc.name == "xBloom · Light Roast")
        #expect(seqDoc.doseTenthsGram == 150)
        #expect(seqDoc.customGroup?.steps.count == 4)
        #expect(seqDoc.customGroup?.steps.map(\.restAfterSeconds) == [11, 10, 8, 5])
        #expect(fourA.grinderSize == 63)
        #expect(fourA.grinderRpm == 120)
        #expect(fourA.clampedPauseCount == 0)
        #expect(fourA.hasPatternOrAgitation == true)
        #expect(fourA.bypassVolumeMl == nil)
        #expect(seqDoc.brewNote == "xBloom (XPOD) · 15.0g (1:16.0) · Grind #63 / 120 RPM")

        // Short pause clamped to 4...180 and bypass note formatted cleanly
        let bypassAndClampJSON = """
        {
          "result": "success",
          "recipeVo": {
            "tableId": 2002,
            "theName": "Bypass Test",
            "cupType": 2,
            "cupTypeName": "OMNI",
            "dose": 16.0,
            "isEnableBypassWater": 1,
            "bypassVolume": 35.0,
            "bypassTemp": 85.0,
            "isSetGrinderSize": 1,
            "grinderSize": 55.0,
            "rpm": 90,
            "pourCount": 2,
            "pourList": [
              {"theName": "Bloom", "volume": 50.0, "temperature": 92.0, "flowRate": 3.0, "pausing": 1, "pattern": 2},
              {"theName": "Pour1", "volume": 150.0, "temperature": 90.0, "flowRate": 3.5, "pausing": 240, "pattern": 1}
            ]
          }
        }
        """
        let bypassImport = try XBloomLinkParser.mapRecipeDetailJSON(Data(bypassAndClampJSON.utf8))
        guard case .sequence(let bypassSeq) = bypassImport.share else {
            Issue.record("Expected sequence for 2-pour recipe")
            return
        }
        #expect(bypassImport.bypassVolumeMl == 35)
        #expect(bypassImport.bypassTempC == 85)
        #expect(bypassImport.clampedPauseCount == 1)
        #expect(bypassSeq.customGroup?.steps.map(\.restAfterSeconds) == [4, 180])
        #expect(bypassSeq.brewNote == "xBloom (OMNI) · 16.0g (1:12.5) · Grind #55 / 90 RPM · Bypass +35mL@85°C · Min pause 4s")
    }

    // MARK: - Unified CurveImportRouter

    @Test("curveImportRouterHonorsPrecedenceSizeCapAndUnsupportedVersion")
    func curveImportRouterHonorsPrecedenceSizeCapAndUnsupportedVersion() throws {
        let single = makeSampleSingleCurve()
        let sequence = makeSampleSequence()
        let deepLink = try CurveShareCodec.encodeDeepLink(single)
        let webLink = try CurveShareCodec.encodeShareUrl(sequence)
        let barePayload = try CurveShareCodec.encodeSingle(single)

        // Priority 1: CurveShareCodec links & bare payload win over embedded xBloom link
        let combined = "\(deepLink)\nhttps://share-h5.xbloom.com/?id=abc%3D%3D"
        guard case .share(.singleCurve(let fromDeep)) = try CurveImportRouter.decodeLocal(combined) else {
            Issue.record("Expected CurveShareCodec deep link to take priority over xBloom link")
            return
        }
        #expect(fromDeep.name == single.name)

        guard case .share(.sequence(let fromWeb)) = try CurveImportRouter.decodeLocal(webLink) else {
            Issue.record("Expected web share URL to decode sequence")
            return
        }
        #expect(fromWeb.name == sequence.name)

        guard case .share(.singleCurve(let fromBare)) = try CurveImportRouter.decodeLocal(barePayload) else {
            Issue.record("Expected bare CurveShareCodec payload to decode single curve")
            return
        }
        #expect(fromBare.name == single.name)

        // Priority 2: CustomCurveDocument JSON
        let singleJSON = try single.encode()
        guard case .share(.singleCurve(let decodedSingle)) = try CurveImportRouter.decodeLocal(singleJSON) else {
            Issue.record("Expected single curve JSON route")
            return
        }
        #expect(decodedSingle == single)

        // Priority 3: CurveSequenceDocument JSON
        let seqJSON = try sequence.encode()
        guard case .share(.sequence(let decodedSeq)) = try CurveImportRouter.decodeLocal(seqJSON) else {
            Issue.record("Expected sequence JSON route")
            return
        }
        #expect(decodedSeq == sequence)

        // Priority 4: XBloom link
        guard case .xBloom(let target) = try CurveImportRouter.decodeLocal("https://share-h5.xbloomcoffee.cn/?id=cn%3D%3D") else {
            Issue.record("Expected xBloom link route")
            return
        }
        #expect(target == .shareId(id: "cn==", region: .china))

        // Unsupported version with valid CRC-16 preserved
        let futureLink = makeFutureVersionShareLink(version: 3, corruptCRC: false)
        #expect(throws: CurveShareError.unsupportedVersion(found: 3, maxSupported: 2)) {
            _ = try CurveImportRouter.decodeLocal(futureLink)
        }

        // Corrupted CRC-16 on v3 link must report checksumMismatch, NOT unsupportedVersion
        let corruptFutureLink = makeFutureVersionShareLink(version: 3, corruptCRC: true)
        #expect(throws: CurveShareError.checksumMismatch) {
            _ = try CurveImportRouter.decodeLocal(corruptFutureLink)
        }

        // Size cap: 128 KiB + 1 byte rejected
        let oversized = String(repeating: "a", count: 128 * 1024 + 1)
        #expect(throws: CurveShareError.self) {
            _ = try CurveImportRouter.decodeLocal(oversized)
        }
    }
}
