import Foundation
import Testing
@testable import MinoClient
import MinoCore

/// No screen capture or system permission prompt. Only exercise the failure callback.
@MainActor
@Suite struct CaptureStartTests {
    @Test func reportsOneActionableErrorPerFailureAndAllowsRetry() {
        var config = SessionConfig()
        config.captureMode = .app
        config.targetApp = "PrivateTestTarget"
        let session = ClientSession(config: config)
        let source = ScreenCapturer(options: session.configCapture(), clock: session.clock) { _ in }
        session.capturer = source
        session.capturing = true
        var errors: [ErrorEvent] = []
        var logs: [String] = []
        session.events.error = { errors.append($0) }
        session.events.log = { logs.append($0) }
        let refused = NSError(domain: "Mino", code: 2, userInfo: [NSLocalizedDescriptionKey: "PrivateTestTarget"])
        session.captureStartFailed(source, error: refused, permitted: false)
        session.captureStartFailed(source, error: refused, permitted: false)
        #expect(!session.capturing)
        #expect(errors == [ErrorEvent(code: "capture_start", message: "Check Screen Recording permission")])
        session.captureStartFailed(source, error: refused, permitted: true)
        #expect(errors.last?.message == "Show the shared app's window")
        #expect(!logs.joined().contains("PrivateTestTarget"))
        #expect(session.configCapture().mode == .app)
        #expect(session.configCapture().targetApp == config.targetApp)
    }

    @Test func distinguishesMissingSelectionFromOtherCaptureFailures() {
        var config = SessionConfig()
        config.captureMode = .app
        let session = ClientSession(config: config)
        let source = ScreenCapturer(options: session.configCapture(), clock: session.clock) { _ in }
        session.capturer = source
        var errors: [String] = []
        session.events.error = { errors.append($0.message) }
        session.captureStartFailed(source, error: NSError(domain: "Mino", code: 2), permitted: true)
        session.captureStartFailed(source, error: NSError(domain: "Different", code: 2), permitted: true)
        #expect(errors == ["Choose an app to share", "Screen capture failed. Try reconnecting."])
        #expect(session.configCapture().mode == .app && session.configCapture().targetApp == nil)
    }

    @Test func framesAreAsSharpAsThePlannerAskedForWithinLimits() throws {
        let session = ClientSession(config: SessionConfig())
        #expect(session.configCapture().maxEdge == 1280)
        session.frameMaxEdge = 1920
        #expect(session.configCapture().maxEdge == 1920)
        session.frameMaxEdge = 4096  // never more than the sharpest size we send
        #expect(session.configCapture().maxEdge == CaptureOptions.sharpestEdge)
        session.frameMaxEdge = 640  // nor less than the usual one
        #expect(session.configCapture().maxEdge == 1280)
    }

    @Test func aPointInASharpFrameIsTheSamePlaceOnScreen() {
        // A 1920x1080 screen at scale 1: the middle of a 16 pt button at (1200, 30).
        let d = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1920, heightPt: 1080, scale: 1)
        let sharp = Displays.mapping(for: d, maxEdge: 1920), usual = Displays.mapping(for: d)
        #expect((sharp.shotW, sharp.shotH) == (1920, 1080) && (usual.shotW, usual.shotH) == (1280, 720))
        let a = sharp.toGlobal(1208, 38), b = usual.toGlobal(805, 25)
        #expect(abs(a.x - 1208) <= 1 && abs(a.y - 38) <= 1)
        #expect(abs(b.x - 1208) <= 2 && abs(b.y - 38) <= 2)
    }

    /// The pointer is not in the picture: it covered what it pointed at, and
    /// a click that missed still "changed the screen" by moving it there.
    @Test func thePointerIsAPlaceAndNotAPicture() throws {
        let c = ScreenCapturer(options: CaptureOptions(), clock: SessionClock()) { _ in }
        #expect(!c.configuration(for: c.fullDisplay).showsCursor)
        // A second display left of the main one, at 2x, in a 1280 px frame.
        let area = DisplayGeometry(id: 2, x: -1920, y: 100, widthPt: 1920, heightPt: 1080, scale: 2)
        func at(_ x: Double, _ y: Double, shown: [(x: Double, y: Double, w: Double, h: Double)]? = nil) -> [Int]? {
            ScreenCapturer.pointerPixel(CGPoint(x: x, y: y), width: 1280, height: 720, area: area, shown: shown)
        }
        #expect(at(-960, 640) == [640, 360])
        #expect(at(-1920, 100) == [0, 0])
        #expect(at(0, 640) == nil && at(10, 10) == nil && at(-960, 1180) == nil)  // on another display
        #expect(at(.nan, 1) == nil)
        // Private mode: only over the shared app's own windows.
        #expect(at(-960, 640, shown: [(x: -1000, y: 600, w: 200, h: 200)]) == [640, 360])
        #expect(at(-960, 640, shown: [(x: -1900, y: 100, w: 200, h: 200)]) == nil && at(-960, 640, shown: []) == nil)
    }

    @Test func thePointersPlaceGoesWithTheFrame() throws {
        var frames: [CapturedFrame] = []
        let c = ScreenCapturer(options: CaptureOptions(), clock: SessionClock()) { frames.append($0) }
        c.secureFields = { _ in .mask([]) }
        let d = c.fullDisplay
        c.pointer = { CGPoint(x: d.x + d.widthPt / 2, y: d.y + d.heightPt / 2) }
        let pb = try SecureFieldMaskTests.white()
        c.emit(pb, width: 1280, height: 800, changed: [], area: d)
        c.pointer = { nil }
        c.emit(pb, width: 1280, height: 800, changed: [], area: d)
        #expect(frames.map(\.meta.cursor) == [[640, 400], nil])
        let wire = try JSONEncoder().encode(frames[1].meta)
        #expect(!String(decoding: wire, as: UTF8.self).contains("cursor"))  // left out, not null
    }

    @Test func ignoresLateFailureAfterReplacementOrClose() {
        let session = ClientSession(config: SessionConfig())
        let old = ScreenCapturer(options: CaptureOptions(), clock: session.clock) { _ in }
        let current = ScreenCapturer(options: CaptureOptions(), clock: session.clock) { _ in }
        session.capturer = current
        session.capturing = true
        var errors: [ErrorEvent] = []
        session.events.error = { errors.append($0) }
        let failure = NSError(domain: "Test", code: 1)
        session.captureStartFailed(old, error: failure, permitted: false)
        #expect(session.capturing && errors.isEmpty)
        session.close()
        session.captureStartFailed(current, error: failure, permitted: true)
        #expect(session.capturing && errors.isEmpty)
    }
}
