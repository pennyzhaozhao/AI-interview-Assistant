import Foundation
@preconcurrency import AVFoundation
import Accelerate
import Speech
import Observation

enum AudioSource: String, CaseIterable, Identifiable {
    case microphone
    case system

    var id: String { rawValue }
}

@MainActor
@Observable
final class SpeechEngine {
    var statusText = ""
    var isListening = false
    var languageCode = "en-US"
    var audioSource: AudioSource = .microphone
    var audioLevel: Double = 0
    var isVoiceDetected = false
    #if os(iOS)
    var silenceDurationSeconds: Double = 1.5
    #else
    var silenceDurationSeconds: Double = 1.2
    #endif
    var onRecognizedText: ((String) -> Void)?
    var onRecognizedUtterance: ((RecognizedUtterance) -> Void)?
    var answerTextProvider: (() -> String)?
    /// Candidate-context capture transcribes the microphone without routing it through
    /// the normal interviewer/candidate rejection path. Its owner never submits these results as questions.
    var capturesCandidateAnswers = false
    var canForceTrigger: Bool { !speechBuffer.isEmpty }

    /// Recreated on every start so it picks up the current input device. A long-lived engine keeps
    /// the format of the microphone it first saw; after switching to AirPods (Bluetooth HFP, 16 or
    /// 24 kHz) installing a tap with that stale format raised an Objective-C exception and crashed.
    @ObservationIgnored nonisolated(unsafe) private var engine = AVAudioEngine()
    @ObservationIgnored private var configurationObserver: NSObjectProtocol?
    private let audioProcessor = SpeechAudioProcessor()
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechBuffer = [AVAudioPCMBuffer]()
    private var isSpeaking = false
    private var silenceSeconds = 0.0
    private var speechSeconds = 0.0
    private var totalSeconds = 0.0
    private var consecutiveVoiceSeconds = 0.0
    private var noiseFloorRMS: Float = 0
    private var peakSpeechRMS: Float = 0
    private var voiceRMSSum: Double = 0
    private var voiceRMSFrameCount = 0
    private var processingGeneration = 0

    #if os(macOS)
    nonisolated(unsafe) private var systemAudioCapture: SystemAudioCapture?
    #endif

    #if os(iOS)
    private let rmsThreshold: Float = 900
    #else
    private let rmsThreshold: Float = 200
    #endif

    /// Minimum fraction of energy in the 300–3400 Hz human voice band.
    /// Values below this indicate noise (fans, AC, keyboard) rather than speech.
    private let minVoiceRatio: Float = 0.28

    private var effectiveRMSThreshold: Float {
        max(rmsThreshold, noiseFloorRMS + max(350, noiseFloorRMS * 1.2))
    }
    #if os(iOS)
    private let minSpeechSeconds = 0.8
    private let minSegmentSecondsBeforeRecognition = 1.5
    private var effectiveSilenceDurationSeconds: Double { max(silenceDurationSeconds, 1.5) }
    /// On iOS, echo/reverb can sustain voice-like readings for ~0.5 s.
    /// Require 0.8 s of consecutive voice to prove speech truly resumed
    /// so that trailing echo does NOT reset the silence counter.
    private let resumeSpeechSeconds = 0.8
    /// Absolute fallback: if total non-voice time while isSpeaking exceeds this,
    /// force recognition even when brief spikes keep resetting silenceSeconds.
    private let maxAbsoluteSilenceSeconds = 5.0
    /// Fraction of peak RMS below which trailing sound is treated as noise, not speech.
    /// Lower on iOS because the mic picks up more room echo after loud speech.
    private let trailingNoiseFactor: Float = 0.10
    #else
    private let minSpeechSeconds = 0.25
    private let minSegmentSecondsBeforeRecognition = 0.25
    private var effectiveSilenceDurationSeconds: Double {
        max(silenceDurationSeconds, 0.8)
    }
    private let resumeSpeechSeconds = 0.35
    private let maxAbsoluteSilenceSeconds = 10.0
    private let trailingNoiseFactor: Float = 0.18
    #endif
    private let maxSegmentSeconds = 30.0

    private var idleStatus: String {
        audioSource == .system ? L.t("🔊 Listening to system audio...") : L.t("🎙 Listening...")
    }

    init() {
        audioProcessor.onProcessedBuffer = Self.makeProcessedBufferHandler(engine: self)
    }

