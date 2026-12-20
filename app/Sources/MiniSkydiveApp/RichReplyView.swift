import SwiftUI

/// Structured presentation of an assistant reply (paragraphs, headings, numbered steps, bullets).
/// Keeps long Chinese answers easy to scan instead of dumping one dense wall of text.
struct ReplyBlock: Identifiable {
    enum Kind {
        case heading(String)
        case paragraph(String)
        case bullet(String)
        case numbered(Int, String)
    }

    let id = UUID()
    let kind: Kind
}

enum ReplyFormatter {
    /// Inline numbered runs like `……：1. 第一点；2. 第二点；3. 第三点`.
    private static let inlineNumberedRegex = try! NSRegularExpression(
        pattern: "(?:^|[：:；;。])\\s*(\\d{1,2})[.、)）](?!\\d)\\s*"
    )
    /// A line that starts with a numbered item: `1. xxx` / `2、xxx` / `3) xxx`.
    private static let leadingNumberedRegex = try! NSRegularExpression(
        pattern: "^\\s*(\\d{1,2})[.、)）](?!\\d)\\s*(.+)$"
    )
    private static let headingMarkdownRegex = try! NSRegularExpression(pattern: "^#{1,6}\\s+(.+)$")
    private static let boldWholeRegex = try! NSRegularExpression(pattern: "^\\*\\*(.+)\\*\\*$")
    private static let bulletPrefixes = ["- ", "* ", "• ", "· ", "● ", "▪ ", "◦ ", "– ", "— "]

    static func parse(_ raw: String) -> [ReplyBlock] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        var blocks: [ReplyBlock] = []
        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            // Divider lines like --- / ___ add no reading value.
            if line.count >= 3, line.allSatisfy({ "-—─_=·".contains($0) }) { continue }

            if appendInlineNumbered(line, to: &blocks) { continue }

            if let h = firstGroup(headingMarkdownRegex, line) {
                blocks.append(ReplyBlock(kind: .heading(h)))
                continue
            }
            if let h = firstGroup(boldWholeRegex, line) {
                blocks.append(ReplyBlock(kind: .heading(h)))
                continue
            }
            if let (n, body) = leadingNumbered(line) {
                blocks.append(ReplyBlock(kind: .numbered(n, body)))
                continue
            }
            if let prefix = bulletPrefixes.first(where: { line.hasPrefix($0) }) {
                let body = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty { blocks.append(ReplyBlock(kind: .bullet(body))) }
                continue
            }
            // Short colon-ended lead-in acts as a section heading.
            if line.count <= 44, line.hasSuffix("：") || line.hasSuffix(":") {
                blocks.append(ReplyBlock(kind: .heading(line)))
                continue
            }
            blocks.append(ReplyBlock(kind: .paragraph(line)))
        }
        return blocks
    }

    // MARK: Parsing helpers

    private static func appendInlineNumbered(_ line: String, to blocks: inout [ReplyBlock]) -> Bool {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        let matches = inlineNumberedRegex.matches(in: line, options: [], range: full)
        guard matches.count >= 2 else { return false }

        let firstStart = matches[0].range.location
        let lead = ns.substring(to: firstStart).trimmingCharacters(in: .whitespacesAndNewlines)
        if !lead.isEmpty {
            let kind: ReplyBlock.Kind = lead.count <= 44 ? .heading(lead) : .paragraph(lead)
            blocks.append(ReplyBlock(kind: kind))
        }

        var added = 0
        for (idx, m) in matches.enumerated() {
            guard m.numberOfRanges >= 2 else { continue }
            let numStr = ns.substring(with: m.range(at: 1))
            guard let n = Int(numStr) else { continue }
            let bodyStart = m.range.location + m.range.length
            let bodyEnd = idx + 1 < matches.count ? matches[idx + 1].range.location : ns.length
            guard bodyEnd > bodyStart else { continue }
            let rawBody = ns.substring(with: NSRange(location: bodyStart, length: bodyEnd - bodyStart))
            let body = rawBody.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n；;。.，,"))
            if !body.isEmpty {
                blocks.append(ReplyBlock(kind: .numbered(n, body)))
                added += 1
            }
        }
        return added >= 2
    }

    private static func leadingNumbered(_ line: String) -> (Int, String)? {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let m = leadingNumberedRegex.firstMatch(in: line, options: [], range: full), m.numberOfRanges >= 3 else {
            return nil
        }
        guard let n = Int(ns.substring(with: m.range(at: 1))) else { return nil }
        let body = ns.substring(with: m.range(at: 2))
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n；;。."))
        guard !body.isEmpty else { return nil }
        return (n, body)
    }

    private static func firstGroup(_ regex: NSRegularExpression, _ line: String) -> String? {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let m = regex.firstMatch(in: line, options: [], range: full), m.numberOfRanges >= 2 else { return nil }
        let s = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
}

/// Renders a reply with Material-style typography and structured blocks.
struct ReplyContentView: View {
    let text: String

    var body: some View {
        let blocks = ReplyFormatter.parse(text)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks) { block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: ReplyBlock) -> some View {
        switch block.kind {
        case .heading(let s):
            Text(styled(s))
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(MSDesign.onSurface)
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .paragraph(let s):
            Text(styled(s))
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(MSDesign.onSurface)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .numbered(let n, let s):
            HStack(alignment: .top, spacing: 8) {
                Text("\(n)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(MSDesign.onPrimaryContainer)
                    .frame(width: 19, height: 19)
                    .background(Circle().fill(MSDesign.primaryContainer))
                    .padding(.top, 0.5)
                Text(styled(s))
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(MSDesign.onSurface)
                    .lineSpacing(4.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .bullet(let s):
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(MSDesign.primary)
                    .frame(width: 5, height: 5)
                    .padding(.top, 7)
                    .padding(.leading, 5)
                Text(styled(s))
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(MSDesign.onSurface)
                    .lineSpacing(4.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func styled(_ s: String) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        options.failurePolicy = .returnPartiallyParsedIfPossible
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
    }
}
