import AVFoundation
import AppKit
import MinoCore

extension AXNode: ContextNode {}

/// Answers `ax.query`: the actionable elements of the target app (or, only
/// in a session without a target, the frontmost app) with their frames in
/// screenshot pixels. The brain matches spoken targets ("the search field",
/// "the second result") against these before it pays for a grounding model.
public enum AXSearch {
    static let roles: Set<String> = AXNode.textRoles.union(AXNode.pressRoles).union(AXNode.valueRoles).union([
        "AXStaticText", "AXCell", "AXRow", "AXImage", "AXLink", "AXDisclosureTriangle",
    ])

    /// The app AX may read. With a target set, only that target: the process
    /// instance the capture is bound to (pid plus start time) when there is
    /// one, else the target by name, bundle id or pid; nil when it is not
    /// running. Never another app then, not even the frontmost one. Only a
    /// session without a target falls back to the frontmost app.
    public static func app(target: String?, bound: ProcessIdentity? = nil) -> NSRunningApplication? {
        if let t = target {
            if let b = bound {
                guard ProcessIdentity.stillBound(b, current: ProcessIdentity.of(b.pid)) else { return nil }
                return NSRunningApplication(processIdentifier: b.pid)
            }
            return ScreenCapturer.targetProcess(t)
        }
        let own = ProcessInfo.processInfo.processIdentifier
        if let f = Apps.frontmost, f.processIdentifier != own { return f }
        return nil
    }

