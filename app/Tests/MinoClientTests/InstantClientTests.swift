import CoreGraphics
import Foundation
import Testing
@testable import MinoClient
@testable import MinoCore

/// Instant commands and pointer tolerance on the client. Offline: nothing is
/// opened, posted or captured (`performOpen` is replaced).
@Suite struct InstantClientTests {
    final class Opens { var calls: [(OpenTarget, Bool)] = [] }

    func executor(_ mode: InputMode, target: String? = nil, opens: Opens) -> Executor {
        let e = Executor(mode: mode, targetApp: target)
        e.resolveOpen = { name in
            switch name.lowercased() {
            case "safari": return .app(path: "/Applications/Safari.app")
            case "fixtureapp": return .app(path: "/tmp/FixtureApp.app")
            case "downloads": return .folder(path: "/Homes/me/Downloads")
            default: return nil
            }
        }
        e.performOpen = { t, activate in
            opens.calls.append((t, activate))
            return nil
        }
        Self.offline(e)
        return e
    }

    /// Nothing on this Mac is brought forward, and nothing waits for it.
    static func offline(_ e: Executor) {
        e.activateApp = { _ in }
        e.frontmostPID = { nil }
        e.openFrontWait = 0
    }

    @Test func webAndDraftUseOnlyTheWorkspace() throws {
        let opens = Opens()
        for (address, kind) in [("https://example.com", "url"), ("http://example.com/a", "url"),
                                ("mailto:a@example.com?subject=Hi%20there", "draft")] {
            let url = try #require(URL(string: address))
            let count = opens.calls.count
            let dry = executor(.dryRun, opens: opens).execute(.open(target: address), mapping: nil)
            #expect(dry.ok && dry.observed["open"] == kind && opens.calls.count == count)
            let guide = executor(.guide, opens: opens).execute(.open(target: address), mapping: nil)
            #expect(!guide.ok && opens.calls.count == count)
            let drive = executor(.drive, opens: opens)
            let result = drive.execute(.open(target: address), mapping: nil)
            #expect(result.ok && opens.calls.count == count + 1 && drive.postedCount == 0)
            #expect(opens.calls.last?.0 == .link(url: url, browser: nil))
            #expect(opens.calls.last?.1 == true)
        }
    }

    /// "Open YouTube" opened the page behind the window the user was in: the
    /// next screenshot still showed the old window, and the next click landed
    /// there. With the whole screen shared the browser now comes to the front.
    @Test func backgroundLinksBringTheBrowserToTheFront() {
        let opens = Opens()
        let e = executor(.background, opens: opens)
        e.defaultHandler = { _ in URL(fileURLWithPath: "/Applications/Browser.app") }
        e.runningPID = { $0 == "/Applications/Browser.app" ? 4242 : nil }
        e.frontmostPID = { 4242 }
        let out = e.execute(.open(target: "https://example.com"), mapping: nil)
        #expect(out.ok && out.observed["front"] == "yes")
        #expect(e.lastPID == 4242 && opens.calls.first?.1 == true)
    }

    /// macOS can leave the opened app behind: it is asked forward once, and
    /// the brain hears "front" only when it really is.
    @Test func anOpenedAppLeftBehindIsAskedForwardOnce() {
        let opens = Opens()
        let e = executor(.background, opens: opens)
        e.runningPID = { _ in 4242 }
        e.openFrontWait = 0.5
        var asked: [pid_t] = []
        e.activateApp = { asked.append($0) }
        e.frontmostPID = { asked.isEmpty ? 7 : 4242 }
        #expect(e.execute(.open(target: "Safari"), mapping: nil).observed["front"] == "yes")
        #expect(asked == [4242])

        let stuck = executor(.background, opens: opens)
        stuck.runningPID = { _ in 4242 }
        stuck.frontmostPID = { 7 }
        let out = stuck.execute(.open(target: "Safari"), mapping: nil)
        #expect(out.ok && out.observed["front"] == nil && stuck.lastPID == 4242)
    }

