import CoreGraphics
import Foundation
import Testing
@testable import MinoClient
@testable import MinoCore

/// Drive mode the way a person does it (RealInput.swift): the app comes to
/// the front, the click lands, the field has the caret, then real keys. All
/// recorded: no event is posted and no app is touched.
@Suite struct RealInputTests {
    /// What happened, in order.
    final class Steps {
        var log: [String] = []
        func did(_ s: String) -> Bool { log.append(s); return true }
    }

    func drive() -> (Executor, RecordingPoster) {
        let poster = RecordingPoster()
        let e = Executor(mode: .drive, poster: poster)
        e.frontmostWait = 0
        e.caretWait = 0
        e.frontmostPID = { 42 }
        return (e, poster)
    }

    func typed(_ p: RecordingPoster) -> String {
        p.log.filter { $0.0.kind == .unicode }.compactMap(\.0.text).joined()
    }

    func noClick() -> ExecOutcome {
        Issue.record("no click on an unchecked point expected")
        return ExecOutcome(ok: true, via: "x")
    }

    // MARK: type #N

    @Test func theFieldIsClickedAndHasTheCaretBeforeAKeyGoesOut() {
        let (e, poster) = drive()
        let s = Steps()
        var caret = false
        let f = Executor.RealField(
            front: { true },
            hasCaret: { caret },
            click: { _ = s.did("click, \(poster.log.count) events before"); caret = true; return ExecOutcome(ok: true, via: "hid-events") },
            focus: { Issue.record("the click did it"); return true },
            bringForward: { s.did("front") },
            caretToEnd: { _ = s.did("caret to end") })
        let out = e.typeLikeAPerson("lofi music", into: f, axOnly: false, clickCenter: noClick)
        #expect(out.ok && typed(poster) == "lofi music")
        #expect(s.log == ["click, 0 events before", "caret to end"])
    }

    @Test func aFieldThatHasTheCaretIsNotClickedAgain() {
        // Its text was just selected with cmd+a: a click would drop that.
        let (e, poster) = drive()
        let f = Executor.RealField(front: { true }, hasCaret: { true }, click: noClick, focus: { true }, bringForward: { true },
                                   caretToEnd: { Issue.record("the selection stays") })
        #expect(e.typeLikeAPerson("new", into: f, axOnly: false, clickCenter: noClick).ok && typed(poster) == "new")
    }

    @Test func nothingIsTypedWithoutTheCaret() {
        let (e, poster) = drive()
        let clicked = { ExecOutcome(ok: true, via: "hid-events") }
        var f = Executor.RealField(front: { true }, hasCaret: { false }, click: clicked, focus: { false }, bringForward: { true })
        #expect(e.typeLikeAPerson("secret", into: f, axOnly: false, clickCenter: noClick).error == "focus_failed")
        // The app never came to the front.
        f = Executor.RealField(front: { false }, hasCaret: { true }, click: clicked, focus: { true }, bringForward: { false })
        #expect(e.typeLikeAPerson("secret", into: f, axOnly: false, clickCenter: noClick).error == "focus_failed")
        // The click was refused: its own reason comes back.
        f = Executor.RealField(front: { true }, hasCaret: { false }, click: { ExecOutcome(ok: false, error: "stale_target", via: "none") },
                               focus: { true }, bringForward: { true })
        #expect(e.typeLikeAPerson("secret", into: f, axOnly: false, clickCenter: noClick).error == "stale_target")
        #expect(poster.log.isEmpty)
    }

    @Test func aClickThatDoesNotPlaceTheCaretIsHelpedOnce() {
        let (e, poster) = drive()
        var caret = false
        let f = Executor.RealField(front: { true }, hasCaret: { caret }, click: { ExecOutcome(ok: true, via: "hid-events") },
                                   focus: { caret = true; return true }, bringForward: { true })
        #expect(e.typeLikeAPerson("Jev", into: f, axOnly: false, clickCenter: noClick).ok && typed(poster) == "Jev")
    }

    @Test func anAppThatDoesNotSayWhatHasFocusIsTypedIntoAfterTheClick() {
        let (e, poster) = drive()
        var clicks = 0
        let f = Executor.RealField(front: { true }, hasCaret: { nil }, click: { clicks += 1; return ExecOutcome(ok: true, via: "hid-events") },
                                   focus: { false }, bringForward: { true })
        #expect(e.typeLikeAPerson("Jev", into: f, axOnly: false, clickCenter: noClick).ok)
        #expect(clicks == 1 && typed(poster) == "Jev")
    }

