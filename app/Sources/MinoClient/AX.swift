import AppKit
import ApplicationServices

/// Thin, fail-soft wrapper over the Accessibility API. Every call returns nil
/// or false instead of throwing, so the executor can fall back to events.
public struct AXNode: CustomStringConvertible {
    public let element: AXUIElement

    public init(_ element: AXUIElement) { self.element = element }

    public static func application(pid: pid_t) -> AXNode { AXNode(AXUIElementCreateApplication(pid)) }

    /// One of Mino's own elements, asked about off the main thread. For our own
    /// process Accessibility runs AppKit's and SwiftUI's code right on the
    /// calling thread; an exception they raise there is swallowed, and Mino
    /// crashed a moment later. Nothing acts on Mino's own windows, so off the
    /// main thread they answer nothing. (For the same reason there is no
    /// system-wide element here: a hit test on it finds our own pill.)
    var offLimits: Bool { !Thread.isMainThread && pid == getpid() }

    public func attr(_ name: String) -> CFTypeRef? {
        guard !offLimits else { return nil }
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return err == .success ? value : nil
    }

    public func string(_ name: String) -> String? { Self.text(attr(name)) }

    static func text(_ v: CFTypeRef?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    /// Several attributes in one question to the app, in the order asked (nil:
    /// it has none). Each question waits for the app's own main thread, so
    /// reading a page control by control and attribute by attribute took
    /// longer than the brain waits for the list.
    func read(_ names: [String]) -> [CFTypeRef?] {
        let nothing = [CFTypeRef?](repeating: nil, count: names.count)
        guard !offLimits else { return nothing }
        var out: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &out)
        // Gone, or not answering: asking for each one would only wait again.
        if err == .cannotComplete || err == .invalidUIElement { return nothing }
        guard err == .success, let values = out as? [CFTypeRef], values.count == names.count else { return names.map(attr) }
        return values.map { v in
            if CFGetTypeID(v) == CFNullGetTypeID() { return nil }
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            return v
        }
    }

