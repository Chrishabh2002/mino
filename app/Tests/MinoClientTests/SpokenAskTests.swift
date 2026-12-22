import Foundation
import Testing
@testable import MinoClient
@testable import MinoCore

/// Before a critical step Mino asks out loud, listens and does what the user
/// said. Fakes stand in for the voice and the microphone: nothing is spoken,
/// recorded or posted.
final class FakeAskVoice: AskVoice {
    var said: [String] = []
    var stops = 0
    private var done: (() -> Void)?
    func say(_ line: ConfirmRequest.Question, done: @escaping () -> Void) {
        said.append(line.text)
        self.done = done
    }
    func stop() { stops += 1; done = nil }
    func finish() { let d = done; done = nil; d?() }
}

final class FakeAnswerMic {
    var works = true
    var opens = 0, closes = 0
    private var chunk: ((Data) -> Void)?
    lazy var microphone = AnswerMicrophone(
        open: { [unowned self] chunk, _ in
            opens += 1
            if works { self.chunk = chunk }
            return works
        },
        close: { [unowned self] in closes += 1; chunk = nil })
    var isOpen: Bool { chunk != nil }

    /// `ms` of sound at one level, in the microphone's 40 ms chunks.
    static func sound(_ ms: Int, level: Double) -> [Data] {
        (0..<(ms / 40)).map { _ in
            PCMChunker.littleEndian((0..<960).map { Int16(level * 32767 * sin(Double($0) * 0.3)) })
        }
    }
    static let quiet = 0.001, speech = 0.2

    func hear(_ chunks: [Data]) { chunks.forEach { chunk?($0) } }
    /// The first sound of a microphone that has just opened.
    func warm() { hear(Self.sound(40, level: Self.quiet)) }
    /// Silence, one spoken answer, silence.
    func answer() {
        hear(Self.sound(400, level: Self.quiet) + Self.sound(400, level: Self.speech) + Self.sound(1000, level: Self.quiet))
    }
}

private let english = ConfirmRequest.Question(lang: "en", text: "Should I press Enter?", say: "Should I press Enter?")
private let hindi = ConfirmRequest.Question(lang: "hi", text: "Kya main Enter daba doon?", say: "क्या मैं एंटर दबा दूँ?")

@Suite struct AnswerEndpointTests {
    func run(_ chunks: [Data]) -> (started: Int?, ended: Int?, pcm: Data?) {
        var e = AnswerEndpoint()
        var started: Int?
        for (i, c) in chunks.enumerated() {
            switch e.push(c) {
            case .none: break
            case .started: started = i
            case .ended(let pcm): return (started, i, pcm)
            }
        }
        return (started, nil, nil)
    }
    let quiet = FakeAnswerMic.quiet, speech = FakeAnswerMic.speech
    func sound(_ ms: Int, _ level: Double) -> [Data] { FakeAnswerMic.sound(ms, level: level) }

    @Test func oneShortWordIsFoundWithALittleBeforeIt() throws {
        let r = run(sound(800, quiet) + sound(320, speech) + sound(1200, quiet))
        #expect(r.started == 22)  // 120 ms of speech
        let ms = Double(try #require(r.pcm).count / 2) / 24
        #expect(ms >= 320 + 700 + 160 && ms <= 320 + 760 + 320, "\(ms) ms")
    }

    @Test func silenceAndAClickAreNoAnswer() {
        #expect(run(sound(5000, quiet)).started == nil)
        #expect(run(sound(400, quiet) + sound(80, 0.6) + sound(2000, quiet)).started == nil)
    }

    @Test func aSteadyHumIsNotSpeechButAVoiceOverItIs() {
        let hum = 0.01
        #expect(run(sound(4000, hum)).started == nil)
        #expect(run(sound(1000, hum) + sound(400, speech) + sound(1200, hum)).pcm != nil)
    }

    @Test func someoneWhoKeepsTalkingIsCutOff() throws {
        let pcm = try #require(run(sound(200, quiet) + sound(9000, speech)).pcm)
        #expect(Double(pcm.count / 2) / 24 <= AnswerEndpoint.maxMs + 40)
    }

    @Test func aPauseInsideAnAnswerDoesNotEndIt() throws {
        let r = run(sound(400, quiet) + sound(240, speech) + sound(400, quiet) + sound(240, speech) + sound(1000, quiet))
        #expect(Double(try #require(r.pcm).count / 2) / 24 > 240 + 400 + 240 + 600)
    }
}

@MainActor @Suite struct SpokenAskTests {
    final class Log {
        var phases: [AskPhase] = []
        var heard: [String?] = []
        var answers: [Data] = []
        var later: [(seconds: Double, run: () -> Void)] = []
    }

