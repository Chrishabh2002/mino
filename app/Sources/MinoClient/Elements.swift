import AppKit
import MinoCore

/// Reads the target app's element table (`ax.elements`) with the same walk
/// `ax.query` uses (`AXSearch`), and re-reads one element before acting.
///
/// Privacy: only the app the capture is bound to (pid plus start time) is
/// read, never another app; while the whole screen is shared, only the app in
/// front, and of it only what no other window covers (`visible`). Password
/// fields and what is under them are never listed; elements whose top-left is
/// not on the frame are skipped.
public enum ElementReader {
    /// Roles the model acts on directly (listed first).
    static let actionable: Set<String> = AXNode.textRoles.union(AXNode.pressRoles).union(AXNode.valueRoles).union(["AXCell", "AXRow"])

    public static func snapshot(_ n: AXNode) -> ElementSnapshot? {
        let role = n.role
        guard !role.isEmpty, let f = n.frame else { return nil }  // gone, or not on screen
        return ElementSnapshot(role: role, name: name(n.title, n.label, n.string("AXPlaceholderValue") ?? "", n.identifier),
                               frame: numbers(f), enabled: n.enabled, pid: n.pid)
    }

    static func name(_ title: String, _ label: String, _ placeholder: String, _ id: String) -> String {
        [title, label, placeholder, id].joined(separator: "\u{1F}")
    }

    static func numbers(_ f: CGRect) -> [Double] { [Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)] }

    /// The numbered table for one frame: actionable and enabled first, at most `limit`.
    /// `visibleOnly` (the whole screen is shared): leave out what another window covers.
    /// `noPassword`: every window that was to be read was read, and no password
    /// field is in it.
    public static func table(of app: NSRunningApplication?, mapping: Mapping?, limit: Int = ElementOrdering.defaultLimit,
                             visibleOnly: Bool = false) -> (entries: [ElementEntry<AXNode>], truncated: Bool, noPassword: Bool)
    {
        let sight = visibleOnly ? app.map { WindowSight(pid: $0.processIdentifier, rows: Apps.windowRows()) } : nil
        let (_, found, noPassword) = AXSearch.collect(of: app, mapping: mapping, limit: limit * 3, maxNodes: 4000, sight: sight)
        let entries = found.filter { sight?.shows($0) ?? true }.map {
            ElementEntry(info: $0.info, actionable: actionable.contains($0.info.role), snapshot: $0.snapshot, ref: $0.node)
        }
        let (numbered, cut) = ElementOrdering.numbered(entries, limit: limit)
        return (numbered, cut || found.count >= limit * 3, noPassword)
    }
}

/// Which of one app's elements show on the screen, from one read of the
/// on-screen windows.
struct WindowSight {
    let pid: pid_t
    let rows: [[String: Any]]
    let ownWindows: Int

    init(pid: pid_t, rows: [[String: Any]]) {
        self.pid = pid
        self.rows = rows
        ownWindows = rows.filter {
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }.count
    }

    /// The element's centre shows: the top window there is the app's, and it
    /// is the window the element is in. An app with two overlapping windows
    /// still lists the controls of the one behind; pressing one of those would
    /// act on something nobody can see. What sits in an open menu, popover,
    /// sheet or dialog (`layer`) has a window of its own. A control under a
    /// list of suggestions stays listed: `press #N` still reaches it.
    func shows(_ center: CGPoint?, layer: String?, window: CGRect?) -> Bool {
        guard let center, let top = Apps.topWindow(rows, at: center, front: pid, lists: false), top.pid == pid else { return false }
        guard ownWindows > 1, layer == nil, let w = window else { return true }
        return Self.same(w, top.bounds)
    }

    func shows(_ e: AXSearch.Found) -> Bool {
        shows(e.snapshot.center.map { CGPoint(x: $0.x, y: $0.y) }, layer: e.info.layer, window: e.window)
    }

    /// Which of the app's windows show at all. `frames` are theirs, front to
    /// back: of two that lie exactly on each other only the first one shows.
    /// A window in another Space or in the Dock shows nowhere, also when the
    /// app has only one window on the screen. An app that gives Accessibility
    /// other sizes than the screen has (its one window fits none of `frames`)
    /// is read from its first one, the one with the keyboard.
    func showing(_ frames: [CGRect?]) -> [Bool] {
        let own = rows.filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }.compactMap(Apps.bounds)
        let noneFits = ownWindows <= 1 && !frames.contains { f in f.map { f in own.contains { Self.same($0, f) } } ?? false }
        var taken = Set<Int>()
        return frames.enumerated().map { n, f in
            guard let f else { return true }  // it does not say: read it, `shows` checks each control
            guard let at = rows.indices.first(where: { i in
                !taken.contains(i) && (rows[i][kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                    && Apps.bounds(rows[i]).map { Self.same($0, f) } ?? false
            }) else { return noneFits && n == 0 }
            taken.insert(at)
            var left = [f]
            for w in rows[..<at] where (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 {
                guard let b = Apps.bounds(w) else { continue }
                left = left.flatMap { Self.minus($0, b) }
                if left.isEmpty { return false }
            }
            return true
        }
    }

    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    /// What is left of `a` under `b`, as rectangles (slivers left out).
    static func minus(_ a: CGRect, _ b: CGRect) -> [CGRect] {
        let c = a.intersection(b)
        guard !c.isNull, c.width > 0, c.height > 0 else { return [a] }
        return [CGRect(x: a.minX, y: a.minY, width: a.width, height: c.minY - a.minY),
                CGRect(x: a.minX, y: c.maxY, width: a.width, height: a.maxY - c.maxY),
                CGRect(x: a.minX, y: c.minY, width: c.minX - a.minX, height: c.height),
                CGRect(x: c.maxX, y: c.minY, width: a.maxX - c.maxX, height: c.height)].filter { $0.width > 2 && $0.height > 2 }
    }
}
