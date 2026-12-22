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

    /// Text fields that report what they hold.
    static let lineRoles: Set<String> = ["AXTextField", "AXComboBox"]

    /// Wait until a field shows the text just typed. A page that redraws on
    /// every key is still busy with "Kavy" when the last key of "Kavya Singh"
    /// is out: the next picture and list would say so, and the model types it
    /// all over again. Over as soon as the text is there or, in a field that
    /// writes it its own way (a phone number), nothing changes any more.
    /// Returns when it was last seen unfinished: only a picture from after that
    /// shows the result. Nil: it was all there at once.
    /// `was`: what the field held before; it gets longer to change at all.
    @discardableResult
    func awaitText(_ text: String, was: String? = nil, _ value: () -> String?) -> Double? {
        guard !text.isEmpty, !text.contains(where: { $0.isNewline || $0 == "\t" }), var last = value() else { return nil }
        func plain(_ s: String) -> String { s.filter { !$0.isWhitespace } }
        let want = plain(text)
        // Old text may hold the new one: "Meera" typed over "Meera Iyer".
        func shows(_ s: String) -> Bool { s != was && plain(s).contains(want) }
        if shows(last) { return nil }
        var since = Date(), read = clock.now(), busy: Double?
        _ = poll(textWait) {
            let before = read
            read = clock.now()
            guard let now = value() else { return true }
            if now != last { (last, since, busy) = (now, Date(), before) }
            return shows(now) || Date().timeIntervalSince(since) > (now == was ? textStart : textQuiet)
        }
        return busy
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

    /// Commands that pick something in an open menu, or close it.
    static func choosesInMenu(_ cmd: Command) -> Bool {
        switch cmd {
        case .press(let keys): return keys.count == 1 && ["enter", "return", "esc", "escape", "space"].contains(keys[0].lowercased())
        case .type(let text): return text.hasSuffix("\n")
        case .click(_, _, .left, _): return true
        default: return false
        }
    }

    /// A menu blinks the chosen line and then fades, about 0.4 s in all
    /// (measured in Chrome), and takes clicks meanwhile: the next line of a
    /// batch (tick the box below the drop-down) was lost in it. A line that
    /// opened a submenu waits this out in vain, once.
    func letMenuClose(_ pid: pid_t) {
        if poll(menuWait, { !self.menuOpen(pid) }) == true { usleep(30_000) }
    }

    /// Close the list of suggestions over a point as a person does, with
    /// Escape: while it is open, the browser keeps that key for the list and
    /// the page never gets it. Accessibility cannot press what lies under it:
    /// Chrome's page buttons offer no press action, and a press sent anyway
    /// reports success and does nothing.
    func closeList(_ pid: pid_t, _ p: CGPoint) -> Bool {
        guard frontmostPID() == pid, !listsOver(pid, p).isEmpty, execute(.press(keys: ["escape"]), mapping: nil).ok else { return false }
        return poll(listWait) { self.listsOver(pid, p).isEmpty } == true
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
        /// A one-line field with text in it, none of it selected.
        var holdsOldText: () -> Bool = { false }
        var value: () -> String? = { nil }
        var insert: () -> ExecOutcome? = { nil }
    }

    static let focusFailed = ExecOutcome(ok: false, error: "focus_failed", via: "none",
                                         observed: ["detail": "the field did not take the keyboard; nothing was typed"])

    /// `type #N "..."` in Drive: click the field, check it has the caret, then
    /// type key by key. What a one-line field held is replaced: it was an old
    /// search, a suggestion that got picked, or the last attempt. `axOnly` (the brain's fast path) never falls back to a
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
        if f.holdsOldText() {
            let all = execute(.press(keys: ["cmd", "a"]), mapping: nil)
            guard all.ok else { return all }
            if text.isEmpty { return execute(.press(keys: ["delete"]), mapping: nil) }
        }
        var out = execute(.type(text: text), mapping: nil)
        // The same text again leaves the value as it was.
        guard out.ok, !text.isEmpty, let before, before != text else { return out }
        // Some fields swallow posted keys. Only when nothing at all arrived is
        // the text put in through Accessibility instead: never twice.
        let busy = awaitText(text, was: before, f.value)
        if f.value() == before, !interrupted, let put = f.insert() { return put }
        if let busy { out.postedAt = busy }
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
            let seen = listsSeen
            // A list over it now is in the way, unless it holds the element itself.
            listsSeen = popupOver(node, pid, p) ? [] : listsOver(pid, p)
            defer { listsSeen = seen }
            var out = execute(.click(x: shot.x, y: shot.y, button: .left, count: 1), mapping: m)
            if out.ok { out.observed.merge(node.summary) { a, _ in a } }
            return out
        }
        // A list of suggestions over the element would take the click. It is
        // closed first; over anything else, Accessibility does the job.
        if let p = center, popupOver(node, pid, p) { _ = closeList(pid, p) }
        let onTop = mapping != nil && center.map { Self.hits(node, app.element(at: $0)) && !popupOver(node, pid, $0) } ?? false
        let click: (() -> ExecOutcome)? = onTop ? clickCenter : nil
        func focus() -> Bool {
            guard node.set(kAXFocusedAttribute, kCFBooleanTrue) else { return false }
            lastFocused = node
            return true
        }
        func done(_ via: String) -> ExecOutcome { ExecOutcome(ok: true, via: via, postedAt: t, observed: node.summary, cursor: center) }

        switch cmd {
        case .typeElement(_, let text) where node.role == "AXSlider":
            guard let want = Self.number(text) else { return failed("bad_command: a slider takes a number") }
            guard bringForward(pid, at: center), focus() else { return Self.focusFailed }
            var out = slide(to: want, value: { node.value.flatMap(Self.number) }, front: { self.frontmostPID() == pid })
            if out.ok { out.cursor = center }
            return out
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
                holdsOldText: { Self.hasCaret(node) == true && Self.holdsOldText(node) },
                value: { readable && Self.hasCaret(node) == true ? node.value : nil },
                insert: { self.axType(text, app: app, planned: []) })
            var out = typeLikeAPerson(text, into: field, axOnly: axOnly, clickCenter: clickCenter)
            if out.ok { out.cursor = center }
            return out
        case .pressElement, .focusElement:
            let press = { if case .pressElement = cmd { return true } else { return false } }()
            // A click on a slider moves it to where the click lands: pressing
            // it gives it the keyboard and nothing else.
            if node.role == "AXSlider", bringForward(pid, at: center), focus() { return done("ax-focus") }
            if node.isText {
                if let click { return click() }
                if bringForward(pid, at: center), focus() { return done("ax-focus") }
            } else if press {
                // A menu's own items answer Accessibility; the menu may have
                // moved under the pointer by the time it gets there.
                let menu = node.role == "AXMenuItem" || node.role == "AXMenuBarItem"
                if !menu, let click { return click() }
                if !menu { bringForward(pid, at: center) }
                // Accessibility presses without the keys that are held: Cmd
                // and a link would open it in this tab, not in a new one.
                if menu || held.keys.isEmpty, node.actions.contains(kAXPressAction), node.perform(kAXPressAction) {
                    if menu { letMenuClose(pid) }
                    return done("ax-press")
                }
            } else if bringForward(pid, at: center), focus() {
                return done("ax-focus")
            }
            return axOnly ? Self.axFocusFailed : clickCenter()
        default:
            return failed("bad_command: not an element command")
        }
    }

    static func number(_ s: String) -> Double? {
        let d = s.trimmingCharacters(in: CharacterSet(charactersIn: " %"))
        guard let v = Double(d), v.isFinite else { return nil }
        return v
    }

    /// `type #N "7"` on a slider: its own arrow keys, read back after each
    /// try. The model counted the steps itself before, starting from where its
    /// click had thrown the slider. One key first shows how far a step goes;
    /// then the rest, and what is still off is put right.
    func slide(to want: Double, value: () -> Double?, front: () -> Bool) -> ExecOutcome {
        func failed(_ why: String, _ detail: String) -> ExecOutcome {
            ExecOutcome(ok: false, error: why, via: "none", observed: ["detail": detail])
        }
        guard var now = value() else { return failed("slider_unreadable", "the slider does not say its value") }
        var out = ExecOutcome(ok: true, via: "hid-events", postedAt: clock.now()), size: Double?, keys = 0
        // The value once it stands still, or the old one when nothing moves it.
        func settled(from old: Double) -> Double {
            _ = poll(0.4) { value() != old }
            var v = value() ?? old
            for _ in 0..<8 {
                usleep(30_000)
                let next = value() ?? v
                if next == v { break }
                v = next
            }
            return v
        }
        while keys < 200 {
            let off = want - now
            if abs(off) <= (size.map { $0 / 2 } ?? 0) + 1e-6 {
                out.observed = ["value": "\(now)"]
                return out
            }
            let n = min(200 - keys, max(1, Int(size.map { (abs(off) / $0).rounded() } ?? 1)))
            for _ in 0..<n {
                guard front(), !interrupted else { return failed("target_changed", "another app came to the front") }
                let r = execute(.press(keys: [off > 0 ? "right" : "left"]), mapping: nil)
                guard r.ok else { return r }
                out.postedAt = r.postedAt
            }
            keys += n
            let next = settled(from: now)
            guard next != now else { break }  // it does not move, or is at its end
            size = min(size ?? .infinity, abs(next - now) / Double(n))
            now = next
        }
        return failed("slider_off", "the slider stands at \(now), not at \(want)")
    }

    /// The caret after the last character, unless the click selected the text
    /// (typing then replaces it, as in an address bar).
    static func caretToEnd(_ node: AXNode) {
        guard !node.isSecure, let r = selection(node), r.length == 0, let n = node.value?.utf16.count, r.location < n else { return }
        selectText(node, from: n, length: 0)
    }

    /// The characters selected in a text field; nil when it does not say.
    static func selection(_ node: AXNode) -> CFRange? {
        guard let raw = node.attr(kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(raw as! AXValue, .cfRange, &r) ? r : nil
    }

    static func selectText(_ node: AXNode, from: Int, length: Int) {
        var r = CFRange(location: from, length: length)
        if let v = AXValueCreate(.cfRange, &r) { node.set(kAXSelectedTextRangeAttribute, v) }
    }

    /// A one-line field (not a document or a message) with text in it. Text
    /// that is selected gets replaced by typing anyway, and only that.
    static func holdsOldText(_ node: AXNode) -> Bool {
        guard node.isText, node.role != "AXTextArea", !node.isSecure, let old = node.value, !old.isEmpty else { return false }
        return (selection(node)?.length ?? 0) == 0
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
