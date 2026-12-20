import AppKit
import CoreGraphics
import Foundation

/// Zero-LLM instant command layer for deterministic desktop requests (text or final voice).
/// Handles pure navigation/utility commands such as 打开应用、打开网站、滚动、翻页、按键、
/// 点击当前位置与输入文本. Anything with extra intent (搜索并总结、玩扫雷、写备忘录…) falls
/// through to the planner model.
public struct InstantCommandMatch: Sendable {
    public let label: String
    public let commands: [ActionCommand]
    public let completionText: String

    public init(label: String, commands: [ActionCommand], completionText: String) {
        self.label = label
        self.commands = commands
        self.completionText = completionText
    }
}

public enum InstantCommandParser {
    private static let lock = NSLock()
    private static var lastScroll: (x: Int, y: Int, dx: Int, dy: Int, at: Date)?

    private static let siteAliases: [(patterns: [String], url: String, label: String)] = [
        (["百度", "baidu", "百度一下"], "https://www.baidu.com", "百度"),
        (["谷歌", "google"], "https://www.google.com", "谷歌"),
        (["必应", "bing"], "https://www.bing.com", "必应"),
        (["小红书", "xiaohongshu", "rednote"], "https://www.xiaohongshu.com", "小红书"),
        (["知乎", "zhihu"], "https://www.zhihu.com", "知乎"),
        (["b站", "bilibili", "哔哩哔哩"], "https://www.bilibili.com", "哔哩哔哩"),
        (["微博", "weibo"], "https://weibo.com", "微博"),
        (["淘宝", "taobao"], "https://www.taobao.com", "淘宝"),
        (["京东", "jd"], "https://www.jd.com", "京东"),
        (["抖音", "douyin"], "https://www.douyin.com", "抖音"),
        (["github"], "https://github.com", "GitHub"),
        (["youtube", "油管"], "https://www.youtube.com", "YouTube"),
        (["豆瓣", "douban"], "https://www.douban.com", "豆瓣"),
        (["news", "新闻"], "https://news.baidu.com", "新闻"),
    ]

    private static let appDisplayAliases: [String: String] = [
        "计算器": "计算器", "calculator": "计算器", "calc": "计算器",
        "微信": "微信", "wechat": "微信", "weixin": "微信",
        "飞书": "飞书", "lark": "飞书", "feishu": "飞书",
        "备忘录": "备忘录", "notes": "备忘录",
        "日历": "日历", "calendar": "日历",
        "邮件": "邮件", "mail": "邮件",
        "音乐": "音乐", "music": "音乐",
        "地图": "地图", "maps": "地图",
        "照片": "照片", "photos": "照片",
        "终端": "终端", "terminal": "终端",
        "访达": "访达", "finder": "访达",
        "系统设置": "系统设置", "settings": "系统设置", "system settings": "系统设置",
        "浏览器": "Google Chrome", "谷歌浏览器": "Google Chrome", "chrome": "Google Chrome", "google chrome": "Google Chrome",
        "safari": "Safari", "safari浏览器": "Safari",
        "vscode": "Visual Studio Code", "vs code": "Visual Studio Code",
        "无边记": "Freeform", "freeform": "Freeform", "画板": "Freeform", "白板": "Freeform",
        "预览": "预览", "preview": "预览",
        "qq": "QQ", "钉钉": "钉钉", "dingtalk": "钉钉",
        "wps": "wpsoffice", "wps office": "wpsoffice",
        "word": "Microsoft Word", "excel": "Microsoft Excel", "powerpoint": "Microsoft PowerPoint",
        "豆包": "豆包", "doubao": "豆包",
        "信息": "信息", "messages": "信息",
        "提醒事项": "提醒事项", "reminders": "提醒事项",
        "播客": "播客", "podcasts": "播客",
    ]

    // MARK: Public entry

