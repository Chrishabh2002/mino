import AppKit
import Foundation
import Testing
@testable import MinoClient

/// For Mino's own process Accessibility runs AppKit's and SwiftUI's code on the
/// calling thread. From the executor's queue that broke SwiftUI's lock (the app
/// hung) and then crashed, so off the main thread nothing of ours is read.
@Suite struct OwnElementsTests {
    private func offMain<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue(label: "mino.exec.test").async { c.resume(returning: body()) } }
    }

    @Test func ownElementsAnswerNothingOffTheMainThread() async {
        let said = await offMain { () -> [String] in
            let own = AXNode.application(pid: getpid())
            var out: [String] = own.offLimits ? [] : ["not off limits"]
            if own.attr(kAXRoleAttribute) != nil { out.append("role") }
            if own.element(at: CGPoint(x: 10, y: 10)) != nil { out.append("hit test") }
            if !own.windows.isEmpty || !own.children.isEmpty || own.focused != nil { out.append("tree") }
            if !own.actions.isEmpty || own.isSettable(kAXFrontmostAttribute) { out.append("actions") }
            if own.set(kAXFrontmostAttribute, kCFBooleanFalse) || own.perform(kAXRaiseAction) { out.append("acted") }
            return out
        }
        #expect(said == [])
    }

    @Test @MainActor func ownElementsStillAnswerOnTheMainThread() {
        #expect(!AXNode.application(pid: getpid()).offLimits)
    }

    @Test func otherAppsAreReadFromAnyThread() async {
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier ?? 1
        #expect(await offMain { AXNode.application(pid: finder).offLimits } == false)
    }

    /// Before every click: is the Dock there? Only the Dock is asked.
    @Test func theDockCheckNeverFindsMino() async {
        let pids = await offMain {
            stride(from: 5.0, to: 1500, by: 90).compactMap { Apps.dockElement(at: CGPoint(x: $0, y: 300))?.pid }
        }
        #expect(!pids.contains(getpid()))
    }
}
