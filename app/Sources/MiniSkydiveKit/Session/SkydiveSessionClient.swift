import AppKit
import CoreGraphics
import Foundation

/// Callbacks delivered on the main queue from `SkydiveSessionClient`.
public protocol SkydiveSessionDelegate: AnyObject {
    func sessionDidChangeConnection(_ status: ConnectionStatus, detail: String?)
    func sessionDidUpdatePhase(_ phase: AgentPhase, label: String, detail: String?)
    func sessionDidChangeLiveState(_ on: Bool, provider: String?)
    func sessionDidUpdateVoiceActivity(speaking: Bool)
    func sessionDidReceiveTranscript(_ text: String, final: Bool)
    func sessionDidReceiveReply(_ text: String)
    func sessionDidUpdateActivityNote(_ text: String?)
    func sessionDidReceiveInk(_ instruction: InkDrawInstruction)
    func sessionDidUpdateTask(_ task: TaskRecord)
    func sessionDidExecuteClick(atDisplayPoint point: CGPoint)
    func sessionDidUpdateMicLevel(_ level: Float)
    func sessionDidReceiveError(code: String, message: String)
}

/// In-process native session client. Replaces the legacy Python WebSocket + HTTP backend
/// client with a Swift-native `AgentSession` embedding `SkyDiveRuntime`,
/// `UnifiedDualModeLLM`, `HistoryStore`, `EnergyVAD`, `AppleSpeechRecognizer`,
/// `ScreenCaptureEngine`, `MicCaptureEngine` and `QuartzActionExecutor`.
public final class SkydiveSessionClient: NSObject, @unchecked Sendable {
    public weak var delegate: SkydiveSessionDelegate?

    public let screenCapture = ScreenCaptureEngine()
    public let micCapture = MicCaptureEngine()
    public let executor = QuartzActionExecutor()
    public let speechRecognizer = AppleSpeechRecognizer()
    public let speechAnnouncer = SpeechAnnouncer()

    private let stateLock = NSLock()
    private var _asrMode: String = "apple"
    private var settings: AgentRuntimeSettings
    private var session: AgentSession?

    private var driveMode: Bool = true
    private var wantLive: Bool = false
    private var includeOwnWindows: Bool = false
    private var isStopped: Bool = true
    private var lastLevelReportTime: CFAbsoluteTime = 0
    // SFSpeechRecognizer only delivers the final transcript after endAudio(). Partial
    // transcripts arrive while the user speaks, so finalize an utterance after a short
    // quiet period with no new partial text (robust against varying mic levels/AEC).
    private var speechIdleFinalizeWork: DispatchWorkItem?

    /// Normalize legacy local/system aliases to the Apple-native mode name.
    public static func normalizedASRMode(_ raw: String) -> String {
        AgentConfigDefaults.normalizeASRMode(raw)
    }

    public static func isAppleASRMode(_ raw: String) -> Bool {
        normalizedASRMode(raw) == "apple"
    }

    public var asrMode: String {
        stateLock.lock(); defer { stateLock.unlock() }
        return _asrMode
    }

    private var appleASRActive: Bool {
        Self.isAppleASRMode(asrMode)
    }

    public override init() {
        let loaded = LocalAgentConfigStore.loadSettings()
        self.settings = loaded
        self._asrMode = Self.normalizedASRMode(loaded.asrMode)
        super.init()
        wireMediaCallbacks()
    }

    // MARK: - Settings

    /// Apply saved runtime settings (LLM + ASR) to the running native engine without rebuilding it.
    public func updateSettings(_ settings: AgentRuntimeSettings) {
        let normalized = Self.normalizedASRMode(settings.asrMode)
        stateLock.lock()
        let oldMode = _asrMode
        _asrMode = normalized
        self.settings = settings
        let liveSession = session
        let shouldResumeAppleASR = !isStopped && wantLive
        stateLock.unlock()

        liveSession?.updateSettings(settings, mode: driveMode ? "drive" : "dry-run")

        if Self.isAppleASRMode(normalized) {
            if Self.isAppleASRMode(oldMode) {
                // Same recognizer mode: keep the live Speech task running.
            } else if shouldResumeAppleASR && liveSession != nil {
                micCapture.isMuted = false
                micCapture.start()
                startAppleSpeechRecognition()
            }
        } else {
            speechRecognizer.stop()
        }
    }

