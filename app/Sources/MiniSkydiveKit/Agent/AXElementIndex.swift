import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Accessibility element tables (fast element grounding, Freefall-style)
//
// Reading the frontmost app's accessibility tree gives the model a compact numbered
// list of real controls (`#3 button "Search" @718,156`) next to each screenshot.
// The model can then emit `press #3`, `type #5 "query"` or `focus #5` instead of
// guessing pixels, and can chain a deterministic sequence in one turn. Every element
// command re-reads the live element before acting and reports `stale_target` if the
// UI moved or changed, so the next turn always re-grounds on fresh state.

public struct AXElementEntry: @unchecked Sendable {
    public let n: Int
    public let role: String        // e.g. AXButton
    public let roleLabel: String   // e.g. button
    public let name: String        // human readable title/label/placeholder/help/id
    public let nameKey: String     // stability key for staleness checks
    public let value: String?      // text field value only (never secure fields)
    public let frameGlobal: CGRect // AX global points (top-left origin)
    public let centerX: Int        // screenshot pixels
    public let centerY: Int
    public let enabled: Bool
    public let layer: String?      // open menu/sheet/dialog/popover
    public let pid: pid_t
    public let element: AXUIElement
}

public final class AXElementTable: @unchecked Sendable {
    public let id: String
    public let appName: String
    public let pid: pid_t
    public let frameWidth: Int
    public let frameHeight: Int
    public let coordSpace: String
    public let displayOriginX: CGFloat
    public let displayOriginY: CGFloat
    public let displayWidth: CGFloat
    public let displayHeight: CGFloat
    public let entries: [AXElementEntry]
    public let createdAt: Double

    init(
        id: String,
        appName: String,
        pid: pid_t,
        frameWidth: Int,
        frameHeight: Int,
        coordSpace: String,
        displayBounds: CGRect,
        entries: [AXElementEntry]
    ) {
        self.id = id
        self.appName = appName
        self.pid = pid
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.coordSpace = coordSpace
        self.displayOriginX = displayBounds.minX
        self.displayOriginY = displayBounds.minY
        self.displayWidth = max(1, displayBounds.width)
        self.displayHeight = max(1, displayBounds.height)
        self.entries = entries
        self.createdAt = Date().timeIntervalSince1970
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var isPixelSpace: Bool { coordSpace == "pixel" }

    /// Convert a screenshot-pixel centre into the coordinate space the model writes.
    func modelPoint(pixelX: Int, pixelY: Int) -> (x: Int, y: Int) {
        if isPixelSpace { return (pixelX, pixelY) }
        let nx = Int((Double(pixelX) / Double(max(1, frameWidth)) * 1000.0).rounded())
        let ny = Int((Double(pixelY) / Double(max(1, frameHeight)) * 1000.0).rounded())
        return (max(0, min(1000, nx)), max(0, min(1000, ny)))
    }

    /// Compact prompt lines: `#2 button "Search" @734,144`.
    public var promptLines: [String] {
        entries.map { e in
            var line = "#\(e.n) \(e.roleLabel) \"\(e.name)\""
            if let v = e.value, !v.isEmpty, v != e.name {
                line += " = \"\(v)\""
            }
            if !e.enabled { line += " (disabled)" }
            if let layer = e.layer { line += " (in open \(layer))" }
            let pt = modelPoint(pixelX: e.centerX, pixelY: e.centerY)
            line += " @\(pt.x),\(pt.y)"
            return line
        }
    }

    public func entry(n: Int) -> AXElementEntry? {
        entries.first(where: { $0.n == n })
    }

    func pixelCenter(of globalFrame: CGRect) -> (x: Int, y: Int) {
        let sx = CGFloat(frameWidth) / displayWidth
        let sy = CGFloat(frameHeight) / displayHeight
        let px = (globalFrame.midX - displayOriginX) * sx
        let py = (globalFrame.midY - displayOriginY) * sy
        return (Int(px.rounded()), Int(py.rounded()))
    }
}

public enum AXElementReader {
    static let actionableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
        "AXLink", "AXDisclosureTriangle", "AXTab", "AXTextField", "AXTextArea", "AXSearchField",
        "AXComboBox", "AXSwitch",
    ]
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    /// Fetch several AX attributes in a single IPC round-trip (3-5x faster tree walks on
    /// apps with big accessibility trees such as Notes or Mail).
    static func attrs(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef?] {
        var result: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(
            element,
            names as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &result
        )
        guard err == .success, let array = result as? [Any] else {
            // Fallback to individual reads so unusual attribute values never break the walk.
            return names.map { name -> CFTypeRef? in
                var value: CFTypeRef?
                return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
            }
        }
        var out: [CFTypeRef?] = []
        out.reserveCapacity(names.count)
        for i in 0..<names.count {
            if i < array.count, !(array[i] is NSNull) {
                out.append(array[i] as CFTypeRef)
            } else {
                out.append(nil)
            }
        }
        return out
    }