    func make(_ q: ConfirmRequest.Question = english, voice: FakeAskVoice?, mic: FakeAnswerMic?) -> (SpokenAsk, Log) {
        let log = Log()
        let a = SpokenAsk(id: "c1", question: q, voice: voice, microphone: mic?.microphone, after: { log.later.append(($0, $1)) })
        a.onPhase = { log.phases.append($0); log.heard.append($1) }
        a.onAnswer = { log.answers.append($0) }
        return (a, log)
    }

    /// Chunks reach it through the main queue.
    func settle() async { for _ in 0..<3 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } } }

    @Test func itAsksThenListensThenHandsOverOneRecording() async {
        let voice = FakeAskVoice(), mic = FakeAnswerMic()
        let (a, log) = make(voice: voice, mic: mic)
        a.start()
        #expect(voice.said == ["Should I press Enter?"] && mic.opens == 0, "the microphone stays shut while it speaks")
        voice.finish()
        // A Bluetooth headset gives its first sound a second or two later: the
        // time to answer starts with it.
        #expect(mic.isOpen && log.phases == [.asking])
        mic.warm()
        await settle()
        #expect(log.phases == [.asking, .listening])
        mic.answer()
        await settle()
        #expect(log.phases == [.asking, .listening, .hearing, .checking])
        #expect(log.answers.count == 1 && !mic.isOpen && mic.closes == 1)
    }

    @Test func anUnclearAnswerIsAskedAgainThenLeftToTheButtons() async {
        let voice = FakeAskVoice(), mic = FakeAnswerMic()
        let (a, log) = make(hindi, voice: voice, mic: mic)
        a.start()
        for _ in 0..<SpokenAsk.maxTries {
            voice.finish()
            mic.answer()
            await settle()
            a.notUnderstood("kal dekhte hain")
        }
        #expect(voice.said == [hindi.text, "Samajh nahi aaya. Haan ya nahi?", "Samajh nahi aaya. Haan ya nahi?"])
        #expect(a.phase == .buttons && !mic.isOpen && log.heard.last == "kal dekhte hain")
    }

    @Test func withoutAMicrophoneItStillAsksAndTheButtonsAnswer() {
        let voice = FakeAskVoice(), mic = FakeAnswerMic()
        mic.works = false
        let (a, log) = make(voice: voice, mic: mic)
        a.start()
        voice.finish()
        #expect(log.phases == [.asking, .buttons] && mic.closes == 0)
        let (b, none) = make(voice: voice, mic: nil)
        b.start()
        voice.finish()
        #expect(none.phases == [.asking, .buttons])
    }

    @Test func aVoiceThatNeverFinishesDoesNotHoldTheQuestion() {
        let voice = FakeAskVoice(), mic = FakeAnswerMic()
        let (a, log) = make(voice: voice, mic: mic)
        a.start()
        log.later[0].run()
        #expect(mic.isOpen)
        voice.finish()  // too late: nothing opens twice
        #expect(mic.opens == 1)
    }

    @Test func aMicrophoneThatGivesNoSoundLeavesTheButtons() async throws {
        let voice = FakeAskVoice(), mic = FakeAnswerMic()
        let (a, log) = make(voice: voice, mic: mic)
        a.start()
        voice.finish()
        let limit = try #require(log.later.last)
        #expect(limit.seconds == SpokenAsk.micStartLimit)
        limit.run()
        #expect(a.phase == .buttons && !mic.isOpen && mic.closes == 1)
        // One that works is not closed by the same timer.
        let (b, later) = make(voice: voice, mic: mic)
        b.start()
        voice.finish()
        mic.warm()
        await settle()
        later.later.last?.run()
        #expect(b.phase == .listening && mic.isOpen)
        b.end()
    }

    @Test func aBrainThatNeverAnswersLeavesTheButtons() async throws {
        let voice = FakeAskVoice(), mic = FakeAnswerMic()
        let (a, log) = make(voice: voice, mic: mic)
        a.start()
        voice.finish()
        mic.answer()
        await settle()
        let limit = try #require(log.later.last)
        #expect(limit.seconds == SpokenAsk.checkingLimit && a.phase == .checking)
        limit.run()
        #expect(a.phase == .buttons)
    }

    @Test func endingItClosesTheMicrophoneAndNothingComesAfter() async {
        let voice = FakeAskVoice(), mic = FakeAnswerMic()
        let (a, log) = make(voice: voice, mic: mic)
        a.start()
        voice.finish()
        mic.warm()
        await settle()
        mic.hear(FakeAnswerMic.sound(400, level: FakeAnswerMic.quiet) + FakeAnswerMic.sound(400, level: FakeAnswerMic.speech))
        a.end()  // the user clicked meanwhile
        await settle()
        #expect(!mic.isOpen && mic.closes == 1 && log.answers.isEmpty)
        #expect(log.phases == [.asking, .listening])
    }

    @Test func theTalkKeysTakeOver() {
        let voice = FakeAskVoice(), mic = FakeAnswerMic()
        let (a, _) = make(voice: voice, mic: mic)
        a.start()
        a.talkKey(down: true)
        #expect(voice.stops > 0 && a.phase == .hearing && mic.opens == 0)
        a.talkKey(down: false)
        #expect(a.phase == .checking)
    }

    @Test func theWordsOnTheCardFollowTheLanguage() {
        #expect(AskWords.caption(.listening, lang: "en", heard: nil) == "Say yes or no")
        #expect(AskWords.caption(.listening, lang: "hi", heard: nil) == "Boliye: haan ya nahi")
        #expect(AskWords.caption(.asking, lang: "hi", heard: "kal").contains("kal"))
        #expect(AskWords.unclear("", hi: false) == "I didn't hear an answer")
        #expect(AskWords.yes("hi") == "Haan" && AskWords.no("hi") == "Nahi" && AskWords.yes("en") == "Yes")
    }

    @Test func aHindiQuestionIsReadByAHindiVoiceOrInLatinLetters() {
        let u = SystemAskVoice().utterance(hindi)
        if let v = SystemAskVoice.voice(for: "hi", chosen: nil) {
            #expect(u.voice?.language == v.language && u.speechString.contains("एंटर"))
        } else {
            #expect(u.speechString.contains("Enter"))
        }
        #expect(SystemAskVoice().utterance(english).voice?.language.hasPrefix("en") != false)
    }
}

