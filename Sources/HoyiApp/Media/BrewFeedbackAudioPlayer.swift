import AVFoundation
import Foundation
import HoyiPresentation

/// Local 2-clip `[intro, voice]` audio encouragement player backed by the 14 bundled clips.
/// Uses `.ambient` + `.duckOthers`, enforces monotonic request tokens & clip index guards,
/// halts immediately on audio interruptions (never advancing to clip 2), and falls back once
/// from a failed intro clip to the voice clip.
@MainActor
final class BrewFeedbackAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var isPlaying: Bool = false

    private let bundle: Bundle
    private var requestToken: UInt64 = 0
    private var clipIndex: Int = -1
    private var activeClips: [String] = []
    private var activePlayer: AVAudioPlayer?
    private var activePlayerID: ObjectIdentifier?
    private var sessionActive: Bool = false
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
    }

    func play(level: BrewFeedbackLevel, voiceIndex: Int? = nil) {
        let variant: Int
        if let voiceIndex {
            variant = ((voiceIndex % 4) + 4) % 4
        } else {
            variant = Int.random(in: 0...3)
        }
        let clips = BrewFeedbackClips.fileNames(level: level, variant: variant)
        stop()
        requestToken &+= 1
        let token = requestToken
        activeClips = clips
        isPlaying = true
        activateAmbientSession()
        startClip(token: token, index: 0)
    }

    func previewBravo() {
        play(level: .bravo, voiceIndex: nil)
    }

    func stop() {
        requestToken &+= 1
        clipIndex = -1
        activeClips = []
        activePlayerID = nil
        if let player = activePlayer {
            player.delegate = nil
            player.stop()
            activePlayer = nil
        }
        isPlaying = false
        deactivateSessionIfNeeded()
    }

    // MARK: - Internal Queue

    private func startClip(token: UInt64, index: Int) {
        guard requestToken == token else { return }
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
            activePlayer = player
            activePlayerID = ObjectIdentifier(player)
        } catch {
            advanceAfterFailure(token: token, failedIndex: index)
        }
    }

    /// Falls back once from clip 0 (intro) to clip 1 (voice); terminates cleanly if clip 1 fails.
    private func advanceAfterFailure(token: UInt64, failedIndex: Int) {
        guard requestToken == token, clipIndex == failedIndex else { return }
        clearCurrentPlayer()
        if failedIndex == 0 && activeClips.count > 1 {
            startClip(token: token, index: 1)
        } else {
            finishQueue(token: token)
        }
    }

    private func finishQueue(token: UInt64) {
        guard requestToken == token else { return }
        clipIndex = -1
        activeClips = []
        clearCurrentPlayer()
        isPlaying = false
        deactivateSessionIfNeeded()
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

    private func activateAmbientSession() {
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, options: [.duckOthers])
            try session.setActive(true, options: [])
            sessionActive = true
        } catch {
            sessionActive = false
        }
        #endif
    }

    private func deactivateSessionIfNeeded() {
        #if os(iOS) || os(tvOS)
        guard sessionActive else { return }
        sessionActive = false
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    private func installInterruptionObserver() {
        #if os(iOS) || os(tvOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let rawType = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            guard let rawType else { return }
            Task { @MainActor [weak self] in
                self?.handleInterruption(rawType: rawType)
            }
        }
        #endif
    }

    private func handleInterruption(rawType: UInt) {
        #if os(iOS) || os(tvOS)
        guard let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        if type == .began {
            // Stop immediately and bump token so clip 2 is never started after interruption.
            stop()
        }
        #endif
    }

    // MARK: - AVAudioPlayerDelegate

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, self.activePlayerID == playerID else { return }
            let token = self.requestToken
            let finishedIndex = self.clipIndex
            self.clearCurrentPlayer()
            if flag {
                self.startClip(token: token, index: finishedIndex + 1)
            } else {
                self.advanceAfterFailure(token: token, failedIndex: finishedIndex)
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let playerID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, self.activePlayerID == playerID else { return }
            self.advanceAfterFailure(token: self.requestToken, failedIndex: self.clipIndex)
        }
    }
}
