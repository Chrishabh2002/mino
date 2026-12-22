import AVFoundation
import Foundation
import MinoCore

/// Asking before a step that cannot be undone, out loud: Mino says the
/// question, opens the microphone for the answer, sends that one recording to
/// the brain, and does or drops the step. The user needs no button and no
/// keyboard; both still work.
///
/// The microphone is open only between the end of the question and the end of
/// the answer, and what it hears leaves this Mac only once somebody spoke.
/// The brain reads the answer (src/mino/ask.py): nothing but a plain yes is
/// one, and the recording never becomes a request.

/// Where a question is. The card and the Drop's face show it.
public enum AskPhase: Equatable, Sendable {
    /// The buttons answer it: voice off, no microphone, or Mino gave up asking.
    case buttons
    case asking  // Mino is saying it
    case listening  // the microphone is open, nobody spoke yet
    case hearing  // the user is speaking
    case checking  // turning it into words

    /// The countdown is the user's time to answer, so it waits meanwhile.
    var holdsClock: Bool { self == .asking || self == .hearing || self == .checking }
}

/// The words on the card, in the language of the question. Hindi ones avoid
/// verbs with a gender.
enum AskWords {
    typealias Question = ConfirmRequest.Question

    static func caption(_ phase: AskPhase, lang: String, heard: String?) -> String {
        let hi = lang == "hi"
        switch phase {
        case .asking:
            if let heard { return unclear(heard, hi: hi) }
            return hi ? "Phir boliye: haan ya nahi" : "Then say yes or no"
        case .listening, .hearing: return hi ? "Boliye: haan ya nahi" : "Say yes or no"
        case .checking: return hi ? "Ek second" : "One second"
        case .buttons: return hi ? "Haan ya Nahi dabaiye" : "Choose Yes or No"
        }
    }

    static func unclear(_ heard: String, hi: Bool) -> String {
        let t = CompanionNotice.fit(heard, limit: 24)
        if t.isEmpty { return hi ? "Kuch sunai nahi diya" : "I didn't hear an answer" }
        return hi ? "Suna: “\(t)”" : "I heard “\(t)”"
    }

    /// Asked again after an answer that was neither yes nor no.
    static func again(_ q: Question) -> Question {
        q.lang == "hi" ? Question(lang: "hi", text: "Samajh nahi aaya. Haan ya nahi?", say: "समझ नहीं आया। हाँ या नहीं?")
            : Question(lang: q.lang, text: "Sorry, yes or no?", say: "Sorry, yes or no?")
    }

    static func timedOut(lang: String) -> String {
        lang == "hi" ? "Jawab nahi mila, isliye nahi kiya." : "No answer, so I didn't do it."
    }

    static func yes(_ lang: String) -> String { lang == "hi" ? "Haan" : "Yes" }
    static func no(_ lang: String) -> String { lang == "hi" ? "Nahi" : "No" }
}

// MARK: - The voice

/// Says one line and reports when it has finished. Always on this Mac.
public protocol AskVoice: AnyObject {
    func say(_ line: ConfirmRequest.Question, done: @escaping () -> Void)
    func stop()
}

public final class SystemAskVoice: NSObject, AskVoice, AVSpeechSynthesizerDelegate {
    let synth = AVSpeechSynthesizer()
    let chosen: String?
    let rate: Double
    private var current: AVSpeechUtterance?
    private var done: (() -> Void)?

    /// `voice`: the system voice picked in Settings > Voice, used when it
    /// speaks the question's language.
    public init(voice: String? = nil, rate: Double = 0.5) {
        chosen = voice
        self.rate = rate
        super.init()
        synth.delegate = self
    }

    static func voice(for lang: String, chosen: String?) -> AVSpeechSynthesisVoice? {
        if let v = chosen.flatMap({ AVSpeechSynthesisVoice(identifier: $0) }), v.language.hasPrefix(lang) { return v }
        if lang == "hi" { return AVSpeechSynthesisVoice(language: "hi-IN") }
        let own = AVSpeechSynthesisVoice.currentLanguageCode()
        return AVSpeechSynthesisVoice(language: own.hasPrefix("en") ? own : "en-US")
    }

