import Foundation
import HoyiAI
import HoyiData

/// Builds deterministic, contract-compliant `coffee-hub/v1/` device identifiers
/// (`openhoyi-<shortId>`, matching `^[a-z0-9][a-z0-9._-]{0,63}$`).
enum CoffeeHubSyncDeviceId {
    static func normalized(from cloudDriveDeviceId: String) -> String {
        let lower = cloudDriveDeviceId.lowercased()
        let stripped = lower.hasPrefix("dev-")
            ? String(lower.dropFirst(4))
            : (lower.hasPrefix("openhoyi-") ? String(lower.dropFirst("openhoyi-".count)) : lower)
        let allowed = stripped.filter { ch in
            (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "." || ch == "_" || ch == "-"
        }
        let suffix = allowed.isEmpty ? "device" : String(allowed.prefix(54))
        let candidate = "openhoyi-\(suffix)"
        return CoffeeHubSyncSpec.isValidDeviceId(candidate) ? candidate : "openhoyi-device"
    }
}

/// Runtime factory creating a `DarwinSharedAiKeychainBackend` ONLY when the current build
/// provides a real, non-placeholder `OpenHoyiSharedKeychainGroup` (never in `.mock` sandbox
/// or free self-signed builds).
enum SharedAiKeychainRuntimeFactory {
    static func makeBackendIfAvailable(
        mode: AppRuntimeMode,
        bundle: Bundle = .main
    ) -> (any SharedAiKeychainBackend)? {
        guard mode == .live else { return nil }
        let availability = SharedAiKeychainAvailability.evaluate(bundle: bundle)
        guard availability.isAvailable, let configuredGroup = availability.configuredGroup else {
            return nil
        }
        let resolvedGroup = SharedAiKeychainAvailability.resolveAccessGroup(
            configuredGroup: configuredGroup,
            appIdentifierPrefix: DarwinSharedAiKeychainBackend.discoverAppIdentifierPrefix()
        )
        return DarwinSharedAiKeychainBackend(accessGroup: resolvedGroup)
    }
}
