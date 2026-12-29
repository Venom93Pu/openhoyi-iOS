import HoyiData
import SwiftUI

@main
struct HoyiAppMain: App {
    @State private var store = AppShellStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            AdaptiveRootShell(store: store)
                .environment(\.hoyiTheme, store.theme)
                .environment(\.hoyiStrings, store.strings)
                .environment(\.hoyiLanguage, store.language)
                .environment(\.locale, Locale(identifier: store.language.rawValue))
                .hoyiFontRoot(size: store.fontSize)
                .preferredColorScheme(store.appearance.dark ? .dark : .light)
                .task {
                    await store.bootstrap()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    store.handleForegroundStateChange(isActive: newPhase == .active)
                }
                .onOpenURL { _ in
                    // Deep-link routing hook wired in subsequent milestones.
                }
        }
    }
}
