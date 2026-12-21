import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import MiniSkydiveKit
import Speech
import SwiftUI

/// Central `@MainActor` state store driving the Floating Bar, Menu Bar, Settings, History,
/// OverlayController and the native Swift SkydiveSessionClient engine.
@MainActor
final class MiniSkydiveViewModel: ObservableObject {
    private let defaults = UserDefaults.standard
    private let llmKeyAccount = "vision_llm_api_key"
    private let asrKeyAccount = "remote_asr_api_key"

    let session: SkydiveSessionClient
    let overlay = OverlayController()
    let hotkeys = GlobalHotkeyMonitor()

    // Connection & live runtime state
    @Published var connection: ConnectionStatus = .offline
    @Published var connectionNote: String? = nil
    @Published var phase: AgentPhase = .idle
    @Published var phaseLabel: String = "聆听中"
    @Published var phaseDetail: String? = nil
    /// Voice listening starts paused; the user turns it on explicitly.
    @Published var liveEnabled: Bool = false
    @Published var isSpeaking: Bool = false
    @Published var micLevel: Float = 0
    @Published var draftText: String = ""
    @Published var bubble: LiveBubble? = nil
    /// Previous answers, newest first. A new reply never destroys an older one.
    @Published var answerHistory: [LiveBubble] = []
    /// Live speech transcript strip, visually separate from the persistent answer card.
    @Published var voiceTranscript: LiveBubble? = nil
    /// Dismissible error notice; errors never overwrite the current answer card.
    @Published var errorNotice: ErrorNotice? = nil
    /// Small transient operation status ("正在打开页面…"), kept separate from the answer card.
    @Published var activityNote: String? = nil
    @Published var tasks: [TaskRecord] = []
    @Published var activeTask: TaskRecord? = nil

    // Voice announcement settings
    @Published var ttsEnabled: Bool {
        didSet {
            defaults.set(ttsEnabled, forKey: "ms.ttsEnabled")
            syncTTS()
        }
    }
    @Published var ttsProvider: String {
        didSet {
            defaults.set(ttsProvider, forKey: "ms.ttsProvider")
            syncTTS()
        }
    }
    @Published var ttsEdgeVoice: String {
        didSet {
            defaults.set(ttsEdgeVoice, forKey: "ms.ttsEdgeVoice")
            syncTTS()
        }
    }
    /// True while a preview or announcement is playing.
    @Published var ttsSpeaking: Bool = false
    // Persisted configuration
    @Published var driveMode: Bool {
        didSet {
            defaults.set(driveMode, forKey: "ms.driveMode")
            session.setDriveMode(driveMode)
        }
    }
    @Published var letModelSeeOwnWindow: Bool {
        didSet {
            defaults.set(letModelSeeOwnWindow, forKey: "ms.seeOwnWindow")
            session.setIncludeOwnWindows(letModelSeeOwnWindow)
            overlay.setVisibleToCapture(letModelSeeOwnWindow)
        }
    }
    // Vision LLM + ASR API config
    @Published var llmBaseURL: String = ""
    @Published var llmModel: String = ""
    @Published var llmTokenInput: String = ""
    @Published var hasSavedLLMToken: Bool = false

    @Published var asrMode: String = "apple" // "apple" | "http" | "ws"
    @Published var asrVendor: String = ASRVendorCatalog.customID
    @Published var asrEndpoint: String = ""
    @Published var asrModel: String = ""
    @Published var asrTokenInput: String = ""
    @Published var hasSavedASRToken: Bool = false
    @Published var asrAvailableModels: [String] = []
    @Published var asrModelLoading: Bool = false
    @Published var asrModelStatus: String? = nil

    @Published var configBanner: String? = nil
    @Published var isSavingConfig: Bool = false

    // macOS Permissions snapshot
    @Published var hasScreenPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hasMicPermission: Bool = false
    @Published var hasSpeechPermission: Bool = false

    private var bubbleDismissWork: DispatchWorkItem?
    private var activityNoteWork: DispatchWorkItem?
    private var transcriptDismissWork: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()
    var onToggleBarRequested: (() -> Void)?

