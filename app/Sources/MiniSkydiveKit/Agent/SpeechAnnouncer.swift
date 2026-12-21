import CFNetwork
import Foundation

/// Native text-to-speech announcer for assistant replies.
/// Default provider is Edge-TTS (synthesized over WebSocket into MP3, played with afplay).
/// Any Edge failure automatically falls back to the macOS system `say` voice.
public final class SpeechAnnouncer: NSObject, @unchecked Sendable {
    public struct EdgeVoice: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public static let edgeVoices: [EdgeVoice] = [
        .init(id: "zh-CN-XiaoxiaoNeural", name: "晓晓（女声·温暖）"),
        .init(id: "zh-CN-XiaoyiNeural", name: "晓伊（女声·活泼）"),
        .init(id: "zh-CN-YunxiNeural", name: "云希（男声·阳光）"),
        .init(id: "zh-CN-YunjianNeural", name: "云健（男声·浑厚）"),
        .init(id: "zh-CN-YunyangNeural", name: "云扬（男声·新闻）"),
        .init(id: "zh-CN-YunxiaNeural", name: "云夏（男声·可爱）"),
        .init(id: "zh-CN-liaoning-XiaobeiNeural", name: "晓北（东北话）"),
        .init(id: "zh-CN-shaanxi-XiaoniNeural", name: "晓妮（陕西话）"),
    ]

    public static let defaultEdgeVoice = "zh-CN-XiaoxiaoNeural"

    /// Called on the main queue when playback starts or finishes.
    public var onSpeakingChanged: ((Bool) -> Void)?

    private let lock = NSLock()
    private var _enabled = true
    private var _provider = "edge"
    private var _edgeVoice = SpeechAnnouncer.defaultEdgeVoice
    private var generation = 0
    private var playerProcess: Process?
    private var playbackTempFile: URL?
    private var systemProcess: Process?
    private var activeTask: Task<Void, Never>?
    private let wsSession: URLSession

