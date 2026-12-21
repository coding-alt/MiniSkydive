import Foundation

/// Loads the model list exposed by an OpenAI-compatible service using the
/// user's API key. The URL is derived from the configured transcription or
/// chat-completions endpoint.
public enum ASRModelLoader {
    public static func modelsURL(for endpoint: String) -> URL? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var comps = URLComponents(string: trimmed), comps.scheme != nil, comps.host != nil else {
            return nil
        }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        let suffixes = ["/audio/transcriptions", "/chat/completions", "/speech_to_text"]
        for suffix in suffixes where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        if !path.hasSuffix("/models") {
            path += "/models"
        }
        comps.path = path
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }

    public static func fetchModels(endpoint: String, apiKey: String, timeoutS: Double = 12.0) async throws -> [String] {
        guard let url = modelsURL(for: endpoint) else {
            throw NSError(
                domain: "MiniSkydive",
                code: 40,
                userInfo: [NSLocalizedDescriptionKey: "接口地址无效，无法加载模型列表。"]
            )
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = max(1.0, timeoutS)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = max(1.0, timeoutS)
        sessionCfg.timeoutIntervalForResource = max(1.0, timeoutS)
        let session = URLSession(configuration: sessionCfg)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            var detail = String(data: data, encoding: .utf8) ?? ""
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let error = obj["error"] as? [String: Any], let message = error["message"] as? String {
                    detail = message
                } else if let message = obj["message"] as? String {
                    detail = message
                }
            }
            throw NSError(
                domain: "MiniSkydive",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "模型列表 HTTP \(http.statusCode): \(String(detail.prefix(160)))"]
            )
        }
        let ids = parseModelIDs(data)
        if ids.isEmpty {
            throw NSError(
                domain: "MiniSkydive",
                code: 41,
                userInfo: [NSLocalizedDescriptionKey: "该服务没有返回可用模型。"]
            )
        }
        return ids
    }

    public static func parseModelIDs(_ data: Data) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var raw: [String] = []
        if let dict = obj as? [String: Any] {
            if let list = dict["data"] as? [[String: Any]] {
                raw = list.compactMap { $0["id"] as? String ?? $0["name"] as? String }
            } else if let list = dict["models"] as? [[String: Any]] {
                raw = list.compactMap { $0["id"] as? String ?? $0["name"] as? String ?? $0["model"] as? String }
            } else if let list = dict["models"] as? [String] {
                raw = list
            }
        } else if let list = obj as? [[String: Any]] {
            raw = list.compactMap { $0["id"] as? String ?? $0["name"] as? String }
        }
        var seen = Set<String>()
        var out: [String] = []
        for id in raw {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted { out.append(trimmed) }
        }
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Prefer speech-recognition-looking models when auto-choosing for a
    /// custom endpoint, falling back to the first available model.
    public static func preferredASRModel(from models: [String]) -> String? {
        let keywords = ["asr", "whisper", "sensevoice", "speech", "transcribe", "paraformer", "funasr"]
        if let match = models.first(where: { id in
            let lower = id.lowercased()
            return keywords.contains(where: { lower.contains($0) })
        }) {
            return match
        }
        return models.first
    }
}