    private nonisolated static func makeProcessedBufferHandler(
        engine: SpeechEngine
    ) -> @Sendable (SendablePCMBuffer, Float, Float, Int) -> Void {
        { [weak engine] copied, rms, voiceRatio, generation in
            Task { @MainActor in
                guard let engine,
                      engine.processingGeneration == generation,
                      engine.isListening else { return }
                engine.handle(buffer: copied.buffer, rms: rms, voiceRatio: voiceRatio)
            }
        }
    }

    func requestPermissions() async -> Bool {
        let speechOK = await Self.requestSpeechAuthorization()
        guard audioSource == .microphone else { return speechOK }
        let micOK = await Self.requestMicrophoneAccess()
        return speechOK && micOK
    }

    /// TCC invokes these completion handlers on an arbitrary background queue.
    /// They must be formed in a nonisolated context; a closure created inside this
    /// @MainActor type inherits main-actor isolation and Swift 6 traps in
    /// `_dispatch_assert_queue_fail` when the framework calls it off the main thread.
    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable auth in
                cont.resume(returning: auth == .authorized)
            }
        }
    }

    private nonisolated static func requestMicrophoneAccess() async -> Bool {
        #if os(iOS)
        return await AVAudioApplication.requestRecordPermission()
        #else
        let currentMicStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            switch currentMicStatus {
            case .authorized:
                cont.resume(returning: true)
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { @Sendable granted in
                    cont.resume(returning: granted)
                }
            default:
                cont.resume(returning: false)
            }
        }
        #endif
    }

    func start() async -> Bool {
        guard !isListening else { return true }
        guard await requestPermissions() else {
            JomiCenter.post("mic.denied")
            statusText = audioSource == .system
                ? L.t("Speech-recognition permission required")
                : L.t("Microphone and speech-recognition permission required")
            return false
        }

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        resetVAD()
        processingGeneration += 1
        let generation = processingGeneration
        let processor = self.audioProcessor

        // ── System audio path (macOS only) ──────────────────────────────────
        #if os(macOS)
        if audioSource == .system {
            let capture = SystemAudioCapture()
            capture.onBuffer = Self.makeSystemAudioBufferHandler(
                processor: processor,
                generation: generation
            )
            systemAudioCapture = capture
            do {
                try await capture.start()
                isListening = true
                statusText = L.t("🔊 Listening to system audio...")
                return true
            } catch {
                systemAudioCapture = nil
                statusText = String(format: L.t("❌ Unable to capture system audio: %@"), error.localizedDescription)
                return false
            }
        }
        #else
        if audioSource == .system {
            statusText = L.t("System audio is available only on macOS")
            return false
        }
        #endif

        // ── Microphone path ─────────────────────────────────────────────────
        // AVAudioEngine must not start on the main thread (internal mServiceQueue assertion).
        let result = await startMicrophoneEngine(generation: generation, processor: processor)
        switch result {
        case .success:
            isListening = true
            installConfigurationObserver()
            statusText = L.t("🎙 Listening...")
            return true
        case .failure(let error):
            statusText = "❌ \(error.localizedDescription)"
            return false
        }
    }

    private func startMicrophoneEngine(generation: Int, processor: SpeechAudioProcessor) async -> Result<Void, Error> {
        let freshEngine = AVAudioEngine()
        engine = freshEngine
        let message = L.t("The current microphone has no available audio input. Check the input device in Zoom/Teams and System Settings.")
        return await Self.startMicrophoneEngineInBackground(
            freshEngine,
            generation: generation,
            processor: processor,
            unavailableInputMessage: message
        )
    }

    private nonisolated static func startMicrophoneEngineInBackground(
        _ freshEngine: AVAudioEngine,
        generation: Int,
        processor: SpeechAudioProcessor,
        unavailableInputMessage: String
    ) async -> Result<Void, Error> {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let input = freshEngine.inputNode
                // Hardware format of the current device (AirPods in call mode report 16/24 kHz mono).
                let hardwareFormat = input.inputFormat(forBus: 0)
                guard hardwareFormat.channelCount > 0, hardwareFormat.sampleRate > 0 else {
                    cont.resume(returning: .failure(NSError(
                        domain: "InterviewAssistant.Audio",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: unavailableInputMessage]
                    )))
                    return
                }
                input.removeTap(onBus: 0)
                let tap = SpeechEngine.makeTapBlock(processor: processor, generation: generation)
                // format: nil lets the engine use the node's own output format, so the tap can never
                // disagree with the device's sample rate (that mismatch is an uncatchable exception).
                input.installTap(onBus: 0,
                                 bufferSize: AVAudioFrameCount(max(1_024, hardwareFormat.sampleRate / 10)),
                                 format: nil,
                                 block: tap)
                freshEngine.prepare()
                do {
                    try freshEngine.start()
                    cont.resume(returning: .success(()))
                } catch {
                    input.removeTap(onBus: 0)
                    freshEngine.stop()
                    cont.resume(returning: .failure(error))
                }
            }
        }
    }

    #if os(macOS)
    private nonisolated static func makeSystemAudioBufferHandler(
        processor: SpeechAudioProcessor,
        generation: Int
    ) -> @Sendable (SendablePCMBuffer) -> Void {
        { [weak processor] buffer in
            processor?.process(buffer: buffer.buffer, generation: generation)
        }
    }
    #endif

    /// Restart capture when the input device or its format changes mid-interview
    /// (AirPods connected, switched to call mode, or unplugged).
    private func installConfigurationObserver() {
        removeConfigurationObserver()
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                #if os(macOS)
                guard self.systemAudioCapture == nil else { return }
                #endif
                self.statusText = L.t("⚠️ The microphone changed. Reconnecting…")
                let oldEngine = self.engine
                Self.stopMicrophoneEngineInBackground(oldEngine)
                try? await Task.sleep(for: .milliseconds(300))
                guard self.isListening else { return }
                self.resetVAD()
                self.processingGeneration += 1
                let result = await self.startMicrophoneEngine(generation: self.processingGeneration, processor: self.audioProcessor)
                switch result {
                case .success:
                    self.installConfigurationObserver()
                    self.statusText = L.t("🎙 Listening...")
                case .failure(let error):
                    self.removeConfigurationObserver()
                    self.isListening = false
                    self.statusText = "❌ \(error.localizedDescription)"
                }
            }
        }
    }

    private func removeConfigurationObserver() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
    }

    func stop() {
        #if os(macOS)
        // A system-audio capture can exist while `startCapture()` is still
        // suspended and before `isListening` becomes true. Muting must cancel
        // that pending capture too.
        guard isListening || systemAudioCapture != nil else { return }
        #else
        guard isListening else { return }
        #endif
        isListening = false
        processingGeneration += 1
        statusText = ""
        recognitionTask?.cancel()
        recognitionTask = nil
        resetVAD()
        removeConfigurationObserver()

        #if os(macOS)
        if let capture = systemAudioCapture {
            systemAudioCapture = nil
            Task { await capture.stop() }
            return
        }
        #endif

        Self.stopMicrophoneEngineInBackground(engine)
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    func forceTrigger() {
        guard !speechBuffer.isEmpty else { return }
        triggerRecognition()
    }

    /// Nonisolated + static so the closure carries no @MainActor isolation,
    /// avoiding _swift_task_checkIsolatedSwift crashes on AVFAudio's internal queue.
    nonisolated private static func makeTapBlock(
        processor: SpeechAudioProcessor,
        generation: Int
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in processor.process(buffer: buffer, generation: generation) }
    }

    private nonisolated static func stopMicrophoneEngineInBackground(_ engine: AVAudioEngine) {
        DispatchQueue.global(qos: .userInitiated).async {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    // MARK: - VAD handler

    private func handle(buffer: AVAudioPCMBuffer, rms: Float, voiceRatio: Float) {
        // Both conditions must be true to count as speech:
        //   • Energy above noise floor (rmsThreshold)
        //   • Significant energy in the human voice frequency band (minVoiceRatio)
        let duration = buffer.durationSeconds
        let threshold = effectiveRMSThreshold
        let aboveVoiceBand = voiceRatio > minVoiceRatio
        let aboveNoiseFloor = rms > threshold
        let aboveTrailingNoise = !isSpeaking || peakSpeechRMS == 0 || rms >= max(threshold, peakSpeechRMS * trailingNoiseFactor)
        let isVoice = aboveNoiseFloor && aboveVoiceBand && aboveTrailingNoise
        isVoiceDetected = isVoice
        if isVoice {
            let normalized = min(1, max(0.12, Double(rms / max(threshold * 6, 1))))
            audioLevel = (audioLevel * 0.35) + (normalized * 0.65)
        } else {
            audioLevel = 0
        }

        if isVoice {
            voiceRMSSum += Double(rms)
            voiceRMSFrameCount += 1
            consecutiveVoiceSeconds += duration
            if !isSpeaking {
                isSpeaking = true
                silenceSeconds = 0
                peakSpeechRMS = rms
                statusText = L.t("🔴 Recording...")
            } else if consecutiveVoiceSeconds >= resumeSpeechSeconds {
                // Only reset silence window after sustained voice.
                // This prevents a single echo / cough / keyboard click from resetting
                // the silence counter and keeping the app stuck in recording mode.
                silenceSeconds = 0
            } else {
                // Treat brief voice-like spikes as part of the silence window.
                // On iPhone, room noise / speaker bleed can look like speech for
                // one or two chunks; without this, Recording can get stuck.
                silenceSeconds += duration
            }
            peakSpeechRMS = max(peakSpeechRMS, rms)
            speechBuffer.append(buffer.copyPCM())
            speechSeconds += duration
            totalSeconds += duration
            if shouldEndCurrentUtterance() { triggerRecognition() }
            if totalSeconds >= maxSegmentSeconds { triggerRecognition() }
        } else {
            learnNoiseFloor(from: rms)
            consecutiveVoiceSeconds = 0
            if isSpeaking {
                speechBuffer.append(buffer.copyPCM())
                silenceSeconds += duration
                totalSeconds += duration
                let absoluteSilence = totalSeconds - speechSeconds
                if shouldEndCurrentUtterance() || absoluteSilence >= maxAbsoluteSilenceSeconds {
                    triggerRecognition()
                }
            } else {
                if isListening { statusText = idleStatus }
            }
        }
    }

    private func shouldEndCurrentUtterance() -> Bool {
        silenceSeconds >= effectiveSilenceDurationSeconds
            && speechSeconds >= minSpeechSeconds
            && totalSeconds >= minSegmentSecondsBeforeRecognition
    }

    private func learnNoiseFloor(from rms: Float) {
        guard rms.isFinite, rms > 0 else { return }
        if noiseFloorRMS == 0 {
            noiseFloorRMS = rms
        } else {
            noiseFloorRMS = (noiseFloorRMS * 0.95) + (rms * 0.05)
        }
    }

    private func triggerRecognition() {
        guard !speechBuffer.isEmpty else { resetVAD(); return }
        let buffers = speechBuffer
        let lang = languageCode
        let meanVoiceRMS = voiceRMSFrameCount > 0 ? Float(voiceRMSSum / Double(voiceRMSFrameCount)) : 0
        let peakVoiceRMS = peakSpeechRMS
        let durationSeconds = speechSeconds
        let endedAt = Date()
        resetVAD()
        statusText = L.t("🔍 Transcribing...")
        Task { @MainActor in
            var speaker: SpeakerLabel = .unknown
            var speakerScore: Float?
            var interviewerSamples: [Float]?
            if self.audioSource == .microphone && !self.capturesCandidateAnswers {
                let overlap = Float(SpeechProtectionPolicy.answerOverlap("", self.answerTextProvider?() ?? ""))
                if let result = await SpeakerVerificationService.shared.analyze(
                    buffers: buffers.map(SendablePCMBuffer.init),
                    meanRMS: meanVoiceRMS,
                    answerOverlap: overlap
                ) {
                    speaker = result.label
                    speakerScore = result.score
                    interviewerSamples = result.interviewerSamples
                    if speaker == .candidate {
                        self.statusText = L.t("🙋 You are answering")
                        return
                    }
                }
            }
            let text: String?
            if let interviewerSamples {
                text = await Self.recognize(samples16kMono: interviewerSamples, languageCode: lang)
            } else {
                text = await Self.recognize(buffers: buffers, languageCode: lang)
            }
            if let text, text.trimmingCharacters(in: .whitespacesAndNewlines).count > 1 {
                if self.audioSource == .microphone,
                   !self.capturesCandidateAnswers,
                   interviewerSamples == nil,
                   speaker != .interviewer {
                    let overlap = Float(SpeechProtectionPolicy.answerOverlap(text, self.answerTextProvider?() ?? ""))
                    if overlap > 0,
                       let refined = await SpeakerVerificationService.shared.classify(
                        buffers: buffers.map(SendablePCMBuffer.init),
                        meanRMS: meanVoiceRMS,
                        answerOverlap: overlap
                       ) {
                        speaker = refined.0
                        speakerScore = refined.1
                        if speaker == .candidate {
                            self.statusText = L.t("🙋 You are answering")
                            return
                        }
                    }
                }
                self.statusText = "💬 \(String(text.prefix(30)))..."
                self.onRecognizedUtterance?(RecognizedUtterance(
                    text: text,
                    meanVoiceRMS: meanVoiceRMS,
                    peakVoiceRMS: peakVoiceRMS,
                    durationSeconds: durationSeconds,
                    speaker: speaker,
                    speakerScore: speakerScore,
                    endedAt: endedAt
                ))
                self.onRecognizedText?(text)
            } else {
                self.statusText = self.isListening ? self.idleStatus : ""
            }
        }
    }

    private func resetVAD() {
        speechBuffer = []
        isSpeaking = false
        silenceSeconds = 0
        speechSeconds = 0
        totalSeconds = 0
        consecutiveVoiceSeconds = 0
        peakSpeechRMS = 0
        voiceRMSSum = 0
        voiceRMSFrameCount = 0
        audioLevel = 0
        isVoiceDetected = false
    }

    @MainActor
    private static func recognize(buffers: [AVAudioPCMBuffer], languageCode: String) async -> String? {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: languageCode)),
              recognizer.isAvailable else { return nil }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.contextualStrings = [
            "自我介绍", "项目经历", "项目挑战", "系统设计", "算法", "复杂度", "数据库", "缓存",
            "用户研究", "信息架构", "设计系统", "产品经理", "薪资架构", "公司业务",
            "COSMO Japan", "Smilax Global", "CompletableFuture", "MySQL", "Redis",
            "Tell me about yourself", "project challenge", "system design", "user research"
        ]
        for buffer in buffers { request.append(buffer) }
        request.endAudio()
        return await runRecognition(recognizer: recognizer, request: request)
    }

    /// Speech.framework may deliver results on its own background queue. Build the
    /// result handler outside @MainActor so it is not tagged as main-actor isolated
    /// (otherwise Swift 6 traps in `_dispatch_assert_queue_fail`), then hop to main.
    private nonisolated static func runRecognition(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest
    ) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let state = RecognitionContinuationState(cont)
            recognizer.recognitionTask(with: request) { @Sendable result, error in
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                let failed = error != nil
                DispatchQueue.main.async {
                    state.receive(text: text, isFinal: isFinal, failed: failed)
                }
            }
        }
    }

    @MainActor
    private static func recognize(samples16kMono: [Float], languageCode: String) async -> String? {
        guard !samples16kMono.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples16kMono.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples16kMono.count)
        samples16kMono.withUnsafeBufferPointer { source in
            channel.update(from: source.baseAddress!, count: samples16kMono.count)
        }
        return await recognize(buffers: [buffer], languageCode: languageCode)
    }

}

