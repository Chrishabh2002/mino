import AppKit
import MinoCore

/// What the user sees of a step: where the companion goes for it, and the few
/// words on the pill. Clicks name their place themselves. A key, typed text
/// and an app that opens do not, so without this Mino seems to do nothing
/// while it types or presses ⌘T.
enum StepView {
    enum Spot: Equatable {
        case focus  // the field the keys go to
        case windowTop  // tabs, the address bar, the close button
        case display
    }

    /// nil: the step has its own point, or shows nothing.
    static func spot(_ c: Command) -> Spot? {
        switch c {
        case .type: return .focus
        case .press(let keys):
            let flags = Shortcut.modifiers(fromFlags: Keys.flags(for: keys))
            return flags.contains(.cmd) || flags.contains(.control) ? .windowTop : .focus
        case .open: return .display
        default: return nil
        }
    }

    /// Global point for the tip, or nil when there is nothing to show it at.
    /// The body hangs below and right of its tip, so in a field it lands under
    /// the text, not on it.
    static func point(_ spot: Spot, focus: CGRect?, window: CGRect?, display: CGRect?) -> CGPoint? {
        let inset = 12.0
        func inside(_ p: CGPoint) -> CGPoint {
            guard let d = display?.insetBy(dx: inset, dy: inset), !d.isNull else { return p }
            return CGPoint(x: min(max(p.x, d.minX), d.maxX), y: min(max(p.y, d.minY), d.maxY))
        }
        func usable(_ r: CGRect?) -> CGRect? { r.flatMap { $0.width > 4 && $0.height > 4 ? $0 : nil } }
        switch spot {
        case .focus:
            if let f = usable(focus), window.map({ $0.intersects(f) }) ?? true {
                let line = f.height <= 60
                return inside(CGPoint(x: f.minX + f.width * (line ? 0.8 : 0.7), y: line ? f.maxY + 2 : f.minY + f.height * 0.6))
            }
            return usable(window).map { inside(CGPoint(x: $0.midX, y: $0.midY)) }
        case .windowTop:
            return usable(window).map { inside(CGPoint(x: $0.midX, y: $0.minY + min(44, $0.height / 2))) }
        case .display:
            return display.map { CGPoint(x: $0.midX, y: $0.midY) }
        }
    }

    /// "Pressing ⌘T". `name`: the element's. `known`: the keys go to a field
    /// that is not a password, so its text may show.
    static func caption(_ c: Command, name: String? = nil, known: Bool = false) -> String? {
        func on(_ verb: String) -> String {
            let n = CompanionNotice.fit(name ?? "", limit: 24)
            return n.isEmpty ? verb : "\(verb) “\(n)”"
        }
        func typing(_ text: String) -> String {
            let t = CompanionNotice.fit(text, limit: 26)
            return known && !t.isEmpty ? "Typing “\(t)”" : "Typing"
        }
        switch c {
        case .click(_, _, let button, let count):
            return on(button == .right ? "Right-clicking" : count > 1 ? "Double-clicking" : "Clicking")
        case .double: return "Double-clicking"
        case .pressElement, .focusElement: return on("Clicking")
        case .drag: return "Dragging"
        case .scroll: return "Scrolling"
        case .type(let t), .typeElement(_, let t): return typing(t)
        case .press(let keys): return "Pressing \(symbols(keys))"
        case .open(let target): return "Opening \(opened(target))"
        case .copyRegion: return "Copying"
        default: return nil
        }
    }

    static func symbols(_ keys: [String]) -> String {
        let mods = Shortcut.modifiers(fromFlags: Keys.flags(for: keys)).sorted().map(\.symbol).joined()
        return mods + keys.filter { !Keys.isModifier($0) }.map { k in Keys.codes[k].map(Shortcut.keyName) ?? k.uppercased() }.joined()
    }

    /// An app's name, a site's host, a folder's name.
    static func opened(_ target: String) -> String {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = URL(string: t), let host = u.host, u.scheme?.hasPrefix("http") == true {
            return CompanionNotice.fit(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host, limit: 28)
        }
        return CompanionNotice.fit(t.split(separator: "/").last.map(String.init) ?? t, limit: 28)
    }

    /// What a step's app shows: the focused field (its frame only, and whether
    /// it is a password field) and its front window. Off the main thread: an
    /// app that hangs answers late.
    struct Place {
        var focus: CGRect?
        var secure = true  // until the field is known not to be one
        var window: CGRect?
    }

    static func look(pid: pid_t, focus: Bool) -> Place {
        var p = Place()
        p.window = ScreenCapturer.windowBounds(pid: pid).first.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) }
        guard focus, AXPermission.trusted else { return p }
        let root = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(root.element, 0.1)
        guard let f = root.focused else { return p }
        AXUIElementSetMessagingTimeout(f.element, 0.1)
        let role = f.role
        p.focus = f.frame
        p.secure = role.isEmpty || ElementContext.isSecure(role: role, subrole: f.subrole)
        return p
    }
}

extension ClientSession {
    /// The process keys go to now, without waiting for an app that still opens.
    var stepPID: pid_t? {
        if let t = config.targetApp { return capturer?.bound?.pid ?? Apps.find(t)?.processIdentifier }
        if config.mode != .drive, let last = executor.lastPID { return last }
        guard let f = Apps.frontmost?.processIdentifier, f != getpid() else { return nil }
        return f
    }

    /// Take the companion to a step that names no point, while the step runs.
    func showStep(_ c: Command, ticket: UUID) {
        guard let o = overlay, config.flyToTargets, let spot = StepView.spot(c) else { return }
        visit(spot, when: { [weak self] in self?.isCurrent(ticket) ?? false }) { [weak o] p, place in
            o?.model.visit(p)
            if case .type = c, !place.secure, let text = StepView.caption(c, known: true) { o?.model.doing(text) }
        }
    }

    /// The question is about the front window (⌘W, Return): ask next to it.
    func showQuestion(_ id: String) {
        guard let o = overlay, config.flyToTargets, !o.model.previewing else { return }
        visit(.windowTop, when: { [weak self, weak o] in self?.openQuestion == id && o?.model.previewing == false }) { [weak o] p, _ in
            o?.model.preview(to: p)
        }
    }

    private func visit(_ spot: StepView.Spot, when current: @escaping () -> Bool,
                       _ go: @escaping (CGPoint, StepView.Place) -> Void) {
        let displays = Displays.all(), look = stepLook, pointer = Displays.pointer
        func land(_ place: StepView.Place) {
            let near = place.window.map { CGPoint(x: $0.midX, y: $0.midY) } ?? pointer
            let display = OverlayGeometry.display(for: near, in: displays).map(OverlayGeometry.frame(of:))
            guard current(), let p = StepView.point(spot, focus: place.focus, window: place.window, display: display) else { return }
            go(p, place)
        }
        if spot == .display { return land(.init()) }
        guard let pid = stepPID else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let place = look(pid, spot == .focus)
            DispatchQueue.main.async { land(place) }
        }
    }
}
