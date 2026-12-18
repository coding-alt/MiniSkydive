import CryptoKit
import Foundation

// MARK: - Errors

/// Errors raised by `UnifiedDualModeLLM`, mirroring the Python client's `RuntimeError` messages.
public struct LLMClientError: Error, CustomStringConvertible, LocalizedError, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
    public var errorDescription: String? { message }
}

// MARK: - Unified dual-mode LLM client

/// Native Swift port of `src/skydive_agent/llm/client.py`.
///
/// One deployed vision model serves two execution modes over the same KV-cache prefix:
///
/// 1. `streamFastAction(messages:)` disables CoT/thinking (`enable_thinking=False`) and streams
///    content deltas so actions can execute line-by-line.
/// 2. `reflectLowThinking(messages:)` enables thinking at `low` effort and requests JSON output
///    to decide whether to continue and plan the next step.
///
/// `forSession(_:)` creates a lightweight session-isolated client that shares the same
/// `URLSession` (and therefore the same connection pool) with its parent.
public final class UnifiedDualModeLLM: @unchecked Sendable {
    private let cfgLock = NSLock()
    private var _cfg: LLMConfig
    /// Hot-swappable configuration (settings edits take effect without rebuilding the engine).
    public var cfg: LLMConfig {
        get { cfgLock.lock(); defer { cfgLock.unlock() }; return _cfg }
        set { cfgLock.lock(); _cfg = newValue; cfgLock.unlock() }
    }
    public var sessionId: String

    private let session: URLSession
    private let ownsSession: Bool

    private let stateLock = NSLock()
    private var _lastUsage: [String: Any] = [:]
    private var _lastTtftMs: Double?
    private var _dedupChecked = false
    private var _dedupEnabled = false
    private var _uploadedImgKeys: Set<String> = []
    private var _closed = false

    // MARK: Init

    public convenience init(cfg: LLMConfig, sessionId: String? = nil) {
        let session = Self.makeURLSession(cfg: cfg)
        self.init(
            cfg: cfg,
            session: session,
            ownsSession: true,
            sessionId: sessionId ?? Self.generateSessionId()
        )
    }

    private init(cfg: LLMConfig, session: URLSession, ownsSession: Bool, sessionId: String) {
        self._cfg = cfg
        self.session = session
        self.ownsSession = ownsSession
        self.sessionId = sessionId
        Self.ensureLoopbackNoProxy()
    }

    /// Create a lightweight session-isolated client sharing the underlying HTTP connection pool.
    public func forSession(_ sessionId: String) -> UnifiedDualModeLLM {
        let child = UnifiedDualModeLLM(
            cfg: cfg,
            session: session,
            ownsSession: false,
            sessionId: sessionId
        )
        let state = stateLock.withLock { (_dedupChecked, _dedupEnabled) }
        child.stateLock.withLock {
            child._dedupChecked = state.0
            child._dedupEnabled = state.1
        }
        return child
    }

    // MARK: Public state

    public var lastUsage: [String: Any] {
        get { stateLock.withLock { _lastUsage } }
        set { stateLock.withLock { _lastUsage = newValue } }
    }

    public var lastTtftMs: Double? {
        get { stateLock.withLock { _lastTtftMs } }
        set { stateLock.withLock { _lastTtftMs = newValue } }
    }

