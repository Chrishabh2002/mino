import Foundation
import Testing
@testable import MinoApp
@testable import MinoCore

/// macOS can ask the user before Mino may read its saved key, in a window
/// behind others: the start then looked stuck, with no word on why.
@MainActor @Suite struct KeyWaitNoteTests {
    func state() throws -> AppState {
        let suite = "ai.mino.app.key-wait-tests"
        let store = try #require(UserDefaults(suiteName: suite))
        store.removePersistentDomain(forName: suite)
        return AppState(store: store)
    }

    @Test func aLongKeyReadSaysWhatItWaitsFor() async throws {
        let s = try state()
        s.brainNote = "Starting the brain"
        let end = s.explainKeyWait(after: 0.02)
        for _ in 0..<100 where s.brainNote != BrainLaunch.keyWaitNote { try await Task.sleep(for: .milliseconds(20)) }
        #expect(s.brainNote == BrainLaunch.keyWaitNote)
        end()
        for _ in 0..<100 where s.brainNote == BrainLaunch.keyWaitNote { try await Task.sleep(for: .milliseconds(20)) }
        #expect(s.brainNote == "Starting the brain")
    }

    @Test func aQuickReadSaysNothing() async throws {
        let s = try state()
        s.brainNote = "Ready"
        s.explainKeyWait(after: 0.05)()
        try await Task.sleep(for: .milliseconds(200))
        #expect(s.brainNote == "Ready")
    }
}
