import ApplicationServices
import CoreGraphics
import Foundation
import MinoCore

/// Where OS events go.
public enum PostTarget: Hashable, Sendable {
    /// The HID event stream (drive mode): moves the real pointer.
    case system
    /// One process (background mode): the real pointer does not move.
    case process(pid_t)
}

public protocol EventPoster: AnyObject {
    func post(_ e: OSEvent, to target: PostTarget) throws
}

public enum PostError: Error, CustomStringConvertible, Equatable {
    case createFailed(String)
    case noPostAccess
    public var description: String {
        switch self {
        case .createFailed(let k): return "could not create \(k) event"
        case .noPostAccess: return "no permission to post events (Accessibility)"
        }
    }
}

/// Records events instead of posting them (dry-run and tests).
public final class RecordingPoster: EventPoster {
    public private(set) var log: [(OSEvent, PostTarget)] = []
    public init() {}
    public func post(_ e: OSEvent, to target: PostTarget) throws { log.append((e, target)) }
    public func clear() { log.removeAll() }
}

/// Builds CGEvents tagged with `Mino.eventTag` and posts them.
public final class CGEventPoster: EventPoster {
    let source: CGEventSource?
    /// Last position we sent to each target, used for button events without coordinates.
    var lastPoint: [PostTarget: CGPoint] = [:]

    public init() {
        source = CGEventSource(stateID: .privateState)
        source?.userData = Mino.eventTag
        // Let our events through right after real user input.
        source?.localEventsSuppressionInterval = 0
    }

    public static var canPost: Bool { CGPreflightPostEventAccess() }

    /// kCGMouseEventWindowUnderMousePointer(ThatCanHandleThisEvent).
    static let windowUnderPointer = CGEventField(rawValue: 91)!
    static let windowThatCanHandle = CGEventField(rawValue: 92)!

