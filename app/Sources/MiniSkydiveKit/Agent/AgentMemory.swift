import Foundation

// MARK: - Token estimation

/// Rough token estimator shared by the append-only memory window.
///
/// Mirrors Python `estimate_text_tokens`:
/// CJK code points are counted as 1.2 tokens each, every other code point as 1/4 token,
/// plus a fixed 4-token per-message overhead. Always returns at least 1 for non-empty text.
public func estimateTextTokens(_ text: String) -> Int {
    if text.isEmpty { return 0 }
    var cjk = 0
    var other = 0
    for scalar in text.unicodeScalars {
        if scalar.value >= 0x4E00 && scalar.value <= 0x9FFF {
            cjk += 1
        } else {
            other += 1
        }
    }
    let raw = Double(cjk) * 1.2 + Double(other) / 4.0
    return max(1, Int(ceil(raw)) + 4)
}

// MARK: - MemoryTurn

/// One append-only conversation turn (user or assistant), optionally carrying screenshots.
public struct MemoryTurn: @unchecked Sendable {
    public var role: String // "user" | "assistant"
    public var text: String
    public var frame: ScreenFrame?
    public var extraFrames: [ScreenFrame]
    public var ts: Double
    public var tag: String
    /// True for an explicitly pinned initial anchor turn (opening screenshot + task).
    public var pinned: Bool

    public init(
        role: String,
        text: String,
        frame: ScreenFrame? = nil,
        extraFrames: [ScreenFrame] = [],
        ts: Double = Date().timeIntervalSince1970,
        tag: String = "",
        pinned: Bool = false
    ) {
        self.role = role
        self.text = text
        self.frame = frame
        self.extraFrames = extraFrames
        self.ts = ts
        self.tag = tag
        self.pinned = pinned
    }

    /// All attached frames in chronological order (primary frame first).
    public func allFrames() -> [ScreenFrame] {
        var out: [ScreenFrame] = []
        if let frame { out.append(frame) }
        if !extraFrames.isEmpty { out.append(contentsOf: extraFrames) }
        return out
    }
}

/// Produce a single compact timestamped line summarizing one evicted turn (text only, no image bytes).
private func compactTurnSnippet(_ turn: MemoryTurn) -> String {
    let tsStr = formatAgentTimestamp(turn.ts)
    // Strip verbose mode boilerplate so summary stays dense and informative
    let boilerplate = ["Emit the next", "Return strict JSON", "Completed step:", "Timestamp:"]
    let lines = turn.text
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    let keep = lines.filter { line in !boilerplate.contains(where: { line.hasPrefix($0) }) }
    var body = keep.isEmpty ? turn.text.trimmingCharacters(in: .whitespacesAndNewlines) : keep.joined(separator: " | ")
    body = body.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    if body.count > 160 {
        body = String(body.prefix(157)) + "..."
    }
    let imgTag: String
    if turn.frame != nil, let lastExtra = turn.extraFrames.last {
        imgTag = " [img seq=\(turn.frame!.seq)..\(lastExtra.seq)]"
    } else if let frame = turn.frame {
        imgTag = " [img seq=\(frame.seq)]"
    } else {
        imgTag = ""
    }
    return "- [\(tsStr)] (\(turn.role))\(imgTag): \(body)"
}

// MARK: - SharedKVCacheMemory32K

/// Strict Append-Only Multi-Turn 32K KV-Cache Memory shared by Fast (no-CoT) & Slow (low-think) calls.
///
/// Three-tier KV-cache-friendly memory architecture:
/// 1. Permanent Immutable Prefix (NEVER evicted):
///    - Message 0 (`role="system"`): the shared system prompt (both Fast & Slow roles).
///    - Early pinned prefix zone (`pinPrefixTokens`): initial screenshot + opening task turns.
/// 2. Short / Medium Window (<= 90% of the input budget):
///    - Pure append-only alternating `user -> assistant -> user -> assistant ...`.
///    - Zero mutations, zero evictions (`prefixEpoch == 0`) -> 100% KV-cache prefix hit.
/// 3. Long Window (> 90% -> hysteresis block compaction back to `evictTargetRatio`):
///    - Evicts only oldest unpinned middle `(user, assistant)` pairs AFTER the pinned prefix zone.
///    - Compacts those evicted middle turns into ONE concise timestamped summary pair placed right
///      after the pinned prefix zone, so neither Fast nor Slow loses earlier context.
public final class SharedKVCacheMemory32K: @unchecked Sendable {
    /// Immutable across fast and slow calls (Message 0, never evicted).
    public let systemPrompt: String
    public var cfg: ContextConfig

