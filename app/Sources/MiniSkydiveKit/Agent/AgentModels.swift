import Foundation

// MARK: - Shared agent value types (native Swift port of skydive_agent/types.py)

public func formatAgentTimestamp(_ ts: Double? = nil) -> String {
    let value = ts ?? Date().timeIntervalSince1970
    let date = Date(timeIntervalSince1970: value)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    return f.string(from: date)
}

public struct ScreenFrame: @unchecked Sendable {
    public var jpegBytes: Data
    public var width: Int
    public var height: Int
    public var seq: Int
    public var ts: Double
    public var mimeType: String
    public var savedPath: String?

    public init(
        jpegBytes: Data,
        width: Int,
        height: Int,
        seq: Int = 0,
        ts: Double = Date().timeIntervalSince1970,
        mimeType: String = "image/jpeg",
        savedPath: String? = nil
    ) {
        self.jpegBytes = jpegBytes
        self.width = width
        self.height = height
        self.seq = seq
        self.ts = ts
        self.mimeType = mimeType
        self.savedPath = savedPath
    }

    public var tsStr: String { formatAgentTimestamp(ts) }

    public func dataURL() -> String {
        let b64 = jpegBytes.base64EncodedString()
        return "data:\(mimeType);base64,\(b64)"
    }

    public func estimateImageTokens(defaultTokens: Int = 900) -> Int {
        if width > 0 && height > 0 {
            return max(512, min(1600, (width * height) / 600))
        }
        return defaultTokens
    }
}

public struct ActionCommand: @unchecked Sendable {
    public var verb: String
    public var args: [String: Any]
    public var raw: String
    public var emittedAt: Double

    public init(verb: String, args: [String: Any] = [:], raw: String, emittedAt: Double = Date().timeIntervalSince1970) {
        self.verb = verb
        self.args = args
        self.raw = raw
        self.emittedAt = emittedAt
    }

    public func string(_ key: String, default def: String = "") -> String {
        if let s = args[key] as? String { return s }
        if let v = args[key] { return String(describing: v) }
        return def
    }

    public func double(_ key: String, default def: Double = 0) -> Double {
        if let v = args[key] as? Double { return v }
        if let v = args[key] as? Int { return Double(v) }
        if let v = args[key] as? NSNumber { return v.doubleValue }
        if let s = args[key] as? String, let v = Double(s) { return v }
        return def
    }

    public func int(_ key: String, default def: Int = 0) -> Int {
        if let v = args[key] as? Int { return v }
        if let v = args[key] as? Double { return Int(v.rounded()) }
        if let v = args[key] as? NSNumber { return v.intValue }
        if let s = args[key] as? String, let v = Double(s) { return Int(v.rounded()) }
        return def
    }

    public func bool(_ key: String, default def: Bool = false) -> Bool {
        if let v = args[key] as? Bool { return v }
        if let v = args[key] as? NSNumber { return v.boolValue }
        return def
    }

    public func doubleList(_ key: String) -> [Double] {
        guard let raw = args[key] as? [Any] else { return [] }
        return raw.compactMap { v in
            if let d = v as? Double { return d }
            if let i = v as? Int { return Double(i) }
            if let n = v as? NSNumber { return n.doubleValue }
            return nil
        }
    }

    public func points(_ key: String = "points") -> [[Double]] {
        guard let raw = args[key] as? [Any] else { return [] }
        return raw.compactMap { item -> [Double]? in
            guard let arr = item as? [Any], arr.count >= 2 else { return nil }
            func toD(_ v: Any) -> Double? {
                if let d = v as? Double { return d }
                if let i = v as? Int { return Double(i) }
                if let n = v as? NSNumber { return n.doubleValue }
                return nil
            }
            guard let a = toD(arr[0]), let b = toD(arr[1]) else { return nil }
            return [a, b]
        }
    }

    public func keysList() -> [String] {
        if let arr = args["keys"] as? [String] { return arr }
        if let arr = args["keys"] as? [Any] { return arr.map { String(describing: $0) } }
        return []
    }
}

public struct ActionResult: @unchecked Sendable {
    public var command: ActionCommand
    public var ok: Bool
    public var error: String?
    public var elapsedMs: Double
    public var simulated: Bool
    public var finishedAt: Double

    public init(
        command: ActionCommand,
        ok: Bool = true,
        error: String? = nil,
        elapsedMs: Double = 0,
        simulated: Bool = false,
        finishedAt: Double = Date().timeIntervalSince1970
    ) {
        self.command = command
        self.ok = ok
        self.error = error
        self.elapsedMs = elapsedMs
        self.simulated = simulated
        self.finishedAt = finishedAt
    }

    public func toDict() -> [String: Any] {
        [
            "raw": command.raw,
            "verb": command.verb,
            "args": command.args,
            "ok": ok,
            "error": error as Any,
            "elapsed_ms": (elapsedMs * 100).rounded() / 100,
            "simulated": simulated,
            "ts": formatAgentTimestamp(finishedAt),
        ]
    }
}

public struct ReflectionDecision: Codable, Equatable, Sendable {
    public var taskCompleted: Bool
    public var shouldContinue: Bool
    public var nextActionPlan: String