    static func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        attrs(element, [name]).first ?? nil
    }

    static func stringValue(_ value: CFTypeRef?) -> String {
        guard let value else { return "" }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    static func stringAttr(_ element: AXUIElement, _ name: String) -> String {
        stringValue(attr(element, name))
    }

    static func children(of element: AXUIElement) -> [AXUIElement] {
        (attr(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func frame(position pv: CFTypeRef?, size sv: CFTypeRef?) -> CGRect? {
        guard let pv, let sv,
              CFGetTypeID(pv) == AXValueGetTypeID(),
              CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &point)
        AXValueGetValue(sv as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        let values = attrs(element, [kAXPositionAttribute, kAXSizeAttribute])
        return frame(position: values.first ?? nil, size: values.count > 1 ? values[1] : nil)
    }

    static func collapse(_ s: String, maxLen: Int) -> String {
        let cleaned = s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return cleaned.count <= maxLen ? cleaned : String(cleaned.prefix(maxLen))
    }

    static func roleLabel(_ role: String) -> String {
        var r = role
        if r.hasPrefix("AX") { r.removeFirst(2) }
        switch r {
        case "TextField": return "textfield"
        case "SearchField": return "searchfield"
        case "TextArea": return "textarea"
        case "MenuButton": return "menubutton"
        case "PopUpButton": return "popupbutton"
        case "MenuBarItem": return "menubaritem"
        case "DisclosureTriangle": return "disclosure"
        case "CheckBox": return "checkbox"
        case "RadioButton": return "radio"
        case "ComboBox": return "combobox"
        default: return r.lowercased()
        }
    }

    static func layerName(role: String, subrole: String) -> String? {
        switch role {
        case "AXMenu": return "menu"
        case "AXPopover": return "popover"
        case "AXSheet": return "sheet"
        case "AXDialog": return "dialog"
        default:
            if subrole == "AXDialog" || subrole == "AXSystemDialog" || subrole == "AXApplicationDialog" || subrole == "AXApplicationAlertDialog" {
                return "dialog"
            }
            return nil
        }
    }

    static func isSystemUITarget(_ app: NSRunningApplication) -> Bool {
        let bundle = app.bundleIdentifier ?? ""
        return bundle == "com.apple.dock" || bundle == "com.apple.controlcenter"
            || bundle == "com.apple.WindowManager" || bundle == "com.apple.systemuiserver"
    }

    /// Frontmost app that is not MiniSkydive itself. The floating companion panel is
    /// non-activating, so the frontmost app stays the app the user is working in even
    /// while the bar has focus.
    static func targetApp(excluding ownPid: pid_t) -> NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPid, !isSystemUITarget(front) {
            return front
        }
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in list {
                guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                      let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != ownPid,
                      let b = w[kCGWindowBounds as String] as? [String: Any],
                      let bw = b["Width"] as? Double, let bh = b["Height"] as? Double,
                      bw >= 100, bh >= 80,
                      let app = NSRunningApplication(processIdentifier: pid),
                      !isSystemUITarget(app) else { continue }
                return app
            }
        }
        return nil
    }

    /// Read the frontmost app's actionable controls in screenshot pixel coordinates.
    /// Uses batched attribute reads and a wall-clock budget so slow apps can never stall a task.
    public static func read(
        frameWidth: Int,
        frameHeight: Int,
        coordSpace: String = "pixel",
        displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID()),
        limit: Int = 80,
        maxNodes: Int = 1200,
        timeBudgetMs: Double = 450
    ) -> AXElementTable? {
        guard AXIsProcessTrusted(), frameWidth > 0, frameHeight > 0 else { return nil }
        let startedAt = ProcessInfo.processInfo.systemUptime
        let ownPid = ProcessInfo.processInfo.processIdentifier
        guard let app = targetApp(excluding: ownPid) else { return nil }
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.08)
        let bounds = displayBounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let sx = CGFloat(frameWidth) / bounds.width
        let sy = CGFloat(frameHeight) / bounds.height

        var windows = (attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if windows.isEmpty {
            let kids = attrs(root, [kAXChildrenAttribute]).first ?? nil
            windows = ((kids as? [AXUIElement]) ?? []).filter { stringAttr($0, kAXRoleAttribute) == "AXWindow" }
        }

        struct Candidate {
            let role: String
            let roleLabel: String
            let name: String
            let nameKey: String
            let value: String?
            let frame: CGRect
            let cx: Int
            let cy: Int
            let enabled: Bool
            let layer: String?
            let element: AXUIElement
            let order: Int
        }

        var found: [Candidate] = []
        var stack: [(AXUIElement, String?)] = windows.reversed().map { ($0, nil) }
        var deferredKids: [(AXUIElement, String?)] = []
        var seen = 0
        var phase = 0
        let baseAttrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute]
        let detailAttrs = [
            kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute,
            kAXIdentifierAttribute, kAXValueAttribute, kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute,
        ]
        // Phase 0 walks normal subtrees with a tight budget and defers huge list-like containers
        // (e.g. the 130-note sidebar in Notes). Phase 1 walks those only if nothing else was found.
        traversal: while true {
        while let (el, inheritedLayer) = stack.popLast(), seen < maxNodes {
            if seen > 0 && seen % 16 == 0 {
                let elapsedMs = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000.0
                if elapsedMs > (phase == 0 ? min(timeBudgetMs, 180.0) : timeBudgetMs) { break }
            }
            seen += 1
            let base = attrs(el, baseAttrs)
            let role = stringValue(base.first ?? nil)
            let subrole = stringValue(base.count > 1 ? base[1] : nil)
            // Password fields are never read, and nothing under them is walked.
            if role == "AXSecureTextField" || subrole == "AXSecureTextField" { continue }
            let layer = layerName(role: role, subrole: subrole) ?? inheritedLayer

            if actionableRoles.contains(role) {
                let d = attrs(el, detailAttrs)
                if let f = frame(position: d.count > 7 ? d[7] : nil, size: d.count > 8 ? d[8] : nil), f.width > 1, f.height > 1 {
                    let title = collapse(stringValue(d.count > 0 ? d[0] : nil), maxLen: 60)
                    let desc = collapse(stringValue(d.count > 1 ? d[1] : nil), maxLen: 60)
                    let placeholder = collapse(stringValue(d.count > 2 ? d[2] : nil), maxLen: 60)
                    let help = collapse(stringValue(d.count > 3 ? d[3] : nil), maxLen: 60)
                    let identifier = collapse(stringValue(d.count > 4 ? d[4] : nil), maxLen: 60)
                    let name = [title, desc, placeholder, help, identifier].first(where: { !$0.isEmpty }) ?? ""
                    let isText = textRoles.contains(role)
                    let rawValue = isText ? collapse(stringValue(d.count > 5 ? d[5] : nil), maxLen: 40) : ""
                    let enabled = ((d.count > 6 ? d[6] : nil) as? Bool) ?? true
                    let cxF = (f.midX - bounds.minX) * sx
                    let cyF = (f.midY - bounds.minY) * sy
                    if !name.isEmpty, cxF >= 0, cyF >= 0, cxF < CGFloat(frameWidth), cyF < CGFloat(frameHeight) {
                        let nameKey = [role, title, desc, placeholder, help, identifier].joined(separator: "\u{1F}")
                        found.append(Candidate(
                            role: role,
                            roleLabel: roleLabel(role),
                            name: name,
                            nameKey: nameKey,
                            value: rawValue.isEmpty ? nil : rawValue,
                            frame: f,
                            cx: Int(cxF.rounded()),
                            cy: Int(cyF.rounded()),
                            enabled: enabled,
                            layer: layer,
                            element: el,
                            order: found.count
                        ))
                    }
                }
            }

            // Text fields rarely hold useful actionable children; skip their subtrees.
            if !textRoles.contains(role) {
                if let kids = (base.count > 2 ? base[2] : nil) as? [AXUIElement], !kids.isEmpty {
                    if kids.count > 60 {
                        deferredKids.append(contentsOf: kids.map { ($0, layer) })
                    } else {
                        for child in kids.reversed() {
                            stack.append((child, layer))
                        }
                    }
                }
            }
            if found.count >= limit * 4 { break }
        }
            if phase == 0 {
                phase = 1
                if found.isEmpty && !deferredKids.isEmpty {
                    stack = deferredKids.reversed()
                    deferredKids.removeAll()
                    continue traversal
                }
            }
            break traversal
        }

        // Enabled controls first, open transient layers first, then reading order.
        let sorted = found.sorted { a, b in
            let ga = (a.layer == nil ? 1 : 0, a.enabled ? 0 : 1, a.cy / 8, a.cx, a.order)
            let gb = (b.layer == nil ? 1 : 0, b.enabled ? 0 : 1, b.cy / 8, b.cx, b.order)
            return ga < gb
        }
        let limited = Array(sorted.prefix(limit))
        guard !limited.isEmpty else { return nil }
        var entries: [AXElementEntry] = []
        entries.reserveCapacity(limited.count)
        for (idx, c) in limited.enumerated() {
            entries.append(AXElementEntry(
                n: idx + 1,
                role: c.role,
                roleLabel: c.roleLabel,
                name: c.name,
                nameKey: c.nameKey,
                value: c.value,
                frameGlobal: c.frame,
                centerX: c.cx,
                centerY: c.cy,
                enabled: c.enabled,
                layer: c.layer,
                pid: pid,
                element: c.element
            ))
        }
        let tableId = "e" + UUID().uuidString.prefix(8).lowercased()
        return AXElementTable(
            id: tableId,
            appName: app.localizedName ?? "App",
            pid: pid,
            frameWidth: frameWidth,
            frameHeight: frameHeight,
            coordSpace: coordSpace,
            displayBounds: bounds,
            entries: entries
        )
    }

    // MARK: Live re-check before acting

    struct ResolveResult {
        let primary: ActionCommand?
        let followUp: ActionCommand?
        let error: String?
    }

    /// Re-read the element from the live tree to confirm it is still the same control.
    static func resolve(_ cmd: ActionCommand, in table: AXElementTable?) -> ResolveResult {
        guard let table else { return ResolveResult(primary: nil, followUp: nil, error: "stale_target: no element list for this turn") }
        let n = cmd.int("n")
        guard let entry = table.entry(n: n) else {
            return ResolveResult(primary: nil, followUp: nil, error: "stale_target: element #\(n) is not in the current list")
        }
        let liveRole = stringAttr(entry.element, kAXRoleAttribute)
        let liveSubrole = stringAttr(entry.element, kAXSubroleAttribute)
        if liveRole != entry.role || liveSubrole == "AXSecureTextField" {
            return ResolveResult(primary: nil, followUp: nil, error: "stale_target: element #\(n) changed")
        }
        var livePid: pid_t = 0
        AXUIElementGetPid(entry.element, &livePid)
        guard livePid == entry.pid else { return ResolveResult(primary: nil, followUp: nil, error: "stale_target: element #\(n) moved to another app") }
        let title = collapse(stringAttr(entry.element, kAXTitleAttribute), maxLen: 60)
        let desc = collapse(stringAttr(entry.element, kAXDescriptionAttribute), maxLen: 60)
        let placeholder = collapse(stringAttr(entry.element, "AXPlaceholderValue"), maxLen: 60)
        let help = collapse(stringAttr(entry.element, kAXHelpAttribute), maxLen: 60)
        let identifier = collapse(stringAttr(entry.element, kAXIdentifierAttribute), maxLen: 60)
        let liveKey = [liveRole, title, desc, placeholder, help, identifier].joined(separator: "\u{1F}")
        if liveKey != entry.nameKey {
            return ResolveResult(primary: nil, followUp: nil, error: "stale_target: element #\(n) label changed")
        }
        guard let liveFrame = frame(of: entry.element) else {
            return ResolveResult(primary: nil, followUp: nil, error: "stale_target: element #\(n) is gone")
        }
        let tol: CGFloat = 1.5
        if abs(liveFrame.minX - entry.frameGlobal.minX) > tol || abs(liveFrame.minY - entry.frameGlobal.minY) > tol
            || abs(liveFrame.width - entry.frameGlobal.width) > tol || abs(liveFrame.height - entry.frameGlobal.height) > tol {
            return ResolveResult(primary: nil, followUp: nil, error: "stale_target: element #\(n) moved; use the fresh list")
        }
        let center = table.pixelCenter(of: liveFrame)
        let pt = table.modelPoint(pixelX: center.x, pixelY: center.y)
        let click = ActionCommand(
            verb: "click",
            args: ["x": pt.x, "y": pt.y],
            raw: "click \(pt.x) \(pt.y)"
        )
        let verb = cmd.verb.lowercased()
        if verb == "type_el" {
            let text = cmd.string("text")
            if text.isEmpty {
                return ResolveResult(primary: click, followUp: nil, error: nil)
            }
            let typeCmd = ActionCommand(verb: "type", args: ["text": text], raw: "type \"\(text)\"")
            return ResolveResult(primary: click, followUp: typeCmd, error: nil)
        }
        return ResolveResult(primary: click, followUp: nil, error: nil)
    }
}
