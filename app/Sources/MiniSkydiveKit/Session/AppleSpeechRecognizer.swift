import AVFoundation
import Foundation
import Speech

/// Native macOS Speech Framework streaming recognizer (`SFSpeechRecognizer`).
///
/// Receives 24 kHz mono PCM16 chunks from `MicCaptureEngine`, converts them to
/// 16 kHz mono Float32, and appends them to an `SFSpeechAudioBufferRecognitionRequest`.
/// Partial and final Chinese transcripts are delivered on the main queue so the app
/// can feed them directly into the in-process `AgentSession`.
public final class AppleSpeechRecognizer {
    public typealias TextHandler = (String) -> Void
    public typealias ErrorHandler = (String) -> Void

    /// Public snapshot of on-device capability for UI hints/debugging.
    public var supportsOnDeviceRecognition: Bool {
        let locale = Locale(identifier: "zh-CN")
        return SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
    }

    public var isRunning: Bool {
        queue.sync { running }
    }

    private let queue = DispatchQueue(label: "ai.miniskydive.apple-speech", qos: .userInitiated)
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?

    private var running = false
    private var taskSerial = 0
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var segmentTimer: DispatchSourceTimer?
    private var restartFallback: DispatchWorkItem?
    private var lastPartial = ""
    private var deliveredFinalForTask = false
    private var pendingFinalize = false
    private var pendingAudio = Data()
    private var errorStreak = 0
    private struct Callbacks {
        let partial: TextHandler
        let final: TextHandler
        let error: ErrorHandler
    }

    private var callbacks: Callbacks?
    private var isRequestingAuthorization = false