/// The same through a session: the events it sends, and who may say yes.
@MainActor @Suite struct AskSessionTests {
    final class Sent { var all: [Envelope] = [] }

    func session(aloud: Bool = true, recognizer: FakeRecognizer? = nil)
        -> (s: ClientSession, m: BuddyModel, voice: FakeAskVoice, mic: FakeAnswerMic, sent: Sent) {
        var cfg = SessionConfig()
        cfg.mode = .dryRun
        cfg.inputTap = false
        cfg.captureEnabled = false
        cfg.askAloud = aloud
        cfg.onDeviceSpeech = recognizer
        let overlay = OverlayController()
        let s = ClientSession(config: cfg, overlay: overlay)
        let voice = FakeAskVoice(), mic = FakeAnswerMic(), sent = Sent()
        s.askVoice = voice
        s.answerMicrophone = mic.microphone
        s.stepLook = { _, _ in .init() }  // never the real screen
        s.connection.sentTap = { sent.all.append($0) }
        s.wireOverlay()
        return (s, overlay.model, voice, mic, sent)
    }

    func request(_ s: ClientSession, id: String = "k1", lang: String? = "en") {
        var d: [String: JSONValue] = ["confirm_id": .string(id), "cmd_id": "c1", "summary": "press return", "countdown_s": 60]
        if let lang { d["question"] = ["lang": .string(lang), "text": "Should I press Enter?", "say": "Should I press Enter?"] }
        s.handle(Envelope(type: EventType.confirmRequest, ts: 0, data: .object(d)))
    }

    func heard(_ s: ClientSession, _ answer: String, id: String = "k1", text: String = "x") {
        s.handle(Envelope(type: EventType.confirmHeard, ts: 0,
                          data: ["confirm_id": .string(id), "answer": .string(answer), "text": .string(text)]))
    }

    func replies(_ sent: Sent) -> [Bool] {
        sent.all.filter { $0.type == EventType.confirmReply }.compactMap { $0.data["approved"]?.bool }
    }

