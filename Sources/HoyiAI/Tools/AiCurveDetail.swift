import Foundation
import HoyiData
import HoyiProtocol

/// Read-only helper backing the `custom_curve_document` tool for both mutable `draft-*`
/// custom curves and read-only `factory-v3-*` factory curves (returning `copyTemplate` +
/// `sourceFingerprint` without an `"id"` field).
public enum AiCurveDetail {
    public static func read(
        id: String,
        dataSource: any AiReadOnlyDataSource
    ) async -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == id, !trimmed.isEmpty else {
            return DomainReadOnlyQuery.invalidArgumentsJSON()
        }

        if DomainProposalTextPolicy.isValidDraftCurveId(trimmed) {
            let document = await dataSource.customCurveDocument(id: trimmed)
            return DomainReadOnlyQuery.customCurveDocument(id: trimmed, document: document)
        }

        if DomainProposalTextPolicy.isValidFactoryCurveId(trimmed) {
            let factory = await dataSource.factoryCurve(id: trimmed)
            return DomainReadOnlyQuery.factoryCurveDocument(id: trimmed, factoryCurve: factory)
        }

        return DomainReadOnlyQuery.invalidArgumentsJSON()
    }

    public static func copyTemplateJSON(for factoryCurve: FactoryCurve) -> String {
        DomainReadOnlyQuery.factoryCurveDocument(id: factoryCurve.id, factoryCurve: factoryCurve)
    }
}