    public init() {
        self.inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 24_000,
            channels: 1,
            interleaved: true
        )!
        self.outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
        self.converter = AVAudioConverter(from: inputFormat, to: outputFormat)
    }

    deinit {
        segmentTimer?.cancel()
        restartFallback?.cancel()
        task?.cancel()
        request?.endAudio()
    }

    /// Request authorization if needed, then begin streaming recognition.
    /// Safe to call repeatedly: if already running the callbacks are refreshed.
    public func start(
        locale: Locale = Locale(identifier: "zh-CN"),
        onPartial: @escaping TextHandler,
        onFinal: @escaping TextHandler,
        onError: @escaping ErrorHandler
    ) {
        let kickoff = { [weak self] in
            guard let self else { return }
            self.handleAuthorization(locale: locale, onPartial: onPartial, onFinal: onFinal, onError: onError)
        }
        if Thread.isMainThread {
            kickoff()
        } else {
            DispatchQueue.main.async(execute: kickoff)
        }
    }

    /// Feed 24 kHz mono PCM16 audio chunks captured by the microphone engine.
    /// Audio that arrives while the previous utterance is finalizing is buffered
    /// and replayed into the next recognition task, so no words are lost.
    public func append(pcmData: Data) {
        guard !pcmData.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, self.running, let req = self.request else { return }
            if self.deliveredFinalForTask || self.pendingFinalize {
                self.pendingAudio.append(pcmData)
                if self.pendingAudio.count > 2_000_000 {
                    self.pendingAudio = Data(self.pendingAudio.suffix(1_000_000))
                }
                return
            }
            self.feedLocked(pcmData, to: req)
        }
    }

    /// Local energy VAD detected end of speech: end the current audio segment now so
    /// SFSpeechRecognizer delivers its final result immediately instead of waiting
    /// for its own slower endpointing. The next task starts automatically.
    public func finishUtterance() {
        queue.async { [weak self] in
            guard let self, self.running, !self.deliveredFinalForTask, !self.pendingFinalize, self.request != nil else { return }
            self.endCurrentSegmentLocked()
        }
    }

    /// Stop recognition and discard any in-flight task (no final callback is emitted).
    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.taskSerial += 1
            self.segmentTimer?.cancel()
            self.segmentTimer = nil
            self.restartFallback?.cancel()
            self.restartFallback = nil
            self.task?.cancel()
            self.task = nil
            self.request?.endAudio()
            self.request = nil
            self.lastPartial = ""
            self.deliveredFinalForTask = false
            self.pendingFinalize = false
            self.pendingAudio.removeAll()
            self.errorStreak = 0
            self.callbacks = nil
        }
    }

    // MARK: - Authorization

    private func handleAuthorization(
        locale: Locale,
        onPartial: @escaping TextHandler,
        onFinal: @escaping TextHandler,
        onError: @escaping ErrorHandler
    ) {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            beginRecognition(locale: locale, onPartial: onPartial, onFinal: onFinal, onError: onError)
        case .notDetermined:
            guard !isRequestingAuthorization else { return }
            isRequestingAuthorization = true
            SFSpeechRecognizer.requestAuthorization { [weak self] status in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isRequestingAuthorization = false
                    if status == .authorized {
                        self.beginRecognition(locale: locale, onPartial: onPartial, onFinal: onFinal, onError: onError)
                    } else {
                        onError("还没有语音识别权限，请到「系统设置 → 隐私与安全性 → 语音识别」中开启。")
                    }
                }
            }
        case .denied, .restricted:
            onError("语音识别权限已关闭，请到「系统设置 → 隐私与安全性 → 语音识别」中开启。")
        @unknown default:
            onError("无法开启语音识别，请稍后重试。")
        }
    }

    // MARK: - Recognition Lifecycle

    private func beginRecognition(
        locale: Locale,
        onPartial: @escaping TextHandler,
        onFinal: @escaping TextHandler,
        onError: @escaping ErrorHandler
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale.current)
            guard let recognizer else {
                DispatchQueue.main.async { onError("当前 Mac 暂不支持中文语音识别。") }
                return
            }
            self.recognizer = recognizer
            self.callbacks = Callbacks(partial: onPartial, final: onFinal, error: onError)
            if self.running {
                // Already running: keep the current task; only refresh handlers.
                return
            }
            self.running = true
            self.errorStreak = 0
            self.startNewTaskLocked()
            self.startSegmentTimerLocked()
        }
    }

    private func startNewTaskLocked() {
        restartFallback?.cancel()
        restartFallback = nil
        guard running, let recognizer else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        // Prefer on-device when the system can, while still allowing network fallback.
        // Never force `requiresOnDeviceRecognition = true`, because that fails hard when
        // the locale/model is not downloaded and disables Apple's server fallback.
        req.requiresOnDeviceRecognition = false
        if #available(macOS 13.0, *) {
            req.addsPunctuation = true
        }
        request = req
        lastPartial = ""
        deliveredFinalForTask = false
        pendingFinalize = false
        taskSerial += 1
        let serial = taskSerial
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            self?.queue.async { [weak self] in
                self?.handleResultLocked(result: result, error: error, serial: serial)
            }
        }
        if !pendingAudio.isEmpty {
            let carried = pendingAudio
            pendingAudio.removeAll()
            feedLocked(carried, to: req)
        }
    }

    /// SFSpeechRecognizer tasks are long-lived but capped by the system (~1 minute).
    /// Rotate cleanly every 50 seconds so 7×24 listening never hits the ceiling.
    private func startSegmentTimerLocked() {
        segmentTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 50, repeating: 50, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            self?.endCurrentSegmentLocked()
        }
        timer.resume()
        segmentTimer = timer
    }

    private func endCurrentSegmentLocked() {
        guard running, let req = request, !deliveredFinalForTask, !pendingFinalize else { return }
        pendingFinalize = true
        req.endAudio()
        let fallback = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.restartTaskLocked()
        }
        restartFallback?.cancel()
        restartFallback = fallback
        queue.asyncAfter(deadline: .now() + 2.0, execute: fallback)
    }

    private func restartTaskLocked() {
        guard running else { return }
        restartFallback?.cancel()
        restartFallback = nil
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        startNewTaskLocked()
    }

    private func handleResultLocked(result: SFSpeechRecognitionResult?, error: Error?, serial: Int) {
        guard running, serial == taskSerial else { return }

        if let result {
            let text = result.bestTranscription.formattedString
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, text != lastPartial, !deliveredFinalForTask {
                lastPartial = text
                emit({ $0.partial }, text: text)
            }
            if result.isFinal {
                let finalText = text.isEmpty ? lastPartial : text
                deliverFinalLocked(finalText)
                restartTaskLocked()
                return
            }
        }

        if let error {
            let nsError = error as NSError
            // 1110 = "No speech detected": common when the user stays silent; simply rotate.
            if nsError.domain == "kAFAssistantErrorDomain", nsError.code == 1110 {
                restartTaskLocked()
                return
            }
            // Preserve whatever was already recognized before this task failed.
            if !lastPartial.isEmpty {
                deliverFinalLocked(lastPartial)
            }
            restartTaskLocked()
            errorStreak += 1
            if errorStreak >= 3 {
                errorStreak = 0
                emit({ $0.error }, text: "语音识别暂时不可用，请稍后重试。")
            }
        }
    }

    private func deliverFinalLocked(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        deliveredFinalForTask = true
        guard !text.isEmpty else { return }
        emit({ $0.final }, text: text)
    }

    private func emit(_ select: (Callbacks) -> TextHandler, text: String) {
        guard let callbacks else { return }
        let handler = select(callbacks)
        DispatchQueue.main.async {
            handler(text)
        }
    }

    // MARK: - PCM Conversion

    private func feedLocked(_ data: Data, to request: SFSpeechAudioBufferRecognitionRequest) {
        let byteCount = data.count - (data.count % 2)
        guard byteCount > 0 else { return }
        let frames = byteCount / 2
        guard let inBuf = AVAudioPCMBuffer(
            pcmFormat: inputFormat,
            frameCapacity: AVAudioFrameCount(frames)
        ) else { return }
        inBuf.frameLength = AVAudioFrameCount(frames)
        guard let dst = inBuf.int16ChannelData?[0] else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            memcpy(dst, base, byteCount)
        }
        if converter == nil {
            converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        }
        guard let converter else { return }
        let outCapacity = AVAudioFrameCount(max(256, Int(ceil(Double(frames) * 16_000.0 / 24_000.0)) + 64))
        guard let outBuf = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: outCapacity
        ) else { return }
        var supplied = false
        var convError: NSError?
        let status = converter.convert(to: outBuf, error: &convError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return inBuf
        }
        if status != .error, convError == nil, outBuf.frameLength > 0 {
            request.append(outBuf)
        }
    }
}