    private static let taskHistoryURL: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("MiniSkydive", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("task-history.json")
    }()

    private static func loadPersistedTasks() -> [TaskRecord] {
        guard let data = try? Data(contentsOf: taskHistoryURL) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let list = try? dec.decode([TaskRecord].self, from: data) else { return [] }
        // An "active" record from a previous launch can no longer be running.
        return list.map { rec in
            var r = rec
            if r.state == "active" {
                r.state = "stopped"
                if r.failureReason == nil { r.failureReason = "应用已退出，任务中断" }
            }
            return r
        }
    }

    private func persistTasks() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(tasks) {
            try? data.write(to: Self.taskHistoryURL, options: .atomic)
        }
    }

    init() {
        self.ttsEnabled = defaults.object(forKey: "ms.ttsEnabled") == nil ? true : defaults.bool(forKey: "ms.ttsEnabled")
        self.ttsProvider = defaults.string(forKey: "ms.ttsProvider") ?? "edge"
        self.ttsEdgeVoice = defaults.string(forKey: "ms.ttsEdgeVoice") ?? SpeechAnnouncer.defaultEdgeVoice
        self.driveMode = defaults.object(forKey: "ms.driveMode") == nil ? true : defaults.bool(forKey: "ms.driveMode")
        self.letModelSeeOwnWindow = defaults.bool(forKey: "ms.seeOwnWindow")
        self.llmBaseURL = defaults.string(forKey: "ms.saved.llmBaseURL") ?? ""
        self.llmModel = defaults.string(forKey: "ms.saved.llmModel") ?? ""
        self.asrMode = SkydiveSessionClient.normalizedASRMode(defaults.string(forKey: "ms.saved.asrMode") ?? "apple")
        let bootEndpoint = defaults.string(forKey: "ms.saved.asrEndpoint") ?? ""
        let bootModel = defaults.string(forKey: "ms.saved.asrModel") ?? ""
        let bootVendor = defaults.string(forKey: "ms.saved.asrVendor") ?? ""
        if let p = ASRVendorCatalog.preset(id: bootVendor),
           p.isCustom || (p.endpoint == bootEndpoint && p.model == bootModel) {
            self.asrVendor = p.id
        } else {
            self.asrVendor = ASRVendorCatalog.inferID(endpoint: bootEndpoint, model: bootModel)
        }
        self.asrEndpoint = bootEndpoint
        self.asrModel = bootModel
        // Resolve credentials through the single settings loader (env override or Keychain).
        let bootSettings = LocalAgentConfigStore.loadSettings(defaults: defaults)
        self.hasSavedLLMToken = !(bootSettings.llmToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.hasSavedASRToken = !(bootSettings.asrToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.tasks = Self.loadPersistedTasks()

        self.session = SkydiveSessionClient()
        self.session.delegate = self
        self.session.speechAnnouncer.onSpeakingChanged = { [weak self] speaking in
            DispatchQueue.main.async { self?.ttsSpeaking = speaking }
        }

        session.setASRMode(asrMode)
        syncTTS()
        overlay.model.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        wireHotkeys()
        refreshPermissions()
    }

    private func syncTTS() {
        session.setTTS(enabled: ttsEnabled, provider: ttsProvider, edgeVoice: ttsEdgeVoice)
    }

    func previewTTS() {
        session.previewTTS("你好，我是 MiniSkydive，语音播报已开启。")
    }

    func stopTTS() {
        session.stopTTS()
    }

    func startApp() {
        overlay.install()
        overlay.setVisibleToCapture(letModelSeeOwnWindow)
        hotkeys.start()
        refreshPermissions()
        bootAndConnect()
    }

    func shutdown() {
        hotkeys.stop()
        persistTasks()
        session.disconnect()
    }

    func bootAndConnect() {
        connection = .connecting
        connectionNote = nil
        let settings = LocalAgentConfigStore.loadSettings(defaults: defaults)
        applyLoadedSettings(settings)
        session.updateSettings(settings)
        session.connect(
            liveOn: liveEnabled,
            driveMode: driveMode,
            includeOwnWindows: letModelSeeOwnWindow
        )
    }

    private func applyLoadedSettings(_ s: AgentRuntimeSettings) {
        llmBaseURL = s.llmBaseURL
        llmModel = s.llmModel
        hasSavedLLMToken = !(s.llmToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        asrMode = SkydiveSessionClient.normalizedASRMode(s.asrMode)
        asrEndpoint = s.asrEndpoint
        asrModel = s.asrModel
        let savedVendor = defaults.string(forKey: "ms.saved.asrVendor") ?? ""
        if let p = ASRVendorCatalog.preset(id: savedVendor),
           p.isCustom || (p.endpoint == asrEndpoint && p.model == asrModel) {
            asrVendor = p.id
        } else {
            asrVendor = ASRVendorCatalog.inferID(endpoint: asrEndpoint, model: asrModel)
        }
        hasSavedASRToken = !(s.asrToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        session.setASRMode(asrMode)
    }

    /// Reload the locally persisted configuration (native engine, no backend server).
    func refreshSavedSettings() {
        let loaded = LocalAgentConfigStore.loadSettings(defaults: defaults)
        applyLoadedSettings(loaded)
        session.updateSettings(loaded)
    }

    var selectedASRVendorPreset: ASRVendorPreset? {
        ASRVendorCatalog.preset(id: asrVendor)
    }

    var asrPresetIsCustom: Bool {
        selectedASRVendorPreset?.isCustom ?? true
    }

    var asrModelLoadTrigger: String {
        "\(asrMode)|\(asrEndpoint)|\(asrTokenInput)|\(hasSavedASRToken)"
    }

    private var asrModelLoadTask: Task<Void, Never>?

    /// Automatically loads the provider's model list once an endpoint and API
    /// key are available, debouncing edits while the user types.
    func scheduleASRModelLoad(debounceMs: UInt64 = 650) {
        asrModelLoadTask?.cancel()
        let endpoint = asrEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard asrMode != "apple", !endpoint.isEmpty, URL(string: endpoint) != nil else {
            asrAvailableModels = []
            asrModelLoading = false
            asrModelStatus = nil
            return
        }
        let typedKey = asrTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String?
        if !typedKey.isEmpty {
            key = typedKey
        } else if hasSavedASRToken {
            key = KeychainStore.load(account: asrKeyAccount)
        } else {
            key = nil
        }
        guard let apiKey = key?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            asrAvailableModels = []
            asrModelLoading = false
            asrModelStatus = "填写 API 密钥后自动加载模型列表"
            return
        }
        asrModelLoading = true
        asrModelStatus = "正在加载模型列表…"
        asrModelLoadTask = Task { @MainActor [weak self] in
            if debounceMs > 0 {
                try? await Task.sleep(nanoseconds: debounceMs * 1_000_000)
            }
            if Task.isCancelled { return }
            do {
                let models = try await ASRModelLoader.fetchModels(endpoint: endpoint, apiKey: apiKey)
                if Task.isCancelled { return }
                guard let self else { return }
                if self.asrEndpoint.trimmingCharacters(in: .whitespacesAndNewlines) != endpoint { return }
                self.asrAvailableModels = models
                self.asrModelLoading = false
                self.asrModelStatus = "已加载 \(models.count) 个模型"
                if !models.contains(self.asrModel) {
                    if let preset = self.selectedASRVendorPreset, !preset.isCustom {
                        if models.contains(preset.model) { self.asrModel = preset.model }
                    } else if let best = ASRModelLoader.preferredASRModel(from: models) {
                        self.asrModel = best
                    }
                }
            } catch {
                if Task.isCancelled { return }
                guard let self else { return }
                self.asrModelLoading = false
                self.asrModelStatus = "模型加载失败：\(error.localizedDescription)"
            }
        }
    }

    /// Choosing a built-in vendor fills its endpoint and model; the user only
    /// needs to supply their own API key. Custom keeps the fields editable.
    func selectASRVendor(_ id: String) {
        let preset = ASRVendorCatalog.preset(id: id) ?? ASRVendorCatalog.preset(id: ASRVendorCatalog.customID)!
        asrVendor = preset.id
        if !preset.isCustom {
            asrEndpoint = preset.endpoint
            asrModel = preset.model
        }
        asrAvailableModels = []
        defaults.set(preset.id, forKey: "ms.saved.asrVendor")
        scheduleASRModelLoad()
    }

    func applyConfig(clearLLMToken: Bool = false, clearASRToken: Bool = false) {
        let newLLMTok = llmTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let newASRTok = asrTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only touch the Keychain when an existing saved key is actually needed;
        // typing a brand-new key must not trigger a Keychain prompt first.
        let existingLLM: String? = (!clearLLMToken && newLLMTok.isEmpty) ? KeychainStore.load(account: llmKeyAccount) : nil
        let existingASR: String? = (!clearASRToken && newASRTok.isEmpty) ? KeychainStore.load(account: asrKeyAccount) : nil

        let effectiveLLMTok: String?
        if clearLLMToken {
            effectiveLLMTok = nil
            hasSavedLLMToken = false
        } else if !newLLMTok.isEmpty {
            effectiveLLMTok = newLLMTok
            hasSavedLLMToken = true
        } else {
            effectiveLLMTok = existingLLM
            hasSavedLLMToken = existingLLM != nil
        }

        let effectiveASRTok: String?
        if clearASRToken {
            effectiveASRTok = nil
            hasSavedASRToken = false
        } else if !newASRTok.isEmpty {
            effectiveASRTok = newASRTok
            hasSavedASRToken = true
        } else {
            effectiveASRTok = existingASR
            hasSavedASRToken = existingASR != nil
        }

        let targetASRMode = SkydiveSessionClient.normalizedASRMode(asrMode)
        asrMode = targetASRMode
        let effectiveVendor: String
        if let p = ASRVendorCatalog.preset(id: asrVendor), !p.isCustom,
           p.endpoint == asrEndpoint, p.model == asrModel {
            effectiveVendor = p.id
        } else {
            effectiveVendor = ASRVendorCatalog.customID
        }
        asrVendor = effectiveVendor
        defaults.set(effectiveVendor, forKey: "ms.saved.asrVendor")
        let settings = AgentRuntimeSettings(
            llmBaseURL: llmBaseURL,
            llmModel: llmModel,
            llmToken: effectiveLLMTok,
            asrMode: targetASRMode,
            asrEndpoint: asrEndpoint,
            asrModel: asrModel,
            asrToken: effectiveASRTok,
            driveMode: driveMode
        )
        LocalAgentConfigStore.saveSettings(settings, defaults: defaults)
        llmTokenInput = ""
        asrTokenInput = ""
        session.updateSettings(settings)
        session.setASRMode(targetASRMode)
        configBanner = "已保存"
        scheduleASRModelLoad()
    }

    func toggleLive() {
        setLive(!liveEnabled)
    }

    func setLive(_ enabled: Bool) {
        liveEnabled = enabled
        session.setLive(enabled)
        if !enabled {
            isSpeaking = false
            micLevel = 0
        }
    }

    func submitDraft() {
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draftText = ""
        session.sendText(text)
    }

    func stopCurrentTask(scope: String = "user") {
        session.sendStop(scope: scope)
        if scope == "escape" {
            liveEnabled = false
            isSpeaking = false
            clearVoiceTranscript()
            showActivityNote("已停止监听，按 ⌥Space 可重新开启")
        } else {
            showActivityNote("已停止当前任务")
        }
    }

    func dismissBubble() {
        bubbleDismissWork?.cancel()
        bubble = nil
    }

    /// Step back to the previous answer without losing the current one.
    func showPreviousAnswer() {
        guard let previous = answerHistory.first else { return }
        answerHistory.removeFirst()
        if let current = bubble {
            answerHistory.append(current)
            if answerHistory.count > 30 { answerHistory.removeLast(answerHistory.count - 30) }
        }
        bubbleDismissWork?.cancel()
        bubble = previous
    }

    func dismissErrorNotice() {
        errorNotice = nil
    }

    func rerunTask(_ task: TaskRecord) {
        session.sendTaskAction("task.activate", taskId: task.id, title: task.title)
    }

    func dismissTask(_ task: TaskRecord) {
        session.sendTaskAction("task.dismiss", taskId: task.id)
        if activeTask?.id == task.id {
            activeTask = nil
        }
    }

    func clearCompletedTasks() {
        tasks.removeAll { !$0.isActive }
        persistTasks()
    }

    func refreshPermissions() {
        hasScreenPermission = CGPreflightScreenCaptureAccess()
        hasAccessibilityPermission = AXIsProcessTrusted()
        hasMicPermission = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        hasSpeechPermission = SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    func requestScreenPermission() {
        CGRequestScreenCaptureAccess()
        openPrivacyPane("Privacy_ScreenCapture")
    }

    func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        openPrivacyPane("Privacy_Accessibility")
    }

    func requestMicPermission() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshPermissions() }
        }
    }

    func requestSpeechPermission() {
        SFSpeechRecognizer.requestAuthorization { [weak self] _ in
            DispatchQueue.main.async { self?.refreshPermissions() }
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func wireHotkeys() {
        hotkeys.onToggleVoiceMute = { [weak self] in
            Task { @MainActor in self?.toggleLive() }
        }
        hotkeys.onToggleFloatingBar = { [weak self] in
            Task { @MainActor in self?.onToggleBarRequested?() }
        }
        hotkeys.onToggleDrawMode = { [weak self] in
            Task { @MainActor in self?.overlay.toggleDrawMode() }
        }
        hotkeys.onEscapePressed = { [weak self] isDouble in
            Task { @MainActor in
                guard let self else { return }
                if self.overlay.handlesEscape && !isDouble {
                    self.overlay.clearInk()
                }
                if self.activeTask != nil || self.phase == .working || isDouble {
                    self.stopCurrentTask(scope: isDouble ? "escape" : "user")
                }
            }
        }
    }

    private func presentBubble(_ newBubble: LiveBubble, autoDismissAfter seconds: Double?) {
        bubbleDismissWork?.cancel()
        bubble = newBubble
        if let seconds {
            let work = DispatchWorkItem { [weak self] in
                if self?.bubble?.id == newBubble.id {
                    self?.bubble = nil
                }
            }
            bubbleDismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    /// Show a compact transient operation status without touching the readable answer card.
    func showActivityNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        activityNoteWork?.cancel()
        guard !trimmed.isEmpty else {
            activityNote = nil
            return
        }
        activityNote = trimmed
        let work = DispatchWorkItem { [weak self] in
            if self?.activityNote == trimmed { self?.activityNote = nil }
        }
        activityNoteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: work)
    }

    func clearActivityNote() {
        activityNoteWork?.cancel()
        activityNote = nil
    }
}

// MARK: - SkydiveSessionDelegate

extension MiniSkydiveViewModel: SkydiveSessionDelegate {
    nonisolated func sessionDidChangeConnection(_ status: ConnectionStatus, detail: String?) {
        Task { @MainActor in
            self.connection = status
            self.connectionNote = (status == .connected) ? nil : detail
        }
    }

    nonisolated func sessionDidUpdatePhase(_ phase: AgentPhase, label: String, detail: String?) {
        Task { @MainActor in
            self.phase = phase
            if let detail, !detail.isEmpty {
                self.phaseLabel = "\(label) · \(detail)"
            } else {
                self.phaseLabel = label
            }
            self.phaseDetail = detail
        }
    }

    nonisolated func sessionDidChangeLiveState(_ on: Bool, provider: String?) {
        Task { @MainActor in
            self.liveEnabled = on
            if !on {
                self.isSpeaking = false
                self.micLevel = 0
            }
        }
    }

    nonisolated func sessionDidUpdateVoiceActivity(speaking: Bool) {
        Task { @MainActor in
            self.isSpeaking = speaking
        }
    }

    nonisolated func sessionDidReceiveTranscript(_ text: String, final: Bool) {
        Task { @MainActor in
            // Live speech lives in its own strip and never replaces the persistent answer card.
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.voiceTranscript = LiveBubble(text: trimmed, isTranscript: true, isFinal: final, usesScreenCaption: false)
            self.transcriptDismissWork?.cancel()
            let delay: Double = final ? 2.2 : 4.5
            let work = DispatchWorkItem {
                self.voiceTranscript = nil
            }
            self.transcriptDismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func clearVoiceTranscript() {
        transcriptDismissWork?.cancel()
        voiceTranscript = nil
    }

    func openSystemSettingsForError() {
        guard let notice = errorNotice else { return }
        switch notice.code {
        case "mic": openPrivacyPane("Privacy_Microphone")
        case "speech": openPrivacyPane("Privacy_SpeechRecognition")
        default: openPrivacyPane("Privacy_ScreenCapture")
        }
    }

    nonisolated func sessionDidReceiveReply(_ text: String) {
        Task { @MainActor in
            self.clearActivityNote()
            self.clearVoiceTranscript()
            // Answers stay on screen until the user closes them or a newer answer arrives:
            // never auto-hide text the user may still be reading, and never drop the old one.
            if let current = self.bubble {
                if self.answerHistory.first?.id != current.id {
                    self.answerHistory.removeAll { $0.id == current.id }
                    self.answerHistory.insert(current, at: 0)
                    if self.answerHistory.count > 30 {
                        self.answerHistory.removeLast(self.answerHistory.count - 30)
                    }
                }
            }
            self.bubbleDismissWork?.cancel()
            self.bubble = LiveBubble(text: text, isTranscript: false, isFinal: true, usesScreenCaption: false)
        }
    }

    nonisolated func sessionDidUpdateActivityNote(_ text: String?) {
        Task { @MainActor in
            if let text, !text.isEmpty {
                self.showActivityNote(text)
            } else {
                self.clearActivityNote()
            }
        }
    }

    nonisolated func sessionDidReceiveInk(_ instruction: InkDrawInstruction) {
        Task { @MainActor in
            self.overlay.applyInk(instruction)
        }
    }

    nonisolated func sessionDidUpdateTask(_ task: TaskRecord) {
        Task { @MainActor in
            if let idx = self.tasks.firstIndex(where: { $0.id == task.id }) {
                self.tasks[idx] = task
            } else {
                self.tasks.insert(task, at: 0)
                if self.tasks.count > 60 {
                    self.tasks.removeLast(self.tasks.count - 60)
                }
            }
            // Keep newest activity first so history reads like a timeline.
            if let idx = self.tasks.firstIndex(where: { $0.id == task.id }), idx != 0 {
                let item = self.tasks.remove(at: idx)
                self.tasks.insert(item, at: 0)
            }
            if task.isActive {
                self.activeTask = task
            } else if self.activeTask?.id == task.id {
                self.activeTask = nil
            }
            self.persistTasks()
        }
    }

    nonisolated func sessionDidExecuteClick(atDisplayPoint point: CGPoint) {
        Task { @MainActor in
            self.overlay.showClickRipple(atDisplayPoint: point)
        }
    }

    nonisolated func sessionDidUpdateMicLevel(_ level: Float) {
        Task { @MainActor in
            self.micLevel = level
        }
    }

    nonisolated func sessionDidReceiveError(code: String, message: String) {
        Task { @MainActor in
            // Errors are surfaced in a dedicated dismissible notice and never replace an answer.
            self.errorNotice = ErrorNotice(code: code, message: message)
        }
    }
}

struct ErrorNotice: Identifiable, Equatable {
    let id = UUID()
    let code: String
    let message: String
    let createdAt = Date()

    var title: String {
        switch code {
        case "mic": return "麦克风"
        case "speech": return "语音识别"
        case "audio": return "音频"
        case "runtime": return "程序"
        case "instant": return "操作"
        default: return "提示"
        }
    }

    var needsSystemSettings: Bool {
        switch code {
        case "mic", "speech", "audio", "permission": return true
        default: return false
        }
    }
}
