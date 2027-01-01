import AVFoundation
import Foundation
import HoyiPresentation
import Observation
import os

/// Local 2-clip `[intro, voice]` audio encouragement player backed by the 14 bundled clips.
/// All `AVAudioSession` (via `HoyiAudioSessionCoordinator`) and `AVAudioPlayer` work runs strictly
/// on a serial background `queue` inside `AudioPlaybackWorker` so CoreAudio/Bluetooth routing latency
/// can never block `@MainActor` UI or the emergency stop control.
@MainActor
@Observable
final class BrewFeedbackAudioPlayer {
    fileprivate struct SharedState: Sendable {
        var requestToken: UInt64 = 0
        var desiredSessionActive: Bool = false
        var interrupted: Bool = false
    }

    private(set) var isPlaying: Bool = false
    private(set) var showZeroVolumeHint: Bool = false

    @ObservationIgnored var onBeforePreviewStart: (() -> Void)? = nil

    @ObservationIgnored private let sharedState = OSAllocatedUnfairLock(initialState: SharedState())
    @ObservationIgnored private let worker: AudioPlaybackWorker
    @ObservationIgnored nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var outputVolumeObservation: NSKeyValueObservation?

    init(bundle: Bundle = .main) {
        let lock = sharedState
        let weakBox = WeakPlayerHolder()
        self.worker = AudioPlaybackWorker(
            bundle: bundle,
            stateLock: lock,
            onFinished: { finishedToken in
                Task { @MainActor in
                    guard let owner = weakBox.player else { return }
                    let stillSame = owner.sharedState.withLock { $0.requestToken == finishedToken }
                    if stillSame {
                        owner.isPlaying = false
                    }
                }
            }
        )
        weakBox.player = self
        installInterruptionObserver()
        installOutputVolumeObserver()
    }

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        outputVolumeObservation?.invalidate()
        sharedState.withLock { state in
            state.requestToken &+= 1
            state.interrupted = true
            state.desiredSessionActive = false
        }
        worker.stopAsync()
    }

    func play(level: BrewFeedbackLevel, voiceIndex: Int? = nil) {
        if !HoyiAudioSessionCoordinator.shared.isHardwareOutputVolumeMuted() && showZeroVolumeHint {
            showZeroVolumeHint = false
        }
        let variant: Int
        if let voiceIndex {
            variant = ((voiceIndex % 4) + 4) % 4
        } else {
            variant = Int.random(in: 0...3)
        }
        let clips = BrewFeedbackClips.fileNames(level: level, variant: variant)
        let token = sharedState.withLock { state in
            state.requestToken &+= 1
            state.interrupted = false
            state.desiredSessionActive = true
            return state.requestToken
        }
        isPlaying = true
        worker.startAsync(token: token, clips: clips)
    }

    func previewBravo() {
        onBeforePreviewStart?()
        showZeroVolumeHint = HoyiAudioSessionCoordinator.shared.isHardwareOutputVolumeMuted()
        play(level: .bravo, voiceIndex: nil)
    }

    func togglePreviewBravo() {
        if isPlaying {
            stop()
        } else {
            previewBravo()
        }
    }

    func stop() {
        sharedState.withLock { state in
            state.requestToken &+= 1
            state.desiredSessionActive = false
        }
        isPlaying = false
        showZeroVolumeHint = false
        worker.stopAsync()
    }

    private func installInterruptionObserver() {
        #if os(iOS) || os(tvOS)
        let stateLock = sharedState
        let activeWorker = worker
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let rawType = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            guard let rawType, AVAudioSession.InterruptionType(rawValue: rawType) == .began else {
                return
            }
            // Synchronously invalidate the active token on the posting thread so any already-queued
            // audioPlayerDidFinishPlaying callback can never advance to clip 2.
            let invalidatedToken = stateLock.withLock { state in
                state.requestToken &+= 1
                state.interrupted = true
                state.desiredSessionActive = false
                return state.requestToken
            }
            activeWorker.stopAsync()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.sharedState.withLock({ $0.requestToken }) == invalidatedToken {
                    self.isPlaying = false
                }
            }
        }
        #endif
    }

    private func installOutputVolumeObserver() {
        #if os(iOS) || os(tvOS)
        outputVolumeObservation = AVAudioSession.sharedInstance().observe(
            \.outputVolume,
            options: [.new]
        ) { [weak self] _, change in
            guard let newVolume = change.newValue,
                  !HoyiAudioSessionPolicy.isHardwareVolumeEffectivelyMuted(newVolume) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.showZeroVolumeHint else { return }
                self.showZeroVolumeHint = false
            }
        }
        #endif
    }
}

private final class WeakPlayerHolder: @unchecked Sendable {
    weak var player: BrewFeedbackAudioPlayer?
}

