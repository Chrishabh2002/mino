import Foundation
import Testing
@testable import MinoCore

@Suite struct SafetyTests {
    @Test func sessionClockPlacesHostTimesOnItsOwnClock() throws {
        // ScreenCaptureKit's displayTime is in host ticks; the brain compares
        // it with a command's `at`, which is this clock.
        let start = DispatchTime.now().uptimeNanoseconds
        let clock = SessionClock(startNanos: start)
        #expect(clock.at(uptimeNanos: start + 1_500_000_000) == 1.5)
        #expect(clock.at(uptimeNanos: start - 1) == nil)
        let before = clock.now()
        let captured = try #require(clock.at(hostTicks: mach_absolute_time()))
        let after = clock.now()
        #expect(captured >= before - 0.001 && captured <= after + 0.001)
    }

    @Test func escapeTwiceWithinOneSecond() {
        var k = KillSwitch()
        let first = k.onEscape(at: 1.0)
        let second = k.onEscape(at: 1.8)
        #expect(!first)
        #expect(second)
        #expect(k.stopped)
        var k2 = KillSwitch()
        let a = k2.onEscape(at: 1.0)
        let b = k2.onEscape(at: 2.5)
        #expect(!a && !b)
        #expect(!k2.stopped)
    }

    /// Feed a sequence of inputs, return the decisions.
    func run(_ a: inout InputArbiter, _ events: [(ObservedInput, Bool)]) -> [InputArbiter.Decision] {
        events.map { a.observe($0.0, agentBusy: $0.1) }
    }

    @Test func arbiterIgnoresOwnTaggedEvents() {
        var a = InputArbiter()
        let d = run(&a, [(ObservedInput(kind: .mouseDown, userData: Mino.eventTag, time: 1), true)])
        #expect(d == [.ignore])
        #expect(a.lastUserInput == nil)
    }

    @Test func arbiterInterruptsOnUserInputOnlyWhenBusy() {
        var a = InputArbiter()
        let d = run(&a, [
            (ObservedInput(kind: .keyDown, keyCode: 0, time: 1), false),
            (ObservedInput(kind: .keyDown, keyCode: 0, time: 2), true),
            (ObservedInput(kind: .mouseDown, time: 3), true),
            (ObservedInput(kind: .scroll, time: 4), true),
            (ObservedInput(kind: .keyUp, keyCode: 0, time: 5), true),
        ])
        #expect(d == [.ignore, .interrupt, .interrupt, .interrupt, .ignore])
        #expect(a.idleFor(now: 6) == 1)
    }

    // Karabiner-Elements posts untagged flagsChanged events that repeat the
    // current modifier state when the frontmost app changes (#371).
    @Test func flagsChangedWithoutAStateChangeDoesNotInterrupt() {
        let shift: UInt64 = 0x20000
        var a = InputArbiter()
        let d = run(&a, [
            (ObservedInput(kind: .flagsChanged, time: 1, flags: 0), true),
            (ObservedInput(kind: .flagsChanged, time: 1.1, flags: 0), true),
            (ObservedInput(kind: .flagsChanged, time: 2, flags: shift), false),
            (ObservedInput(kind: .flagsChanged, time: 3, flags: shift), true),
        ])
        #expect(d == [.ignore, .ignore, .ignore, .ignore])
        #expect(a.idleFor(now: 3) == 1)
        // A real key still takes over after the noise.
        #expect(a.observe(ObservedInput(kind: .keyDown, keyCode: 0, time: 4), agentBusy: true) == .interrupt)
    }

    @Test func realModifierPressOrReleaseStillTakesOver() {
        let shift: UInt64 = 0x20000, command: UInt64 = 0x100000
        var a = InputArbiter()
        let d = run(&a, [
            (ObservedInput(kind: .flagsChanged, time: 1, flags: shift), true),          // press shift
            (ObservedInput(kind: .flagsChanged, time: 2, flags: shift | command), true), // add command while holding shift
            (ObservedInput(kind: .flagsChanged, time: 3, flags: shift), true),          // release command
            (ObservedInput(kind: .flagsChanged, time: 4, flags: 0), true),              // release shift
        ])
        #expect(d == [.interrupt, .interrupt, .interrupt, .interrupt])
    }

