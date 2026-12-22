import Foundation
import Testing
@testable import MinoApp

/// Settings > Safety: what Mino does by itself, and how long it waits.
@MainActor
@Suite struct SafetySettingsTests {
    func withStore(_ name: String, _ body: (UserDefaults) -> Void) {
        let suite = "ai.mino.app.safety-\(name)-tests"
        guard let store = UserDefaults(suiteName: suite) else { return }
        store.removePersistentDomain(forName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        body(store)
    }

    @Test func itPressesEnterButDoesNotSendUntilToldTo() {
        withStore("auto") { store in
            let state = AppState(store: store)
            #expect(state.confirmRisky && state.autoReturn && !state.autoSend)
            state.autoReturn = false
            state.autoSend = true
            let again = AppState(store: store)
            #expect(!again.autoReturn && again.autoSend)
        }
    }

    @Test func aQuestionWaitsLongEnoughToBeRead() {
        #expect(AppState.countdown(stored: nil) == 15)
        // Older, shorter choices: a question gone in 5 s cannot be heard,
        // thought about and answered.
        #expect([1, 2, 5, 9].allSatisfy { AppState.countdown(stored: $0) == 15 })
        #expect(AppState.countdown(stored: 10) == 10 && AppState.countdown(stored: 300) == 30)
        withStore("countdown") { store in
            store.set(2, forKey: "countdown")
            let state = AppState(store: store)
            #expect(state.countdown == 15)
            state.countdown = 1
            #expect(state.countdown == 10 && store.integer(forKey: "countdown") == 10)
            state.countdown = 90
            #expect(state.countdown == 30)
        }
    }
}