    public func setASRMode(_ raw: String) {
        let normalized = Self.normalizedASRMode(raw)
        stateLock.lock()
        let previous = _asrMode
        _asrMode = normalized
        let liveSession = session
        let shouldResumeAppleASR = !isStopped && wantLive
        stateLock.unlock()

        liveSession?.setASRMode(normalized)

        guard Self.isAppleASRMode(previous) != Self.isAppleASRMode(normalized) else { return }
        if Self.isAppleASRMode(normalized) {
            if shouldResumeAppleASR && liveSession != nil {
                micCapture.isMuted = false
                micCapture.start()
                startAppleSpeechRecognition()
            }
        } else {
            speechRecognizer.stop()
        }
    }

    public func setTTS(enabled: Bool, provider: String, edgeVoice: String) {
        speechAnnouncer.configure(enabled: enabled, provider: provider, edgeVoice: edgeVoice)
    }

    public func previewTTS(_ text: String) {
        speechAnnouncer.speak(text)
    }

    public func stopTTS() {
        speechAnnouncer.stop()
    }

    public func setDriveMode(_ enabled: Bool) {
        driveMode = enabled
        stateLock.lock()
        let liveSession = session
        stateLock.unlock()
        liveSession?.setDriveMode(enabled)
    }

    public func setIncludeOwnWindows(_ include: Bool) {
        guard includeOwnWindows != include else { return }
        includeOwnWindows = include
        if !isStopped {
            Task { await screenCapture.start(includeOwnWindows: include) }
        }
    }

    // MARK: - Connection

    public func connect(liveOn: Bool, driveMode: Bool, includeOwnWindows: Bool) {
        // Tear down any previous in-process session first.
        stateLock.lock()
        let old = session
        session = nil
        let loadedSettings = settings
        stateLock.unlock()
        cancelAppleSpeechIdleFinalize()
        speechRecognizer.stop()
        micCapture.stop()
        if let old { Task { await old.shutdown() } }

        stateLock.lock()
        self.wantLive = liveOn
        self.driveMode = driveMode
        self.includeOwnWindows = includeOwnWindows
        self.isStopped = false
        stateLock.unlock()

        notifyMain { $0.sessionDidChangeConnection(.connecting, detail: "正在启动…") }

        let newSession = makeSession(settings: loadedSettings)
        stateLock.lock()
        session = newSession
        let normalized = Self.normalizedASRMode(loadedSettings.asrMode)
        let modeChanged = normalized != _asrMode
        _asrMode = normalized
        stateLock.unlock()
        if modeChanged {
            newSession.setASRMode(normalized)
        }

        Task { [weak self] in
            guard let self, !self.isStopped else { return }
            await self.screenCapture.start(includeOwnWindows: self.includeOwnWindows)
        }

        if liveOn {
            micCapture.isMuted = false
            micCapture.start()
            newSession.handleLiveStart()
        } else {
            micCapture.isMuted = true
            newSession.handleInitialLiveOff()
        }

        notifyMain { $0.sessionDidChangeConnection(.connected, detail: nil) }
    }

    public func disconnect() {
        speechAnnouncer.stop()
        isStopped = true
        cancelAppleSpeechIdleFinalize()
        speechRecognizer.stop()
        micCapture.stop()
        Task { await screenCapture.stop() }

        stateLock.lock()
        let old = session
        session = nil
        stateLock.unlock()
        if let old { Task { await old.shutdown() } }

        notifyMain { $0.sessionDidChangeConnection(.offline, detail: nil) }
    }