    @Test func modifierHeldBeforeTheRunThenReleasedTakesOver() {
        let option: UInt64 = 0x80000
        var a = InputArbiter()
        #expect(a.observe(ObservedInput(kind: .flagsChanged, time: 1, flags: option), agentBusy: false) == .ignore)
        // A remapper repeating the held state mid-run is not a takeover.
        #expect(a.observe(ObservedInput(kind: .flagsChanged, time: 2, flags: option), agentBusy: true) == .ignore)
        // Letting go of the key is.
        #expect(a.observe(ObservedInput(kind: .flagsChanged, time: 3, flags: 0), agentBusy: true) == .interrupt)
    }

    @Test func ownTaggedModifierEventsDoNotMoveTheKnownState() {
        let command: UInt64 = 0x100000
        var a = InputArbiter()
        #expect(a.observe(ObservedInput(kind: .flagsChanged, userData: Mino.eventTag, time: 1, flags: command), agentBusy: true) == .ignore)
        #expect(a.lastFlags == 0)
        // An untagged event that repeats the state before ours is still no change.
        #expect(a.observe(ObservedInput(kind: .flagsChanged, time: 2, flags: 0), agentBusy: true) == .ignore)
        // The user pressing command is a change.
        #expect(a.observe(ObservedInput(kind: .flagsChanged, time: 3, flags: command), agentBusy: true) == .interrupt)
    }

    @Test func flagsChangedWithoutKnownStateStillInterrupts() {
        var a = InputArbiter()
        #expect(a.observe(ObservedInput(kind: .flagsChanged, time: 1), agentBusy: true) == .interrupt)
    }

    @Test func smallMouseJitterDoesNotInterrupt() {
        var a = InputArbiter()
        let d = run(&a, [
            (ObservedInput(kind: .mouseMove, time: 1.0), true),
            (ObservedInput(kind: .mouseMove, time: 1.5), true),
            (ObservedInput(kind: .mouseMove, time: 1.55), true),
            (ObservedInput(kind: .mouseMove, time: 1.6), true),
        ])
        #expect(d == [.ignore, .ignore, .ignore, .interrupt])
    }

    @Test func escapeTwiceKillsEvenWhenIdle() {
        var a = InputArbiter()
        let esc = Keys.escapeKeyCode
        let d = run(&a, [
            (ObservedInput(kind: .keyDown, keyCode: esc, time: 1.0), false),
            (ObservedInput(kind: .keyDown, keyCode: esc, time: 1.4), false),
        ])
        #expect(d == [.ignore, .killAll])
    }

    @Test func staleTargets() {
        var h = FrameHistory(staleMs: 1500)
        h.record(seq: 1, ts: 0.0, changedRect: nil)
        h.record(seq: 2, ts: 1.0, changedRect: [0, 0, 100, 100])
        // young command: never stale
        #expect(!h.isStale(seq: 1, now: 1.0))
        // old, and the screen changed since: stale
        #expect(h.isStale(seq: 1, now: 2.0))
        // old, but the change is far from the target: still fresh
        #expect(!h.isStale(seq: 1, now: 2.0, point: (900, 700)))
        #expect(h.isStale(seq: 1, now: 2.0, point: (120, 120)))
        // newest frame, nothing changed since
        #expect(!h.isStale(seq: 2, now: 9.0))
        // unknown seq or none: keep
        #expect(!h.isStale(seq: 99, now: 9.0))
        #expect(!h.isStale(seq: nil, now: 9.0))
    }

    @Test func heartbeatsNeverMakeACommandStale() {
        var h = FrameHistory(staleMs: 1500)
        h.record(seq: 1, ts: 0.0, changedRect: [0, 0, 872, 576])
        h.record(seq: 2, ts: 1.0, changedRect: [])  // heartbeat: same picture
        h.record(seq: 3, ts: 2.0, changedRect: [])
        #expect(!h.isStale(seq: 1, now: 3.0, point: (100, 100)))
        h.record(seq: 4, ts: 2.5, changedRect: nil)  // unknown region still counts
        #expect(h.isStale(seq: 1, now: 3.0, point: (100, 100)))
    }