    private var effectiveMaxTokensStorage: Int
    private var turns: [MemoryTurn] = []
    private var evictedTurnsCount: Int = 0
    private var evictionEventsCount: Int = 0
    private var prefixEpochStorage: Int = 0
    private var needsPrefillFlag: Bool = false
    private var prefillCountStorage: Int = 0
    private var lastPrefillMsStorage: Double?
    private var archivedLines: [String] = []
    private var lastReportedPromptTokens: Int?
    private var lastCachedTokens: Int?

    public init(systemPrompt: String, cfg: ContextConfig? = nil) {
        self.systemPrompt = systemPrompt
        self.cfg = cfg ?? ContextConfig()
        self.effectiveMaxTokensStorage = (cfg ?? ContextConfig()).maxTokens
    }

    // MARK: Public state

    public var effectiveMaxTokens: Int { effectiveMaxTokensStorage }

    /// Auto-clamp window to the deployed server's `max_model_len` if smaller than configured 128K.
    @discardableResult
    public func setServerMaxModelLen(_ serverMaxLen: Int?) -> Int {
        if let serverMaxLen, serverMaxLen >= 4096 {
            effectiveMaxTokensStorage = min(cfg.maxTokens, serverMaxLen)
        }
        return effectiveMaxTokensStorage
    }

    public var inputBudget: Int {
        max(2048, effectiveMaxTokensStorage - cfg.reserveOutputTokens)
    }

    public var needsPrefill: Bool { needsPrefillFlag }

    public func markPrefilled(elapsedMs: Double) {
        needsPrefillFlag = false
        prefillCountStorage += 1
        lastPrefillMsStorage = (elapsedMs * 10).rounded() / 10
    }

    public var prefixEpoch: Int { prefixEpochStorage }

    public var keptTurns: Int { turns.count }
    public var evictedTurns: Int { evictedTurnsCount }
    public var evictionEvents: Int { evictionEventsCount }
    public var prefillCount: Int { prefillCountStorage }
    public var lastPrefillMs: Double? { lastPrefillMsStorage }

    /// Read-only snapshot of the retained turns (in conversation order).
    public var retainedTurns: [MemoryTurn] { turns }

    public func clear() {
        turns.removeAll()
        archivedLines.removeAll()
        evictedTurnsCount = 0
        evictionEventsCount = 0
        prefixEpochStorage += 1
        lastReportedPromptTokens = nil
        lastCachedTokens = nil
    }

    /// Record the prompt/cache token counters reported by the server for the last call.
    public func recordUsage(_ usage: [String: Any]?) {
        guard let usage else { return }
        if let pt = intValue(usage["prompt_tokens"]), pt > 0 {
            lastReportedPromptTokens = pt
        }
        if let details = usage["prompt_tokens_details"] as? [String: Any],
           let cached = intValue(details["cached_tokens"]) {
            lastCachedTokens = cached
        } else if let hit = intValue(usage["prompt_cache_hit_tokens"]) {
            lastCachedTokens = hit
        }
    }

    // MARK: Turn accounting

    private func turnTokens(_ turn: MemoryTurn) -> Int {
        var tok = estimateTextTokens(turn.text)
        for fr in turn.allFrames() {
            tok += fr.estimateImageTokens(defaultTokens: cfg.imageTokenEstimate)
        }
        return tok
    }

    private func systemTokens() -> Int {
        estimateTextTokens(systemPrompt)
    }

    private func totalTokens() -> Int {
        systemTokens() + turns.reduce(0) { $0 + turnTokens($1) }
    }

    /// Compute the index immediately after the permanently locked prefix turns.
    ///
    /// Guarantees:
    /// 1. System prompt (`Message 0`) is always kept (outside `turns`).
    /// 2. Any explicitly pinned opening pair (initial screenshot + its reply) is always kept.
    /// 3. Additional opening `(user, assistant)` pairs fitting within `cfg.pinPrefixTokens`
    ///    (counted including system prompt) are locked permanently so their KV cache never churns.
    /// 4. Never pins past `turns.count - 2` so eviction always has room if needed.
    private func pinnedPrefixEndIndex() -> Int {
        let sysTok = systemTokens()
        let pinBudget = max(0, min(cfg.pinPrefixTokens, Int(Double(inputBudget) * 0.45)))
        var acc = sysTok
        var idx = 0
        let maxPinIdx = max(0, turns.count - 2)

        while idx < maxPinIdx {
            let t = turns[idx]
            if t.tag == "compaction_summary_user" { break }
            let pairLen = (t.role == "user" && idx + 1 < maxPinIdx && turns[idx + 1].role == "assistant") ? 2 : 1
            var pairTokens = 0
            for k in idx..<(idx + pairLen) {
                pairTokens += turnTokens(turns[k])
            }
            let explicitlyPinned = t.pinned && cfg.keepInitialFrame
            let withinPinBudget = pinBudget > 0 && (acc + pairTokens <= pinBudget)
            if explicitlyPinned || withinPinBudget {
                acc += pairTokens
                idx += pairLen
            } else {
                break
            }
        }
        return idx
    }