    public override init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        cfg.waitsForConnectivity = false
        // URLSession's WebSocket task does not always inherit the system proxy for wss://,
        // so copy the enabled HTTP/HTTPS proxy settings explicitly.
        if let sys = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] {
            var proxy: [String: Any] = [:]
            for (enableKey, hostKey, portKey) in [
                ("HTTPEnable", "HTTPProxy", "HTTPPort"),
                ("HTTPSEnable", "HTTPSProxy", "HTTPSPort"),
            ] {
                let enabled = (sys[enableKey] as? NSNumber)?.intValue ?? 0
                if enabled == 1, let host = sys[hostKey] as? String, !host.isEmpty,
                   let port = (sys[portKey] as? NSNumber)?.intValue, port > 0 {
                    proxy[enableKey] = 1
                    proxy[hostKey] = host
                    proxy[portKey] = port
                }
            }
            if !proxy.isEmpty { cfg.connectionProxyDictionary = proxy }
        }
        self.wsSession = URLSession(configuration: cfg)
        super.init()
    }

    public func configure(enabled: Bool, provider: String, edgeVoice: String) {
        lock.lock()
        _enabled = enabled
        _provider = provider == "system" ? "system" : "edge"
        if !edgeVoice.isEmpty { _edgeVoice = edgeVoice }
        let shouldStop = !enabled
        lock.unlock()
        if shouldStop { stop() }
    }

    public func stop() {
        stopInternal(notify: true)
    }

    private func stopInternal(notify: Bool) {
        lock.lock()
        generation += 1
        let t = activeTask
        activeTask = nil
        let p = playerProcess
        playerProcess = nil
        let tmp = playbackTempFile
        playbackTempFile = nil
        let proc = systemProcess
        systemProcess = nil
        let wasActive = t != nil || p != nil || proc != nil
        lock.unlock()
        t?.cancel()
        if let p, p.isRunning { p.terminate() }
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
        if let proc, proc.isRunning { proc.terminate() }
        if notify && wasActive {
            DispatchQueue.main.async { [weak self] in self?.onSpeakingChanged?(false) }
        }
    }

    public func speak(_ raw: String) {
        let text = Self.sanitize(raw)
        guard !text.isEmpty else { return }
        lock.lock()
        let enabled = _enabled
        let provider = _provider
        let voice = _edgeVoice
        lock.unlock()
        guard enabled else { return }

        stopInternal(notify: false)
        lock.lock()
        generation += 1
        let gen = generation
        lock.unlock()
        notifySpeaking(true, gen: gen)

        if provider == "system" {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.runSystemSay(text, gen: gen)
            }
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.synthesizeEdge(text: text, voice: voice)
                try Task.checkCancellation()
                guard self.isCurrent(gen) else { return }
                self.playMP3(data, gen: gen, fallbackText: text)
            } catch {
                if Task.isCancelled { return }
                guard self.isCurrent(gen) else { return }
                print("[TTS] Edge-TTS failed, falling back to system voice: \(error.localizedDescription)")
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    self?.runSystemSay(text, gen: gen)
                }
            }
        }
        lock.lock()
        if gen == generation { activeTask = task } else { task.cancel() }
        lock.unlock()
    }

    private func isCurrent(_ gen: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return gen == generation
    }

    private func playMP3(_ data: Data, gen: Int, fallbackText text: String) {
        guard isCurrent(gen) else { return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("miniskydive_tts_\(UUID().uuidString).mp3")
        do {
            try data.write(to: tmp, options: .atomic)
        } catch {
            fallbackToSystem(text, gen: gen)
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        proc.arguments = [tmp.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] p in
            try? FileManager.default.removeItem(at: tmp)
            guard let self else { return }
            self.lock.lock()
            if self.playerProcess === p { self.playerProcess = nil }
            if self.playbackTempFile == tmp { self.playbackTempFile = nil }
            let status = p.terminationStatus
            let current = (gen == self.generation)
            self.lock.unlock()
            guard current else { return }
            if status != 0 {
                // afplay could not play the file: fall back to the system voice.
                self.fallbackToSystem(text, gen: gen)
            } else {
                self.notifySpeaking(false, gen: gen)
            }
        }
        lock.lock()
        guard gen == generation else {
            lock.unlock()
            try? FileManager.default.removeItem(at: tmp)
            return
        }
        playerProcess = proc
        playbackTempFile = tmp
        lock.unlock()
        do {
            try proc.run()
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            fallbackToSystem(text, gen: gen)
        }
    }

    private func fallbackToSystem(_ text: String, gen: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runSystemSay(text, gen: gen)
        }
    }

    private func notifySpeaking(_ speaking: Bool, gen: Int?) {
        if let gen, !isCurrent(gen) { return }
        DispatchQueue.main.async { [weak self] in
            self?.onSpeakingChanged?(speaking)
        }
    }

    private func runSystemSay(_ text: String, gen: Int) {
        guard isCurrent(gen) else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        var args: [String] = []
        if let v = Self.preferredSystemVoice() {
            args += ["-v", v]
        }
        args.append(text)
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] p in
            guard let self else { return }
            self.lock.lock()
            if self.systemProcess === p { self.systemProcess = nil }
            let current = (gen == self.generation)
            self.lock.unlock()
            if current { self.notifySpeaking(false, gen: gen) }
        }
        lock.lock()
        guard gen == generation else { lock.unlock(); return }
        systemProcess = proc
        lock.unlock()
        do {
            try proc.run()
        } catch {
            print("[TTS] system say failed: \(error.localizedDescription)")
            notifySpeaking(false, gen: gen)
        }
    }

    private static let systemVoiceCache: String? = {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        proc.arguments = ["-v", "?"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let out = String(data: data, encoding: .utf8) ?? ""
            var zhCN: [String] = []
            for line in out.split(separator: "\n") {
                let s = String(line)
                guard let range = s.range(of: "zh_CN") else { continue }
                let name = s[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { zhCN.append(name) }
            }
            if let direct = zhCN.first(where: { $0.lowercased().contains("tingting") || $0.contains("婷婷") }) {
                return direct
            }
            if zhCN.contains("Tingting") { return "Tingting" }
            return zhCN.first
        } catch {
            return nil
        }
    }()

    /// First installed Mandarin voice, preferring Tingting (婷婷).
    public static func preferredSystemVoice() -> String? {
        systemVoiceCache
    }

    /// Turn assistant markdown into clean speakable plain text.
    public static func sanitize(_ raw: String) -> String {
        var s = raw
        // Remove fenced code blocks.
        s = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "`([^`]*)`", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "!\\[[^\\]]*\\]\\([^\\)]*\\)", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^\\)]*\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "https?://\\S+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s{0,3}#{1,6}\\s*", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*[-*+]\\s+", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*\\d+\\.\\s+", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "[*_~>|#]", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 1500 {
            let idx = s.index(s.startIndex, offsetBy: 1500)
            s = String(s[..<idx])
        }
        return s
    }

    // MARK: - Edge-TTS WebSocket protocol

    private static let trustedClientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    private static let chromiumVersion = "143.0.3650.75"

    private static func fullVoiceName(_ short: String) -> String {
        let parts = short.split(separator: "-", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { return short }
        var lang = parts[0]
        var region = parts[1]
        var name = parts[2]
        if let dash = name.firstIndex(of: "-") {
            region += "-" + String(name[..<dash])
            name = String(name[name.index(after: dash)...])
        }
        return "Microsoft Server Speech Text to Speech Voice (\(lang)-\(region), \(name))"
    }

    private static func timestampString(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM dd yyyy HH:mm:ss 'GMT+0000 (Coordinated Universal Time)'"
        return f.string(from: date)
    }

    private static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private func synthesizeEdge(text: String, voice shortVoice: String) async throws -> Data {
        let connId = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let gec = EdgeDRM.secMsGec()
        let version = "2-\(Self.chromiumVersion)"
        let urlStr = "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1?TrustedClientToken=\(Self.trustedClientToken)&ConnectionId=\(connId)&Sec-MS-GEC=\(gec)&Sec-MS-GEC-Version=\(version)"
        guard let url = URL(string: urlStr) else { throw NSError(domain: "TTS", code: 1) }
        var req = URLRequest(url: url)
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold", forHTTPHeaderField: "Origin")
        req.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0", forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("muid=\(EdgeDRM.muid());", forHTTPHeaderField: "Cookie")

        let ws = wsSession.webSocketTask(with: req)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        let ts = Self.timestampString()
        let config = "X-Timestamp:\(ts)\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n{\"context\":{\"synthesis\":{\"audio\":{\"metadataoptions\":{\"sentenceBoundaryEnabled\":\"false\",\"wordBoundaryEnabled\":\"false\"},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}\r\n"
        try await ws.send(.string(config))

        let reqId = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let ssml = "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'><voice name='\(Self.fullVoiceName(shortVoice))'><prosody pitch='+0Hz' rate='+0%' volume='+0%'>\(Self.escapeXML(text))</prosody></voice></speak>"
        let ssmlMsg = "X-RequestId:\(reqId)\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:\(ts)Z\r\nPath:ssml\r\n\r\n\(ssml)"
        try await ws.send(.string(ssmlMsg))

        let timeoutTask = Task {
            try await Task.sleep(nanoseconds: 9_000_000_000)
            ws.cancel(with: .goingAway, reason: nil)
        }
        defer { timeoutTask.cancel() }

        var audio = Data()
        while true {
            try Task.checkCancellation()
            let msg = try await ws.receive()
            switch msg {
            case .string(let s):
                if s.contains("Path:turn.end") {
                    if audio.isEmpty { throw NSError(domain: "TTS", code: 2, userInfo: [NSLocalizedDescriptionKey: "empty audio"]) }
                    return audio
                }
            case .data(let d):
                guard d.count >= 2 else { continue }
                let headerLen = Int(d[d.startIndex]) << 8 | Int(d[d.startIndex + 1])
                let dataStart = 2 + headerLen
                guard dataStart <= d.count else { continue }
                let headerData = d.subdata(in: 2..<dataStart)
                let header = String(data: headerData, encoding: .utf8) ?? ""
                if header.contains("Path:audio") {
                    let payload = d.subdata(in: dataStart..<d.count)
                    if !payload.isEmpty { audio.append(payload) }
                }
            @unknown default:
                break
            }
        }
    }
}

