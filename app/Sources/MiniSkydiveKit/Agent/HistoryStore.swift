import Foundation

// MARK: - Python-compatible JSON writer

/// Ordered JSON value used to reproduce Python's `json.dumps(..., ensure_ascii=False)` output
/// (space after `:` and `,`, insertion-ordered keys, raw UTF-8) for `events.jsonl` records.
enum PythonJSONValue {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
    case array([PythonJSONValue])
    case object([(String, PythonJSONValue)])

    func serialized() -> String {
        switch self {
        case .string(let value):
            return PythonJSONValue.quote(value)
        case .int(let value):
            return String(value)
        case .double(let value):
            if value.isNaN { return "NaN" }
            if value.isInfinite { return value > 0 ? "Infinity" : "-Infinity" }
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .array(let items):
            return "[" + items.map { $0.serialized() }.joined(separator: ", ") + "]"
        case .object(let pairs):
            return "{" + pairs.map { PythonJSONValue.quote($0.0) + ": " + $0.1.serialized() }.joined(separator: ", ") + "}"
        }
    }

    static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }

    /// Best-effort conversion of an arbitrary Swift/Foundation value into a JSON value.
    static func from(_ any: Any?) -> PythonJSONValue {
        guard let any else { return .null }
        if any is NSNull { return .null }
        if let value = any as? String { return .string(value) }
        if let value = any as? [Any] { return .array(value.map { from($0) }) }
        if let value = any as? [String: Any] {
            // Swift dictionaries are unordered; sort keys so records stay deterministic.
            return .object(value.keys.sorted().map { ($0, from(value[$0])) })
        }
        let dynamicType = type(of: any)
        if dynamicType == Bool.self, let value = any as? Bool { return .bool(value) }
        if dynamicType == Int.self, let value = any as? Int { return .int(value) }
        if dynamicType == Double.self, let value = any as? Double { return .double(value) }
        if let number = any as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            let doubleValue = number.doubleValue
            if doubleValue == doubleValue.rounded(), abs(doubleValue) < 9.0e15 { return .int(number.intValue) }
            return .double(doubleValue)
        }
        return .string(String(describing: any))
    }
}

// MARK: - Regex + text helpers

private func makeRegex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
    do {
        return try NSRegularExpression(pattern: pattern, options: options)
    } catch {
        fatalError("invalid regular expression: \(pattern)")
    }
}

private let lineTimestampRegex = makeRegex("^\\[(\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2}(?:\\.\\d+)?)\\]")
private let screenshotRegex = makeRegex("\\[SCREENSHOT:([^\\]]+)\\]\\s+seq=(\\d+)\\s+size=(\\d+)x(\\d+)\\s+file=(\\S+)")
private let fullDateTimeRegex = makeRegex("^(\\d{4})-(\\d{2})-(\\d{2})[ T](\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.(\\d{1,6}))?)?$")
private let timeOnlyParseRegex = makeRegex("^(\\d{1,2}):(\\d{2})(?::(\\d{2})(?:\\.(\\d{1,6}))?)?$")
private let timeOnlyTokenRegex = makeRegex("^\\d{1,2}:\\d{2}(?::\\d{2}(?:\\.\\d+)?)?$")
private let dateOnlyTokenRegex = makeRegex("^\\d{4}-\\d{2}-\\d{2}$")
private let datePrefixRegex = makeRegex("^\\d{4}-\\d{2}-\\d{2}")
private let intRangeRegex = makeRegex("^(\\d+)\\s*(?:-|\\.\\.)\\s*(\\d+)$")
private let relativeDurationRegex = makeRegex(
    "^(\\d+(?:\\.\\d+)?)\\s*(s|sec|secs|second|seconds|m|min|mins|minute|minutes|h|hr|hrs|hour|hours)$",
    options: [.caseInsensitive]
)
private let recallDirectiveRegex = makeRegex("^(?:recall_history|search_history)\\b(.*)$", options: [.caseInsensitive])

private let gregorianCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone.current
    return calendar
}()

private func regexGroups(_ regex: NSRegularExpression, _ text: String) -> [String]? {
    let ns = text as NSString
    guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else {
        return nil
    }
    var out: [String] = []
    out.reserveCapacity(match.numberOfRanges)
    for index in 0..<match.numberOfRanges {
        let range = match.range(at: index)
        out.append(range.location == NSNotFound ? "" : ns.substring(with: range))
    }
    return out
}

private func isTimeOnlyToken(_ text: String) -> Bool {
    regexGroups(timeOnlyTokenRegex, text) != nil
}

private func isTimestampToken(_ text: String) -> Bool {
    regexGroups(fullDateTimeRegex, text) != nil || isTimeOnlyToken(text)
}

private func isAllDigits(_ text: String) -> Bool {
    !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) }
}

/// Python `str.splitlines()` equivalent: split on newlines and drop a single trailing empty element.
private func textLines(_ text: String) -> [String] {
    let normalized = text
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if lines.last == "" { lines.removeLast() }
    return lines
}

/// Python negative-slice `items[-count:]` semantics (including `count == 0` meaning "all").
private func pythonSliceTail<T>(_ items: [T], _ count: Int) -> [T] {
    if count > 0 { return Array(items.suffix(count)) }
    if count == 0 { return items }
    return Array(items.dropFirst(min(items.count, -count)))
}

private func roundTo(_ value: Double, _ digits: Int) -> Double {
    let factor = pow(10.0, Double(digits))
    return (value * factor).rounded() / factor
}

/// Collapse a multi-line blob into one compact preview line.
private func compactPreview(_ text: String, limit: Int, separator: String = " | ") -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let single = trimmed.replacingOccurrences(of: "\n", with: separator)
    return String(single.prefix(limit))
}

// MARK: - Timestamp parsing / formatting

/// Parse `history.txt` timestamp tokens exactly like Python `_parse_ts_str`:
/// full `YYYY-MM-DD HH:MM[:SS[.ffffff]]`, or time-only `HH:MM[:SS[.ffffff]]` resolved
/// against `defaultDate` (naive local time, matching `datetime.strptime`).
public func parseHistoryTimestamp(_ raw: String, defaultDate: Date? = nil) -> Date? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return nil }
    if let groups = regexGroups(fullDateTimeRegex, text) {
        return makeDate(
            year: Int(groups[1]),
            month: Int(groups[2]),
            day: Int(groups[3]),
            hour: Int(groups[4]),
            minute: Int(groups[5]),
            second: groups[6].isEmpty ? 0 : Int(groups[6]),
            fraction: groups[7]
        )
    }
    if let groups = regexGroups(timeOnlyParseRegex, text) {
        let base = defaultDate ?? Date()
        let components = gregorianCalendar.dateComponents([.year, .month, .day], from: base)
        return makeDate(
            year: components.year,
            month: components.month,
            day: components.day,
            hour: Int(groups[1]),
            minute: Int(groups[2]),
            second: groups[3].isEmpty ? 0 : Int(groups[3]),
            fraction: groups[4]
        )
    }
    return nil
}

