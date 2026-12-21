import Foundation

// MARK: - Lightweight energy VAD + online ASR (native port of audio/vad.py & audio/asr.py)

public struct AgentVADEvent: Sendable {
    public enum Kind: String, Sendable { case speechStart = "speech_start", speechChunk = "speech_chunk", speechPartial = "speech_partial", speechEnd = "speech_end" }
    public let kind: Kind
    public let pcm: Data
    public let durationMs: Double
    public let speechProb: Double?
}

public enum AgentAudioMath {
    public static func rmsDbfs(_ pcm16: Data) -> Double {
        let count = pcm16.count / 2
        guard count > 0 else { return -120.0 }
        var sumSq = 0.0
        pcm16.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            for i in 0..<count {
                let s = Double(Int16(littleEndian: ptr[i]))
                sumSq += s * s
            }
        }
        let mean = sumSq / Double(count)
        if mean <= 0 { return -120.0 }
        return 20.0 * log10(sqrt(mean) / 32768.0)
    }

    /// Linear-interpolated PCM16 mono resampler (24 kHz -> 16 kHz).
    public static func resamplePCM16(_ pcm: Data, srcRate: Int, dstRate: Int) -> Data {
        if srcRate == dstRate || pcm.count < 4 { return pcm }
        let nSrc = pcm.count / 2
        let nDst = max(1, Int((Double(nSrc) * Double(dstRate) / Double(srcRate)).rounded()))
        let src = pcm.withUnsafeBytes { raw -> [Int16] in
            let ptr = raw.bindMemory(to: Int16.self)
            return (0..<nSrc).map { Int16(littleEndian: ptr[$0]) }
        }
        var out = [Int16](repeating: 0, count: nDst)
        for i in 0..<nDst {
            let pos = Double(i) * Double(nSrc) / Double(nDst)
            let idx = min(nSrc - 1, Int(pos))
            let frac = pos - Double(idx)
            let a = Double(src[idx])
            let b = Double(src[min(nSrc - 1, idx + 1)])
            let v = a + (b - a) * frac
            out[i] = Int16(max(-32768.0, min(32767.0, v.rounded())))
        }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func pcmToWAV(_ pcm: Data, rate: Int) -> Data {
        var out = Data()
        let byteRate = rate * 2
        let dataSize = UInt32(pcm.count)
        let chunkSize = UInt32(36 + pcm.count)
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)] }
        func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
        out.append("RIFF".data(using: .ascii)!)
        out.append(contentsOf: le32(chunkSize))
        out.append("WAVEfmt ".data(using: .ascii)!)
        out.append(contentsOf: le32(16))
        out.append(contentsOf: le16(1))
        out.append(contentsOf: le16(1))
        out.append(contentsOf: le32(UInt32(rate)))
        out.append(contentsOf: le32(UInt32(byteRate)))
        out.append(contentsOf: le16(2))
        out.append(contentsOf: le16(16))
        out.append("data".data(using: .ascii)!)
        out.append(contentsOf: le32(dataSize))
        out.append(pcm)
        return out
    }
}

public final class EnergyVAD {
    private let cfg: VADConfig
    private let bytesPerMs: Double
    private var _inSpeech = false
    private var voicedMs = 0.0
    private var silenceMs = 0.0
    private var preRoll = Data()
    private var utterance = Data()
    private var lastPartialMs = 0.0

    public init(cfg: VADConfig = VADConfig()) {
        self.cfg = cfg
        self.bytesPerMs = Double(cfg.sampleRate) * 2.0 / 1000.0
    }

    public var inSpeech: Bool { _inSpeech }

    public func reset() {
        _inSpeech = false
        voicedMs = 0
        silenceMs = 0
        preRoll.removeAll()
        utterance.removeAll()
        lastPartialMs = 0
    }

