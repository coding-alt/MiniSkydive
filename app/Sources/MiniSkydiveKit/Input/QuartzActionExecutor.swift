import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Parsed representation of a legacy wire GUI action.
public enum WireGUIAction: Equatable, Sendable {
    case move(x: Double, y: Double)
    case click(x: Double, y: Double, button: String, clicks: Int)
    case drag(x1: Double, y1: Double, x2: Double, y2: Double)
    case scroll(x: Double, y: Double, dx: Int32, dy: Int32)
    case typeText(String)
    case press(keys: [String])
    case wait(milliseconds: Int)
    case done(String)
}

/// Clean-room native macOS Quartz (CGEvent) executor with Retina display coordinate mapping.
/// Native Swift port of `skydive_agent/actions/executor.py::MacOSExecutor`.
public final class QuartzActionExecutor: @unchecked Sendable {
    public static let appAliases: [String: String] = [
        "微信": "WeChat", "wechat": "WeChat",
        "浏览器": "Google Chrome", "谷歌浏览器": "Google Chrome", "chrome": "Google Chrome", "google chrome": "Google Chrome",
        "safari": "Safari", "safari浏览器": "Safari",
        "访达": "Finder", "finder": "Finder",
        "终端": "Terminal", "terminal": "Terminal",
        "备忘录": "Notes", "notes": "Notes",
        "系统设置": "System Settings", "设置": "System Settings", "settings": "System Settings",
        "system settings": "System Settings", "system preferences": "System Settings",
        "计算器": "Calculator", "calculator": "Calculator",
        "日历": "Calendar", "calendar": "Calendar",
        "邮件": "Mail", "mail": "Mail",
        "音乐": "Music", "网易云音乐": "NeteaseMusic",
        "飞书": "Lark", "lark": "Lark", "feishu": "Lark",
        "钉钉": "DingTalk",
        "vscode": "Visual Studio Code", "vs code": "Visual Studio Code", "code": "Visual Studio Code",
        "预览": "Preview", "preview": "Preview",
        "活动监视器": "Activity Monitor",
        "信息": "Messages", "messages": "Messages",
        "wps": "wpsoffice", "wps office": "wpsoffice", "wpsoffice": "wpsoffice", "powerpoint": "wpsoffice", "ppt": "wpsoffice",
        "无边记": "Freeform", "freeform": "Freeform", "画板": "Freeform", "白板": "Freeform",
    ]

    public static let modifierAliases: [String: String] = [
        "cmd": "cmd", "command": "cmd", "meta": "cmd", "super": "cmd",
        "ctrl": "ctrl", "control": "ctrl",
        "alt": "alt", "opt": "alt", "option": "alt",
        "shift": "shift",
    ]

