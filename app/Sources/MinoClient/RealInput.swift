import AppKit
import ApplicationServices
import Foundation
import MinoCore

/// Drive mode the way a person does it: the window comes to the front, the
/// pointer goes to the control and clicks it, and text is typed only once the
/// field has the caret.
extension Executor {
    /// The element a hit test finds is the one the command names: itself, or
    /// something inside it that is not a control of its own (an icon, a label).
    /// Anything else there (another button, a layer on top) would take the
    /// click instead.
    static func hits(_ node: AXNode, _ hit: AXNode?) -> Bool {
        var at = hit
        for _ in 0..<8 {
            guard let n = at else { return false }
            if CFEqual(n.element, node.element) { return true }
            if n.isText || AXNode.pressRoles.contains(n.role) { return false }
            at = n.parent
        }
        return false
    }

    /// The text field under a point; a label or an icon inside one counts.
    static func textField(from hit: AXNode?) -> AXNode? {
        var at = hit
        for _ in 0..<4 {
            guard let n = at else { return nil }
            if n.isText { return n }
            if AXNode.pressRoles.contains(n.role) { return nil }
            at = n.parent
        }
        return nil
    }

    /// The field has the caret. nil: the app does not say what has focus. Web
    /// pages can report a part of the field, or the box around it, so a text
    /// element that shares the field's place counts.
    static func hasCaret(_ field: AXNode) -> Bool? {
        guard let f = AXNode.application(pid: field.pid).focused else { return nil }
        if CFEqual(f.element, field.element) { return true }
        guard f.isText, let a = f.frame, let b = field.frame else { return false }
        return a.contains(CGPoint(x: b.midX, y: b.midY)) || b.contains(CGPoint(x: a.midX, y: a.midY))
    }

    /// Focus went to another text box than it was in: a search field that opens
    /// a bigger one over itself. Typing belongs there, so it is left alone.
    static func movedToText(_ pid: pid_t, from before: AXNode?) -> Bool {
        guard let now = AXNode.application(pid: pid).focused, now.isText else { return false }
        return before.map { !CFEqual($0.element, now.element) } ?? true
    }