    /// One shared app: opening it never takes the user's focus.
    @Test func aBackgroundSessionWithOneAppLeavesItBehind() {
        let opens = Opens()
        let e = executor(.background, target: "FixtureApp", opens: opens)
        e.runningPID = { _ in 4242 }
        e.frontmostPID = { 4242 }
        e.activateApp = { _ in Issue.record("brought an app forward") }
        let out = e.execute(.open(target: "FixtureApp"), mapping: nil)
        #expect(out.ok && out.observed["front"] == nil)
        #expect(opens.calls.map(\.1) == [false])
    }

    /// A browser that is not running yet: the keys after the link wait for it
    /// and never go to the app in front.
    @Test func keysAfterALinkWaitForTheBrowser() {
        let opens = Opens()
        let e = executor(.background, opens: opens)
        e.defaultHandler = { _ in URL(fileURLWithPath: "/Applications/Browser.app") }
        e.runningPID = { _ in nil }
        e.launchWait = 0.05
        #expect(e.execute(.open(target: "https://example.com"), mapping: nil).ok)
        #expect(e.lastPID == nil && e.launchingPath == "/Applications/Browser.app")
        #expect(e.targetPID(at: nil) == nil)
    }

    /// Events posted to one process never reach the Dock: a click on the
    /// Chrome icon went to the window under the Dock instead.
    @Test func aClickOnTheDockPressesItsIconAndNothingElse() {
        let poster = RecordingPoster()
        let m = Mapping(shotW: 100, shotH: 100, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1))
        let e = Executor(mode: .background, poster: poster)
        e.windowOwner = { _ in 999 }
        e.runningPID = { $0 == "/Applications/Browser.app" ? 4242 : nil }
        var presses: [Bool] = []
        e.dockClick = { p, press in
            guard p.y >= 90 else { return .notDock }
            presses.append(press)
            return press ? .pressed(app: "/Applications/Browser.app") : .refused
        }
        let out = e.execute(.click(x: 50, y: 95, button: .left, count: 1), mapping: m)
        #expect(out.ok && out.via == "ax-press" && e.lastPID == 4242)
        for cmd in [Command.click(x: 50, y: 95, button: .right, count: 1), .double(x: 50, y: 95), .drag(x1: 50, y1: 95, x2: 5, y2: 5)] {
            #expect(e.execute(cmd, mapping: m).error?.hasPrefix("dock_item") == true)
        }
        #expect(presses == [true, false, false, false])
        #expect(poster.log.isEmpty && e.lastPID == 4242)
        // A session limited to one app never touches the Dock.
        let one = Executor(mode: .background, targetApp: "no such app", poster: RecordingPoster())
        one.dockClick = { _, _ in Issue.record("looked at the Dock"); return .notDock }
        #expect(one.execute(.click(x: 50, y: 95, button: .left, count: 1), mapping: m).error == "no_target_app")
    }

    static func row(_ pid: Int32, layer: Int = 0, _ r: CGRect, alpha: Double = 1, number: Int = 1) -> [String: Any] {
        [kCGWindowNumber as String: NSNumber(value: number), kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowLayer as String: NSNumber(value: layer),
         kCGWindowAlpha as String: NSNumber(value: alpha),
         kCGWindowBounds as String: ["X": r.minX, "Y": r.minY, "Width": r.width, "Height": r.height]]
    }

    @Test func theWindowUnderAPointIsTheOneAClickIsMeantFor() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let rows = [Self.row(1, layer: 20, screen), Self.row(10, layer: 101, CGRect(x: 300, y: 30, width: 200, height: 400)),
                    Self.row(30, layer: 3, screen), Self.row(10, CGRect(x: 0, y: 30, width: 400, height: 500)),
                    Self.row(20, CGRect(x: 0, y: 30, width: 1000, height: 700))]
        func top(_ x: Double, _ y: Double, front: pid_t? = 10) -> pid_t? { Apps.topWindow(rows, at: CGPoint(x: x, y: y), front: front)?.pid }
        #expect(top(100, 100) == 10)
        #expect(top(800, 100) == 20)  // the Dock (20) and a full-screen overlay (3) let clicks through
        #expect(top(450, 100) == 10)  // the front app's open menu hangs over the other app
        #expect(top(450, 100, front: 20) == 20)
        #expect(top(900, 790) == nil)
        #expect(Apps.topWindow(rows, at: CGPoint(x: 100, y: 100), front: 10, excluding: [10])?.pid == 20)
        // Chrome's suggestions hang over the other app; its overlay over the whole screen does not count.
        let high = [Self.row(10, layer: 999, screen), Self.row(10, layer: 999, CGRect(x: 600, y: 100, width: 200, height: 130), number: 5)] + rows
        #expect(Apps.topWindow(high, at: CGPoint(x: 700, y: 150), front: 10)?.pid == 10)
        #expect(Apps.topWindow(high, at: CGPoint(x: 700, y: 150), front: 10, lists: false)?.pid == 20)
        #expect(Apps.topWindow(high, at: CGPoint(x: 900, y: 150), front: 10)?.pid == 20)
        #expect(Apps.lists(high) == [5] && Apps.lists(high, of: 20) == [] && Apps.lists(rows) == [])
        #expect(Apps.lists(high, of: 10, at: CGPoint(x: 700, y: 150)) == [5] && Apps.lists(high, of: 10, at: CGPoint(x: 100, y: 100)) == [])
    }

    /// The browser's list of suggestions hangs below a field, over the button
    /// under it: a click there picked a suggestion and filled other fields.
    @Test func aListOfSuggestionsOverAButtonIsSeen() {
        let page = CGRect(x: 0, y: 30, width: 1000, height: 700)
        let list = CGRect(x: 100, y: 300, width: 250, height: 120)
        func covered(_ y: Double, layer: Int, home: CGRect? = page, rows extra: [[String: Any]] = []) -> Bool {
            Apps.popupCovers(extra + [Self.row(10, layer: layer, list), Self.row(10, page)], of: 10, at: CGPoint(x: 200, y: y)) { home }
        }
        for layer in [0, 3, 101, 999] { #expect(covered(350, layer: layer)) }  // Chrome: 999
        #expect(!covered(500, layer: 101))  // the button below the list
        #expect(!covered(350, layer: 101, home: list))  // a line of the list itself
        #expect(!covered(350, layer: 101, home: nil))  // the app does not say
        #expect(!covered(350, layer: 0, rows: [Self.row(20, page)]))  // another app's window: refused elsewhere
        // A second full window in front is not a list; `covered_element` handles that.
        let rows = [Self.row(10, CGRect(x: 40, y: 60, width: 1000, height: 700)), Self.row(10, page)]
        #expect(!Apps.popupCovers(rows, of: 10, at: CGPoint(x: 200, y: 350)) { page })
    }

    /// Whole screen shared: only controls someone can see are listed.
    @Test func elementsBehindAnotherWindowAreNotListed() {
        let a = CGRect(x: 0, y: 0, width: 400, height: 400), b = CGRect(x: 200, y: 0, width: 600, height: 400)
        let other = CGRect(x: 0, y: 300, width: 800, height: 100)
        let sight = WindowSight(pid: 10, rows: [Self.row(20, other), Self.row(10, a), Self.row(10, b)])
        func shows(_ x: Double, _ y: Double, _ window: CGRect?, layer: String? = nil) -> Bool {
            sight.shows(CGPoint(x: x, y: y), layer: layer, window: window)
        }
        #expect(shows(260, 60, a))
        #expect(!shows(260, 100, b))  // in the app's other window, under its front one
        #expect(shows(710, 60, b))
        #expect(!shows(260, 350, a))  // under the other app's window
        #expect(shows(260, 130, nil, layer: "menu"))
        #expect(!sight.shows(nil, layer: nil, window: a))
    }

    /// Windows nobody can see are not even read: a browser with many windows
    /// open made the list come too late, and the model aimed by eye.
    @Test func windowsThatDoNotShowAreNotRead() {
        let front = CGRect(x: 100, y: 0, width: 800, height: 600), beside = CGRect(x: 150, y: 20, width: 800, height: 600)
        let small = CGRect(x: 200, y: 100, width: 300, height: 200), away = CGRect(x: 0, y: 0, width: 500, height: 500)
        let rows = [Self.row(30, layer: 24, CGRect(x: 0, y: 0, width: 2000, height: 20)), Self.row(10, front), Self.row(10, small),
                    Self.row(10, front), Self.row(10, beside)]
        let sight = WindowSight(pid: 10, rows: rows)
        // Two windows exactly on each other: only the front one shows. The
        // one that is in no row is in another Space or in the Dock.
        #expect(sight.showing([front, small, front, beside, away]) == [true, false, false, true, false])
        // Two other windows can cover one together.
        let left = CGRect(x: 0, y: 0, width: 500, height: 700), right = CGRect(x: 450, y: 0, width: 600, height: 700)
        #expect(WindowSight(pid: 10, rows: [Self.row(20, left), Self.row(30, right), Self.row(10, front)]).showing([front]) == [false])
        #expect(WindowSight(pid: 10, rows: [Self.row(20, left), Self.row(10, front)]).showing([front]) == [true])
        // One window on the screen, another in the Dock or in another Space:
        // that one's links were listed as if they were there to click.
        #expect(WindowSight(pid: 10, rows: [Self.row(10, front)]).showing([front, away]) == [true, false])
        #expect(WindowSight(pid: 10, rows: [Self.row(10, front)]).showing([away, front]) == [false, true])
        // An app that gives other sizes to Accessibility is read as before.
        #expect(WindowSight(pid: 10, rows: [Self.row(10, front)]).showing([away]) == [true])
        #expect(WindowSight(pid: 10, rows: [Self.row(10, front)]).showing([away, small]) == [true, false])
    }

    /// While the user types into Mino's box, Mino is in front; the list is
    /// that of the app under it.
    @Test func theAppUnderMinosBoxIsTheFrontOrdinaryWindow() {
        let w = CGRect(x: 0, y: 0, width: 900, height: 700)
        #expect(AXSearch.under(5, [Self.row(5, w), Self.row(30, layer: 25, w), Self.row(20, CGRect(x: 0, y: 0, width: 40, height: 40)),
                                   Self.row(10, w), Self.row(11, w)]) == 10)
        #expect(AXSearch.under(5, [Self.row(5, w)]) == nil)
    }

    /// What the client tells the brain, and what it needs back before it
    /// sends the front app's elements.
    @Test func onlyAWholeScreenSessionOpensInFrontAndListsTheFrontApp() {
        var c = SessionConfig()
        c.captureMode = .screen
        let whole = ClientSession(config: c)
        #expect(whole.capabilities.contains("open.front") && whole.capabilities.contains("ax.elements.screen"))
        c.targetApp = "FixtureApp"
        let limited = ClientSession(config: c)
        #expect(!limited.capabilities.contains("open.front") && !limited.capabilities.contains("ax.elements.screen"))
        c.targetApp = nil
        c.captureMode = .app
        #expect(!ClientSession(config: c).capabilities.contains("open.front"))
        #expect(!whole.executor.screenElements)
    }

    @Test func privateLinksRequireTheBoundBrowser() throws {
        let opens = Opens()
        let e = executor(.drive, target: "Test Browser", opens: opens)
        let url = try #require(URL(string: "https://example.com"))
        let command = Command.open(target: url.absoluteString)
        #expect(e.execute(command, mapping: nil).error == "off_target_app")
        let browser = URL(fileURLWithPath: "/Applications/Test Browser.app")
        e.targetBrowser = { browser }
        #expect(e.execute(.open(target: "mailto:a@example.com"), mapping: nil).error == "off_target_app")
        #expect(opens.calls.isEmpty)
        #expect(e.execute(command, mapping: nil).ok)
        #expect(opens.calls.first?.0 == .link(url: url, browser: browser))
    }

    @Test func invalidLinksNeverReachTheWorkspace() {
        let opens = Opens()
        let e = executor(.drive, opens: opens)
        for address in ["file:///tmp/test", "custom:hello", "ftp://example.com"] {
            #expect(e.execute(.open(target: address), mapping: nil).error == "open_scheme_refused")
        }
        for address in ["https:///missing", "http://user@example.com", "mailto:a@example.com?attach=example",
                        "mailto:a@example.com?subject=x%0Aheader", "https://example.com/%00"] {
            #expect(e.execute(.open(target: address), mapping: nil).error == "open_invalid_url")
        }
        #expect(opens.calls.isEmpty)
    }

    /// Release-lead check (#134): only http, https and mailto reach the
    /// workspace. Anything that names another handler, a file or a script is
    /// refused here too, whatever the brain sent, in every acting mode.
    @Test func mustDenySchemesNeverReachTheWorkspace() {
        let opens = Opens()
        let refused = [
            "file:///Applications/Calculator.app", "FILE:///etc/passwd", "javascript:alert(1)",
            "JavaScript:alert(document.cookie)", "data:text/html,hello", "vbscript:msgbox(1)",
            "ssh://user@example.org", "smb://server/share", "afp://server/share", "vnc://example.org",
            "tel:+15555550100", "facetime:someone@example.org",
            "x-apple.systempreferences:com.apple.preference.security", "itms-apps://apps.apple.com/app/id1",
            "vscode://file/tmp/run.sh", "shortcuts://run-shortcut?name=Anything", "terminal:ls",
        ]
        for mode in [InputMode.drive, .background] {
            let e = executor(mode, opens: opens)
            for address in refused {
                #expect(e.execute(.open(target: address), mapping: nil).error == "open_scheme_refused", "\(address)")
            }
            for address in ["mailto:a@example.org?cc=b@example.org", "mailto:a@example.org,b@example.org",
                            "https://example.org/%E2%80%AEfdp.exe", "https://user:secret@example.org"] {
                #expect(e.execute(.open(target: address), mapping: nil).error == "open_invalid_url", "\(address)")
            }
        }
        #expect(opens.calls.isEmpty)
    }

    @Test func openFollowsTheMode() {
        let opens = Opens()
        // Dry-run resolves and reports, opens nothing.
        var out = executor(.dryRun, opens: opens).execute(.open(target: "Safari"), mapping: nil)
        #expect(out.ok && out.via == "dry-run" && out.observed["open"] == "app" && out.planned.isEmpty)
        #expect(opens.calls.isEmpty)
        // Background and drive both bring it forward when no app limits the session.
        out = executor(.background, opens: opens).execute(.open(target: "Safari"), mapping: nil)
        #expect(out.ok && out.via == "workspace")
        out = executor(.drive, opens: opens).execute(.open(target: "downloads"), mapping: nil)
        #expect(out.ok && out.observed["open"] == "folder")
        #expect(opens.calls.map(\.1) == [true, true])
        // Not found, in every mode, and no event is ever posted (Guide refuses
        // before it even looks the name up).
        for mode in InputMode.allCases {
            let e = executor(mode, opens: opens)
            let miss = e.execute(.open(target: "Nonexistent"), mapping: nil)
            #expect(!miss.ok && miss.error == (mode == .guide ? Executor.guideRefusal : "open_not_found") && e.postedCount == 0)
        }
        #expect(opens.calls.count == 2)
    }

    /// Background mode stopped on step 1 with `no_target_app`: after `open
    /// "Safari"` the next key had nowhere to go. The app just opened now
    /// receives keys and typing.
    @Test func afterABackgroundOpenKeysGoToThatApp() {
        let opens = Opens()
        let e = executor(.background, opens: opens)
        e.runningPID = { [Executor.finderPath: 77, "/Applications/Safari.app": 4242][$0] }
        #expect(e.lastPID == nil)
        #expect(e.execute(.open(target: "Safari"), mapping: nil).ok)
        #expect(e.lastPID == 4242 && e.targetPID(at: nil) == 4242)
        // A folder opens in Finder, which then gets the keys.
        #expect(e.execute(.open(target: "downloads"), mapping: nil).ok)
        #expect(e.lastPID == 77)
        // An app not in the running list yet (still launching): keys wait for
        // it and never go to the app used before (see the test below).
        e.runningPID = { _ in nil }
        e.launchWait = 0.1
        #expect(e.execute(.open(target: "Safari"), mapping: nil).ok && e.lastPID == nil)
        #expect(e.launchingPath == "/Applications/Safari.app" && e.targetPID(at: nil) == nil)
        // Dry-run and drive never retarget this way.
        for mode in [InputMode.dryRun, .drive] {
            let other = executor(mode, opens: opens)
            other.runningPID = { _ in 4242 }
            #expect(other.execute(.open(target: "Safari"), mapping: nil).ok && other.lastPID == nil)
        }
    }

    /// Public benchmark: "open calculator and add 2 and 2" typed into Finder.
    /// In Background, `open` launched Calculator without bringing it forward,
    /// and NSWorkspace's running list (updated on the main run loop) did not
    /// show it yet when the open returned, so the `type` that followed went to
    /// the app in front. Now the keys wait for the launched app; if it never
    /// shows up, they are refused, never sent to another app.
    @Test func keysAfterABackgroundLaunchWaitForThatApp() {
        let opens = Opens()
        let poster = RecordingPoster()
        let e = Executor(mode: .background, poster: poster)
        e.preferAX = false
        Self.offline(e)
        e.resolveOpen = { _ in .app(path: "/System/Applications/Calculator.app") }
        e.performOpen = { t, activate in opens.calls.append((t, activate)); return nil }
        var looks = 0
        e.runningPID = { path in
            looks += 1
            return path == "/System/Applications/Calculator.app" && looks > 3 ? 4343 : nil
        }
        #expect(e.execute(.open(target: "Calculator"), mapping: nil).ok)
        #expect(e.lastPID == nil && e.launchingPath == "/System/Applications/Calculator.app")
        let typed = e.execute(.type(text: "2+2="), mapping: nil)
        #expect(typed.ok && typed.via == "pid-events")
        #expect(!poster.log.isEmpty && poster.log.allSatisfy { $0.1 == .process(4343) })
        #expect(e.lastPID == 4343 && e.launchingPath == nil)

        // Never shows up: nothing is typed anywhere.
        let never = Executor(mode: .background, poster: RecordingPoster())
        never.preferAX = false
        Self.offline(never)
        never.launchWait = 0.1
        never.resolveOpen = { _ in .app(path: "/System/Applications/Calculator.app") }
        never.performOpen = { _, _ in nil }
        never.runningPID = { _ in nil }
        #expect(never.execute(.open(target: "Calculator"), mapping: nil).ok)
        let refused = never.execute(.press(keys: ["7"]), mapping: nil)
        #expect(!refused.ok && refused.error == "no_target_app" && never.postedCount == 0)
    }

    /// Demo parity: "take a screenshot of just the board, now paste that under
    /// the poem". `copy X Y W H` puts the picture the brain cut from the frame
    /// on the clipboard; nothing else is posted.
    @Test func copyPutsThePictureOnTheClipboardOnlyWhenActing() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        #expect(CommandParser.parse("copy 10 20 300 200", width: 1280, height: 800)?.command == .copyRegion(x: 10, y: 20, w: 300, h: 200))
        for bad in ["copy 10 20 4 200", "copy 10 20", "copy 5000 20 300 200"] {
            #expect(CommandParser.parse(bad, width: 1280, height: 800)?.command == nil, "\(bad)")
        }
        let cmd = Command.copyRegion(x: 10, y: 20, w: 300, h: 200)
        #expect(cmd.isMutating && !cmd.isGuideSafe && !cmd.isShow && cmd.point == nil)
        for mode in InputMode.allCases {
            let e = Executor(mode: mode, targetApp: nil)
            var written: [Data] = []
            e.writeClipboard = { written.append($0); return true }
            let out = e.copyPicture(png)
            switch mode {
            case .guide:
                #expect(!out.ok && out.error == Executor.guideRefusal && written.isEmpty)
            case .dryRun:
                #expect(out.ok && out.via == "dry-run" && written.isEmpty)
            case .background, .drive:
                #expect(out.ok && out.via == "clipboard" && written == [png])
            }
            #expect(e.postedCount == 0)
            // No picture, or something that is not a PNG, never touches the clipboard.
            if mode != .guide {
                #expect(e.copyPicture(nil).error == "bad_command: copy came without a picture")
                #expect(e.copyPicture(Data("<html>".utf8)).error == "bad_command: copy came without a picture")
                #expect(e.execute(cmd, mapping: nil).ok == false)
            }
            #expect(written.count <= 1)
        }
        let failing = Executor(mode: .background, targetApp: nil)
        failing.writeClipboard = { _ in false }
        #expect(failing.copyPicture(png).error == "copy_failed")
        // The wire command carries the picture.
        let wire = try? JSONDecoder().decode(WireCommand.self, from: Data(#"{"cmd_id":"c_1","line":"copy 1 2 30 40","image":{"png":"iVBORw0KGgo=","width":30,"height":40}}"#.utf8))
        #expect(wire?.image?.png == "iVBORw0KGgo=" && wire?.image?.width == 30)
    }

    @Test func aTargetAppSessionOpensOnlyItsTarget() {
        let opens = Opens()
        let e = executor(.drive, target: "FixtureApp", opens: opens)
        #expect(e.execute(.open(target: "Safari"), mapping: nil).error == "off_target_app")
        #expect(e.execute(.open(target: "downloads"), mapping: nil).error == "off_target_app")
        #expect(e.execute(.open(target: "FixtureApp"), mapping: nil).ok)
        #expect(opens.calls.count == 1)
    }

    @Test func instantLinesParseOnTheClient() {
        // The lines src/mino/instant.py sends.
        for line in ["scroll 64 48 0 360", "press control+tab", "press control+shift+tab", "press cmd+=", "press cmd+-",
                     "press cmd+t", "click 20 20", "click 20 20 right", "double 20 20", "type \"hi\"", "open \"Safari\""] {
            #expect(CommandParser.parse(line, width: 128, height: 96)?.command != nil, "\(line)")
        }
        // Dry-run plans the scroll as OS events without posting any.
        let e = Executor(mode: .dryRun)
        let m = Mapping(shotW: 128, shotH: 96, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 64, heightPt: 48, scale: 2))
        let t0 = Date()
        let out = e.execute(CommandParser.parse("scroll 64 48 0 360")!.command!, mapping: m)
        #expect(out.ok && out.planned.contains { $0.kind == .scroll && $0.dy == -9 })
        #expect(Date().timeIntervalSince(t0) < 0.05)
    }

    @Test func takeoverUsesTheToleranceInDriveAndDryRunOnly() {
        var c = SessionConfig()
        #expect(c.pointerTolerance == .standard && c.takeoverTolerance == .standard)
        c.pointerTolerance = .assistive
        for (mode, want) in [(InputMode.drive, PointerTolerance.assistive), (.dryRun, .assistive), (.background, .standard)] {
            c.mode = mode
            #expect(c.takeoverTolerance == want)
        }
        let tap = UserInputTap(clock: SessionClock())
        tap.agentBusy = { true }
        tap.tolerance = .assistive
        #expect(tap.arbiter.minTravel == 48 && tap.arbiter.moveWindow == 0.5)
        tap.tolerance = .standard
        #expect(tap.arbiter.minTravel == 0 && tap.arbiter.moveWindow == 0.25 && tap.arbiter.moveThreshold == 3)
    }

    @Test func tapReadsThePointerLocation() {
        // A synthetic CGEvent, never posted.
        let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: 120, y: 80), mouseButton: .left)!
        let o = UserInputTap.observe(.mouseMoved, ev, time: 1)
        #expect(o?.kind == .mouseMove && o?.x == 120 && o?.y == 80)
        let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        #expect(UserInputTap.observe(.keyDown, key, time: 1)?.x == nil)
    }
}