    public var role: String { string(kAXRoleAttribute) ?? "" }
    public var subrole: String { string(kAXSubroleAttribute) ?? "" }
    public var title: String { string(kAXTitleAttribute) ?? "" }
    public var identifier: String { string(kAXIdentifierAttribute) ?? "" }
    public var label: String { string(kAXDescriptionAttribute) ?? "" }
    public var value: String? { string(kAXValueAttribute) }
    public var enabled: Bool { (attr(kAXEnabledAttribute) as? Bool) ?? true }
    public var pid: pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(element, &p)
        return p
    }

    public var children: [AXNode] {
        guard let arr = attr(kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        return arr.map(AXNode.init)
    }

    public var parent: AXNode? {
        guard let v = attr(kAXParentAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXNode(v as! AXUIElement)
    }

    public var focused: AXNode? {
        guard let v = attr(kAXFocusedUIElementAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXNode(v as! AXUIElement)
    }

    public var windows: [AXNode] {
        guard let arr = attr(kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        return arr.map(AXNode.init)
    }

    func node(_ name: String) -> AXNode? {
        guard let v = attr(name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXNode(v as! AXUIElement)
    }

    /// Every window we can reach. `AXWindows` can come back empty (for example
    /// while the app's windows sit on another Space), so also try the main and
    /// focused window, the focused element's window, and window children.
    public var allWindows: [AXNode] {
        var out = windows
        let extra = [node(kAXMainWindowAttribute), node(kAXFocusedWindowAttribute), focused?.node(kAXWindowAttribute),
                     focused.flatMap { $0.role == "AXWindow" ? $0 : nil }]
        for case let w? in extra where !out.contains(where: { CFEqual($0.element, w.element) }) { out.append(w) }
        for c in children where c.role == "AXWindow" && !out.contains(where: { CFEqual($0.element, c.element) }) { out.append(c) }
        return out
    }

    /// Frame in Quartz global points (top-left origin).
    public var frame: CGRect? { Self.rect(attr(kAXPositionAttribute), attr(kAXSizeAttribute)) }

    static func rect(_ position: CFTypeRef?, _ size: CFTypeRef?) -> CGRect? {
        guard let p = position, let s = size else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    public var actions: [String] {
        guard !offLimits else { return [] }
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let arr = names as? [String] else { return [] }
        return arr
    }

    public func isSettable(_ name: String) -> Bool {
        guard !offLimits else { return false }
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }

    @discardableResult
    public func perform(_ action: String) -> Bool {
        !offLimits && AXUIElementPerformAction(element, action as CFString) == .success
    }

    @discardableResult
    public func set(_ name: String, _ value: CFTypeRef) -> Bool {
        !offLimits && AXUIElementSetAttributeValue(element, name as CFString, value) == .success
    }

    /// Hit test. On an application element the app itself answers, so this
    /// works even when other windows cover the point.
    public func element(at point: CGPoint) -> AXNode? {
        guard !offLimits else { return nil }
        var out: AXUIElement?
        guard AXUIElementCopyElementAtPosition(element, Float(point.x), Float(point.y), &out) == .success, let e = out else {
            return nil
        }
        return AXNode(e)
    }

    /// Hit test with a fallback: when the app does not answer the hit test
    /// (seen right after launch), walk its windows for the smallest element
    /// whose frame holds the point.
    public func elementOrDeepest(at p: CGPoint) -> AXNode? {
        // Inactive apps can answer with an element that does not hold the point
        // (often their menu bar); ignore such hits.
        let hit = element(at: p).flatMap { h -> AXNode? in
            guard h.role != "AXApplication" else { return h }
            return (h.frame?.contains(p) ?? false) ? h : nil
        }
        // A hit on a leaf is final; a hit on a container (window, group) is
        // refined by walking down, because some apps answer coarse hit tests
        // when their window is not on the current Space.
        let containers: Set<String> = ["AXApplication", "AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup", "AXLayoutArea"]
        if let h = hit, !containers.contains(h.role) { return h }
        var best: (AXNode, CGFloat)?
        let roots = hit.map { $0.role == "AXApplication" ? allWindows : [$0] } ?? allWindows
        var stack = roots.filter { $0.frame?.contains(p) ?? false }
        var seen = 0
        while let n = stack.popLast(), seen < 3000 {
            seen += 1
            guard let f = n.frame, f.contains(p) else { continue }
            let area = f.width * f.height
            if best == nil || area <= best!.1 { best = (n, area) }
            stack.append(contentsOf: n.children)
        }
        return best?.0
    }

    /// Depth-first search, bounded so a huge tree cannot stall the executor.
    public func first(maxNodes: Int = 4000, where match: (AXNode) -> Bool) -> AXNode? {
        var stack = [self]
        var seen = 0
        while let n = stack.popLast(), seen < maxNodes {
            seen += 1
            if match(n) { return n }
            stack.append(contentsOf: n.children.reversed())
        }
        return nil
    }

    public static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    public static let pressRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
        "AXLink", "AXDisclosureTriangle", "AXMenuBarItem", "AXTab",
    ]

    /// Controls that hold a value keys change: a slider, and a stepper or one
    /// part of a date (its day, its month).
    public static let valueRoles: Set<String> = ["AXSlider", "AXIncrementor"]

    public var isText: Bool { Self.textRoles.contains(role) }
    public var isPressable: Bool { Self.pressRoles.contains(role) || actions.contains(kAXPressAction) && role != "AXWindow" }

    /// A password field (NSSecureTextField reports role AXTextField with
    /// subrole AXSecureTextField). Its value is never read back or reported.
    public var isSecure: Bool { AXSearch.isSecure(role: role, subrole: subrole) }

    public var summary: [String: String] {
        var d = ["role": role]
        if !title.isEmpty { d["title"] = title }
        if !identifier.isEmpty { d["id"] = identifier }
        if !label.isEmpty { d["label"] = label }
        if !isSecure, let v = value, !v.isEmpty { d["value"] = String(v.prefix(200)) }
        return d
    }

    public var description: String {
        let name = [title, label, identifier].first(where: { !$0.isEmpty }) ?? ""
        return "\(role)\(name.isEmpty ? "" : " '\(name)'")\(value.map { " value='\($0.prefix(60))'" } ?? "")"
    }
}

public enum AXPermission {
    public static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt only when `prompt` is true.
    public static func check(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    /// How long one Accessibility question to a busy app may take. The system's
    /// own limit is 6 s, and one command asks several: an app that hung kept a
    /// command, and the stop after it, waiting past the brain's 30 s.
    static let patience: Float = 1.5
    /// Every element without a limit of its own gets this one.
    static func limitWaits() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), patience) }
}

/// Finding running apps by name or bundle id.
public enum Apps {
    public static func find(_ nameOrBundle: String) -> NSRunningApplication? {
        let q = nameOrBundle.lowercased()
        let apps = NSWorkspace.shared.runningApplications
        return apps.first { $0.bundleIdentifier?.lowercased() == q }
            ?? apps.first { $0.localizedName?.lowercased() == q }
            ?? apps.first { $0.executableURL?.lastPathComponent.lowercased() == q }
    }

    public static var frontmost: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    /// The app that owns the on-screen window under a global point.
    public static func pidAt(_ p: CGPoint, excluding: Set<pid_t> = []) -> pid_t? {
        topWindow(windowRows(), at: p, front: frontmost?.processIdentifier, excluding: excluding)?.pid
    }

    /// Every on-screen window, front to back (CGWindowListCopyWindowInfo).
    static func windowRows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    /// The window a click at `p` is meant for: an ordinary window (layer 0),
    /// or a raised one of the app in front (its open menu, popover or panel),
    /// which can hang over another app's window. Raised windows of other apps
    /// do not count: the Dock's and many overlays cover the whole screen and
    /// let clicks through. `lists`: the front app's lists of suggestions count too.
    static func topWindow(_ rows: [[String: Any]], at p: CGPoint, front: pid_t?, excluding: Set<pid_t> = [],
                          lists: Bool = true) -> (pid: pid_t, bounds: CGRect)? {
        for w in rows {
            guard let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, !excluding.contains(pid),
                  let b = bounds(w), b.contains(p),
                  layer == 0 || (pid == front && ((1...popUpMenuLayer).contains(layer) || (lists && isList(layer: layer, b)))) else { continue }
            if layer != 0, let a = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, a <= 0 { continue }
            return (pid, b)
        }
        return nil
    }

    /// kCGPopUpMenuWindowLevel: menus, the highest level an app's own controls use.
    static let popUpMenuLayer = 101

    /// A browser hangs its suggestions (saved addresses, a field's own list)
    /// far above menus, at 999 in Chrome, so that no page can cover them. What
    /// an app puts that high over the whole screen lets clicks through; a list
    /// is small.
    static func isList(layer: Int, _ b: CGRect) -> Bool {
        (popUpMenuLayer + 1...999).contains(layer) && b.width * b.height <= 500_000
    }

    /// The numbers of the lists of suggestions on screen (of one app, at a point).
    static func lists(_ rows: [[String: Any]], of pid: pid_t? = nil, at p: CGPoint? = nil) -> Set<Int> {
        Set(rows.compactMap { w in
            guard let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue, let b = bounds(w), isList(layer: layer, b),
                  pid == nil || (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid, p.map(b.contains) ?? true,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { return nil }
            return (w[kCGWindowNumber as String] as? NSNumber)?.intValue
        })
    }

    /// An app has a menu on screen. One that fades out still counts: until it
    /// is gone it lies over the page and takes the clicks that land on it.
    static func menuOpen(_ rows: [[String: Any]], of pid: pid_t) -> Bool {
        rows.contains { w in
            (w[kCGWindowLayer as String] as? NSNumber)?.intValue == popUpMenuLayer
                && (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                && ((w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0.02
        }
    }

    /// The top window at `p` is a small one of the app's own, over the window
    /// the element sits in (`home`): the suggestions a browser hangs below a
    /// field. A hit test still finds the page's button beneath it, but a click
    /// there picks a suggestion.
    static func popupCovers(_ rows: [[String: Any]], of pid: pid_t, at p: CGPoint, home: () -> CGRect?) -> Bool {
        guard let top = topWindow(rows, at: p, front: pid), top.pid == pid, let home = home(), home.contains(p) else { return false }
        return top.bounds.width * top.bounds.height < home.width * home.height * 0.6
    }

    static func bounds(_ row: [String: Any]) -> CGRect? {
        guard let b = row[kCGWindowBounds as String] as? [String: Any] else { return nil }
        func n(_ k: String) -> CGFloat { CGFloat((b[k] as? NSNumber)?.doubleValue ?? 0) }
        return CGRect(x: n("X"), y: n("Y"), width: n("Width"), height: n("Height"))
    }

    /// The Dock's element under a point: an icon, or the bar between icons.
    /// The Dock's window covers the whole screen, so only Accessibility can
    /// tell a Dock icon from the app window beside it. Only the Dock is asked:
    /// a system-wide hit test finds Mino's own pill when that is there.
    static func dockElement(at p: CGPoint) -> AXNode? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier,
              let hit = AXNode.application(pid: dock).element(at: p), hit.role != "AXApplication" else { return nil }
        return hit
    }
}