    /// Hindi is read from Devanagari by a Hindi voice. A Mac without one
    /// reads the Latin letters instead of staying silent.
    func utterance(_ line: ConfirmRequest.Question) -> AVSpeechUtterance {
        let voice = Self.voice(for: line.lang, chosen: chosen)
        let u = SystemSpeech(rate: rate).utterance(voice == nil ? line.text : line.say) ?? AVSpeechUtterance(string: line.text)
        u.voice = voice
        return u
    }

    public func say(_ line: ConfirmRequest.Question, done: @escaping () -> Void) {
        stop()
        let u = utterance(line)
        current = u
        self.done = done
        synth.speak(u)
    }

    public func stop() {
        current = nil
        done = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    }

    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.current === u else { return }
            let finished = self.done
            self.current = nil
            self.done = nil
            finished?()
        }
    }
}

// MARK: - The microphone

/// The app's microphone for one answer. `open` is false when there is none to
/// open now (no permission, already in use); it never asks for permission.
public struct AnswerMicrophone {
    public var open: (_ chunk: @escaping (Data) -> Void, _ level: @escaping (Double) -> Void) -> Bool
    public var close: () -> Void
    public init(open: @escaping (_ chunk: @escaping (Data) -> Void, _ level: @escaping (Double) -> Void) -> Bool,
                close: @escaping () -> Void) {
        self.open = open
        self.close = close
    }
}

/// Finds one short spoken answer in 24 kHz PCM16 chunks: where it starts
/// (with a little before it, so the first sound is not cut) and where it ends.
struct AnswerEndpoint {
    enum Event: Equatable {
        case none, started
        case ended(Data)
    }

    /// Speech is this much louder than the quietest moment of the last
    /// seconds, and at least `quietest`. Over `loudest` it always counts.
    static let above = 10.0, quietest = -46.0, loudest = -24.0
    static let startMs = 110.0, startWithinMs = 260.0  // a click or a cough is shorter
    static let endMs = 700.0, maxMs = 6000.0, prerollMs = 320.0, floorMs = 1600.0

    private var recent: [(ms: Double, db: Double, voiced: Bool, pcm: Data)] = []
    private var floor: [(ms: Double, db: Double)] = []
    private var answer = Data()
    private(set) var started = false
    private var length = 0.0, silence = 0.0

    static func dbfs(_ pcm: Data) -> Double {
        let n = pcm.count / 2
        guard n > 0 else { return -100 }
        let sum = pcm.withUnsafeBytes { raw in
            (0..<n).reduce(0.0) { acc, i in
                let v = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
                return acc + v * v
            }
        }
        return 10 * log10(max(sum / Double(n), 1e-10))
    }

    mutating func push(_ pcm: Data) -> Event {
        let ms = Double(pcm.count / 2) / 24, db = Self.dbfs(pcm)
        floor.append((ms, db))
        while floor.reduce(0, { $0 + $1.ms }) > Self.floorMs { floor.removeFirst() }
        let least = floor.map(\.db).min() ?? db
        let voiced = db > max(Self.quietest, min(least + Self.above, Self.loudest))
        if started {
            answer.append(pcm)
            length += ms
            silence = voiced ? 0 : silence + ms
            return silence >= Self.endMs || length >= Self.maxMs ? .ended(answer) : .none
        }
        recent.append((ms, db, voiced, pcm))
        while recent.reduce(0, { $0 + $1.ms }) > Self.prerollMs { recent.removeFirst() }
        var back = 0.0, spoken = 0.0
        for r in recent.reversed() where back < Self.startWithinMs {
            back += r.ms
            if r.voiced { spoken += r.ms }
        }
        guard spoken >= Self.startMs else { return .none }
        started = true
        recent.forEach { answer.append($0.pcm); length += $0.ms }
        recent.removeAll()
        return .started
    }
}

// MARK: - One question

/// One question from asking to its answer. Main queue only.
final class SpokenAsk {
    typealias Question = ConfirmRequest.Question

    let id: String
    let question: Question
    /// Called for every change of phase, with what was heard when it was unclear.
    var onPhase: (AskPhase, String?) -> Void = { _, _ in }
    /// One whole recorded answer (24 kHz PCM16).
    var onAnswer: (Data) -> Void = { _ in }
    var onLevel: (Double) -> Void = { _ in }