    // MARK: the place a click goes to, then and now

    /// A white 1280 x 720 page with dark boxes at `boxes` (x, y, w, h).
    private func page(_ boxes: [[Int]], display: UInt32 = 1) -> PictureSamples {
        let (cols, rows) = (256, 160)
        var v = [UInt8](repeating: 250, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                let x = (c * 1280 + 640) / cols, y = (r * 720 + 360) / rows
                if boxes.contains(where: { x >= $0[0] && x < $0[0] + $0[2] && y >= $0[1] && y < $0[1] + $0[3] }) { v[r * cols + c] = 30 }
            }
        }
        return PictureSamples(cols: cols, rows: rows, values: v, width: 1280, height: 720,
                              display: DisplayGeometry(id: display, x: 0, y: 0, widthPt: 1280, heightPt: 720, scale: 1))
    }

    /// The report: while the model thought (4 to 6 seconds), a text cursor
    /// blinked and a clock moved. One box around both covered half the page,
    /// so nearly every click was dropped and nothing got filled in.
    @Test func aBlinkingCursorNeverDropsAClick() {
        let button = [500, 300, 80, 24], caret = [376, 252, 6, 18], clock = [1200, 8, 60, 14]
        var h = FrameHistory(staleMs: 1500)
        h.record(seq: 1, ts: 0, changedRect: nil, samples: page([button]))
        h.record(seq: 2, ts: 3, changedRect: [376, 8, 884, 262], samples: page([button, caret, clock]))
        for p in [(376, 260), (700, 200), (540, 312)] { #expect(!h.isStale(seq: 1, now: 5, point: p)) }
        // Without the samples the box is all there is.
        var old = FrameHistory(staleMs: 1500)
        old.record(seq: 1, ts: 0, changedRect: nil)
        old.record(seq: 2, ts: 3, changedRect: [376, 8, 884, 262])
        #expect(old.isStale(seq: 1, now: 5, point: (700, 200)))
    }

    @Test func aPlaceThatLooksDifferentDropsTheClick() {
        let button = [500, 300, 80, 24]
        func after(_ now: PictureSamples) -> Bool {
            var h = FrameHistory(staleMs: 1500)
            h.record(seq: 1, ts: 0, changedRect: nil, samples: page([button]))
            h.record(seq: 2, ts: 3, changedRect: [0, 0, 1280, 720], samples: now)
            return h.isStale(seq: 1, now: 5, point: (540, 312))
        }
        #expect(after(page([])))  // the button is gone
        #expect(after(page([[500, 260, 80, 24]])))  // the page moved
        #expect(after(page([[300, 100, 600, 400]])))  // something opened over it
        #expect(after(page([button], display: 2)))  // another screen: the pictures cannot be compared
        #expect(!after(page([button])))  // it changed and is back
        #expect(!after(page([button, [100, 500, 600, 150]])))  // only another part of the page changed
    }

    @Test func aPlaceThatKeepsMovingIsDroppedOnce() {
        var h = FrameHistory(staleMs: 1500)
        func film(_ seq: UInt32) { h.record(seq: seq, ts: Double(seq), changedRect: nil, samples: page(seq % 2 == 0 ? [[400, 200, 400, 300]] : [])) }
        func drops(_ seq: UInt32, now: Double, _ x: Int, _ y: Int) -> Bool { h.drops(seq: seq, now: now, point: (x, y)) }
        film(1); film(2)
        #expect(drops(1, now: 4, 600, 350))
        #expect(drops(1, now: 4, 600, 350))  // the same old picture
        film(3); film(4)
        #expect(!drops(3, now: 8, 604, 346))  // looked again, chose it again
        #expect(drops(3, now: 8, 604, 346))  // that was for one click
        #expect(drops(3, now: 8, 500, 250))  // another place
    }
}