/// Serial-queue confined worker owning all `AVAudioPlayer` calls and `HoyiAudioSessionCoordinator` leases.
nonisolated private final class AudioPlaybackWorker: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private static let sessionOwnerId = "brew-feedback"

    private let bundle: Bundle
    private let stateLock: OSAllocatedUnfairLock<BrewFeedbackAudioPlayer.SharedState>
    private let onFinished: (@Sendable (UInt64) -> Void)?
    private let queue = DispatchQueue(label: "com.openhoyi.brew-feedback.audio-worker", qos: .userInitiated)

    // Strictly confined to `queue`:
    private var activeToken: UInt64 = 0
    private var activeClips: [String] = []
    private var clipIndex: Int = -1
    private var activePlayer: AVAudioPlayer?
    private var activePlayerID: ObjectIdentifier?
    private var holdsSessionLease: Bool = false

    init(
        bundle: Bundle,
        stateLock: OSAllocatedUnfairLock<BrewFeedbackAudioPlayer.SharedState>,
        onFinished: (@Sendable (UInt64) -> Void)?
    ) {
        self.bundle = bundle
        self.stateLock = stateLock
        self.onFinished = onFinished
        super.init()
    }

    func startAsync(token: UInt64, clips: [String]) {
        queue.async { [weak self] in
            self?.handleStart(token: token, clips: clips)
        }
    }

    /// Strongly captures `self` (finite one-shot block not stored on `self`, zero retain cycle)
    /// so `releaseSessionIfNeeded()` always executes even after `BrewFeedbackAudioPlayer.deinit`.
    func stopAsync() {
        queue.async {
            self.handleStopAndReleaseIfNeeded()
        }
    }

    private func isTokenCurrent(_ token: UInt64) -> Bool {
        guard activeToken == token else { return false }
        return stateLock.withLock { state in
            state.requestToken == token && !state.interrupted && state.desiredSessionActive
        }
    }

    private func handleStart(token: UInt64, clips: [String]) {
        clearPlayer()
        guard stateLock.withLock({ $0.requestToken == token && !$0.interrupted && $0.desiredSessionActive }) else {
            releaseSessionIfNeeded()
            return
        }
        activeToken = token
        activeClips = clips
        clipIndex = -1
        acquireSessionIfNeeded()
        guard isTokenCurrent(token) else {
            handleStopAndReleaseIfNeeded()
            return
        }
        startClip(token: token, index: 0)
    }

    private func handleStopAndReleaseIfNeeded() {
        activeToken = 0
        activeClips = []
        clipIndex = -1
        clearPlayer()
        releaseSessionIfNeeded()
    }

    private func startClip(token: UInt64, index: Int) {
        guard isTokenCurrent(token) else {
            handleStopAndReleaseIfNeeded()
            return
        }
        guard index < activeClips.count else {
            finishQueue(token: token)
            return
        }
        clipIndex = index

        guard let url = resolveClipURL(fileName: activeClips[index]) else {
            advanceAfterFailure(token: token, failedIndex: index)
            return
        }

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            guard player.prepareToPlay(), player.play() else {
                player.delegate = nil
                player.stop()
                advanceAfterFailure(token: token, failedIndex: index)
                return
            }
            guard isTokenCurrent(token) else {
                player.delegate = nil
                player.stop()
                handleStopAndReleaseIfNeeded()
                return
            }
            activePlayer = player
            activePlayerID = ObjectIdentifier(player)
        } catch {
            advanceAfterFailure(token: token, failedIndex: index)
        }
    }

    /// Falls back once from clip 0 (intro) to clip 1 (voice); terminates cleanly if clip 1 fails.
    private func advanceAfterFailure(token: UInt64, failedIndex: Int) {
        guard isTokenCurrent(token), clipIndex == failedIndex else { return }
        clearPlayer()
        if failedIndex == 0 && activeClips.count > 1 {
            startClip(token: token, index: 1)
        } else {
            finishQueue(token: token)
        }
    }

    private func finishQueue(token: UInt64) {
        guard activeToken == token else { return }
        stateLock.withLock { state in
            if state.requestToken == token {
                state.desiredSessionActive = false
            }
        }
        handleStopAndReleaseIfNeeded()
        onFinished?(token)
    }

    private func clearPlayer() {
        activePlayerID = nil
        if let player = activePlayer {
            player.delegate = nil
            player.stop()
            activePlayer = nil
        }
    }

    private func resolveClipURL(fileName: String) -> URL? {
        let nsName = fileName as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        let extArg = ext.isEmpty ? nil : ext
        if let nested = bundle.url(
            forResource: stem,
            withExtension: extArg,
            subdirectory: BrewFeedbackClips.resourceDirectory
        ) {
            return nested
        }
        return bundle.url(forResource: stem, withExtension: extArg)
    }

    private func acquireSessionIfNeeded() {
        let desired = stateLock.withLock { $0.desiredSessionActive }
        guard desired, !holdsSessionLease else { return }
        let acquired = HoyiAudioSessionCoordinator.shared.acquire(
            ownerId: Self.sessionOwnerId,
            role: .encouragementDuck
        )
        guard acquired else {
            holdsSessionLease = false
            return
        }
        holdsSessionLease = true
        let stillDesired = stateLock.withLock { $0.desiredSessionActive }
        if !stillDesired {
            HoyiAudioSessionCoordinator.shared.release(ownerId: Self.sessionOwnerId)
            holdsSessionLease = false
        }
    }

    private func releaseSessionIfNeeded() {
        let shouldRelease = stateLock.withLock { !$0.desiredSessionActive }
        guard shouldRelease, holdsSessionLease else { return }
        HoyiAudioSessionCoordinator.shared.release(ownerId: Self.sessionOwnerId)
        holdsSessionLease = false
    }

    // MARK: - AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        let token = stateLock.withLock { $0.interrupted ? UInt64(0) : $0.requestToken }
        guard token != 0 else { return }
        queue.async { [weak self] in
            guard let self,
                  self.activePlayerID == playerID,
                  self.isTokenCurrent(token) else {
                return
            }
            let finishedIndex = self.clipIndex
            self.clearPlayer()
            if flag {
                self.startClip(token: token, index: finishedIndex + 1)
            } else {
                self.advanceAfterFailure(token: token, failedIndex: finishedIndex)
            }
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        _ = error
        let playerID = ObjectIdentifier(player)
        let token = stateLock.withLock { $0.interrupted ? UInt64(0) : $0.requestToken }
        guard token != 0 else { return }
        queue.async { [weak self] in
            guard let self,
                  self.activePlayerID == playerID,
                  self.isTokenCurrent(token) else {
                return
            }
            self.advanceAfterFailure(token: token, failedIndex: self.clipIndex)
        }
    }
}