    private let voice: AskVoice?
    private let mic: AnswerMicrophone?
    private let after: (Double, @escaping () -> Void) -> Void
    private(set) var phase: AskPhase = .buttons
    private var endpoint = AnswerEndpoint()
    private var skip = 0.0
    private var micOpen = false
    private var sounding = false
    private var tries = 0
    /// What was scheduled before the last step no longer counts.
    private var turn = 0

    /// Asked this many times in all; then the buttons wait for the answer.
    static let maxTries = 3
    /// The last of Mino's own voice still in the room is not an answer.
    static let settleMs = 160.0
    /// An open microphone that gives no sound at all in this time is broken:
    /// the buttons. A Bluetooth headset takes a second or two to switch to its own.
    static let micStartLimit = 5.0
    /// No word from the brain about the recording in this time: the buttons.
    static let checkingLimit = 12.0

    init(id: String, question: Question, voice: AskVoice?, microphone: AnswerMicrophone?,
         after: @escaping (Double, @escaping () -> Void) -> Void = { s, f in
             DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f)
         }) {
        self.id = id
        self.question = question
        self.voice = voice
        mic = microphone
        self.after = after
    }

    func start() { say(question, heard: nil) }

    private func go(_ p: AskPhase, heard: String? = nil) {
        turn += 1
        phase = p
        onPhase(p, heard)
    }

    private func say(_ line: Question, heard: String?) {
        guard let voice else { return listen() }
        tries += 1
        go(.asking, heard: heard)
        let t = turn
        let next = { [weak self] in
            guard let self, self.turn == t else { return }
            self.listen()
        }
        voice.say(line, done: next)
        // The synthesizer can fail without a word (no audio device).
        after(3 + 0.12 * Double(line.say.count)) { [weak self] in
            guard let self, self.turn == t else { return }
            self.voice?.stop()
            next()
        }
    }

    private func listen() {
        turn += 1
        let t = turn
        endpoint = AnswerEndpoint()
        skip = Self.settleMs
        sounding = false
        micOpen = mic?.open({ [weak self] chunk in
            DispatchQueue.main.async { self?.take(chunk, turn: t) }
        }, { [weak self] level in
            DispatchQueue.main.async {
                guard let self, self.micOpen else { return }
                self.onLevel(level)
            }
        }) ?? false
        guard micOpen else {
            phase = .buttons
            onPhase(.buttons, nil)
            return
        }
        // The time to answer starts with the first sound (`take`).
        after(Self.micStartLimit) { [weak self] in
            guard let self, self.turn == t, !self.sounding else { return }
            self.giveUp()
        }
    }

    private func take(_ chunk: Data, turn t: Int) {
        guard turn == t, micOpen else { return }
        if !sounding {
            sounding = true
            phase = .listening
            onPhase(.listening, nil)
        }
        if skip > 0 {
            skip -= Double(chunk.count / 2) / 24
            return
        }
        switch endpoint.push(chunk) {
        case .none: break
        case .started:
            phase = .hearing  // the same turn: its chunks go on
            onPhase(.hearing, nil)
        case .ended(let pcm):
            closeMic()
            check()
            onAnswer(pcm)
        }
    }

    private func check() {
        go(.checking)
        let t = turn
        after(Self.checkingLimit) { [weak self] in
            guard let self, self.turn == t else { return }
            self.giveUp()
        }
    }

    /// The brain could tell neither yes nor no from it.
    func notUnderstood(_ heard: String) {
        guard tries > 0, tries < Self.maxTries else { return go(.buttons, heard: heard) }
        say(AskWords.again(question), heard: heard)
    }

    /// No answer can be heard (speech to text failed): the buttons remain.
    func giveUp() {
        voice?.stop()
        closeMic()
        go(.buttons)
    }

    /// The talk keys answer too: they take over the microphone and the turn.
    func talkKey(down: Bool) {
        voice?.stop()
        closeMic()
        if down { go(.hearing) } else { check() }
    }

    /// Answered, withdrawn or timed out.
    func end() {
        turn += 1
        voice?.stop()
        closeMic()
    }

    private func closeMic() {
        guard micOpen else { return }
        micOpen = false
        mic?.close()
        onLevel(0)
    }
}
