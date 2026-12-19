import Foundation

// MARK: - Configuration (native Swift port of skydive_agent/config.py)

public struct LLMConfig: Codable, Equatable, Sendable {
    public var dialect: String = "deepseek"
    public var baseURL: String = "http://127.0.0.1:8000/v1"
    public var model: String = "your-vision-model"
    public var apiKeyEnv: String = "SKYDIVE_API_TOKEN"
    public var apiKeyValue: String = ""
    public var apiKeyCleared: Bool = false
    public var timeoutS: Double = 60.0
    public var actionMaxTokens: Int = 768
    public var reflectMaxTokens: Int = 6144
    public var reflectReasoningEffort: String = "low"
    public var reflectEffortInt: Int? = 25

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(String.self, forKey: .dialect) { dialect = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .baseURL) { baseURL = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .model) { model = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .apiKeyEnv) { apiKeyEnv = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .apiKeyValue) { apiKeyValue = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .apiKeyCleared) { apiKeyCleared = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .timeoutS) { timeoutS = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .actionMaxTokens) { actionMaxTokens = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .reflectMaxTokens) { reflectMaxTokens = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .reflectReasoningEffort) { reflectReasoningEffort = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .reflectEffortInt) { reflectEffortInt = v }
    }

    public func apiKey() -> String? {
        if apiKeyCleared { return nil }
        if !apiKeyValue.isEmpty { return apiKeyValue }
        let env = ProcessInfo.processInfo.environment
        for name in [apiKeyEnv, "SKYDIVE_LLM_API_KEY", "SKYDIVE_API_TOKEN", "SKYDIVE_DS_LLM_API_KEY", "OPENAI_API_KEY"] where !name.isEmpty {
            if let val = env[name], !val.isEmpty { return val }
        }
        return nil
    }
}

public struct ContextConfig: Codable, Equatable, Sendable {
    public var maxTokens: Int = 131072
    public var reserveOutputTokens: Int = 4096
    public var evictHighRatio: Double = 0.90
    public var rolloverIdleRatio: Double = 0.85
    public var evictTargetRatio: Double = 0.50
    public var pinPrefixTokens: Int = 0
    public var keepInitialFrame: Bool = false
    public var compactEvictedSummary: Bool = true
    public var prefillOnRollover: Bool = true
    public var maxSummaryChars: Int = 3200
    public var imageTokenEstimate: Int = 900
    public var runsDir: String = "runs"

    public init() {}
}

public struct VADConfig: Codable, Equatable, Sendable {
    public var backend: String = "energy"
    public var sampleRate: Int = 16000
    public var frameMs: Int = 30
    public var speechDbfs: Double = -38.0
    public var startMs: Int = 90
    public var hangoverMs: Int = 450
    public var streamingPartial: Bool = true
    public var partialMinMs: Int = 300
    public var partialIntervalMs: Int = 250
    public init() {}
}

public struct ASRConfig: Codable, Equatable, Sendable {
    public var mode: String = "apple"
    public var endpoint: String = "https://api.siliconflow.cn/v1/audio/transcriptions"
    public var model: String = "FunAudioLLM/SenseVoiceSmall"
    public var apiKeyEnv: String = "SKYDIVE_ASR_TOKEN"
    public var apiKeyValue: String = ""
    public var apiKeyCleared: Bool = false
    public var language: String = ""
    public var timeoutS: Double = 15.0

    public init() {}

    public func apiKey() -> String? {
        if apiKeyCleared { return nil }
        if !apiKeyValue.isEmpty { return apiKeyValue }
        let env = ProcessInfo.processInfo.environment
        for name in [apiKeyEnv, "SKYDIVE_ASR_API_KEY", "SKYDIVE_ASR_TOKEN", "SKYDIVE_DS_ASR_API_KEY"] where !name.isEmpty {
            if let val = env[name], !val.isEmpty { return val }
        }
        return nil
    }
}

public struct AgentBehaviorConfig: Codable, Equatable, Sendable {
    public var maxStepsPerTask: Int = 36
    public var fastBurstMaxSteps: Int = 12
    public var reflectMode: String = "smart"
    public var coordSpace: String = "pixel"
    public var dryRun: Bool = true
    public var postActionSettleMs: Int = 250
    public var postActionFreshTimeoutMs: Int = 400
    public var autoCaptureScreen: Bool = false
    public var proactiveScreenWatch: Bool = false
    public var watchMinIntervalS: Double = 0.6
    public var watchMinChangeRatio: Double = 0.03
    public var watchPostActionCooldownS: Double = 0.8
    public var activeStreamMinIntervalS: Double = 0.12
    public var activeStreamMinChangeRatio: Double = 0.012
    public var thinkFrameIntervalMs: Int = 180
    public var watchMaxEdge: Int = 1470
    public var jpegQuality: Int = 65
    public var earlyActionOnPartial: Bool = true
    public var earlyActionMinChars: Int = 3
    public var earlyActionMaxPerUtterance: Int = 5
    public var allowSlowBash: Bool = true
    public var slowBashTimeoutS: Double = 30.0
    public var slowMaxToolRounds: Int = 12