    /// The target app's on-screen window under `p`, else its frontmost normal window.
    public static func windowID(pid: pid_t, at p: CGPoint) -> CGWindowID? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var fallback: CGWindowID?
        for w in info {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                let id = w[kCGWindowNumber as String] as? CGWindowID,
                let b = w[kCGWindowBounds as String] as? [String: CGFloat]
            else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if r.contains(p) { return id }
            if fallback == nil { fallback = id }
        }
        return fallback
    }

    func tag(_ ev: CGEvent, flags: UInt64) {
        ev.setIntegerValueField(.eventSourceUserData, value: Mino.eventTag)
        ev.flags = CGEventFlags(rawValue: flags)
    }

    func deliver(_ ev: CGEvent, _ target: PostTarget) {
        switch target {
        case .system: ev.post(tap: .cghidEventTap)
        case .process(let pid): ev.postToPid(pid)
        }
    }

    func mouseTypes(_ b: MouseButton) -> (down: CGEventType, up: CGEventType, drag: CGEventType, cg: CGMouseButton) {
        switch b {
        case .left: return (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left)
        case .right: return (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right)
        case .middle: return (.otherMouseDown, .otherMouseUp, .otherMouseDragged, .center)
        }
    }

    func currentPoint(_ target: PostTarget) -> CGPoint {
        if let p = lastPoint[target] { return p }
        return CGEvent(source: nil)?.location ?? .zero
    }

    private var downStrokes: [String: KeyStroke] = [:]

    // MARK: the pace of a person

    private var lastEvent: (kind: OSEvent.Kind, at: UInt64)?

    /// Milliseconds an event waits after the one before it. Posted back to
    /// back, a click was over before the app had noticed the pointer, and
    /// Return arrived before the page had the text.
    static func gap(after last: OSEvent.Kind, before next: OSEvent.Kind) -> Double {
        switch (last, next) {
        case (.mouseMove, .mouseDown): return 40  // hover states and menus follow the pointer first
        case (.mouseDown, .mouseUp): return 45
        case (.mouseDrag, .mouseUp): return 30
        case (.mouseUp, .mouseDown): return 70  // a double click, well inside the system's limit
        case (.mouseMove, .scroll): return 20
        case (.mouseUp, .keyDown), (.mouseUp, .unicode): return 60  // the click places the caret
        case (.unicode, .keyDown): return 70  // the page has the text before Return
        case (.keyUp, .unicode): return 60  // Cmd+L or Cmd+A has taken effect
        case (.keyDown, .keyUp): return 18
        case (.keyDown, .keyDown), (.keyUp, .keyDown), (.keyUp, .keyUp): return 10
        default: return 0
        }
    }

    func keepPace(_ next: OSEvent.Kind) {
        if let last = lastEvent {
            let passed = Double(DispatchTime.now().uptimeNanoseconds - last.at) / 1e6
            let wait = Self.gap(after: last.kind, before: next) - passed
            if wait > 0 { usleep(useconds_t(wait * 1000)) }
        }
    }

    /// The points a hand passes on the way: short, eased at both ends, at most
    /// 0.18 s. [] for a nudge, where the pointer simply goes there.
    static func glide(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let d = hypot(b.x - a.x, b.y - a.y)
        guard d >= 30 else { return [] }
        let steps = Int((min(180, 60 + d * 0.12) / glideStepMs).rounded())
        return (1..<steps).map { i in
            let t = CGFloat(i) / CGFloat(steps), s = t * t * (3 - 2 * t)
            return CGPoint(x: a.x + (b.x - a.x) * s, y: a.y + (b.y - a.y) * s)
        }
    }
    static let glideStepMs = 8.0

    /// A menu is open on screen. The pointer then goes straight to its target:
    /// on the way it would open and close the items it passes.
    static func menuIsOpen() -> Bool {
        Apps.windowRows().contains { ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == Apps.popUpMenuLayer }
    }

    /// Per key: down for a moment, then a short pause. 2,000 characters (the
    /// longest line) take about 15 s, inside the 30 s the brain waits.
    static let keyDownUs: useconds_t = 3_000
    static let keyUpUs: useconds_t = 4_000

    /// One character as its key on this layout, with the text set too, so the
    /// app gets both the key and the exact character. A line break is the real
    /// Return key and a tab the real Tab.
    func typeCharacter(_ ch: Character, flags: UInt64, to target: PostTarget) throws {
        let named: UInt16? = ch == "\n" || ch == "\r" || ch == "\r\n" ? Keys.codes["return"] : ch == "\t" ? Keys.codes["tab"] : nil
        let stroke = named.map { KeyStroke(code: $0) } ?? KeyboardLayout.shared.typedStroke(for: ch)
        let units = Array(String(ch).utf16)
        for down in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(stroke?.code ?? 0), keyDown: down) else {
                throw PostError.createFailed("unicode")
            }
            if named == nil {
                units.withUnsafeBufferPointer { ev.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
            }
            tag(ev, flags: flags | (stroke?.flags ?? 0))
            deliver(ev, target)
            usleep(down ? Self.keyDownUs : Self.keyUpUs)
        }
    }

    public func post(_ e: OSEvent, to target: PostTarget) throws {
        keepPace(e.kind)
        defer { if e.kind != .sleep { lastEvent = (e.kind, DispatchTime.now().uptimeNanoseconds) } }
        let point = (e.x != nil && e.y != nil) ? CGPoint(x: e.x!, y: e.y!) : currentPoint(target)
        switch e.kind {
        case .sleep:
            if e.ms > 0 { usleep(useconds_t(e.ms) * 1000) }
        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag:
            if e.kind == .mouseMove, target == .system, let from = CGEvent(source: nil)?.location {
                let path = Self.glide(from: from, to: point)
                if !path.isEmpty, !Self.menuIsOpen() {
                    for p in path {
                        guard let ev = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) else { break }
                        tag(ev, flags: e.flags)
                        deliver(ev, target)
                        usleep(useconds_t(Self.glideStepMs * 1000))
                    }
                }
            }
            let t = mouseTypes(e.button)
            let type: CGEventType
            switch e.kind {
            case .mouseMove: type = .mouseMoved
            case .mouseDown: type = t.down
            case .mouseUp: type = t.up
            default: type = t.drag
            }
            guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: t.cg) else {
                throw PostError.createFailed(e.kind.rawValue)
            }
            if e.kind == .mouseDown || e.kind == .mouseUp {
                ev.setIntegerValueField(.mouseEventClickState, value: Int64(e.clickState))
            }
            if case .process(let pid) = target, let wid = Self.windowID(pid: pid, at: point) {
                // Events posted to a process skip the window server's hit test;
                // without a window number AppKit cannot route the click.
                ev.setIntegerValueField(Self.windowUnderPointer, value: Int64(wid))
                ev.setIntegerValueField(Self.windowThatCanHandle, value: Int64(wid))
            }
            tag(ev, flags: e.flags)
            deliver(ev, target)
            lastPoint[target] = point
        case .keyDown, .keyUp:
            // Character keys follow the user's layout (AZERTY code 0 is "q").
            guard let key = e.key, let stroke = downStrokes[key] ?? KeyboardLayout.shared.resolveStroke(key),
                let ev = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(stroke.code), keyDown: e.kind == .keyDown)
            else { throw PostError.createFailed(e.kind.rawValue) }
            tag(ev, flags: e.flags | stroke.flags)
            deliver(ev, target)
            downStrokes[key] = e.kind == .keyDown ? stroke : nil
        case .unicode:
            for ch in e.text ?? "" { try typeCharacter(ch, flags: e.flags, to: target) }
        case .scroll:
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: Int32(e.dy), wheel2: Int32(e.dx), wheel3: 0) else {
                throw PostError.createFailed("scroll")
            }
            ev.location = point
            tag(ev, flags: e.flags)
            deliver(ev, target)
        }
    }
}
