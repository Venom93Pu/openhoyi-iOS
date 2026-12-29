import CryptoKit
import Foundation
import HoyiProtocol

public enum BundledFactoryCurveCatalogError: Error, Equatable, Sendable {
    case missingResource(String)
    case checksumMismatch(resource: String, expected: String, actual: String)
    case invalidUTF8(String)
    case unknownCurve(String)
    case wireProofRejected(curveId: String, slot: Int, scaleConnected: Bool)
}

/// Bundled loader and SHA-256 verifier for the 100 upstream factory curves and wire proofs.
/// Named `BundledFactoryCurveCatalog` to avoid ambiguity with `HoyiProtocol.FactoryCurveCatalog`.
public struct BundledFactoryCurveCatalog: Sendable {
    public static let curvesResourceName = "factory_curves_v3"
    public static let curvesFileSha256 = "3efdc607c801a8d693a5e3541faa803d83e0e23298a1590d218eeb19e6c4fcef"

    public static let wireResourceName = "factory_wire_v1"
    public static let wireFileSha256 = "a1c373d577367a1d232f32265259677530cc2fc20babdc28e53a13a28f871c46"

    public static let slotWireResourceName = "factory_slot_wire_v1"
    public static let slotWireFileSha256 = "31184ab880d31b131b9b6673d76492525f5781f97fabc0c91c96154955043eb9"

    public let curves: [FactoryCurve]
    public let curvesById: [String: FactoryCurve]
    public let wireProof: FactoryWireProof

    public static func loadBundled() throws -> BundledFactoryCurveCatalog {
        let curvesData = try loadResourceData(name: curvesResourceName, ext: "tsv")
        let wireData = try loadResourceData(name: wireResourceName, ext: "tsv")
        let slotWireData = try loadResourceData(name: slotWireResourceName, ext: "tsv")
        return try load(
            curvesData: curvesData,
            wireData: wireData,
            slotWireData: slotWireData,
            verifyChecksums: true
        )
    }

    public static func load(
        curvesData: Data,
        wireData: Data,
        slotWireData: Data,
        verifyChecksums: Bool = true
    ) throws -> BundledFactoryCurveCatalog {
        if verifyChecksums {
            try verifySha256(data: curvesData, expected: curvesFileSha256, resource: "\(curvesResourceName).tsv")
            try verifySha256(data: wireData, expected: wireFileSha256, resource: "\(wireResourceName).tsv")
            try verifySha256(data: slotWireData, expected: slotWireFileSha256, resource: "\(slotWireResourceName).tsv")
        }

        guard let curvesTSV = String(data: curvesData, encoding: .utf8) else {
            throw BundledFactoryCurveCatalogError.invalidUTF8("\(curvesResourceName).tsv")
        }
        guard let wireTSV = String(data: wireData, encoding: .utf8) else {
            throw BundledFactoryCurveCatalogError.invalidUTF8("\(wireResourceName).tsv")
        }
        guard let slotWireTSV = String(data: slotWireData, encoding: .utf8) else {
            throw BundledFactoryCurveCatalogError.invalidUTF8("\(slotWireResourceName).tsv")
        }

        let curves = try HoyiProtocol.FactoryCurveCatalog.load(tsv: curvesTSV)
        let proof = try FactoryWireProof.load(
            wireTsv: wireTSV,
            curves: curves,
            slotWireTsv: slotWireTSV
        )
        let byId = Dictionary(uniqueKeysWithValues: curves.map { ($0.id, $0) })
        return BundledFactoryCurveCatalog(curves: curves, curvesById: byId, wireProof: proof)
    }

    public func curve(id: String) -> FactoryCurve? {
        curvesById[id]
    }

    public func curves(in category: String) -> [FactoryCurve] {
        curves.filter { $0.category == category }
    }

    public func validatedProfile(
        for curveId: String,
        scaleConnected: Bool,
        slot: Int = 7
    ) throws -> CurveProfile {
        guard let curve = curvesById[curveId] else {
            throw BundledFactoryCurveCatalogError.unknownCurve(curveId)
        }
        let profile = try FactoryCurveAdapter.profile(curve, scaleConnected: scaleConnected, slot: slot)
        guard wireProof.validated(profile) else {
            throw BundledFactoryCurveCatalogError.wireProofRejected(
                curveId: curveId,
                slot: slot,
                scaleConnected: scaleConnected
            )
        }
        return profile
    }

    private static func loadResourceData(name: String, ext: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext)
            ?? Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Resources") else {
            throw BundledFactoryCurveCatalogError.missingResource("\(name).\(ext)")
        }
        return try Data(contentsOf: url)
    }

    private static func verifySha256(data: Data, expected: String, resource: String) throws {
        let digest = SHA256.hash(data: data)
        let actual = digest.map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw BundledFactoryCurveCatalogError.checksumMismatch(
                resource: resource,
                expected: expected,
                actual: actual
            )
        }
    }
}
