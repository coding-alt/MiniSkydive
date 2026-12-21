import Foundation

// MARK: - Streaming line-by-line parser for computer-use commands (native Swift port of actions/parser.py)

/// Parses one plain-text action line (`say "..."`, `click 10 20`, `pen ... color=coral`, JSON objects,
/// DSML tool-call noise, etc.) into an `ActionCommand`. Coordinates are clamped to 0..10000.
public enum ActionParser {

    // MARK: Constants

    private enum ParseError: Error { case invalid }

    private static let stringVerbs: Set<String> = [
        "say", "reply", "answer", "popup", "speak", "type",
        "open_app", "open_url", "done", "escalate", "plan",
    ]

    private static let overlayAliases: [String: String] = [
        "draw": "pen", "ink_pen": "pen", "line": "pen", "polyline": "pen", "curve": "pen",
        "highlight": "marker", "ink_marker": "marker",
        "annotate": "label", "subtitle": "caption",
        "clear_ink": "clear", "clear_overlay": "clear", "clear_draw": "clear",
    ]

    private static let overlayOptions: [String: Set<String>] = [
        "pen": ["color", "width", "ttl"],
        "marker": ["color", "width", "ttl"],
        "label": ["color", "bg", "ttl"],
        "caption": ["ttl"],
        "clear": [],
    ]

    private static let inkColors: Set<String> = [
        "coral", "amber", "sky", "mint", "violet", "white", "ink",
        "red", "crimson", "maroon", "yellow", "blue", "green", "lime", "purple",
        "pink", "magenta", "orange", "peach", "gold", "emerald", "rose",
        "cyan", "teal", "indigo", "navy", "brown", "chocolate", "tan", "beige", "cream",
        "gray", "grey", "silver", "black",
    ]

    // MARK: Compiled regular expressions

    private static let prefixRegex = try! NSRegularExpression(pattern: "^(?:[-*•>]+\\s*|\\d+[.)]\\s+|`+)")

    private static let dsmlInvokeRegex = try! NSRegularExpression(
        pattern: "^<[｜|]DSML[｜|]\\s*invoke\\s+name=[\"']([A-Za-z_]+)[\"']\\s*>?\\s*"
    )
    private static let dsmlCloseRegex = try! NSRegularExpression(pattern: "</?[｜|]DSML[｜|][^>]*>")

    private static let hexColorRegex = try! NSRegularExpression(pattern: "#[0-9a-fA-F]{6}")
    private static let pathNumRegex = try! NSRegularExpression(pattern: "[MLQCSmlqcs][+-]?\\d+(?:\\.\\d+)?")
    private static let arrowRegex = try! NSRegularExpression(pattern: "->|→")
    private static let sepCommaSemicolonRegex = try! NSRegularExpression(pattern: "[,;]+")
    private static let sepWhitespaceCommaRegex = try! NSRegularExpression(pattern: "[\\s,;，]+")

    // MARK: - Small helpers