private func makeDate(
    year: Int?,
    month: Int?,
    day: Int?,
    hour: Int?,
    minute: Int?,
    second: Int?,
    fraction: String
) -> Date? {
    guard let year, let month, let day, let hour, let minute, let second else { return nil }
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.second = second
    if !fraction.isEmpty {
        var padded = fraction
        while padded.count < 6 { padded += "0" }
        if let micros = Int(padded.prefix(6)) {
            components.nanosecond = micros * 1000
        }
    }
    return gregorianCalendar.date(from: components)
}

private func historySecondString(_ date: Date) -> String {
    let c = gregorianCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    return String(
        format: "%04d-%02d-%02d %02d:%02d:%02d",
        c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
    )
}

private func timeOfDayString(_ date: Date) -> String {
    let c = gregorianCalendar.dateComponents([.hour, .minute, .second], from: date)
    return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
}

private func frameFileStamp(_ ts: Double) -> String {
    let c = gregorianCalendar.dateComponents(
        [.year, .month, .day, .hour, .minute, .second, .nanosecond],
        from: Date(timeIntervalSince1970: ts)
    )
    let millis = (c.nanosecond ?? 0) / 1_000_000
    return String(
        format: "%04d%02d%02d_%02d%02d%02d_%03d",
        c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0, millis
    )
}

private func parseRelativeSeconds(_ token: String) -> Double? {
    guard let groups = regexGroups(relativeDurationRegex, token.trimmingCharacters(in: .whitespaces)) else {
        return nil
    }
    guard let value = Double(groups[1]) else { return nil }
    let unit = groups[2].lowercased()
    if unit.hasPrefix("h") { return value * 3600.0 }
    if unit.hasPrefix("m") { return value * 60.0 }
    return value
}

// MARK: - shlex.split equivalent

/// Minimal POSIX `shlex.split` replacement: whitespace separators, single/double quotes,
/// backslash escapes. Returns `nil` on an unterminated quote (caller then falls back to
/// a plain whitespace split, exactly like Python).
private func shellSplit(_ text: String) -> [String]? {
    var tokens: [String] = []
    var current = ""
    var hasCurrent = false
    var quote: Character?
    var index = text.startIndex

    while index < text.endIndex {
        let character = text[index]
        if let activeQuote = quote {
            if character == activeQuote {
                quote = nil
            } else if character == "\\" && activeQuote == "\"" {
                let next = text.index(after: index)
                if next < text.endIndex {
                    current.append(text[next])
                    index = next
                } else {
                    current.append(character)
                }
            } else {
                current.append(character)
            }
            hasCurrent = true
        } else {
            switch character {
            case " ", "\t", "\n":
                if hasCurrent {
                    tokens.append(current)
                    current = ""
                    hasCurrent = false
                }
            case "'", "\"":
                quote = character
                hasCurrent = true
            case "\\":
                let next = text.index(after: index)
                if next < text.endIndex {
                    current.append(text[next])
                    index = next
                } else {
                    current.append(character)
                }
                hasCurrent = true
            default:
                current.append(character)
                hasCurrent = true
            }
        }
        index = text.index(after: index)
    }

    if quote != nil { return nil }
    if hasCurrent { tokens.append(current) }
    return tokens
}

// MARK: - RecallDirective

/// Parsed `recall_history` / `search_history` slow-model directive.
///
/// Mirrors the dict returned by Python `parse_recall_directive`, with typed fields the Swift
/// runtime can consume directly.
public struct RecallDirective: Sendable {
    public enum Kind: String, Sendable {
        /// Explicit `start`/`end` timestamp window.
        case timeWindow = "time"
        /// Relative window (`last 5m`, `120s`, bare directive defaulting to 300s).
        case last
        /// Entry (turn) index range (`turns 2-5`, `entries 1..10`).
        case entries
        /// Screenshot sequence range (`seq 3-8`).
        case seq
        /// Keyword-only search over the whole session.
        case keyword
    }

    public enum RangeKind: String, Sendable {
        case entries
        case seq
    }

    public var kind: Kind
    public var start: String?
    public var end: String?
    public var lastSeconds: Double?
    public var keyword: String
    public var rangeKind: RangeKind?
    public var rangeStart: Int?
    public var rangeEnd: Int?
    public var rawPlan: String
    /// `start` resolved to an absolute epoch (reference date = parse time / session tail).
    public let startTs: Double?
    /// `end` resolved to an absolute epoch (reference date = parse time / session tail).
    public let endTs: Double?

    public init(
        kind: Kind,
        start: String? = nil,
        end: String? = nil,
        lastSeconds: Double? = nil,
        keyword: String = "",
        rangeKind: RangeKind? = nil,
        rangeStart: Int? = nil,
        rangeEnd: Int? = nil,
        rawPlan: String = "",
        referenceDate: Date = Date()
    ) {
        self.kind = kind
        self.start = start
        self.end = end
        self.lastSeconds = lastSeconds
        self.keyword = keyword
        self.rangeKind = rangeKind
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
        self.rawPlan = rawPlan
        self.startTs = start.flatMap { parseHistoryTimestamp($0, defaultDate: referenceDate)?.timeIntervalSince1970 }
        self.endTs = end.flatMap { parseHistoryTimestamp($0, defaultDate: referenceDate)?.timeIntervalSince1970 }
    }

    /// Entry range as `(start, end)` when `rangeKind == .entries`.
    public var turns: (Int, Int)? {
        guard rangeKind == .entries, let rangeStart, let rangeEnd else { return nil }
        return (rangeStart, rangeEnd)
    }

    /// Screenshot seq range as `(start, end)` when `rangeKind == .seq`.
    public var seq: (Int, Int)? {
        guard rangeKind == .seq, let rangeStart, let rangeEnd else { return nil }
        return (rangeStart, rangeEnd)
    }