// MARK: - Edge DRM token (Sec-MS-GEC v2) port

private enum EdgeDRM {
    static let winEpoch = 11_644_473_600.0
    static let mask: UInt32 = 0xFFFF_FFFF

    static let shaInitial: [UInt32] = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
    ]
    static let shaState: [UInt32] = [
        0xFD9FBEA2, 0x91243CE7, 0xBE499094, 0xCD2E1E0A,
        0x6C006F49, 0x04BD35AB, 0xFEB0A7E4, 0x03EFFBD2,
    ]
    static let shaSchedule: [UInt32] = [
        0xEB24BF9E, 0x1558691F, 0xA0C09EE2, 0x0CFA32BA,
        0xA622EE8C, 0xD1DD9491, 0xC0DD25A0, 0xF9E70AB6,
        0xF0C31573, 0x7058CE4E, 0x7188E606, 0x00E5AB33,
        0xD258B060, 0x72766564,
    ]
    static let shaRoundConstants: [UInt32] = [
        0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
        0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
        0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
        0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
        0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
        0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
        0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
        0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2,
    ]
    static let shaAdjustment: UInt32 = 0xC9DC06A7
    static let blockConstants: [UInt32] = Array(shaRoundConstants[0..<14]) + [shaAdjustment] + Array(shaRoundConstants[15...])
    static let sigma0Adj: UInt32 = 0x059C0B80
    static let sigma1Adj: UInt32 = 0x000B92C0

    static let cs64Coefficients: [(UInt32, UInt32)] = [
        (0xE82E91B1, 0xB32700D0), (0x44DE24C6, 0x88DFF51D), (0x3BEB65BC, 0x29514038),
        (0xC89C5933, 0xB328CBDF), (0x8D1EC211, 0xD405B4D5), (0x314EF5D5, 0x26E55F3C),
        (0xE92491B1, 0x607801C6), (0xF0A5B9D5, 0x82B2C1FB), (0x06064CF3, 0xFA51A3DA),
        (0xDA79FA60, 0x207CC464), (0xBED20560, 0x3C3C74F3), (0x89F9C9F8, 0xD2D14B61),
        (0x35FA38C6, 0xBB04A2C1), (0xCB49E3C6, 0xC5626167),
    ]
    static let cs64Factor: UInt32 = 0x82893933
    static let cs64Adj0: UInt32 = 0xF2F90B1A
    static let cs64Adj1: UInt32 = 0x0B1A0000

    static func rol16(_ value: UInt32) -> UInt32 {
        (value << 16) | (value >> 16)
    }

    static func sigma0(_ value: UInt32) -> UInt32 {
        let v = UInt64(value)
        return UInt32(truncatingIfNeeded: (v >> 7) ^ (v << 25) ^ (v >> 18) ^ (v << 14) ^ (v >> 3))
    }

    static func sigma1(_ value: UInt32) -> UInt32 {
        let v = UInt64(value)
        return UInt32(truncatingIfNeeded: (v >> 17) ^ (v << 15) ^ (v >> 19) ^ (v << 13) ^ (v >> 10))
    }

    static func sha256Rounds(_ state: [UInt32], _ words: [UInt32], firstRound: Int = 0) -> [UInt32] {
        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        let constants = firstRound == 14 ? blockConstants : shaRoundConstants
        let aligned = min(64, ((firstRound + 7) / 8) * 8)
        func rotr64(_ x: UInt32) -> UInt64 { UInt64(x) * 0x1_0000_0001 }
        func t1(_ h: UInt32, _ e: UInt32, _ g: UInt32, _ f: UInt32, _ const: UInt32, _ word: UInt32) -> UInt64 {
            let re = rotr64(e)
            let rot = (re >> 6) ^ (re >> 11) ^ (re >> 25)
            return UInt64(h) + rot + UInt64(g ^ (e & (f ^ g))) + UInt64(const) + UInt64(word)
        }
        func t2(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> UInt64 {
            let ra = rotr64(a)
            let rot = (ra >> 2) ^ (ra >> 13) ^ (ra >> 22)
            return rot + UInt64((a & b) | (c & (a | b)))
        }
        for index in firstRound..<aligned {
            let e1 = t1(h, e, g, f, constants[index], words[index])
            let e2 = t2(a, b, c)
            let newA = UInt32(truncatingIfNeeded: e1 + e2)
            let newE = UInt32(truncatingIfNeeded: UInt64(d) + e1)
            (a, b, c, d, e, f, g, h) = (newA, a, b, c, newE, e, f, g)
        }
        var index = aligned
        while index < 64 {
            // Unrolled 8-round step equivalent to the obfuscated Python loop.
            do {
                let e1 = t1(h, e, g, f, constants[index], words[index])
                d = UInt32(truncatingIfNeeded: UInt64(d) + e1)
                h = UInt32(truncatingIfNeeded: e1 + t2(a, b, c))
            }
            do {
                let e1 = t1(g, d, f, e, constants[index + 1], words[index + 1])
                c = UInt32(truncatingIfNeeded: UInt64(c) + e1)
                g = UInt32(truncatingIfNeeded: e1 + t2(h, a, b))
            }
            do {
                let e1 = t1(f, c, e, d, constants[index + 2], words[index + 2])
                b = UInt32(truncatingIfNeeded: UInt64(b) + e1)
                f = UInt32(truncatingIfNeeded: e1 + t2(g, h, a))
            }
            do {
                let e1 = t1(e, b, d, c, constants[index + 3], words[index + 3])
                a = UInt32(truncatingIfNeeded: UInt64(a) + e1)
                e = UInt32(truncatingIfNeeded: e1 + t2(f, g, h))
            }
            do {
                let e1 = t1(d, a, c, b, constants[index + 4], words[index + 4])
                h = UInt32(truncatingIfNeeded: UInt64(h) + e1)
                d = UInt32(truncatingIfNeeded: e1 + t2(e, f, g))
            }
            do {
                let e1 = t1(c, h, b, a, constants[index + 5], words[index + 5])
                g = UInt32(truncatingIfNeeded: UInt64(g) + e1)
                c = UInt32(truncatingIfNeeded: e1 + t2(d, e, f))
            }
            do {
                let e1 = t1(b, g, a, h, constants[index + 6], words[index + 6])
                f = UInt32(truncatingIfNeeded: UInt64(f) + e1)
                b = UInt32(truncatingIfNeeded: e1 + t2(c, d, e))
            }
            do {
                let e1 = t1(a, f, h, g, constants[index + 7], words[index + 7])
                e = UInt32(truncatingIfNeeded: UInt64(e) + e1)
                a = UInt32(truncatingIfNeeded: e1 + t2(b, c, d))
            }
            index += 8
        }
        return [a, b, c, d, e, f, g, h]
    }

    static func expandSchedule(_ words: inout [UInt32], from first: Int = 16) {
        for index in first..<64 {
            let x = words[index - 2], y = words[index - 15]
            let s1 = UInt64(sigma1(x))
            let s0 = UInt64(sigma0(y))
            let v = s1 &+ UInt64(words[index - 7]) &+ s0 &+ UInt64(words[index - 16])
            words.append(UInt32(truncatingIfNeeded: v))
        }
    }

    static func sha256Init(_ data: [UInt8]) -> [UInt32] {
        var words: [UInt32] = [UInt32](repeating: 0, count: 14)
        words.append((UInt32(data[0]) << 16) | (UInt32(data[1]) << 8) | UInt32(data[2]))
        words.append((UInt32(data[3]) << 24) | (UInt32(data[4]) << 16) | (UInt32(data[5]) << 8) | UInt32(data[6]))
        for index in 16..<30 {
            var value = UInt64(shaSchedule[index - 16])
            if index - 2 >= 14 {
                var sx = UInt64(sigma1(words[index - 2]))
                if index == 16 { sx ^= UInt64(sigma1Adj) }
                value &+= sx
            }
            if index - 7 >= 14 { value &+= UInt64(words[index - 7]) }
            if index - 15 >= 14 {
                var sy = UInt64(sigma0(words[index - 15]))
                if index == 29 { sy ^= UInt64(sigma0Adj) }
                value &+= sy
            }
            words.append(UInt32(truncatingIfNeeded: value))
        }
        let last = UInt64(sigma1(words[28])) &+ UInt64(words[23]) &+ UInt64(sigma0(words[15])) &+ UInt64(words[14]) &+ UInt64(shaAdjustment) &- UInt64(shaRoundConstants[14])
        words.append(UInt32(truncatingIfNeeded: last))
        expandSchedule(&words, from: 31)
        let working = sha256Rounds(shaState, words, firstRound: 14)
        return zip(shaInitial, working).map { $0 &+ $1 }
    }

    static func sha256Digest(_ data: [UInt8]) -> [UInt8] {
        let length = 57 + data.count
        var padded: [UInt8] = Array(data.dropFirst(7))
        padded.append(0x80)
        let padZeros = (((55 - length) % 64) + 64) % 64
        if padZeros > 0 { padded.append(contentsOf: [UInt8](repeating: 0, count: padZeros)) }
        let bitLen = UInt64(length) * 8
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8(truncatingIfNeeded: bitLen >> UInt64(shift)))
        }
        var state = sha256Init(Array(data.prefix(7)))
        var offset = 0
        while offset < padded.count {
            var words: [UInt32] = []
            for i in 0..<16 {
                let b = offset + i * 4
                let w = (UInt32(padded[b]) << 24) | (UInt32(padded[b + 1]) << 16) | (UInt32(padded[b + 2]) << 8) | UInt32(padded[b + 3])
                words.append(w)
            }
            expandSchedule(&words)
            let working = sha256Rounds(state, words)
            state = zip(state, working).map { $0 &+ $1 }
            offset += 64
        }
        var out: [UInt8] = []
        for w in state {
            out.append(UInt8((w >> 24) & 0xFF))
            out.append(UInt8((w >> 16) & 0xFF))
            out.append(UInt8((w >> 8) & 0xFF))
            out.append(UInt8(w & 0xFF))
        }
        return out
    }

    static func wordsLE4Even(_ bytes: [UInt8]) -> [UInt32] {
        var padded = bytes
        let rem = padded.count % 4
        if rem != 0 { padded.append(contentsOf: [UInt8](repeating: 0, count: 4 - rem)) }
        if padded.isEmpty { return [] }
        var words: [UInt32] = []
        var i = 0
        while i < padded.count {
            words.append(UInt32(padded[i]) | (UInt32(padded[i + 1]) << 8) | (UInt32(padded[i + 2]) << 16) | (UInt32(padded[i + 3]) << 24))
            i += 4
        }
        if words.count % 2 == 1 { words.append(0) }
        return words
    }

    static func cs64Digest(_ data: [UInt8], digest: [UInt8]) -> (UInt32, UInt32) {
        var keyA = (UInt32(digest[0]) | (UInt32(digest[1]) << 8) | (UInt32(digest[2]) << 16) | (UInt32(digest[3]) << 24)) | 1
        var keyB = (UInt32(digest[4]) | (UInt32(digest[5]) << 8) | (UInt32(digest[6]) << 16) | (UInt32(digest[7]) << 24)) | 1
        keyA |= 1; keyB |= 1
        let factors = [keyA &* cs64Factor, keyB &* cs64Factor]
        var terms: [UInt32] = []
        var offsets: [UInt32] = []
        for (index, pair) in cs64Coefficients.enumerated() {
            terms.append(pair.0 &* factors[index % 2])
            offsets.append(pair.1)
        }
        let input = [UInt8]([0]) + data
        for (index, word) in wordsLE4Even(input).enumerated() {
            let key = index % 2 == 0 ? keyA : keyB
            var term = word &* key
            var offset = rol16(word) &* (index % 2 == 0 ? 0xEF0569FB : 0xC31713DB)
            if index == 0 {
                term = term &+ cs64Adj0 &* factors[0]
                offset = offset &+ cs64Adj1
            }
            terms.append(term)
            offsets.append(offset)
        }
        var swapAcc: UInt32 = 0
        var swapLast: UInt32 = 0
        var state: UInt32 = 0
        var acc: UInt32 = 0
        var index = 0
        while index < terms.count {
            let x = terms[index], y = terms[index + 1]
            var t = rol16(offsets[index] &+ x)
            var q = t &* 0x76F50F34
            swapAcc = swapAcc &+ (rol16(q) &* 0xC3EFEA97 &+ q)
            t = rol16(offsets[index + 1] &+ y)
            q = t &* 0x1881CE3C
            swapLast = rol16(q) &* 0x35BD1EC9 &+ q
            swapAcc = swapAcc &+ swapLast

            state = state &* keyA &+ x
            state = rol16(state) &* 0xCF98B111
            state = rol16(state) &* 0x87085B9F
            state = rol16(state) &* 0x12CEB96D
            state = rol16(state) &* 0x257E1D83
            acc = acc &+ state
            t = state &* keyB &+ y
            t = rol16(t) &* 0xA27416F5
            t = rol16(t) &* 0xD38396FF
            state = rol16(rol16(t) &* 0x7C932B89) &* 0xBFA49F69
            acc = acc &+ state
            index += 2
        }
        return (swapLast ^ state, swapAcc ^ acc)
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    static func secMsGec(unixTimestamp: Double = Date().timeIntervalSince1970) -> String {
        var ticks = unixTimestamp + winEpoch
        ticks -= ticks.truncatingRemainder(dividingBy: 300)
        ticks *= 1_000_000_000.0 / 100.0
        let str = String(format: "%.0f", ticks) + "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
        let data = Array(str.utf8)
        let digest = sha256Digest(data)
        let (w0, w1) = cs64Digest(data, digest: digest)
        let csBytes: [UInt8] = [
            UInt8(w0 & 0xFF), UInt8((w0 >> 8) & 0xFF), UInt8((w0 >> 16) & 0xFF), UInt8((w0 >> 24) & 0xFF),
            UInt8(w1 & 0xFF), UInt8((w1 >> 8) & 0xFF), UInt8((w1 >> 16) & 0xFF), UInt8((w1 >> 24) & 0xFF),
        ]
        return hex(csBytes) + "-" + hex(digest)
    }

    static func muid() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { bytes[i] = UInt8.random(in: 0...255) }
        return hex(bytes)
    }
}
