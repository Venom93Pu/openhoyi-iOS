import Foundation
import HoyiBluetooth
import HoyiData
import HoyiDiagnostics
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Single `@MainActor` root shell store coordinating runtime mode switching (`.live` / `.mock`),
/// isolated `StorageSandbox` instances, preferences, navigation lock, preheat shell projection,
/// bilingual strings, and screen idle-timer management.
@MainActor
@Observable
final class AppShellStore {
    private(set) var runtimeMode: AppRuntimeMode
    private(set) var sandbox: StorageSandbox
    private(set) var preferencesStore: PreferencesStore
    private(set) var shotHistoryStore: ShotHistoryStore?
    private(set) var credentialVault: any CredentialVault
    private(set) var factoryCurveCatalog: BundledFactoryCurveCatalog?
    private(set) var traceStore: TraceStore?
    private(set) var crashReportStore: CrashReportStore?
    private(set) var bluetoothCoordinator: CentralManagerCoordinator?
    private(set) var mockRuntime: MockDeviceRuntime?
    private(set) var mockSnapshot: MockSnapshot?

    var selectedDestination: TaskDestination = .brew
    private(set) var appearance: AppAppearance = AppAppearance()
    private(set) var fontSize: AppFontSize = .medium
    private(set) var language: AppLanguage = .chinese
    private(set) var navigationVisibility: NavigationVisibility = NavigationVisibility()

    // Live / mock hardware telemetry projections driving shell status & locks
    private(set) var shotState: ExtractionState = .idle
    private(set) var manualShotActive: Bool = false
    private(set) var scalePreflight: Bool = false
    private(set) var brewPreparationState: BrewPreparation.State = .idle
    private(set) var preheatTargetC: Int?
    private(set) var preheatCurveName: String?
    private(set) var correctedTempHundredthsC: Int?
    private(set) var coffeeState: DeviceState = .disconnected
    private(set) var scaleState: DeviceState = .disconnected
    private(set) var sleepRaw: Int?

    var statusBannerMessage: String?
    private(set) var isSwitchingMode: Bool = false
    private(set) var isBootstrapped: Bool = false
    private(set) var strings: HoyiStrings

    private var mockPollingTask: Task<Void, Never>?
    private var appInForeground: Bool = true
    private let baseDirectoryOverride: URL?
    private var cachedTraceStores: [AppRuntimeMode: TraceStore] = [:]
    private var cachedCrashStores: [AppRuntimeMode: CrashReportStore] = [:]

    var theme: HoyiTheme {
        HoyiTheme(appearance: appearance)
    }

    var isNavigationLocked: Bool {
        ExtractionNavigationLock.isLocked(
            shotState: shotState,
            manualShotActive: manualShotActive,
            scalePreflight: scalePreflight
        )
    }

    var preheatSnapshot: PreheatShellSnapshot {
        PreheatShellPolicy.resolve(
            running: isBootstrapped,
            coffeeState: coffeeState,
            preparationState: brewPreparationState,
            effectiveTargetC: preheatTargetC,
            correctedHundredthsC: correctedTempHundredthsC,
            curveName: preheatCurveName,
            canCancel: coffeeState == .ready && !isNavigationLocked && sleepRaw != 1,
            shotActive: isNavigationLocked,
            sleepRaw: sleepRaw
        )
    }

    var shouldDisableIdleTimer: Bool {
        let machineAwake = coffeeState == .ready && sleepRaw != 1
        let deviceConnected = coffeeState == .ready || scaleState == .ready
        return IdleTimerPolicy.shouldDisableIdleTimer(
            isAwake: machineAwake,
            isConnected: deviceConnected,
            isBrewing: isNavigationLocked,
            isPreheating: preheatSnapshot.isWarming
        )
    }

    var visiblePrimaryDestinations: [TaskDestination] {
        TaskNavigationModel.visiblePrimary(in: navigationVisibility)
    }

    var visibleToolDestinations: [TaskDestination] {
        TaskNavigationModel.visibleTools(in: navigationVisibility)
    }

    var visibleAllDestinations: [TaskDestination] {
        TaskNavigationModel.visibleAll(in: navigationVisibility)
    }

    init(
        initialMode: AppRuntimeMode? = nil,
        baseDirectory: URL? = nil
    ) {
        let resolvedMode: AppRuntimeMode
        if let initialMode {
            resolvedMode = initialMode
        } else {
            #if HOYI_MOCK_DEFAULT
            resolvedMode = .mock
            #else
            resolvedMode = .live
            #endif
        }
        self.runtimeMode = resolvedMode
        self.baseDirectoryOverride = baseDirectory

        let initialSandbox = Self.makeSandbox(mode: resolvedMode, baseDirectory: baseDirectory)
        self.sandbox = initialSandbox
        self.preferencesStore = PreferencesStore(sandbox: initialSandbox)
        self.credentialVault = initialSandbox.makeCredentialVault()
        self.strings = HoyiStrings.make(language: .chinese)
    }