    /// Human-readable scope used in logs / recall headers.
    public var rangeDescription: String {
        switch kind {
        case .last:
            let seconds = lastSeconds ?? 300
            if seconds == seconds.rounded() {
                return "last \(Int(seconds))s"
            }
            return "last \(seconds)s"
        case .timeWindow:
            let startText = start ?? ""
            let endText = end ?? ""
            if endText.isEmpty { return startText }
            return "\(startText)..\(endText)"
        case .entries:
            return "turns \(rangeStart ?? 0)..\(rangeEnd ?? 0)"
        case .seq:
            return "frame seq \(rangeStart ?? 0)..\(rangeEnd ?? 0)"
        case .keyword:
            return keyword.isEmpty ? "full session" : "keyword \"\(keyword)\""
        }
    }

    /// Python-shaped dict for parity checks / debugging.
    public func toPythonDict() -> [String: Any] {
        [
            "start": start.map { $0 as Any } ?? NSNull(),
            "end": end.map { $0 as Any } ?? NSNull(),
            "last_seconds": lastSeconds.map { $0 as Any } ?? NSNull(),
            "keyword": keyword,
            "range_kind": rangeKind.map { $0.rawValue as Any } ?? NSNull(),
            "range_start": rangeStart.map { $0 as Any } ?? NSNull(),
            "range_end": rangeEnd.map { $0 as Any } ?? NSNull(),
        ]
    }
}

private func makeDirective(
    kind: RecallDirective.Kind,
    start: String? = nil,
    end: String? = nil,
    lastSeconds: Double? = nil,
    keyword: String = "",
    rangeKind: RecallDirective.RangeKind? = nil,
    rangeStart: Int? = nil,
    rangeEnd: Int? = nil,
    rawPlan: String,
    now: Double
) -> RecallDirective {
    RecallDirective(
        kind: kind,
        start: start,
        end: end,
        lastSeconds: lastSeconds,
        keyword: keyword,
        rangeKind: rangeKind,
        rangeStart: rangeStart,
        rangeEnd: rangeEnd,
        rawPlan: rawPlan,
        referenceDate: Date(timeIntervalSince1970: now)
    )
}

/// Parse a slow-model `recall_history` / `search_history` directive from `next_action_plan`.
///
/// Supported forms (the slow model's 3-key JSON schema stays unchanged):
/// - Time window:
///   `recall_history 08:25:00 08:26:30`
///   `recall_history 08:25:00-08:26:30` / `recall_history 08:25 08:27 "arxiv"`
///   `recall_history 2026-12-16 08:25:00 2026-12-16 08:26:30`
///   `recall_history last 5m` / `recall_history last 120s "PDF"`
/// - Turn / entry / frame-seq range:
///   `recall_history turns 1-5` / `recall_history turns 2 6`
///   `recall_history entries 1..10`
///   `recall_history seq 3-8`
/// - Keyword-only fallback:
///   `recall_history "arxiv"` / `search_history "arxiv"`
public func parseRecallDirective(_ plan: String, now: Double = Date().timeIntervalSince1970) -> RecallDirective? {
    let text = plan.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return nil }
    let firstLine = textLines(text).first?.trimmingCharacters(in: .whitespaces) ?? ""
    guard let directiveGroups = regexGroups(recallDirectiveRegex, firstLine) else { return nil }

    let rest = directiveGroups[1].trimmingCharacters(in: .whitespaces)
    if rest.isEmpty {
        return makeDirective(kind: .last, lastSeconds: 300.0, rawPlan: plan, now: now)
    }

    let tokens: [String]
    if let shlexed = shellSplit(rest) {
        tokens = shlexed
    } else {
        tokens = rest.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
    if tokens.isEmpty {
        return makeDirective(kind: .last, lastSeconds: 300.0, rawPlan: plan, now: now)
    }

    // Form 0: `turns|entries|steps|seq <A>-<B>` or `<A> <B>`
    let rangeKeywords: Set<String> = ["turn", "turns", "entry", "entries", "step", "steps", "seq", "frames"]
    if let head = tokens.first, rangeKeywords.contains(head.lowercased()), tokens.count >= 2 {
        let rangeKind: RecallDirective.RangeKind =
            (head.lowercased() == "seq" || head.lowercased() == "frames") ? .seq : .entries
        let directiveKind: RecallDirective.Kind = rangeKind == .seq ? .seq : .entries

        if let groups = regexGroups(intRangeRegex, tokens[1]), let a = Int(groups[1]), let b = Int(groups[2]) {
            let keyword = tokens.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return makeDirective(
                kind: directiveKind,
                keyword: keyword,
                rangeKind: rangeKind,
                rangeStart: min(a, b),
                rangeEnd: max(a, b),
                rawPlan: plan,
                now: now
            )
        }
        if isAllDigits(tokens[1]), let a = Int(tokens[1]) {
            var nextIndex = 2
            if nextIndex < tokens.count, ["to", "~", "-", ".."].contains(tokens[nextIndex].lowercased()) {
                nextIndex += 1
            }
            if nextIndex < tokens.count, isAllDigits(tokens[nextIndex]), let b = Int(tokens[nextIndex]) {
                let keyword = tokens.dropFirst(nextIndex + 1).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                return makeDirective(
                    kind: directiveKind,
                    keyword: keyword,
                    rangeKind: rangeKind,
                    rangeStart: min(a, b),
                    rangeEnd: max(a, b),
                    rawPlan: plan,
                    now: now
                )
            }
            let keyword = tokens.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return makeDirective(
                kind: directiveKind,
                keyword: keyword,
                rangeKind: rangeKind,
                rangeStart: a,
                rangeEnd: a,
                rawPlan: plan,
                now: now
            )
        }
    }

    // Expand compact `HH:MM:SS-HH:MM:SS` or `HH:MM..HH:MM`
    var expanded: [String] = []
    for token in tokens {
        if token.contains(".."), !token.hasPrefix("..") {
            let pieces = token.components(separatedBy: "..")
            var parts: [String] = []
            if let first = pieces.first { parts.append(first) }
            if pieces.count > 1 { parts.append(pieces[1...].joined(separator: "..")) }
            let filtered = parts.filter { !$0.isEmpty }
            if filtered.count == 2, isTimeOnlyToken(filtered[0]), isTimeOnlyToken(filtered[1]) {
                expanded.append(contentsOf: filtered)
                continue
            }
        }
        if token.contains("-"), regexGroups(datePrefixRegex, token) == nil {
            if let dash = token.range(of: "-") {
                let parts = [String(token[..<dash.lowerBound]), String(token[dash.upperBound...])].filter { !$0.isEmpty }
                if parts.count == 2, isTimeOnlyToken(parts[0]), isTimeOnlyToken(parts[1]) {
                    expanded.append(contentsOf: parts)
                    continue
                }
            }
        }
        expanded.append(token)
    }

    // Filter connector words like "to" / "~" between two timestamps
    var cleaned: [String] = []
    var index = 0
    while index < expanded.count {
        let token = expanded[index]
        if regexGroups(dateOnlyTokenRegex, token) != nil,
           index + 1 < expanded.count,
           isTimeOnlyToken(expanded[index + 1]) {
            cleaned.append("\(token) \(expanded[index + 1])")
            index += 2
            continue
        }
        if ["to", "~", "->", "—", "–"].contains(token.lowercased()), !cleaned.isEmpty {
            index += 1
            continue
        }
        cleaned.append(token)
        index += 1
    }

    // Form 1: `last <duration> [keyword...]`
    if let head = cleaned.first, head.lowercased() == "last", cleaned.count >= 2 {
        if let seconds = parseRelativeSeconds(cleaned[1]) {
            let keyword = cleaned.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return makeDirective(kind: .last, lastSeconds: seconds, keyword: keyword, rawPlan: plan, now: now)
        }
        if cleaned.count >= 3, let seconds = parseRelativeSeconds(cleaned[1] + cleaned[2]) {
            let keyword = cleaned.dropFirst(3).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return makeDirective(kind: .last, lastSeconds: seconds, keyword: keyword, rawPlan: plan, now: now)
        }
    }

    // Form 2: `<start_ts> [<end_ts>] [keyword...]`
    if let head = cleaned.first, isTimestampToken(head) {
        if cleaned.count >= 2, isTimestampToken(cleaned[1]) {
            let keyword = cleaned.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return makeDirective(
                kind: .timeWindow,
                start: head,
                end: cleaned[1],
                keyword: keyword,
                rawPlan: plan,
                now: now
            )
        }
        let keyword = cleaned.dropFirst(1).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return makeDirective(kind: .timeWindow, start: head, end: nil, keyword: keyword, rawPlan: plan, now: now)
    }

    // Form 3: relative duration without `last` (e.g. `recall_history 5m`)
    if let head = cleaned.first, let seconds = parseRelativeSeconds(head) {
        let keyword = cleaned.dropFirst(1).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return makeDirective(kind: .last, lastSeconds: seconds, keyword: keyword, rawPlan: plan, now: now)
    }

    // Form 4: keyword-only fallback
    return makeDirective(
        kind: .keyword,
        keyword: cleaned.joined(separator: " ").trimmingCharacters(in: .whitespaces),
        rawPlan: plan,
        now: now
    )
}

