import Foundation
import HoyiData
import HoyiPresentation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Zero-entitlement local notification bridge for background/lock-screen boiler preheat readiness.
///
/// Guarantees:
/// - Never requests notification authorization at app launch; permission is requested ONLY when
///   explicitly triggered by a user toggle via `requestAuthorizationIfNotDetermined()`.
/// - Strictly refuses to post when `runtimeMode != .live` (Mock sandbox) or while the app is
///   active in the foreground (`isAppForegroundActive == true` or `applicationState == .active`).
/// - Uses stable identifier `"openhoyi.preheat.ready"` so at most one notification exists and can
///   be cleared cleanly upon returning to foreground or starting a shot.
@MainActor
final class PreheatReadyNotificationBridge {
    static let notificationIdentifier = "openhoyi.preheat.ready"

    init() {}

    #if canImport(UserNotifications)
    /// Non-prompting query of the current `UNAuthorizationStatus`.
    func refreshAuthorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    /// Lazily requests `.alert` + `.sound` authorization ONLY when status is `.notDetermined`.
    /// Must be invoked exclusively from explicit user action (e.g. toggling alert mode), never on launch.
    func requestAuthorizationIfNotDetermined() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }

    /// Posts a single local preheat-ready notification when (and ONLY when) running in `.live` mode
    /// while the app is NOT active in the foreground and system authorization is already granted.
    func postPreheatReadyNotification(
        temperatureText: String,
        completedSoak: Bool,
        language: AppLanguage,
        runtimeMode: AppRuntimeMode = .live,
        isAppForegroundActive: Bool = false
    ) async {
        guard runtimeMode == .live else { return }
        guard !isAppForegroundActive else { return }
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState != .active else { return }
        #endif

        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        switch status {
        case .authorized, .provisional, .ephemeral:
            break
        default:
            return
        }

        // Re-verify foreground state after awaiting notificationSettings() to close race windows.
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState != .active else { return }
        #endif

        let content = UNMutableNotificationContent()
        content.title = HoyiV011Strings.string("preheat_notification_title", language: language)
        let bodyKey = completedSoak
            ? "preheat_notification_body_soaked"
            : "preheat_notification_body_boiler"
        content.body = HoyiV011Strings.format(bodyKey, language: language, temperatureText)
        content.sound = .default
        // Standard `.active` interruption level requires zero extra Apple Entitlements.
        content.interruptionLevel = .active

        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationIdentifier])

        let request = UNNotificationRequest(
            identifier: Self.notificationIdentifier,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    /// Clears any pending or delivered preheat-ready notification when returning to foreground or brewing.
    func clearDeliveredPreheatNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationIdentifier])
    }
    #else
    func requestAuthorizationIfNotDetermined() async -> Bool { false }

    func postPreheatReadyNotification(
        temperatureText: String,
        completedSoak: Bool,
        language: AppLanguage,
        runtimeMode: AppRuntimeMode = .live,
        isAppForegroundActive: Bool = false
    ) async {
        _ = (temperatureText, completedSoak, language, runtimeMode, isAppForegroundActive)
    }

    func clearDeliveredPreheatNotification() {}
    #endif
}
