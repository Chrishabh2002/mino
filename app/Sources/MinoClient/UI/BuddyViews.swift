import AppKit
import MinoCore
import SwiftUI

/// The Drop, the outline of Mino's logo: a round part (`radius` at `center` in
/// a 28 pt box) that narrows to a soft tip at (3, 3), which is the hotspot.
public struct DropShape: Shape {
    public static let center = CGPoint(x: 16, y: 16)
    public static let radius: CGFloat = 10.42
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let k = rect.width / 28, c = Self.center, r = Self.radius
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        // Both sides leave the circle at a tangent.
        let a = atan2(5.87 - c.y, 18.46 - c.x), b = atan2(18.46 - c.y, 5.87 - c.x)
        var path = Path()
        path.move(to: p(5.61, 2.75))
        path.addLine(to: p(18.46, 5.87))
        path.addArc(center: p(c.x, c.y), radius: r * k, startAngle: .radians(a), endAngle: .radians(b), clockwise: false)
        path.addLine(to: p(2.75, 5.61))
        path.addQuadCurve(to: p(5.61, 2.75), control: p(1.82, 1.82))
        path.closeSubpath()
        return path
    }
}

/// Inner glyph, in place of the face: "!".
struct BuddyGlyph: View {
    let state: BuddyState
    var k: CGFloat = 1
    var body: some View {
        Group {
            switch state {
            case .error:
                Text("!").font(.system(size: 10 * k, weight: .heavy))
            default:
                EmptyView()
            }
        }
        .foregroundStyle(.white)
        .position(x: 16 * k, y: 16 * k)
        .transition(.scale.combined(with: .opacity))
    }
}

/// The companion body with its state effects, `size` square. In 28ths of it the tip is at (3, 3).
public struct BuddyView: View {
    public let state: BuddyState
    public var micLevel: Double = 0
    public var time: Double = 0
    public var breath: Double = 0
    public var burst: Double? = nil  // seconds since a done burst started
    public var mood: BuddyMood = .awake  // only while idle
    public var ask = AskPhase.buttons  // only while waiting
    /// Drawn at this size, not zoomed to it, so it stays sharp.
    public var size: CGFloat = Theme.Buddy.size

    public init(state: BuddyState, micLevel: Double = 0, time: Double = 0, breath: Double = 0, burst: Double? = nil,
                mood: BuddyMood = .awake, ask: AskPhase = .buttons, size: CGFloat = Theme.Buddy.size)
    {
        self.size = size
        self.state = state
        self.micLevel = micLevel
        self.time = time
        self.breath = breath
        self.burst = burst
        self.mood = state == .idle ? mood : .awake
        self.ask = state == .waiting ? ask : .buttons
    }

    /// The microphone is open: for a request, or for an answer.
    var hears: Bool { state == .listening || ask == .listening || ask == .hearing }

    /// Nil when a glyph stands in for the face.
    var face: BuddyFace? {
        let still = Theme.Motion.reduce
        func make(_ e: BuddyFace.Eyes, _ smile: Double) -> BuddyFace {
            BuddyFace(eyes: e, smile: smile, mood: mood, time: time, still: still)
        }
        switch state {
        case .error: return nil
        case .waiting:  // it looks at you, and waits for a word
            var f = make(ask == .checking ? .open(CGVector(dx: 5, dy: -9)) : ask == .hearing ? .happy : .open(CGVector(dx: 0, dy: -4)), 7)
            f.asks = true
            f.talks = ask == .asking
            return f
        case .paused:  // it keeps still: no blink, no bubble
            var f = make(.shut, 6)
            f.still = true
            return f
        case .listening, .done: return make(.happy, 12)
        case .thinking: return make(.open(CGVector(dx: still ? 5 : 6 * sin(2 * .pi * time / 2.4), dy: -9)), 5)
        case .working: return make(.open(.zero), 9)
        case .idle:
            switch mood {
            case .asleep: return make(.shut, 6)
            case .music: return make(.happy, 10)
            case .woken(let t):  // wide awake, a look left and right
                return make(.open(CGVector(dx: still || t < 0.5 ? 0 : 8 * sin(2 * .pi * (t - 0.5) / 0.9), dy: 0)), 6)
            case .awake: return make(.open(.zero), 9)
            }
        }
    }

