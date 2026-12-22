import CoreGraphics
import Foundation
import Testing
@testable import MinoClient
@testable import MinoCore

/// State the executor's queue changes while main reads it. Run under Thread
/// Sanitizer (`swift test --sanitize=thread --filter GuardedTests`) these
/// report any read that is not guarded.
@Suite struct GuardedTests {
    final class Holder: @unchecked Sendable {
        @Guarded var keys: [String] = []
        @Guarded var note: Gone?
    }

    /// Reads its holder while it goes away.
    final class Gone {
        let read: () -> Void
        init(_ read: @escaping () -> Void) { self.read = read }
        deinit { read() }
    }

    @Test func readsAndWritesNeverMeet() {
        let h = Holder()
        DispatchQueue.concurrentPerform(iterations: 4) { i in
            for n in 0..<4000 {
                if i == 0 { h.keys = n % 2 == 0 ? ["cmd", "k\(n)"] : [] } else { #expect(h.keys.count % 2 == 0) }
            }
        }
        #expect(h.keys.isEmpty)
    }

    @Test func aValueThatReadsItsHolderWhileItGoesDoesNotWaitForItself() {
        let h = Holder()
        var seen: [String]?
        h.keys = ["shift"]
        h.note = Gone { seen = h.keys }
        h.note = nil
        #expect(seen == ["shift"])
    }

    /// What the crash looked like: commands on `mino.exec`, and main asking on
    /// every mouse move whether something is held.
    @Test func mainAsksWhatIsHeldWhileKeysGoOut() {
        let poster = RecordingPoster()
        let e = Executor(mode: .drive, poster: poster)
        e.frontmostWait = 0
        e.frontmostPID = { 42 }
        let work = DispatchQueue(label: "test.exec")
        let done = DispatchSemaphore(value: 0)
        work.async {
            for _ in 0..<300 {
                _ = e.execute(.press(keys: ["cmd", "shift", "t"]), mapping: nil)
                _ = e.execute(.type(text: "hello there, a longer line"), mapping: nil)
                e.lastPID = 42
            }
            done.signal()
        }
        var asked = 0
        while done.wait(timeout: .now()) == .timedOut {
            if e.held.isEmpty { asked += 1 }
            _ = (e.held.names, e.lastPID, e.launchingPath, e.targetPID(at: nil))
        }
        #expect(asked > 0 && e.held.isEmpty)
        #expect(poster.log.filter { $0.0.kind == .keyDown }.count == 900)
    }
}