    public init() {}
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var llm = LLMConfig()
    public var context = ContextConfig()
    public var vad = VADConfig()
    public var asr = ASRConfig()
    public var agent = AgentBehaviorConfig()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(LLMConfig.self, forKey: .llm) { llm = v }
        if let v = try c.decodeIfPresent(ContextConfig.self, forKey: .context) { context = v }
        if let v = try c.decodeIfPresent(VADConfig.self, forKey: .vad) { vad = v }
        if let v = try c.decodeIfPresent(ASRConfig.self, forKey: .asr) { asr = v }
        if let v = try c.decodeIfPresent(AgentBehaviorConfig.self, forKey: .agent) { agent = v }
    }
}

public enum AgentConfigDefaults {
    public static let appleASRAliases: Set<String> = ["apple", "system", "sf", "native", "swift", "macos", "local"]
    public static let defaultLLMBaseURL = ""
    public static let defaultLLMModel = ""
    public static let defaultASREndpoint = "https://api.siliconflow.cn/v1/audio/transcriptions"
    public static let defaultASRModel = "FunAudioLLM/SenseVoiceSmall"

    /// Doubao Seed vision models on Volcengine Ark ground targets on a normalized 0-1000
    /// grid, not raw screenshot pixels. Using pixel coordinates made every click land
    /// far from the target, so the coordinate space follows the configured provider.
    public static func defaultCoordinateSpace(forBaseURL baseURL: String) -> String {
        let host = (URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "").lowercased()
        if host.contains("volces.com") || host.contains("volcengine") || host.contains("byteplus") || host.contains("modelark") {
            return "norm1000"
        }
        return "pixel"
    }

    public static func normalizeASRMode(_ mode: String?) -> String {
        let m = (mode ?? "apple").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if m.isEmpty || appleASRAliases.contains(m) { return "apple" }
        return m
    }

    public static func defaultUserDataDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Skydive-Agent", isDirectory: true)
    }
}

// MARK: - Runtime config values edited in Settings

public struct AgentRuntimeSettings: Equatable, Sendable {
    public var llmBaseURL: String
    public var llmModel: String
    public var llmToken: String?
    public var asrMode: String
    public var asrEndpoint: String
    public var asrModel: String
    public var asrToken: String?
    public var driveMode: Bool

    public init(
        llmBaseURL: String = AgentConfigDefaults.defaultLLMBaseURL,
        llmModel: String = AgentConfigDefaults.defaultLLMModel,
        llmToken: String? = nil,
        asrMode: String = "apple",
        asrEndpoint: String = AgentConfigDefaults.defaultASREndpoint,
        asrModel: String = AgentConfigDefaults.defaultASRModel,
        asrToken: String? = nil,
        driveMode: Bool = true
    ) {
        self.llmBaseURL = llmBaseURL
        self.llmModel = llmModel
        self.llmToken = llmToken
        self.asrMode = AgentConfigDefaults.normalizeASRMode(asrMode)
        self.asrEndpoint = asrEndpoint
        self.asrModel = asrModel
        self.asrToken = asrToken
        self.driveMode = driveMode
    }

    public static var defaultSettings: AgentRuntimeSettings {
        var s = AgentRuntimeSettings()
        let env = ProcessInfo.processInfo.environment
        if let base = env["SKYDIVE_API_BASE_URL"] ?? env["SKYDIVE_DS_LLM_BASE_URL"] ?? env["OPENAI_BASE_URL"], !base.isEmpty {
            s.llmBaseURL = base
        }
        if let model = env["SKYDIVE_MODEL"] ?? env["SKYDIVE_DS_LLM_MODEL"], !model.isEmpty {
            s.llmModel = model
        }
        if let mode = env["SKYDIVE_ASR_MODE"] ?? env["SKYDIVE_DS_ASR_MODE"], !mode.isEmpty {
            s.asrMode = AgentConfigDefaults.normalizeASRMode(mode)
        }
        if let endpoint = env["SKYDIVE_ASR_URL"] ?? env["SKYDIVE_DS_ASR_ENDPOINT"], !endpoint.isEmpty {
            s.asrEndpoint = endpoint
        }
        if let model = env["SKYDIVE_ASR_MODEL"] ?? env["SKYDIVE_DS_ASR_MODEL"], !model.isEmpty {
            s.asrModel = model
        }
        if let tok = env["SKYDIVE_LLM_API_KEY"] ?? env["SKYDIVE_API_TOKEN"] ?? env["SKYDIVE_DS_LLM_API_KEY"] ?? env["OPENAI_API_KEY"], !tok.isEmpty {
            s.llmToken = tok
        }
        if let tok = env["SKYDIVE_ASR_API_KEY"] ?? env["SKYDIVE_ASR_TOKEN"] ?? env["SKYDIVE_DS_ASR_API_KEY"], !tok.isEmpty {
            s.asrToken = tok
        }
        return s
    }