    func bootstrap() async {
        guard !isBootstrapped else { return }
        factoryCurveCatalog = try? BundledFactoryCurveCatalog.loadBundled()
        await activateSandbox(for: runtimeMode)
        isBootstrapped = true
        syncIdleTimer()
    }

    // MARK: - Runtime Mode Switch (`.live` <-> `.mock`)

    func switchRuntimeMode(to targetMode: AppRuntimeMode) async {
        guard targetMode != runtimeMode, !isSwitchingMode else { return }
        guard !isNavigationLocked else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }

        isSwitchingMode = true
        defer {
            isSwitchingMode = false
            syncIdleTimer()
        }

        if targetMode == .mock {
            var faultMessage: String?
            // Forcibly stop scans and disconnect live BLE coffee & scale transports before switching.
            if let coordinator = bluetoothCoordinator {
                do {
                    try await coordinator.setRuntimeMode(.mock)
                } catch let error as BluetoothCoordinatorError {
                    if case .transportCloseFailed(let detail) = error {
                        // Coordinator already transitioned to `.mock` before throwing close failure;
                        // align shell to `.mock` while keeping the fault banner visible.
                        faultMessage = "BLE transport close failed while switching to Mock: \(detail)"
                    } else {
                        let actualMode = await coordinator.runtimeMode
                        statusBannerMessage = error.localizedDescription
                        if actualMode == .mock {
                            runtimeMode = .mock
                            await activateSandbox(for: .mock)
                        }
                        return
                    }
                } catch {
                    let actualMode = await coordinator.runtimeMode
                    statusBannerMessage = error.localizedDescription
                    if actualMode == .mock {
                        runtimeMode = .mock
                        await activateSandbox(for: .mock)
                    }
                    return
                }
            }
            runtimeMode = .mock
            statusBannerMessage = nil
            await activateSandbox(for: .mock)
            if let faultMessage {
                statusBannerMessage = faultMessage
            }
        } else {
            stopMockPolling()
            mockRuntime = nil
            mockSnapshot = nil
            runtimeMode = .live
            var faultMessage: String?
            if let coordinator = bluetoothCoordinator {
                do {
                    try await coordinator.setRuntimeMode(.live)
                } catch {
                    faultMessage = error.localizedDescription
                }
            }
            statusBannerMessage = nil
            await activateSandbox(for: .live)
            if let faultMessage {
                statusBannerMessage = faultMessage
            }
        }
    }

    // MARK: - Navigation

    func selectDestination(_ destination: TaskDestination) {
        guard !isNavigationLocked else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }
        selectedDestination = TaskNavigationModel.fallbackDestination(
            from: destination,
            visibility: navigationVisibility
        )
    }

    func setDestinationVisible(_ visible: Bool, for destination: TaskDestination) async -> Bool {
        let result = TaskNavigationModel.setVisible(visible, for: destination, in: navigationVisibility)
        guard result.accepted else { return false }
        let previous = navigationVisibility
        navigationVisibility = result.visibility
        selectedDestination = TaskNavigationModel.fallbackDestination(
            from: selectedDestination,
            visibility: navigationVisibility
        )
        do {
            try await preferencesStore.writeNavigationVisibility(result.visibility)
            return true
        } catch {
            navigationVisibility = previous
            statusBannerMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Preferences

    func updateAppearance(_ next: AppAppearance) async {
        let previous = appearance
        appearance = next
        do {
            try await preferencesStore.writeAppearance(next)
        } catch {
            appearance = previous
            statusBannerMessage = strings("theme_palette_save_failed")
        }
    }

    func updateFontSize(_ next: AppFontSize) async {
        let previous = fontSize
        fontSize = next
        do {
            try await preferencesStore.writeFontSize(next)
        } catch {
            fontSize = previous
            statusBannerMessage = strings("font_size_save_failed")
        }
    }

    func updateLanguage(_ next: AppLanguage) async {
        let previousLanguage = language
        let previousStrings = strings
        language = next
        strings = HoyiStrings.make(language: next)
        do {
            try await preferencesStore.writeLanguage(next)
        } catch {
            language = previousLanguage
            strings = previousStrings
            statusBannerMessage = strings("language_save_failed")
        }
    }

    // MARK: - Preheat / Sleep Shell Actions

    func handleStatusCardAction() async {
        let snapshot = preheatSnapshot
        if snapshot.isWarming {
            await cancelPreheat()
            return
        }
        await performSleepAction(for: snapshot)
    }

    /// Mock-only helper allowing M1 shell smoke checks of the `0pt` preheat card before Task 10 lands.
    func startMockPreheatPreview(targetC: Int = 96, curveName: String = "Studio Preview") async {
        guard runtimeMode == .mock, let mock = mockRuntime else { return }
        let snapshot = await mock.sample(now: Self.nowMs())
        guard ownsMockRuntime(mock) else { return }
        // MockDeviceRuntime defaults to flags = 0x31 (non-Studio); opt in explicitly for preview.
        if let settings = snapshot.settings, (settings.flags & 0x04) == 0 {
            let modeErr = await mock.changeSetting(.runMode(studio: true))
            guard ownsMockRuntime(mock) else { return }
            if let modeErr {
                statusBannerMessage = modeErr.rawValue
                return
            }
        }
        let err = await mock.beginPreheat(targetC: targetC, now: Self.nowMs())
        guard ownsMockRuntime(mock) else { return }
        if let err {
            statusBannerMessage = err.rawValue
            return
        }
        preheatTargetC = targetC
        preheatCurveName = curveName
        brewPreparationState = .waitingTemp
        await refreshMockSnapshot()
        guard ownsMockRuntime(mock) else { return }
        syncIdleTimer()
    }

    func cancelPreheat() async {
        if runtimeMode == .mock, let mock = mockRuntime {
            let err = await mock.cancelPreheat(now: Self.nowMs())
            guard ownsMockRuntime(mock) else { return }
            if let err {
                statusBannerMessage = err.rawValue
                return
            }
            brewPreparationState = .idle
            preheatTargetC = nil
            preheatCurveName = nil
            statusBannerMessage = strings("auto_preheat_cancel_written")
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return }
            syncIdleTimer()
            return
        }
        // Task 10 wires live `DeviceSession` `brewWait(0)` command dispatch here.
        statusBannerMessage = strings("service_shot_cancel_queued")
    }

    private func performSleepAction(for snapshot: PreheatShellSnapshot) async {
        let plan = PreheatShellPolicy.sleepActionPlan(for: snapshot)
        if runtimeMode == .mock, let mock = mockRuntime {
            if plan == .chainCancelPreheatThenSleep {
                let cancelErr = await mock.cancelPreheat(now: Self.nowMs())
                guard ownsMockRuntime(mock) else { return }
                if let cancelErr {
                    statusBannerMessage = cancelErr.rawValue
                    return
                }
                brewPreparationState = .idle
                preheatTargetC = nil
                preheatCurveName = nil
            }
            let sleepErr = await mock.sleepNow()
            guard ownsMockRuntime(mock) else { return }
            if let sleepErr {
                statusBannerMessage = sleepErr.rawValue
                return
            }
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return }
            syncIdleTimer()
            return
        }
        // Task 10 wires live `brewWait(0) -> sleepNow()` serialization onto `DeviceSession`.
        statusBannerMessage = strings("home_sleep_writing_suffix")
    }

    // MARK: - Scene Lifecycle & Idle Timer

    func handleForegroundStateChange(isActive: Bool) {
        appInForeground = isActive
        syncIdleTimer()
    }

    func syncIdleTimer() {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = appInForeground && shouldDisableIdleTimer
        #endif
    }

    // MARK: - Sandbox Activation

    private func activateSandbox(for mode: AppRuntimeMode) async {
        let nextSandbox = Self.makeSandbox(mode: mode, baseDirectory: baseDirectoryOverride)
        do {
            try nextSandbox.prepareDirectories()
        } catch {
            statusBannerMessage = error.localizedDescription
        }
        sandbox = nextSandbox
        preferencesStore = PreferencesStore(sandbox: nextSandbox)
        credentialVault = nextSandbox.makeCredentialVault()
        shotHistoryStore = try? ShotHistoryStore(sandbox: nextSandbox)

        // Reuse a single TraceStore / CrashReportStore per mode directory so concurrent actors never collide.
        traceStore = cachedOrMakeTraceStore(for: mode, sandbox: nextSandbox)
        crashReportStore = cachedOrMakeCrashStore(for: mode, sandbox: nextSandbox)

        await reloadPreferences()
        guard runtimeMode == mode else { return }

        if mode == .mock {
            let mock = MockDeviceRuntime(
                clock: { Self.nowMs() },
                noticeMessage: "MOCK"
            )
            mockRuntime = mock
            await refreshMockSnapshot()
            guard ownsMockRuntime(mock) else { return }
            startMockPolling()
        } else {
            stopMockPolling()
            mockRuntime = nil
            mockSnapshot = nil
            coffeeState = .disconnected
            scaleState = .disconnected
            shotState = .idle
            brewPreparationState = .idle
            preheatTargetC = nil
            preheatCurveName = nil
            correctedTempHundredthsC = nil
            sleepRaw = nil
            if bluetoothCoordinator == nil {
                bluetoothCoordinator = CentralManagerCoordinator(
                    backend: CoreBluetoothCentralBackend(),
                    traceStore: traceStore
                )
            }
        }
        syncIdleTimer()
    }

    private func reloadPreferences() async {
        if let loadedAppearance = try? await preferencesStore.readAppearance() {
            appearance = loadedAppearance
        }
        if let loadedFontSize = try? await preferencesStore.readFontSize() {
            fontSize = loadedFontSize
        }
        if let loadedLanguage = try? await preferencesStore.readLanguage() {
            language = loadedLanguage
            strings = HoyiStrings.make(language: loadedLanguage)
        }
        if let loadedVisibility = try? await preferencesStore.readNavigationVisibility() {
            navigationVisibility = loadedVisibility
            selectedDestination = TaskNavigationModel.fallbackDestination(
                from: selectedDestination,
                visibility: loadedVisibility
            )
        }
    }

    private func startMockPolling() {
        stopMockPolling()
        mockPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { break }
                await self.refreshMockSnapshot()
            }
        }
    }

    private func stopMockPolling() {
        mockPollingTask?.cancel()
        mockPollingTask = nil
    }

    private func ownsMockRuntime(_ mock: MockDeviceRuntime) -> Bool {
        !Task.isCancelled && runtimeMode == .mock && mockRuntime === mock
    }

    private func cachedOrMakeTraceStore(for mode: AppRuntimeMode, sandbox: StorageSandbox) -> TraceStore {
        if let existing = cachedTraceStores[mode] {
            return existing
        }
        let store = TraceStore(
            directory: sandbox.tracesDirectory,
            appInfo: Self.makeTraceAppInfo(mode: mode)
        )
        cachedTraceStores[mode] = store
        return store
    }

    private func cachedOrMakeCrashStore(for mode: AppRuntimeMode, sandbox: StorageSandbox) -> CrashReportStore {
        if let existing = cachedCrashStores[mode] {
            return existing
        }
        let store = CrashReportStore(directory: sandbox.crashesDirectory)
        cachedCrashStores[mode] = store
        return store
    }

    private func refreshMockSnapshot() async {
        guard let mock = mockRuntime else { return }
        let snapshot = await mock.sample(now: Self.nowMs())
        let isPreheatActive = await mock.preheatActive
        let isSleeping = await mock.isSleeping
        let currentShotState = await mock.shotState
        guard ownsMockRuntime(mock) else { return }

        mockSnapshot = snapshot
        coffeeState = snapshot.coffeeState
        scaleState = snapshot.scaleState
        shotState = currentShotState
        sleepRaw = isSleeping ? 1 : 0

        let compensationTenths = snapshot.settings?.brewCompensationTenthsC ?? 0
        if let frame = snapshot.coffee {
            let rawHundredths: Int
            switch frame {
            case .idle(let idle):
                rawHundredths = idle.brewTemperatureHundredthsC
            case .extraction(let ext):
                rawHundredths = ext.brewTemperatureHundredthsC
            default:
                rawHundredths = correctedTempHundredthsC ?? 0
            }
            correctedTempHundredthsC = BrewPreparation.correctedTemperature(
                rawHundredthsC: rawHundredths,
                compensationTenthsC: compensationTenths
            )
        }

        if isPreheatActive, let targetC = preheatTargetC {
            if let corrected = correctedTempHundredthsC,
               BrewPreparation.isAtTarget(correctedHundredthsC: corrected, targetC: targetC) {
                brewPreparationState = .ready
            } else {
                brewPreparationState = .waitingTemp
            }
        } else if !isPreheatActive && brewPreparationState != .idle {
            brewPreparationState = .idle
            preheatTargetC = nil
            preheatCurveName = nil
        }
        syncIdleTimer()
    }

    private static func makeSandbox(mode: AppRuntimeMode, baseDirectory: URL?) -> StorageSandbox {
        if let baseDirectory {
            return StorageSandbox(mode: mode, baseDirectory: baseDirectory)
        }
        if let appSupport = try? StorageSandbox.applicationSupport(mode: mode) {
            return appSupport
        }
        let fallbackBase = FileManager.default.temporaryDirectory
            .appendingPathComponent(StorageSandbox.appNamespace, isDirectory: true)
        return StorageSandbox(mode: mode, baseDirectory: fallbackBase)
    }

    private static func makeTraceAppInfo(mode: AppRuntimeMode) -> TraceAppInfo {
        let info = Bundle.main.infoDictionary
        let versionName = (info?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        let buildString = (info?["CFBundleVersion"] as? String) ?? "1"
        let versionCode = Int64(buildString) ?? 1
        return TraceAppInfo(
            versionName: versionName,
            versionCode: max(0, versionCode),
            buildType: mode.rawValue
        )
    }

    private nonisolated static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }
}
