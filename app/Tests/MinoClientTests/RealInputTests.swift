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

    /// A suggestion got picked, or the last attempt was wrong: typing again
    /// put the new number behind the old one.
    @Test func whatAOneLineFieldHeldIsReplaced() {
        func field(_ holds: Bool) -> Executor.RealField {
            var f = Executor.RealField(front: { true }, hasCaret: { true }, click: noClick, focus: { true }, bringForward: { true })
            f.holdsOldText = { holds }
            // The same text again: nothing changes, and nothing is put in twice.
            f.value = { "9800012345" }
            f.insert = { Issue.record("typed twice"); return nil }
            return f
        }
        func keys(_ p: RecordingPoster) -> [String] { p.log.filter { $0.0.kind == .keyDown }.compactMap(\.0.key) }
        var (e, poster) = drive()
        #expect(e.typeLikeAPerson("9800012345", into: field(true), axOnly: false, clickCenter: noClick).ok)
        #expect(keys(poster) == ["cmd", "a"] && typed(poster) == "9800012345" && e.held.isEmpty)
        #expect(poster.log.lastIndex { $0.0.kind == .keyUp }! < poster.log.firstIndex { $0.0.kind == .unicode }!)
        (e, poster) = drive()
        #expect(e.typeLikeAPerson("9800012345", into: field(false), axOnly: false, clickCenter: noClick).ok && keys(poster).isEmpty)
        (e, poster) = drive()
        #expect(e.typeLikeAPerson("", into: field(true), axOnly: false, clickCenter: noClick).ok)
        #expect(keys(poster) == ["cmd", "a", "delete"])
    }

    /// A page that redraws on every key was still at "Kavy" when the line was
    /// reported done: Mino then read that, thought the text had not arrived
    /// and typed it again, turn after turn.
    @Test func aLineIsDoneWhenTheWholeTextShows() {
        func type(_ text: String, shows: [String?]) -> (reads: Int, took: Double) {
            let (e, _) = drive()
            var reads = 0
            var f = Executor.RealField(front: { true }, hasCaret: { true }, click: noClick, focus: { true }, bringForward: { true })
            f.value = { reads += 1; return shows[min(reads - 1, shows.count - 1)] }
            f.insert = { Issue.record("typed twice"); return nil }
            let t = Date()
            #expect(e.typeLikeAPerson(text, into: f, axOnly: false, clickCenter: noClick).ok)
            return (reads, Date().timeIntervalSince(t))
        }
        let slow = ["Meera Iyer", "K", "Ka", "Kavy", "Kavya S", "Kavya Singh"]
        #expect(type("Kavya Singh", shows: slow).reads > slow.count)  // read to the end
        // The old text holds the new one: still waited for, and never put in twice.
        #expect(type("Meera", shows: ["Meera Iyer", "Meera Iyer", "Meera Iyer", "Meera"]).reads > 4)
        // The field writes it its own way, or never reports it: no long wait.
        #expect(type("9800012345", shows: ["", "98000 12345"]).took < 0.6)
        #expect(type("9800012345", shows: ["", "+91-98"]).took < 0.9)
        #expect(type("x", shows: [nil]).took < 0.3)
        // Rows of a sheet leave the field: nothing to wait for.
        let (e, _) = drive()
        #expect(e.awaitText("a\tb\n") { Issue.record("read"); return "" } == nil)
    }

    /// `type #N "7"` on a slider: arrow keys, counted by Mino and read back.
    @Test func aSliderIsSetToTheNumberAsked() {
        func set(_ from: Double, _ want: Double, step: Double = 1, end: Double = 10, stuck: Bool = false) -> (out: ExecOutcome, at: Double, keys: Int) {
            let (e, p) = drive()
            var at = from, read = 0
            let out = e.slide(to: want, value: {
                let keys = p.log.dropFirst(read).map(\.0).filter { $0.kind == .keyDown }
                read = p.log.count
                for k in keys where !stuck { at = min(end, max(0, at + (k.keyCode == 124 ? step : -step))) }
                return at
            }, front: { true })
            return (out, at, p.log.filter { $0.0.kind == .keyDown }.count)
        }
        let up = set(3, 7), down = set(10, 7), same = set(7, 7)
        #expect(up.out.ok && up.at == 7 && up.keys == 4)
        #expect(down.out.ok && down.at == 7 && down.keys == 3)
        #expect(same.out.ok && same.keys == 0)
        #expect(set(0, 60, step: 5, end: 100).at == 60)
        #expect(set(0, 62, step: 5, end: 100).at == 60)  // the nearest place it can stand
        #expect(set(3, 20).out.error == "slider_off")  // past its end
        #expect(set(3, 7, stuck: true).out.error == "slider_off")
        let (e, _) = drive()
        #expect(e.slide(to: 7, value: { nil }, front: { true }).error == "slider_unreadable")
        #expect(e.slide(to: 7, value: { 3 }, front: { false }).error == "target_changed")
        #expect(Executor.number(" 70% ") == 70 && Executor.number("seven") == nil)
    }

    /// Posts like the real thing: events take time.
    final class SlowPoster: EventPoster {
        var log: [(OSEvent.Kind, Double)] = []
        let clock: SessionClock
        init(_ clock: SessionClock) { self.clock = clock }
        func post(_ e: OSEvent, to target: PostTarget) throws {
            usleep(4000)
            log.append((e.kind, clock.now()))
        }
    }

    /// The brain takes a picture from after an action's time for its result.
    /// That time was when the pointer set off: a picture of the drag at work,
    /// or of half the text, passed for the result.
    @Test func anActionsTimeIsWhenItHappenedNotWhenThePointerSetOff() throws {
        let clock = SessionClock(), poster = SlowPoster(clock)
        let e = Executor(mode: .drive, poster: poster, clock: clock)
        e.frontmostPID = { 42 }
        e.dockClick = { _, _ in .notDock }
        e.windowOwner = { _ in 42 }
        e.raiseWindow = { _, _ in }
        e.fieldAt = { _, _ in nil }
        let m = Mapping(shotW: 100, shotH: 100, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1))
        let start = clock.now()
        let drag = e.execute(.drag(x1: 5, y1: 5, x2: 80, y2: 60), mapping: m)
        #expect(drag.ok)
        let down = try #require(poster.log.first { $0.0 == .mouseDown }), up = try #require(poster.log.last { $0.0 == .mouseUp })
        let at = try #require(drag.postedAt)
        #expect(at > down.1 && at <= up.1 + 0.05 && at > start)
        // Text that shows late: from after the last look at which it was not all there.
        var f = Executor.RealField(front: { true }, hasCaret: { true }, click: noClick, focus: { true }, bringForward: { true })
        var reads = 0
        f.value = { reads += 1; return reads < 6 ? "Ka" : "Kavya" }
        let typedAt = try #require(e.typeLikeAPerson("Kavya", into: f, axOnly: false, clickCenter: noClick).postedAt)
        let last = try #require(poster.log.last { $0.0 == .unicode })
        #expect(typedAt > last.1 && typedAt <= clock.now())
    }

    /// The browser opens its list while a field is typed into, after the
    /// picture the click was chosen from: "Next" lies under it, and the click
    /// picked a suggestion.
    @Test func aClickNeverLandsOnAListThatOpenedSince() {
        let m = Mapping(shotW: 100, shotH: 100, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1))
        func click(seen: Set<Int>?, over: Set<Int>, escapeCloses: Bool = true) -> (out: ExecOutcome, did: [String]) {
            let (e, poster) = drive()
            e.dockClick = { _, _ in .notDock }
            e.isRegularApp = { _ in true }
            e.windowOwner = { _ in 42 }
            e.raiseWindow = { _, _ in }
            e.fieldAt = { _, _ in nil }
            e.menuOpen = { _ in false }
            e.listWait = 0
            e.settles = true
            let did = { poster.log.compactMap { $0.0.kind == .mouseDown ? "click" : $0.0.kind == .keyDown ? $0.0.key : nil } }
            e.listsOver = { pid, _ in pid == 42 && !(escapeCloses && did().contains("escape")) ? over : [] }
            e.listsSeen = seen
            let out = e.execute(.click(x: 5, y: 5, button: .left, count: 1), mapping: m)
            #expect(e.held.isEmpty && !e.listClosed)
            return (out, did())
        }
        #expect(click(seen: [], over: []).did == ["click"])
        #expect(click(seen: [7], over: [7]).did == ["click"])  // the model saw it: it means the suggestion
        #expect(click(seen: nil, over: [7]).did == ["click"])
        let closed = click(seen: [], over: [7])
        #expect(closed.out.ok && closed.did == ["escape", "click"], "\(closed)")
        let stuck = click(seen: [], over: [7], escapeCloses: false)
        #expect(stuck.out.error == "stale_target" && stuck.did == ["escape"], "\(stuck)")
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

    /// Enter in an open drop-down: the menu blinks the choice and takes every
    /// click until it closes, so the line after it waits for that.
    @Test func theLineAfterAMenuChoiceWaitsForTheMenuToClose() {
        for choose in [Command.press(keys: ["return"]), .press(keys: ["esc"]), .type(text: "Tea\n"), click] {
            let (e, poster, _, _) = settling(front: 42, owner: { 42 })
            var looks = 0
            e.menuOpen = { pid in
                #expect(pid == 42)
                looks += 1
                // Asked once before the keys go out, then until it is closed.
                #expect(looks > 1 ? !poster.log.isEmpty : poster.log.isEmpty)
                return looks < 4
            }
            #expect(e.execute(choose, mapping: mapping).ok && looks == 4)
        }
    }

    @Test func withoutAnOpenMenuNothingWaits() {
        let (e, _, _, _) = settling(front: 42, owner: { 42 })
        var looks = 0
        e.menuOpen = { _ in looks += 1; return false }
        #expect(e.execute(.press(keys: ["return"]), mapping: nil).ok && looks == 1)
        // The letters that pick a line of the menu leave it open: no look at all.
        #expect(e.execute(.type(text: "Tea"), mapping: nil).ok && e.execute(.press(keys: ["down"]), mapping: nil).ok && looks == 1)
    }

    @Test func aMenuThatStaysOpenHoldsTheNextLineOnlyForAMoment() {
        let (e, _, _, _) = settling(front: 42, owner: { 42 })
        e.menuWait = 0.05
        e.menuOpen = { _ in true }
        let t = Date()
        #expect(e.execute(.press(keys: ["return"]), mapping: nil).ok && Date().timeIntervalSince(t) < 2)
    }

    @Test func aMenuCountsUntilItHasFadedAway() {
        func row(_ pid: Int, layer: Int, alpha: Double) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha]
        }
        #expect(Apps.menuOpen([row(42, layer: 0, alpha: 1), row(42, layer: 101, alpha: 1)], of: 42))
        #expect(Apps.menuOpen([row(42, layer: 101, alpha: 0.3)], of: 42))  // fading, still in the way
        #expect(!Apps.menuOpen([row(42, layer: 101, alpha: 0.0)], of: 42) && !Apps.menuOpen([], of: 42))
        #expect(!Apps.menuOpen([row(7, layer: 101, alpha: 1), row(42, layer: 3, alpha: 1)], of: 42))
    }

    @Test func aClickIsNotPostedWhenSomethingElseCameOverThePoint() {
        var calls = 0
        let (e, poster, _, _) = settling(front: 42, owner: { calls += 1; return calls == 1 ? 42 : 99 })
        let out = e.execute(click, mapping: mapping)
        #expect(!out.ok && out.error == "stale_target" && poster.log.isEmpty)
    }

    /// `hold cmd`, then a link of the list: the task's first two lines. The
    /// app had not been acted on yet, so the link was refused.
    @Test func aHeldKeyGoesWithAClickInTheAppInFront() {
        let (e, _) = drive()
        #expect(!e.heldElsewhere(than: 7))  // nothing is held
        #expect(e.execute(.hold(key: "cmd"), mapping: nil).ok)
        #expect(!e.heldElsewhere(than: 42))
        #expect(e.heldElsewhere(than: 7))
        let b = Executor(mode: .background, poster: RecordingPoster())
        b.lastPID = 7
        #expect(b.execute(.hold(key: "cmd"), mapping: nil).ok)
        #expect(!b.heldElsewhere(than: 7) && b.heldElsewhere(than: 42))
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