/// Execute a parsed directive against a session store and return the recalled window.
///
/// This is the Swift equivalent of the runtime's
/// `history.recall_window(**recall_req)` call, routing every directive form to the matching
/// `HistoryStore` overload. Returns `nil` only if the store cannot produce a result.
public func executeRecallDirective(
    _ directive: RecallDirective,
    history: HistoryStore,
    now: Double = Date().timeIntervalSince1970
) -> HistoryRecallResult? {
    switch directive.kind {
    case .entries, .seq:
        guard let rangeKind = directive.rangeKind,
              let rangeStart = directive.rangeStart,
              let rangeEnd = directive.rangeEnd else {
            return history.recallWindow(start: nil, end: nil, keyword: directive.keyword, now: now)
        }
        return history.recallWindow(
            start: nil,
            end: nil,
            keyword: directive.keyword,
            rangeKind: rangeKind.rawValue,
            rangeStart: rangeStart,
            rangeEnd: rangeEnd,
            now: now
        )
    case .last:
        return history.recallWindow(
            start: nil,
            end: nil,
            lastSeconds: directive.lastSeconds ?? 300.0,
            keyword: directive.keyword,
            now: now
        )
    case .timeWindow:
        return history.recallWindow(
            start: directive.start,
            end: directive.end,
            keyword: directive.keyword,
            now: now
        )
    case .keyword:
        return history.recallWindow(start: nil, end: nil, keyword: directive.keyword, now: now)
    }
}

/// Evenly sample at most `maxItems` frames across the matched list (first + last always kept).
private func sampleEvenly(_ items: [ScreenFrame], maxItems: Int) -> [ScreenFrame] {
    if maxItems <= 0 || items.count <= maxItems {
        return Array(items.prefix(max(0, maxItems)))
    }
    if maxItems == 1 {
        return [items[items.count - 1]]
    }
    let count = items.count
    var seen = Set<Int>()
    var out: [ScreenFrame] = []
    for index in 0..<maxItems {
        let position = Int((Double(index) * Double(count - 1) / Double(maxItems - 1)).rounded(.toNearestOrEven))
        if !seen.contains(position) {
            seen.insert(position)
            out.append(items[position])
        }
    }
    return out
}

private func reflectionJSON(_ decision: ReflectionDecision) -> PythonJSONValue {
    .object([
        ("task_completed", .bool(decision.taskCompleted)),
        ("should_continue", .bool(decision.shouldContinue)),
        ("next_action_plan", .string(decision.nextActionPlan)),
    ])
}

private func actionResultJSON(_ result: ActionResult) -> PythonJSONValue {
    .object([
        ("raw", .string(result.command.raw)),
        ("verb", .string(result.command.verb)),
        ("args", PythonJSONValue.from(result.command.args)),
        ("ok", .bool(result.ok)),
        ("error", result.error.map { PythonJSONValue.string($0) } ?? .null),
        ("elapsed_ms", .double(roundTo(result.elapsedMs, 2))),
        ("simulated", .bool(result.simulated)),
        ("ts", .string(formatAgentTimestamp(result.finishedAt))),
    ])
}

// MARK: - HistoryStore

/// Persistent dual-format session memory (`history.txt` + structured `events.jsonl` + `frames/`).
///
/// Every initial screenshot, post-action screenshot, user utterance, streamed action, low-think
/// reflection JSON, recall, and slow-model bash execution is persisted chronologically with
/// millisecond timestamps. `recallWindow` returns BOTH matching log lines AND evenly sampled
/// screenshots from the requested time / entry / frame-seq window.
public final class HistoryStore: @unchecked Sendable {
    public let sessionId: String
    public let sessionDir: String
    public let historyPath: String
    public let framesDir: String
    public let eventsPath: String

