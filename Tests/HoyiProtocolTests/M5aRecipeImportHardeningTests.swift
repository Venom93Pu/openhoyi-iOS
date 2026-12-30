import Foundation
import Testing
@testable import HoyiProtocol

@Suite("M5a Task 2: Recipe Paste Import Hardening (#376, zero RUM)")
struct M5aRecipeImportHardeningTests {
    private func makeSampleFlowCurve() -> CustomCurveDocument {
        CustomCurveDocument(
            id: "draft-33333333-3333-3333-8333-333333333333",
            name: "浅烘花香流控",
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .flow,
            stages: [
                CustomCurveDocument.Stage(target: 20, waterTenthsMl: 180),
                CustomCurveDocument.Stage(target: 25, waterTenthsMl: 300),
                CustomCurveDocument.Stage(target: 18, waterTenthsMl: 220),
            ],
            totalWaterLimitMl: 70,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: true,
                preinfusionSeconds: 5,
                firstDurationSeconds: 10,
                compensationHundredthsGram: 120,
                inactiveStages: [CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0)]
            )
        )
    }

    private func makeSampleSequence() -> CurveSequenceDocument {
        CurveSequenceDocument(
            id: "seq-44444444-4444-3444-8444-444444444444",
            name: "四段手冲",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: .init(
                pours: 4,
                waterPerPourMl: 50,
                firstPourMl: 45,
                flowTenthsMlPerSecond: 35,
                cycleEverySeconds: 30,
                firstCycleSeconds: 35,
                startTemperatureC: 93,
                laterTemperatureC: 91,
                changeAtPour: 3,
                doseTenthsGram: 150
            )
        )
    }

    private func makeFutureVersionPayload(version: UInt8) -> String {
        var body: [UInt8] = [version, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09]
        let crc = CurveShareCodec.crc16(body)
        body.append(UInt8((crc >> 8) & 0xFF))
        body.append(UInt8(crc & 0xFF))
        return CurveShareCodec.encodeBase64UrlNoPadding(body)
    }

    @Test("stripInvisibleFormatChars removes zero-width, BOM, BiDi, and soft-hyphen characters")
    func stripInvisibleFormatCharsRemovesFormatScalars() {
        let dirty = "\u{FEFF}配方\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{202A}\u{202E}\u{2060}\u{00AD}链接"
        #expect(CurveShareCodec.stripInvisibleFormatChars(dirty) == "配方链接")
    }

    @Test("extracts and decodes whitespace-free Chinese share links, ?d=/?c=, Markdown, multi-link, and bare codes")
    func decodesHardenedOpenHoyiShareInputs() throws {
        let sampleFlow = makeSampleFlowCurve()
        let url = try CurveShareCodec.encodeShareUrl(sampleFlow)
        let payload = try CurveShareCodec.encodeSingle(sampleFlow)
        let deepLink = try CurveShareCodec.encodeDeepLink(sampleFlow)

        let wrappedInputs: [String] = [
            // Whitespace-free Chinese wrappers (WeChat / Xiaohongshu)
            "配方链接：\(url)",
            "分享一条浅烘曲线\(url)超好喝",
            "「\(url)」",
            // Markdown link without whitespace
            "[浅烘花香](\(url))",
            // Trailing ASCII and Chinese punctuation
            "\(url)。",
            "\(url)!",
            "\(url))",
            // BOM + zero-width characters copied from rich text
            "\u{FEFF}配方：\u{200B}\(url)\u{200C}。",
            // GitHub Pages ?d= and ?c= query parameter forms embedded in Chinese text
            "试试这个：https://boolean93.github.io/openhoyi/curve/?d=\(payload)，口感干净",
            "带参数：https://boolean93.github.io/openhoyi/curve/index.html?from=wx&c=\(payload)！",
            "大小写参数：https://boolean93.github.io/openhoyi/curve/?D=\(payload)！",
            // Uppercase scheme/host and #c= / #d= prefixes
            "HTTPS://BOOLEAN93.GITHUB.IO/openhoyi/curve/#c=\(payload)",
            "点这里导入：\(deepLink)。",
            "点这里导入：openhoyi://curve/?d=\(payload)！",
            "点这里导入：openhoyi://curve?C=\(payload)",
            // Multiple links: non-OpenHOYI first, valid OpenHOYI second
            "先看https://example.com/blog 再导入\(url)",
            // Multiple OpenHOYI links: broken first, valid second
            "旧链接：https://boolean93.github.io/openhoyi/curve/#brokenpayload 新链接：\(url)",
            // Bare share payload copied without URL prefix
            payload,
            "#\(payload)",
            "c=\(payload)",
            "d=\(payload)",
            "#D=\(payload)",
        ]

        for raw in wrappedInputs {
            let fromCodec = try CurveShareCodec.decodeAnyImportInput(raw)
            guard case .singleCurve(let curve) = fromCodec else {
                Issue.record("Expected singleCurve from CurveShareCodec for: \(raw)")
                continue
            }
            #expect(curve.name == sampleFlow.name)
            #expect(curve.stages == sampleFlow.stages)
            #expect(curve.temperatureC == sampleFlow.temperatureC)

            let fromRouter = try CurveImportRouter.decodeLocal(raw)
            guard case .share(.singleCurve(let routedCurve)) = fromRouter else {
                Issue.record("Expected routed singleCurve from CurveImportRouter for: \(raw)")
                continue
            }
            #expect(routedCurve.name == sampleFlow.name)
            #expect(routedCurve.stages == sampleFlow.stages)
        }
    }

    @Test("decodes Markdown code fences and prose-wrapped openhoyi JSON for curves and sequences")
    func decodesMarkdownFencedAndProseWrappedJson() throws {
        let sampleFlow = makeSampleFlowCurve()
        let flowJson = try sampleFlow.encode()
        let sampleSeq = makeSampleSequence()
        let seqJson = try sampleSeq.encode()

        let singleInputs = [
            "这是整理好的配方：\n```json\n\(flowJson)\n```\n可直接粘贴导入。",
            "```\n\(flowJson)\n```",
            "```JSON\n\u{200B}\(flowJson)\u{FEFF}\n```",
            "配方数据如下：\(flowJson) 以上",
        ]
        for raw in singleInputs {
            let decoded = try CurveShareCodec.decodeAnyImportInput(raw)
            guard case .singleCurve(let curve) = decoded else {
                Issue.record("Expected singleCurve for JSON input: \(raw)")
                continue
            }
            #expect(curve == sampleFlow)

            let routed = try CurveImportRouter.decodeLocal(raw)
            guard case .share(.singleCurve(let routedCurve)) = routed else {
                Issue.record("Expected routed singleCurve for JSON input: \(raw)")
                continue
            }
            #expect(routedCurve == sampleFlow)
        }

        let sequenceInputs = [
            "多段手冲方案：\n```json\n\(seqJson)\n```",
            "直接粘给 App：\(seqJson) 完",
        ]
        for raw in sequenceInputs {
            let decoded = try CurveShareCodec.decodeAnyImportInput(raw)
            guard case .sequence(let seq) = decoded else {
                Issue.record("Expected sequence for JSON input: \(raw)")
                continue
            }
            #expect(seq == sampleSeq)

            let routed = try CurveImportRouter.decodeLocal(raw)
            guard case .share(.sequence(let routedSeq)) = routed else {
                Issue.record("Expected routed sequence for JSON input: \(raw)")
                continue
            }
            #expect(routedSeq == sampleSeq)
        }
    }

    @Test("rejects insecure http:// OpenHOYI links, invalid JSON, and preserves unsupportedVersion")
    func rejectsHttpOpenHoyiAndPreservesUnsupportedVersion() throws {
        let payload = try CurveShareCodec.encodeSingle(makeSampleFlowCurve())

        // http:// OpenHOYI links must remain strictly rejected
        for insecure in [
            "http://boolean93.github.io/openhoyi/curve/#\(payload)",
            "http://boolean93.github.io/openhoyi/curve/?d=\(payload)",
            "分享：http://boolean93.github.io/openhoyi/curve/#\(payload)！",
            "https://evil.example/openhoyi/curve/#\(payload)",
        ] {
            #expect(CurveShareCodec.extractPayloadFromLink(insecure) == nil)
            #expect(throws: CurveShareError.self) {
                _ = try CurveImportRouter.decodeLocal(insecure)
            }
        }

        // Blank, invisible-only, and invalid JSON inputs fail cleanly
        for bad in ["", "   \n\t ", "\u{200B}\u{FEFF}", "随便一段文字", "{bad", "```json\n{\"schema\":99}\n```"] {
            #expect(throws: CurveShareError.self) {
                _ = try CurveShareCodec.decodeAnyImportInput(bad)
            }
            #expect(throws: CurveShareError.self) {
                _ = try CurveImportRouter.decodeLocal(bad)
            }
        }

        // Valid-CRC future version must still throw unsupportedVersion after Chinese wrapper or bare `#`
        let futurePayload = makeFutureVersionPayload(version: 99)
        for futureInput in [
            "新版本曲线：https://boolean93.github.io/openhoyi/curve/?d=\(futurePayload)！",
            "旧错链https://boolean93.github.io/openhoyi/curve/#bad 新链https://boolean93.github.io/openhoyi/curve/#\(futurePayload)",
            "#\(futurePayload)",
        ] {
            #expect(throws: CurveShareError.unsupportedVersion(found: 99, maxSupported: CurveShareCodec.maxSupportedVersion)) {
                _ = try CurveShareCodec.decodeAnyImportInput(futureInput)
            }
            #expect(throws: CurveShareError.unsupportedVersion(found: 99, maxSupported: CurveShareCodec.maxSupportedVersion)) {
                _ = try CurveImportRouter.decodeLocal(futureInput)
            }
        }
    }

    @Test("XBloomLinkParser preserves literal +, handles #/?ID=, localized /recipes?/<id>, 128 KiB cap, and rejects non-official hosts")
    func parsesHardenedXBloomLinks() throws {
        // Literal '+' inside Base64 RSA ID must never become space
        #expect(
            XBloomLinkParser.parse("https://share-h5.xbloom.com/?id=abc+def/123==")
                == .shareId(id: "abc+def/123==", region: .global)
        )

        // Hash-router style xBloom link, uppercase ID=, Chinese wrapper, trailing punctuation
        #expect(
            XBloomLinkParser.parse("配方：https://share-h5.xbloomcoffee.cn/#/?ID=hash%2BToken%3D%3D！")
                == .shareId(id: "hash+Token==", region: .china)
        )
        #expect(
            XBloomLinkParser.parse("https://share-h5.xbloom.com/#/?ID=abc+def==")
                == .shareId(id: "abc+def==", region: .global)
        )

        // Markdown wrapper with zero-width char and single-quoted URL
        #expect(
            XBloomLinkParser.parse("[手冲配方](\u{200B}https://share-h5.xbloom.com/?id=mdToken%3D%3D)")
                == .shareId(id: "mdToken==", region: .global)
        )
        #expect(
            XBloomLinkParser.parse("'https://share-h5.xbloom.com/?id=quotedToken=='")
                == .shareId(id: "quotedToken==", region: .global)
        )

        // Localized collective hosts and plural /recipes/ path
        #expect(
            XBloomLinkParser.parse("https://www.collective.xbloom.com/zh/recipe/780826?from=share")
                == .collectiveRecipeId(780826)
        )
        #expect(
            XBloomLinkParser.parse("https://collective.xbloom.com/en-us/recipes/780826/")
                == .collectiveRecipeId(780826)
        )
        #expect(
            XBloomLinkParser.parse("https://collective.xbloomcoffee.cn/zh-cn/recipes/99001")
                == .collectiveRecipeId(99001)
        )

        // Large chat message (> 4 KiB, <= 128 KiB) parses; > 128 KiB rejects
        let longPrefix = String(repeating: "a", count: 8_192) + " "
        let longValid = longPrefix + "https://share-h5.xbloom.com/#/?ID=long+Token=="
        #expect(XBloomLinkParser.parse(longValid) == .shareId(id: "long+Token==", region: .global))
        let routedLong = try CurveImportRouter.decodeLocal(longValid)
        #expect(routedLong == .xBloom(.shareId(id: "long+Token==", region: .global)))

        let oversized = String(repeating: "a", count: CurveSequenceDocument.maxJsonBytes) + "https://share-h5.xbloom.com/?id=abc"
        #expect(XBloomLinkParser.parse(oversized) == nil)

        // Non-official hosts still rejected
        for rejected in [
            "https://evil.com/#/?ID=abc+def==",
            "https://www.collective.xbloom.com.evil.com/zh/recipe/780826",
            "https://evil.com/?next=https://share-h5.xbloom.com/#/?ID=abc",
        ] {
            #expect(XBloomLinkParser.parse(rejected) == nil)
        }
    }
}