/// Main-queue-confined bookkeeping for one recognition request.
private final class RecognitionContinuationState: @unchecked Sendable {
    private var continuation: CheckedContinuation<String?, Never>?
    private var bestPartial: String?

    init(_ continuation: CheckedContinuation<String?, Never>) {
        self.continuation = continuation
    }

    /// Always called on the main queue.
    func receive(text: String?, isFinal: Bool, failed: Bool) {
        guard let continuation else { return }
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bestPartial = text
        }
        // Wait for isFinal on both platforms — endAudio() guarantees the
        // recognizer will finalize. Fall back to bestPartial on error.
        if isFinal {
            self.continuation = nil
            continuation.resume(returning: text)
        } else if failed {
            self.continuation = nil
            continuation.resume(returning: bestPartial)
        }
    }
}

// MARK: - SpeechAudioProcessor

final class SpeechAudioProcessor: @unchecked Sendable {
    /// (buffer, rmsScaled, voiceFrequencyRatio, generation)
    var onProcessedBuffer: (@Sendable (SendablePCMBuffer, Float, Float, Int) -> Void)?

    private let queue = DispatchQueue(label: "InterviewAssistant.SpeechEngine.processing",
                                     qos: .userInitiated)

    func process(buffer: AVAudioPCMBuffer, generation: Int) {
        let copied = SendablePCMBuffer(buffer.copyPCM())
        queue.async { [onProcessedBuffer] in
            let rms = rmsInt16Equivalent(copied.buffer)
            let vr  = voiceFrequencyRatio(copied.buffer)
            onProcessedBuffer?(copied, rms, vr, generation)
        }
    }
}