    private var eventSeq: Int = 0
    private let fileManager = FileManager.default

    public init(runsDir: String = "runs", sessionId: String? = nil) {
        let resolvedSessionId = sessionId ?? HistoryStore.makeSessionId()
        self.sessionId = resolvedSessionId

        var baseRuns = (runsDir as NSString).expandingTildeInPath
        if baseRuns.isEmpty { baseRuns = "runs" }
        let candidateFrames = ((baseRuns as NSString).appendingPathComponent(resolvedSessionId) as NSString)
            .appendingPathComponent("frames")
        var created = (try? FileManager.default.createDirectory(
            atPath: candidateFrames,
            withIntermediateDirectories: true
        )) != nil
        if !created {
            // Fall back to the app's user data dir, mirroring the Python OSError fallback.
            baseRuns = AgentConfigDefaults.defaultUserDataDir().appendingPathComponent("runs").path
            let fallbackFrames = ((baseRuns as NSString).appendingPathComponent(resolvedSessionId) as NSString)
                .appendingPathComponent("frames")
            created = (try? FileManager.default.createDirectory(
                atPath: fallbackFrames,
                withIntermediateDirectories: true
            )) != nil
            _ = created
        }

        let directory = (baseRuns as NSString).appendingPathComponent(resolvedSessionId)
        self.sessionDir = directory
        self.framesDir = (directory as NSString).appendingPathComponent("frames")
        self.historyPath = (directory as NSString).appendingPathComponent("history.txt")
        self.eventsPath = (directory as NSString).appendingPathComponent("events.jsonl")

        if !FileManager.default.fileExists(atPath: historyPath) {
            appendLine("=== SKYDIVE-AGENT SESSION \(resolvedSessionId) STARTED AT \(formatAgentTimestamp()) ===")
        }
    }

    // MARK: Paths

    public var sessionDirURL: URL { URL(fileURLWithPath: sessionDir, isDirectory: true) }
    public var historyURL: URL { URL(fileURLWithPath: historyPath) }
    public var framesURL: URL { URL(fileURLWithPath: framesDir, isDirectory: true) }
    public var eventsURL: URL { URL(fileURLWithPath: eventsPath) }