    @Test func aCoveredFieldIsFocusedAndTheFastPathNeverClicksBlind() {
        // No click at a point where something else would take it.
        let (e, poster) = drive()
        var caret = false
        var f = Executor.RealField(front: { true }, hasCaret: { caret }, click: nil, focus: { caret = true; return true }, bringForward: { true })
        #expect(e.typeLikeAPerson("Jev", into: f, axOnly: true, clickCenter: noClick).ok && typed(poster) == "Jev")
        poster.clear()
        f = Executor.RealField(front: { true }, hasCaret: { false }, click: nil, focus: { false }, bringForward: { true })
        #expect(e.typeLikeAPerson("Jev", into: f, axOnly: true, clickCenter: noClick).error == Executor.axFocusFailed.error)
        #expect(poster.log.isEmpty)
    }

    @Test func textIsPutInOnlyWhenNoneOfTheKeysArrived() {
        let (e, poster) = drive()
        var inserted = 0
        func field(_ value: @escaping () -> String?) -> Executor.RealField {
            Executor.RealField(front: { true }, hasCaret: { true }, click: nil, focus: { true }, bringForward: { true }, value: value,
                               insert: { inserted += 1; return ExecOutcome(ok: true, via: "ax-value") })
        }
        // The field swallowed the keys.
        #expect(e.typeLikeAPerson("Jev", into: field { "old" }, axOnly: false, clickCenter: noClick).via == "ax-value")
        #expect(inserted == 1)
        // It took them, even only some: typing again would double the text.
        #expect(e.typeLikeAPerson("Jev", into: field { poster.log.count > 1 ? "oldJ" : "old" }, axOnly: false, clickCenter: noClick).via == "hid-events")
        // It does not say what it holds.
        #expect(e.typeLikeAPerson("Jev", into: field { nil }, axOnly: false, clickCenter: noClick).via == "hid-events")
        #expect(inserted == 1)
    }

    // MARK: the app in front