    /// The whole body leans: it nods to the voice and the music, and slumps asleep.
    var lean: Double {
        guard !Theme.Motion.reduce else { return 0 }
        switch (state, mood) {
        case (.waiting, _) where !hears: return 7 + 1.5 * sin(2 * .pi * time / 3.6)  // a tilted, asking head
        case (.listening, _), (.waiting, _): return (3 + 5 * min(1, micLevel)) * sin(2 * .pi * time / 1.6)
        case (.idle, .music): return 7 * sin(2 * .pi * time / 1.44)
        case (.idle, .asleep(let t)): return 6 * min(1, t / 1.5)
        default: return 0
        }
    }

    /// Up for a moment: the start after a nap.
    var hop: Double {
        guard !Theme.Motion.reduce, case .woken(let t) = mood else { return 0 }
        return BuddyRest.hop(t)
    }

    var glow: (Color, CGFloat, CGFloat) {
        switch state {
        case .error: return (Theme.Palette.cutaway.opacity(0.4), 6, 4)
        case .working: return (Theme.Palette.canopy.opacity(0.55), 10, 6)
        default: return (Theme.Palette.canopy.opacity(0.40), 6, 4)
        }
    }

    public var body: some View {
        let reduce = Theme.Motion.reduce, k = size / Theme.Buddy.size
        ZStack {
            if hears {
                let lv = micLevel
                Circle().stroke(Theme.Palette.canopy, lineWidth: 1.6 * k)
                    .frame(width: 22 * k, height: 22 * k)
                    .scaleEffect(reduce ? 1.3 : 1 + lv * 0.9)
                    .opacity(reduce ? 0.2 + lv * 0.5 : 0.55)
                    .position(x: 16 * k, y: 16 * k)
                if !reduce {
                    Circle().stroke(Theme.Palette.canopy, lineWidth: 1.2 * k)
                        .frame(width: 22 * k, height: 22 * k)
                        .scaleEffect(1.3 + lv * 1.3)
                        .opacity(0.22)
                        .position(x: 16 * k, y: 16 * k)
                }
            }
            if let b = burst, b < 0.6 {
                Circle().stroke(Theme.Palette.landed, lineWidth: 2 * k)
                    .frame(width: 22 * k, height: 22 * k)
                    .scaleEffect(0.6 + 1.6 * (b / 0.6))
                    .opacity(0.5 * (1 - b / 0.6))
                    .position(x: 16 * k, y: 16 * k)
            }
            ZStack {
                if case .music = mood { HeadphoneBand() }
                // Two stacked bodies so state colour crossfades instead of interpolating gradients.
                GlassDrop().opacity(state.usesCanopy ? 1 : 0)
                GlassDrop(state: state).opacity(state.usesCanopy ? 0 : 1)
                if state == .thinking {
                    ShimmerBand(time: time, k: k).frame(width: size, height: size).clipped().mask(DropShape())
                }
                if Theme.Accessibility.increaseContrast {
                    DropShape().stroke(Theme.Palette.ink.opacity(0.6), lineWidth: 2.6 * k)
                }
                DropShape().stroke(.white.opacity(0.95), lineWidth: 1.3 * k)
                if face == nil { BuddyGlyph(state: state, k: k) }
            }
            .frame(width: size, height: size)
            // An overlay: the face's canvas is wider than the drop and must not stretch it.
            .overlay { face?.frame(width: size + 2 * BuddyFace.margin * k, height: size + 2 * BuddyFace.margin * k) }
            .scaleEffect(x: 1 - 0.05 * hop, y: 1 + 0.07 * hop, anchor: .bottom)
            .rotationEffect(.degrees(lean), anchor: UnitPoint(x: 16 / 28, y: 24 / 28))
            .offset(y: -3 * k * hop)
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .shadow(color: glow.0, radius: glow.1 * k, y: glow.2 * k)
        .scaleEffect(1 + 0.035 * breath, anchor: UnitPoint(x: 16 / 28, y: 16 / 28))
        .offset(y: -1.5 * k * breath)
        .animation(.easeInOut(duration: Theme.Duration.fast), value: state)
        .accessibilityHidden(true)
    }
}

extension BuddyState {
    var usesCanopy: Bool { self != .error }
}

/// A light band sweeping across at 115 degrees every 1.1 s.
struct ShimmerBand: View {
    let time: Double
    var k: CGFloat = 1
    var body: some View {
        let phase: Double = time.truncatingRemainder(dividingBy: 1.1) / 1.1
        let colors: [Color] = [Color.clear, Color.white.opacity(0.8), Theme.Palette.sky.opacity(0.5), Color.clear]
        let x: CGFloat = (-24 + 48 * CGFloat(phase)) * k
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            .frame(width: 14 * k, height: 48 * k)
            .rotationEffect(.degrees(25))
            .offset(x: x)
            .frame(width: 28 * k, height: 28 * k)
    }
}

/// Capsule under the buddy: state dot, word, stop button.
public struct LabelPill: View {
    public let state: BuddyState
    public let text: String
    public var time: Double = 0
    public var onStop: () -> Void