    // MARK: Append

    /// Append a user message, ensuring strict user/assistant alternation.
    /// - Returns: `true` if a window block compaction/eviction occurred.
    @discardableResult
    public func appendUser(
        _ text: String,
        frame: ScreenFrame? = nil,
        extraFrames: [ScreenFrame]? = nil,
        tag: String = "",
        pinned: Bool = false,
        ts: Double? = nil
    ) -> Bool {
        if let last = turns.last, last.role == "user" {
            // Keep strict alternation if a previous turn was interrupted before assistant replied.
            turns.append(MemoryTurn(role: "assistant", text: "(interrupted before reply)", tag: "interrupted"))
        }
        let stamp = formatAgentTimestamp(ts)
        let stamped = text.hasPrefix("[") ? text : "[\(stamp)] \(text)"
        turns.append(
            MemoryTurn(
                role: "user",
                text: stamped,
                frame: frame,
                extraFrames: extraFrames ?? [],
                ts: ts ?? Date().timeIntervalSince1970,
                tag: tag,
                pinned: pinned
            )
        )
        return maybeBlockEvict()
    }

    /// Append an assistant reply directly after the user message it answered (pure append, no prefix mutation).
    public func appendAssistant(_ text: String, tag: String = "", ts: Double? = nil) {
        turns.append(
            MemoryTurn(
                role: "assistant",
                text: text,
                frame: nil,
                extraFrames: [],
                ts: ts ?? Date().timeIntervalSince1970,
                tag: tag,
                pinned: false
            )
        )
    }

    // MARK: Compaction

    private func buildCompactionPair() -> [MemoryTurn] {
        let maxChars = max(400, cfg.maxSummaryChars)
        var keptLines: [String] = []
        var used = 0
        // Keep the newest archived summaries within `maxSummaryChars`
        for line in archivedLines.reversed() {
            if used + line.count + 1 > maxChars && !keptLines.isEmpty { break }
            keptLines.append(line)
            used += line.count + 1
        }
        keptLines.reverse()
        let summaryText = "[ARCHIVED MEMORY SUMMARY — older middle turns compacted to preserve KV-cache window budget; "
            + "full verbatim log & screenshot paths are persisted in history.txt]\n"
            + keptLines.joined(separator: "\n")
        let now = Date().timeIntervalSince1970
        return [
            MemoryTurn(role: "user", text: summaryText, frame: nil, extraFrames: [], ts: now, tag: "compaction_summary_user"),
            MemoryTurn(
                role: "assistant",
                text: "Acknowledged archived summary. Continuing with full awareness of earlier context and history.txt.",
                frame: nil,
                extraFrames: [],
                ts: now,
                tag: "compaction_summary_assistant"
            ),
        ]
    }

    /// Pure window-size hysteresis block compaction with permanent pinned prefix protection.
    ///
    /// - Short/medium window (total <= `evictHighRatio` of the input budget): ZERO evictions and
    ///   ZERO mutations -> guaranteed 100% KV-cache prefix hit.
    /// - Long window: locks Message 0 + the pinned prefix, drops oldest unpinned middle pairs down to
    ///   `evictTargetRatio`, then inserts ONE compact summary pair right after the pinned prefix zone.
    private func maybeBlockEvict() -> Bool {
        let total = totalTokens()
        let highLimit = Int(Double(inputBudget) * cfg.evictHighRatio)
        if total <= highLimit { return false }
        return compact(total: total, keepTail: 1)
    }

    /// True if context crossed the proactive idle rollover ratio after output stops.
    public func shouldIdleRollover() -> Bool {
        totalTokens() >= Int(Double(inputBudget) * cfg.rolloverIdleRatio)
    }

    /// Proactively compact older turns after a model finishes outputting, keeping recent fast/slow
    /// interactions + summary so the fresh prefix can be prefilled immediately while idle.
    public func rolloverForPrefill() -> Bool {
        let total = totalTokens()
        let idleLimit = Int(Double(inputBudget) * cfg.rolloverIdleRatio)
        if total < idleLimit { return false }
        return compact(total: total, keepTail: 2)
    }