    private static let keycodeMap: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "page_up": 116, "forwarddelete": 117, "del": 117,
        "end": 119, "pagedown": 121, "page_down": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
        "leftarrow": 123, "rightarrow": 124, "downarrow": 125, "uparrow": 126,
    ]

    public var appOpenWaitMs: Int = 0
    /// Logical bounds of the display currently captured by ScreenCaptureEngine. When nil,
    /// falls back to the main display.
    public var displayBoundsProvider: (@Sendable () -> CGRect)?
    public init() {}

    // MARK: - App name resolution & display helpers

    public static func resolveAppName(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !cleaned.isEmpty else { return cleaned }
        return appAliases[cleaned.lowercased()] ?? appAliases[cleaned] ?? cleaned
    }

    public static func logicalDisplayBounds() -> CGRect {
        CGDisplayBounds(CGMainDisplayID())
    }

    public static func mapToDisplayPoint(x: Double, y: Double, frameSize: CGSize, displayBounds: CGRect) -> CGPoint {
        guard frameSize.width > 0, frameSize.height > 0 else {
            return CGPoint(x: displayBounds.origin.x + min(max(0, x), displayBounds.width),
                           y: displayBounds.origin.y + min(max(0, y), displayBounds.height))
        }
        let nx = min(max(0, x / Double(frameSize.width)), 1.0)
        let ny = min(max(0, y / Double(frameSize.height)), 1.0)
        return CGPoint(x: displayBounds.origin.x + nx * displayBounds.width,
                       y: displayBounds.origin.y + ny * displayBounds.height)
    }

    public static func coordsToLogical(
        x: Double, y: Double, frame: ScreenFrame?, bounds: CGRect, coordSpace: String
    ) -> CGPoint {
        if coordSpace == "pixel" {
            if let f = frame, f.width > 0, f.height > 0 {
                let fx = max(0, min(Double(f.width), x)) / Double(f.width)
                let fy = max(0, min(Double(f.height), y)) / Double(f.height)
                return CGPoint(x: bounds.origin.x + fx * bounds.width, y: bounds.origin.y + fy * bounds.height)
            }
            return CGPoint(x: bounds.origin.x + max(0, min(bounds.width, x)),
                           y: bounds.origin.y + max(0, min(bounds.height, y)))
        }
        let nx = max(0, min(1000, x)) / 1000.0
        let ny = max(0, min(1000, y)) / 1000.0
        return CGPoint(x: bounds.origin.x + nx * bounds.width, y: bounds.origin.y + ny * bounds.height)
    }

    public static func checkPermissions() -> [String: Any] {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        return [
            "platform": "darwin",
            "quartz_available": true,
            "screen_recording": CGPreflightScreenCaptureAccess(),
            "accessibility": AXIsProcessTrusted(),
            "logical_width": (Double(bounds.width) * 10).rounded() / 10,
            "logical_height": (Double(bounds.height) * 10).rounded() / 10,
        ]
    }

    // MARK: - Legacy wire parser

    public static func parse(line: String) -> WireGUIAction? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let verb = parts[0].lowercased()
        let rest = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""

        switch verb {
        case "move":
            let nums = rest.split(separator: " ").compactMap { Double($0) }
            guard nums.count >= 2 else { return nil }
            return .move(x: nums[0], y: nums[1])
        case "click":
            let tokens = rest.split(separator: " ")
            guard tokens.count >= 2, let x = Double(tokens[0]), let y = Double(tokens[1]) else { return nil }
            let btn = tokens.count >= 3 ? tokens[2].lowercased() : "left"
            return .click(x: x, y: y, button: btn, clicks: 1)
        case "double":
            let nums = rest.split(separator: " ").compactMap { Double($0) }
            guard nums.count >= 2 else { return nil }
            return .click(x: nums[0], y: nums[1], button: "left", clicks: 2)
        case "drag":
            let nums = rest.split(separator: " ").compactMap { Double($0) }
            guard nums.count >= 4 else { return nil }
            return .drag(x1: nums[0], y1: nums[1], x2: nums[2], y2: nums[3])
        case "scroll":
            let nums = rest.split(separator: " ").compactMap { Double($0) }
            guard nums.count >= 4 else { return nil }
            return .scroll(x: nums[0], y: nums[1], dx: Int32(nums[2]), dy: Int32(nums[3]))
        case "type":
            return .typeText(decodeJSONStringOrLiteral(rest))
        case "press":
            let keys = rest.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
            guard !keys.isEmpty else { return nil }
            return .press(keys: keys)
        case "wait":
            let ms = Int(rest) ?? 200
            return .wait(milliseconds: max(0, min(10_000, ms)))
        case "done":
            return .done(decodeJSONStringOrLiteral(rest))
        default:
            return nil
        }
    }

    // MARK: - Native ActionCommand execution

    /// Execute a parsed agent action natively. Mirrors `MacOSExecutor.execute`.
    public func execute(
        _ cmd: ActionCommand,
        frame: ScreenFrame? = nil,
        coordSpace: String = "pixel",
        dryRun: Bool = false
    ) async -> ActionResult {
        let t0 = Date().timeIntervalSince1970
        let verb = cmd.verb.lowercased()

        func result(ok: Bool, error: String? = nil, simulated: Bool = false) -> ActionResult {
            ActionResult(
                command: cmd,
                ok: ok,
                error: error,
                elapsedMs: (Date().timeIntervalSince1970 - t0) * 1000.0,
                simulated: simulated
            )
        }

        if ["noop", "done", "say", "escalate", "pen", "marker", "label", "caption", "clear"].contains(verb) {
            return result(ok: true)
        }

        if dryRun {
            if verb == "wait" {
                let ms = max(0, min(50, cmd.int("ms", default: 200)))
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            }
            return result(ok: true, simulated: true)
        }

        if verb == "wait" {
            let ms = max(0, min(2_000, cmd.int("ms", default: 200)))
            do {
                try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                return result(ok: true)
            } catch {
                return result(ok: false, error: "wait cancelled")
            }
        }

        if verb == "open_app" {
            let name = cmd.string("text")
            do {
                try await openApp(name)
                return result(ok: true)
            } catch let e as NSError {
                return result(ok: false, error: e.localizedDescription)
            } catch {
                return result(ok: false, error: error.localizedDescription)
            }
        }

        if verb == "open_url" {
            let url = cmd.string("text")
            do {
                try await openURL(url)
                return result(ok: true)
            } catch let e as NSError {
                return result(ok: false, error: e.localizedDescription)
            } catch {
                return result(ok: false, error: error.localizedDescription)
            }
        }

        if verb == "type" {
            let text = cmd.string("text")
            if !text.isEmpty {
                await typeText(text)
            }
            return result(ok: true)
        }

        if verb == "press" || verb == "hotkey" {
            let keys = cmd.keysList().map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
            do {
                try pressKeys(keys)
                return result(ok: true)
            } catch {
                return result(ok: false, error: error.localizedDescription)
            }
        }

        guard AXIsProcessTrusted() else {
            return result(ok: false, error: "accessibility_not_granted")
        }

        let bounds = displayBoundsProvider?() ?? Self.logicalDisplayBounds()
        // execute Quartz on background queue to avoid blocking UI/async runtime
        let err: String? = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInteractive).async {
                let e = self.performQuartzAction(cmd, frame: frame, bounds: bounds, coordSpace: coordSpace)
                cont.resume(returning: e)
            }
        }
        if let err {
            return result(ok: false, error: err)
        }
        return result(ok: true)
    }

    private func performQuartzAction(_ cmd: ActionCommand, frame: ScreenFrame?, bounds: CGRect, coordSpace: String) -> String? {
        let verb = cmd.verb.lowercased()
        let a = cmd.args

        func pt(_ x: Double, _ y: Double) -> CGPoint {
            Self.coordsToLogical(x: x, y: y, frame: frame, bounds: bounds, coordSpace: coordSpace)
        }
        func dbl(_ key: String) -> Double {
            cmd.double(key)
        }

        switch verb {
        case "move":
            let p = pt(dbl("x"), dbl("y"))
            postMouse(.mouseMoved, at: p, button: .left)
            return nil

        case "click":
            let p = pt(dbl("x"), dbl("y"))
            postMouse(.mouseMoved, at: p, button: .left)
            usleep(15_000)
            let button = cmd.string("button", default: "left").lowercased()
            if button == "right" {
                postMouse(.rightMouseDown, at: p, button: .right)
                usleep(25_000)
                postMouse(.rightMouseUp, at: p, button: .right)
            } else if button == "middle" {
                postMouse(.otherMouseDown, at: p, button: .center)
                usleep(25_000)
                postMouse(.otherMouseUp, at: p, button: .center)
            } else {
                postMouse(.leftMouseDown, at: p, button: .left)
                usleep(25_000)
                postMouse(.leftMouseUp, at: p, button: .left)
            }
            return nil

        case "right_click":
            let p = pt(dbl("x"), dbl("y"))
            postMouse(.mouseMoved, at: p, button: .left)
            usleep(15_000)
            postMouse(.rightMouseDown, at: p, button: .right)
            usleep(25_000)
            postMouse(.rightMouseUp, at: p, button: .right)
            return nil

        case "double_click":
            let p = pt(dbl("x"), dbl("y"))
            postMouse(.mouseMoved, at: p, button: .left)
            usleep(15_000)
            postMouse(.leftMouseDown, at: p, button: .left, clickState: 1)
            postMouse(.leftMouseUp, at: p, button: .left, clickState: 1)
            usleep(40_000)
            postMouse(.leftMouseDown, at: p, button: .left, clickState: 2)
            postMouse(.leftMouseUp, at: p, button: .left, clickState: 2)
            return nil

        case "drag":
            let p1 = pt(dbl("x1"), dbl("y1"))
            let p2 = pt(dbl("x2"), dbl("y2"))
            postMouse(.mouseMoved, at: p1, button: .left)
            usleep(20_000)
            postMouse(.leftMouseDown, at: p1, button: .left)
            let steps = 12
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let cur = CGPoint(x: p1.x + (p2.x - p1.x) * t, y: p1.y + (p2.y - p1.y) * t)
                postMouse(.leftMouseDragged, at: cur, button: .left)
                usleep(12_000)
            }
            postMouse(.leftMouseUp, at: p2, button: .left)
            return nil

        case "stroke":
            let raw = cmd.points("points")
            guard raw.count >= 2 else { return nil }
            let pts = raw.map { pt($0[0], $0[1]) }
            let smooth = Self.catmullRomSmooth(pts)
            guard let first = smooth.first, let last = smooth.last else { return nil }
            postMouse(.mouseMoved, at: first, button: .left)
            usleep(15_000)
            postMouse(.leftMouseDown, at: first, button: .left)
            usleep(10_000)
            for p in smooth.dropFirst() {
                postMouse(.leftMouseDragged, at: p, button: .left)
                usleep(4_000)
            }
            postMouse(.leftMouseUp, at: last, button: .left)
            return nil

        case "circle":
            let c = pt(dbl("cx"), dbl("cy"))
            let edge = pt(dbl("cx") + dbl("r"), dbl("cy"))
            let r = max(2.0, abs(edge.x - c.x))
            let segs = max(12, min(72, cmd.int("segments", default: 36)))
            let start = CGPoint(x: c.x + r, y: c.y)
            postMouse(.mouseMoved, at: start, button: .left)
            usleep(15_000)
            postMouse(.leftMouseDown, at: start, button: .left)
            usleep(10_000)
            for i in 1...segs {
                let theta = 2.0 * Double.pi * Double(i) / Double(segs)
                let p = CGPoint(x: c.x + r * cos(theta), y: c.y + r * sin(theta))
                postMouse(.leftMouseDragged, at: p, button: .left)
                usleep(6_000)
            }
            postMouse(.leftMouseUp, at: start, button: .left)
            return nil

        case "ellipse":
            let c = pt(dbl("cx"), dbl("cy"))
            let rxEdge = pt(dbl("cx") + dbl("rx"), dbl("cy"))
            let ryEdge = pt(dbl("cx"), dbl("cy") + dbl("ry"))
            let rx = max(2.0, abs(rxEdge.x - c.x))
            let ry = max(2.0, abs(ryEdge.y - c.y))
            let rad = Double(cmd.double("angle", default: 0.0)) * .pi / 180.0
            let ca = cos(rad), sa = sin(rad)
            let segs = max(12, min(72, cmd.int("segments", default: 36)))
            var pts: [CGPoint] = []
            for i in 0...segs {
                let theta = 2.0 * Double.pi * Double(i) / Double(segs)
                let lx = rx * cos(theta), ly = ry * sin(theta)
                pts.append(CGPoint(x: c.x + lx * ca - ly * sa, y: c.y + lx * sa + ly * ca))
            }
            guard let first = pts.first, let last = pts.last else { return nil }
            postMouse(.mouseMoved, at: first, button: .left)
            usleep(15_000)
            postMouse(.leftMouseDown, at: first, button: .left)
            usleep(10_000)
            for p in pts.dropFirst() {
                postMouse(.leftMouseDragged, at: p, button: .left)
                usleep(5_000)
            }
            postMouse(.leftMouseUp, at: last, button: .left)
            return nil

        case "mouse_down":
            let p = pt(dbl("x"), dbl("y"))
            postMouse(.mouseMoved, at: p, button: .left)
            usleep(10_000)
            postMouse(.leftMouseDown, at: p, button: .left)
            return nil

        case "mouse_up":
            let p = pt(dbl("x"), dbl("y"))
            postMouse(.leftMouseUp, at: p, button: .left)
            return nil

        case "scroll":
            let p = pt(dbl("x"), dbl("y"))
            let dx = Int32(cmd.int("dx"))
            let dy = Int32(cmd.int("dy"))
            postMouse(.mouseMoved, at: p, button: .left)
            usleep(15_000)
            // Convention: dy > 0 scrolls down, dy < 0 scrolls up; Quartz pixel wheel uses negative = down.
            if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -dy, wheel2: -dx, wheel3: 0) {
                ev.setIntegerValueField(.eventSourceUserData, value: MiniSkydiveConstants.syntheticEventTag)
                ev.post(tap: .cghidEventTap)
            }
            return nil

        default:
            return "unsupported action verb: '\(verb)'"
        }
    }

    // MARK: - App / URL open

    /// Launch or foreground an application. Works for cold launches AND already-running apps
    /// (hidden, minimized or behind other windows): after `/usr/bin/open -a`, the process is
    /// located via NSWorkspace and explicitly activated on the main thread. All waits are bounded.
    private func openApp(_ rawName: String) async throws {
        let resolved = Self.resolveAppName(rawName)
        guard !resolved.isEmpty else { throw NSError(domain: "MiniSkydive", code: 20, userInfo: [NSLocalizedDescriptionKey: "open_app requires a non-empty app name"]) }
        let cleanedRaw = rawName.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        var candidates = [resolved]
        if !cleanedRaw.isEmpty && cleanedRaw != resolved { candidates.append(cleanedRaw) }

        // Fast path: the app is already running (possibly hidden/background): bring it to front,
        // send a reopen event via `open -a` (so closed/minimized windows come back), then wait
        // until a real on-screen window exists so the next screenshot actually shows it.
        if let running = runningApp(matchingAny: candidates) {
            await activateApp(running)
            _ = try? await runOpenCommand(["-a", candidates[0]], timeoutS: 0.45)
            try? await Task.sleep(nanoseconds: 100_000_000)
            let target = runningApp(matchingAny: candidates) ?? running
            await foregroundApp(target, timeoutS: 1.2)
            if !hasOnScreenWindow(pid: target.processIdentifier) {
                _ = try? await runOpenCommand(["-a", candidates[0]], timeoutS: 0.5)
                await foregroundApp(runningApp(matchingAny: candidates) ?? target, timeoutS: 1.2)
            }
            return
        }

        var lastErr = ""
        var launchedName = ""
        for name in candidates {
            // `open -a` hands off to LaunchServices and normally exits in a few ms; never run
            // blocking AppleScript activation or wait for the app's UI to finish launching.
            if let res = try await runOpenCommand(["-a", name], timeoutS: 0.6) {
                if res.0 == 0 {
                    launchedName = name
                    break
                }
                lastErr = res.2.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                launchedName = name
                break
            }
        }
        guard !launchedName.isEmpty else {
            throw NSError(domain: "MiniSkydive", code: 21, userInfo: [NSLocalizedDescriptionKey: "Failed to open app '\(rawName)': \(lastErr.isEmpty ? "not found" : lastErr)"])
        }

        // Wait for the process to appear, then explicitly foreground it and wait for its first
        // window so a cold launch (Safari, Calculator, 飞书…) is visibly on screen before capture.
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if let app = runningApp(matchingAny: candidates) {
                await foregroundApp(app, timeoutS: 1.6)
                return
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        // LaunchServices accepted the open request; give slow apps a little more time.
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    /// Unhide, unminimize, activate and wait (bounded) until the app owns a real on-screen window.
    private func foregroundApp(_ app: NSRunningApplication, timeoutS: Double) async {
        unminimizeWindows(of: app)
        await activateApp(app)
        let deadline = Date().addingTimeInterval(max(0.05, timeoutS))
        while Date() < deadline {
            if hasOnScreenWindow(pid: app.processIdentifier) { return }
            try? await Task.sleep(nanoseconds: 80_000_000)
            await activateApp(app)
        }
        await activateApp(app)
    }

    private func hasOnScreenWindow(pid: pid_t) -> Bool {
        let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in infos {
            guard (info[kCGWindowOwnerPID as String] as? Int) == Int(pid) else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 0 else { continue }
            if let bDict = info[kCGWindowBounds as String] as? [String: Any],
               let r = CGRect(dictionaryRepresentation: bDict as CFDictionary),
               r.width >= 120, r.height >= 80 { return true }
        }
        return false
    }

    private func unminimizeWindows(of app: NSRunningApplication) {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &val) == .success,
              let windows = val as? [AXUIElement] else { return }
        for w in windows {
            var m: AnyObject?
            if AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &m) == .success,
               (m as? Bool) == true {
                AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
    }

    private func runningApp(matchingAny names: [String]) -> NSRunningApplication? {
        let keys = Set(names.map { $0.lowercased() })
        let ownPid = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.first { app in
            guard app.processIdentifier != ownPid else { return false }
            let bundle = app.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() ?? ""
            let exe = app.executableURL?.lastPathComponent.lowercased() ?? ""
            let localized = app.localizedName?.lowercased() ?? ""
            let dir = app.executableURL?.deletingLastPathComponent().lastPathComponent.lowercased() ?? ""
            return keys.contains(bundle) || keys.contains(exe) || keys.contains(localized) || keys.contains(dir)
        }
    }

    private func activateApp(_ app: NSRunningApplication) async {
        await MainActor.run {
            if app.isHidden { app.unhide() }
            _ = app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
    }

    private func openURL(_ rawURL: String) async throws {
        var url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !url.isEmpty else { throw NSError(domain: "MiniSkydive", code: 22, userInfo: [NSLocalizedDescriptionKey: "open_url requires a non-empty URL"]) }
        if !url.contains("://") { url = "https://" + url }
        let workspace = NSWorkspace.shared
        if let parsed = URL(string: url), let appURL = workspace.urlForApplication(toOpen: parsed) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            do {
                let app = try await workspace.open([parsed], withApplicationAt: appURL, configuration: config)
                await foregroundApp(app, timeoutS: 1.4)
                return
            } catch {
                // fall through to /usr/bin/open below
            }
        }
        if let res = try await runOpenCommand([url], timeoutS: 0.7), res.0 != 0 {
            throw NSError(domain: "MiniSkydive", code: 23, userInfo: [NSLocalizedDescriptionKey: "Failed to open URL '\(url)': \(res.2.trimmingCharacters(in: .whitespacesAndNewlines))"])
        } else if let parsed = URL(string: url),
                  let appURL = workspace.urlForApplication(toOpen: parsed),
                  let app = workspace.runningApplications.first(where: { $0.bundleURL == appURL }) {
            await foregroundApp(app, timeoutS: 1.2)
        }
    }

    /// Run `/usr/bin/open` with a short bound. Returns nil when the process is still alive
    /// after `timeoutS` (treated as successfully handed off), otherwise (exitCode, out, err).
    private func runOpenCommand(_ args: [String], timeoutS: Double) async throws -> (Int32, String, String)? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Int32, String, String)?, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                proc.arguments = args
                let errPipe = Pipe()
                let outPipe = Pipe()
                proc.standardError = errPipe
                proc.standardOutput = outPipe
                do {
                    try proc.run()
                    let deadline = Date().addingTimeInterval(max(0.05, timeoutS))
                    while proc.isRunning && Date() < deadline {
                        usleep(10_000)
                    }
                    if proc.isRunning {
                        // Do not block: detach and let LaunchServices finish in the background.
                        proc.terminationHandler = { p in
                            p.standardOutput = FileHandle.nullDevice
                            p.standardError = FileHandle.nullDevice
                        }
                        cont.resume(returning: nil)
                        return
                    }
                    let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    cont.resume(returning: (proc.terminationStatus, out, err))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func runProcess(_ exec: String, _ args: [String]) async throws -> (Int32, String, String) {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: exec)
                proc.arguments = args
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    cont.resume(returning: (proc.terminationStatus, out, err))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Keyboard

    private func typeText(_ text: String) async {
        let nonASCII = text.unicodeScalars.contains { $0.value > 127 }
        if nonASCII || text.contains("\n") || text.count > 48 {
            let pb = NSPasteboard.general
            let saved = pb.pasteboardItems?.map { item -> [NSPasteboard.PasteboardType: Data] in
                var dict: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) { dict[type] = data }
                }
                return dict
            }
            let prevString = pb.string(forType: .string)
            pb.clearContents()
            pb.setString(text, forType: .string)
            usleep(30_000)
            try? pressKeys(["cmd", "v"])
            usleep(80_000)
            if let saved {
                pb.clearContents()
                let items: [NSPasteboardItem] = saved.map { dict in
                    let item = NSPasteboardItem()
                    for (type, data) in dict { item.setData(data, forType: type) }
                    return item
                }
                pb.writeObjects(items)
            } else if let prevString {
                pb.clearContents()
                pb.setString(prevString, forType: .string)
            }
            return
        }
        // Fast direct Unicode injection for short ASCII strings
        let utf16 = Array(text.utf16)
        var offset = 0
        while offset < utf16.count {
            let end = min(utf16.count, offset + 16)
            var chunk = Array(utf16[offset..<end])
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                down.setIntegerValueField(.eventSourceUserData, value: MiniSkydiveConstants.syntheticEventTag)
                up.setIntegerValueField(.eventSourceUserData, value: MiniSkydiveConstants.syntheticEventTag)
                down.post(tap: .cghidEventTap)
                usleep(6_000)
                up.post(tap: .cghidEventTap)
            }
            offset = end
            usleep(8_000)
        }
    }

    private func pressKeys(_ keys: [String]) throws {
        var flags: CGEventFlags = []
        var mainKeys: [String] = []
        for k in keys {
            if let mod = Self.modifierAliases[k] {
                switch mod {
                case "cmd": flags.insert(.maskCommand)
                case "ctrl": flags.insert(.maskControl)
                case "alt": flags.insert(.maskAlternate)
                case "shift": flags.insert(.maskShift)
                default: break
                }
            } else {
                mainKeys.append(k)
            }
        }
        guard let key = mainKeys.last else { return }
        guard let code = Self.keycodeMap[key] else {
            throw NSError(domain: "MiniSkydive", code: 24, userInfo: [NSLocalizedDescriptionKey: "unsupported macOS key name: '\(key)'"])
        }
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
           let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) {
            down.flags = flags
            up.flags = flags
            down.setIntegerValueField(.eventSourceUserData, value: MiniSkydiveConstants.syntheticEventTag)
            up.setIntegerValueField(.eventSourceUserData, value: MiniSkydiveConstants.syntheticEventTag)
            down.post(tap: .cghidEventTap)
            usleep(20_000)
            up.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Mouse

    private func postMouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton, clickState: Int64 = 1) {
        guard let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            return
        }
        ev.setIntegerValueField(.eventSourceUserData, value: MiniSkydiveConstants.syntheticEventTag)
        if clickState > 1 {
            ev.setIntegerValueField(.mouseEventClickState, value: clickState)
        }
        ev.post(tap: .cghidEventTap)
    }

    // MARK: - Smoothing & capture

    public static func catmullRomSmooth(_ pts: [CGPoint]) -> [CGPoint] {
        if pts.count < 3 {
            if pts.count == 2 {
                let a = pts[0], b = pts[1]
                let dist = hypot(b.x - a.x, b.y - a.y)
                let n = max(2, min(24, Int(dist / 8.0)))
                return (0...n).map { i in
                    let t = CGFloat(i) / CGFloat(n)
                    return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                }
            }
            return pts
        }
        let closed = hypot(pts[0].x - pts[pts.count - 1].x, pts[0].y - pts[pts.count - 1].y) < 4.0
        var out: [CGPoint] = [pts[0]]
        let m = pts.count
        for i in 0..<(m - 1) {
            let p0 = (closed && i == 0) ? pts[(i - 1) % (m - 1)] : pts[max(0, i - 1)]
            let p1 = pts[i]
            let p2 = pts[i + 1]
            let p3 = (closed && i == m - 2) ? pts[1] : pts[min(m - 1, i + 2)]
            let dist = hypot(p2.x - p1.x, p2.y - p1.y)
            let steps = max(3, min(18, Int(dist / 8.0)))
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps)
                let t2 = t * t
                let t3 = t2 * t
                let x = 0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
                out.append(CGPoint(x: x, y: y))
            }
        }
        return out
    }

    /// Capture the current main display into a downscaled JPEG frame (Retina-safe).
    public static func captureMacOSScreen(maxEdge: Int = 896, jpegQuality: Int = 65, seq: Int = 0) -> ScreenFrame? {
        guard let image = CGDisplayCreateImage(CGMainDisplayID()) else {
            return nil
        }
        var cgImage = image
        let w = image.width, h = image.height
        if max(w, h) > maxEdge && maxEdge > 0 {
            let scale = Double(maxEdge) / Double(max(w, h))
            let nw = max(1, Int(Double(w) * scale))
            let nh = max(1, Int(Double(h) * scale))
            let cs = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
                if let scaled = ctx.makeImage() { cgImage = scaled }
            }
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let quality = max(0.0, min(1.0, Double(jpegQuality) / 100.0))
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return ScreenFrame(jpegBytes: data as Data, width: cgImage.width, height: cgImage.height, seq: seq)
    }

    private static func decodeJSONStringOrLiteral(_ raw: String) -> String {
        if let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded
        }
        if raw.hasPrefix("\""), raw.hasSuffix("\""), raw.count >= 2 {
            return String(raw.dropFirst().dropLast())
        }
        return raw
    }
}