// MARK: - DSP helpers

/// RMS scaled to approximate Int16 range (preserves compatibility with existing thresholds).
private func rmsInt16Equivalent(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let ch = buffer.floatChannelData?[0] else { return 0 }
    let n = Int(buffer.frameLength)
    guard n > 0 else { return 0 }
    var rms: Float = 0
    vDSP_rmsqv(ch, 1, &rms, vDSP_Length(n))
    return rms * Float(Int16.max)
}

/// Fraction of spectral energy in the 300–3400 Hz human voice band relative to 0–8 kHz.
/// Computed via real FFT (vDSP). Returns 1.0 on failure (give benefit of the doubt).
private func voiceFrequencyRatio(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let ch = buffer.floatChannelData?[0] else { return 1 }
    let count = Int(buffer.frameLength)
    guard count >= 64 else { return 1 }

    let sampleRate = buffer.format.sampleRate

    // Largest power-of-2 ≤ count
    let log2n = vDSP_Length(floor(log2(Float(count))))
    let fftLen = Int(1 << log2n)
    guard fftLen >= 64 else { return 1 }
    let halfLen = fftLen / 2

    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 1 }
    defer { vDSP_destroy_fftsetup(setup) }

    // Apply Hann window to reduce spectral leakage
    var windowed = [Float](repeating: 0, count: fftLen)
    var hannWin  = [Float](repeating: 0, count: fftLen)
    vDSP_hann_window(&hannWin, vDSP_Length(fftLen), Int32(vDSP_HANN_NORM))
    vDSP_vmul(ch, 1, hannWin, 1, &windowed, 1, vDSP_Length(fftLen))

    // Real FFT via split-complex: vDSP_ctoz interleaves real pairs as (re, im)
    let realBuf = UnsafeMutablePointer<Float>.allocate(capacity: halfLen)
    let imagBuf = UnsafeMutablePointer<Float>.allocate(capacity: halfLen)
    let magsBuf = UnsafeMutablePointer<Float>.allocate(capacity: halfLen)
    defer { realBuf.deallocate(); imagBuf.deallocate(); magsBuf.deallocate() }

    realBuf.initialize(repeating: 0, count: halfLen)
    imagBuf.initialize(repeating: 0, count: halfLen)

    var split = DSPSplitComplex(realp: realBuf, imagp: imagBuf)
    windowed.withUnsafeMutableBufferPointer { wBuf in
        wBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfLen) { cPtr in
            vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfLen))
        }
    }
    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
    vDSP_zvmags(&split, 1, magsBuf, 1, vDSP_Length(halfLen))

    // Frequency bin boundaries
    let hzPerBin = sampleRate / Double(fftLen)
    let voiceLow = max(1, Int(300.0 / hzPerBin))
    let voiceHigh = min(halfLen - 1, Int(3400.0 / hzPerBin))
    let totalTop  = min(halfLen, Int(8000.0 / hzPerBin))
    guard voiceLow < voiceHigh, totalTop > 1 else { return 1 }

    var voiceE: Float = 0
    var totalE: Float = 0
    vDSP_sve(magsBuf + voiceLow, 1, &voiceE, vDSP_Length(voiceHigh - voiceLow))
    vDSP_sve(magsBuf + 1,        1, &totalE, vDSP_Length(totalTop  - 1))

    return totalE > 0 ? voiceE / totalE : 1
}

// MARK: - Supporting types

struct SendablePCMBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
}

extension AVAudioPCMBuffer {
    var durationSeconds: Double {
        guard format.sampleRate > 0 else { return 0.1 }
        return Double(frameLength) / format.sampleRate
    }

    func copyPCM() -> AVAudioPCMBuffer {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frameCapacity, 1)) else { return self }
        copy.frameLength = frameLength
        for ch in 0..<Int(format.channelCount) {
            if let src = floatChannelData?[ch], let dst = copy.floatChannelData?[ch] {
                dst.update(from: src, count: Int(frameLength))
            }
        }
        return copy
    }
}
