import Foundation

/// Public vendor presets for online speech recognition. Choosing a preset only
/// fills the endpoint and model name; the user still supplies their own API key.
public struct ASRVendorPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let endpoint: String
    public let model: String

    public var isCustom: Bool { id == "custom" }

    public init(id: String, name: String, endpoint: String, model: String) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
        self.model = model
    }
}

public enum ASRVendorCatalog {
    public static let customID = "custom"

    public static let all: [ASRVendorPreset] = [
        ASRVendorPreset(
            id: "siliconflow",
            name: "硅基流动 SiliconFlow",
            endpoint: "https://api.siliconflow.cn/v1/audio/transcriptions",
            model: "FunAudioLLM/SenseVoiceSmall"
        ),
        ASRVendorPreset(
            id: "zhipu",
            name: "智谱 BigModel",
            endpoint: "https://open.bigmodel.cn/api/paas/v4/audio/transcriptions",
            model: "glm-asr-2512"
        ),
        ASRVendorPreset(
            id: "dashscope",
            name: "阿里云百炼",
            endpoint: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
            model: "qwen3-asr-flash"
        ),
        ASRVendorPreset(
            id: "stepfun",
            name: "阶跃星辰 StepFun",
            endpoint: "https://api.stepfun.com/v1/audio/transcriptions",
            model: "stepaudio-2.5-asr"
        ),
        ASRVendorPreset(
            id: "minimax",
            name: "MiniMax",
            endpoint: "https://api.minimax.cn/v1/speech_to_text",
            model: "asr-1.0"
        ),
        ASRVendorPreset(id: customID, name: "自定义（OpenAI 兼容）", endpoint: "", model: ""),
    ]

    public static func preset(id: String) -> ASRVendorPreset? {
        all.first { $0.id == id }
    }

    public static func inferID(endpoint: String, model: String? = nil) -> String {
        let normalized = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return customID }
        if let model {
            let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
            if let exact = all.first(where: { !$0.isCustom && $0.endpoint == normalized && $0.model == m }) {
                return exact.id
            }
        }
        return all.first { !$0.isCustom && $0.endpoint == normalized }?.id ?? customID
    }
}
