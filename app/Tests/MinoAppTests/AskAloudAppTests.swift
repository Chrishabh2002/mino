import Foundation
import Testing
@testable import MinoApp
@testable import MinoClient
@testable import MinoCore

private final class AnswerMic: MicrophoneStreaming {
    var onChunk: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var deviceID: UInt32?
    var startError: Error?
    private(set) var starts = 0, stops = 0
    func start() throws {
        starts += 1
        if let startError { throw startError }
    }
    func stop() { stops += 1 }
}

private final class SilentVoice: AskVoice {
    var stops = 0
    func say(_ line: ConfirmRequest.Question, done: @escaping () -> Void) {}
    func stop() { stops += 1 }
}

/// Settings > Safety: asking out loud, and the one microphone it shares with
/// push to talk and Live. No real microphone, voice or brain.
@MainActor
@Suite(.serialized) struct AskAloudAppTests {
    fileprivate func state(_ mic: AnswerMic = AnswerMic(), allowed: Bool = true, seed: (UserDefaults) -> Void = { _ in }) -> AppState {
        KeychainStore.service = "ai.mino.ask-aloud-tests"
        let suite = "ai.mino.app.ask-aloud-tests"
        let store = UserDefaults(suiteName: suite)!
        store.removePersistentDomain(forName: suite)
        seed(store)
        let s = AppState(store: store, mic: mic)
        s.keyIsSaved = { _ in false }
        s.agentAccounts = [.codex: .signedIn, .claude: .missing, .antigravity: .missing]
        s.chatgptSignIn = .chatgpt
        s.speechModel = ""
        s.provider = "OpenAI"
        s.model = "gpt-6-luna"
        s.consent = Disclosure.Consent(accepted: Set(s.recipients(includeLive: true)))
        s.startAudioWatch = { _ in { } }
        s.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: allowed ? .allowed : .notAsked) }
        s.recordReadiness = { _ in }
        return s
    }

    @Test func itAsksOutLoudWhenMinoSpeaksUnlessToldOtherwise() {
        let s = state { $0.set(true, forKey: "voiceOn") }
        #expect(s.askAloudChoice == nil && s.askAloud)
        s.voiceOn = false
        #expect(!s.askAloud, "a Mac that stays silent asks on the card")
        s.askAloud = true
        #expect(s.askAloud && s.asksAloud)
        #expect(AppState(store: s.defaults).askAloudChoice == true)
        s.quietSessions = true
        #expect(!s.asksAloud)
    }

    @Test func theLanguageAndTheGlowAreKept() {
        let s = state()
        #expect(s.askLanguage == .auto && s.glowOn && s.overlay.edgeGlow)
        s.askLanguage = .hi
        s.glowOn = false
        #expect(!s.overlay.edgeGlow)
        let again = AppState(store: s.defaults)
        #expect(again.askLanguage == .hi && !again.glowOn && !again.overlay.edgeGlow)
    }

    @Test func theMicrophoneOpensForOneAnswerAndShowsInTheMenuBar() {
        let mic = AnswerMic()
        let s = state(mic)
        var heard = 0
        #expect(s.openAnswerMicrophone(chunk: { _ in heard += 1 }, level: { _ in }))
        #expect(s.answerMicOpen && mic.starts == 1 && !s.listening)
        mic.onChunk?(Data([0, 0]))
        #expect(heard == 1)
        #expect(!s.openAnswerMicrophone(chunk: { _ in }, level: { _ in }), "one at a time")
        s.closeAnswerMicrophone()
        #expect(!s.answerMicOpen && mic.stops == 1 && mic.onChunk == nil)
        s.closeAnswerMicrophone()
        #expect(mic.stops == 1)
    }

    @Test func itNeverOpensWithoutPermissionOrOverPushToTalk() {
        let mic = AnswerMic()
        #expect(!state(mic, allowed: false).openAnswerMicrophone(chunk: { _ in }, level: { _ in }))
        let s = state(mic)
        s.listening = true
        #expect(!s.openAnswerMicrophone(chunk: { _ in }, level: { _ in }))
        s.listening = false
        let consent = s.consent
        s.consent = Disclosure.Consent(accepted: [])
        #expect(!s.openAnswerMicrophone(chunk: { _ in }, level: { _ in }))
        #expect(mic.starts == 0)
        s.consent = consent
        mic.startError = CocoaError(.featureUnsupported)
        #expect(!s.openAnswerMicrophone(chunk: { _ in }, level: { _ in }) && !s.answerMicOpen && mic.onChunk == nil)
    }

    /// Live's microphone is open all the time: the question borrows its sound
    /// and never starts or stops it.
    @Test func withLiveOnItsMicrophoneAnswers() {
        let mic = AnswerMic()
        let s = state(mic)
        var now = 10.0
        s.audioClock = { now }
        var cfg = SessionConfig()
        cfg.captureEnabled = false
        s.session = ClientSession(config: cfg, overlay: s.overlay)
        s.status = .connected
        s.setLive(true)
        #expect(s.live)
        #expect(mic.starts == 1)
        let seq = s.audioSeq
        mic.onChunk?(Data([0, 0]))
        #expect(s.audioSeq == seq + 1, "talk for Live")
        var heard = 0
        #expect(s.openAnswerMicrophone(chunk: { _ in heard += 1 }, level: { _ in }))
        #expect(!s.openAnswerMicrophone(chunk: { _ in }, level: { _ in }), "one at a time")
        now = 11
        mic.onChunk?(Data([0, 0]))
        #expect(heard == 1 && s.audioSeq == seq + 1 && mic.starts == 1)
        s.closeAnswerMicrophone()
        #expect(!s.answerMicOpen && mic.stops == 0 && mic.onChunk != nil)
        mic.onChunk?(Data([0, 0]))
        #expect(heard == 1 && s.audioSeq == seq + 2, "and Live hears the user again")
        // Live ended in the middle of a question: the sound has stopped.
        #expect(s.openAnswerMicrophone(chunk: { _ in heard += 1 }, level: { _ in }))
        s.endLive(notify: false)
        #expect(!s.answerMicOpen && !s.live)
    }

    /// Holding ⌃Space while Mino asks answers the question; it starts no request.
    @Test func theTalkKeysAnswerAnOpenQuestion() {
        let mic = AnswerMic(), voice = SilentVoice()
        let s = state(mic)
        var cfg = SessionConfig()
        cfg.captureEnabled = false
        let session = ClientSession(config: cfg, overlay: s.overlay)
        session.askVoice = voice
        s.session = session
        s.status = .connected
        let model = s.overlay.model
        var answers: [Bool] = []
        model.onConfirm = { answers.append($1) }
        session.handle(Envelope(type: EventType.confirmRequest, ts: 0, data: [
            "confirm_id": "k1", "cmd_id": "c1", "summary": "press return", "countdown_s": 60,
            "question": ["lang": "en", "text": "Should I press Enter?", "say": "Should I press Enter?"]]))
        #expect(session.openQuestion == "k1")
        s.startListening()
        #expect(s.listening && s.talkAnswers == "k1" && mic.starts == 1)
        #expect(model.state == .waiting && model.confirm?.phase == .hearing, "Listening would answer it no")
        s.stopListening()
        #expect(!s.listening && s.talkAnswers == nil)
        #expect(model.state == .waiting && model.confirm?.phase == .checking && answers.isEmpty)
        model.answerConfirm(false)
        #expect(answers == [false])
    }
}