    private static func trimWS(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripXYChars(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "(),[]"))
    }

    private static func pyFloat(_ raw: String) throws -> Double {
        let t = trimWS(raw)
        guard !t.isEmpty, let v = Double(t) else { throw ParseError.invalid }
        return v
    }

    /// Python `int(round(v))` (banker's rounding, overflow/NaN throws).
    private static func roundedInt(_ v: Double) throws -> Int {
        guard v.isFinite else { throw ParseError.invalid }
        let r = v.rounded(.toNearestOrEven)
        guard r >= -9.0e18, r <= 9.0e18 else { throw ParseError.invalid }
        return Int(r)
    }

    private static func replaceAll(_ regex: NSRegularExpression, in s: String, template: String) -> String {
        let range = NSRange(location: 0, length: (s as NSString).length)
        return regex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: template)
    }

    private static func isFullMatch(_ regex: NSRegularExpression, _ s: String) -> Bool {
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let m = regex.firstMatch(in: s, options: [], range: full) else { return false }
        return m.range.location == 0 && m.range.length == ns.length
    }

    private static func splitByRegex(_ regex: NSRegularExpression, _ s: String) -> [String] {
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        let matches = regex.matches(in: s, options: [], range: full)
        if matches.isEmpty { return [s] }
        var out: [String] = []
        var last = 0
        for m in matches {
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }

    private static func partition(_ s: String, _ sep: Character) -> (String, String, String) {
        guard let idx = s.firstIndex(of: sep) else { return (s, "", "") }
        return (String(s[s.startIndex..<idx]), String(sep), String(s[s.index(after: idx)...]))
    }

    /// Python `s.split(None, 1)`: split on the first whitespace run, dropping leading/trailing whitespace.
    private static func splitWhitespaceMax1(_ s: String) -> [String] {
        let chars = Array(s)
        var i = 0
        while i < chars.count && chars[i].isWhitespace { i += 1 }
        if i >= chars.count { return [] }
        let start = i
        while i < chars.count && !chars[i].isWhitespace { i += 1 }
        let first = String(chars[start..<i])
        while i < chars.count && chars[i].isWhitespace { i += 1 }
        if i >= chars.count { return [first] }
        var end = chars.count
        while end > start && chars[end - 1].isWhitespace { end -= 1 }
        let rest = String(chars[i..<end])
        return rest.isEmpty ? [first] : [first, rest]
    }

    /// Python `s.rsplit(None, 1)`: returns [] for whitespace-only input.
    private static func rsplitWhitespaceOnce(_ s: String) -> [String] {
        let chars = Array(s)
        var i = chars.count - 1
        while i >= 0 && chars[i].isWhitespace { i -= 1 }
        if i < 0 { return [] }
        let end = i
        while i >= 0 && !chars[i].isWhitespace { i -= 1 }
        let lastStart = i + 1
        let last = String(chars[lastStart...end])
        var headEnd = lastStart
        while headEnd > 0 && chars[headEnd - 1].isWhitespace { headEnd -= 1 }
        if headEnd == 0 { return [last] }
        return [String(chars[0..<headEnd]), last]
    }

    /// Python `re.split(r"[\s,;，]+", body, maxsplit: 2)`.
    private static func splitWhitespaceCommaMax2(_ s: String) -> [String] {
        let chars = Array(s)
        func isSep(_ c: Character) -> Bool { c.isWhitespace || c == "," || c == ";" || c == "，" }
        var parts: [String] = []
        var idx = 0
        while idx < chars.count {
            // skip separator run
            while idx < chars.count && isSep(chars[idx]) { idx += 1 }
            if idx >= chars.count {
                if parts.count < 3 { parts.append("") }
                break
            }
            if parts.count == 2 {
                // remainder (maxsplit reached): take everything to the end
                parts.append(String(chars[idx...]))
                return parts
            }
            let start = idx
            while idx < chars.count && !isSep(chars[idx]) { idx += 1 }
            parts.append(String(chars[start..<idx]))
        }
        return parts
    }

    // MARK: - Public helpers

    /// Normalize a raw line: strip DSML/XML tool-call wrappers, smart quotes, list/blockquote prefixes and backticks.
    public static func cleanLine(_ raw: String) -> String {
        var s = trimWS(raw)
        if s.contains("<｜DSML｜") || s.contains("<|DSML|") {
            s = replaceAll(dsmlInvokeRegex, in: s, template: "$1 ")
            s = replaceAll(dsmlCloseRegex, in: s, template: "")
            s = trimWS(s)
        }
        for (a, b) in [("“", "\""), ("”", "\""), ("„", "\""), ("‘", "'"), ("’", "'")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        s = replaceAll(prefixRegex, in: s, template: "")
        s = trimWS(s)
        while s.hasSuffix("`") {
            s = trimWS(String(s.dropLast()))
        }
        return s
    }

    /// Strip a single pair of matching outer quotes and unescape `\" \' \n \t \\`.
    public static func unquote(_ s: String) -> String {
        let t = trimWS(s)
        guard t.count >= 2, let first = t.first, let last = t.last, first == last,
              first == "\"" || first == "'" else {
            return t
        }
        let inner = String(t.dropFirst().dropLast())
        return inner
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\'", with: "'")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "\t")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    /// Parse an accessibility element id like `#12` (trailing punctuation tolerated).
    static func parseElementTag(_ raw: String) -> Int? {
        var t = trimWS(raw)
        guard t.hasPrefix("#") else { return nil }
        t.removeFirst()
        let digits = t.prefix { $0.isNumber }
        guard !digits.isEmpty, let n = Int(digits), n > 0, n <= 9999 else { return nil }
        return n
    }

    // MARK: - Coordinate parsing

    private static func clamp(_ raw: String) throws -> Int {
        let cleaned = stripXYChars(trimWS(raw))
        let v = try pyFloat(cleaned)
        return max(0, min(10_000, try roundedInt(v)))
    }

    private static func parseXY(_ rawX: String, _ rawY: String) throws -> (Int, Int) {
        let sx = stripXYChars(trimWS(rawX))
        let sy = stripXYChars(trimWS(rawY))
        var fx = try pyFloat(sx)
        var fy = try pyFloat(sy)
        // Handle 0..1 fractional coordinates if a model emits decimals like `0.52 0.38`
        if sx.contains(".") && sy.contains(".") && fx >= 0.0 && fx <= 1.0 && fy >= 0.0 && fy <= 1.0 {
            fx *= 1000.0
            fy *= 1000.0
        }
        return (
            max(0, min(10_000, try roundedInt(fx))),
            max(0, min(10_000, try roundedInt(fy)))
        )
    }

    // MARK: - Overlay options

    /// Strip trailing `# ...` comments outside quoted strings (preserving `#RRGGBB` hex colors).
    private static func stripInlineComment(_ body: String) -> String {
        let chars = Array(body)
        var inQuote: Character? = nil
        for idx in 0..<chars.count {
            let ch = chars[idx]
            if let q = inQuote {
                if ch == q && (idx == 0 || chars[idx - 1] != "\\") {
                    inQuote = nil
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuote = ch
            } else if ch == "#" && (idx == 0 || chars[idx - 1].isWhitespace) {
                return String(chars[0..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return body
    }

    /// Peel trailing key=value overlay options from the right (stops at closing quotes).
    private static func parseOverlayOptions(_ bodyIn: String, allowed: Set<String>) throws -> (String, [String: Any])? {
        var body = bodyIn
        var args: [String: Any] = [:]
        body = stripInlineComment(body)
        while !body.isEmpty && !body.hasSuffix("\"") && !body.hasSuffix("'") {
            let pieces = rsplitWhitespaceOnce(body)
            guard let lastPiece = pieces.last else { break }
            let (rawKey, sep, value) = partition(lastPiece, "=")
            let key = rawKey.lowercased()
            if sep.isEmpty || !allowed.contains(key) { break }
            if pieces.count < 2 || args[key] != nil { return nil }
            body = pieces[0]
            if key == "color" {
                if inkColors.contains(value.lowercased()) {
                    args[key] = value.lowercased()
                } else if !isFullMatch(hexColorRegex, value) {
                    return nil
                } else {
                    args[key] = value
                }
            } else if key == "width" {
                var rawW = value.lowercased()
                if rawW.hasSuffix("px") { rawW = String(rawW.dropLast(2)) }
                let width = try pyFloat(rawW)
                if !width.isFinite || width <= 0 { return nil }
                args[key] = width
            } else if key == "ttl" {
                var rawT = value.lowercased()
                if rawT.hasSuffix("ms") { rawT = String(rawT.dropLast(2)) }
                let ttl = try roundedInt(try pyFloat(rawT))
                if ttl < 0 { return nil }
                args[key] = ttl
            } else if key == "bg" {
                let v = value.lowercased()
                if v != "on" && v != "off" { return nil }
                args[key] = (v == "on")
            }
        }
        return (body, args)
    }

    /// If a model emits `circle`/`ellipse` WITH overlay options (`color=`/`width=`/`ttl=`),
    /// convert it into a smooth closed `pen`/`marker` overlay polyline.
    private static func sampleOverlayShape(verb: String, body: String, line: String) throws -> ActionCommand? {
        guard let parsed = try parseOverlayOptions(body, allowed: ["color", "width", "ttl"]) else {
            return nil
        }
        let coordBody = parsed.0
        var opts = parsed.1
        if opts.isEmpty { return nil }

        var rawTokens: [String] = []
        for tok in coordBody.split(whereSeparator: { $0.isWhitespace }) {
            for p in splitByRegex(sepCommaSemicolonRegex, String(tok)) {
                let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripXYChars(trimmed).isEmpty {
                    rawTokens.append(p)
                }
            }
        }

        var nums: [String] = []
        for tok in rawTokens {
            var t = stripXYChars(tok.trimmingCharacters(in: .whitespacesAndNewlines))
            if t.contains("=") {
                let (k, _, v) = partition(t, "=")
                if ["cx", "cy", "x", "y", "r", "rx", "ry", "angle", "deg", "segments", "segs"].contains(k.lowercased()) {
                    t = stripXYChars(v.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            if !t.isEmpty { nums.append(t) }
        }

        var pts: [[Int]] = []
        if verb == "circle" && nums.count >= 3 {
            let (cx, cy) = try parseXY(nums[0], nums[1])
            let r = max(2, min(2000, try roundedInt(try pyFloat(stripXYChars(nums[2])))))
            let segs: Int
            if nums.count >= 4 {
                segs = max(12, min(48, try roundedInt(try pyFloat(stripXYChars(nums[3])))))
            } else {
                segs = 24
            }
            for i in 0...segs {
                let a = 2.0 * Double.pi * Double(i) / Double(segs)
                let px = try roundedInt(Double(cx) + Double(r) * cos(a))
                let py = try roundedInt(Double(cy) + Double(r) * sin(a))
                pts.append([px, py])
            }
        } else if verb == "ellipse" && nums.count >= 4 {
            let (cx, cy) = try parseXY(nums[0], nums[1])
            let rx = max(2, min(2000, try roundedInt(try pyFloat(stripXYChars(nums[2])))))
            let ry = max(2, min(2000, try roundedInt(try pyFloat(stripXYChars(nums[3])))))
            let angle: Double = nums.count >= 5 ? try pyFloat(stripXYChars(nums[4])) : 0.0
            let segs: Int
            if nums.count >= 6 {
                segs = max(12, min(48, try roundedInt(try pyFloat(stripXYChars(nums[5])))))
            } else {
                segs = 24
            }
            let rad = angle * Double.pi / 180.0
            let ca = cos(rad)
            let sa = sin(rad)
            for i in 0...segs {
                let theta = 2.0 * Double.pi * Double(i) / Double(segs)
                let lx = Double(rx) * cos(theta)
                let ly = Double(ry) * sin(theta)
                let px = try roundedInt(Double(cx) + lx * ca - ly * sa)
                let py = try roundedInt(Double(cy) + lx * sa + ly * ca)
                pts.append([px, py])
            }
        } else {
            return nil
        }

        let width = (opts["width"] as? Double) ?? 0.0
        let targetVerb = width >= 14.0 ? "marker" : "pen"
        opts["points"] = pts
        return ActionCommand(verb: targetVerb, args: opts, raw: line)
    }

    private static func parseOverlay(verb: String, body: String, line: String) throws -> ActionCommand? {
        if verb == "clear" {
            return body.isEmpty ? ActionCommand(verb: verb, args: [:], raw: line) : nil
        }
        guard let allowed = overlayOptions[verb] else { return nil }

        // Peel options from the right. Stop at the closing quote so even literal
        // "ttl=500" inside a subtitle survives, along with spaces and contractions.
        guard let parsed = try parseOverlayOptions(body, allowed: allowed) else { return nil }
        var coordBody = parsed.0
        var args = parsed.1

        if verb == "pen" || verb == "marker" {
            // Tolerate SVG path letters (`M 610 420 L 590 445`, `L590`), arrows (`->`), and tuple brackets
            let cleanedBody = replaceAll(arrowRegex, in: coordBody, template: " ")
            let rawTokens = splitByRegex(sepWhitespaceCommaRegex, cleanedBody).filter { !$0.isEmpty }
            var nums: [String] = []
            for tok in rawTokens {
                var t = tok.trimmingCharacters(in: CharacterSet(charactersIn: "()[]"))
                if t.isEmpty { continue }
                if t.count == 1 && "MLQCSZHVmlqcszhv".contains(t) { continue }
                if isFullMatch(pathNumRegex, t) {
                    t = String(t.dropFirst())
                }
                nums.append(t)
            }
            if nums.count < 4 || nums.count % 2 != 0 { return nil }
            var pts: [[Int]] = []
            var i = 0
            while i + 1 < nums.count {
                let (px, py) = try parseXY(nums[i], nums[i + 1])
                pts.append([px, py])
                i += 2
            }
            args["points"] = pts
        } else {
            if verb == "label" {
                let parts = splitWhitespaceCommaMax2(coordBody)
                guard parts.count >= 3 else { return nil }
                let (x, y) = try parseXY(parts[0], parts[1])
                args["x"] = x
                args["y"] = y
                if args["bg"] == nil { args["bg"] = true }
                coordBody = parts[2]
            }
            let text = unquote(coordBody)
            if trimWS(text).isEmpty { return nil }
            args["text"] = text
        }
        return ActionCommand(verb: verb, args: args, raw: line)
    }

    // MARK: - shlex-like splitting (POSIX mode)

    /// Minimal POSIX `shlex.split` equivalent: whitespace separation, single/double quotes,
    /// backslash escapes (and line continuations). Returns nil on unclosed quotes or trailing backslash.
    private static func shlexSplit(_ line: String) -> [String]? {
        let chars = Array(line)
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var idx = 0

        func isSep(_ c: Character) -> Bool {
            c == " " || c == "\t" || c == "\r" || c == "\n"
        }

        while idx < chars.count {
            let c = chars[idx]
            if isSep(c) {
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
                idx += 1
                continue
            }
            if c == "'" {
                inToken = true
                idx += 1
                var closed = false
                while idx < chars.count {
                    if chars[idx] == "'" {
                        closed = true
                        idx += 1
                        break
                    }
                    current.append(chars[idx])
                    idx += 1
                }
                if !closed { return nil }
                continue
            }
            if c == "\"" {
                inToken = true
                idx += 1
                var closed = false
                while idx < chars.count {
                    let d = chars[idx]
                    if d == "\\" && idx + 1 < chars.count {
                        let n = chars[idx + 1]
                        if n == "\"" || n == "\\" || n == "$" || n == "`" || n == "\n" {
                            if n != "\n" { current.append(n) }
                            idx += 2
                            continue
                        }
                        current.append(d)
                        idx += 1
                        continue
                    }
                    if d == "\"" {
                        closed = true
                        idx += 1
                        break
                    }
                    current.append(d)
                    idx += 1
                }
                if !closed { return nil }
                continue
            }
            if c == "\\" {
                inToken = true
                if idx + 1 < chars.count {
                    let n = chars[idx + 1]
                    if n != "\n" { current.append(n) }
                    idx += 2
                } else {
                    return nil // trailing backslash -> shlex "No escaped character"
                }
                continue
            }
            inToken = true
            current.append(c)
            idx += 1
        }
        if inToken { tokens.append(current) }
        return tokens
    }

    // MARK: - Single-line action parsing

    /// Normalize comma / parenthesis separated coordinate tokens into plain numbers.
    private static func expandCoordinateTokens(_ tokens: [String]) -> [String] {
        var out: [String] = []
        let trimSet = CharacterSet(charactersIn: "()[]{}")
        for tok in tokens {
            let cleaned = tok.trimmingCharacters(in: trimSet)
            if cleaned.contains(",") || cleaned.contains("，") || cleaned.contains(";") {
                let pieces = cleaned.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == ";" })
                for piece in pieces {
                    let t = trimWS(String(piece)).trimmingCharacters(in: trimSet)
                    if !t.isEmpty { out.append(t) }
                }
                if pieces.count > 0 { continue }
            }
            let t = cleaned.isEmpty ? tok : cleaned
            if !t.isEmpty { out.append(t) }
        }
        return out
    }

    /// Parse one string argument: handles a properly quoted literal even when another command
    /// follows on the same line (`say "ok" done "finished"`), returning the unquoted value and
    /// the trimmed remainder. Unquoted input keeps the legacy whole-body behavior.
    private static func splitQuotedArgument(_ body: String) -> (value: String, remainder: String) {
        let t = trimWS(body)
        guard let quote = t.first, quote == "\"" || quote == "'" else { return (unquote(t), "") }
        var out = ""
        var i = t.index(after: t.startIndex)
        var escaped = false
        while i < t.endIndex {
            let ch = t[i]
            if escaped {
                switch ch {
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == quote {
                let rem = trimWS(String(t[t.index(after: i)...]))
                return (out, rem)
            } else {
                out.append(ch)
            }
            i = t.index(after: i)
        }
        return (unquote(t), "")
    }

    public static func quoteArgumentForLog(_ s: String) -> String { quoteArgument(s) }

    private static func quoteArgument(_ s: String) -> String {
        var out = "\""
        for ch in s {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        out += "\""
        return out
    }

    private static let inlineContinuationVerbs: Set<String> = [
        "say", "reply", "answer", "popup", "speak", "done", "type", "open_app", "open_url",
        "escalate", "plan", "click", "double_click", "right_click", "move", "drag", "scroll",
        "press", "hotkey", "wait", "noop", "focus",
    ]

    private static func isCommandStart(_ text: String) -> Bool {
        guard let first = splitWhitespaceMax1(text).first else { return false }
        let v = first.lowercased()
        if inlineContinuationVerbs.contains(v) { return true }
        if v.hasPrefix("press") || v.hasPrefix("click") { return true }
        return false
    }

    /// Split two commands accidentally emitted on one line, e.g. `say "hi" done "ok"`.
    /// Streaming calls each returned line through `parseActionLine`, so separate lines run separately.
    public static func splitInlineCommands(_ rawLine: String) -> [String] {
        let line = cleanLine(rawLine)
        guard !line.isEmpty else { return [] }
        // Semicolon-separated commands on one line (outside quoted arguments).
        if line.contains(";") {
            var segments: [String] = []
            var buf = ""
            var inQuote = false
            var escaped = false
            for ch in line {
                if escaped { buf.append(ch); escaped = false; continue }
                if ch == "\\" { buf.append(ch); escaped = true; continue }
                if ch == "\"" { inQuote.toggle(); buf.append(ch); continue }
                if ch == ";" && !inQuote {
                    let seg = cleanLine(buf)
                    if !seg.isEmpty { segments.append(seg) }
                    buf = ""
                    continue
                }
                buf.append(ch)
            }
            let tail = cleanLine(buf)
            if !tail.isEmpty { segments.append(tail) }
            if segments.count > 1 {
                return segments.flatMap { splitInlineCommands($0) }
            }
        }
        var out: [String] = []
        var current = line
        var guardCount = 0
        while !current.isEmpty, guardCount < 4 {
            guardCount += 1
            let parts = splitWhitespaceMax1(current)
            guard parts.count == 2 else { out.append(current); break }
            let verb = parts[0].lowercased()
            guard stringVerbs.contains(verb) else { out.append(current); break }
            if verb == "type", parts[1].hasPrefix("#") {
                let sub = splitWhitespaceMax1(parts[1])
                guard sub.count == 2 else { out.append(current); break }
                let (val, rem) = splitQuotedArgument(sub[1])
                if rem.isEmpty || !isCommandStart(rem) { out.append(current); break }
                out.append("type \(sub[0]) \(quoteArgument(val))")
                current = rem
                continue
            }
            let (val, rem) = splitQuotedArgument(parts[1])
            if rem.isEmpty || !isCommandStart(rem) { out.append(current); break }
            out.append("\(parts[0]) \(quoteArgument(val))")
            current = rem
        }
        return out
    }

    public static func parseActionLine(_ rawLine: String) -> ActionCommand? {
        let line = cleanLine(rawLine)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("```") { return nil }

        if line.hasPrefix("{") && line.hasSuffix("}") {
            if let obj = AgentJSON.object(from: line), let verbRaw = obj["verb"] as? String {
                var args = obj
                args.removeValue(forKey: "verb")
                let verb = trimWS(verbRaw).lowercased()
                return ActionCommand(verb: verb, args: args, raw: line)
            }
        }

        // Handle string-argument verbs BEFORE shlex so contractions / unclosed quotes never drop replies.
        let parts = splitWhitespaceMax1(line)
        if let firstPart = parts.first {
            let firstVerb = firstPart.lowercased()
            let firstBody = parts.count == 2 ? trimWS(parts[1]) : ""
            // Accessibility element commands: `press #N`, `click #N`, `focus #N`, `type #N "text"`.
            if firstBody.hasPrefix("#") {
                if firstVerb == "type" || (stringVerbs.contains(firstVerb) && firstVerb == "type") {
                    let sub = splitWhitespaceMax1(firstBody)
                    if let tag = sub.first, let n = parseElementTag(tag) {
                        let rawText = sub.count > 1 ? splitQuotedArgument(sub[1]).value : ""
                        return ActionCommand(verb: "type_el", args: ["n": n, "text": rawText], raw: line)
                    }
                } else if firstVerb == "press" || firstVerb == "click" || firstVerb == "focus" {
                    if let n = parseElementTag(firstBody) {
                        return ActionCommand(verb: firstVerb == "focus" ? "focus_el" : "press_el", args: ["n": n], raw: line)
                    }
                }
            }
            let overlayVerb = overlayAliases[firstVerb] ?? firstVerb
            if overlayOptions[overlayVerb] != nil {
                let body = parts.count == 2 ? parts[1] : ""
                do {
                    return try parseOverlay(verb: overlayVerb, body: body, line: line)
                } catch {
                    return nil
                }
            }
            if (firstVerb == "circle" || firstVerb == "ellipse") && parts.count == 2 && parts[1].contains("=") {
                do {
                    if let sampled = try sampleOverlayShape(verb: firstVerb, body: parts[1], line: line) {
                        return sampled
                    }
                } catch {
                    return nil
                }
            }
            if stringVerbs.contains(firstVerb) && parts.count == 2 {
                let text = splitQuotedArgument(parts[1]).value
                if !text.isEmpty {
                    let normVerb: String
                    if ["say", "reply", "answer", "popup", "speak"].contains(firstVerb) {
                        normVerb = "say"
                    } else if ["escalate", "plan"].contains(firstVerb) {
                        normVerb = "escalate"
                    } else {
                        normVerb = firstVerb
                    }
                    return ActionCommand(verb: normVerb, args: ["text": text], raw: line)
                }
                return nil
            }
        }

        guard let tokens = shlexSplit(line), !tokens.isEmpty else { return nil }
        let verb = tokens[0].lowercased()
        let rest = Array(tokens.dropFirst())
        // Tolerate `click 342,380`, `click (342, 380)` and `click 342, 380` in addition to space-separated coordinates.
        let cr = expandCoordinateTokens(rest)

        do {
            if (verb == "move" || verb == "click" || verb == "double_click" || verb == "right_click") && cr.count >= 2 {
                let (x, y) = try parseXY(cr[0], cr[1])
                var args: [String: Any] = ["x": x, "y": y]
                let remaining = Array(cr.dropFirst(2))
                if verb == "click", let btn = remaining.first(where: { ["left", "right", "middle"].contains($0.lowercased()) }) {
                    args["button"] = btn.lowercased()
                }
                return ActionCommand(verb: verb, args: args, raw: line)
            }
            if verb == "drag" && cr.count >= 4 {
                let (x1, y1) = try parseXY(cr[0], cr[1])
                let (x2, y2) = try parseXY(cr[2], cr[3])
                return ActionCommand(
                    verb: "drag",
                    args: ["x1": x1, "y1": y1, "x2": x2, "y2": y2],
                    raw: line
                )
            }
            if (verb == "stroke" || verb == "polyline" || verb == "path" || verb == "draw_path") && rest.count >= 2 {
                // Support `stroke x1 y1 x2 y2 ...` AND `stroke (x1,y1) (x2,y2) ...`
                var nums: [String] = []
                for tok in rest {
                    for piece in splitByRegex(sepCommaSemicolonRegex, tok) {
                        let p = stripXYChars(piece.trimmingCharacters(in: .whitespacesAndNewlines))
                        if !p.isEmpty { nums.append(p) }
                    }
                }
                if nums.count >= 4 {
                    var pts: [[Int]] = []
                    var i = 0
                    while i + 1 < nums.count {
                        let (px, py) = try parseXY(nums[i], nums[i + 1])
                        pts.append([px, py])
                        i += 2
                    }
                    if pts.count >= 2 {
                        return ActionCommand(verb: "stroke", args: ["points": pts], raw: line)
                    }
                }
            }
            if verb == "circle" && rest.count >= 1 {
                var nums: [String] = []
                for tok in rest {
                    for p in splitByRegex(sepCommaSemicolonRegex, tok) {
                        if !stripXYChars(p.trimmingCharacters(in: .whitespacesAndNewlines)).isEmpty { nums.append(p) }
                    }
                }
                if nums.count >= 3 {
                    let (cx, cy) = try parseXY(nums[0], nums[1])
                    let r = max(2, min(2000, try roundedInt(try pyFloat(stripXYChars(nums[2])))))
                    let segs: Int
                    if nums.count >= 4 {
                        segs = max(12, min(72, try roundedInt(try pyFloat(stripXYChars(nums[3])))))
                    } else {
                        segs = 36
                    }
                    return ActionCommand(
                        verb: "circle",
                        args: ["cx": cx, "cy": cy, "r": r, "segments": segs],
                        raw: line
                    )
                }
            }
            if verb == "ellipse" && rest.count >= 1 {
                var nums: [String] = []
                for tok in rest {
                    for p in splitByRegex(sepCommaSemicolonRegex, tok) {
                        if !stripXYChars(p.trimmingCharacters(in: .whitespacesAndNewlines)).isEmpty { nums.append(p) }
                    }
                }
                if nums.count >= 4 {
                    let (cx, cy) = try parseXY(nums[0], nums[1])
                    let rx = max(2, min(2000, try roundedInt(try pyFloat(stripXYChars(nums[2])))))
                    let ry = max(2, min(2000, try roundedInt(try pyFloat(stripXYChars(nums[3])))))
                    let angle: Double = nums.count >= 5 ? try pyFloat(stripXYChars(nums[4])) : 0.0
                    let segs: Int
                    if nums.count >= 6 {
                        segs = max(12, min(72, try roundedInt(try pyFloat(stripXYChars(nums[5])))))
                    } else {
                        segs = 36
                    }
                    return ActionCommand(
                        verb: "ellipse",
                        args: ["cx": cx, "cy": cy, "rx": rx, "ry": ry, "angle": angle, "segments": segs],
                        raw: line
                    )
                }
            }
            if (verb == "mouse_down" || verb == "mouse_up") && cr.count >= 2 {
                let (x, y) = try parseXY(cr[0], cr[1])
                return ActionCommand(verb: verb, args: ["x": x, "y": y], raw: line)
            }
            if verb == "scroll" && cr.count >= 4 {
                let (x, y) = try parseXY(cr[0], cr[1])
                let dx = try roundedInt(try pyFloat(stripXYChars(cr[2])))
                let dy = try roundedInt(try pyFloat(stripXYChars(cr[3])))
                return ActionCommand(
                    verb: "scroll",
                    args: ["x": x, "y": y, "dx": dx, "dy": dy],
                    raw: line
                )
            }
            if (verb == "press" || verb == "hotkey") && rest.count >= 1 {
                let keys = rest[0].split(separator: "+", omittingEmptySubsequences: false)
                    .map { trimWS(String($0)).lowercased() }
                    .filter { !$0.isEmpty }
                return ActionCommand(verb: verb, args: ["keys": keys], raw: line)
            }
            if verb == "wait" && rest.count >= 1 {
                let ms = max(0, min(10_000, try roundedInt(try pyFloat(rest[0]))))
                return ActionCommand(verb: "wait", args: ["ms": ms], raw: line)
            }
            if verb == "noop" {
                return ActionCommand(verb: "noop", args: [:], raw: line)
            }
            if verb == "escalate" || verb == "plan" {
                let text = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                return ActionCommand(verb: "escalate", args: ["text": text.isEmpty ? "hand off to slow planner" : text], raw: line)
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - Zero-LLM instant intent matching

    private static let instantClearRegex = try! NSRegularExpression(
        pattern: "(?:请?(?:帮我)?(?:(?:清除|清空|清屏|擦掉)(?:一下)?(?:画笔|涂鸦|字幕)|擦掉画)(?:一下)?|(?:please\\s+)?clear\\s+(?:the\\s+)?(?:ink|drawing|overlay|captions))[\\s。.!！]*",
        options: [.caseInsensitive]
    )

    private static let destructivePartialRegex = try! NSRegularExpression(
        pattern: "(?:删|清空|卸载|发送|发出|提交|付款|支付|关闭|退出|重启|关机|\\b(?:delete|remove|rm|send|submit|pay|purchase|close|quit|exit|kill|shutdown)\\b)",
        options: [.caseInsensitive]
    )

    private static let openVerbRegex = try! NSRegularExpression(
        pattern: "(?:打开|启动|切到|切换|进入|回到|进一下|开一下|\\b(?:open|launch|start|go to|visit|switch to)\\b)",
        options: [.caseInsensitive]
    )

    private static let instantSites: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: "(?:bilibili|b站|哔哩哔哩|beli\\s*beli)", options: [.caseInsensitive]), "https://www.bilibili.com"),
        (try! NSRegularExpression(pattern: "\\bgithub\\b", options: [.caseInsensitive]), "https://github.com"),
        (try! NSRegularExpression(pattern: "\\barxiv\\b", options: [.caseInsensitive]), "https://arxiv.org"),
        (try! NSRegularExpression(pattern: "(?:\\byoutube\\b|油管)", options: [.caseInsensitive]), "https://www.youtube.com"),
        (try! NSRegularExpression(pattern: "(?:\\bgoogle\\b|谷歌搜索)", options: [.caseInsensitive]), "https://www.google.com"),
        (try! NSRegularExpression(pattern: "(?:百度|\\bbaidu\\b)", options: [.caseInsensitive]), "https://www.baidu.com"),
    ]

    private static let instantApps: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: "(?:vs\\s*code|visual\\s*studio\\s*code)", options: [.caseInsensitive]), "Visual Studio Code"),
        (try! NSRegularExpression(pattern: "(?:谷歌浏览器|浏览器|\\bchrome\\b)", options: [.caseInsensitive]), "Google Chrome"),
        (try! NSRegularExpression(pattern: "\\bsafari\\b", options: [.caseInsensitive]), "Safari"),
        (try! NSRegularExpression(pattern: "(?:终端|\\bterminal\\b)", options: [.caseInsensitive]), "Terminal"),
        (try! NSRegularExpression(pattern: "(?:备忘录|\\bnotes\\b)", options: [.caseInsensitive]), "Notes"),
        (try! NSRegularExpression(pattern: "(?:计算器|\\bcalculator\\b)", options: [.caseInsensitive]), "Calculator"),
        (try! NSRegularExpression(pattern: "(?:微信|\\bwechat\\b)", options: [.caseInsensitive]), "WeChat"),
        (try! NSRegularExpression(pattern: "(?:飞书|\\blark\\b|\\bfeishu\\b)", options: [.caseInsensitive]), "Lark"),
        (try! NSRegularExpression(pattern: "(?:无边记|画板|白板|\\bfreeform\\b)", options: [.caseInsensitive]), "Freeform"),
        (try! NSRegularExpression(pattern: "(?:访达|\\bfinder\\b)", options: [.caseInsensitive]), "Finder"),
        (try! NSRegularExpression(pattern: "(?:系统设置|\\bsettings\\b)", options: [.caseInsensitive]), "System Settings"),
        (try! NSRegularExpression(pattern: "(?:邮件|\\bmail\\b)", options: [.caseInsensitive]), "Mail"),
        (try! NSRegularExpression(pattern: "(?:日历|\\bcalendar\\b)", options: [.caseInsensitive]), "Calendar"),
    ]

    /// Match only a standalone request to clear the overlay, never a general erase request.
    public static func matchInstantClear(_ text: String) -> ActionCommand? {
        let t = trimWS(text)
        guard !t.isEmpty else { return nil }
        let ns = t as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let m = instantClearRegex.firstMatch(in: t, options: [], range: full),
              m.range.location == 0, m.range.length == full.length else {
            return nil
        }
        return ActionCommand(verb: "clear", args: [:], raw: "clear")
    }

    /// Zero-LLM overlay clear or speculative reversible app/site open mid-sentence.
    public static func matchInstantPartialPrep(_ partialText: String) -> ActionCommand? {
        let text = trimWS(partialText)
        if let clear = matchInstantClear(text) { return clear }
        if text.isEmpty { return nil }
        let full = NSRange(location: 0, length: (text as NSString).length)
        if destructivePartialRegex.firstMatch(in: text, options: [], range: full) != nil { return nil }
        if openVerbRegex.firstMatch(in: text, options: [], range: full) == nil { return nil }
        for (pat, url) in instantSites {
            if pat.firstMatch(in: text, options: [], range: full) != nil {
                return ActionCommand(verb: "open_url", args: ["text": url], raw: "open_url \"\(url)\"")
            }
        }
        for (pat, app) in instantApps {
            if pat.firstMatch(in: text, options: [], range: full) != nil {
                return ActionCommand(verb: "open_app", args: ["text": app], raw: "open_app \"\(app)\"")
            }
        }
        return nil
    }
}

// MARK: - Streaming line buffer

/// Feeds streamed model chunks and emits parsed `ActionCommand`s line-by-line as newlines arrive.
public final class LineActionParser {
    private var buffer = ""
    /// Characters of non-command prose/explanation seen so far (used to abort runaway rambling early).
    public private(set) var droppedChars = 0

    public init() {}

    public func feed(_ chunk: String) -> [ActionCommand] {
        buffer += chunk
        var out: [ActionCommand] = []
        while let nl = buffer.firstIndex(of: "\n") {
            let line = String(buffer[buffer.startIndex..<nl])
            buffer = String(buffer[buffer.index(after: nl)...])
            for piece in ActionParser.splitInlineCommands(line) {
                if let cmd = ActionParser.parseActionLine(piece) {
                    out.append(cmd)
                } else {
                    let t = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty, !t.hasPrefix("#"), !t.hasPrefix("```"), t != "{" {
                        droppedChars += t.count
                    }
                }
            }
        }
        return out
    }

    public func flush() -> [ActionCommand] {
        if buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            buffer = ""
            return []
        }
        let pending = buffer
        buffer = ""
        var out: [ActionCommand] = []
        for piece in ActionParser.splitInlineCommands(pending) {
            if let cmd = ActionParser.parseActionLine(piece) {
                out.append(cmd)
            } else {
                let t = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, !t.hasPrefix("#"), !t.hasPrefix("```"), t != "{" {
                    droppedChars += t.count
                }
            }
        }
        return out
    }
}