    public func makeAppConfig() -> AppConfig {
        var cfg = AppConfig()
        // Shipped production profile (matches legacy backend `config.toml`) so the native
        // engine keeps identical VAD, reflection, screen-watch and capture behavior.
        cfg.vad.speechDbfs = -42.0
        cfg.vad.hangoverMs = 300
        cfg.agent.reflectMode = "smart"
        cfg.agent.postActionSettleMs = 80
        cfg.agent.autoCaptureScreen = true
        cfg.agent.proactiveScreenWatch = true
        cfg.agent.thinkFrameIntervalMs = 220
        cfg.agent.watchMaxEdge = 1280
        cfg.agent.jpegQuality = 60
        cfg.llm.reflectMaxTokens = 1024
        cfg.llm.reflectReasoningEffort = "low"
        cfg.llm.baseURL = llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AgentConfigDefaults.defaultLLMBaseURL
            : llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.llm.model = llmModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AgentConfigDefaults.defaultLLMModel
            : llmModel.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.agent.coordSpace = AgentConfigDefaults.defaultCoordinateSpace(forBaseURL: cfg.llm.baseURL)
        cfg.llm.apiKeyValue = (llmToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.llm.apiKeyCleared = cfg.llm.apiKeyValue.isEmpty
        cfg.asr.mode = AgentConfigDefaults.normalizeASRMode(asrMode)
        cfg.asr.endpoint = asrEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AgentConfigDefaults.defaultASREndpoint
            : asrEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.asr.model = asrModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AgentConfigDefaults.defaultASRModel
            : asrModel.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.asr.apiKeyValue = (asrToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.asr.apiKeyCleared = cfg.asr.apiKeyValue.isEmpty
        cfg.agent.dryRun = !driveMode
        if let env = ProcessInfo.processInfo.environment["SKYDIVE_DS_DRY_RUN"] {
            cfg.agent.dryRun = ["1", "true", "yes", "on"].contains(env.lowercased())
        }
        let defaultRuns = AgentConfigDefaults.defaultUserDataDir().appendingPathComponent("runs")
        cfg.context.runsDir = defaultRuns.path
        return cfg
    }
}

// MARK: - Keychain + UserDefaults backed local config store

public enum LocalAgentConfigStore {
    public static let service = "ai.miniskydive.app.credentials"
    private static let llmAccount = "vision_llm_api_key"
    private static let asrAccount = "remote_asr_api_key"

    public static func loadKeychainSecret(service: String = service, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let val = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (val?.isEmpty == false) ? val : nil
    }

    public static func saveKeychainSecret(service: String = service, account: String, secret: String) {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            deleteKeychainSecret(service: service, account: account)
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    public static func deleteKeychainSecret(service: String = service, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Load settings from the same UserDefaults keys used by MiniSkydiveViewModel plus Keychain secrets.
    public static func loadSettings(defaults: UserDefaults = .standard) -> AgentRuntimeSettings {
        var s = AgentRuntimeSettings.defaultSettings
        if let v = defaults.string(forKey: "ms.saved.llmBaseURL"), !v.isEmpty { s.llmBaseURL = v }
        if let v = defaults.string(forKey: "ms.saved.llmModel"), !v.isEmpty { s.llmModel = v }
        if let v = defaults.string(forKey: "ms.saved.asrMode"), !v.isEmpty { s.asrMode = AgentConfigDefaults.normalizeASRMode(v) }
        if let v = defaults.string(forKey: "ms.saved.asrEndpoint"), !v.isEmpty { s.asrEndpoint = v }
        if let v = defaults.string(forKey: "ms.saved.asrModel"), !v.isEmpty { s.asrModel = v }
        if defaults.object(forKey: "ms.driveMode") != nil { s.driveMode = defaults.bool(forKey: "ms.driveMode") }
        if s.llmToken == nil { s.llmToken = loadKeychainSecret(account: llmAccount) }
        if s.asrToken == nil { s.asrToken = loadKeychainSecret(account: asrAccount) }
        return s
    }

    public static func saveSettings(_ s: AgentRuntimeSettings, defaults: UserDefaults = .standard, saveSecrets: Bool = true) {
        defaults.set(s.llmBaseURL, forKey: "ms.saved.llmBaseURL")
        defaults.set(s.llmModel, forKey: "ms.saved.llmModel")
        defaults.set(AgentConfigDefaults.normalizeASRMode(s.asrMode), forKey: "ms.saved.asrMode")
        defaults.set(s.asrEndpoint, forKey: "ms.saved.asrEndpoint")
        defaults.set(s.asrModel, forKey: "ms.saved.asrModel")
        let llmTok = (s.llmToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let asrTok = (s.asrToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if saveSecrets {
            if llmTok.isEmpty { deleteKeychainSecret(account: llmAccount) } else { saveKeychainSecret(account: llmAccount, secret: llmTok) }
            if asrTok.isEmpty { deleteKeychainSecret(account: asrAccount) } else { saveKeychainSecret(account: asrAccount, secret: asrTok) }
        }
    }
}
