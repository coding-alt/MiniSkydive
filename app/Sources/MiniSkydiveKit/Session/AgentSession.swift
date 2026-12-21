import AppKit
import CoreGraphics
import Foundation

// MARK: - Native in-process port of `skydive_agent/api/skydive_session.py`
//
// Bridges the Swift App shell (ScreenCaptureKit + MicCaptureEngine + Apple/online ASR +
// QuartzActionExecutor + overlay) directly to `SkyDiveRuntime` with no Python/backend process:
//  - Default speech recognition: native Apple `SFSpeechRecognizer` partial/final transcripts
//  - Optional online ASR (`http` / `ws` / `auto`): 24 kHz PCM16 -> lightweight energy VAD ->
//    configured OpenAI-compatible ASR endpoint
//  - Screen frames -> latest frame cache + HistoryStore archive + live/proactive watch triggers
//  - Fast streamed actions -> overlay ink translation, native Quartz execution, `say` replies
//  - Post-action low-thinking reflection -> shared KV-cache multi-turn memory

private let agentSessionVoiceFillers: Set<String> = [
    "嗯", "啊", "呃", "哦", "唉", "喂", "うん", "ん", "あ",
    "uh", "um", "hm", "hmm", "ah", "oh", "okay", "ok", "yeah", "yep", "yes", "no", "can", "too", "p", "a", "i",
]

private let agentSessionIncompletePartialPrefixes: Set<String> = [
    "你好", "你好帮", "你好帮我", "你好帮我把", "你好请", "你好请帮我",
    "帮我", "帮我把", "帮我看", "帮我看看", "请帮我", "请帮我把", "请问", "我说的是", "我说", "我想", "那个", "就是",
]

private let agentSessionCJKLatinRegex = try! NSRegularExpression(pattern: "[A-Za-z0-9\\u4e00-\\u9fff]")
private let agentSessionFillerStripSet = CharacterSet(charactersIn: "。，！？,.!?…~～、 ")
private let agentSessionPartialCleanSet = CharacterSet(charactersIn: "。，！？,.!?…~～、")
private let agentSessionPartialCompactSet = CharacterSet(charactersIn: "。，！？,.!?…~～、").union(.whitespacesAndNewlines)

public enum AgentSessionTextRules {
    /// Port of `_is_voice_filler`: filters empty, common filler words, and short non-CJK/non-Latin
    /// ASR hallucinations (stray Devanagari/Thai/Arabic background-music noise).
    public static func isVoiceFiller(_ text: String) -> Bool {
        let cleaned = text.trimmingCharacters(in: agentSessionFillerStripSet)
        if cleaned.isEmpty { return true }
        if agentSessionVoiceFillers.contains(cleaned.lowercased()) { return true }
        if cleaned.unicodeScalars.count <= 18 {
            let full = NSRange(location: 0, length: (cleaned as NSString).length)
            if agentSessionCJKLatinRegex.firstMatch(in: cleaned, options: [], range: full) == nil {
                return true
            }
        }
        return false
    }

    /// Port of `_is_incomplete_partial_prefix`: bare greetings / lead-ins during mid-speech partial ASR.
    public static func isIncompletePartialPrefix(_ text: String) -> Bool {
        let compact = text.components(separatedBy: agentSessionPartialCompactSet).joined()
        return agentSessionIncompletePartialPrefixes.contains(compact)
    }

    /// `len(partial.strip("。，！？,.!?…~～、 "))` using Unicode scalar count (Python `len`).
    public static func cleanedLength(_ partial: String) -> Int {
        partial.trimmingCharacters(in: agentSessionPartialCleanSet)
            .trimmingCharacters(in: .whitespaces)
            .unicodeScalars.count
    }
}

// MARK: - AgentSession

/// In-process session owning one isolated `SkyDiveRuntime` (memory, history, VAD/ASR, tasks).
public final class AgentSession: @unchecked Sendable {
    public let sessionId: String
    public private(set) var runtime: SkyDiveRuntime!
    /// Session-level events for the UI bridge (label updates, live state, transcripts, task updates, ink).
    public var onEvent: ((EngineEvent) -> Void)?

    private let t0: Double
    private let lock = NSRecursiveLock()
    private let vadLock = NSLock()
    private weak var screenCapture: ScreenCaptureEngine?

    private var currentCfg: AppConfig
    private var localVad: EnergyVAD
    private var modeValue: String

    // Live/ASR state
    private var liveOn: Bool = true
    private var speechActive: Bool = false
    private var typedInChatThisTask: Bool = false
    private var currentGoalText: String = ""

    public static let voiceWakeWords = ["小闪", "miniskydive", "mini skydive", "迷你跳伞"]

    private var voiceWakeRequired: Bool {
        UserDefaults.standard.object(forKey: "ms.voiceWakeRequired") as? Bool ?? true
    }