    public init(state: BuddyState, text: String, time: Double = 0, onStop: @escaping () -> Void) {
        self.state = state
        self.text = text
        self.time = time
        self.onStop = onStop
    }

    public var body: some View {
        HStack(spacing: 7) {
            Circle().fill(state.dot).frame(width: 6, height: 6)
                .opacity(state == .listening ? 0.55 + 0.45 * cos(2 * .pi * time / 1.2) : 1)
            labelText
            Button(action: onStop) {
                ZStack {
                    Circle().fill(Theme.Palette.ink.opacity(0.10))
                    RoundedRectangle(cornerRadius: 1.5).fill(Theme.Palette.ink).frame(width: 7, height: 7)
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop task")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 26)
        .floatingSurface(Capsule(), material: .ultraThinMaterial)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mino, \(text)")
    }

    @ViewBuilder var labelText: some View {
        let t = Text(text).font(Theme.Typography.label).foregroundStyle(Theme.Palette.ink)
        if state == .thinking && !Theme.Motion.reduce {
            let phase = time.truncatingRemainder(dividingBy: 1.1) / 1.1
            t.overlay(
                LinearGradient(stops: [.init(color: .clear, location: max(0, phase - 0.25)),
                                       .init(color: Theme.Palette.sky, location: phase),
                                       .init(color: .clear, location: min(1, phase + 0.25))],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(t)
            )
        } else {
            t.contentTransition(.interpolate)
        }
    }
}

/// A critical step waits for the user. It replaces the label pill: the question
/// in plain words, what to do about it, the exact step, and No / Yes. The
/// ring is the time left to answer; its icon says whether Mino speaks, listens
/// or reads the answer. An older brain sends no question: then the step is the
/// headline.
public struct ConfirmPill: View {
    public let summary: String
    public let remaining: Double
    public let total: Double
    public var question: ConfirmRequest.Question?
    public var phase = AskPhase.buttons
    public var heard: String?
    public var micLevel = 0.0
    public var hovering = false
    public var onApprove: (BuddyModel.ConfirmSource) -> Void
    public var onCancel: () -> Void

    public init(summary: String, remaining: Double, total: Double, question: ConfirmRequest.Question? = nil,
                phase: AskPhase = .buttons, heard: String? = nil, micLevel: Double = 0, hovering: Bool = false,
                onApprove: @escaping (BuddyModel.ConfirmSource) -> Void, onCancel: @escaping () -> Void)
    {
        self.summary = summary
        self.remaining = remaining
        self.total = total
        self.question = question
        self.phase = phase
        self.heard = heard
        self.micLevel = micLevel
        self.hovering = hovering
        self.onApprove = onApprove
        self.onCancel = onCancel
    }

    var secs: Int { Int(remaining.rounded(.up)) }
    var lang: String { question?.lang ?? "en" }
    var caption: String { AskWords.caption(phase, lang: lang, heard: heard) }
    var no: String { question == nil ? "Cancel" : AskWords.no(lang) }
    var yes: String { question == nil ? "Do it" : AskWords.yes(lang) }

    public var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                ring
                VStack(alignment: .leading, spacing: 2) {
                    Text(question?.text ?? summary)
                        .font(Theme.Typography.headline).foregroundStyle(Theme.Palette.ink)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(caption).font(Theme.Typography.callout).foregroundStyle(Theme.Palette.ink2).lineLimit(1)
                    if question != nil {
                        // "Step:" because "press return" alone reads like something to do.
                        Text("Step: \(summary)").font(Theme.Typography.mono).foregroundStyle(Theme.Palette.ink2)
                            .lineLimit(1).truncationMode(.middle).help(summary)
                    }
                }
                .frame(maxWidth: 300, alignment: .leading)
            }
            HStack(spacing: 8) {
                Button(no, action: onCancel)
                    .buttonStyle(PillTextButton(prominent: false))
                    .keyboardShortcut(.cancelAction)
                // No Return shortcut: a Return still on its way from the agent's
                // own typed line must never approve. Esc still says no.
                Button(yes) { onApprove(Self.buttonSource()) }
                    .buttonStyle(PillTextButton(prominent: true))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .floatingSurface(RoundedRectangle(cornerRadius: 18, style: .continuous), material: .ultraThinMaterial)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(question?.text ?? "Mino wants to \(summary.lowercased()).") \(caption). \(secs) seconds left")
        .accessibilityAction(named: no, onCancel)
        .accessibilityAction(named: yes) { onApprove(.accessibility) }
    }

    /// The time left, around what Mino does now.
    var ring: some View {
        ZStack {
            // The user's voice: it grows while somebody speaks.
            Circle().fill(Theme.Palette.canopy.opacity(phase == .listening || phase == .hearing ? 0.16 : 0))
                .scaleEffect(Theme.Motion.reduce ? 1 : 1 + 0.28 * min(1, micLevel))
            Circle().stroke(Theme.Palette.ink.opacity(0.12), lineWidth: 2.5)
            Circle().trim(from: 0, to: total > 0 ? min(1, remaining / total) : 0)
                .stroke(Theme.Palette.canopy.opacity(hovering ? 0.5 : 1), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let icon {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.Palette.canopy)
            } else {
                Text("\(secs)").font(Theme.Typography.monoStrong).foregroundStyle(Theme.Palette.ink)
            }
        }
        .frame(width: 30, height: 30)
        .animation(.easeOut(duration: Theme.Duration.fast), value: phase)
    }

    var icon: String? {
        switch phase {
        case .asking: return "speaker.wave.2.fill"
        case .listening, .hearing: return "mic.fill"
        case .checking: return "ellipsis"
        case .buttons: return nil
        }
    }

    /// A click, or a key on the focused button (full keyboard access).
    static func buttonSource() -> BuddyModel.ConfirmSource {
        switch (NSApp as NSApplication?)?.currentEvent?.type {
        case .keyDown?, .keyUp?: return .key
        default: return .click
        }
    }
}

struct PillTextButton: ButtonStyle {
    let prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(Theme.Typography.headline)
            .foregroundStyle(prominent ? .white : Theme.Palette.ink)
            .frame(minWidth: 28)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(prominent ? (pressed ? Theme.Palette.actionDeep : Theme.Palette.action)
                : Theme.Palette.ink.opacity(pressed ? 0.16 : 0.08)))
            .contentShape(Capsule())
    }
}

/// Rounded bubble with a tail toward the buddy.
public struct BubbleShape: Shape {
    public var tailOnLeft: Bool
    public func path(in r: CGRect) -> Path {
        let tail: CGFloat = 8
        let rect = CGRect(x: tailOnLeft ? r.minX + tail : r.minX, y: r.minY, width: r.width - tail, height: r.height)
        var p = Path(roundedRect: rect, cornerRadius: min(Theme.Radius.bubble, rect.height / 2), style: .continuous)
        let cy = r.midY
        if tailOnLeft {
            p.move(to: CGPoint(x: rect.minX + 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: cy), control: CGPoint(x: rect.minX - 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.minX + 1, y: cy + 5), control: CGPoint(x: rect.minX - 2, y: cy + 1))
        } else {
            p.move(to: CGPoint(x: rect.maxX - 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: cy), control: CGPoint(x: rect.maxX + 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.maxX - 1, y: cy + 5), control: CGPoint(x: rect.maxX + 2, y: cy + 1))
        }
        return p
    }
}

public struct SpeechBubble: View {
    public let bubble: BuddyModel.Bubble
    public let time: Double
    public let tailOnLeft: Bool

    public var body: some View {
        let shown = String(bubble.text.prefix(bubble.visible(at: time)))
        HStack(spacing: 1) {
            Text(shown)
                .font(Theme.Typography.bubble)
                .foregroundStyle(bubble.style == .transcript ? Theme.Palette.ink2 : Theme.Palette.ink)
            if bubble.style == .transcript {
                Rectangle().fill(Theme.Palette.canopy).frame(width: 1.5, height: 15)
                    .opacity(time.truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0)
            }
        }
        .lineLimit(4)
        .frame(maxWidth: 240 - 24, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 9)
        .padding(.leading, 12 + (tailOnLeft ? 8 : 0))
        .padding(.trailing, 12 + (tailOnLeft ? 0 : 8))
        .floatingSurface(BubbleShape(tailOnLeft: tailOnLeft), material: .regularMaterial)
        .opacity(bubble.opacity(at: time))
        .offset(y: -4 * (1 - bubble.opacity(at: time)))
        .accessibilityHidden(true)
    }
}
