import Foundation

// MARK: - Reflection parsing + post-action low-thinking reflector
// Native Swift port of `src/skydive_agent/agent/reflector.py`.
// Appends directly onto the shared append-only KV-cache memory so the fast/slow
// calls share a 100% identical prefix.

public enum ReflectionParseError: Error, CustomStringConvertible, Equatable {
    case notJSON(String)
    case notObject
    case missingKey(String)
    case badValue(String)

    public var description: String {
        switch self {
        case .notJSON(let repr):
            return "reflection did not return JSON: \(repr)"
        case .notObject:
            return "reflection JSON must be an object"
        case .missingKey(let key):
            return "reflection JSON missing key: \(key)"
        case .badValue(let key):
            return "reflection JSON has invalid value for key: \(key)"
        }
    }
}

/// Parse the slow model's strict 3-key JSON reply.
/// Accepts fenced ```json blocks, leading/trailing prose, and the legacy
/// `need_continue` / `next_step` aliases.
public func parseReflectionJSON(_ raw: String) throws -> ReflectionDecision {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("```") {
        text = text.replacingOccurrences(
            of: "^```(?:json)?\\s*|\\s*```$",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var obj: [String: Any]?
    if let data = text.data(using: .utf8),
       let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
        guard let dict = parsed as? [String: Any] else {
            throw ReflectionParseError.notObject
        }
        obj = dict
    }
    if obj == nil {
        // Fallback: grab the outermost {...} object from surrounding prose.
        let ns = text as NSString
        let regex = try? NSRegularExpression(pattern: "\\{.*\\}", options: [.dotMatchesLineSeparators])
        if let match = regex?.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let candidate = ns.substring(with: match.range)
            if let data = candidate.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) {
                guard let dict = parsed as? [String: Any] else {
                    throw ReflectionParseError.notObject
                }
                obj = dict
            }
        }
    }
    guard var dict = obj else {
        let repr = pythonStringRepr(String(raw.prefix(200)))
        throw ReflectionParseError.notJSON(repr)
    }

    if let need = dict.removeValue(forKey: "need_continue"), dict["should_continue"] == nil {
        dict["should_continue"] = need
    }
    if let next = dict.removeValue(forKey: "next_step"), dict["next_action_plan"] == nil {
        dict["next_action_plan"] = next
    }

    guard let completed = reflectionBool(dict["task_completed"]) else {
        throw ReflectionParseError.missingKey("task_completed")
    }
    guard let shouldContinue = reflectionBool(dict["should_continue"]) else {
        throw ReflectionParseError.missingKey("should_continue")
    }
    let plan: String
    if let s = dict["next_action_plan"] as? String {
        plan = s
    } else if let v = dict["next_action_plan"], !(v is NSNull) {
        plan = String(describing: v)
    } else {
        plan = ""
    }
    return ReflectionDecision(taskCompleted: completed, shouldContinue: shouldContinue, nextActionPlan: plan)
}

private func reflectionBool(_ value: Any?) -> Bool? {
    if let b = value as? Bool { return b }
    if let n = value as? NSNumber { return n.boolValue }
    if let s = value as? String {
        switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }
    return nil
}

/// Result of one low-thinking reflection turn (mirrors the Python dataclass).
public struct ReflectionReport: @unchecked Sendable {
    public var decision: ReflectionDecision
    public var rawContent: String
    public var reasoningContent: String
    public var elapsedMs: Double
    public var usage: [String: Any]
    public var messagesSent: Int
    public var evictedBeforeCall: Bool

    public init(
        decision: ReflectionDecision,
        rawContent: String,
        reasoningContent: String = "",
        elapsedMs: Double = 0,
        usage: [String: Any] = [:],
        messagesSent: Int = 0,
        evictedBeforeCall: Bool = false
    ) {
        self.decision = decision
        self.rawContent = rawContent
        self.reasoningContent = reasoningContent
        self.elapsedMs = elapsedMs
        self.usage = usage
        self.messagesSent = messagesSent
        self.evictedBeforeCall = evictedBeforeCall
    }
}