    public func feed(_ pcm16: Data) -> [AgentVADEvent] {
        guard pcm16.count >= 2 else { return [] }
        let usable = pcm16.count - (pcm16.count % 2)
        let chunk = pcm16.prefix(usable)
        let durMs = Double(chunk.count) / bytesPerMs
        let voiced = AgentAudioMath.rmsDbfs(Data(chunk)) >= cfg.speechDbfs
        var events: [AgentVADEvent] = []

        if !_inSpeech {
            if voiced {
                voicedMs += durMs
                preRoll.append(chunk)
                if voicedMs >= Double(cfg.startMs) {
                    _inSpeech = true
                    silenceMs = 0
                    lastPartialMs = 0
                    let initial = preRoll
                    preRoll.removeAll()
                    utterance = initial
                    events.append(AgentVADEvent(kind: .speechStart, pcm: initial, durationMs: Double(initial.count) / bytesPerMs, speechProb: nil))
                }
            } else {
                voicedMs = 0
                preRoll.removeAll()
            }
            return events
        }

        utterance.append(chunk)
        let totalMs = Double(utterance.count) / bytesPerMs
        if voiced {
            silenceMs = 0
            events.append(AgentVADEvent(kind: .speechChunk, pcm: Data(chunk), durationMs: durMs, speechProb: nil))
            if cfg.streamingPartial && totalMs >= Double(cfg.partialMinMs) && (totalMs - lastPartialMs) >= Double(cfg.partialIntervalMs) {
                lastPartialMs = totalMs
                events.append(AgentVADEvent(kind: .speechPartial, pcm: utterance, durationMs: totalMs, speechProb: nil))
            }
        } else {
            silenceMs += durMs
            if silenceMs >= Double(cfg.hangoverMs) {
                let full = utterance
                reset()
                events.append(AgentVADEvent(kind: .speechEnd, pcm: full, durationMs: totalMs, speechProb: nil))
            } else {
                events.append(AgentVADEvent(kind: .speechChunk, pcm: Data(chunk), durationMs: durMs, speechProb: nil))
            }
        }
        return events
    }

    public func flush() -> [AgentVADEvent] {
        guard _inSpeech, !utterance.isEmpty else { reset(); return [] }
        let full = utterance
        let totalMs = Double(full.count) / bytesPerMs
        reset()
        return [AgentVADEvent(kind: .speechEnd, pcm: full, durationMs: totalMs, speechProb: nil)]
    }
}

public struct AgentASREvent: Sendable {
    public var text: String
    public var isFinal: Bool
    public var elapsedMs: Double
}

public enum AgentASR {
    public static func effectiveMode(_ cfg: ASRConfig) -> String {
        let mode = AgentConfigDefaults.normalizeASRMode(cfg.mode)
        if mode == "auto" { return cfg.apiKey() != nil ? "http" : "apple" }
        return mode
    }

    public static func displayName(_ cfg: ASRConfig) -> String {
        let m = effectiveMode(cfg)
        if m == "apple" { return "apple:SFSpeechRecognizer" }
        if m == "ws" { return "ws:\(cfg.model)" }
        if m == "mock" { return "mock" }
        return "http:\(cfg.model)"
    }

    public static func transcribe(_ pcm: Data, rate: Int, cfg: ASRConfig) async throws -> AgentASREvent {
        let t0 = Date().timeIntervalSince1970
        let mode = effectiveMode(cfg)
        if mode == "apple" {
            throw NSError(domain: "MiniSkydive", code: 30, userInfo: [NSLocalizedDescriptionKey: "当前已使用系统自带的语音识别。"])
        }
        if mode == "mock" {
            return AgentASREvent(text: "Open the browser and search", isFinal: true, elapsedMs: 1.0)
        }
        if mode == "ws" {
            return try await transcribeWS(pcm: pcm, rate: rate, cfg: cfg, t0: t0)
        }
        return try await transcribeHTTP(pcm: pcm, rate: rate, cfg: cfg, t0: t0)
    }

