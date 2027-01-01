import AVFoundation
import Foundation
import HoyiData
import HoyiPresentation
import Observation
import os

/// Active preview kind driven by Settings → Bar & Sound preview controls.
enum BrewAcousticPreviewKind: String, Equatable, Hashable, Sendable {
    case preheatReady
    case acousticRadar
}

/// Discrete pure-memory synthesized sound cues used by Barista Presence & Acoustic Radar.
enum BrewAcousticSound: String, CaseIterable, Equatable, Hashable, Sendable {
    case preheatReadyChime
    case firstDrop
    case stageSwitch
    case channelingWarning
    case finalCountdown3g
    case finalCountdown2g
    case finalCountdown1g
    case shotComplete
    case cupWake

    init(cue: BrewAcousticCue) {
        switch cue {
        case .firstDrop: self = .firstDrop
        case .stageSwitch: self = .stageSwitch
        case .channelingWarning: self = .channelingWarning
        case .finalCountdown3g: self = .finalCountdown3g
        case .finalCountdown2g: self = .finalCountdown2g
        case .finalCountdown1g: self = .finalCountdown1g
        case .shotComplete: self = .shotComplete
        }
    }
}

/// Pure-Swift 44.1 kHz 16-bit mono PCM WAV synthesizer.
///
/// Synthesizes click-free short cues with a 35 ms DAC wake-up silent lead-in,
/// >= 15 ms cosine fade-in / fade-out envelopes, and clean non-clipping headroom (clamped <= 0.90)
/// purely in memory (< 220 KB total across all 9 cues, zero external audio asset files).
nonisolated enum BrewAcousticWaveBank: Sendable {
    static let sampleRate: Int = 44_100
    static let bitsPerSample: Int = 16
    static let channels: Int = 1
    static let minFadeMs: Double = 15.0
    static let dacLeadInMs: Double = HoyiAudioSessionPolicy.dacLeadInMilliseconds
    static let maxSampleMagnitude: Double = 0.90
    static let maxTotalBytesBudget: Int = 220 * 1_024

    private struct ToneSegment: Sendable {
        let startMs: Double
        let durationMs: Double
        let frequencyHz: Double
        let harmonic2Gain: Double
        let amplitude: Double
        let fadeInMs: Double
        let fadeOutMs: Double
        let decayRate: Double
    }

    static func synthesizeAll() -> [BrewAcousticSound: Data] {
        var bank: [BrewAcousticSound: Data] = [:]
        bank.reserveCapacity(BrewAcousticSound.allCases.count)
        for sound in BrewAcousticSound.allCases {
            bank[sound] = synthesize(sound)
        }
        return bank
    }

    static func synthesize(_ sound: BrewAcousticSound) -> Data {
        switch sound {
        case .preheatReadyChime:
            // Warm two-note wind chime (A5 -> E6, 420 ms tone + 35 ms DAC lead-in)
            return renderWav(
                totalDurationMs: 420.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 210.0,
                        frequencyHz: 880.0,
                        harmonic2Gain: 0.14,
                        amplitude: 0.62,
                        fadeInMs: 16.0,
                        fadeOutMs: 40.0,
                        decayRate: 3.8
                    ),
                    ToneSegment(
                        startMs: 175.0,
                        durationMs: 245.0,
                        frequencyHz: 1_318.51,
                        harmonic2Gain: 0.10,
                        amplitude: 0.60,
                        fadeInMs: 16.0,
                        fadeOutMs: 55.0,
                        decayRate: 3.6
                    ),
                ]
            )

        case .firstDrop:
            // Clear crystalline drop ping (C6 1046.5 Hz, 180 ms)
            return renderWav(
                totalDurationMs: 180.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 180.0,
                        frequencyHz: 1_046.50,
                        harmonic2Gain: 0.12,
                        amplitude: 0.62,
                        fadeInMs: 15.0,
                        fadeOutMs: 28.0,
                        decayRate: 7.5
                    ),
                ]
            )

        case .stageSwitch:
            // Soft ascending fifth two-tone (C5 523.25 Hz -> G5 783.99 Hz, 240 ms)
            return renderWav(
                totalDurationMs: 240.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 120.0,
                        frequencyHz: 523.25,
                        harmonic2Gain: 0.08,
                        amplitude: 0.60,
                        fadeInMs: 15.0,
                        fadeOutMs: 18.0,
                        decayRate: 3.0
                    ),
                    ToneSegment(
                        startMs: 110.0,
                        durationMs: 130.0,
                        frequencyHz: 783.99,
                        harmonic2Gain: 0.08,
                        amplitude: 0.62,
                        fadeInMs: 15.0,
                        fadeOutMs: 26.0,
                        decayRate: 4.0
                    ),
                ]
            )

        case .channelingWarning:
            // Gentle low double pulse (D#4 311.13 Hz -> D4 293.66 Hz, 220 ms)
            return renderWav(
                totalDurationMs: 220.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 100.0,
                        frequencyHz: 311.13,
                        harmonic2Gain: 0.05,
                        amplitude: 0.66,
                        fadeInMs: 15.0,
                        fadeOutMs: 18.0,
                        decayRate: 1.5
                    ),
                    ToneSegment(
                        startMs: 120.0,
                        durationMs: 100.0,
                        frequencyHz: 293.66,
                        harmonic2Gain: 0.05,
                        amplitude: 0.66,
                        fadeInMs: 15.0,
                        fadeOutMs: 20.0,
                        decayRate: 1.5
                    ),
                ]
            )

        case .finalCountdown3g:
            // Ascending soft tap 1/3 (740 Hz, 100 ms)
            return renderWav(
                totalDurationMs: 100.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 100.0,
                        frequencyHz: 740.0,
                        harmonic2Gain: 0.06,
                        amplitude: 0.56,
                        fadeInMs: 15.0,
                        fadeOutMs: 20.0,
                        decayRate: 6.0
                    ),
                ]
            )

        case .finalCountdown2g:
            // Ascending soft tap 2/3 (830 Hz, 100 ms)
            return renderWav(
                totalDurationMs: 100.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 100.0,
                        frequencyHz: 830.0,
                        harmonic2Gain: 0.06,
                        amplitude: 0.60,
                        fadeInMs: 15.0,
                        fadeOutMs: 20.0,
                        decayRate: 6.0
                    ),
                ]
            )

        case .finalCountdown1g:
            // Ascending soft tap 3/3 (988 Hz, 120 ms)
            return renderWav(
                totalDurationMs: 120.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 120.0,
                        frequencyHz: 988.0,
                        harmonic2Gain: 0.08,
                        amplitude: 0.64,
                        fadeInMs: 15.0,
                        fadeOutMs: 24.0,
                        decayRate: 6.5
                    ),
                ]
            )

        case .shotComplete:
            // Gentle closing fourth resolve (G5 783.99 Hz -> C6 1046.5 Hz, 220 ms)
            return renderWav(
                totalDurationMs: 220.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 110.0,
                        frequencyHz: 783.99,
                        harmonic2Gain: 0.08,
                        amplitude: 0.60,
                        fadeInMs: 15.0,
                        fadeOutMs: 18.0,
                        decayRate: 4.0
                    ),
                    ToneSegment(
                        startMs: 100.0,
                        durationMs: 120.0,
                        frequencyHz: 1_046.50,
                        harmonic2Gain: 0.10,
                        amplitude: 0.64,
                        fadeInMs: 15.0,
                        fadeOutMs: 26.0,
                        decayRate: 4.5
                    ),
                ]
            )

        case .cupWake:
            // Crisp soft standby wake tone (880 Hz + warm fifth overtone, 110 ms)
            return renderWav(
                totalDurationMs: 110.0,
                segments: [
                    ToneSegment(
                        startMs: 0.0,
                        durationMs: 110.0,
                        frequencyHz: 880.0,
                        harmonic2Gain: 0.12,
                        amplitude: 0.58,
                        fadeInMs: 15.0,
                        fadeOutMs: 22.0,
                        decayRate: 6.5
                    ),
                ]
            )
        }
    }

    private static func renderWav(totalDurationMs: Double, segments: [ToneSegment]) -> Data {
        let sr = Double(sampleRate)
        let leadInSamples = max(0, Int((dacLeadInMs / 1_000.0 * sr).rounded()))
        let toneSamples = max(1, Int((totalDurationMs / 1_000.0 * sr).rounded()))
        let totalSamples = leadInSamples + toneSamples
        var mix = [Double](repeating: 0.0, count: totalSamples)
        let twoPi = 2.0 * Double.pi

        for seg in segments {
            let startSample = leadInSamples + max(0, Int((seg.startMs / 1_000.0 * sr).rounded()))
            let lengthSamples = max(1, Int((seg.durationMs / 1_000.0 * sr).rounded()))
            let endSample = min(totalSamples, startSample + lengthSamples)
            let effectiveFadeIn = max(minFadeMs, seg.fadeInMs) / 1_000.0 * sr
            let effectiveFadeOut = max(minFadeMs, seg.fadeOutMs) / 1_000.0 * sr
            let maxFade = Double(lengthSamples) * 0.5
            let fadeInSamples = min(effectiveFadeIn, maxFade)
            let fadeOutSamples = min(effectiveFadeOut, maxFade)

            for index in startSample..<endSample {
                let localIndex = index - startSample
                let t = Double(localIndex) / sr
                let envIn: Double
                if fadeInSamples > 0 && Double(localIndex) < fadeInSamples {
                    envIn = 0.5 - 0.5 * cos(Double.pi * Double(localIndex) / fadeInSamples)
                } else {
                    envIn = 1.0
                }
                let remaining = lengthSamples - 1 - localIndex
                let envOut: Double
                if fadeOutSamples > 0 && Double(remaining) < fadeOutSamples {
                    envOut = 0.5 - 0.5 * cos(Double.pi * Double(remaining) / fadeOutSamples)
                } else {
                    envOut = 1.0
                }
                let decay = seg.decayRate > 0 ? exp(-seg.decayRate * t) : 1.0
                let fundamental = sin(twoPi * seg.frequencyHz * t)
                let overtone = seg.harmonic2Gain > 0 ? seg.harmonic2Gain * sin(twoPi * seg.frequencyHz * 2.0 * t) : 0.0
                mix[index] += seg.amplitude * envIn * envOut * decay * (fundamental + overtone)
            }
        }

        let dataByteCount = totalSamples * channels * (bitsPerSample / 8)
        var wav = Data()
        wav.reserveCapacity(44 + dataByteCount)

        // RIFF header
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendUInt32LE(&wav, UInt32(36 + dataByteCount))
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"

        // fmt subchunk
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendUInt32LE(&wav, 16) // PCM chunk size
        appendUInt16LE(&wav, 1) // AudioFormat = 1 (PCM)
        appendUInt16LE(&wav, UInt16(channels))
        appendUInt32LE(&wav, UInt32(sampleRate))
        let byteRate = sampleRate * channels * (bitsPerSample / 8)
        appendUInt32LE(&wav, UInt32(byteRate))
        let blockAlign = channels * (bitsPerSample / 8)
        appendUInt16LE(&wav, UInt16(blockAlign))
        appendUInt16LE(&wav, UInt16(bitsPerSample))

        // data subchunk
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendUInt32LE(&wav, UInt32(dataByteCount))

        let maxInt16 = Double(Int16.max)
        for sample in mix {
            let clamped = min(max(sample, -maxSampleMagnitude), maxSampleMagnitude)
            let quantized = Int16((clamped * maxInt16).rounded())
            appendUInt16LE(&wav, UInt16(bitPattern: quantized))
        }

        return wav
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

/// Off-main-thread PCM acoustic synth and optional spoken preheat cue player.
///
/// Mirrors `BrewFeedbackAudioPlayer`'s strict thread-isolation pattern:
/// - All `AVAudioSession` (via shared `HoyiAudioSessionCoordinator` using `.playback` + `.mixWithOthers`),
///   `AVAudioPlayer`, and `AVSpeechSynthesizer` work executes exclusively on a dedicated serial background `DispatchQueue`.
/// - `@MainActor` UI and the emergency stop control can NEVER be stalled by CoreAudio/Bluetooth routing.
@MainActor
@Observable
final class BrewAcousticSynthPlayer {
    fileprivate struct SharedState: Sendable {
        var requestToken: UInt64 = 0
        var enqueuedSeq: UInt64 = 0
        var desiredSessionActive: Bool = false
        var interrupted: Bool = false
    }

    fileprivate struct SpokenCue: Sendable {
        let text: String
        let language: AppLanguage
    }

    private(set) var isPlaying: Bool = false
    private(set) var activePreviewKind: BrewAcousticPreviewKind? = nil
    private(set) var showZeroVolumeHint: Bool = false

    @ObservationIgnored var onBeforePreviewStart: (() -> Void)? = nil

    @ObservationIgnored private let sharedState = OSAllocatedUnfairLock(initialState: SharedState())
    @ObservationIgnored private let worker: AcousticSynthWorker
    @ObservationIgnored nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var outputVolumeObservation: NSKeyValueObservation?

    init() {
        let lock = sharedState
        let weakBox = WeakAcousticPlayerHolder()
        self.worker = AcousticSynthWorker(
            stateLock: lock,
            onFinished: { finishedToken in
                Task { @MainActor in
                    guard let owner = weakBox.player else { return }
                    let finished = owner.sharedState.withLock {
                        $0.requestToken == finishedToken && !$0.desiredSessionActive
                    }
                    if finished {
                        owner.isPlaying = false
                        owner.activePreviewKind = nil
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

    func play(_ sound: BrewAcousticSound) {
        activePreviewKind = nil
        clearZeroVolumeHintIfAudible()
        enqueue(sounds: [sound], spokenAfter: nil, preempt: false, interCueGapSeconds: 0)
    }

    func play(cues: [BrewAcousticCue]) {
        guard !cues.isEmpty else { return }
        activePreviewKind = nil
        clearZeroVolumeHintIfAudible()
        enqueue(
            sounds: cues.map(BrewAcousticSound.init(cue:)),
            spokenAfter: nil,
            preempt: false,
            interCueGapSeconds: 0
        )
    }

    /// Plays the gentle preheat ready chime, optionally followed by a soft spoken cue
    /// (e.g. `"冲煮锅炉 93 度已就绪"` / `"Brew boiler ready at 93 degrees"`) when `.chimeVoice` is enabled.
    func playPreheatReady(temperatureText: String, language: AppLanguage, includeVoice: Bool) {
        activePreviewKind = nil
        clearZeroVolumeHintIfAudible()
        enqueuePreheatReady(temperatureText: temperatureText, language: language, includeVoice: includeVoice)
    }

    func previewPreheatReady(temperatureText: String, language: AppLanguage, includeVoice: Bool) {
        onBeforePreviewStart?()
        showZeroVolumeHint = HoyiAudioSessionCoordinator.shared.isHardwareOutputVolumeMuted()
        activePreviewKind = .preheatReady
        enqueuePreheatReady(temperatureText: temperatureText, language: language, includeVoice: includeVoice)
    }

    func togglePreviewPreheatReady(temperatureText: String, language: AppLanguage, includeVoice: Bool) {
        if isPlaying && activePreviewKind == .preheatReady {
            stop()
        } else {
            previewPreheatReady(
                temperatureText: temperatureText,
                language: language,
                includeVoice: includeVoice
            )
        }
    }

    /// Previews `[.firstDrop, .stageSwitch, .shotComplete]` sequentially with a clean subtle gap.
    func previewAcousticRadar() {
        onBeforePreviewStart?()
        showZeroVolumeHint = HoyiAudioSessionCoordinator.shared.isHardwareOutputVolumeMuted()
        activePreviewKind = .acousticRadar
        enqueue(
            sounds: [.firstDrop, .stageSwitch, .shotComplete],
            spokenAfter: nil,
            preempt: true,
            interCueGapSeconds: 0.14
        )
    }

    func togglePreviewAcousticRadar() {
        if isPlaying && activePreviewKind == .acousticRadar {
            stop()
        } else {
            previewAcousticRadar()
        }
    }

    func stop() {
        sharedState.withLock { state in
            state.requestToken &+= 1
            state.desiredSessionActive = false
        }
        isPlaying = false
        activePreviewKind = nil
        showZeroVolumeHint = false
        worker.stopAsync()
    }

    static func spokenPreheatReadyText(temperatureText: String, language: AppLanguage) -> String {
        let cleaned = temperatureText.trimmingCharacters(in: .whitespacesAndNewlines)
        let degreeText = cleaned.isEmpty ? "93" : cleaned
        return HoyiV011Strings.format("preheat_voice_ready", language: language, degreeText)
    }

    private func enqueuePreheatReady(temperatureText: String, language: AppLanguage, includeVoice: Bool) {
        let spoken: SpokenCue?
        if includeVoice {
            let text = Self.spokenPreheatReadyText(temperatureText: temperatureText, language: language)
            spoken = SpokenCue(text: text, language: language)
        } else {
            spoken = nil
        }
        enqueue(sounds: [.preheatReadyChime], spokenAfter: spoken, preempt: true, interCueGapSeconds: 0)
    }

    private func clearZeroVolumeHintIfAudible() {
        if showZeroVolumeHint && !HoyiAudioSessionCoordinator.shared.isHardwareOutputVolumeMuted() {
            showZeroVolumeHint = false
        }
    }

    private func enqueue(
        sounds: [BrewAcousticSound],
        spokenAfter: SpokenCue?,
        preempt: Bool,
        interCueGapSeconds: TimeInterval
    ) {
        guard !sounds.isEmpty || spokenAfter != nil else { return }
        let (token, seq) = sharedState.withLock { state -> (UInt64, UInt64) in
            if preempt || !state.desiredSessionActive || state.interrupted {
                state.requestToken &+= 1
                state.interrupted = false
                state.desiredSessionActive = true
            }
            state.enqueuedSeq &+= 1
            return (state.requestToken, state.enqueuedSeq)
        }
        isPlaying = true
        worker.enqueueAsync(
            token: token,
            seq: seq,
            sounds: sounds,
            spokenAfter: spokenAfter,
            preempt: preempt,
            interCueGapSeconds: interCueGapSeconds
        )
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
                    self.activePreviewKind = nil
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

private final class WeakAcousticPlayerHolder: @unchecked Sendable {
    weak var player: BrewAcousticSynthPlayer?
}

/// Serial-queue confined worker owning all synthesized WAV playback, `HoyiAudioSessionCoordinator` leases,
/// and `AVSpeechSynthesizer` calls off the main actor.
nonisolated private final class AcousticSynthWorker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private static let sessionOwnerId = "brew-acoustic-synth"
    private static let maxPendingQueueSize = 4
    private static let speechSafetyTimeoutSeconds: TimeInterval = 6.0

    private let stateLock: OSAllocatedUnfairLock<BrewAcousticSynthPlayer.SharedState>
    private let onFinished: (@Sendable (UInt64) -> Void)?
    private let queue = DispatchQueue(label: "com.openhoyi.brew-acoustic-synth.audio-worker", qos: .userInitiated)

    // Strictly confined to `queue`:
    private var waveBank: [BrewAcousticSound: Data]?
    private var activeToken: UInt64 = 0
    private var lastHandledSeq: UInt64 = 0
    private var pendingSounds: [BrewAcousticSound] = []
    private var pendingSpeech: BrewAcousticSynthPlayer.SpokenCue?
    private var interCueGapSeconds: TimeInterval = 0
    private var nextCueDelayWorkItem: DispatchWorkItem?
    private var activePlayer: AVAudioPlayer?
    private var activePlayerID: ObjectIdentifier?
    private var speechSynthesizer: AVSpeechSynthesizer?
    private var speechSpeakingToken: UInt64 = 0
    private var activeUtteranceID: ObjectIdentifier?
    private var speechTimeoutWorkItem: DispatchWorkItem?
    private var holdsSessionLease: Bool = false

    init(
        stateLock: OSAllocatedUnfairLock<BrewAcousticSynthPlayer.SharedState>,
        onFinished: (@Sendable (UInt64) -> Void)?
    ) {
        self.stateLock = stateLock
        self.onFinished = onFinished
        super.init()
    }

    func enqueueAsync(
        token: UInt64,
        seq: UInt64,
        sounds: [BrewAcousticSound],
        spokenAfter: BrewAcousticSynthPlayer.SpokenCue?,
        preempt: Bool,
        interCueGapSeconds: TimeInterval
    ) {
        queue.async { [weak self] in
            self?.handleEnqueue(
                token: token,
                seq: seq,
                sounds: sounds,
                spokenAfter: spokenAfter,
                preempt: preempt,
                interCueGapSeconds: interCueGapSeconds
            )
        }
    }

    /// Strongly captures `self` (finite one-shot block not stored on `self`, zero retain cycle)
    /// so session lease release always completes even after owner `deinit`.
    func stopAsync() {
        queue.async {
            self.handleStopAndReleaseIfNeeded()
        }
    }

    private func ensureWaveBank() -> [BrewAcousticSound: Data] {
        if let existing = waveBank {
            return existing
        }
        let generated = BrewAcousticWaveBank.synthesizeAll()
        waveBank = generated
        return generated
    }

    private func isTokenCurrent(_ token: UInt64) -> Bool {
        guard activeToken == token else { return false }
        return stateLock.withLock { state in
            state.requestToken == token && !state.interrupted && state.desiredSessionActive
        }
    }

    private func handleEnqueue(
        token: UInt64,
        seq: UInt64,
        sounds: [BrewAcousticSound],
        spokenAfter: BrewAcousticSynthPlayer.SpokenCue?,
        preempt: Bool,
        interCueGapSeconds: TimeInterval
    ) {
        lastHandledSeq = max(lastHandledSeq, seq)
        guard stateLock.withLock({ $0.requestToken == token && !$0.interrupted && $0.desiredSessionActive }) else {
            releaseSessionIfNeeded()
            return
        }

        if preempt || activeToken != token {
            clearActiveAudioOnly()
            activeToken = token
            pendingSounds = Array(sounds.prefix(Self.maxPendingQueueSize))
            pendingSpeech = spokenAfter
            self.interCueGapSeconds = max(0, interCueGapSeconds)
            acquireSessionIfNeeded()
            guard isTokenCurrent(token) else {
                handleStopAndReleaseIfNeeded()
                return
            }
            playNextIfIdle(token: token)
        } else {
            self.interCueGapSeconds = min(self.interCueGapSeconds, max(0, interCueGapSeconds))
            for sound in sounds {
                if pendingSounds.last == sound { continue }
                if pendingSounds.count >= Self.maxPendingQueueSize {
                    pendingSounds.removeFirst()
                }
                pendingSounds.append(sound)
            }
            if let spokenAfter {
                pendingSpeech = spokenAfter
            }
            playNextIfIdle(token: token)
        }
    }

    private func playNextIfIdle(token: UInt64) {
        guard isTokenCurrent(token) else {
            handleStopAndReleaseIfNeeded()
            return
        }
        guard activePlayer == nil && speechSpeakingToken == 0 && nextCueDelayWorkItem == nil else { return }

        if !pendingSounds.isEmpty {
            let nextSound = pendingSounds.removeFirst()
            startSound(token: token, sound: nextSound)
            return
        }

        if let speech = pendingSpeech {
            pendingSpeech = nil
            startSpeech(token: token, cue: speech)
            return
        }

        finishQueue(token: token)
    }

    private func scheduleNextCueOrPlayImmediately(token: UInt64) {
        guard isTokenCurrent(token) else {
            handleStopAndReleaseIfNeeded()
            return
        }
        if !pendingSounds.isEmpty && interCueGapSeconds > 0 {
            nextCueDelayWorkItem?.cancel()
            let gap = interCueGapSeconds
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.nextCueDelayWorkItem = nil
                self.playNextIfIdle(token: token)
            }
            nextCueDelayWorkItem = work
            queue.asyncAfter(deadline: .now() + gap, execute: work)
        } else {
            playNextIfIdle(token: token)
        }
    }

    private func startSound(token: UInt64, sound: BrewAcousticSound) {
        guard isTokenCurrent(token) else {
            handleStopAndReleaseIfNeeded()
            return
        }
        let bank = ensureWaveBank()
        guard let wavData = bank[sound] else {
            playNextIfIdle(token: token)
            return
        }

        do {
            let player = try AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue)
            player.delegate = self
            guard player.prepareToPlay(), player.play() else {
                player.delegate = nil
                player.stop()
                playNextIfIdle(token: token)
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
            playNextIfIdle(token: token)
        }
    }

    private func startSpeech(token: UInt64, cue: BrewAcousticSynthPlayer.SpokenCue) {
        guard isTokenCurrent(token) else {
            handleStopAndReleaseIfNeeded()
            return
        }
        let voiceCode = cue.language == .chinese ? "zh-CN" : "en-US"
        guard let voice = AVSpeechSynthesisVoice(language: voiceCode) else {
            playNextIfIdle(token: token)
            return
        }

        let synthesizer: AVSpeechSynthesizer
        if let existing = speechSynthesizer {
            synthesizer = existing
        } else {
            let created = AVSpeechSynthesizer()
            created.delegate = self
            speechSynthesizer = created
            synthesizer = created
        }

        let utterance = AVSpeechUtterance(string: cue.text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.94
        utterance.volume = 0.85
        utterance.preUtteranceDelay = 0.08

        speechSpeakingToken = token
        activeUtteranceID = ObjectIdentifier(utterance)
        scheduleSpeechSafetyTimeout(token: token)
        synthesizer.speak(utterance)
    }

    private func scheduleSpeechSafetyTimeout(token: UInt64) {
        speechTimeoutWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.speechSpeakingToken == token else { return }
            self.speechSpeakingToken = 0
            self.activeUtteranceID = nil
            self.speechSynthesizer?.stopSpeaking(at: .immediate)
            self.playNextIfIdle(token: token)
        }
        speechTimeoutWorkItem = work
        queue.asyncAfter(deadline: .now() + Self.speechSafetyTimeoutSeconds, execute: work)
    }

    private func finishQueue(token: UInt64) {
        guard activeToken == token else { return }
        let handledSeq = lastHandledSeq
        let decision = stateLock.withLock { state -> (shouldFinish: Bool, hasPendingSameToken: Bool) in
            guard state.requestToken == token else {
                return (false, false)
            }
            if state.enqueuedSeq > handledSeq {
                return (false, true)
            }
            state.desiredSessionActive = false
            return (true, false)
        }
        if decision.hasPendingSameToken {
            // Another enqueue for this same token is already queued on `queue`; keep the session warm.
            return
        }
        handleStopAndReleaseIfNeeded()
        if decision.shouldFinish {
            onFinished?(token)
        }
    }

    private func handleStopAndReleaseIfNeeded() {
        activeToken = 0
        pendingSounds.removeAll(keepingCapacity: false)
        pendingSpeech = nil
        interCueGapSeconds = 0
        clearActiveAudioOnly()
        releaseSessionIfNeeded()
    }

    private func clearActiveAudioOnly() {
        nextCueDelayWorkItem?.cancel()
        nextCueDelayWorkItem = nil
        activePlayerID = nil
        if let player = activePlayer {
            player.delegate = nil
            player.stop()
            activePlayer = nil
        }
        speechTimeoutWorkItem?.cancel()
        speechTimeoutWorkItem = nil
        if speechSpeakingToken != 0 {
            speechSpeakingToken = 0
            activeUtteranceID = nil
            speechSynthesizer?.stopSpeaking(at: .immediate)
        } else {
            activeUtteranceID = nil
        }
    }

    private func acquireSessionIfNeeded() {
        let desired = stateLock.withLock { $0.desiredSessionActive }
        guard desired, !holdsSessionLease else { return }
        let acquired = HoyiAudioSessionCoordinator.shared.acquire(
            ownerId: Self.sessionOwnerId,
            role: .acousticCueMix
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
        _ = flag
        let playerID = ObjectIdentifier(player)
        let token = stateLock.withLock { $0.interrupted ? UInt64(0) : $0.requestToken }
        guard token != 0 else { return }
        queue.async { [weak self] in
            guard let self,
                  self.activePlayerID == playerID,
                  self.isTokenCurrent(token) else {
                return
            }
            self.activePlayerID = nil
            self.activePlayer?.delegate = nil
            self.activePlayer = nil
            self.scheduleNextCueOrPlayImmediately(token: token)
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
            self.activePlayerID = nil
            self.activePlayer?.delegate = nil
            self.activePlayer = nil
            self.scheduleNextCueOrPlayImmediately(token: token)
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        _ = synthesizer
        let utteranceID = ObjectIdentifier(utterance)
        queue.async { [weak self] in
            guard let self,
                  self.activeUtteranceID == utteranceID else { return }
            let token = self.speechSpeakingToken
            guard token != 0 else { return }
            self.speechSpeakingToken = 0
            self.activeUtteranceID = nil
            self.speechTimeoutWorkItem?.cancel()
            self.speechTimeoutWorkItem = nil
            self.playNextIfIdle(token: token)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        _ = synthesizer
        let utteranceID = ObjectIdentifier(utterance)
        queue.async { [weak self] in
            guard let self,
                  self.activeUtteranceID == utteranceID else { return }
            let token = self.speechSpeakingToken
            guard token != 0 else { return }
            self.speechSpeakingToken = 0
            self.activeUtteranceID = nil
            self.speechTimeoutWorkItem?.cancel()
            self.speechTimeoutWorkItem = nil
            self.playNextIfIdle(token: token)
        }
    }
}
