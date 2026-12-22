import CoreGraphics
import Foundation
import Testing
@testable import MinoClient
@testable import MinoCore

/// While a task runs, the user sees where Mino is and what it does, for the
/// steps without a click too: keys, typed text, an app that opens.
@Suite struct StepViewTests {
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let window = CGRect(x: 200, y: 100, width: 900, height: 700)

    @Test func everyStepWithoutAPointHasAPlace() {
        #expect(StepView.spot(.type(text: "hi")) == .focus)
        #expect(StepView.spot(.press(keys: ["return"])) == .focus)
        #expect(StepView.spot(.press(keys: ["cmd", "t"])) == .windowTop)
        #expect(StepView.spot(.press(keys: ["shift", "tab"])) == .focus)
        #expect(StepView.spot(.open(target: "Safari")) == .display)
        #expect(StepView.spot(.pressElement(n: 3)) == nil)  // flies to the element itself
    }

    @Test func itStandsAtTheFieldTheTabsOrTheMiddle() {
        let field = CGRect(x: 300, y: 140, width: 500, height: 30)
        #expect(StepView.point(.focus, focus: field, window: window, display: display) == CGPoint(x: 700, y: 172))
        let area = StepView.point(.focus, focus: CGRect(x: 300, y: 200, width: 500, height: 400), window: window, display: display)
        #expect(area == CGPoint(x: 650, y: 440))
        #expect(StepView.point(.focus, focus: nil, window: window, display: display) == CGPoint(x: 650, y: 450))
        // A frame that is not on the window is no field to go to.
        let stray = StepView.point(.focus, focus: CGRect(x: 1300, y: 900, width: 90, height: 20), window: window, display: display)
        #expect(stray == CGPoint(x: 650, y: 450))
        #expect(StepView.point(.windowTop, focus: nil, window: window, display: display) == CGPoint(x: 650, y: 144))
        #expect(StepView.point(.display, focus: nil, window: nil, display: display) == CGPoint(x: 756, y: 491))
        #expect(StepView.point(.windowTop, focus: nil, window: nil, display: display) == nil)
    }

    @Test func itNeverLeavesTheScreen() throws {
        let half = CGRect(x: 1400, y: -300, width: 900, height: 700)
        let p = try #require(StepView.point(.windowTop, focus: nil, window: half, display: display))
        #expect(display.contains(p))
    }

    @Test func thePillSaysWhatItDoes() {
        #expect(StepView.caption(.press(keys: ["cmd", "t"])) == "Pressing ⌘T")
        #expect(StepView.caption(.open(target: "https://www.youtube.com/watch?v=1")) == "Opening youtube.com")
        #expect(StepView.caption(.open(target: "/Applications/Notes")) == "Opening Notes")
        #expect(StepView.caption(.pressElement(n: 1), name: "Search") == "Clicking “Search”")
        #expect(StepView.caption(.pressElement(n: 1)) == "Clicking")
        #expect(StepView.caption(.type(text: "University of People"), known: true) == "Typing “University of People”")
    }

    @Test func typedTextShowsOnlyOnceTheFieldIsKnownToBeSafe() {
        #expect(StepView.caption(.type(text: "hunter2")) == "Typing")
        #expect(StepView.Place().secure, "unknown counts as a password field")
    }

    // MARK: On the companion

    func session(_ place: StepView.Place) -> (ClientSession, BuddyModel) {
        var cfg = SessionConfig()
        cfg.mode = .dryRun
        cfg.captureEnabled = false
        let overlay = OverlayController()
        let s = ClientSession(config: cfg, overlay: overlay)
        s.executor.lastPID = getpid()
        s.stepLook = { _, _ in place }
        overlay.model.advance(pointer: .zero)
        overlay.model.setLabel("Working")  // the brain says so before each line
        return (s, overlay.model)
    }

    @MainActor func run(_ line: String, _ place: StepView.Place) async throws -> BuddyModel {
        let (s, m) = session(place)
        var done = false
        s.events.commandDone = { _, _ in done = true }
        s.queue = [WireCommand(cmdID: "c1", line: line, frameSeq: nil, mode: "dry-run")]
        s.pump()
        for _ in 0..<100 where !done || m.flight == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(done && s.executor.postedCount == 0)
        return m
    }