    private static func transcribeHTTP(pcm: Data, rate: Int, cfg: ASRConfig, t0: Double) async throws -> AgentASREvent {
        guard let url = URL(string: cfg.endpoint) else {
            throw NSError(domain: "MiniSkydive", code: 31, userInfo: [NSLocalizedDescriptionKey: "语音识别接口地址无效，请检查设置。"])
        }
        if url.path.hasSuffix("/chat/completions") {
            return try await transcribeChatAudio(pcm: pcm, rate: rate, cfg: cfg, url: url, t0: t0)
        }
        let boundary = "----MiniSkydiveBoundary\(UUID().uuidString)"
        var body = Data()
        func append(_ s: String) { body.append(s.data(using: .utf8)!) }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(cfg.model)\r\n")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n")
        if !cfg.language.isEmpty {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\n\(cfg.language)\r\n")
        }
        let wav = AgentAudioMath.pcmToWAV(pcm, rate: rate)
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"utterance.wav\"\r\nContent-Type: audio/wav\r\n\r\n")
        body.append(wav)
        append("\r\n--\(boundary)--\r\n")

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = max(1.0, cfg.timeoutS)
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let key = cfg.apiKey() {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = body
        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = max(1.0, cfg.timeoutS)
        sessionCfg.timeoutIntervalForResource = max(1.0, cfg.timeoutS)
        let session = URLSession(configuration: sessionCfg)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req)
        let elapsed = (Date().timeIntervalSince1970 - t0) * 1000.0
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw asrHTTPError(status: http.statusCode, data: data)
        }
        var text = ""
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            text = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return AgentASREvent(text: text, isFinal: true, elapsedMs: elapsed)
    }

    /// Audio-capable Chat Completions (e.g. Alibaba Bailian qwen3-asr-flash):
    /// the WAV utterance is sent as a base64 data URI and the text comes back
    /// in `choices[0].message.content`.
    private static func transcribeChatAudio(pcm: Data, rate: Int, cfg: ASRConfig, url: URL, t0: Double) async throws -> AgentASREvent {
        let wav = AgentAudioMath.pcmToWAV(pcm, rate: rate)
        let dataURI = "data:audio/wav;base64," + wav.base64EncodedString()
        var asrOptions: [String: Any] = ["enable_itn": true]
        if !cfg.language.isEmpty { asrOptions["language"] = cfg.language }
        let payload: [String: Any] = [
            "model": cfg.model,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "input_audio",
                            "input_audio": ["data": dataURI],
                        ],
                    ],
                ],
            ],
            "stream": false,
            "asr_options": asrOptions,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = max(1.0, cfg.timeoutS)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = cfg.apiKey() {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = max(1.0, cfg.timeoutS)
        sessionCfg.timeoutIntervalForResource = max(1.0, cfg.timeoutS)
        let session = URLSession(configuration: sessionCfg)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req)
        let elapsed = (Date().timeIntervalSince1970 - t0) * 1000.0
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw asrHTTPError(status: http.statusCode, data: data)
        }
        var text = ""
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let choices = obj["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any] {
                if let content = message["content"] as? String {
                    text = content
                } else if let parts = message["content"] as? [[String: Any]] {
                    text = parts.compactMap { $0["text"] as? String }.joined()
                }
            }
            if text.isEmpty, let fallback = obj["text"] as? String { text = fallback }
        }
        return AgentASREvent(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            isFinal: true,
            elapsedMs: elapsed
        )
    }

    private static func asrHTTPError(status: Int, data: Data) -> NSError {
        var detail = String(data: data, encoding: .utf8) ?? ""
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = obj["error"] as? [String: Any], let message = error["message"] as? String {
                detail = message
            } else if let message = obj["message"] as? String {
                detail = message
            }
        }
        return NSError(
            domain: "MiniSkydive",
            code: status,
            userInfo: [NSLocalizedDescriptionKey: "ASR HTTP \(status): \(String(detail.prefix(200)))"]
        )
    }

    private static func transcribeWS(pcm: Data, rate: Int, cfg: ASRConfig, t0: Double) async throws -> AgentASREvent {
        var raw = cfg.endpoint
        if raw.hasPrefix("http://") { raw = "ws://" + raw.dropFirst("http://".count) }
        else if raw.hasPrefix("https://") { raw = "wss://" + raw.dropFirst("https://".count) }
        guard var comps = URLComponents(string: raw) else {
            throw NSError(domain: "MiniSkydive", code: 32, userInfo: [NSLocalizedDescriptionKey: "语音识别接口地址无效，请检查设置。"])
        }
        var items = comps.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "model", value: cfg.model),
            URLQueryItem(name: "sample_rate", value: String(rate)),
            URLQueryItem(name: "language", value: cfg.language),
        ])
        comps.queryItems = items
        guard let url = comps.url else {
            throw NSError(domain: "MiniSkydive", code: 32, userInfo: [NSLocalizedDescriptionKey: "语音识别接口地址无效，请检查设置。"])
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = max(1.0, cfg.timeoutS)
        if let key = cfg.apiKey() { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let task = URLSession.shared.webSocketTask(with: req)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }
        let step = max(2, Int(Double(rate) * 0.1) * 2)
        var offset = 0
        while offset < pcm.count {
            let end = min(pcm.count, offset + step)
            try await task.send(.data(pcm.subdata(in: offset..<end)))
            offset = end
        }
        try await task.send(.string("{\"type\":\"eof\"}"))
        var finals: [String] = []
        var lastPartial = ""
        while true {
            let msg = try await task.receive()
            guard case .string(let text) = msg, let obj = AgentJSON.object(from: text) else { continue }
            let val = (obj["final"] as? String) ?? (obj["text"] as? String) ?? (obj["transcript"] as? String) ?? (obj["partial"] as? String) ?? ""
            let t = val.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { continue }
            let isFinal = (obj["is_final"] as? Bool ?? false) || (obj["final"] as? Bool ?? false) || (obj["type"] as? String == "final")
            if isFinal {
                finals.append(t)
                lastPartial = ""
                break
            } else {
                lastPartial = t
            }
        }
        let elapsed = (Date().timeIntervalSince1970 - t0) * 1000.0
        return AgentASREvent(text: (finals + (lastPartial.isEmpty ? [] : [lastPartial])).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines), isFinal: true, elapsedMs: elapsed)
    }
}
