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
    static let actionable: Set<String> = AXNode.textRoles.union(AXNode.pressRoles).union(["AXCell", "AXRow"])

    public static func snapshot(_ n: AXNode) -> ElementSnapshot? {
        let role = n.role
        guard !role.isEmpty, let f = n.frame else { return nil }  // gone, or not on screen
        let name = [n.title, n.label, n.string("AXPlaceholderValue") ?? "", n.identifier].joined(separator: "\u{1F}")
        return ElementSnapshot(role: role, name: name, frame: [Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)],
                               enabled: n.enabled, pid: n.pid)
    }

    /// The numbered table for one frame: actionable and enabled first, at most `limit`.
    /// `visibleOnly` (the whole screen is shared): leave out what another window covers.
    public static func table(of app: NSRunningApplication?, mapping: Mapping?, limit: Int = ElementOrdering.defaultLimit,
                             visibleOnly: Bool = false) -> (entries: [ElementEntry<AXNode>], truncated: Bool)
    {
        let (_, found) = AXSearch.collect(of: app, mapping: mapping, limit: limit * 3, maxNodes: 4000)
        var entries: [ElementEntry<AXNode>] = found.compactMap { node, info in
            guard let snap = snapshot(node) else { return nil }
            return ElementEntry(info: info, actionable: actionable.contains(info.role), snapshot: snap, ref: node)
        }
        if visibleOnly, let pid = app?.processIdentifier {
            entries = visible(entries, pid: pid, rows: Apps.windowRows()) { $0.node(kAXWindowAttribute)?.frame }
        }
        let (numbered, cut) = ElementOrdering.numbered(entries, limit: limit)
        return (numbered, cut || found.count >= limit * 3)
    }

    /// The entries someone can see (`WindowSight`).
    static func visible<Ref>(_ entries: [ElementEntry<Ref>], pid: pid_t, rows: [[String: Any]],
                             window: (Ref) -> CGRect?) -> [ElementEntry<Ref>] {
        let sight = WindowSight(pid: pid, rows: rows)
        return entries.filter { e in
            sight.shows(e.snapshot.center.map { CGPoint(x: $0.x, y: $0.y) }, layer: e.info.layer) { window(e.ref) }
        }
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
    /// sheet or dialog (`layer`) has a window of its own.
    func shows(_ center: CGPoint?, layer: String?, window: () -> CGRect?) -> Bool {
        guard let center, let top = Apps.topWindow(rows, at: center, front: pid), top.pid == pid else { return false }
        guard ownWindows > 1, layer == nil, let w = window() else { return true }
        return abs(w.minX - top.bounds.minX) <= 2 && abs(w.minY - top.bounds.minY) <= 2
            && abs(w.width - top.bounds.width) <= 2 && abs(w.height - top.bounds.height) <= 2
    }
}