    /// Shared eviction core used by `maybeBlockEvict` (keepTail = 1) and `rolloverForPrefill` (keepTail = 2).
    private func compact(total: Int, keepTail: Int) -> Bool {
        var total = total
        let targetLimit = Int(Double(inputBudget) * cfg.evictTargetRatio)
        let pinEnd = pinnedPrefixEndIndex()

        // Remove previous compaction summary pair (if present right at `pinEnd`) before recalculating
        if pinEnd + 1 < turns.count,
           turns[pinEnd].tag == "compaction_summary_user",
           turns[pinEnd + 1].tag == "compaction_summary_assistant" {
            total -= turnTokens(turns[pinEnd]) + turnTokens(turns[pinEnd + 1])
            turns.removeSubrange(pinEnd..<(pinEnd + 2))
        }

        var evictedObjs: [MemoryTurn] = []
        let idx = pinEnd
        // Never evict the newest tail turns; always pop matched (user, assistant) pairs to preserve alternation.
        while total > targetLimit && idx + 2 <= turns.count - keepTail {
            let t = turns[idx]
            if t.role == "user" && turns[idx + 1].role == "assistant" {
                let pair = [turns[idx], turns[idx + 1]]
                total -= turnTokens(pair[0]) + turnTokens(pair[1])
                turns.removeSubrange(idx..<(idx + 2))
                evictedObjs.append(contentsOf: pair)
            } else {
                break
            }
        }

        if evictedObjs.isEmpty { return false }

        if cfg.compactEvictedSummary {
            for turn in evictedObjs {
                archivedLines.append(compactTurnSnippet(turn))
            }
            // Keep archived history bounded in RAM while preserving most recent compacted events
            if archivedLines.count > 200 {
                archivedLines = Array(archivedLines.suffix(200))
            }
            turns.insert(contentsOf: buildCompactionPair(), at: pinEnd)
        }

        evictedTurnsCount += evictedObjs.count
        evictionEventsCount += 1
        prefixEpochStorage += 1
        needsPrefillFlag = true
        return true
    }

    // MARK: Messages / stats

    /// Return the exact OpenAI/vLLM multimodal message list (100% prefix-cache aligned).
    public func messages() -> [[String: Any]] {
        var out: [[String: Any]] = [["role": "system", "content": systemPrompt]]
        for turn in turns {
            out.append(Self.formatMessage(role: turn.role, text: turn.text, frames: turn.allFrames()))
        }
        return out
    }

    /// Build one OpenAI chat message: plain string content when there are no frames, otherwise
    /// `text` + `image_url` content parts with base64 data URLs.
    public static func formatMessage(role: String, text: String, frames: [ScreenFrame]?) -> [String: Any] {
        let frameList = frames ?? []
        if frameList.isEmpty {
            return ["role": role, "content": text]
        }
        var parts: [[String: Any]] = []
        if !text.isEmpty {
            parts.append(["type": "text", "text": text])
        }
        for fr in frameList {
            parts.append(["type": "image_url", "image_url": ["url": fr.dataURL()]])
        }
        return ["role": role, "content": parts]
    }

    /// Window/eviction/cache telemetry with the exact snake_case keys used by the Python runtime.
    public func stats() -> [String: Any] {
        let sysTok = systemTokens()
        let histTok = turns.reduce(0) { $0 + turnTokens($1) }
        let pinEnd = pinnedPrefixEndIndex()
        let pinnedTok = sysTok + turns.prefix(pinEnd).reduce(0) { $0 + turnTokens($1) }
        let imgs = turns.reduce(0) { $0 + $1.allFrames().count }
        let hasInitial = turns.contains { $0.pinned && $0.frame != nil }
        let hasSummary = turns.contains { $0.tag == "compaction_summary_user" }
        return [
            "max_tokens": cfg.maxTokens,
            "effective_max_tokens": effectiveMaxTokensStorage,
            "input_budget": inputBudget,
            "pin_prefix_tokens": cfg.pinPrefixTokens,
            "pinned_turns": pinEnd,
            "pinned_tokens": pinnedTok,
            "estimated_tokens": sysTok + histTok,
            "last_reported_prompt_tokens": lastReportedPromptTokens.map { $0 as Any } ?? NSNull(),
            "last_cached_tokens": lastCachedTokens.map { $0 as Any } ?? NSNull(),
            "kept_turns": turns.count,
            "attached_images": imgs,
            "initial_frame_pinned": hasInitial,
            "has_compaction_summary": hasSummary,
            "evicted_turns": evictedTurnsCount,
            "eviction_events": evictionEventsCount,
            "prefix_epoch": prefixEpochStorage,
            "needs_prefill": needsPrefillFlag,
            "prefill_count": prefillCountStorage,
            "last_prefill_ms": lastPrefillMsStorage.map { $0 as Any } ?? NSNull(),
        ]
    }
}

/// Backwards-compatible alias reflecting the 128K default window.
public typealias SharedKVCacheMemory128K = SharedKVCacheMemory32K

// MARK: - Small numeric helpers

private func intValue(_ value: Any?) -> Int? {
    switch value {
    case let v as Int: return v
    case let v as NSNumber: return v.intValue
    case let v as String: return Int(v)
    default: return nil
    }
}