    /// The app whose controls the screen shows. While the user types a request
    /// into Mino's own box, Mino is the app in front; the request is about the
    /// app under it, which has the front again once the box closes. Without
    /// this the first turn of every typed request got an empty list and aimed
    /// by eye. A session with a target still reads that target only.
    static func shownApp(target: String?, bound: ProcessIdentity? = nil) -> NSRunningApplication? {
        if let a = app(target: target, bound: bound) { return a }
        let own = ProcessInfo.processInfo.processIdentifier
        guard target == nil, Apps.frontmost?.processIdentifier == own, let pid = under(own, Apps.windowRows()) else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    /// The app of the front ordinary window that is not `own`'s.
    static func under(_ own: pid_t, _ rows: [[String: Any]]) -> pid_t? {
        for w in rows where (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 {
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != own, let b = Apps.bounds(w),
                  b.width >= 80, b.height >= 80, (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { continue }
            return pid
        }
        return nil
    }

    /// Password fields (NSSecureTextField reports role AXTextField with
    /// subrole AXSecureTextField) are never listed, so their values never leave.
    public static func isSecure(role: String, subrole: String) -> Bool {
        ElementContext.isSecure(role: role, subrole: subrole)
    }

    /// The role the brain sees. A search field is a text field with subrole
    /// AXSearchField and is reported as AXSearchField: the safety gate lets
    /// Return there search without asking, and never trusts a field's label
    /// for that ("Email address" is a form field).
    public static func reportedRole(role: String, subrole: String) -> String {
        role == "AXTextField" && subrole == "AXSearchField" ? "AXSearchField" : role
    }

    /// `visibleOnly` (the whole screen is shared): leave out what another
    /// window covers. Live clicks at the middle of what it finds here, and a
    /// button in a window behind sent that click to the window on top of it.
    public static func elements(of a: NSRunningApplication?, mapping: Mapping?, limit: Int = 300, maxNodes: Int = 4000,
                                visibleOnly: Bool = false) -> (String?, [AXElementInfo]) {
        guard visibleOnly, let pid = a?.processIdentifier else {
            let (name, found, _) = collect(of: a, mapping: mapping, limit: limit, maxNodes: maxNodes)
            return (name, found.map(\.info))
        }
        let sight = WindowSight(pid: pid, rows: Apps.windowRows())
        let (name, found, _) = collect(of: a, mapping: mapping, limit: limit * 3, maxNodes: maxNodes, sight: sight)
        return (name, found.filter { sight.shows($0) }.prefix(limit).map(\.info))
    }

    /// One listed element: its AX handle, what the brain is told, what it is
    /// checked against before acting, and the window it is in (nil inside an
    /// open menu, popover, sheet or dialog).
    struct Found {
        let node: AXNode
        let info: AXElementInfo
        let snapshot: ElementSnapshot
        let window: CGRect?
    }

    static let shape = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute,
                        kAXSizeAttribute, kAXChildrenAttribute]
    static let details = [kAXIdentifierAttribute, "AXPlaceholderValue", kAXHelpAttribute, kAXValueAttribute, kAXEnabledAttribute]

    /// The walk behind `elements` and the element table (`ElementReader`).
    /// With `sight` (the whole screen is shared) windows nobody can see are
    /// not walked: a browser with ten windows open has thousands of controls
    /// behind the one in front. `noPassword`: the walk reached every node, and
    /// none was a password field.
    static func collect(of a: NSRunningApplication?, mapping: Mapping?, limit: Int, maxNodes: Int, sight: WindowSight? = nil)
        -> (name: String?, found: [Found], noPassword: Bool) {
        guard let a, let m = mapping else { return (nil, [], false) }
        let root = AXNode.application(pid: a.processIdentifier)
        var out: [Found] = []
        var windows = root.allWindows.map { ($0, $0.frame) }
        if let sight {
            // Keys go to the focused window, so it is always read (a password
            // field in it counts), and it is the front one of two that lie
            // exactly on each other.
            let focused = root.node(kAXFocusedWindowAttribute)
            if let i = windows.firstIndex(where: { w in focused.map { CFEqual($0.element, w.0.element) } ?? false }) {
                windows.insert(windows.remove(at: i), at: 0)
            }
            let show = sight.showing(windows.map(\.1))
            windows = windows.indices.filter { show[$0] || ($0 == 0 && focused != nil) }.map { windows[$0] }
        }
        // Open menus, popovers, sheets and dialogs are walked first, so the
        // node and element caps never cut them for controls behind them.
        // Only this app's tree: the same root, the same secure-field rule.
        let transient = transientRoots(root, windows: windows.map(\.0))
        // Each node with the nearest named ancestor and the dialog text it
        // inherits (ElementContext), for the brain's safety gate, and the
        // open container it sits in (`layer`).
        // `entry` is true only for an open container's own entry.
        // Windows are listed front to back and the stack is read from its end:
        // reversed, so the front window is walked first and the caps never
        // leave it out for one behind it.
        typealias Step = (node: AXNode, ancestor: String, dialog: String, layer: String?, window: CGRect?, entry: Bool)
        var stack: [Step] = windows.reversed().map { ($0.0, "", "", nil, $0.1, false) }
        // An open container starts with the dialog text of the dialog it sits
        // in (a popover in a "Delete account?" dialog window), as it would
        // have had walked from its window: the gate reads it.
        stack += transient.reversed().map { ($0.node, "", ElementContext.inheritedDialogText($0.node), $0.layer, nil, true) }
        var seen = 0, password = false
        while seen < maxNodes, out.count < limit, let step = stack.popLast() {
            seen += 1
            let n = step.node, ancestor = step.ancestor
            // An open container is walked once, from its own entry: not again
            // from its window, nor from a dialog window it sits in (a popover
            // or sheet inside a dialog).
            if !step.entry, transient.contains(where: { CFEqual($0.node.element, n.element) }) { continue }
            let v = n.read(shape)
            let role = AXNode.text(v[0]) ?? "", subrole = AXNode.text(v[1]) ?? ""
            if isSecure(role: role, subrole: subrole) {  // and nothing under it; its value is never asked for
                password = true
                continue
            }
            let layer = ElementContext.layer(role: role, subrole: subrole) ?? step.layer
            let title = AXNode.text(v[2]) ?? "", label = AXNode.text(v[3]) ?? ""
            if roles.contains(role), let f = AXNode.rect(v[4], v[5]), f.width > 1, f.height > 1,
               let p0 = m.toShot(f.minX, f.minY), let p1 = m.toShot(min(f.maxX, m.display.x + m.display.widthPt - 0.5),
                                                                     min(f.maxY, m.display.y + m.display.heightPt - 0.5))
            {
                let d = n.read(details)
                let id = AXNode.text(d[0]) ?? "", placeholder = AXNode.text(d[1]) ?? ""
                let help = String((AXNode.text(d[2]) ?? "").prefix(ElementContext.nameLimit))
                let value = String((AXNode.text(d[3]) ?? "").prefix(120))
                let named = !(title.isEmpty && label.isEmpty && id.isEmpty && placeholder.isEmpty && value.isEmpty)
                if named || ElementContext.listsUnnamed(pressable: AXNode.pressRoles.contains(role), help: help, ancestor: ancestor) {
                    let unnamed = title.isEmpty && label.isEmpty && placeholder.isEmpty && help.isEmpty && id.isEmpty
                    let info = AXElementInfo(role: reportedRole(role: role, subrole: subrole), title: title.nilIfEmpty, label: label.nilIfEmpty,
                                             placeholder: placeholder.nilIfEmpty, id: id.nilIfEmpty, value: value.nilIfEmpty,
                                             x: p0.x, y: p0.y, w: max(1, p1.x - p0.x), h: max(1, p1.y - p0.y),
                                             help: help.nilIfEmpty, ancestor: unnamed ? ancestor.nilIfEmpty : nil,
                                             dialog: step.dialog.nilIfEmpty, layer: layer)
                    let snap = ElementSnapshot(role: role, name: ElementReader.name(title, label, placeholder, id), frame: ElementReader.numbers(f),
                                               enabled: d[4] as? Bool ?? true, pid: n.pid)
                    out.append(Found(node: n, info: info, snapshot: snap, window: layer == nil ? step.window : nil))
                }
            }
            // Text fields and buttons rarely hold more actionable children.
            if !AXNode.textRoles.contains(role), let children = v[6] as? [AXUIElement] {
                let own = title.isEmpty ? label : title
                let childAncestor = ElementContext.ancestor(role: role, ownName: own, inherited: ancestor)
                let childDialog = ElementContext.isDialog(role: role, subrole: subrole, title: own) ? dialogText(n, title: own) : step.dialog
                stack.append(contentsOf: children.reversed().map { (AXNode($0), childAncestor, childDialog, layer, step.window, false) })
            }
        }
        let whole = !windows.isEmpty && stack.isEmpty && seen < maxNodes && out.count < limit
        return (a.localizedName, out, whole && !password)
    }

    /// The app's open menus, popovers, sheets and dialogs, found cheaply
    /// (a few attribute reads, no tree walk): dialog windows, sheets and
    /// popovers directly in a window, menus and popovers hanging off the
    /// app (context and pop-up menus), the open menu of the menu bar, and
    /// the container the focused element sits in. Closed menus have no
    /// frame and are left out. Never another app: everything comes from `root`.
    static func transientRoots(_ root: AXNode, windows: [AXNode]) -> [(node: AXNode, layer: String)] {
        var out: [(node: AXNode, layer: String)] = []
        func add(_ n: AXNode) {
            guard let layer = ElementContext.layer(role: n.role, subrole: n.subrole) else { return }
            guard let f = n.frame, f.width > 1, f.height > 1 else { return }
            if out.contains(where: { CFEqual($0.node.element, n.element) }) { return }
            out.append((n, layer))
        }
        root.children.forEach(add)  // context and pop-up menus
        for w in windows {
            add(w)  // a dialog or alert window
            w.children.forEach(add)  // its sheet or popover
        }
        // An open menu bar menu hangs off its selected item.
        if let bar = root.node(kAXMenuBarAttribute) {
            for item in bar.children where (item.attr(kAXSelectedAttribute) as? Bool) == true { item.children.forEach(add) }
        }
        // Focus sits in what just opened (a menu item, a popover's field).
        var p = root.focused
        for _ in 0..<16 {
            guard let n = p else { break }
            let role = n.role
            if ElementContext.layer(role: role, subrole: n.subrole) != nil {
                add(n)
                break
            }
            if role == "AXApplication" || role == "AXWindow" { break }
            p = n.parent
        }
        return out
    }

    /// A dialog's title and the text in it (static texts, a bounded walk,
    /// never under a password field), for the gate: "Delete “Report 12”?
    /// This cannot be undone."
    static func dialogText(_ d: AXNode, title: String, maxNodes: Int = 80) -> String {
        ElementContext.dialogText(of: d, title: title, maxNodes: maxNodes)
    }

    /// The focused element of the app AX may read (`app(target:bound:)`):
    /// its role, name (title, description, placeholder, help, else its
    /// nearest named ancestor) and the dialog around it. Never a value.
    /// Call it off the main thread: an app that hangs answers late.
    public static func focus(of a: NSRunningApplication?) -> (role: String, title: String, context: String)? {
        guard let a else { return nil }
        let root = AXNode.application(pid: a.processIdentifier)
        AXUIElementSetMessagingTimeout(root.element, 0.1)
        guard let f = root.focused else { return nil }
        let role = isSecure(role: f.role, subrole: f.subrole) ? "AXSecureTextField" : reportedRole(role: f.role, subrole: f.subrole)
        var title = ElementContext.name(title: f.title, label: f.label, placeholder: f.string("AXPlaceholderValue") ?? "",
                                        help: f.string(kAXHelpAttribute) ?? "")
        var context = ""
        var p = f.parent
        var depth = 0
        while let n = p, depth < 12, n.role != "AXApplication" {
            depth += 1
            let own = n.title.isEmpty ? n.label : n.title
            if title.isEmpty, n.role != "AXWindow", !own.isEmpty { title = String(own.prefix(ElementContext.nameLimit)) }
            if context.isEmpty, ElementContext.isDialog(role: n.role, subrole: n.subrole, title: own) {
                context = dialogText(n, title: own)
            }
            if !title.isEmpty && !context.isEmpty { break }
            p = n.parent
        }
        return (role, title, context)
    }

    /// The app's on-screen window rectangles in frame pixels (the same
    /// rectangles the capture mask keeps), so the brain can check that a
    /// frame shows nothing outside them.
    public static func windowRects(of a: NSRunningApplication?, mapping: Mapping?) -> [[Int]] {
        guard let a, let m = mapping else { return [] }
        return CaptureSource.maskRects(windows: ScreenCapturer.windowBounds(pid: a.processIdentifier), mapping: m)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Plays the live agent's voice (PCM16 24 kHz mono chunks) as it streams in.
public final class VoicePlayer {
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    var started = false
    public var onLevel: ((Double) -> Void)?

    public init() {}

    public func play(_ pcm: Data) {
        let n = pcm.count / 2
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return }
        buf.frameLength = AVAudioFrameCount(n)
        var samples = [Int16](repeating: 0, count: n)
        _ = samples.withUnsafeMutableBytes { pcm.copyBytes(to: $0) }
        let dst = buf.floatChannelData![0]
        for i in 0..<n { dst[i] = Float(Int16(littleEndian: samples[i])) / 32768 }
        onLevel?(AudioLevel.level(samples))
        if !started {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
        // The engine stops by itself when the output changes: a Bluetooth
        // headset does that each time its microphone opens or closes.
        if !engine.isRunning {
            do { try engine.start() } catch { return }
            node.play()
            started = true
        }
        node.scheduleBuffer(buf)
    }

    /// Barge-in: drop whatever is still queued.
    public func flush() {
        guard started else { return }
        node.stop()
        if engine.isRunning { node.play() }  // playing in a stopped engine raises
    }

    public func stop() {
        guard started else { return }
        node.stop()
        engine.stop()
        started = false
    }
}