    /// Strip a leading wake word from a voice transcript. Returns the command remainder,
    /// or nil when the utterance does not address the assistant.
    public static func extractWakeCommand(_ transcript: String) -> String? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        for w in voiceWakeWords {
            guard let r = lower.range(of: w) else { continue }
            // Wake word should be at (or very near) the start of the utterance.
            let prefix = String(lower[..<r.lowerBound]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            if prefix.count > 4 { continue }
            let idx = trimmed.index(trimmed.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.upperBound))
            var rest = String(trimmed[idx...])
            rest = rest.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            return rest
        }
        return nil
    }

    /// Gate a final voice transcript: returns the executable command, or nil if it is ambient
    /// speech without a wake word while wake-word gating is enabled.
    private func gatedVoiceCommand(_ transcript: String, label: String) -> String? {
        guard voiceWakeRequired else { return transcript }
        if let cmd = Self.extractWakeCommand(transcript) {
            return cmd.isEmpty ? nil : cmd
        }
        print("[WAKE] ignored \(label) without wake word: \(transcript)")
        emit("status.note", ["text": "未检测到唤醒词「小闪」，已忽略环境语音"])
        return nil
    }

    func markTypedInChat() {
        lock.lock()
        typedInChatThisTask = true
        lock.unlock()
    }

    /// Returns a user-facing reason when pressing return in a chat window could send a message
    /// that the user did not explicitly ask to send.
    func chatSendSafetyMessage() -> String? {
        lock.lock()
        let typed = typedInChatThisTask
        let goal = currentGoalText
        lock.unlock()
        guard typed else { return nil }
        let lower = goal.lowercased()
        let explicitSendWords = [
            "发送", "发给", "发消息", "发个消息", "发一条", "发条", "发过去", "回消息", "回复", "回他", "回她",
            "告诉", "通知", "传给", "转达", "转账", "发邮件",
            "send", "reply", "message him", "message her", "text him", "text her",
        ]
        if explicitSendWords.contains(where: { lower.contains($0) }) { return nil }
        return "为防止误发，已阻止发送消息。如果确实要发送，请明确说“发送”，例如“给小闪发消息说：…”。"
    }

    func noteSafetyBlock(_ message: String) {
        appendTaskNote(message)
        recordFailureReason(message)
    }

    func abortForSafety(_ message: String) {
        runtime.abortForSafety(message)
    }
    private var utteranceGen: Int = 0
    private var partialASRTask: Task<Void, Never>?
    private var asrTasks: [UUID: Task<Void, Never>] = [:]
    private var asrInFlight: Int = 0
    private var lastPartialText: String = ""
    private var earlyActedCount: Int = 0
    private var earlyAttemptCount: Int = 0
    private var lastEarlyPartialLen: Int = 0

    // Screen watch state
    private var lastWatchAt: Double = 0
    private var consecutiveWatchNoops: Int = 0
    private var lastBgArchiveAt: Double = 0
    private var lastLiveFramePushAt: Double = 0
    private var watchPausedByEscape: Bool = false

    // App frame cache
    private var latestAppFrameValue: ScreenFrame?
    private var latestAppSeq: Int = 0
    private var lastAppFrameAt: Double = 0
    private var appFramesBySeq: [Int: ScreenFrame] = [:]

    // Task records
    private var taskSerial: Int = Int(Date().timeIntervalSince1970)
    private var activeTaskId: String?
    private var tasks: [String: TaskRecord] = [:]
    private var stepFastSaid: Bool = false
    private var hasEmittedInk: Bool = false
    private var utteranceEmittedInk: Bool = false

    // Labels
    private var statusLabel: String = "聆听中"
    private var statusDetail: String?

    // Serial async command queue (mirrors Python's single event loop ordering)
    private let opLock = NSLock()
    private var opTail: Task<Void, Never>?

    // MARK: Init

    public init(
        cfg: AppConfig,
        mode: String = "dry-run",
        screenCapture: ScreenCaptureEngine? = nil,
        runsDir: String? = nil,
        sessionId: String? = nil
    ) {
        var resolved = cfg
        let modeNorm = (mode == "drive" || mode == "background") ? mode : "dry-run"
        resolved.agent.dryRun = (modeNorm == "dry-run")
        if resolved.agent.dryRun { resolved.agent.allowSlowBash = false }
        // The App streams ScreenCaptureKit frames into the runtime, matching Python
        // `SkydiveAppSession.__init__` (`cfg.agent.auto_capture_screen = False`).
        resolved.agent.autoCaptureScreen = false
        if let runsDir, !runsDir.isEmpty { resolved.context.runsDir = runsDir }

        let sid = sessionId ?? {
            let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            return "s_" + String(hex.prefix(16))
        }()
        self.sessionId = sid
        self.t0 = ProcessInfo.processInfo.systemUptime
        self.currentCfg = resolved
        self.localVad = EnergyVAD(cfg: resolved.vad)
        self.modeValue = modeNorm
        self.screenCapture = screenCapture

        let history = HistoryStore(runsDir: resolved.context.runsDir, sessionId: sid)
        let executor = SessionActionExecutor(session: self)
        let runtime = SkyDiveRuntime(
            cfg: resolved,
            history: history,
            executor: executor,
            frameProvider: { [weak self] seq in
                guard let self else { return nil }
                return self.provideLatestFrame(seq: seq)
            },
            freshFrameProvider: { [weak self] seq in
                guard let self else { return nil }
                return await self.captureFreshFrame(seq: seq)
            }
        )
        self.runtime = runtime
        runtime.displayBoundsProvider = { [weak self] in
            self?.activeDisplayBounds ?? QuartzActionExecutor.logicalDisplayBounds()
        }
        runtime.onEvent = { [weak self] ev in
            self?.handleRuntimeEvent(ev)
        }
    }

    // MARK: Snapshots

    private func nowTs() -> Double {
        let v = (ProcessInfo.processInfo.systemUptime - t0) * 1_000_000
        return v.rounded() / 1_000_000
    }

    public var mode: String {
        lock.lock(); defer { lock.unlock() }
        return modeValue
    }

    public var coordSpace: String {
        lock.lock(); defer { lock.unlock() }
        return currentCfg.agent.coordSpace
    }

    var activeDisplayBounds: CGRect {
        guard let cap = screenCapture else { return QuartzActionExecutor.logicalDisplayBounds() }
        let b = cap.activeDisplayBounds
        return b.width > 0 && b.height > 0 ? b : QuartzActionExecutor.logicalDisplayBounds()
    }

    public var latestAppFrame: ScreenFrame? {
        lock.lock(); defer { lock.unlock() }
        return latestAppFrameValue
    }

    private var cfgSnapshot: AppConfig {
        lock.lock(); defer { lock.unlock() }
        return currentCfg
    }

    private var behaviorSnapshot: AgentBehaviorConfig {
        lock.lock(); defer { lock.unlock() }
        return currentCfg.agent
    }

    private var asrCfgSnapshot: ASRConfig {
        lock.lock(); defer { lock.unlock() }
        return currentCfg.asr
    }

    private var vadRateSnapshot: Int {
        lock.lock(); defer { lock.unlock() }
        return currentCfg.vad.sampleRate
    }

    private var liveOnSnapshot: Bool {
        lock.lock(); defer { lock.unlock() }
        return liveOn
    }

    private var utteranceGenSnapshot: Int {
        lock.lock(); defer { lock.unlock() }
        return utteranceGen
    }

    private var asrInFlightSnapshot: Int {
        lock.lock(); defer { lock.unlock() }
        return asrInFlight
    }

    private var speechActiveSnapshot: Bool {
        lock.lock(); defer { lock.unlock() }
        return speechActive
    }

    // MARK: Configuration updates

    /// Apply saved runtime settings (LLM + ASR) without rebuilding the runtime.
    public func updateSettings(_ settings: AgentRuntimeSettings, mode: String? = nil) {
        lock.lock()
        if let mode {
            let norm = (mode == "drive" || mode == "background") ? mode : "dry-run"
            modeValue = norm
        }
        let currentMode = modeValue
        lock.unlock()

        var cfg = settings.makeAppConfig()
        cfg.agent.dryRun = (currentMode == "dry-run")
        if cfg.agent.dryRun { cfg.agent.allowSlowBash = false }
        cfg.agent.autoCaptureScreen = false
        applyConfig(cfg)
    }

    public func setASRMode(_ raw: String) {
        let normalized = AgentConfigDefaults.normalizeASRMode(raw)
        var cfg = cfgSnapshot
        guard AgentConfigDefaults.normalizeASRMode(cfg.asr.mode) != normalized else { return }
        cfg.asr.mode = normalized
        applyConfig(cfg)
    }

    public func setDriveMode(_ enabled: Bool) {
        lock.lock()
        modeValue = enabled ? "drive" : "dry-run"
        var cfg = currentCfg
        lock.unlock()
        cfg.agent.dryRun = !enabled
        cfg.agent.allowSlowBash = enabled
        runtime.cfg = cfg
        lock.lock()
        currentCfg = cfg
        lock.unlock()
    }

    private func applyConfig(_ cfg: AppConfig) {
        let oldCfg = cfgSnapshot
        runtime.cfg = cfg
        runtime.llm.cfg = cfg.llm
        let vadChanged = oldCfg.vad != cfg.vad
        let asrChanged = oldCfg.asr != cfg.asr
        lock.lock()
        currentCfg = cfg
        if vadChanged { localVad = EnergyVAD(cfg: cfg.vad) }
        if asrChanged {
            utteranceGen += 1
            speechActive = false
            lastPartialText = ""
        }
        lock.unlock()
        if asrChanged {
            cancelPartialASR()
            cancelASRTasks()
            resetVAD()
        }
    }

    // MARK: Event emission / labels

    func emit(_ type: String, _ data: [String: Any] = [:]) {
        lock.lock()
        if type == "ink.draw" {
            let isDraw = (data["shape"] as? String) != "clear"
            hasEmittedInk = isDraw
            utteranceEmittedInk = isDraw
        }
        let cb = onEvent
        let ev = EngineEvent(type: type, data: data, ts: nowTs())
        lock.unlock()
        cb?(ev)
    }

    func setLabel(_ label: String, detail: String? = nil, force: Bool = false) {
        lock.lock()
        let changed = force || (label != statusLabel || detail != statusDetail)
        if changed {
            statusLabel = label
            statusDetail = detail
        }
        lock.unlock()
        guard changed else { return }
        var d: [String: Any] = ["label": label]
        if let detail, !detail.isEmpty { d["detail"] = detail }
        emit("computer.label.updated", d)
    }

    private func emitTaskUpdated(_ rec: TaskRecord) {
        var payload: [String: Any] = [
            "task_id": rec.id,
            "title": rec.title,
            "state": rec.state,
            "notes": rec.notes,
        ]
        if let reply = rec.reply, !reply.isEmpty { payload["reply"] = reply }
        if let reason = rec.failureReason, !reason.isEmpty { payload["failure_reason"] = reason }
        if let snap = rec.snapshotPath, !snap.isEmpty { payload["snapshot_path"] = snap }
        emit("task.updated", payload)
    }

    /// Record the latest user-facing reply on the active task so it is visible in history.
    func noteReplyDelivered(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        var updated: TaskRecord?
        if let aid = activeTaskId, var rec = tasks[aid] {
            rec.reply = trimmed
            rec.updatedAt = Date()
            tasks[aid] = rec
            updated = rec
        }
        lock.unlock()
        if let updated { emitTaskUpdated(updated) }
    }

    /// Record why the active task did not complete successfully.
    private func recordFailureReason(_ reason: String) {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        var updated: TaskRecord?
        if let aid = activeTaskId, var rec = tasks[aid] {
            if rec.failureReason == nil {
                rec.failureReason = trimmed
                rec.updatedAt = Date()
                tasks[aid] = rec
                updated = rec
            }
        }
        lock.unlock()
        if let updated { emitTaskUpdated(updated) }
    }

    /// Save a JPEG of the latest screen frame as evidence of the finished task's result.
    private func captureCompletionSnapshot() {
        guard let frame = runtime.latestFrame, !frame.jpegBytes.isEmpty else { return }
        lock.lock()
        let tid = activeTaskId
        lock.unlock()
        guard let tid else { return }
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let dir = support
            .appendingPathComponent("MiniSkydive", isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = "task-\(tid)-\(UUID().uuidString.prefix(8)).jpg"
            let url = dir.appendingPathComponent(name)
            try frame.jpegBytes.write(to: url, options: .atomic)
            lock.lock()
            var updated: TaskRecord?
            if var rec = tasks[tid] {
                rec.snapshotPath = url.path
                rec.updatedAt = Date()
                tasks[tid] = rec
                updated = rec
            }
            lock.unlock()
            if let updated { emitTaskUpdated(updated) }
        } catch {
            print("[SNAPSHOT] failed to save task snapshot: \(error)")
        }
    }

    func markFastSaid() {
        lock.lock(); stepFastSaid = true; lock.unlock()
    }

    /// Ensure the user always sees a result even when the model ends with only
    /// `done "summary"` (no preceding `say`). Delivers the summary as a reply bubble once.
    func handleDoneSummary(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        let alreadySaid = stepFastSaid
        lock.unlock()
        guard !alreadySaid else { return }
        print("[DONE-SUMMARY] \(trimmed)")
        markFastSaid()
        noteReplyDelivered(trimmed)
        emit("say", ["text": trimmed])
        appendTaskNote(trimmed)
    }

    func appendTaskNote(_ note: String) {
        lock.lock()
        if let aid = activeTaskId, var rec = tasks[aid] {
            rec.notes.append(note)
            tasks[aid] = rec
        }
        lock.unlock()
    }

    private func closeActiveTasks(finalState: String = "stopped") {
        var toEmit: [TaskRecord] = []
        lock.lock()
        var closedIds: Set<String> = []
        if let aid = activeTaskId, var rec = tasks[aid], rec.state == "active" {
            rec.state = finalState
            tasks[aid] = rec
            toEmit.append(rec)
            closedIds.insert(aid)
        }
        for (tid, rec) in tasks {
            if !closedIds.contains(tid) && rec.state == "active" {
                var r = rec
                r.state = finalState
                tasks[tid] = r
                toEmit.append(r)
            }
        }
        activeTaskId = nil
        lock.unlock()
        for rec in toEmit { emitTaskUpdated(rec) }
    }

    // MARK: Serialized command queue

    private func enqueueOperation(_ op: @escaping @Sendable () async -> Void) {
        opLock.lock()
        let prev = opTail
        let task = Task { [weak self] in
            await prev?.value
            guard self != nil else { return }
            await op()
        }
        opTail = task
        opLock.unlock()
    }

    private func runSerialized(_ op: @escaping @Sendable () async -> Void) async {
        opLock.lock()
        let prev = opTail
        let task = Task { [weak self] in
            await prev?.value
            guard self != nil else { return }
            await op()
        }
        opTail = task
        opLock.unlock()
        await task.value
    }

    // MARK: Runtime event handling (port of `_on_runtime_event`)

    private func handleRuntimeEvent(_ ev: EngineEvent) {
        let d = ev.data
        let rtState = runtime.rawState
        let isRuntimeIdle = runtime.isIdle
        lock.lock()
        defer { lock.unlock() }

        switch ev.type {
        case "task.started":
            stepFastSaid = false
            typedInChatThisTask = false
            currentGoalText = (d["goal"] as? String) ?? currentGoalText
            if (d["source"] as? String) == "screen_watch" {
                taskSerial += 1
                let tid = String(taskSerial)
                activeTaskId = tid
                let goal = (d["goal"] as? String) ?? ""
                let title = goal.isEmpty ? "主动协助" : goal
                let rec = TaskRecord(id: tid, title: title, state: "active", notes: [])
                tasks[tid] = rec
                emitTaskUpdated(rec)
            }
            lock.unlock()
            setLabel("工作中", detail: "动作")
            lock.lock()

        case "action.emit":
            let verb = ((d["verb"] as? String) ?? "").lowercased()
            print("[FAST step=\(d["step"] ?? "")] \(d["raw"] ?? "")")
            if rtState == "watching" {
                if verb == "noop" {
                    consecutiveWatchNoops += 1
                } else {
                    consecutiveWatchNoops = 0
                }
            }
            if verb != "noop" {
                lock.unlock()
                setLabel("工作中", detail: "动作")
                lock.lock()
            }

        case "reflection.started":
            lock.unlock()
            setLabel("工作中", detail: "规划")
            lock.lock()

        case "history.recalling":
            lock.unlock()
            setLabel("工作中", detail: "搜索")
            lock.lock()

        case "history.recalled":
            let range = d["range"] ?? ""
            let attached = d["attached_frames"] ?? 0
            print("[RECALL step=\(d["step"] ?? "")] range=\(range) lines=\(d["matched_lines"] ?? 0) frames=\(attached)")
            appendTaskNote("记忆回溯（\(range)，附 \(attached) 帧）")
            lock.unlock()
            setLabel("工作中", detail: "规划")
            lock.lock()

        case "bash.started":
            lock.unlock()
            setLabel("工作中", detail: "工具")
            lock.lock()

        case "bash.result":
            let command = (d["command"] as? String) ?? ""
            let head = String(command.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init)?.prefix(60) ?? "")
            print("[BASH step=\(d["step"] ?? "")] rc=\(d["exit_code"] ?? 0) \(d["elapsed_ms"] ?? 0)ms cmd=\(head)")
            appendTaskNote("终端命令（rc=\(d["exit_code"] ?? 0)）：\(head)")
            lock.unlock()
            setLabel("工作中", detail: "规划")
            lock.lock()

        case "reflection.json":
            let dec = (d["decision"] as? [String: Any]) ?? [:]
            let plan = ((dec["next_action_plan"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let done = (dec["task_completed"] as? Bool) ?? false
            let cont = (dec["should_continue"] as? Bool) ?? false
            print("[REFLECT step=\(d["step"] ?? "")] \(d["elapsed_ms"] ?? 0)ms done=\(done) cont=\(cont) plan=\(String(plan.prefix(100)))")
            if !plan.isEmpty { appendTaskNote(plan) }
            stepFastSaid = false
            if cont && !done {
                lock.unlock()
                setLabel("工作中", detail: "动作")
                lock.lock()
            }

        case "assistant.reply":
            // Fallback reply channel from the runtime (completion summary / incomplete status).
            // Normal `say` commands already emit `say` directly, so this never duplicates them.
            let text = ((d["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                print("[REPLY] \(text)")
                markFastSaid()
                noteReplyDelivered(text)
                appendTaskNote(text)
                emit("say", ["text": text])
            }

        case "task.completed":
            let status = (d["status"] as? String) ?? "completed"
            if status == "early_acted" || status == "early_noop" {
                if rtState != "running" && asrInFlight == 0 && !speechActive {
                    let label = liveOn ? "聆听中" : "空闲"
                    lock.unlock()
                    setLabel(label)
                    lock.lock()
                }
                return
            }
            if status != "completed" && status != "error" {
                let reason: String
                switch status {
                case "paused": reason = "任务暂停，尚未完成"
                case "max_steps": reason = "达到单次步数上限，尚未完成"
                default: reason = "未完成（\(status)）"
                }
                recordFailureReason(reason)
            }
            captureCompletionSnapshot()
            let finalState = (status == "completed") ? "done" : "stopped"
            closeActiveTasks(finalState: finalState)
            let label = liveOn ? "聆听中" : "空闲"
            lock.unlock()
            setLabel(label)
            lock.lock()

        case "task.stopped":
            let reason = (d["reason"] as? String) ?? ""
            if !reason.hasPrefix("nack:") && reason != "superseded_by_new_input" && reason != "superseded_by_partial_speech" {
                recordFailureReason("已停止：\(reason)")
            }
            closeActiveTasks(finalState: "stopped")
            if reason != "superseded_by_new_input" && reason != "superseded_by_partial_speech" {
                let label = liveOn ? "聆听中" : "已暂停"
                lock.unlock()
                setLabel(label)
                lock.lock()
            }

        case "error":
            let stage = (d["stage"] as? String) ?? "runtime"
            let msg = String(((d["message"] as? String) ?? "Unknown error").prefix(200))
            print("[ERROR] \(stage): \(msg)")
            recordFailureReason("错误：\(msg)")
            lock.unlock()
            emit("error", ["code": stage, "message": msg])
            if d["goal"] != nil || isRuntimeIdle {
                lock.lock()
                captureCompletionSnapshot()
                closeActiveTasks(finalState: "stopped")
                let label = liveOn ? "聆听中" : "空闲"
                lock.unlock()
                setLabel(label)
                lock.lock()
            }

        default:
            break
        }
    }

    // MARK: Task lifecycle (port of `_start_task`)

    private func startTask(_ text: String, source: String) async {
        let goal = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return }

        lock.lock()
        watchPausedByEscape = false
        consecutiveWatchNoops = 0
        lock.unlock()

        // If an early-action preparatory step from THIS utterance is nearly done, let it land
        // cleanly (up to 0.6s) so its newly opened app/frame is ready for the final utterance.
        if runtime.rawState == "early_acting" {
            let deadline = Date().addingTimeInterval(0.6)
            while runtime.rawState == "early_acting" && Date() < deadline && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
        }

        // Stop any previous active task/watch FIRST so its `task.stopped` closes the OLD task_id.
        if !runtime.isIdle {
            await runtime.stopCurrent(reason: "superseded_by_new_input")
        }
        closeActiveTasks(finalState: "stopped")

        // Never wipe ink that was JUST drawn mid-speech during this exact same voice utterance.
        lock.lock()
        let keepUtteranceInk = (source == "voice" && utteranceEmittedInk)
        let emittedInk = hasEmittedInk
        lock.unlock()
        let instantClear = ActionParser.matchInstantClear(goal)
        if emittedInk && !keepUtteranceInk && instantClear == nil {
            emit("ink.draw", ["shape": "clear", "params": [:]])
        }
        lock.lock()
        utteranceEmittedInk = false
        lock.unlock()

        // Wait briefly for the first ScreenCaptureKit frame in dry-run when none has arrived yet.
        if latestAppFrame == nil && cfgSnapshot.agent.dryRun && instantClear == nil {
            let deadline = Date().addingTimeInterval(0.4)
            while latestAppFrame == nil && Date() < deadline && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
        }

        lock.lock()
        taskSerial += 1
        let tid = String(taskSerial)
        activeTaskId = tid
        typedInChatThisTask = false
        currentGoalText = goal
        let rec = TaskRecord(id: tid, title: goal, state: "active", notes: [])
        tasks[tid] = rec
        lock.unlock()
        emitTaskUpdated(rec)
        setLabel("工作中", detail: "动作")
        _ = await runtime.submitText(goal, source: source, wait: false)
    }

    // MARK: Public commands

    public func handleText(_ text: String, source: String = "text") {
        enqueueOperation { [weak self] in
            guard let self else { return }
            await self.startTask(text, source: source)
        }
    }

    public func handleTaskAction(_ type: String, taskId: String, title: String? = nil) async {
        await runSerialized { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let rec = self.tasks[taskId]
            self.lock.unlock()
            let fallbackTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard rec != nil || (type == "task.activate" && !fallbackTitle.isEmpty) else { return }
            await self.runtime.stopCurrent(reason: type)
            if type == "task.activate" {
                await self.startTask(rec?.title ?? fallbackTitle, source: "task_reactivate")
            } else if var updated = rec {
                updated.state = (type == "task.dismiss") ? "stopped" : "done"
                updated.updatedAt = Date()
                self.lock.lock()
                self.tasks[taskId] = updated
                self.lock.unlock()
                self.emitTaskUpdated(updated)
            }
        }
    }

    public func handleStop(scope: String) async {
        await runSerialized { [weak self] in
            guard let self else { return }
            self.runtime.setSoftPause(false)
            await self.runtime.stopCurrent(reason: "nack:\(scope)")
            self.closeActiveTasks(finalState: "stopped")
            if scope == "escape" {
                self.lock.lock()
                self.watchPausedByEscape = true
                self.speechActive = false
                let wasLive = self.liveOn
                if wasLive { self.liveOn = false }
                self.lock.unlock()
                if wasLive {
                    self.resetVAD()
                    self.emit("live.state", ["on": false])
                }
                self.setLabel("已暂停")
            } else {
                let label = self.liveOnSnapshot ? "聆听中" : "空闲"
                self.setLabel(label)
            }
        }
    }

    // MARK: Live / ASR control

    public func handleLiveStart() {
        lock.lock()
        liveOn = true
        watchPausedByEscape = false
        speechActive = false
        let cfg = currentCfg
        lock.unlock()
        resetVAD()
        let provider: String
        if AgentASR.effectiveMode(cfg.asr) == "apple" {
            provider = "skydive:apple-speech"
        } else {
            let modelTail = cfg.asr.model.split(separator: "/").last.map(String.init) ?? cfg.asr.model
            provider = "skydive:\(cfg.vad.backend)+\(modelTail)"
        }
        emit("live.state", ["on": true, "provider": provider, "fps": 1.0])
        // Force the label event: the initial in-memory label is already "聆听中",
        // but the UI still needs this event to enter the listening state badge.
        setLabel("聆听中", force: true)
    }

    /// Initialize a freshly-created session in the paused (live OFF) state without emitting events.
    public func handleInitialLiveOff() {
        lock.lock()
        liveOn = false
        speechActive = false
        utteranceGen += 1
        utteranceEmittedInk = false
        lock.unlock()
        resetVAD()
        setLabel("空闲")
    }

    public func enqueueLiveStop() {
        enqueueOperation { [weak self] in
            guard let self else { return }
            await self.handleLiveStop()
        }
    }

    public func handleLiveStop() async {
        lock.lock()
        liveOn = false
        speechActive = false
        utteranceGen += 1
        lock.unlock()
        cancelPartialASR()
        resetVAD()
        cancelASRTasks()
        runtime.setSoftPause(false)
        if runtime.rawState != "idle" {
            await runtime.stopCurrent(reason: "live_stop")
        }
        emit("live.state", ["on": false])
        setLabel("空闲")
    }

    // MARK: Apple Speech Framework external transcripts (port of `_handle_external_transcript`)

    public func handleExternalTranscript(_ text: String, final: Bool) {
        guard liveOnSnapshot else { return }
        let transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if !final {
            if transcript.isEmpty || AgentSessionTextRules.isVoiceFiller(transcript) { return }
            lock.lock()
            let wasInactive = !speechActive
            if wasInactive {
                speechActive = true
                lastPartialText = ""
                earlyActedCount = 0
                earlyAttemptCount = 0
                lastEarlyPartialLen = 0
                utteranceEmittedInk = false
            }
            lock.unlock()
            if wasInactive {
                cancelPartialASR()
                let st = runtime.rawState
                if st == "running" || st == "watching" {
                    runtime.setSoftPause(true)
                }
                emit("live.activity", ["who": "user", "active": true])
                setLabel("聆听中")
            }
            lock.lock()
            let duplicate = (transcript == lastPartialText)
            if !duplicate { lastPartialText = transcript }
            lock.unlock()
            if duplicate { return }
            print("[ASR PARTIAL] apple -> \(transcript)")
            emit("live.transcript", ["role": "user", "text": transcript, "final": false])
            maybeEarlyAction(transcript)
            return
        }

        lock.lock()
        let wasActive = speechActive
        speechActive = false
        lastPartialText = ""
        lock.unlock()
        if wasActive {
            emit("live.activity", ["who": "user", "active": false])
        }
        runtime.setSoftPause(false)
        if transcript.isEmpty || AgentSessionTextRules.isVoiceFiller(transcript) {
            if !transcript.isEmpty { print("[ASR] Ignored filler noise: \(transcript)") }
            runtime.setSoftPause(false)
            setLabel(liveOnSnapshot ? "聆听中" : "空闲")
            return
        }
        print("[ASR] apple -> \(transcript)")
        emit("live.transcript", ["role": "user", "text": transcript, "final": true])
        guard let gated = gatedVoiceCommand(transcript, label: "apple") else { return }
        enqueueOperation { [weak self] in
            guard let self else { return }
            await self.startTask(gated, source: "voice")
        }
    }

    // MARK: Online ASR (port of binary PCM handling)

    public func handleAudioChunk(_ pcm24k: Data) {
        guard liveOnSnapshot else { return }
        let cfg = cfgSnapshot
        guard AgentASR.effectiveMode(cfg.asr) != "apple" else { return }
        let targetRate = cfg.vad.sampleRate
        let pcm = AgentAudioMath.resamplePCM16(pcm24k, srcRate: 24000, dstRate: targetRate)
        guard !pcm.isEmpty else { return }
        let events = feedVAD(pcm)
        for ev in events {
            switch ev.kind {
            case .speechStart:
                lock.lock()
                utteranceGen += 1
                lastPartialText = ""
                earlyActedCount = 0
                earlyAttemptCount = 0
                lastEarlyPartialLen = 0
                utteranceEmittedInk = false
                let gen = utteranceGen
                lock.unlock()
                cancelPartialASR()
                print("[VAD] speech_start prob=\(ev.speechProb ?? 0)")
                let st = runtime.rawState
                if st == "running" || st == "watching" {
                    runtime.setSoftPause(true)
                }
                emit("live.activity", ["who": "user", "active": true])
                setLabel("聆听中")
                _ = gen

            case .speechPartial:
                spawnPartialASRJob(ev.pcm, gen: utteranceGenSnapshot)

            case .speechEnd:
                lock.lock()
                utteranceGen += 1
                lock.unlock()
                cancelPartialASR()
                print("[VAD] speech_end duration=\(String(format: "%.0f", ev.durationMs))ms bytes=\(ev.pcm.count)")
                emit("live.activity", ["who": "user", "active": false])
                spawnASRJob(ev.pcm)

            case .speechChunk:
                break
            }
        }
    }

    private func spawnPartialASRJob(_ pcm: Data, gen: Int) {
        lock.lock()
        if let existing = partialASRTask, !existing.isCancelled {
            lock.unlock()
            return
        }
        lock.unlock()

        let cfg = asrCfgSnapshot
        let rate = vadRateSnapshot
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.partialASRTask = nil
                self.lock.unlock()
            }
            do {
                let ev = try await AgentASR.transcribe(pcm, rate: rate, cfg: cfg)
                guard !Task.isCancelled else { return }
                guard gen == self.utteranceGenSnapshot, self.vadInSpeech else { return }
                let partial = ev.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if partial.isEmpty || AgentSessionTextRules.isVoiceFiller(partial) || partial == self.lastPartialTextSnapshot { return }
                self.lock.lock()
                self.lastPartialText = partial
                self.lock.unlock()
                print("[ASR PARTIAL] \(String(format: "%.0f", ev.elapsedMs))ms -> \(partial)")
                self.emit("live.transcript", ["role": "user", "text": partial, "final": false])
                self.maybeEarlyAction(partial)
            } catch is CancellationError {
                return
            } catch {
                print("[ASR PARTIAL WARN] \(error)")
            }
        }
        lock.lock()
        partialASRTask = task
        lock.unlock()
    }

    private var lastPartialTextSnapshot: String {
        lock.lock(); defer { lock.unlock() }
        return lastPartialText
    }

    private func spawnASRJob(_ pcm: Data) {
        let cfg = asrCfgSnapshot
        let rate = vadRateSnapshot
        let id = UUID()
        lock.lock()
        asrInFlight += 1
        lock.unlock()
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.asrInFlight = max(0, self.asrInFlight - 1)
                self.asrTasks.removeValue(forKey: id)
                self.lock.unlock()
            }
            do {
                let ev = try await AgentASR.transcribe(pcm, rate: rate, cfg: cfg)
                let transcript = ev.text.trimmingCharacters(in: .whitespacesAndNewlines)
                print("[ASR] \(String(format: "%.0f", ev.elapsedMs))ms -> \(transcript)")
                if !transcript.isEmpty && !AgentSessionTextRules.isVoiceFiller(transcript) {
                    self.emit("live.transcript", ["role": "user", "text": transcript, "final": true])
                    let gated = self.gatedVoiceCommand(transcript, label: "online")
                    if let gated {
                        await self.runSerialized { [weak self] in
                            guard let self else { return }
                            await self.startTask(gated, source: "voice")
                        }
                    }
                } else {
                    if !transcript.isEmpty { print("[ASR] Ignored filler noise: \(transcript)") }
                    self.runtime.setSoftPause(false)
                    self.setLabel(self.liveOnSnapshot ? "聆听中" : "空闲")
                }
            } catch is CancellationError {
                return
            } catch {
                self.runtime.setSoftPause(false)
                print("[ASR ERROR] \(error)")
                let msg = String(String(describing: error).prefix(100))
                self.emit("error", ["code": "audio", "message": "语音转文字暂不可用，请稍后重试。"])
                self.setLabel(self.liveOnSnapshot ? "聆听中" : "空闲")
            }
        }
        lock.lock()
        asrTasks[id] = task
        lock.unlock()
    }

    private func cancelPartialASR() {
        lock.lock()
        let t = partialASRTask
        partialASRTask = nil
        lock.unlock()
        if let t, !t.isCancelled { t.cancel() }
    }

    private func cancelASRTasks() {
        lock.lock()
        let list = Array(asrTasks.values)
        asrTasks.removeAll()
        lock.unlock()
        for t in list where !t.isCancelled { t.cancel() }
    }

    /// Reset speech activity/soft-pause after a recognizer or microphone error so the
    /// assistant never stays stuck in "listening" or keeps a task paused forever.
    public func clearSpeechStateAfterError() {
        lock.lock()
        let wasActive = speechActive
        speechActive = false
        lastPartialText = ""
        lock.unlock()
        runtime.setSoftPause(false)
        if wasActive {
            emit("live.activity", ["who": "user", "active": false])
        }
        setLabel(liveOnSnapshot ? "聆听中" : "空闲")
    }

    // MARK: Early partial action (port of `_maybe_early_action`)

    private func maybeEarlyAction(_ partial: String) {
        let ag = behaviorSnapshot
        guard ag.earlyActionOnPartial else { return }
        if voiceWakeRequired, Self.extractWakeCommand(partial) == nil { return }
        let cleanedLen = AgentSessionTextRules.cleanedLength(partial)
        let hasInstant = ActionParser.matchInstantPartialPrep(partial) != nil

        lock.lock()
        let attemptCount = earlyAttemptCount
        let actedCount = earlyActedCount
        let lastLen = lastEarlyPartialLen
        var shouldFire = false
        let endsSentence = partial.hasSuffix("。") || partial.hasSuffix("！") || partial.hasSuffix("？")
            || partial.hasSuffix(".") || partial.hasSuffix("!") || partial.hasSuffix("?")
        if hasInstant {
            // Deterministic reversible prep (open app/site, clear overlay): safe mid-sentence.
            shouldFire = actedCount < ag.earlyActionMaxPerUtterance
        } else if ag.earlyActionOnPartial, endsSentence,
                  !AgentSessionTextRules.isIncompletePartialPrefix(partial) {
            // LLM speculation only for a complete-sounding sentence and at most once per utterance.
            let minChars = max(ag.earlyActionMinChars, 10)
            if cleanedLen >= minChars && actedCount == 0 && attemptCount == 0 {
                shouldFire = true
            }
        }
        if shouldFire {
            earlyAttemptCount += 1
            lastEarlyPartialLen = cleanedLen
        }
        lock.unlock()
        guard shouldFire else { return }

        if runtime.rawState == "running" {
            runtime.pushLiveStreamUpdate(frame: latestAppFrame, speech: partial)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let res = await self.runtime.submitPartialSpeech(partial, source: "voice", wait: false)
                let status = (res["status"] as? String) ?? ""
                if status == "early_acted" || status == "early_started" {
                    self.lock.lock()
                    self.earlyActedCount += 1
                    let count = self.earlyActedCount
                    self.lock.unlock()
                    print("[EARLY ACTION] Speculative step #\(count) (\(status)) on partial: \(partial)")
                }
            } catch {
                print("[EARLY ACTION WARN] \(error)")
            }
        }
    }

    // MARK: VAD helpers

    private func feedVAD(_ pcm: Data) -> [AgentVADEvent] {
        vadLock.lock()
        defer { vadLock.unlock() }
        return localVad.feed(pcm)
    }

    private func resetVAD() {
        vadLock.lock()
        localVad.reset()
        vadLock.unlock()
    }

    private var vadInSpeech: Bool {
        vadLock.lock()
        defer { vadLock.unlock() }
        return localVad.inSpeech
    }

    // MARK: App frames

    public func ingestAppFrame(_ jpegData: Data, meta: CapturedFrameMeta) {
        let frame = ScreenFrame(
            jpegBytes: jpegData,
            width: meta.width,
            height: meta.height,
            seq: Int(meta.sequence),
            ts: Date().timeIntervalSince1970,
            mimeType: "image/jpeg"
        )
        lock.lock()
        appFramesBySeq[frame.seq] = frame
        if appFramesBySeq.count > 64 {
            let sorted = appFramesBySeq.keys.sorted()
            for old in sorted.prefix(sorted.count - 64) {
                appFramesBySeq.removeValue(forKey: old)
            }
        }
        if frame.seq >= latestAppSeq {
            latestAppSeq = frame.seq
            latestAppFrameValue = frame
            lastAppFrameAt = ProcessInfo.processInfo.systemUptime
        }
        lock.unlock()
    }

    /// Port of `_provide_latest_frame`: downscale the latest App frame (or local Quartz capture).
    private func provideLatestFrame(seq: Int) -> ScreenFrame? {
        let ag = behaviorSnapshot
        let maxEdge = max(640, ag.watchMaxEdge)
        if let latest = latestAppFrame {
            let compact = FrameImageTools.downscaleFrame(latest, maxEdge: maxEdge)
            return ScreenFrame(
                jpegBytes: compact.jpegBytes,
                width: compact.width,
                height: compact.height,
                seq: seq,
                ts: compact.ts,
                mimeType: compact.mimeType
            )
        }
        if !ag.dryRun {
            if let f = FrameImageTools.captureMainDisplay(
                maxEdge: maxEdge,
                jpegQuality: ag.jpegQuality,
                seq: seq
            ) {
                return f
            }
        }
        return Self.syntheticFrame(seq: seq)
    }

    /// Port of `_capture_fresh_frame`: pull an on-demand screenshot from ScreenCaptureKit.
    private func captureFreshFrame(seq: Int) async -> ScreenFrame? {
        if cfgSnapshot.agent.dryRun { return nil }
        guard let cap = screenCapture else { return nil }
        guard let (data, meta) = await cap.captureFreshFrame() else { return nil }
        return ScreenFrame(
            jpegBytes: data,
            width: meta.width,
            height: meta.height,
            seq: seq,
            mimeType: "image/jpeg"
        )
    }

    private static func syntheticFrame(seq: Int) -> ScreenFrame {
        let w = 896
        let h = 560
        let cs = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.setFillColor(CGColor(red: 24.0 / 255.0, green: 28.0 / 255.0, blue: 36.0 / 255.0, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if let img = ctx.makeImage(), let data = FrameImageTools.encodeJPEG(img, quality: 0.6) {
                return ScreenFrame(jpegBytes: data, width: w, height: h, seq: seq, mimeType: "image/jpeg")
            }
        }
        return ScreenFrame(jpegBytes: Data(), width: w, height: h, seq: seq, mimeType: "image/jpeg")
    }

    // MARK: Screen watch (port of `_maybe_trigger_screen_watch`)

    public func maybeTriggerScreenWatch(meta: [String: Any]) {
        enqueueOperation { [weak self] in
            guard let self else { return }
            await self.triggerScreenWatch(meta: meta)
        }
    }

    private func triggerScreenWatch(meta: [String: Any]) async {
        guard let watchFrame = latestAppFrame else { return }
        let ratio: Double
        if let explicit = Self.asDouble(meta["change_ratio"]) {
            ratio = max(0.0, min(1.0, explicit))
            if ratio <= 0.0 { return }
        } else {
            guard let rect = Self.asIntArray(meta["changed_rect"]), rect.count == 4 else { return }
            let w = Self.asInt(meta["width"]) ?? watchFrame.width
            let h = Self.asInt(meta["height"]) ?? watchFrame.height
            if w <= 0 || h <= 0 { return }
            let cw = max(0, rect[2])
            let ch = max(0, rect[3])
            ratio = Double(cw * ch) / Double(w * h)
        }
        let now = ProcessInfo.processInfo.systemUptime
        let ag = behaviorSnapshot

        // Active task: stream changed live frames at fast cadence into wait wakeup.
        if !runtime.isIdle {
            if ratio < ag.activeStreamMinChangeRatio { return }
            if (now - lastLiveFramePushAt) < ag.activeStreamMinIntervalS { return }
            lastLiveFramePushAt = now
            runtime.pushLiveStreamUpdate(frame: watchFrame, changeRatio: ratio)
            return
        }

        // Idle proactive screen watch: only when Live is ON and not paused by Esc.
        guard ag.proactiveScreenWatch, liveOnSnapshot, !watchPausedByEscape else { return }
        // Let the desktop settle right after launch/reset before spending an LLM call on it.
        if (now - t0) < 3.0 { return }

        // Adaptive idle backoff + silent zero-LLM history archiving after repeated noops.
        if consecutiveWatchNoops >= 6 {
            if ratio >= 0.18 && (now - lastBgArchiveAt) >= 5.0 {
                lastBgArchiveAt = now
                runtime.storeBackgroundFrame(watchFrame)
            }
            return
        }

        let effMinRatio = consecutiveWatchNoops >= 3 ? max(ag.watchMinChangeRatio, 0.15) : ag.watchMinChangeRatio
        let effMinInterval = consecutiveWatchNoops >= 3 ? max(ag.watchMinIntervalS, 6.0) : ag.watchMinIntervalS
        if ratio < effMinRatio { return }
        if (now - lastWatchAt) < effMinInterval { return }

        // While the user is speaking (ASR in flight), partial speech already carries live frames.
        if vadInSpeech || speechActiveSnapshot || asrInFlightSnapshot > 0 { return }

        let lastAction = runtime.lastActionFinishedAt
        if lastAction > 0 && (now - lastAction) < ag.watchPostActionCooldownS { return }

        let seqNum = Self.asInt(meta["seq"]) ?? latestAppSeq
        _ = seqNum
        lastWatchAt = now
        print("[WATCH] Screen changed \(String(format: "%.1f", ratio * 100))% -> fast check")
        _ = await runtime.submitScreenWatch(frame: watchFrame, changeRatio: ratio, wait: false)
    }

    // MARK: Shutdown

    public func shutdown() async {
        lock.lock()
        utteranceGen += 1
        speechActive = false
        lock.unlock()
        cancelPartialASR()
        cancelASRTasks()
        resetVAD()
        await runtime.aclose()
    }

    // MARK: Scalars

    static func asDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let f = value as? Float { return Double(f) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    static func asInt(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let d = value as? Double { return Int(d) }
        return nil
    }

    static func asIntArray(_ value: Any?) -> [Int]? {
        if let a = value as? [Int] { return a }
        if let a = value as? [Any] { return a.compactMap { asInt($0) } }
        if let a = value as? [Double] { return a.map { Int($0) } }
        return nil
    }

    static func roundTo(_ v: Double, _ places: Int) -> Double {
        let p = pow(10.0, Double(places))
        return (v * p).rounded(.toNearestOrEven) / p
    }

    // MARK: Ink & command helpers (ports of `_ink_payload`, `_build_ink_stroke`, `translate_command_to_skydive`)

    private static func frameSize(_ frame: ScreenFrame?) -> (Int, Int) {
        let w = (frame?.width ?? 0) > 0 ? frame!.width : 1470
        let h = (frame?.height ?? 0) > 0 ? frame!.height : 956
        return (w, h)
    }

    private static func pixel(_ value: Double, size: Int, coordSpace: String) -> Int {
        let px = (coordSpace == "pixel") ? value : value / 1000.0 * Double(size - 1)
        let r = px.rounded(.toNearestOrEven)
        return max(0, min(size - 1, Int(r)))
    }

    /// Build the `ink.draw` payload for overlay verbs (`pen|marker|label|caption|clear`).
    func inkPayload(
        _ cmd: ActionCommand,
        frame: ScreenFrame?,
        coordSpace: String,
        modelFrame: ScreenFrame?
    ) -> [String: Any] {
        let shape = cmd.verb.lowercased()
        let args = cmd.args
        var params: [String: Any] = [:]
        var payload: [String: Any] = ["shape": shape]
        if let color = args["color"] as? String {
            payload["color"] = color
        }
        if args["ttl"] != nil {
            payload["ttl_ms"] = cmd.int("ttl")
        }
        if shape == "caption" || shape == "label" {
            params["text"] = cmd.string("text")
        }
        if shape == "clear" || shape == "caption" {
            payload["params"] = params
            return payload
        }

        let (w, h) = Self.frameSize(frame)
        let srcW = (modelFrame?.width ?? 0) > 0 ? modelFrame!.width : w
        let srcH = (modelFrame?.height ?? 0) > 0 ? modelFrame!.height : h
        params["frame_w"] = w
        params["frame_h"] = h

        func scaledPx(_ value: Double, _ size: Int, _ srcSize: Int) -> Int {
            if coordSpace == "pixel" && srcSize != size {
                return Self.pixel(value * (Double(size) / Double(srcSize)), size: size, coordSpace: "pixel")
            }
            return Self.pixel(value, size: size, coordSpace: coordSpace)
        }
        func norm(_ value: Double, _ srcSize: Int) -> Double {
            min(1.0, max(0.0, value / (coordSpace == "pixel" ? Double(srcSize) : 1000.0)))
        }

        if shape == "label" {
            let x = cmd.double("x")
            let y = cmd.double("y")
            params["x"] = scaledPx(x, w, srcW)
            params["y"] = scaledPx(y, h, srcH)
            params["nx"] = norm(x, srcW)
            params["ny"] = norm(y, srcH)
            if let b = args["bg"] as? Bool {
                params["bg"] = b
            } else if let n = args["bg"] as? NSNumber {
                params["bg"] = n.boolValue
            } else {
                params["bg"] = true
            }
        } else {
            let pts = cmd.points("points")
            params["points"] = pts.map { [scaledPx($0[0], w, srcW), scaledPx($0[1], h, srcH)] }
            params["norm_points"] = pts.map { [norm($0[0], srcW), norm($0[1], srcH)] }
            if let width = args["width"] { params["width"] = width }
        }
        payload["params"] = params
        return payload
    }

    /// Build smoothed pixel-space polyline points and semantic brush color for live overlay ink.
    func buildInkStroke(
        _ cmd: ActionCommand,
        frame: ScreenFrame?,
        coordSpace: String,
        modelFrame: ScreenFrame?
    ) -> (points: [[Double]], color: String, frameW: Int, frameH: Int) {
        let (fw, fh) = Self.frameSize(frame)
        let srcW = (modelFrame?.width ?? 0) > 0 ? modelFrame!.width : fw
        let srcH = (modelFrame?.height ?? 0) > 0 ? modelFrame!.height : fh

        func toPx(_ x: Double, _ y: Double) -> (Double, Double) {
            if coordSpace == "pixel" {
                let sx = srcW != fw ? x * (Double(fw) / Double(srcW)) : x
                let sy = srcH != fh ? y * (Double(fh) / Double(srcH)) : y
                return (max(0.0, min(Double(fw), sx)), max(0.0, min(Double(fh), sy)))
            }
            return (
                max(0.0, min(1000.0, x)) / 1000.0 * Double(fw),
                max(0.0, min(1000.0, y)) / 1000.0 * Double(fh)
            )
        }
        func r1(_ v: Double) -> Double { Self.roundTo(v, 1) }
        let a = cmd.args
        let verb = cmd.verb.lowercased()

        if verb == "circle" {
            let (cx, cy) = toPx(cmd.double("cx"), cmd.double("cy"))
            let (rxPt, _) = toPx(cmd.double("cx") + cmd.double("r"), cmd.double("cy"))
            let r = max(2.0, abs(rxPt - cx))
            let segs = max(16, min(72, cmd.int("segments", default: 36)))
            var pts: [[Double]] = []
            for i in 0...segs {
                let th = 2.0 * Double.pi * Double(i) / Double(segs)
                pts.append([r1(cx + r * cos(th)), r1(cy + r * sin(th))])
            }
            return (pts, "gold", fw, fh)
        }

        if verb == "ellipse" {
            let (cx, cy) = toPx(cmd.double("cx"), cmd.double("cy"))
            let (rxPt, _) = toPx(cmd.double("cx") + cmd.double("rx"), cmd.double("cy"))
            let (_, ryPt) = toPx(cmd.double("cx"), cmd.double("cy") + cmd.double("ry"))
            let rx = max(2.0, abs(rxPt - cx))
            let ry = max(2.0, abs(ryPt - cy))
            let rad = cmd.double("angle") * Double.pi / 180.0
            let ca = cos(rad)
            let sa = sin(rad)
            let segs = max(16, min(72, cmd.int("segments", default: 36)))
            var pts: [[Double]] = []
            for i in 0...segs {
                let th = 2.0 * Double.pi * Double(i) / Double(segs)
                let lx = rx * cos(th)
                let ly = ry * sin(th)
                pts.append([r1(cx + lx * ca - ly * sa), r1(cy + lx * sa + ly * ca)])
            }
            let col = (cy > Double(fh) * 0.56 && max(rx, ry) < Double(min(fw, fh)) * 0.11) ? "emerald" : "rose"
            return (pts, col, fw, fh)
        }

        if verb == "stroke" {
            let rawPairs = cmd.points("points").map { toPx($0[0], $0[1]) }
            let rawCG = rawPairs.map { CGPoint(x: $0.0, y: $0.1) }
            let smooth = QuartzActionExecutor.catmullRomSmooth(rawCG)
            let pts = smooth.map { [r1(Double($0.x)), r1(Double($0.y))] }
            var col = "sky"
            if rawPairs.count >= 2, let first = rawPairs.first, let last = rawPairs.last {
                let dx = abs(last.0 - first.0)
                let dy = last.1 - first.1
                col = dy > max(40.0, dx * 1.1) ? "emerald" : "sky"
            }
            return (pts, col, fw, fh)
        }

        _ = a
        return ([], "sky", fw, fh)
    }
}

// MARK: - SessionActionExecutor (port of `_SkydiveWireExecutor`)

final class SessionActionExecutor: AgentActionExecuting, @unchecked Sendable {
    private static let chatBundleIDs: Set<String> = [
        "com.tencent.xinwechat", "com.tencent.qq", "com.tencent.wecom", "com.tencent.we work",
        "com.bytedance.feishu", "com.larksuite.lark", "com.larksuite.feishu", "com.electron.lark",
        "ru.keepcoder.telegram", "net.whatsapp.whatsapp", "com.tinyspeck.slackmacgap",
        "com.hnc.discord", "com.apple.mobilesms", "com.alibaba.dingtalkmac", "com.tencent.qqlite",
    ]
    private static let chatAppNames = [
        "微信", "wechat", "weixin", "qq", "企业微信", "wecom", "飞书", "lark", "feishu",
        "telegram", "whatsapp", "slack", "discord", "信息", "messages", "钉钉", "dingtalk",
    ]
    static func isChatAppFrontmost() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let bid = (app.bundleIdentifier ?? "").lowercased()
        if chatBundleIDs.contains(bid) { return true }
        // Partial bundle-id match for electron chat clients.
        if bid.contains("wechat") || bid.contains("feishu") || bid.contains("lark") || bid.contains("telegram") { return true }
        let name = (app.localizedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return chatAppNames.contains(where: { name == $0 })
    }
    private weak var session: AgentSession?
    private let local = QuartzActionExecutor()

    init(session: AgentSession) {
        self.session = session
        local.displayBoundsProvider = { [weak session] in
            session?.activeDisplayBounds ?? QuartzActionExecutor.logicalDisplayBounds()
        }
    }

    func execute(
        _ cmd: ActionCommand,
        frame: ScreenFrame?,
        coordSpace: String,
        modelFrame: ScreenFrame?
    ) async -> ActionResult {
        let t0 = ProcessInfo.processInfo.systemUptime
        func elapsedMs() -> Double { (ProcessInfo.processInfo.systemUptime - t0) * 1000.0 }
        guard let session else {
            return ActionResult(command: cmd, ok: true, elapsedMs: 0, simulated: true)
        }
        let verb = cmd.verb.lowercased()
        let mode = session.mode
        let dryRun = (mode == "dry-run")
        let sessionCoordSpace = session.coordSpace

        if verb == "noop" || verb == "escalate" {
            return ActionResult(command: cmd, ok: true, elapsedMs: 0, simulated: dryRun)
        }

        if verb == "done" {
            let summary = cmd.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            session.handleDoneSummary(summary)
            return ActionResult(command: cmd, ok: true, elapsedMs: elapsedMs(), simulated: dryRun)
        }

        // Visual-only overlay commands never wait for an OS acknowledgement.
        if overlayVerbs.contains(verb) {
            let useFrame = session.latestAppFrame ?? frame
            let payload = session.inkPayload(cmd, frame: useFrame, coordSpace: sessionCoordSpace, modelFrame: frame)
            session.emit("ink.draw", payload)
            if verb == "caption" {
                session.appendTaskNote(cmd.string("text"))
            }
            return ActionResult(command: cmd, ok: true, elapsedMs: elapsedMs(), simulated: false)
        }

        if verb == "say" {
            let text = cmd.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                print("[SAY] \(text)")
                session.markFastSaid()
                session.noteReplyDelivered(text)
                session.emit("say", ["text": text])
                session.appendTaskNote(text)
            }
            return ActionResult(command: cmd, ok: true, elapsedMs: elapsedMs(), simulated: false)
        }

        if verb == "open_app" {
            let appName = cmd.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            print("[APP] open_app \(appName)")
            session.emit("status.note", ["text": "正在打开 \(appName)…"])
            if dryRun {
                return ActionResult(command: cmd, ok: true, elapsedMs: elapsedMs(), simulated: true)
            }
            return await local.execute(cmd, frame: frame, coordSpace: sessionCoordSpace, dryRun: false)
        }

        if verb == "open_url" {
            let url = cmd.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            print("[URL] open_url \(url)")
            let shown = String(url.prefix(60))
            session.emit("status.note", ["text": "正在打开页面…"])
            if dryRun {
                return ActionResult(command: cmd, ok: true, elapsedMs: elapsedMs(), simulated: true)
            }
            return await local.execute(cmd, frame: frame, coordSpace: sessionCoordSpace, dryRun: false)
        }

        if verb == "stroke" || verb == "circle" || verb == "ellipse" || verb == "mouse_down" || verb == "mouse_up" {
            let useFrame = session.latestAppFrame ?? frame
            if verb == "stroke" || verb == "circle" || verb == "ellipse" {
                let built = session.buildInkStroke(cmd, frame: useFrame, coordSpace: sessionCoordSpace, modelFrame: frame)
                if built.points.count >= 2 {
                    session.emit("ink.draw", [
                        "shape": "path",
                        "color": built.color,
                        "ttl_ms": 14000,
                        "params": [
                            "points": built.points,
                            "frame_w": built.frameW,
                            "frame_h": built.frameH,
                            "width": 4.8,
                        ],
                    ])
                }
            }
            if dryRun {
                return ActionResult(command: cmd, ok: true, elapsedMs: elapsedMs(), simulated: true)
            }
            return await local.execute(cmd, frame: useFrame, coordSpace: sessionCoordSpace, dryRun: false)
        }

        // Safety guard: never let a chat window send a message unless the task explicitly asked to send.
        if !dryRun, verb == "type", SessionActionExecutor.isChatAppFrontmost() {
            session.markTypedInChat()
        }
        if !dryRun, (verb == "press" || verb == "hotkey"), SessionActionExecutor.isChatAppFrontmost() {
            let isSendKey: Bool
            if verb == "press" {
                let k = cmd.string("key").lowercased()
                isSendKey = (k == "return" || k == "enter" || k == "keypadenter" || k == "keypad_enter")
            } else {
                let parts = cmd.string("text").lowercased()
                isSendKey = parts.contains("return") || parts.contains("enter")
            }
            if isSendKey, let block = session.chatSendSafetyMessage() {
                print("[SAFETY] \(block)")
                session.noteSafetyBlock(block)
                session.abortForSafety(block)
                return ActionResult(command: cmd, ok: false, error: "blocked_for_safety", elapsedMs: elapsedMs(), simulated: false)
            }
        }
        // All remaining GUI/keyboard/wait/done actions execute natively via QuartzActionExecutor.
        let useFrame = session.latestAppFrame ?? frame
        if verb == "click" || verb == "double_click" || verb == "right_click" || verb == "drag" {
            let bounds = session.activeDisplayBounds
            let px = cmd.double(verb == "drag" ? "x1" : "x")
            let py = cmd.double(verb == "drag" ? "y1" : "y")
            let p = QuartzActionExecutor.coordsToLogical(
                x: px, y: py, frame: useFrame, bounds: bounds, coordSpace: sessionCoordSpace
            )
            session.emit("action.click", ["x": Double(p.x), "y": Double(p.y)])
        }
        return await local.execute(cmd, frame: useFrame, coordSpace: sessionCoordSpace, dryRun: dryRun)
    }
}
