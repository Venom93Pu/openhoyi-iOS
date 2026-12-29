import AVFoundation
import Foundation
import HoyiPresentation
import os

/// Local 2-clip `[intro, voice]` audio encouragement player backed by the 14 bundled clips.
/// Uses `.ambient` + `.duckOthers`, reuses the active session across rapid replays, releases
/// ducking safely on `deinit`, enforces lock-synchronized monotonic request tokens against
/// interruption races, and falls back once from a failed intro clip to the voice clip.
@MainActor
final class BrewFeedbackAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private struct SharedState: Sendable {
        var requestToken: UInt64 = 0
        var sessionActive: Bool = false
        var interrupted: Bool = false
    }

    private(set) var isPlaying: Bool = false

    private let bundle: Bundle
    private let sharedState = OSAllocatedUnfairLock(initialState: SharedState())
    private var activeRequestToken: UInt64 = 0
    private var clipIndex: Int = -1
    private var activeClips: [String] = []
    private var activePlayer: AVAudioPlayer?
    private var activePlayerID: ObjectIdentifier?
    nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        super.init()
        installInterruptionObserver()
    }

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        let shouldDeactivate = sharedState.withLock { state in
            state.requestToken &+= 1
            state.interrupted = true
            let active = state.sessionActive
            state.sessionActive = false
            return active
        }
        if shouldDeactivate {
            #if os(iOS) || os(tvOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            #endif
        }
    }

    func play(level: BrewFeedbackLevel, voiceIndex: Int? = nil) {
        let variant: Int
        if let voiceIndex {
            variant = ((voiceIndex % 4) + 4) % 4
        } else {
            variant = Int.random(in: 0...3)
        }
        let clips = BrewFeedbackClips.fileNames(level: level, variant: variant)
        // Reuse the active ducking session across back-to-back plays to avoid volume pumping.
        resetPlayback(deactivateSession: false)
        let token = sharedState.withLock { state in
            state.requestToken &+= 1
            state.interrupted = false
            return state.requestToken
        }
        activeRequestToken = token
        activeClips = clips
        isPlaying = true
        ensureAmbientSessionActive()
        startClip(token: token, index: 0)
    }

    func previewBravo() {
        play(level: .bravo, voiceIndex: nil)
    }

    func stop() {
        resetPlayback(deactivateSession: true)
    }

    // MARK: - Internal Queue

    private func resetPlayback(deactivateSession: Bool) {
        let shouldDeactivate = sharedState.withLock { state in
            state.requestToken &+= 1
            guard deactivateSession && state.sessionActive else { return false }
            state.sessionActive = false
            return true
        }
        activeRequestToken = 0
        clipIndex = -1
        activeClips = []
        clearCurrentPlayer()
        isPlaying = false
        if shouldDeactivate {
            deactivateAudioSession()
        }
    }

    private func isTokenCurrent(_ token: UInt64) -> Bool {
        guard activeRequestToken == token else { return false }
        return sharedState.withLock { state in
            state.requestToken == token && !state.interrupted
        }
    }

    private func startClip(token: UInt64, index: Int) {
        guard isTokenCurrent(token) else { return }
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
                advanceAfterFailure(token: token, failedIndex: index)
                return
            }
            guard isTokenCurrent(token) else {
                player.delegate = nil
                player.stop()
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
        clearCurrentPlayer()
        if failedIndex == 0 && activeClips.count > 1 {
            startClip(token: token, index: 1)
        } else {
            finishQueue(token: token)
        }
    }

    private func finishQueue(token: UInt64) {
        guard isTokenCurrent(token) else { return }
        resetPlayback(deactivateSession: true)
    }

    private func clearCurrentPlayer() {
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

    // MARK: - AVAudioSession

    private func ensureAmbientSessionActive() {
        #if os(iOS) || os(tvOS)
        let alreadyActive = sharedState.withLock { $0.sessionActive }
        guard !alreadyActive else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, options: [.duckOthers])
            try session.setActive(true, options: [])
            sharedState.withLock { $0.sessionActive = true }
        } catch {
            sharedState.withLock { $0.sessionActive = false }
        }
        #endif
    }

    private func deactivateAudioSession() {
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    private func installInterruptionObserver() {
        #if os(iOS) || os(tvOS)
        let stateLock = sharedState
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
            // audioPlayerDidFinishPlaying Task can never advance to clip 2.
            stateLock.withLock { state in
                state.requestToken &+= 1
                state.interrupted = true
            }
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
        #endif
    }

    // MARK: - AVAudioPlayerDelegate

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        let capturedToken = sharedState.withLock { $0.interrupted ? UInt64(0) : $0.requestToken }
        guard capturedToken != 0 else { return }
        Task { @MainActor [weak self] in
            guard let self,
                  self.activePlayerID == playerID,
                  self.isTokenCurrent(capturedToken) else {
                return
            }
            let finishedIndex = self.clipIndex
            self.clearCurrentPlayer()
            if flag {
                self.startClip(token: capturedToken, index: finishedIndex + 1)
            } else {
                self.advanceAfterFailure(token: capturedToken, failedIndex: finishedIndex)
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let playerID = ObjectIdentifier(player)
        let capturedToken = sharedState.withLock { $0.interrupted ? UInt64(0) : $0.requestToken }
        guard capturedToken != 0 else { return }
        Task { @MainActor [weak self] in
            guard let self,
                  self.activePlayerID == playerID,
                  self.isTokenCurrent(capturedToken) else {
                return
            }
            self.advanceAfterFailure(token: capturedToken, failedIndex: self.clipIndex)
        }
    }
}