    public static func match(
        _ rawText: String,
        coordSpace: String,
        frameWidth: Int,
        frameHeight: Int
    ) -> InstantCommandMatch? {
        let trimmed = stripPunctuation(rawText)
        guard !trimmed.isEmpty else { return nil }
        let text = stripPolite(trimmed)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let isPixel = coordSpace == "pixel"
        let viewW = max(1, frameWidth)
        let viewH = max(1, frameHeight)

        // --- repeat scroll ---
        if ["再来一次", "再来一遍", "重复一次", "again", "one more time"].contains(lower) {
            lock.lock(); let last = lastScroll; lock.unlock()
            guard let last, Date().timeIntervalSince(last.at) <= 15 else { return nil }
            let cmd = ActionCommand(verb: "scroll", args: ["x": last.x, "y": last.y, "dx": last.dx, "dy": last.dy], raw: "scroll \(last.x) \(last.y) \(last.dx) \(last.dy)")
            return InstantCommandMatch(label: "再滚一次", commands: [cmd], completionText: "已再次滚动页面。")
        }
        if ["多一点", "再多一点", "多滚一点", "再滚一点", "少一点", "再少一点"].contains(lower) {
            lock.lock(); let last = lastScroll; lock.unlock()
            guard let last, Date().timeIntervalSince(last.at) <= 15 else { return nil }
            let mult = lower.contains("多") ? 1.5 : 0.5
            var dy = Int((Double(last.dy) * mult).rounded())
            if dy == 0 { dy = last.dy }
            let cmd = ActionCommand(verb: "scroll", args: ["x": last.x, "y": last.y, "dx": 0, "dy": dy], raw: "scroll \(last.x) \(last.y) 0 \(dy)")
            recordScroll(x: last.x, y: last.y, dx: 0, dy: dy)
            return InstantCommandMatch(label: lower.contains("多") ? "再多滚一点" : "少滚一点", commands: [cmd], completionText: "已滚动页面。")
        }

        // --- scroll ---
        let pagePx = max(240, Int(Double(CGDisplayBounds(CGMainDisplayID()).height) * 0.72))
        if let (dy, label) = matchScrollAmount(text, page: pagePx) {
            let (px, py) = pointerPosition(frameW: viewW, frameH: viewH, coordSpace: coordSpace)
            let cmd = ActionCommand(verb: "scroll", args: ["x": px, "y": py, "dx": 0, "dy": dy], raw: "scroll \(px) \(py) 0 \(dy)")
            recordScroll(x: px, y: py, dx: 0, dy: dy)
            return InstantCommandMatch(label: label, commands: [cmd], completionText: "已\(label)。")
        }

        // --- tabs / zoom ---
        if ["下一个标签页", "下一个标签", "下一个tab", "下个标签页"].contains(lower) {
            return pressMatch(["cmd", "tab"], label: "切换到下一个标签页")
        }
        if ["上一个标签页", "上一个标签", "上一个tab", "上个标签页"].contains(lower) {
            return pressMatch(["cmd", "shift", "tab"], label: "切换到上一个标签页")
        }
        if ["放大", "放大一点", "放大页面", "放大网页", "zoom in"].contains(lower) {
            return pressMatch(["cmd", "="], label: "放大页面")
        }
        if ["缩小", "缩小一点", "缩小页面", "缩小网页", "zoom out"].contains(lower) {
            return pressMatch(["cmd", "-"], label: "缩小页面")
        }
        if ["恢复原始大小", "恢复缩放", "原始大小", "重置缩放"].contains(lower) {
            return pressMatch(["cmd", "0"], label: "恢复页面大小")
        }

        // --- explicit press ---
        for prefix in ["按下", "按一下", "按", "press "] {
            if lower.hasPrefix(prefix) {
                let rest = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let keys = parseKeys(rest) {
                    return pressMatch(keys, label: "按键 \(keys.joined(separator: "+"))")
                }
            }
        }

        // --- click / double / right click ---
        if ["点击", "点一下", "点这里", "点一下这里", "单击", "点它", "点一下它", "click"].contains(lower) {
            let (px, py) = pointerPosition(frameW: viewW, frameH: viewH, coordSpace: coordSpace)
            let cmd = ActionCommand(verb: "click", args: ["x": px, "y": py], raw: "click \(px) \(py)")
            return InstantCommandMatch(label: "点击当前位置", commands: [cmd], completionText: "已点击当前位置。")
        }
        if ["双击", "双击这里", "双击它", "double click"].contains(lower) {
            let (px, py) = pointerPosition(frameW: viewW, frameH: viewH, coordSpace: coordSpace)
            let cmd = ActionCommand(verb: "double_click", args: ["x": px, "y": py], raw: "double_click \(px) \(py)")
            return InstantCommandMatch(label: "双击当前位置", commands: [cmd], completionText: "已双击当前位置。")
        }
        if ["右键", "右键点击", "右键单击", "right click"].contains(lower) {
            let (px, py) = pointerPosition(frameW: viewW, frameH: viewH, coordSpace: coordSpace)
            let cmd = ActionCommand(verb: "right_click", args: ["x": px, "y": py], raw: "right_click \(px) \(py)")
            return InstantCommandMatch(label: "右键点击当前位置", commands: [cmd], completionText: "已右键点击当前位置。")
        }

        // --- type text ---
        for prefix in ["输入文字", "输入文本", "输入", "键入", "打字"] {
            if text.hasPrefix(prefix) {
                var rest = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "：:"))
                rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'"))
                guard !rest.isEmpty, !containsFollowUpIntent(rest) else { return nil }
                let escaped = rest.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
                let cmd = ActionCommand(verb: "type", args: ["text": rest], raw: "type \"\(escaped)\"")
                return InstantCommandMatch(label: "输入文字", commands: [cmd], completionText: "已输入文字。")
            }
        }

        // --- open app / folder / URL ---
        for prefix in ["打开", "启动", "开启", "open "] {
            if lower.hasPrefix(prefix) {
                let rest = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rest.isEmpty, !containsFollowUpIntent(rest), rest.count <= 40 else { return nil }
                let key = rest.lowercased()
                // URL / domain
                if rest.hasPrefix("http://") || rest.hasPrefix("https://") || looksLikeDomain(rest) {
                    let url = rest.contains("://") ? rest : "https://\(rest)"
                    return openURLMatch(url, label: "打开网页")
                }
                // Known site alias (exact)
                if let site = siteAliases.first(where: { $0.patterns.contains(key) }) {
                    return openURLMatch(site.url, label: "打开\(site.label)")
                }
                // Known app alias or existing .app in standard folders
                let display: String? = {
                    if let mapped = appDisplayAliases[key] { return mapped }
                    if appExists(rest) { return rest }
                    return nil
                }()
                if let display {
                    let resolved = QuartzActionExecutor.resolveAppName(display)
                    if appExists(resolved) || appExists(display) {
                        let cmd = ActionCommand(verb: "open_app", args: ["text": display], raw: "open_app \"\(display)\"")
                        let shown = display
                        return InstantCommandMatch(
                            label: "打开\(shown)",
                            commands: [cmd],
                            completionText: "已打开「\(shown)」。"
                        )
                    }
                }
                // Existing folder/path
                if rest.hasPrefix("/") || rest.hasPrefix("~/"), FileManager.default.fileExists(atPath: (rest as NSString).expandingTildeInPath) {
                    let cmd = ActionCommand(verb: "open_url", args: ["text": rest], raw: "open_url \"\(rest)\"")
                    return InstantCommandMatch(label: "打开 \(rest)", commands: [cmd], completionText: "已打开该位置。")
                }
            }
        }

        return nil
    }

    // MARK: Helpers

    private static func openURLMatch(_ url: String, label: String) -> InstantCommandMatch {
        let cmd = ActionCommand(verb: "open_url", args: ["text": url], raw: "open_url \"\(url)\"")
        return InstantCommandMatch(label: label, commands: [cmd], completionText: "\(label)。")
    }

    private static func pressMatch(_ keys: [String], label: String) -> InstantCommandMatch {
        let cmd = ActionCommand(verb: "press", args: ["keys": keys], raw: "press \(keys.joined(separator: "+"))")
        return InstantCommandMatch(label: label, commands: [cmd], completionText: "已\(label)。")
    }

    private static func recordScroll(x: Int, y: Int, dx: Int, dy: Int) {
        lock.lock()
        lastScroll = (x, y, dx, dy, Date())
        lock.unlock()
    }

    private static func stripPunctuation(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = ["。", "！", "!", "？", "?", "，", ",", "；", ";"]
        var changed = true
        while changed {
            changed = false
            for suf in suffixes where s.hasSuffix(suf) {
                s.removeLast(suf.count)
                changed = true
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripPolite(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["小落", "轻落", "你好", "嗯", "那个", "请帮我", "帮我", "请你", "请", "麻烦", "能不能", "可以", "给我"]
        var changed = true
        while changed {
            changed = false
            for p in prefixes where s.hasPrefix(p) {
                let r = String(s.dropFirst(p.count)).trimmingCharacters(in: CharacterSet(charactersIn: "，, ：:、"))
                if !r.isEmpty { s = r; changed = true }
            }
        }
        var trim = true
        while trim {
            trim = false
            for suf in ["吧", "呀", "啊", "哦", "呗", "谢谢", "好吗"] where s.hasSuffix(suf) {
                s = String(s.dropLast(suf.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                trim = true
            }
        }
        return s
    }

    private static func containsFollowUpIntent(_ s: String) -> Bool {
        let words = ["并", "然后", "再", "之后", "然后", "总结", "告诉", "整理", "分析", "帮我看", "看看", "玩", "搜索", "搜一下", "查一下", "查找"]
        return words.contains { s.contains($0) }
    }

    private static func looksLikeDomain(_ s: String) -> Bool {
        guard !s.contains(" "), !s.contains("，"), !s.contains(",") else { return false }
        let pattern = #"^(?:www\.)?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(/[^\s]*)?$"#
        return s.range(of: pattern, options: .regularExpression) != nil
    }

    private static func appExists(_ name: String) -> Bool {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", "\(home)/Applications"]
        for dir in dirs {
            let candidates = ["\(dir)/\(name).app", "\(dir)/\(name)"]
            if candidates.contains(where: { fm.fileExists(atPath: $0) }) { return true }
        }
        return false
    }

    private static func pointerPosition(frameW: Int, frameH: Int, coordSpace: String) -> (Int, Int) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let loc = CGEvent(source: nil)?.location ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let nx = max(0.0, min(1.0, Double(loc.x - bounds.minX) / Double(max(1, bounds.width))))
        let ny = max(0.0, min(1.0, Double(loc.y - bounds.minY) / Double(max(1, bounds.height))))
        if coordSpace == "pixel" {
            return (Int((nx * Double(frameW)).rounded()), Int((ny * Double(frameH)).rounded()))
        }
        return (Int((nx * 1000.0).rounded()), Int((ny * 1000.0).rounded()))
    }

    private static func matchScrollAmount(_ text: String, page: Int) -> (dy: Int, label: String)? {
        let lower = text.lowercased()
        if ["滚到底", "滚到底部", "滑到底", "去底部", "到最下面", "拉到最下面"].contains(text) {
            return (page * 5, "滚动到底部")
        }
        if ["滚到顶", "回到顶部", "去顶部", "到最上面", "滚到最上面", "拉到最上面", "回到最上面"].contains(text) {
            return (-page * 5, "滚动到顶部")
        }
        if ["翻页", "下一页", "翻到下一页", "下翻一页", "看下一页"].contains(lower) {
            return (page, "向下翻一页")
        }
        if ["上一页", "翻到上一页", "上翻一页", "看上一页"].contains(lower) {
            return (-page, "向上翻一页")
        }
        if ["scroll down", "page down"].contains(lower) { return (page, "向下滚动") }
        if ["scroll up", "page up"].contains(lower) { return (-page, "向上滚动") }
        let dirs: [(String, Int)] = [("下", 1), ("上", -1)]
        for (d, sign) in dirs {
            let starts = ["往", "向", "朝", "向下", "向上"]
            for verb in ["滚", "滚动", "滑", "滑动", "翻", "拉"] {
                for st in starts {
                    let prefix = "\(st)\(d)\(verb)"
                    guard text.hasPrefix(prefix) else { continue }
                    let tail = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "动", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let mult = scrollMultiplier(tail)
                    let base = max(120, Int(Double(page) * mult))
                    let label = sign > 0 ? "向下滚动" : "向上滚动"
                    return (sign * base, label)
                }
            }
        }
        return nil
    }

    private static func scrollMultiplier(_ tail: String) -> Double {
        let t = tail.trimmingCharacters(in: CharacterSet(charactersIn: "一下吧，,。！! "))
        if t.isEmpty || t == "一屏" || t == "屏" { return 1.0 }
        if t == "一点" || t == "一点点" || t == "一些" { return 0.5 }
        if t == "半屏" || t == "半页" { return 0.5 }
        if t == "一小屏" || t == "一小段" { return 0.35 }
        if t.hasPrefix("半") { return 0.5 }
        let digits = t.replacingOccurrences(of: "屏", with: "").replacingOccurrences(of: "页", with: "").replacingOccurrences(of: "次", with: "").replacingOccurrences(of: "下", with: "")
        let cn: [String: Double] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10]
        if let v = Double(digits), v > 0, v <= 20 { return v }
        if let v = cn[digits] { return v }
        return 1.0
    }

    private static func parseKeys(_ raw: String) -> [String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let compact = trimmed.filter { !$0.isWhitespace }
        let parts = compact.split(separator: "+").map { normalizeKey(String($0)) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        let known: Set<String> = [
            "cmd", "ctrl", "alt", "shift", "enter", "return", "space", "backspace", "delete", "esc",
            "tab", "up", "down", "left", "right", "home", "end", "pageup", "pagedown",
            "=", "-", "/", "\\", ";", "'", ",", ".", "[", "]", "`",
        ]
        let valid = parts.allSatisfy { known.contains($0) || ($0.count == 1 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }) }
        return valid ? parts : nil
    }

    private static func normalizeKey(_ w: String) -> String {
        switch w.lowercased() {
        case "command", "cmd", "⌘", "super", "win": return "cmd"
        case "ctrl", "control": return "ctrl"
        case "alt", "option", "⌥": return "alt"
        case "shift": return "shift"
        case "回车", "回车键", "return", "enter": return "return"
        case "空格", "空格键", "space": return "space"
        case "退格", "退格键", "backspace": return "backspace"
        case "删除键", "delete", "del": return "delete"
        case "退出键", "esc", "escape": return "esc"
        case "制表键", "tab键", "tab": return "tab"
        case "向上", "上", "上箭头", "up": return "up"
        case "向下", "下", "下箭头", "down": return "down"
        case "向左", "左", "左箭头", "left": return "left"
        case "向右", "右", "右箭头", "right": return "right"
        case "加": return "="
        case "减": return "-"
        default: return w.lowercased()
        }
    }
}