    @MainActor @Test func typingTakesTheCompanionToTheField() async throws {
        guard let d = Displays.all().first(where: { $0.x == 0 && $0.y == 0 }) else { return }
        let field = CGRect(x: 300, y: 140, width: 400, height: 30)
        let win = CGRect(x: 200, y: 100, width: min(700, d.widthPt - 220), height: 500)
        let m = try await run("type hello", .init(focus: field, secure: false, window: win))
        let want = CGPoint(x: 620, y: 172)
        #expect(m.flight?.end == want || m.pose.tip == want)
        #expect(m.labelText == "Typing “hello”")
        #expect(!m.flightRipples, "nothing is clicked there")
    }

    @MainActor @Test func aPasswordIsNeverOnThePill() async throws {
        let (s, m) = session(.init(focus: CGRect(x: 300, y: 140, width: 400, height: 30), secure: true,
                                   window: CGRect(x: 200, y: 100, width: 700, height: 500)))
        var labels: [String] = []
        let watch = m.$labelText.sink { labels.append($0) }
        defer { watch.cancel() }
        var done = false
        s.events.commandDone = { _, _ in done = true }
        s.queue = [WireCommand(cmdID: "c1", line: "type hunter2", frameSeq: nil, mode: "dry-run")]
        s.pump()
        for _ in 0..<60 { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(done && labels.contains("Typing") && !labels.contains { $0.contains("hunter2") })
    }

    @MainActor @Test func betweenTwoStepsItStaysAtItsWork() {
        let m = BuddyModel()
        m.set(state: .thinking)
        #expect(!m.parked, "a new task: it still follows the pointer")
        m.set(state: .working)
        m.visit(CGPoint(x: 500, y: 300))
        m.set(state: .thinking)
        #expect(m.parked)
        m.set(state: .done)
        #expect(!m.parked)
        m.set(state: .thinking)
        #expect(!m.parked, "the next task starts afresh")
    }
}

@Suite struct EdgeGlowTests {
    @Test func theEdgesGlowOnlyWhileATaskRuns() {
        func look(_ s: BuddyState, _ enabled: Bool = true, _ visible: Bool = true) -> EdgeGlow.Look {
            EdgeGlow.look(state: s, enabled: enabled, visible: visible)
        }
        #expect(look(.thinking) == .working && look(.working) == .working && look(.waiting) == .waiting)
        for s in [BuddyState.idle, .listening, .done, .paused, .error] { #expect(look(s) == .off, "\(s)") }
        #expect(look(.working, false) == .off && look(.working, true, false) == .off)
    }

    @Test func theLightIsStrongestAtTheEdgeAndGoneInside() throws {
        let image = try #require(EdgeGlowView.image)
        let data = try #require(image.dataProvider?.data as Data?)
        func alpha(_ x: Int, _ y: Int) -> Int { Int(data[y * image.bytesPerRow + x * 4 + 3]) }
        let mid = image.height / 2
        #expect(alpha(0, mid) > 150 && alpha(0, mid) > alpha(20, mid) && alpha(20, mid) > alpha(50, mid))
        #expect(alpha(mid, mid) == 0)
    }
}

@Suite struct QuestionPlaceTests {
    let screen = CGSize(width: 1200, height: 750), pill = CGSize(width: 405, height: 69)

    func frame(_ body: CGPoint) -> CGRect {
        let c = OverlayRootView.pillCenter(body: body, reach: 34, pill: pill, screen: screen)
        return CGRect(x: c.x - pill.width / 2, y: c.y - OverlayRootView.pillBox.height / 2, width: pill.width, height: pill.height)
    }

    @Test func theCardIsWholeOnTheScreenWhereverMinoIs() {
        let all = CGRect(origin: .zero, size: screen)
        for x in stride(from: 10.0, through: 1190, by: 59) {
            for y in stride(from: 10.0, through: 740, by: 73) {
                #expect(all.contains(frame(CGPoint(x: x, y: y))), "\(x), \(y)")
            }
        }
    }

    @Test func itHangsUnderTheBodyOrStandsAboveItButNeverCoversTheFace() {
        for y in stride(from: 100.0, through: 740, by: 40) {
            let f = frame(CGPoint(x: 600, y: y))
            #expect(f.minY >= y + 34 || f.maxY <= y - 20, "\(y)")
        }
    }
}
