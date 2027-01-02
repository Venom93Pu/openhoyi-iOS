import HoyiData
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@main
struct HoyiAppMain: App {
    @State private var store = AppShellStore()
    @State private var audioPlayer = BrewFeedbackAudioPlayer()
    @State private var backupCoordinatorLive = BackupFolderCoordinator(mode: .live)
    @State private var backupCoordinatorMock = BackupFolderCoordinator(mode: .mock)
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if canImport(UIKit)
        if ProcessInfo.processInfo.arguments.contains("-UITEST_DISABLE_ANIMATIONS") {
            UIView.setAnimationsEnabled(false)
            UIScrollView.appearance().showsVerticalScrollIndicator = false
            UIScrollView.appearance().showsHorizontalScrollIndicator = false
            UIScrollView.appearance().decelerationRate = .fast
        }
        #endif
    }

    private var activeBackupCoordinator: BackupFolderCoordinator {
        store.runtimeMode == .mock ? backupCoordinatorMock : backupCoordinatorLive
    }

    var body: some Scene {
        WindowGroup {
            AdaptiveRootShell(
                store: store,
                audioPlayer: audioPlayer,
                backupCoordinator: activeBackupCoordinator
            )
            .environment(\.hoyiTheme, store.theme)
            .environment(\.hoyiStrings, store.strings)
            .environment(\.hoyiLanguage, store.language)
            .environment(\.locale, Locale(identifier: store.language.rawValue))
            .hoyiFontRoot(size: store.fontSize)
            .preferredColorScheme(store.appearance.dark ? .dark : .light)
            .scrollIndicators(HoyiMotion.isDisabledForUITests ? .hidden : .automatic)
            .task {
                bindAudioHookIfNeeded()
                await store.bootstrap()
                bindAudioHookIfNeeded()
                await runBackupLifecycleCheck()
            }
            .onChange(of: scenePhase) { _, newPhase in
                store.handleForegroundStateChange(isActive: newPhase == .active)
                store.handleLanScenePhaseChange(
                    isActive: newPhase == .active,
                    isBackground: newPhase == .background
                )
                store.handleAiScenePhaseChange(
                    isActive: newPhase == .active,
                    isBackground: newPhase == .background
                )
                if newPhase == .active {
                    Task { await runBackupLifecycleCheck() }
                } else if newPhase == .background {
                    audioPlayer.stop()
                }
            }
            .onChange(of: store.runtimeMode) { _, _ in
                audioPlayer.stop()
                Task { await runBackupLifecycleCheck() }
            }
            .onOpenURL { url in
                store.handleIncomingURL(url)
            }
        }
    }

    private func bindAudioHookIfNeeded() {
        let player = audioPlayer
        let shellStore = store
        shellStore.onBrewFeedbackReady = { [weak player] level in
            player?.play(level: level)
        }
        shellStore.onStopBrewFeedbackAudio = { [weak player] in
            player?.stop()
        }
        player.onBeforePreviewStart = { [weak shellStore] in
            shellStore?.brewAcousticSynthPlayer.stop()
        }
    }

    private func runBackupLifecycleCheck() async {
        guard store.isBootstrapped,
              store.appBackupEngine != nil,
              !store.isBackupOperationInFlight else {
            return
        }
        let coordinator = activeBackupCoordinator
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let accessible = await coordinator.refreshAccessStatus(nowMs: nowMs)
        guard accessible,
              store.isBootstrapped,
              store.runtimeMode == coordinator.mode,
              !store.isBackupOperationInFlight,
              !store.isDeviceBusyForBackup,
              let engine = store.appBackupEngine else {
            return
        }
        if coordinator.scheduleState.isDue(nowMs: nowMs, hasFolderAccess: coordinator.hasAuthorizedFolder) {
            _ = await store.withLanExportWriteBarrier {
                await coordinator.runAutoBackupIfDue(
                    engine: engine,
                    appInfo: store.makeTraceAppInfoInternal(),
                    isDeviceOperationActive: store.isDeviceBusyForBackup,
                    nowMs: nowMs
                )
            }
        } else {
            _ = await coordinator.runAutoBackupIfDue(
                engine: engine,
                appInfo: store.makeTraceAppInfoInternal(),
                isDeviceOperationActive: store.isDeviceBusyForBackup,
                nowMs: nowMs
            )
        }
    }
}