    private func makeSession(settings: AgentRuntimeSettings) -> AgentSession {
        var cfg = settings.makeAppConfig()
        cfg.agent.dryRun = !driveMode
        if cfg.agent.dryRun { cfg.agent.allowSlowBash = false }
        // App streams ScreenCaptureKit frames into the runtime; keep runtime capture off.
        cfg.agent.autoCaptureScreen = false
        let s = AgentSession(
            cfg: cfg,
            mode: driveMode ? "drive" : "dry-run",
            screenCapture: screenCapture
        )
        s.onEvent = { [weak self] ev in
            self?.handleEngineEvent(ev)
        }
        return s
    }

    // MARK: - Live input

    public func setLive(_ enabled: Bool) {
        stateLock.lock()
        wantLive = enabled
        let liveSession = session
        stateLock.unlock()
        micCapture.isMuted = !enabled

        if enabled && !isStopped, let liveSession {
            micCapture.start()
            liveSession.handleLiveStart()
        } else {
            speechRecognizer.stop()
            liveSession?.enqueueLiveStop()
        }
    }

    public func sendText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stateLock.lock()
        let liveSession = session
        stateLock.unlock()
        liveSession?.handleText(trimmed, source: "text")
    }

    public func sendStop(scope: String = "user") {
        speechAnnouncer.stop()
        stateLock.lock()
        let liveSession = session
        stateLock.unlock()
        Task { await liveSession?.handleStop(scope: scope) }
    }

    public func sendTaskAction(_ type: String, taskId: String, title: String? = nil) {
        stateLock.lock()
        let liveSession = session
        stateLock.unlock()
        Task { await liveSession?.handleTaskAction(type, taskId: taskId, title: title) }
    }

    // MARK: - Media callbacks

    private func wireMediaCallbacks() {
        screenCapture.onFrame = { [weak self] jpegData, meta in
            guard let self else { return }
            self.stateLock.lock()
            let liveSession = self.session
            self.stateLock.unlock()
            guard let liveSession else { return }
            liveSession.ingestAppFrame(jpegData, meta: meta)
            liveSession.maybeTriggerScreenWatch(meta: [
                "seq": Int(meta.sequence),
                "width": meta.width,
                "height": meta.height,
                "changed_rect": meta.changedRect,
                "change_ratio": meta.changeRatio,
            ])
        }

        micCapture.onPCMChunk = { [weak self] pcmData, level in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if (now - self.lastLevelReportTime) >= 0.05 {
                self.lastLevelReportTime = now
                self.notifyMain { $0.sessionDidUpdateMicLevel(level) }
            }
            guard !pcmData.isEmpty else { return }
            self.stateLock.lock()
            let liveSession = self.session
            let stopped = self.isStopped
            let want = self.wantLive
            let mode = self._asrMode
            self.stateLock.unlock()
            guard let liveSession, !stopped, want else { return }
            if Self.isAppleASRMode(mode) {
                // Apple Speech Framework recognizes locally in-app; no PCM needs to leave the process.
                self.speechRecognizer.append(pcmData: pcmData)
            } else {
                liveSession.handleAudioChunk(pcmData)
            }
        }

        micCapture.onError = { [weak self] msg in
            self?.resetSpeechStateAfterError()
            self?.notifyMain { $0.sessionDidReceiveError(code: "mic", message: msg) }
        }

        micCapture.onInputDevicesChanged = { [weak self] in
            self?.handleAudioInputDevicesChanged()
        }

        screenCapture.onError = { msg in
            NSLog("MiniSkydive ScreenCaptureKit 错误：%@", msg)
        }
    }

    /// A headset or microphone was plugged in / removed: restart capture with the
    /// current default input so voice becomes available automatically without relaunch.
    private func handleAudioInputDevicesChanged() {
        let muted = micCapture.isMuted
        stateLock.lock()
        let shouldRun = !isStopped && wantLive
        let liveSession = session
        let appleMode = Self.isAppleASRMode(_asrMode)
        stateLock.unlock()
        guard shouldRun, !muted else { return }
        micCapture.restart()
        if appleMode, liveSession != nil, MicCaptureEngine.hasAudioInputDevice() {
            startAppleSpeechRecognition()
        }
    }

    /// Reset the end-of-utterance timer whenever a new partial transcript arrives.
    private func noteAppleSpeechPartial(_ text: String) {
        speechIdleFinalizeWork?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let endsSentence = trimmed.hasSuffix("。") || trimmed.hasSuffix("！") || trimmed.hasSuffix("？") || trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?")
        // Give mid-sentence pauses more room so one request is not split into two tasks.
        let delay: Double = endsSentence ? 0.85 : 1.7
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let active = !self.isStopped && self.wantLive && Self.isAppleASRMode(self._asrMode) && !self.micCapture.isMuted
            self.stateLock.unlock()
            guard active else { return }
            self.speechRecognizer.finishUtterance()
        }
        speechIdleFinalizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelAppleSpeechIdleFinalize() {
        speechIdleFinalizeWork?.cancel()
        speechIdleFinalizeWork = nil
    }

    /// Clear stuck speech state in the live session after a recognizer/mic error.
    private func resetSpeechStateAfterError() {
        cancelAppleSpeechIdleFinalize()
        stateLock.lock()
        let liveSession = session
        stateLock.unlock()
        liveSession?.clearSpeechStateAfterError()
    }

    private func startAppleSpeechRecognition() {
        stateLock.lock()
        let shouldStart = !isStopped && wantLive && Self.isAppleASRMode(_asrMode)
        stateLock.unlock()
        // Without any audio input device there is nothing to recognize; skip the
        // speech task (and avoid needless permission prompts) — text input still works.
        guard shouldStart, MicCaptureEngine.hasAudioInputDevice() else { return }
        speechRecognizer.start(
            locale: Locale(identifier: "zh-CN"),
            onPartial: { [weak self] text in
                guard let self else { return }
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return }
                self.stateLock.lock()
                let liveSession = self.session
                let active = !self.isStopped && self.wantLive && Self.isAppleASRMode(self._asrMode)
                self.stateLock.unlock()
                guard active, let liveSession else { return }
                self.noteAppleSpeechPartial(cleaned)
                liveSession.handleExternalTranscript(cleaned, final: false)
            },
            onFinal: { [weak self] text in
                guard let self else { return }
                self.cancelAppleSpeechIdleFinalize()
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return }
                self.stateLock.lock()
                let liveSession = self.session
                let active = !self.isStopped && Self.isAppleASRMode(self._asrMode)
                self.stateLock.unlock()
                guard active, let liveSession else { return }
                liveSession.handleExternalTranscript(cleaned, final: true)
            },
            onError: { [weak self] message in
                guard let self else { return }
                self.resetSpeechStateAfterError()
                self.notifyMain { $0.sessionDidReceiveError(code: "speech", message: message) }
            }
        )
    }

    // MARK: - Engine event bridge

    private func handleEngineEvent(_ event: EngineEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.processEngineEvent(event)
        }
    }

    private func processEngineEvent(_ event: EngineEvent) {
        let d = event.data
        switch event.type {
        case "computer.label.updated":
            let label = (d["label"] as? String) ?? "空闲"
            let detail = d["detail"] as? String
            let lower = label.lowercased()
            let phase: AgentPhase
            if lower == "聆听中" || lower.contains("listen") || lower == "live" {
                phase = .listening
            } else if lower == "工作中" || lower.contains("work") || lower.contains("think") || lower.contains("action") {
                phase = .working
            } else if lower == "已暂停" || lower == "paused" || lower.contains("pause") {
                phase = .paused
            } else if lower.contains("错") || lower == "error" {
                phase = .error
            } else {
                phase = .idle
            }
            notifyMain { $0.sessionDidUpdatePhase(phase, label: label, detail: detail) }

        case "live.state":
            let on = (d["on"] as? Bool) ?? false
            stateLock.lock()
            wantLive = on
            stateLock.unlock()
            micCapture.isMuted = !on
            if on {
                micCapture.start()
                if appleASRActive {
                    startAppleSpeechRecognition()
                }
            } else {
                cancelAppleSpeechIdleFinalize()
                speechRecognizer.stop()
            }
            notifyMain { $0.sessionDidChangeLiveState(on, provider: d["provider"] as? String) }

        case "live.activity":
            let speaking = (d["active"] as? Bool) ?? false
            notifyMain { $0.sessionDidUpdateVoiceActivity(speaking: speaking) }

        case "live.transcript":
            let text = (d["text"] as? String) ?? ""
            let isFinal = (d["final"] as? Bool) ?? true
            if !text.isEmpty {
                notifyMain { $0.sessionDidReceiveTranscript(text, final: isFinal) }
            }

        case "say":
            let text = (d["text"] as? String) ?? ""
            if !text.isEmpty {
                speechAnnouncer.speak(text)
                notifyMain { $0.sessionDidReceiveReply(text) }
            }

        case "status.note":
            let text = (d["text"] as? String)
            notifyMain { $0.sessionDidUpdateActivityNote(text) }

        case "ink.draw":
            if let instruction = Self.parseInkInstruction(from: d) {
                notifyMain { $0.sessionDidReceiveInk(instruction) }
            }

        case "task.updated":
            guard let tid = d["task_id"] as? String else { return }
            let record = TaskRecord(
                id: tid,
                title: (d["title"] as? String) ?? "任务",
                state: (d["state"] as? String) ?? "active",
                notes: (d["notes"] as? [String]) ?? [],
                updatedAt: Date(),
                reply: d["reply"] as? String,
                failureReason: d["failure_reason"] as? String,
                snapshotPath: d["snapshot_path"] as? String
            )
            notifyMain { $0.sessionDidUpdateTask(record) }

        case "action.click":
            if let x = Self.toDouble(d["x"]), let y = Self.toDouble(d["y"]) {
                let point = CGPoint(x: x, y: y)
                notifyMain { $0.sessionDidExecuteClick(atDisplayPoint: point) }
            }

        case "error":
            let code = (d["code"] as? String) ?? "runtime"
            let message = (d["message"] as? String) ?? "未知错误"
            notifyMain { $0.sessionDidReceiveError(code: code, message: message) }

        default:
            break
        }
    }

    // MARK: - Ink payload parsing

    public static func parseInkInstruction(from data: [String: Any]) -> InkDrawInstruction? {
        guard let shape = data["shape"] as? String else { return nil }
        let params = data["params"] as? [String: Any] ?? [:]

        func parsePoints(_ raw: Any?) -> [[Double]] {
            guard let arr = raw as? [[Any]] else { return [] }
            return arr.compactMap { pair -> [Double]? in
                guard pair.count >= 2,
                      let x = toDouble(pair[0]),
                      let y = toDouble(pair[1]) else { return nil }
                return [x, y]
            }
        }

        return InkDrawInstruction(
            shape: shape.lowercased(),
            color: data["color"] as? String,
            ttlMs: (data["ttl_ms"] as? NSNumber)?.intValue,
            text: params["text"] as? String,
            points: parsePoints(params["points"]),
            normPoints: parsePoints(params["norm_points"]),
            frameWidth: toDouble(params["frame_w"]) ?? 0,
            frameHeight: toDouble(params["frame_h"]) ?? 0,
            width: toDouble(params["width"]),
            x: toDouble(params["x"]),
            y: toDouble(params["y"]),
            nx: toDouble(params["nx"]),
            ny: toDouble(params["ny"]),
            bg: (params["bg"] as? Bool) ?? true
        )
    }

    private static func toDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    private func notifyMain(_ block: @escaping (SkydiveSessionDelegate) -> Void) {
        if Thread.isMainThread {
            if let delegate { block(delegate) }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let delegate = self?.delegate else { return }
                block(delegate)
            }
        }
    }
}