    public static func generateSessionId() -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "s_" + String(hex.prefix(16))
    }

    // MARK: URL / request plumbing

    private var trimmedBaseURL: String {
        var base = cfg.baseURL
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    /// Base URL without a trailing `/v1`, used for the dedup proxy's admin endpoints.
    private func baseRoot() -> String {
        var base = trimmedBaseURL
        if base.hasSuffix("/v1") { base = String(base.dropLast(3)) }
        return base
    }

    private func endpoint() -> String {
        "\(trimmedBaseURL)/chat/completions"
    }

    private func headers() -> [String: String] {
        var headers: [String: String] = [
            "Content-Type": "application/json",
            "X-SkyDive-Session-Id": sessionId,
        ]
        if let key = cfg.apiKey(), !key.isEmpty {
            headers["Authorization"] = "Bearer \(key)"
        }
        return headers
    }

    private func makeRequest(
        urlString: String,
        method: String,
        includeHeaders: Bool
    ) throws -> URLRequest {
        guard let url = URL(string: urlString) else {
            throw LLMClientError("Invalid LLM URL: \(urlString)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = max(1.0, cfg.timeoutS)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if includeHeaders {
            for (key, value) in headers() {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        return request
    }

    private func makeJSONRequest(urlString: String, payload: [String: Any]) throws -> URLRequest {
        var request = try makeRequest(urlString: urlString, method: "POST", includeHeaders: true)
        request.httpBody = try Self.encodeJSON(payload)
        return request
    }

    private func makeChatRequest(payload: [String: Any]) throws -> URLRequest {
        try makeJSONRequest(urlString: endpoint(), payload: payload)
    }

    // MARK: Dedup state

    private func setDedupState(checked: Bool, enabled: Bool) {
        stateLock.withLock {
            _dedupChecked = checked
            _dedupEnabled = enabled
        }
    }

    private func dedupState() -> (checked: Bool, enabled: Bool) {
        stateLock.withLock { (_dedupChecked, _dedupEnabled) }
    }

    private func uploadedKeysSnapshot() -> Set<String> {
        stateLock.withLock { _uploadedImgKeys }
    }

    private func addUploadedKeys(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        stateLock.withLock { _uploadedImgKeys.formUnion(keys) }
    }

    private func removeUploadedKeys(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        stateLock.withLock { _uploadedImgKeys.subtract(keys) }
    }

    private func clearUploadedKeys() {
        stateLock.withLock { _uploadedImgKeys.removeAll() }
    }

    private func markClosed() -> Bool {
        stateLock.withLock {
            if _closed { return false }
            _closed = true
            return true
        }
    }

    // MARK: Payload builders (public for tests)

    public func buildFastActionPayload(messages: [[String: Any]]) -> [String: Any] {
        var templateKwargs: [String: Any] = ["enable_thinking": false]
        if cfg.dialect.lowercased() == "deepseek" {
            templateKwargs["thinking_mode"] = "chat"
        }
        return [
            "model": cfg.model,
            "messages": messages,
            "stream": true,
            "stream_options": ["include_usage": true],
            "max_tokens": cfg.actionMaxTokens,
            "temperature": 0.1,
            "chat_template_kwargs": templateKwargs,
        ]
    }

    public func buildLowReflectPayload(messages: [[String: Any]]) -> [String: Any] {
        var templateKwargs: [String: Any] = [
            "enable_thinking": true,
            "reasoning_effort": cfg.reflectReasoningEffort,
        ]
        var payload: [String: Any] = [
            "model": cfg.model,
            "messages": messages,
            "stream": false,
            "temperature": 0.2,
            "max_tokens": cfg.reflectMaxTokens,
            "response_format": ["type": "json_object"],
            "chat_template_kwargs": templateKwargs,
        ]
        if cfg.dialect.lowercased() == "deepseek" {
            templateKwargs["thinking_mode"] = "thinking"
            payload["chat_template_kwargs"] = templateKwargs
        } else {
            payload["reasoning_effort"] = cfg.reflectReasoningEffort
        }
        return payload
    }

    // MARK: Dedup probe

    private func ensureDedupProbe() async -> Bool {
        let state = dedupState()
        if state.checked { return state.enabled }
        setDedupState(checked: true, enabled: false)
        do {
            var request = try makeRequest(
                urlString: "\(baseRoot())/_dedup_health",
                method: "GET",
                includeHeaders: false
            )
            request.timeoutInterval = 1.5
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse,
               http.statusCode == 200,
               let obj = AgentJSON.object(from: data),
               (obj["image_dedup"] as? Bool) == true {
                setDedupState(checked: true, enabled: true)
                print("[LLM] Image-dedup proxy detected at \(baseRoot()) (1x upload per frame)")
                return true
            }
        } catch {
            // Best-effort probe; a missing proxy simply disables dedup.
        }
        setDedupState(checked: true, enabled: false)
        return false
    }

    // MARK: Image compression (cache:// references)

    /// Replace previously uploaded base64 screenshots with `cache://<sha256>` references.
    private func compressImages(
        _ messages: [[String: Any]],
        forceUploadKeys: Set<String>? = nil
    ) -> ([[String: Any]], [String]) {
        guard dedupState().enabled else { return (messages, []) }
        let force = forceUploadKeys ?? []
        let uploaded = uploadedKeysSnapshot()
        var newlySent: [String] = []
        var outMsgs: [[String: Any]] = []
        outMsgs.reserveCapacity(messages.count)

        for msg in messages {
            guard let content = msg["content"] as? [Any] else {
                outMsgs.append(msg)
                continue
            }
            var newParts: [Any] = []
            newParts.reserveCapacity(content.count)
            var changed = false
            for part in content {
                if let partDict = part as? [String: Any],
                   (partDict["type"] as? String) == "image_url",
                   let imageURL = partDict["image_url"] as? [String: Any],
                   let url = imageURL["url"] as? String,
                   url.hasPrefix("data:image/") {
                    let key = Self.imageCacheKey(url)
                    changed = true
                    if uploaded.contains(key) && !force.contains(key) {
                        newParts.append([
                            "type": "image_url",
                            "image_url": ["url": "cache://\(key)"],
                        ])
                    } else {
                        newParts.append([
                            "type": "image_url",
                            "image_url": ["url": url, "cache_key": key],
                        ])
                        newlySent.append(key)
                    }
                    continue
                }
                newParts.append(part)
            }
            if changed {
                var updated = msg
                updated["content"] = newParts
                outMsgs.append(updated)
            } else {
                outMsgs.append(msg)
            }
        }
        return (outMsgs, newlySent)
    }

    // MARK: Fast action streaming

    public func streamFastAction(messages: [[String: Any]]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [self] in
                do {
                    try await runFastActionStream(messages: messages, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runFastActionStream(
        messages: [[String: Any]],
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        _ = await ensureDedupProbe()
        lastUsage = [:]
        lastTtftMs = nil
        let t0 = Self.nowNanos()

        var forceKeys: Set<String>? = nil
        attempts: for attempt in 0..<2 {
            let (wireMsgs, newlySent) = compressImages(messages, forceUploadKeys: forceKeys)
            let payload = buildFastActionPayload(messages: wireMsgs)
            let request = try makeChatRequest(payload: payload)
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LLMClientError("Fast action LLM returned a non-HTTP response")
            }
            let status = http.statusCode

            if status == 409 && attempt == 0 {
                let rawErr = (try? await Self.collectBytes(bytes)) ?? Data()
                let missing = Self.missingKeys(from: rawErr) ?? uploadedKeysSnapshot()
                removeUploadedKeys(missing)
                let remaining = uploadedKeysSnapshot()
                forceKeys = missing.isEmpty ? remaining : missing
                continue
            }
            if status >= 400 {
                let body = (try? await Self.collectBytes(bytes)) ?? Data()
                throw LLMClientError(
                    "Fast action LLM HTTP \(status): \(Self.truncate(Self.decode(body), 300))"
                )
            }

            addUploadedKeys(newlySent)

            for try await rawLine in bytes.lines {
                if Task.isCancelled { break }
                var line = rawLine
                if line.hasSuffix("\r") { line.removeLast() }
                if line.isEmpty || !line.hasPrefix("data:") { continue }
                let dataStr = String(line.dropFirst(5))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if dataStr == "[DONE]" { break }
                guard let evData = dataStr.data(using: .utf8),
                      let ev = (try? JSONSerialization.jsonObject(with: evData)) as? [String: Any]
                else { continue }
                if let err = ev["error"], !(err is NSNull) {
                    // Normal stream completion would flush a potentially truncated action.
                    throw LLMClientError("Fast action LLM stream error")
                }
                if let usage = ev["usage"] as? [String: Any] {
                    lastUsage = usage
                }
                guard let choices = ev["choices"] as? [Any],
                      let first = choices.first as? [String: Any]
                else { continue }
                let delta = first["delta"] as? [String: Any] ?? [:]
                if let content = delta["content"] as? String, !content.isEmpty {
                    if lastTtftMs == nil {
                        lastTtftMs = Self.msSince(t0)
                    }
                    continuation.yield(content)
                }
            }
            break attempts
        }
    }

    // MARK: Low-thinking reflection

    public func reflectLowThinking(messages: [[String: Any]]) async throws -> LLMCallResult {
        _ = await ensureDedupProbe()
        let t0 = Self.nowNanos()

        var forceKeys: Set<String>? = nil
        var status = 0
        var bodyData = Data()
        var wireMsgs = messages
        var newlySent: [String] = []

        for attempt in 0..<2 {
            let (compressed, sent) = compressImages(messages, forceUploadKeys: forceKeys)
            wireMsgs = compressed
            newlySent = sent
            let payload = buildLowReflectPayload(messages: compressed)
            let request = try makeChatRequest(payload: payload)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LLMClientError("Reflection LLM returned a non-HTTP response")
            }
            status = http.statusCode
            bodyData = data

            if status == 409 && attempt == 0 {
                let missing = Self.missingKeys(from: data) ?? uploadedKeysSnapshot()
                removeUploadedKeys(missing)
                let remaining = uploadedKeysSnapshot()
                forceKeys = missing.isEmpty ? remaining : missing
                continue
            }
            if status < 400 {
                addUploadedKeys(newlySent)
            }
            break
        }

        var elapsedMs = Self.msSince(t0)
        if status >= 400 {
            throw LLMClientError(
                "Reflection LLM HTTP \(status): \(Self.truncate(Self.decode(bodyData), 300))"
            )
        }
        guard let data = AgentJSON.object(from: bodyData) else {
            throw LLMClientError(
                "Reflection LLM invalid JSON: \(Self.truncate(Self.decode(bodyData), 300))"
            )
        }

        let usage = (data["usage"] as? [String: Any]) ?? [:]
        lastUsage = usage
        let choices = (data["choices"] as? [Any]) ?? []
        var content = ""
        var reasoning = ""
        if let first = choices.first as? [String: Any],
           let msg = first["message"] as? [String: Any] {
            content = ((msg["content"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawReasoning = (msg["reasoning_content"] as? String)
                ?? (msg["reasoning"] as? String)
                ?? ""
            reasoning = rawReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if content.isEmpty {
            // Reasoning hit reflect_max_tokens inside  thinking; rescue strict JSON immediately
            // with thinking disabled.
            var rescueMsgs = wireMsgs
            rescueMsgs.append([
                "role": "user",
                "content": "[Completed reasoning excerpt]\n\(String(reasoning.suffix(2000)))\n\n"
                    + "Output ONLY the final valid JSON object with exact keys: "
                    + "task_completed, should_continue, next_action_plan.",
            ])
            var rescuePayload = buildFastActionPayload(messages: rescueMsgs)
            rescuePayload["stream"] = false
            rescuePayload["stream_options"] = nil
            rescuePayload["max_tokens"] = 512
            rescuePayload["response_format"] = ["type": "json_object"]

            let rescueRequest = try makeChatRequest(payload: rescuePayload)
            let (rescueData, rescueResponse) = try await session.data(for: rescueRequest)
            if let http = rescueResponse as? HTTPURLResponse, http.statusCode < 400,
               let obj = AgentJSON.object(from: rescueData),
               let rescueChoices = obj["choices"] as? [Any],
               let first = rescueChoices.first as? [String: Any],
               let msg = first["message"] as? [String: Any] {
                content = ((msg["content"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            elapsedMs = Self.msSince(t0)
        }

        return LLMCallResult(
            content: content,
            reasoningContent: reasoning,
            elapsedMs: elapsedMs,
            ttftMs: nil,
            usage: usage
        )
    }

    // MARK: KV-cache prefill

    /// Warm-up prefill request (`max_tokens=1`) to populate the GPU KV cache after a window rollover.
    ///
    /// For dual-template endpoints where the `chat` and `thinking` templates use distinct prefix
    /// headers, warms BOTH the fast (`chat`) and slow (`thinking/low`) prefix trees so the next
    /// fast AND slow calls both hit 100% of the rolled-over KV cache immediately.
    ///
    /// Best-effort: transport/HTTP failures are swallowed (the Python client propagates them).
    public func prefillCache(messages: [[String: Any]]) async -> Double {
        _ = await ensureDedupProbe()

        var reqMsgs = messages
        if reqMsgs.isEmpty || (reqMsgs.last?["role"] as? String) != "user" {
            reqMsgs.append(["role": "user", "content": "[PREFILL]"])
        }
        let (compressed, newlySent) = compressImages(reqMsgs)

        var fastPayload = buildFastActionPayload(messages: compressed)
        fastPayload["stream"] = false
        fastPayload["stream_options"] = nil
        fastPayload["max_tokens"] = 1

        let t0 = Self.nowNanos()
        if cfg.dialect.lowercased() == "deepseek" {
            var slowPayload = buildLowReflectPayload(messages: compressed)
            slowPayload["response_format"] = nil
            slowPayload["max_tokens"] = 1
            let fastBody = fastPayload
            let slowBody = slowPayload
            async let fast: Void = sendPrefill(fastBody)
            async let slow: Void = sendPrefill(slowBody)
            _ = await (fast, slow)
        } else {
            await sendPrefill(fastPayload)
        }
        addUploadedKeys(newlySent)
        return Self.msSince(t0)
    }

    private func sendPrefill(_ payload: [String: Any]) async {
        do {
            let request = try makeChatRequest(payload: payload)
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                // Best-effort warm-up: HTTP failures are ignored, mirroring the non-throwing
                // `prefillCache(messages:)` contract.
                return
            }
        } catch {
            // Best-effort warm-up.
        }
    }

    // MARK: Model introspection

    /// Query the OpenAI-compatible `/models` endpoint to read the deployed server's
    /// `max_model_len` (best-effort).
    public func detectMaxModelLen() async -> Int? {
        do {
            var request = try makeRequest(
                urlString: "\(trimmedBaseURL)/models",
                method: "GET",
                includeHeaders: true
            )
            request.timeoutInterval = 3.0
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
                return nil
            }
            guard let obj = AgentJSON.object(from: data) else { return nil }
            let items = (obj["data"] as? [Any]) ?? []
            for item in items {
                guard let dict = item as? [String: Any],
                      (dict["id"] as? String) == cfg.model,
                      let value = Self.intValue(dict["max_model_len"]),
                      value > 0
                else { continue }
                return value
            }
            for item in items {
                guard let dict = item as? [String: Any],
                      let value = Self.intValue(dict["max_model_len"])
                else { continue }
                return value
            }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: Cleanup

    /// Best-effort cleanup of this session's image-dedup bucket on the remote proxy.
    public func releaseRemoteSession() async {
        let state = dedupState()
        guard state.enabled, !uploadedKeysSnapshot().isEmpty else { return }
        defer { clearUploadedKeys() }
        do {
            var request = try makeRequest(
                urlString: "\(baseRoot())/_dedup_session/\(sessionId)",
                method: "DELETE",
                includeHeaders: true
            )
            request.timeoutInterval = 2.0
            _ = try await session.data(for: request)
        } catch {
            // Best-effort cleanup.
        }
    }

    public func aclose() async {
        await releaseRemoteSession()
        guard ownsSession, markClosed() else { return }
        session.finishTasksAndInvalidate()
    }

    // MARK: - Static helpers

    private static func makeURLSession(cfg: LLMConfig) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = max(1.0, cfg.timeoutS)
        // Keep the resource timeout generous so long SSE streams are not cut short.
        configuration.timeoutIntervalForResource = 60 * 60 * 24
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpMaximumConnectionsPerHost = 8
        if isLoopback(cfg.baseURL) {
            // Prevent macOS system proxies (ClashX/Surge/...) from intercepting 127.0.0.1 tunnels.
            configuration.connectionProxyDictionary = [:]
        }
        return URLSession(configuration: configuration)
    }

    private static func isLoopback(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    /// Prevent macOS system proxies from intercepting local 127.0.0.1/localhost LLM tunnels.
    private static func ensureLoopbackNoProxy() {
        for key in ["NO_PROXY", "no_proxy"] {
            let current = getenv(key).map { String(cString: $0) } ?? ""
            var items = current
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            var changed = false
            for host in ["127.0.0.1", "localhost", "::1"] where !items.contains(host) {
                items.append(host)
                changed = true
            }
            if changed {
                setenv(key, items.joined(separator: ","), 1)
            }
        }
    }

    private static func imageCacheKey(_ url: String) -> String {
        let digest = SHA256.hash(data: Data(url.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(24))
    }

    private static func encodeJSON(_ payload: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(payload) else {
            throw LLMClientError("LLM payload is not a valid JSON object")
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private static func missingKeys(from data: Data) -> Set<String>? {
        guard let obj = AgentJSON.object(from: data) else { return nil }
        guard let raw = obj["missing_keys"] as? [Any] else { return nil }
        return Set(raw.compactMap { $0 as? String })
    }

    private static func collectBytes(_ bytes: URLSession.AsyncBytes) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
        }
        return data
    }

    private static func decode(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    private static func truncate(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit))
    }

    private static func intValue(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let double = value as? Double { return Int(double) }
        return nil
    }

    private static func nowNanos() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    private static func msSince(_ startNanos: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- startNanos) / 1_000_000.0
    }
}
