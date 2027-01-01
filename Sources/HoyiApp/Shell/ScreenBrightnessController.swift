import Foundation
import HoyiPresentation
#if canImport(UIKit)
import UIKit
#endif

/// Multi-scene safe `@MainActor` screen brightness controller backed by `BarStandbyBrightnessState`.
///
/// Safety invariants:
/// - Captures original brightness strictly ONCE on first dim entry and never overwrites it on repeated dim calls.
/// - Never brightens a screen whose current brightness is already `<= target` (default `0.12`).
/// - Unconditionally restores `savedBrightness` and clears state on tap, cup wake, alarm dismiss,
///   `scenePhase != .active`, `onDisappear`, or UIApplication resign/background/terminate lifecycle events.
@MainActor
final class ScreenBrightnessController {
    private(set) var state = BarStandbyBrightnessState()

    #if canImport(UIKit)
    private weak var dimmedScreen: UIScreen?
    nonisolated(unsafe) private var lifecycleObservers: [NSObjectProtocol] = []
    #endif

    var isDimApplied: Bool {
        state.savedBrightness != nil
    }

    init() {
        installLifecycleSafetyObservers()
    }

    deinit {
        #if canImport(UIKit)
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }

    /// Lowers the active scene's screen brightness to `target` if and only if current brightness
    /// is greater than `target`, capturing original brightness once for guaranteed restoration.
    func enterDim(target: Double = BarStandbyDimPolicy.targetDimBrightness) {
        #if canImport(UIKit)
        guard let screen = resolveActiveScreen() else { return }
        let currentBrightness = Double(screen.brightness)
        if let nextBrightness = state.beginDim(currentBrightness: currentBrightness, targetBrightness: target) {
            dimmedScreen = screen
            screen.brightness = CGFloat(nextBrightness)
        }
        #else
        _ = target
        #endif
    }

    /// Unconditionally restores the previously captured brightness and clears saved state.
    /// Safe and idempotent across repeated calls from any exit or lifecycle transition.
    func restoreIfNeeded() {
        guard let originalBrightness = state.restore() else {
            #if canImport(UIKit)
            dimmedScreen = nil
            #endif
            return
        }
        #if canImport(UIKit)
        let targetScreen = dimmedScreen ?? resolveActiveScreen()
        targetScreen?.brightness = CGFloat(originalBrightness)
        dimmedScreen = nil
        #else
        _ = originalBrightness
        #endif
    }

    private func installLifecycleSafetyObservers() {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification,
        ]
        lifecycleObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.restoreIfNeeded()
                }
            }
        }
        #endif
    }

    #if canImport(UIKit)
    private func resolveActiveScreen() -> UIScreen? {
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { Self.scenePriority($0.activationState) > Self.scenePriority($1.activationState) }

        if let foregroundScene = windowScenes.first(where: {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }) {
            return foregroundScene.screen
        }
        if let anyScene = windowScenes.first {
            return anyScene.screen
        }
        return UIScreen.main
    }

    private static func scenePriority(_ state: UIScene.ActivationState) -> Int {
        switch state {
        case .foregroundActive: return 3
        case .foregroundInactive: return 2
        case .background: return 1
        default: return 0
        }
    }
    #endif
}