    private static func makeSessionId() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return formatter.string(from: Date()) + "-" + String(hex.prefix(6))
    }

    // MARK: Low-level append

    private func fileText(_ path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }

    private func appendRaw(_ line: String, to path: String) {
        var body = line
        while body.hasSuffix("\n") { body.removeLast() }
        body += "\n"
        guard let data = body.data(using: .utf8) else { return }
        if !fileManager.fileExists(atPath: path) {
            fileManager.createFile(atPath: path, contents: data)
            return
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Best effort: history logging must never abort the agent loop.
        }
    }

    private func appendLine(_ line: String) {
        appendRaw(line, to: historyPath)
    }

    /// Append a raw `history.txt` line (same behavior as Python `_append_line`).
    public func appendHistoryLine(_ line: String) {
        appendLine(line)
    }

    private func appendEvent(_ kind: String, ts: Double? = nil, fields: [(String, PythonJSONValue)]) {
        eventSeq += 1
        let stamp = ts ?? Date().timeIntervalSince1970
        var pairs: [(String, PythonJSONValue)] = [
            ("idx", .int(eventSeq)),
            ("ts", .double(roundTo(stamp, 3))),
            ("ts_str", .string(formatAgentTimestamp(stamp))),
            ("kind", .string(kind)),
        ]
        pairs.append(contentsOf: fields)
        appendRaw(PythonJSONValue.object(pairs).serialized(), to: eventsPath)
    }

    // MARK: Screenshots

    /// Persist one frame's bytes under `frames/`, then log it to `history.txt` and `events.jsonl`.
    @discardableResult
    public func saveFrame(_ frame: ScreenFrame, label: String = "frame") -> ScreenFrame {
        let stamp = frameFileStamp(frame.ts)
        let ext = frame.mimeType.lowercased().contains("png") ? "png" : "jpg"
        let fileName = String(format: "seq_%04d_", frame.seq) + label + "_" + stamp + "." + ext
        let filePath = (framesDir as NSString).appendingPathComponent(fileName)
        try? frame.jpegBytes.write(to: URL(fileURLWithPath: filePath))
        let relative = "frames/\(fileName)"
        appendLine("[\(frame.tsStr)] [SCREENSHOT:\(label)] seq=\(frame.seq) size=\(frame.width)x\(frame.height) file=\(relative)")
        appendEvent("screenshot", ts: frame.ts, fields: [
            ("label", .string(label)),
            ("seq", .int(frame.seq)),
            ("width", .int(frame.width)),
            ("height", .int(frame.height)),
            ("file", .string(relative)),
        ])
        return ScreenFrame(
            jpegBytes: frame.jpegBytes,
            width: frame.width,
            height: frame.height,
            seq: frame.seq,
            ts: frame.ts,
            mimeType: frame.mimeType,
            savedPath: filePath
        )
    }

    // MARK: Event logging

    public func logUserInput(_ text: String, source: String, ts: Double? = nil) {
        appendLine("[\(formatAgentTimestamp(ts))] [USER:\(source)] \(text)")
        appendEvent("user_input", ts: ts, fields: [
            ("source", .string(source)),
            ("text", .string(text)),
        ])
    }

    public func logActions(step: Int, rawLines: String, results: [ActionResult], ttftMs: Double? = nil) {
        let ttft = ttftMs.map { " ttft=" + String(format: "%.1f", $0) + "ms" } ?? ""
        appendLine("[\(formatAgentTimestamp())] [FAST_ACTION step=\(step)\(ttft)]")
        for result in results {
            let status = result.ok ? "OK" : "ERR(\(result.error ?? "None"))"
            let simulated = result.simulated ? " [dry-run]" : ""
            appendLine(
                "  - [\(formatAgentTimestamp(result.finishedAt))] \(result.command.raw) -> \(status) "
                    + "(\(String(format: "%.1f", result.elapsedMs))ms)\(simulated)"
            )
        }
        let trimmedRaw = rawLines.trimmingCharacters(in: .whitespacesAndNewlines)
        if results.isEmpty && !trimmedRaw.isEmpty {
            appendLine("  - raw: \(trimmedRaw)")
        }
        appendEvent("fast_action", fields: [
            ("step", .int(step)),
            ("ttft_ms", ttftMs.map { PythonJSONValue.double(roundTo($0, 1)) } ?? PythonJSONValue.null),
            ("raw", .string(trimmedRaw)),
            ("results", .array(results.map { actionResultJSON($0) })),
        ])
    }

    /// Log one low-think reflection (decision JSON plus optional raw content / loop diagnostics).
    public func logReflection(
        step: Int,
        decision: ReflectionDecision,
        rawContent: String,
        elapsedMs: Double,
        rawLines: String = "",
        loopNote: String = "",
        frameWarning: String = ""
    ) {
        let payload = reflectionJSON(decision).serialized()
        appendLine("[\(formatAgentTimestamp())] [LOW_THINK_REFLECT step=\(step) \(String(format: "%.1f", elapsedMs))ms] \(payload)")
        let rawPreview = compactPreview(rawContent, limit: 240, separator: " ")
        if !rawPreview.isEmpty {
            appendLine("  - raw_content: \(rawPreview)")
        }
        let linesPreview = compactPreview(rawLines, limit: 240)
        if !linesPreview.isEmpty {
            appendLine("  - raw: \(linesPreview)")
        }
        if !loopNote.isEmpty {
            appendLine("  - loop_note: \(compactPreview(loopNote, limit: 240, separator: " "))")
        }
        if !frameWarning.isEmpty {
            appendLine("  - frame_warning: \(compactPreview(frameWarning, limit: 240, separator: " "))")
        }
        var fields: [(String, PythonJSONValue)] = [
            ("step", .int(step)),
            ("elapsed_ms", .double(roundTo(elapsedMs, 1))),
            ("decision", reflectionJSON(decision)),
        ]
        if !rawContent.isEmpty {
            fields.append(("raw_content", .string(String(rawContent.prefix(1200)))))
        }
        if !loopNote.isEmpty { fields.append(("loop_note", .string(loopNote))) }
        if !frameWarning.isEmpty { fields.append(("frame_warning", .string(frameWarning))) }
        appendEvent("reflection", fields: fields)
    }

    /// Python-compatible overload: logs the reasoning preview as `low_think_summary`.
    public func logReflection(step: Int, decision: ReflectionDecision, elapsedMs: Double, reasoningPreview: String = "") {
        let payload = reflectionJSON(decision).serialized()
        appendLine("[\(formatAgentTimestamp())] [LOW_THINK_REFLECT step=\(step) \(String(format: "%.1f", elapsedMs))ms] \(payload)")
        let compact = compactPreview(reasoningPreview, limit: 240, separator: " ")
        if !compact.isEmpty {
            appendLine("  - low_think_summary: \(compact)")
        }
        appendEvent("reflection", fields: [
            ("step", .int(step)),
            ("elapsed_ms", .double(roundTo(elapsedMs, 1))),
            ("decision", reflectionJSON(decision)),
        ])
    }

    public func logEviction(dropped: Int, kept: Int, estTokens: Int) {
        appendLine("[\(formatAgentTimestamp())] [CONTEXT_32K_SLIDE] evicted=\(dropped) kept=\(kept) est_tokens=\(estTokens)")
        appendEvent("eviction", fields: [
            ("evicted", .int(dropped)),
            ("kept", .int(kept)),
            ("est_tokens", .int(estTokens)),
        ])
    }

    public func logRecall(_ result: HistoryRecallResult) {
        let scope = result.rangeDesc.isEmpty ? "\(result.startTsStr)..\(result.endTsStr)" : result.rangeDesc
        appendLine(
            "[\(formatAgentTimestamp())] [HISTORY_RECALL] range=\(scope) "
                + "lines=\(result.totalMatchedLines) frames=\(result.frames.count)/\(result.totalMatchedFrames)"
        )
        appendEvent("recall", fields: [
            ("range", .string(scope)),
            ("keyword", .string(result.keyword)),
            ("matched_lines", .int(result.totalMatchedLines)),
            ("attached_frames", .int(result.frames.count)),
        ])
    }

    /// Log a slow-model bash execution that was issued from reflection step `step` (tool round `toolIndex`).
    public func logBash(step: Int, toolIndex: Int, result: BashExecResult) {
        appendBashRecord(
            command: result.command,
            exitCode: result.exitCode,
            elapsedMs: result.elapsedMs,
            stdout: result.stdout,
            stderr: result.stderr,
            blocked: result.blocked,
            step: step,
            toolIndex: toolIndex
        )
    }

    /// Python-compatible overload taking raw bash fields.
    public func logBash(
        command: String,
        exitCode: Int,
        elapsedMs: Double,
        stdout: String,
        stderr: String,
        blocked: Bool = false
    ) {
        appendBashRecord(
            command: command,
            exitCode: exitCode,
            elapsedMs: elapsedMs,
            stdout: stdout,
            stderr: stderr,
            blocked: blocked,
            step: nil,
            toolIndex: nil
        )
    }

    private func appendBashRecord(
        command: String,
        exitCode: Int,
        elapsedMs: Double,
        stdout: String,
        stderr: String,
        blocked: Bool,
        step: Int?,
        toolIndex: Int?
    ) {
        let status = blocked ? "BLOCKED" : "exit=\(exitCode)"
        appendLine("[\(formatAgentTimestamp())] [SLOW_BASH \(status) \(String(format: "%.1f", elapsedMs))ms] $ \(command)")
        let outPreview = compactPreview(stdout, limit: 240)
        let errPreview = compactPreview(stderr, limit: 240)
        if !outPreview.isEmpty { appendLine("  - stdout: \(outPreview)") }
        if !errPreview.isEmpty { appendLine("  - stderr: \(errPreview)") }
        var fields: [(String, PythonJSONValue)] = [
            ("command", .string(command)),
            ("exit_code", .int(exitCode)),
            ("blocked", .bool(blocked)),
            ("elapsed_ms", .double(roundTo(elapsedMs, 1))),
            ("stdout", .string(String(stdout.prefix(1200)))),
            ("stderr", .string(String(stderr.prefix(1200)))),
        ]
        if let step { fields.append(("step", .int(step))) }
        if let toolIndex { fields.append(("tool_index", .int(toolIndex))) }
        appendEvent("bash", fields: fields)
    }

    // MARK: Reading

    public func readTail(maxLines: Int = 40) -> String {
        guard let text = fileText(historyPath) else { return "" }
        return pythonSliceTail(textLines(text), maxLines).joined(separator: "\n")
    }

    /// Group `history.txt` lines into timestamped blocks (preserving indented action/summary sub-lines).
    private func parseEntries() -> [(date: Date, lines: [String])] {
        guard let text = fileText(historyPath) else { return [] }
        var entries: [(Date, [String])] = []
        var currentDate: Date?
        var currentLines: [String] = []
        for line in textLines(text) {
            if let groups = regexGroups(lineTimestampRegex, line),
               let parsed = parseHistoryTimestamp(groups[1]) {
                if let date = currentDate, !currentLines.isEmpty {
                    entries.append((date, currentLines))
                }
                currentDate = parsed
                currentLines = [line]
                continue
            }
            if line.hasPrefix("  "), currentDate != nil {
                currentLines.append(line)
            }
        }
        if let date = currentDate, !currentLines.isEmpty {
            entries.append((date, currentLines))
        }
        return entries
    }

    /// `(earliest_ts_str, latest_ts_str)` recorded in `history.txt`, or `nil` if empty.
    public func timeBounds() -> (String, String)? {
        let entries = parseEntries()
        guard let first = entries.first, let last = entries.last else { return nil }
        return (historySecondString(first.date), historySecondString(last.date))
    }

    /// Compact index of archived time range, entry count, frame count, and recent user requests.
    public func sessionIndex(maxUserItems: Int = 6) -> String {
        let entries = parseEntries()
        guard let first = entries.first, let last = entries.last else { return "" }
        let startString = historySecondString(first.date)
        let endString = historySecondString(last.date)
        let frameCount = entries.reduce(0) { $0 + ($1.lines.first?.contains("[SCREENSHOT:") == true ? 1 : 0) }
        var userItems: [String] = []
        for (offset, entry) in entries.enumerated() {
            guard let firstLine = entry.lines.first, firstLine.contains("[USER:") else { continue }
            let parts = firstLine.split(separator: "]", maxSplits: 2, omittingEmptySubsequences: false)
            let snippet = (parts.last.map(String.init) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            userItems.append("#\(offset + 1)@\(timeOfDayString(entry.date)):\(String(snippet.prefix(60)))")
        }
        let tailUsers = pythonSliceTail(userItems, maxUserItems).joined(separator: " ; ")
        var summary = "Archived memory (`\(sessionDir)`: `history.txt`, `events.jsonl`, `frames/`): "
            + "time=\(startString)..\(endString), entries=1..\(entries.count), screenshots=\(frameCount)."
        if !tailUsers.isEmpty {
            summary += " Recent goals: \(tailUsers)"
        }
        return summary
    }

    /// Load the `ScreenFrame` referenced by a `[SCREENSHOT:...]` history line.
    private func loadFrameFromLine(_ date: Date, line: String) -> ScreenFrame? {
        guard let groups = regexGroups(screenshotRegex, line) else { return nil }
        let seq = Int(groups[2]) ?? 0
        let width = Int(groups[3]) ?? 0
        let height = Int(groups[4]) ?? 0
        let relative = groups[5]
        let filePath = (sessionDir as NSString).appendingPathComponent(relative)
        let resolved = URL(fileURLWithPath: filePath).resolvingSymlinksInPath().standardizedFileURL
        let base = URL(fileURLWithPath: sessionDir).resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path == base.path || resolved.path.hasPrefix(base.path + "/") else { return nil }
        guard fileManager.fileExists(atPath: resolved.path) else { return nil }
        guard let raw = try? Data(contentsOf: resolved) else { return nil }
        let mime = resolved.pathExtension.lowercased() == "png" ? "image/png" : "image/jpeg"
        return ScreenFrame(
            jpegBytes: raw,
            width: width,
            height: height,
            seq: seq,
            ts: date.timeIntervalSince1970,
            mimeType: mime,
            savedPath: resolved.path
        )
    }

    // MARK: Recall

    /// Recall a window by absolute epoch timestamps (both endpoints inclusive).
    public func recallWindow(
        startTs: Double,
        endTs: Double,
        keyword: String = "",
        maxLines: Int = 80,
        maxImages: Int = 4
    ) -> HistoryRecallResult {
        let entries = parseEntries()
        let firstDate = Date(timeIntervalSince1970: min(startTs, endTs))
        let lastDate = Date(timeIntervalSince1970: max(startTs, endTs))
        if entries.isEmpty {
            return HistoryRecallResult(
                startTsStr: historySecondString(firstDate),
                endTsStr: historySecondString(lastDate),
                keyword: keyword
            )
        }
        let inWindow = entries.filter { $0.date >= firstDate && $0.date <= lastDate }
        return buildRecallResult(
            inWindow: inWindow,
            startDate: firstDate,
            endDate: lastDate,
            keyword: keyword,
            rangeDesc: "",
            maxLines: maxLines,
            maxImages: maxImages
        )
    }

    /// Retrieve BOTH operations/events AND screenshots from `history.txt` within a time or index range.
    ///
    /// Python-compatible signature: `start`/`end` timestamp strings (or `nil`), `lastSeconds`
    /// for relative windows, and `rangeKind` + `rangeStart`/`rangeEnd` for entry or frame-seq ranges.
    public func recallWindow(
        start: String? = nil,
        end: String? = nil,
        lastSeconds: Double? = nil,
        keyword: String = "",
        rangeKind: String? = nil,
        rangeStart: Int? = nil,
        rangeEnd: Int? = nil,
        maxLines: Int = 80,
        maxImages: Int = 4,
        now: Double? = nil
    ) -> HistoryRecallResult {
        let entries = parseEntries()
        let nowString = historySecondString(Date(timeIntervalSince1970: now ?? Date().timeIntervalSince1970))
        if entries.isEmpty {
            return HistoryRecallResult(
                startTsStr: start ?? nowString,
                endTsStr: end ?? nowString,
                keyword: keyword
            )
        }

        var rangeDesc = ""
        var startDate: Date
        var endDate: Date
        var inWindow: [(date: Date, lines: [String])]

        if rangeKind == "entries", let rangeStart, let rangeEnd {
            let low = max(1, rangeStart)
            let high = min(entries.count, rangeEnd)
            let slice = low <= high ? Array(entries[(low - 1)..<high]) : []
            startDate = slice.first?.date ?? entries[0].date
            endDate = slice.last?.date ?? entries[entries.count - 1].date
            inWindow = slice
            rangeDesc = "entries #\(low)..#\(high) (\(timeOfDayString(startDate))..\(timeOfDayString(endDate)))"
        } else if rangeKind == "seq", let rangeStart, let rangeEnd {
            // Find the time span covering screenshot seq in [rangeStart, rangeEnd]
            var seqDates: [Date] = []
            for entry in entries {
                guard let firstLine = entry.lines.first,
                      let groups = regexGroups(screenshotRegex, firstLine),
                      let seq = Int(groups[2]) else { continue }
                if seq >= rangeStart && seq <= rangeEnd {
                    seqDates.append(entry.date)
                }
            }
            if let first = seqDates.first, let last = seqDates.last {
                startDate = first.addingTimeInterval(-1)
                endDate = last.addingTimeInterval(1)
                inWindow = entries.filter { $0.date >= startDate && $0.date <= endDate }
            } else {
                startDate = entries[0].date
                endDate = entries[entries.count - 1].date
                inWindow = []
            }
            rangeDesc = "frame seq \(rangeStart)..\(rangeEnd)"
        } else {
            let referenceDate = entries[entries.count - 1].date
            if let lastSeconds, lastSeconds > 0 {
                endDate = entries[entries.count - 1].date
                startDate = endDate.addingTimeInterval(-lastSeconds)
            } else {
                var parsedStart: Date?
                var parsedEnd: Date?
                if let start, !start.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parsedStart = parseHistoryTimestamp(start, defaultDate: referenceDate)
                }
                if let end, !end.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parsedEnd = parseHistoryTimestamp(end, defaultDate: referenceDate)
                    if let candidate = parsedEnd, !end.contains(".") {
                        let parts = end.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
                        // "HH:MM" means the whole minute; "HH:MM:SS" means the whole second.
                        let span: TimeInterval = parts.count == 2 ? 59.999999 : 0.999999
                        parsedEnd = candidate.addingTimeInterval(span)
                    }
                }
                if parsedStart != nil && parsedEnd == nil {
                    parsedEnd = entries[entries.count - 1].date
                }
                if parsedStart == nil && parsedEnd == nil {
                    parsedStart = entries[0].date
                    parsedEnd = entries[entries.count - 1].date
                }
                if let s = parsedStart, let e = parsedEnd, s > e {
                    parsedStart = e
                    parsedEnd = s
                }
                guard let finalStart = parsedStart, let finalEnd = parsedEnd else {
                    return HistoryRecallResult(
                        startTsStr: historySecondString(entries[0].date),
                        endTsStr: historySecondString(entries[entries.count - 1].date),
                        keyword: keyword
                    )
                }
                startDate = finalStart
                endDate = finalEnd
            }
            inWindow = entries.filter { $0.date >= startDate && $0.date <= endDate }
        }

        return buildRecallResult(
            inWindow: inWindow,
            startDate: startDate,
            endDate: endDate,
            keyword: keyword,
            rangeDesc: rangeDesc,
            maxLines: maxLines,
            maxImages: maxImages
        )
    }

    private func buildRecallResult(
        inWindow: [(date: Date, lines: [String])],
        startDate: Date,
        endDate: Date,
        keyword: String,
        rangeDesc: String,
        maxLines: Int,
        maxImages: Int
    ) -> HistoryRecallResult {
        let lowerKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let keywordTokens = lowerKeyword.split(whereSeparator: { $0.isWhitespace }).map(String.init)

        var selected: [(date: Date, lines: [String])] = inWindow
        if !keywordTokens.isEmpty {
            var matched = Set<Int>()
            for (index, entry) in inWindow.enumerated() {
                let joined = entry.lines.joined(separator: "\n").lowercased()
                if keywordTokens.allSatisfy({ joined.contains($0) }) {
                    matched.insert(index)
                }
            }
            // AND first; fall back to OR only when the strict AND search found nothing.
            if matched.isEmpty && keywordTokens.count > 1 {
                for (index, entry) in inWindow.enumerated() {
                    let joined = entry.lines.joined(separator: "\n").lowercased()
                    if keywordTokens.contains(where: { joined.contains($0) }) {
                        matched.insert(index)
                    }
                }
            }
            var expanded = matched
            // Pull in adjacent screenshot blocks so a keyword hit still carries visual context.
            for index in matched {
                for neighbor in [index - 1, index + 1] where neighbor >= 0 && neighbor < inWindow.count {
                    if inWindow[neighbor].lines.first?.contains("[SCREENSHOT:") == true {
                        expanded.insert(neighbor)
                    }
                }
            }
            selected = expanded.sorted().map { inWindow[$0] }
        }

        var allLines: [String] = []
        var allFrames: [ScreenFrame] = []
        for entry in selected {
            guard let firstLine = entry.lines.first else { continue }
            // Never replay previous recall summaries into a new recall (avoids feedback loops).
            if firstLine.contains("[HISTORY_RECALL]") { continue }
            allLines.append(contentsOf: entry.lines)
            if firstLine.contains("[SCREENSHOT:") {
                if let frame = loadFrameFromLine(entry.date, line: firstLine) {
                    allFrames.append(frame)
                }
            }
        }

        return HistoryRecallResult(
            startTsStr: historySecondString(startDate),
            endTsStr: historySecondString(endDate),
            keyword: keyword.trimmingCharacters(in: .whitespacesAndNewlines),
            lines: pythonSliceTail(allLines, maxLines),
            frames: sampleEvenly(allFrames, maxItems: maxImages),
            totalMatchedLines: allLines.count,
            totalMatchedFrames: allFrames.count,
            rangeDesc: rangeDesc
        )
    }

    /// Case-insensitive keyword search over persisted `history.txt` lines.
    public func search(query: String, maxHits: Int = 10) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, let text = fileText(historyPath) else { return "" }
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let lines = textLines(text)
        var hits = lines.filter { line in
            let lower = line.lowercased()
            return tokens.allSatisfy { lower.contains($0) }
        }
        if hits.isEmpty && tokens.count > 1 {
            hits = lines.filter { line in
                let lower = line.lowercased()
                return tokens.contains { lower.contains($0) }
            }
        }
        return pythonSliceTail(hits, maxHits).joined(separator: "\n")
    }
}
