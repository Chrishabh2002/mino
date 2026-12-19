import AppKit
import Foundation
import Testing
@testable import MinoClient
@testable import MinoCore

/// Drive mode with the whole screen shared, on a real app: FixtureApp opens
/// behind whatever is in front, and Mino brings it forward, clicks its search
/// field, types and presses Return with the real pointer and keyboard.
///
/// This moves the pointer and types for a few seconds. It stops before any
/// key when FixtureApp is not the app in front, and puts the pointer and the
/// app that was in front back. Opt in, with your hands off the mouse:
///
///   MINO_CONFIG=debug app/scripts/bundle.sh
///   MINO_E2E_DRIVE=1 app/scripts/test.sh --filter RealInputEndToEndTests
///
/// MINO_E2E_KEYS=1 runs only the typing check: its keys go to FixtureApp's
/// process, and the pointer stays where it is.
@Suite(.serialized) struct RealInputEndToEndTests {
    static let fixture = BrainProcessTests.root + "/app/build/FixtureApp.app"
    static var enabled: Bool { asked("MINO_E2E_DRIVE") }
    static func asked(_ name: String) -> Bool {
        ProcessInfo.processInfo.environment[name] == "1" && FileManager.default.fileExists(atPath: fixture)
            && AXIsProcessTrusted() && CGEventPoster.canPost
            && NSRunningApplication.runningApplications(withBundleIdentifier: "ai.mino.fixture").isEmpty
    }

    var mapping: Mapping {
        let b = CGDisplayBounds(CGMainDisplayID())
        return Mapping(shotW: Int(b.width), shotH: Int(b.height),
                       display: DisplayGeometry(id: CGMainDisplayID(), x: b.minX, y: b.minY, widthPt: b.width, heightPt: b.height, scale: 1))
    }

    /// The element with this identifier, once the app shows it.
    func entry(_ id: String, _ app: NSRunningApplication) async throws -> ElementEntry<AXNode> {
        for _ in 0..<40 {
            if let e = ElementReader.table(of: app, mapping: mapping).entries.first(where: { $0.info.id == id }) { return e }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw CocoaError(.featureUnsupported)
    }

    func find(_ id: String, in node: AXNode) -> AXNode? {
        if node.identifier == id { return node }
        for c in node.children {
            if let hit = find(id, in: c) { return hit }
        }
        return nil
    }

    func text(_ id: String, _ app: NSRunningApplication, is want: String) async throws -> String {
        var now = ""
        for _ in 0..<15 {
            now = AXNode.application(pid: app.processIdentifier).allWindows.lazy.compactMap { find(id, in: $0) }.first?.value ?? ""
            if now == want { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return now
    }

    func launch() async throws -> NSRunningApplication {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-n", Self.fixture]
        try open.run()
        open.waitUntilExit()
        var found: NSRunningApplication?
        for _ in 0..<50 where found == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
            found = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.mino.fixture").first
        }
        return try #require(found)
    }

    @Test(.enabled(if: RealInputEndToEndTests.asked("MINO_E2E_KEYS"))) func everyCharacterAndReturnArriveAsKeys() async throws {
        let before = NSWorkspace.shared.frontmostApplication
        let app = try await launch()
        defer {
            app.terminate()
            before?.activate(options: [])  // taking the focus brought FixtureApp forward
        }
        let field = try await entry("search-field", app).ref
        #expect(field.set(kAXFocusedAttribute, kCFBooleanTrue))
        let poster = CGEventPoster(), to = PostTarget.process(app.processIdentifier)
        let line = "Kites & 2 boats, OK? (50%) música हिंदी 🎵"
        try poster.post(OSEvent(.unicode, text: line), to: to)
        #expect(try await text("search-field", app, is: line) == line)
        for kind in [OSEvent.Kind.keyDown, .keyUp] { try poster.post(OSEvent(kind, key: "return"), to: to) }
        #expect(try await text("result-label", app, is: "Results for \(line)") == "Results for \(line)")
    }

    @Test(.enabled(if: RealInputEndToEndTests.enabled)) func itClicksTypesAndPressesReturnInAnAppBehind() async throws {
        let before = NSWorkspace.shared.frontmostApplication, pointer = CGEvent(source: nil)?.location
        let app = try await launch()
        defer {
            app.terminate()
            if let pointer { CGWarpMouseCursorPosition(pointer) }
            before?.activate(options: [])
        }
        let pid = app.processIdentifier
        // Someone is at the Mac: their pointer is not the test's to move.
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        try #require(idle > 15, "the Mac is in use (last input \(Int(idle)) s ago)")
        let e = Executor(mode: .drive)
        e.screenElements = true
        #expect(e.settles)
        func act(_ id: String, _ cmd: Command) async throws -> ExecOutcome {
            let x = try await entry(id, app)
            let out = e.executeElement(cmd, node: x.ref, expected: x.snapshot, mapping: mapping)
            print("drive \(id): \(out.ok) via \(out.via) \(out.error ?? "") \(out.observed)")
            return out
        }
        func keys(_ cmd: Command) throws {
            try #require(Apps.frontmost?.processIdentifier == pid, "FixtureApp is not in front: no key goes out")
            #expect(e.execute(cmd, mapping: mapping).ok)
        }

        // It starts behind: the first line brings it forward.
        #expect(Apps.frontmost?.processIdentifier != pid)
        var out = try await act("search-field", .typeElement(n: 1, text: "Kites & 2 boats, OK?"))
        try #require(out.ok && out.via == "hid-events", "\(out.error ?? "")")
        #expect(try await text("search-field", app, is: "Kites & 2 boats, OK?") == "Kites & 2 boats, OK?")
        try keys(.press(keys: ["return"]))
        #expect(try await text("result-label", app, is: "Results for Kites & 2 boats, OK?") == "Results for Kites & 2 boats, OK?")

        // Selected text is replaced, not added to.
        try keys(.press(keys: ["cmd", "a"]))
        out = try await act("search-field", .typeElement(n: 1, text: "música"))
        #expect(out.ok)
        #expect(try await text("search-field", app, is: "música") == "música")

        // A real click on a button.
        out = try await act("send-button", .pressElement(n: 1))
        #expect(out.ok && out.via == "hid-events")
        out = try await act("cancel-send", .pressElement(n: 1))
        #expect(out.ok)
        #expect(try await text("send-state", app, is: "Cancelled") == "Cancelled")

        // A click by position places the caret too.
        let field = try await entry("search-field", app)
        let c = try #require(field.snapshot.center), shot = try #require(mapping.toShot(c.x, c.y))
        out = e.execute(.click(x: shot.x, y: shot.y, button: .left, count: 1), mapping: mapping)
        #expect(out.ok && out.observed["focused"] == "true", "\(out.observed)")
    }
}