public final class PostActionReflector: @unchecked Sendable {
    private let llm: UnifiedDualModeLLM

    public init(llm: UnifiedDualModeLLM) {
        self.llm = llm
    }

    // MARK: Public evaluation entry points

    public func evaluate(
        goal: String,
        step: Int,
        actionResults: [ActionResult],
        memory: SharedKVCacheMemory32K,
        postActionFrame: ScreenFrame?,
        historyPath: String,
        loopNote: String = "",
        historyBounds: (String, String)? = nil,
        sessionIndex: String = "",
        frameWarning: String = ""
    ) async throws -> ReflectionReport {
        let executed = actionResults.map { r -> String in
            let status = r.ok ? "ok" : "error: " + ((r.error?.isEmpty == false) ? r.error! : "unknown")
            return "- [\(formatAgentTimestamp(r.finishedAt))] \(r.command.raw) -> \(status)"
        }.joined(separator: "\n")
        let executedBlock = executed.isEmpty ? "- (no commands executed)" : executed

        var frameNote: String
        if let f = postActionFrame {
            frameNote = "Post-action screenshot seq=\(f.seq) (\(f.width)x\(f.height) px; "
                + "use pixel coordinates X in 0..\(f.width), Y in 0..\(f.height)) "
                + "captured at \(f.tsStr) (saved in \(historyPath))."
        } else {
            frameNote = "No new screenshot attached (full history archived in \(historyPath))."
        }
        if !frameWarning.isEmpty {
            frameNote += "\n" + frameWarning.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let boundsNote: String
        if !sessionIndex.isEmpty {
            boundsNote = "\n\(sessionIndex)\n"
                + "(Tools available via next_action_plan: `recall_history HH:MM:SS HH:MM:SS` | `recall_history last 5m` | "
                + "`recall_history turns A-B` | `recall_history seq A-B` | `run_bash <cmd>`.)"
        } else if let bounds = historyBounds {
            boundsNote = "\nArchived history time range: \(bounds.0) .. \(bounds.1) "
                + "(Tools: `recall_history HH:MM:SS HH:MM:SS`, `recall_history last 5m`, `recall_history turns A-B`, `run_bash <cmd>`.)"
        } else {
            boundsNote = ""
        }
        let loopBlock = loopNote.isEmpty ? "\n" : "\nWARNING: \(loopNote)\n"

        let reflectPrompt = "[MODE: LOW_THINK_REFLECT]\n"
            + "Timestamp: \(formatAgentTimestamp())\n"
            + "Goal: \(goal)\n"
            + "Completed step: \(step)\n"
            + "Actions executed:\n\(executedBlock)\n"
            + "\(frameNote)"
            + "\(boundsNote)"
            + "\(loopBlock)"
            + "Critically verify from the screenshot whether the ENTIRE goal (including visual quality and completeness) is truly achieved. "
            + "If you need earlier interactions/screenshots or local shell info, invoke `recall_history ...` or `run_bash ...` in next_action_plan. "
            + "Otherwise write a clear ordered milestone plan in next_action_plan (with exact pixel coordinates for the immediate next step). "
            + "Return strict JSON with exact keys: task_completed, should_continue, next_action_plan."

        return try await runReflectTurn(
            prompt: reflectPrompt,
            memory: memory,
            frame: postActionFrame,
            extraFrames: nil,
            tagPrefix: "reflect_step_\(step)"
        )
    }

    /// Feed recalled past actions AND screenshots from a requested interval back to the slow model.
    public func evaluateWithRecall(
        goal: String,
        step: Int,
        memory: SharedKVCacheMemory32K,
        recalled: HistoryRecallResult,
        historyPath: String,
        recallIndex: Int = 1
    ) async throws -> ReflectionReport {
        let recallPrompt = "[MODE: LOW_THINK_REFLECT]\n"
            + "Timestamp: \(formatAgentTimestamp())\n"
            + "Goal: \(goal)\n"
            + "[RECALLED HISTORY FROM \(historyPath)]\n"
            + "\(pythonRecallFormatText(recalled))\n"
            + "Use the recalled operations and attached historical screenshots above to decide the actual task status, "
            + "run another `recall_history ...` / `run_bash ...` if needed, or emit a concrete next_action_plan. "
            + "Return strict JSON with exact keys: task_completed, should_continue, next_action_plan."

        let primary = recalled.frames.first
        let extras: [ScreenFrame]? = recalled.frames.count > 1 ? Array(recalled.frames.dropFirst()) : nil
        return try await runReflectTurn(
            prompt: recallPrompt,
            memory: memory,
            frame: primary,
            extraFrames: extras,
            tagPrefix: "reflect_recall_\(recallIndex)_step_\(step)"
        )
    }

    /// Feed slow-model bash stdout/stderr/exit_code back into the shared append-only memory.
    public func evaluateWithBash(
        goal: String,
        step: Int,
        memory: SharedKVCacheMemory32K,
        bashResult: BashExecResult,
        toolIndex: Int = 1
    ) async throws -> ReflectionReport {
        let bashPrompt = "[MODE: LOW_THINK_REFLECT]\n"
            + "Timestamp: \(formatAgentTimestamp())\n"
            + "Goal: \(goal)\n"
            + "[BASH TOOL RESULT]\n"
            + "\(bashResult.formatText())\n"
            + "Use the command result above to decide whether the goal is now complete, invoke another `run_bash ...` / `recall_history ...`, "
            + "or provide the next concrete action plan (including `say \"...\"` if the user needs the result shown on screen). "
            + "Return strict JSON with exact keys: task_completed, should_continue, next_action_plan."

        return try await runReflectTurn(
            prompt: bashPrompt,
            memory: memory,
            frame: nil,
            extraFrames: nil,
            tagPrefix: "reflect_bash_\(toolIndex)_step_\(step)"
        )
    }

    // MARK: Shared reflect turn

    private func runReflectTurn(
        prompt: String,
        memory: SharedKVCacheMemory32K,
        frame: ScreenFrame?,
        extraFrames: [ScreenFrame]?,
        tagPrefix: String
    ) async throws -> ReflectionReport {
        // Append directly onto the shared multi-turn memory -> 100% prefix hit with the preceding call!
        let evicted = memory.appendUser(
            prompt,
            frame: frame,
            extraFrames: extraFrames,
            tag: "\(tagPrefix)_prompt"
        )
        let messages = memory.messages()

        let res: LLMCallResult
        do {
            res = try await llm.reflectLowThinking(messages: messages)
        } catch {
            // Preserve strict alternation, JSON protocol consistency, and 100% KV-cache prefix alignment on cancel.
            let interruptedJSON = "{\"task_completed\": false, \"should_continue\": false, \"next_action_plan\": \"interrupted by user\"}"
            memory.appendAssistant(interruptedJSON, tag: "\(tagPrefix)_interrupted")
            throw error
        }
        memory.recordUsage(res.usage)

        var finalRes = res
        var extraElapsed: Double = 0
        var rawForMemory = res.content
        var decision: ReflectionDecision
        do {
            decision = try parseReflectionJSON(res.content)
        } catch {
            // Malformed JSON: keep strict alternation in shared memory, store the bad reply,
            // then ask once for a strict repair before degrading.
            let badTrimmed = res.content.trimmingCharacters(in: .whitespacesAndNewlines)
            memory.appendAssistant(
                badTrimmed.isEmpty ? "(empty response)" : badTrimmed,
                tag: "\(tagPrefix)_invalid_reply"
            )
            let repairPrompt = "[MODE: LOW_THINK_REFLECT]\n"
                + "Your previous reply was not one valid JSON object (\(error)). "
                + "Reply with ONLY a single strict JSON object using exact keys: "
                + "{\"task_completed\": boolean, \"should_continue\": boolean, \"next_action_plan\": string}."
            _ = memory.appendUser(repairPrompt, frame: nil, extraFrames: nil, tag: "\(tagPrefix)_repair_prompt")
            do {
                let retry = try await llm.reflectLowThinking(messages: memory.messages())
                memory.recordUsage(retry.usage)
                finalRes = retry
                extraElapsed = retry.elapsedMs
                do {
                    decision = try parseReflectionJSON(retry.content)
                    rawForMemory = retry.content
                    print("[REFLECT-REPAIR] recovered strict JSON after one retry")
                } catch {
                    decision = ReflectionDecision(
                        taskCompleted: false,
                        shouldContinue: false,
                        nextActionPlan: "模型返回格式异常，任务已暂停，可以重试。"
                    )
                    let retryTrimmed = retry.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    rawForMemory = retryTrimmed.isEmpty ? decision.modelDumpJSON() : retryTrimmed
                }
            } catch {
                // Network/cancel during repair: keep memory alternating and propagate.
                memory.appendAssistant(
                    "{\"task_completed\": false, \"should_continue\": false, \"next_action_plan\": \"interrupted by user\"}",
                    tag: "\(tagPrefix)_repair_interrupted"
                )
                throw error
            }
        }

        // Append the reflection JSON reply verbatim so the next fast-action call reuses 100% of this KV cache!
        let trimmed = rawForMemory.trimmingCharacters(in: .whitespacesAndNewlines)
        let replyToStore = trimmed.isEmpty ? decision.modelDumpJSON() : trimmed
        memory.appendAssistant(replyToStore, tag: "\(tagPrefix)_reply")

        let elapsedTotal = res.elapsedMs + extraElapsed
        return ReflectionReport(
            decision: decision,
            rawContent: replyToStore,
            reasoningContent: finalRes.reasoningContent,
            elapsedMs: elapsedTotal,
            usage: finalRes.usage,
            messagesSent: memory.messages().count,
            evictedBeforeCall: evicted
        )
    }
}

// MARK: - Python-compatible HistoryRecallResult.format_text()
// `HistoryRecallResult.formatText()` in AgentModels.swift renders the compact
// `[RECALLED HISTORY ...]` form used for model prompts in other places; the
// reflector prompt must stay byte-for-byte identical to the Python backend, so
// this helper reproduces `history_store.HistoryRecallResult.format_text` exactly.

func pythonRecallFormatText(_ recalled: HistoryRecallResult, maxChars: Int = 3800) -> String {
    let scope = recalled.rangeDesc.isEmpty
        ? "\(recalled.startTsStr) .. \(recalled.endTsStr)"
        : recalled.rangeDesc
    var header = "Window: \(scope)"
    if !recalled.keyword.isEmpty {
        header += " | filter=\(pythonStringRepr(recalled.keyword))"
    }
    header += " | matched_lines=\(recalled.totalMatchedLines) | attached_screenshots=\(recalled.frames.count)/\(recalled.totalMatchedFrames)"

    if recalled.lines.isEmpty {
        return header + "\n(No archived events found in this range.)"
    }

    var bodyLines: [String] = []
    var used = header.unicodeScalars.count + 1
    for line in recalled.lines {
        let lineLen = line.unicodeScalars.count
        if used + lineLen + 1 > maxChars {
            bodyLines.append("... (truncated; narrow the time/turn range or use run_bash on history.txt / events.jsonl)")
            break
        }
        bodyLines.append(line)
        used += lineLen + 1
    }
    if !recalled.frames.isEmpty {
        let frameList = recalled.frames
            .map { "seq=\($0.seq)@\($0.tsStr)(\($0.width)x\($0.height))" }
            .joined(separator: ", ")
        bodyLines.append("[Attached recalled screenshots in chronological order: \(frameList)]")
    }
    return header + "\n" + bodyLines.joined(separator: "\n")
}


/// Python `repr(str)` for simple printable strings (matches `f" | filter={keyword!r}"`).
private func pythonStringRepr(_ s: String) -> String {
    let hasSingle = s.contains("'")
    let hasDouble = s.contains("\"")
    let quote: Character = (hasSingle && !hasDouble) ? "\"" : "'"
    var out = String(quote)
    for ch in s {
        switch ch {
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        default:
            if ch == quote {
                out += "\\\(ch)"
            } else {
                out.append(ch)
            }
        }
    }
    out.append(quote)
    return out
}