    /// A frame where shot and screen points match.
    let mapping = Mapping(shotW: 1000, shotH: 1000, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1000, heightPt: 1000, scale: 1))

    func settling(front: pid_t, owner: @escaping () -> pid_t?) -> (Executor, RecordingPoster, Steps, () -> pid_t) {
        let (e, poster) = drive()
        let s = Steps()
        var now = front
        e.settles = true
        e.dockClick = { _, _ in .notDock }
        e.windowOwner = { _ in owner() }
        e.isRegularApp = { _ in true }
        e.raiseWindow = { pid, _ in _ = s.did("raise \(pid), \(poster.log.count) events") }
        e.activateApp = { pid in _ = s.did("activate \(pid), \(poster.log.count) events"); now = pid }
        e.fieldAt = { _, _ in nil }
        e.appBehind = { nil }
        e.frontmostPID = { now }
        return (e, poster, s, { now })
    }

    let click = Command.click(x: 100, y: 100, button: .left, count: 1)

    @Test func aClickBringsItsAppForwardFirst() {
        let (e, poster, s, front) = settling(front: 7, owner: { 42 })
        #expect(e.execute(click, mapping: mapping).ok)
        #expect(s.log == ["raise 42, 0 events", "activate 42, 0 events"])
        #expect(front() == 42 && e.clickedPID == 42)
        #expect(poster.log.contains { $0.0.kind == .mouseDown && $0.1 == .system })
        // In front already: only its window comes up.
        #expect(e.execute(click, mapping: mapping).ok && s.log.filter { $0.hasPrefix("activate") }.count == 1)
    }

    @Test func aClickIsNotPostedWhenSomethingElseCameOverThePoint() {
        var calls = 0
        let (e, poster, _, _) = settling(front: 42, owner: { calls += 1; return calls == 1 ? 42 : 99 })
        let out = e.execute(click, mapping: mapping)
        #expect(!out.ok && out.error == "stale_target" && poster.log.isEmpty)
    }

    @Test func keysNeverGoToMinoItself() {
        // Its own settings window is in front.
        let (e, poster, s, _) = settling(front: 0, owner: { 42 })
        e.frontmostPID = { [own = e.ownPID] in s.log.contains { $0.hasPrefix("activate 42") } ? 42 : own }
        #expect(e.execute(.type(text: "hi"), mapping: nil).error == "focus_failed" && poster.log.isEmpty)
        e.appBehind = { 42 }
        #expect(e.execute(.type(text: "hi"), mapping: nil).ok && typed(poster) == "hi")
    }

    /// Mino's pill sits right under what it points at: it lets Mino's own
    /// click through, and takes the user's clicks again after it.
    @Test func thePillLetsMinosOwnClickThrough() async throws {
        OwnWindows.yieldClicks()
        #expect(OwnWindows.yielding && OwnWindows.snapshot().takingClicks.isEmpty)
        OwnWindows.takeClicksAgain(after: 0)
        for _ in 0..<200 where OwnWindows.yielding { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!OwnWindows.yielding)
    }

    // MARK: stop

    final class StoppingPoster: EventPoster {
        var log: [OSEvent] = []
        var after = Int.max
        var stop: () -> Void = {}
        func post(_ e: OSEvent, to target: PostTarget) throws {
            log.append(e)
            if log.count == after { stop() }
        }
    }

    @Test func aStopEndsWhatIsBeingTyped() {
        let poster = StoppingPoster()
        let e = Executor(mode: .drive, poster: poster)
        e.frontmostPID = { 42 }
        poster.after = 2
        poster.stop = { e.interrupt() }
        let long = String(repeating: "abcdefghij", count: 40)
        let out = e.execute(.type(text: long), mapping: nil)
        #expect(!out.ok && out.error == "interrupted" && poster.log.count == 2)
        // Nothing starts until the stop is done.
        #expect(e.execute(.press(keys: ["return"]), mapping: nil).error == "interrupted" && poster.log.count == 2)
        e.resume()
        #expect(e.execute(.press(keys: ["return"]), mapping: nil).ok)
        #expect(poster.log.contains { $0.kind == .keyDown && $0.key == "return" })
    }

    // MARK: the pace and path of a hand

    @Test func eventsComeAtAPaceAppsCanFollow() {
        #expect(CGEventPoster.gap(after: .mouseMove, before: .mouseDown) >= 30)
        #expect(CGEventPoster.gap(after: .unicode, before: .keyDown) >= 50)  // the text is there before Return
        #expect(CGEventPoster.gap(after: .mouseUp, before: .mouseDown) < 250)  // still a double click
        #expect(CGEventPoster.gap(after: .sleep, before: .mouseMove) == 0)
        // The longest line fits in the 30 s the brain waits.
        let perKey = Double(CGEventPoster.keyDownUs + CGEventPoster.keyUpUs) / 1e6
        #expect(perKey * 2000 < 20)
    }

    @Test func thePointerGlidesAndEndsCloseToItsTarget() {
        let a = CGPoint(x: 10, y: 20), b = CGPoint(x: 1410, y: 820)
        let path = CGEventPoster.glide(from: a, to: b)
        #expect(path.count > 5 && Double(path.count) * CGEventPoster.glideStepMs <= 180)
        #expect(zip(path, path.dropFirst()).allSatisfy { $0.x < $1.x && $0.y < $1.y })
        #expect(path.allSatisfy { $0.x > a.x && $0.x < b.x })
        #expect(CGEventPoster.glide(from: a, to: CGPoint(x: 30, y: 25)).isEmpty)  // a nudge goes straight there
    }

    @Test func aCharacterIsTypedWithItsOwnKey() {
        let shift = Keys.modifierFlags["shift"] ?? 0, option = Keys.modifierFlags["option"] ?? 0
        let a = KeyStroke(code: 0), two = KeyStroke(code: 19), at = KeyStroke(code: 19, flags: shift)
        #expect(shift != 0)
        #expect(KeyboardLayout.typed("a", base: a, composing: false) == a)
        #expect(KeyboardLayout.typed("A", base: a, composing: false) == KeyStroke(code: 0, flags: shift))
        #expect(KeyboardLayout.typed("2", base: two, composing: false) == two)
        #expect(KeyboardLayout.typed("@", base: at, composing: false) == at)
        // No plain key for it, or an input method that would change it: the text goes out as it is.
        #expect(KeyboardLayout.typed("é", base: nil, composing: false) == nil)
        #expect(KeyboardLayout.typed("@", base: KeyStroke(code: 37, flags: option), composing: false) == nil)
        #expect(KeyboardLayout.typed("a", base: a, composing: true) == nil)
    }
}