    /// `check` until it says yes, at most `wait` seconds. A stop ends it.
    func poll(_ wait: Double, _ check: () -> Bool?) -> Bool? {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            let now = check()
            if now == true || interrupted { return now }
            if !(Date() < deadline) { return now }  // `<` only: see #1167
            usleep(20_000)
        }
    }

    /// Bring an app, and the window under the point, to the front. A click on
    /// a window behind mostly just raises it: the button under the pointer
    /// never hears of it, and keys go on to the app that was in front.
    @discardableResult
    func bringForward(_ pid: pid_t, at p: CGPoint?) -> Bool {
        if let p { raiseWindow(pid, p) }
        if frontmostPID() == pid { return true }
        activateApp(pid)
        return waitFrontmost(pid)
    }

    /// Before a real click at `p`: the app that owns the window there, now in
    /// front. nil: nothing to bring forward (the Dock, the menu bar, the
    /// desktop).
    func frontBeforeClick(_ p: CGPoint) -> pid_t? {
        guard dockClick(p, false) == .notDock, let owner = windowOwner(p), owner != ownPID, isRegularApp(owner) else { return nil }
        bringForward(owner, at: p)
        return owner
    }

    /// After a real click: the clicked app is in front (unless the click
    /// opened another one), and the text field it hit (`field`, found before
    /// the click) has the caret.
    func settleClick(_ field: AXNode?, owner: pid_t, frontBefore: pid_t?, focusBefore: AXNode?) -> [String: String] {
        if frontmostPID() == frontBefore, frontBefore != owner, !waitFrontmost(owner), frontmostPID() == frontBefore {
            bringForward(owner, at: nil)
        }
        guard let field, frontmostPID() == owner else { return [:] }
        let caret = landCaret(has: { Self.movedToText(owner, from: focusBefore) ? true : Self.hasCaret(field) },
                              focus: { field.set(kAXFocusedAttribute, kCFBooleanTrue) })
        if caret != false { lastFocused = field }
        return caret.map { ["focused": String($0)] } ?? [:]
    }

    /// Wait for the caret after a click; when the click did not place it, ask
    /// the field for it through Accessibility. nil: the app does not say.
    func landCaret(has: () -> Bool?, focus: () -> Bool) -> Bool? {
        let clicked = poll(caretWait, has)
        if clicked == true || interrupted { return clicked }
        guard focus() else { return clicked }
        return poll(caretWait, has)
    }

    /// Keys in Drive go to the app in front. When that is Mino itself (its
    /// settings were open), the app last clicked comes forward first. False:
    /// there is none, so nothing may be typed.
    func leaveOwnWindows() -> Bool {
        guard frontmostPID() == ownPID else { return true }
        guard let next = clickedPID ?? appBehind() else { return false }
        return bringForward(next, at: nil)
    }

    /// What `type #N` needs to know about its field. Replaceable in tests.
    struct RealField {
        var front: () -> Bool
        var hasCaret: () -> Bool?
        /// A real click on the field; nil when a hit test does not find the
        /// field at its centre.
        var click: (() -> ExecOutcome)?
        var focus: () -> Bool
        /// The app comes to the front.
        var bringForward: () -> Bool
        /// After a click in the middle of old text, the caret goes to its end.
        var caretToEnd: () -> Void = {}
        var value: () -> String? = { nil }
        var insert: () -> ExecOutcome? = { nil }
    }

    static let focusFailed = ExecOutcome(ok: false, error: "focus_failed", via: "none",
                                         observed: ["detail": "the field did not take the keyboard; nothing was typed"])

    /// `type #N "..."` in Drive: click the field, check it has the caret, then
    /// type key by key. `axOnly` (the brain's fast path) never falls back to a
    /// click on something it could not check.
    func typeLikeAPerson(_ text: String, into f: RealField, axOnly: Bool, clickCenter: () -> ExecOutcome) -> ExecOutcome {
        // Already there (a Cmd+A just before selected its text): a click would
        // drop the selection.
        if !(f.front() && f.hasCaret() == true) {
            if let click = f.click {
                let c = click()
                guard c.ok else { return c }
            } else if !(f.bringForward() && f.focus()) {
                if axOnly { return Self.axFocusFailed }
                let c = clickCenter()
                guard c.ok else { return c }
            }
            guard f.front() || f.bringForward() else { return axOnly ? Self.axFocusFailed : Self.focusFailed }
            guard landCaret(has: f.hasCaret, focus: f.focus) != false else {
                return axOnly ? Self.axFocusFailed : Self.focusFailed
            }
            f.caretToEnd()
        }
        let before = f.value()
        let out = execute(.type(text: text), mapping: nil)
        guard out.ok, !text.isEmpty, let before else { return out }
        // Some fields swallow posted keys. Only when nothing at all arrived is
        // the text put in through Accessibility instead: never twice.
        if poll(0.4, { f.value() != before }) == false, !interrupted, let put = f.insert() { return put }
        return out
    }

    /// `press`, `focus` and `type #N` in Drive: real clicks and real keys.
    /// Accessibility does the job only where a click would land on something
    /// else than the element.
    func driveElement(_ cmd: Command, node: AXNode, pid: pid_t, center: CGPoint?, mapping: Mapping?, axOnly: Bool) -> ExecOutcome {
        let app = AXNode.application(pid: pid)
        let t = clock.now()
        func failed(_ why: String) -> ExecOutcome { ExecOutcome(ok: false, error: why, via: "none", cursor: center) }
        func clickCenter() -> ExecOutcome {
            guard let p = center, let m = mapping, let shot = m.toShot(Double(p.x), Double(p.y)) else { return failed("no_frame_mapping") }
            var out = execute(.click(x: shot.x, y: shot.y, button: .left, count: 1), mapping: m)
            if out.ok { out.observed.merge(node.summary) { a, _ in a } }
            return out
        }
        let onTop = mapping != nil && center.map { Self.hits(node, app.element(at: $0)) } ?? false
        let click: (() -> ExecOutcome)? = onTop ? clickCenter : nil
        func focus() -> Bool {
            guard node.set(kAXFocusedAttribute, kCFBooleanTrue) else { return false }
            lastFocused = node
            return true
        }
        func done(_ via: String) -> ExecOutcome { ExecOutcome(ok: true, via: via, postedAt: t, observed: node.summary, cursor: center) }

        switch cmd {
        case .typeElement(_, let text):
            // An editor may not report its text (it would read as unchanged):
            // only single-line fields are read back.
            let readable = node.role != "AXTextArea" && !node.isSecure
            let before = app.focused
            let field = RealField(
                front: { self.frontmostPID() == pid },
                hasCaret: { Self.movedToText(pid, from: before) ? true : Self.hasCaret(node) }, click: click, focus: focus,
                bringForward: { self.bringForward(pid, at: center) },
                caretToEnd: { if Self.hasCaret(node) == true { Self.caretToEnd(node) } },
                value: { readable && Self.hasCaret(node) == true ? node.value : nil },
                insert: { self.axType(text, app: app, planned: []) })
            var out = typeLikeAPerson(text, into: field, axOnly: axOnly, clickCenter: clickCenter)
            if out.ok { out.cursor = center }
            return out
        case .pressElement, .focusElement:
            let press = { if case .pressElement = cmd { return true } else { return false } }()
            if node.isText {
                if let click { return click() }
                if bringForward(pid, at: center), focus() { return done("ax-focus") }
            } else if press {
                // A menu's own items answer Accessibility; the menu may have
                // moved under the pointer by the time it gets there.
                let menu = node.role == "AXMenuItem" || node.role == "AXMenuBarItem"
                if !menu, let click { return click() }
                if !menu { bringForward(pid, at: center) }
                if node.actions.contains(kAXPressAction), node.perform(kAXPressAction) { return done("ax-press") }
            } else if bringForward(pid, at: center), focus() {
                return done("ax-focus")
            }
            return axOnly ? Self.axFocusFailed : clickCenter()
        default:
            return failed("bad_command: not an element command")
        }
    }

    /// The caret after the last character, unless the click selected the text
    /// (typing then replaces it, as in an address bar).
    static func caretToEnd(_ node: AXNode) {
        guard !node.isSecure, let raw = node.attr(kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return }
        var r = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &r), r.length == 0, let n = node.value?.utf16.count, r.location < n else { return }
        var end = CFRange(location: n, length: 0)
        if let v = AXValueCreate(.cfRange, &end) { node.set(kAXSelectedTextRangeAttribute, v) }
    }

    /// Raise the window under a point when its app has another one in front.
    static func raiseWindow(_ pid: pid_t, _ p: CGPoint) {
        guard let w = AXNode.application(pid: pid).element(at: p)?.node(kAXWindowAttribute), w.subrole == kAXStandardWindowSubrole,
              (w.attr(kAXMainAttribute) as? Bool) == false else { return }
        w.perform(kAXRaiseAction)
        w.set(kAXMainAttribute, kCFBooleanTrue)
    }

    /// Bring a running app forward. From macOS 14 an app in the background
    /// may not activate another one; Accessibility may.
    static func activate(_ pid: pid_t) {
        AXNode.application(pid: pid).set(kAXFrontmostAttribute, kCFBooleanTrue)
        DispatchQueue.main.async {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isActive else { return }
            app.activate(options: [])
        }
    }
}