    public init(taskCompleted: Bool = false, shouldContinue: Bool = false, nextActionPlan: String = "") {
        self.taskCompleted = taskCompleted
        self.shouldContinue = shouldContinue
        self.nextActionPlan = nextActionPlan
    }

    public func modelDumpJSON() -> String {
        let obj: [String: Any] = [
            "task_completed": taskCompleted,
            "should_continue": shouldContinue,
            "next_action_plan": nextActionPlan,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"task_completed\":\(taskCompleted),\"should_continue\":\(shouldContinue),\"next_action_plan\":\"\"}"
        }
        return text
    }
}

public struct EngineEvent: @unchecked Sendable {
    public var type: String
    public var data: [String: Any]
    public var ts: Double

    public init(type: String, data: [String: Any] = [:], ts: Double = Date().timeIntervalSince1970) {
        self.type = type
        self.data = data
        self.ts = ts
    }
}

public struct LLMCallResult: @unchecked Sendable {
    public var content: String
    public var reasoningContent: String
    public var elapsedMs: Double
    public var ttftMs: Double?
    public var usage: [String: Any]

    public init(content: String, reasoningContent: String = "", elapsedMs: Double = 0, ttftMs: Double? = nil, usage: [String: Any] = [:]) {
        self.content = content
        self.reasoningContent = reasoningContent
        self.elapsedMs = elapsedMs
        self.ttftMs = ttftMs
        self.usage = usage
    }
}

public struct BashExecResult: @unchecked Sendable {
    public var command: String
    public var exitCode: Int
    public var stdout: String
    public var stderr: String
    public var elapsedMs: Double
    public var timedOut: Bool
    public var blocked: Bool
    public var blockReason: String

    public init(
        command: String,
        exitCode: Int,
        stdout: String,
        stderr: String,
        elapsedMs: Double,
        timedOut: Bool = false,
        blocked: Bool = false,
        blockReason: String = ""
    ) {
        self.command = command
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.elapsedMs = elapsedMs
        self.timedOut = timedOut
        self.blocked = blocked
        self.blockReason = blockReason
    }

    public func formatText(maxChars: Int = 6000) -> String {
        if blocked {
            return "$ \(command)\n[BLOCKED by safety guardrail: \(blockReason)]\nAsk the user for explicit confirmation or choose a safe alternative."
        }
        let status = timedOut ? "TIMEOUT" : "exit_code=\(exitCode)"
        let header = "$ \(command)\n[\(status) | \(String(format: "%.0f", elapsedMs))ms]"
        let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [header]
        if !out.isEmpty { parts.append("STDOUT:\n" + out) }
        if !err.isEmpty { parts.append("STDERR:\n" + err) }
        if out.isEmpty && err.isEmpty { parts.append("(no output)") }
        var joined = parts.joined(separator: "\n")
        if joined.count > maxChars {
            joined = String(joined.prefix(max(0, maxChars - 40))) + "\n... (output truncated)"
        }
        return joined
    }
}

public struct HistoryRecallResult: @unchecked Sendable {
    public var startTsStr: String
    public var endTsStr: String
    public var keyword: String
    public var lines: [String]
    public var frames: [ScreenFrame]
    public var totalMatchedLines: Int
    public var totalMatchedFrames: Int
    public var rangeDesc: String

    public init(
        startTsStr: String,
        endTsStr: String,
        keyword: String = "",
        lines: [String] = [],
        frames: [ScreenFrame] = [],
        totalMatchedLines: Int = 0,
        totalMatchedFrames: Int = 0,
        rangeDesc: String = ""
    ) {
        self.startTsStr = startTsStr
        self.endTsStr = endTsStr
        self.keyword = keyword
        self.lines = lines
        self.frames = frames
        self.totalMatchedLines = totalMatchedLines
        self.totalMatchedFrames = totalMatchedFrames
        self.rangeDesc = rangeDesc
    }

    public func formatText(maxChars: Int = 3800) -> String {
        var header = "[RECALLED HISTORY \(startTsStr) .. \(endTsStr)]"
        if !rangeDesc.isEmpty { header += " (\(rangeDesc))" }
        if !keyword.isEmpty { header += " keyword=\(keyword)" }
        header += " matched_lines=\(totalMatchedLines) matched_frames=\(totalMatchedFrames)"
        var body = lines.joined(separator: "\n")
        var footer = ""
        if totalMatchedFrames > 0 {
            let seqs = frames.map { String($0.seq) }.joined(separator: ", ")
            footer = "\n[Attached \(frames.count) historical screenshot(s) sampled from \(totalMatchedFrames) matched frame(s): seq=\(seqs)]"
        }
        var text = header + "\n" + body + footer
        if text.count > maxChars {
            text = String(text.prefix(max(0, maxChars - 32))) + "\n... (recalled history truncated)"
        }
        return text
    }
}

// MARK: - JSON helpers

public enum AgentJSON {
    public static func pretty(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "\(obj)"
        }
        return text
    }

    public static func object(from data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func object(from text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return object(from: data)
    }
}