    func waitFor(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(nanoseconds: 5_000_000) }
    }

    /// Asked, answered out loud, recorded and sent.
    func spoken(_ t: (s: ClientSession, m: BuddyModel, voice: FakeAskVoice, mic: FakeAnswerMic, sent: Sent)) async throws {
        t.voice.finish()
        t.mic.answer()
        try await waitFor { t.s.ask?.phase == .checking }
        #expect(t.s.ask?.phase == .checking)
    }

    @Test func aSpokenYesDoesTheStepWithoutAButton() async throws {
        let t = session()
        t.m.clock = { 100 }
        request(t.s)
        #expect(t.voice.said == ["Should I press Enter?"] && t.m.confirm?.phase == .asking)
        try await spoken(t)
        let end = try #require(t.sent.all.last { $0.type == EventType.inputAudioEnd })
        #expect(end.data["confirm_id"]?.string == "k1", "the recording is an answer, never a request")
        #expect(replies(t.sent).isEmpty)
        t.m.clock = { 103 }
        heard(t.s, "yes")
        #expect(replies(t.sent) == [true] && t.m.confirm == nil && t.s.ask == nil)
    }

    @Test func aSpokenNoDropsItAndAnythingElseAsksAgain() async throws {
        let t = session()
        request(t.s)
        try await spoken(t)
        heard(t.s, "unclear", text: "maybe later")
        #expect(replies(t.sent).isEmpty && t.voice.said.count == 2 && t.m.confirm?.heard == "maybe later")
        try await spoken(t)
        heard(t.s, "no")
        #expect(replies(t.sent) == [false])
    }

    @Test func anAnswerToAnotherQuestionCountsForNothing() async throws {
        let t = session()
        t.m.clock = { 100 }
        request(t.s, id: "k2")
        t.m.clock = { 103 }
        heard(t.s, "yes", id: "k1")
        #expect(replies(t.sent).isEmpty && t.m.confirm?.id == "k2")
        t.s.sendAnswer(Data(count: 1920), confirm: "k1")
        #expect(!t.sent.all.contains { $0.type == EventType.inputAudioEnd })
        t.m.answerConfirm(false)
    }

    @Test func askingAloudOffOrAnOlderBrainLeavesTheCard() {
        let off = session(aloud: false)
        request(off.s)
        #expect(off.voice.said.isEmpty && off.mic.opens == 0 && off.m.confirm?.phase == .buttons && off.m.confirm?.question != nil)
        let older = session()
        request(older.s, lang: nil)
        #expect(older.voice.said.isEmpty && older.m.confirm != nil && older.s.ask == nil)
        for t in [off, older] { t.m.answerConfirm(false) }
    }

    @Test func aClickEndsTheListening() {
        let t = session()
        t.m.clock = { 100 }
        t.m.injectedReason = { nil }
        request(t.s)
        t.voice.finish()
        #expect(t.mic.isOpen)
        t.m.clock = { 102 }
        t.m.answerConfirm(true, source: .click)
        #expect(!t.mic.isOpen && t.s.ask == nil && replies(t.sent) == [true])
    }

    @Test func withoutTranscriptionTheQuestionStaysOpenForTheButtons() async throws {
        let t = session()
        request(t.s)
        try await spoken(t)
        t.s.handle(Envelope(type: EventType.error, ts: 0, data: ["code": "audio", "message": "No key for speech."]))
        #expect(t.m.confirm?.phase == .buttons && t.m.state == .waiting && replies(t.sent).isEmpty)
        t.m.answerConfirm(false)
    }

    @Test func thisMacTranscribesTheAnswerWhenTheBrainCannot() async throws {
        let t = session(recognizer: FakeRecognizer(result: .success("yes")))
        request(t.s)
        try await spoken(t)
        t.s.handle(Envelope(type: EventType.error, ts: 0, data: ["code": "audio", "message": "No key.", "speech_fallback": true]))
        try await waitFor { t.sent.all.contains { $0.type == EventType.inputTextAppend } }
        let text = try #require(t.sent.all.last { $0.type == EventType.inputTextAppend })
        #expect(text.data["text"]?.string == "yes" && text.data["confirm_id"]?.string == "k1")
        #expect(replies(t.sent).isEmpty, "the brain reads it, like every answer")
        t.m.answerConfirm(false)
    }

    @Test func theBrainIsToldThatAnAnswerCanBeHeard() {
        #expect(session().s.capabilities.contains("ask.question"))
        var cfg = SessionConfig()
        cfg.captureEnabled = false
        #expect(!ClientSession(config: cfg).capabilities.contains("ask.question"))  // no card, no question
    }

    // MARK: Live

    func liveState(_ s: ClientSession, on: Bool) {
        s.handle(Envelope(type: EventType.liveState, ts: 0, data: ["on": .bool(on)]))
    }

    func types(_ sent: Sent) -> [String] { sent.all.map(\.type) }

    /// The report: with Live on, the card said "Choose Yes or No" and a spoken
    /// answer even counted as no answer.
    @Test func withLiveOnItAsksOutLoudAndASpokenYesDoesTheStep() async throws {
        let t = session()
        liveState(t.s, on: true)
        #expect(!t.s.liveHeld.on)
        t.m.clock = { 100 }
        request(t.s)
        #expect(t.voice.said == ["Should I press Enter?"] && t.m.confirm?.phase == .asking)
        #expect(t.s.liveHeld.on, "the Live model hears neither the question nor the answer")
        try await spoken(t)
        let order = types(t.sent).filter { $0.hasPrefix("input.audio") }
        #expect(order == [EventType.inputAudioStart, EventType.inputAudioEnd])
        let start = try #require(t.sent.all.first { $0.type == EventType.inputAudioStart })
        #expect(start.data["confirm_id"]?.string == "k1")
        t.m.clock = { 103 }
        heard(t.s, "yes")
        #expect(replies(t.sent) == [true] && !t.s.liveHeld.on, "Live listens again")
    }

    @Test func speechInLiveNeverAnswersTheQuestionNo() {
        let t = session()
        liveState(t.s, on: true)
        request(t.s)
        t.s.handle(Envelope(type: EventType.liveActivity, ts: 0, data: ["who": "user", "active": true]))
        liveState(t.s, on: true)
        #expect(t.m.state == .waiting && t.m.confirm?.id == "k1" && replies(t.sent).isEmpty)
        t.m.answerConfirm(false)
        t.s.handle(Envelope(type: EventType.liveActivity, ts: 0, data: ["who": "user", "active": true]))
        #expect(t.m.state == .listening, "and with no question open it shows as before")
        // Live ending ends what it was about to do.
        request(t.s, id: "k2")
        liveState(t.s, on: false)
        #expect(t.s.openQuestion == nil && replies(t.sent) == [false, false] && !t.s.liveHeld.on)
    }

    @Test func liveHearsTheUserAgainWhenTheButtonsAreLeft() {
        let t = session()
        t.mic.works = false
        liveState(t.s, on: true)
        request(t.s)
        #expect(t.s.liveHeld.on)
        t.voice.finish()
        #expect(t.m.confirm?.phase == .buttons && !t.s.liveHeld.on)
        t.m.answerConfirm(false)
    }

    @Test func withoutLiveNoStartIsSent() async throws {
        let t = session()
        request(t.s)
        try await spoken(t)
        #expect(!types(t.sent).contains(EventType.inputAudioStart) && !t.s.liveHeld.on)
        t.m.answerConfirm(false)
    }

    // MARK: The clock

    @Test func theClockWaitsWhileMinoSpeaksButNotLongerThanTheBrain() throws {
        let m = BuddyModel()
        m.clock = { 100 }
        m.requestConfirm(id: "k", summary: "press return", countdown: 15, question: english, limit: 57)
        m.setAsk(.asking)
        m.clock = { 104 }
        m.setAsk(.listening)
        #expect(abs(try #require(m.confirm).remaining(at: 105) - 14) < 0.01)
        m.setAsk(.checking)
        #expect(abs(try #require(m.confirm).remaining(at: 110) - 15) < 0.01)
        #expect(try #require(m.confirm).remaining(at: 157) == 0, "the brain has stopped waiting")
    }

    @Test func noAnswerMeansNoAndMinoSaysSo() {
        let m = BuddyModel()
        var answers: [Bool] = []
        m.onConfirm = { answers.append($1) }
        m.requestConfirm(id: "k", summary: "press return", countdown: 5, question: hindi)
        m.advance(pointer: .zero, now: BuddyModel.now + 20)
        #expect(answers == [false] && m.bubble?.text == "Jawab nahi mila, isliye nahi kiya.")
    }
}
