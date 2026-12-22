import SwiftUI

/// The drop's body: sky-blue glass, rose for an error.
public struct GlassDrop: View {
    var state: BuddyState = .idle
    public init(state: BuddyState = .idle) { self.state = state }

    public var body: some View {
        GeometryReader { g in
            let k = g.size.width / 28
            ZStack {
                DropShape().fill(Theme.Gradient.body(for: state))
                DropShape().fill(RadialGradient(colors: [.white.opacity(0.42), .clear], center: UnitPoint(x: 0.66, y: 0.36),
                                                startRadius: 0, endRadius: 11 * k))
                // Light inside the edge, as in the logo.
                DropShape().stroke(.white.opacity(0.75), lineWidth: 3.2 * k).blur(radius: 1.1 * k).mask(DropShape())
            }
        }
    }
}

/// Face, bubble, z's, headphones and notes, in the logo's own coordinates
/// (240 x 240, round part at `logo`, radius `logoRadius`), scaled to the drop.
struct BuddyFace: View {
    enum Eyes: Equatable { case open(CGVector), happy, shut }

    let eyes: Eyes
    /// Half the width of the smile.
    var smile: Double = 6
    /// It has a question: a "?" next to it.
    var asks = false
    /// It says the question now, so the mouth moves.
    var talks = false
    var mood: BuddyMood = .awake
    var time: Double = 0
    var still = false
    /// Extras around the face; the 16 pt mark has no room for them.
    var extras = true

    static let logo = CGPoint(x: 126.2, y: 136.8), logoRadius = 64.8
    static let blue = Color(red: 0.30, green: 0.75, blue: 1), navy = Color(red: 0.03, green: 0.14, blue: 0.48)
    static let pale = Color(red: 0.91, green: 0.97, blue: 1), edge = Color(red: 0.25, green: 0.53, blue: 0.91)

    /// The canvas is wider than the 28 pt drop, so z's and notes are not cut.
    static let margin: CGFloat = 22

    var body: some View {
        Canvas { ctx, size in
            let k = (size.width / (28 + 2 * Self.margin))
            var c = ctx
            c.translateBy(x: (Self.margin + DropShape.center.x) * k, y: (Self.margin + DropShape.center.y) * k)
            let u = DropShape.radius * k / Self.logoRadius
            c.scaleBy(x: u, y: u)
            c.translateBy(x: -Self.logo.x, y: -Self.logo.y)
            face(&c)
            guard extras else { return }
            if asks { question(&c) }
            switch mood {
            case .asleep(let t): bubble(&c, still ? 1 : BuddyRest.bubble(t)); zs(&c)
            case .woken(let t) where !still: pop(&c, t)
            case .music: cups(&c); notes(&c)
            default: break
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    func face(_ c: inout GraphicsContext) {
        for x in [85.0, 159] {
            c.fill(Path(ellipseIn: CGRect(x: x - 10, y: 146, width: 20, height: 12)), with: .color(.white.opacity(0.5)))
        }
        let line = StrokeStyle(lineWidth: 8.5, lineCap: .round)
        for x in [101.0, 143] {
            var p = Path()
            switch eyes {
            case .open(let look):
                // A blink every 4 s.
                let b = time.truncatingRemainder(dividingBy: 4)
                let h = still || b > 0.16 ? 38 : 38 * max(0.14, abs(b - 0.08) / 0.08)
                let r = CGRect(x: x - 9 + look.dx, y: 128 - h / 2 + look.dy, width: 18, height: h)
                c.fill(Path(roundedRect: r, cornerRadius: min(9, h / 2)), with: .color(Self.navy))
            case .happy, .shut:
                let up: CGFloat = eyes == .happy ? -17 : 17
                p.move(to: CGPoint(x: x - 11, y: 131 - up * 0.2))
                p.addQuadCurve(to: CGPoint(x: x + 11, y: 131 - up * 0.2), control: CGPoint(x: x, y: 131 - up * 0.2 + up))
                c.stroke(p, with: .color(Self.navy), style: line)
            }
        }
        var m = Path()
        if talks {
            // Open and shut like syllables, never quite the same twice.
            let open = still ? 0.6 : abs(sin(time * 9.1)) * (0.65 + 0.35 * sin(time * 3.7))
            let h = 5 + 13 * open, w = 19 - 4 * open
            c.fill(Path(ellipseIn: CGRect(x: 122 - w / 2, y: 157 - h / 2, width: w, height: h)), with: .color(Self.navy))
            return
        }
        m.move(to: CGPoint(x: 122 - smile, y: 153))
        m.addQuadCurve(to: CGPoint(x: 122 + smile, y: 153), control: CGPoint(x: 122, y: 153 + smile * 1.25))
        c.stroke(m, with: .color(Self.navy), style: StrokeStyle(lineWidth: 7, lineCap: .round))
    }

    func bubble(_ c: inout GraphicsContext, _ s: Double) {
        guard s > 0.05 else { return }
        // It grows from the corner of the mouth.
        let r = 21 * s, at = CGPoint(x: 160 + 20 * s, y: 166 - 16 * s)
        let p = Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r))
        c.fill(p, with: .color(Self.pale.opacity(0.94)))
        c.stroke(p, with: .color(Self.edge), lineWidth: 3.5)
    }

    /// A "?" where the z's float in its sleep.
    func question(_ c: inout GraphicsContext) {
        let y = 34 + (still ? 0 : 3 * sin(2 * .pi * time / 1.8)), x = 200.0
        var p = Path()
        p.move(to: CGPoint(x: x - 15, y: y - 8))
        p.addCurve(to: CGPoint(x: x + 14, y: y - 6), control1: CGPoint(x: x - 13, y: y - 28), control2: CGPoint(x: x + 14, y: y - 28))
        p.addCurve(to: CGPoint(x: x, y: y + 16), control1: CGPoint(x: x + 14, y: y + 5), control2: CGPoint(x: x, y: y + 4))
        p.move(to: CGPoint(x: x, y: y + 33))
        p.addLine(to: CGPoint(x: x, y: y + 33.5))
        outlined(&c, p, 10, 1)
    }

    /// Three short lines where the bubble popped.
    func pop(_ c: inout GraphicsContext, _ t: Double) {
        guard t < 0.4 else { return }
        var p = Path()
        for (a, b) in [((200.0, 132.0), (211.0, 122.0)), ((207, 152), (221, 152)), ((200, 171), (210, 181))] {
            p.move(to: CGPoint(x: a.0 + 24 * t, y: a.1))
            p.addLine(to: CGPoint(x: b.0 + 24 * t, y: b.1))
        }
        c.stroke(p, with: .color(Self.blue.opacity(1 - t / 0.4)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
    }

    func zs(_ c: inout GraphicsContext) {
        for i in 0..<2 {
            let f = still ? 0.5 : (time / 2.2 + Double(i) / 2).truncatingRemainder(dividingBy: 1)
            let k = (i == 0 ? 1.15 : 0.9) * (0.75 + 0.4 * f)
            let x = (i == 0 ? 178.0 : 208) + 10 * (f - 0.5), y = (i == 0 ? 52.0 : 22) + 30 * (0.5 - f)
            var p = Path()
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + 20 * k, y: y))
            p.addLine(to: CGPoint(x: x, y: y + 22 * k))
            p.addLine(to: CGPoint(x: x + 20 * k, y: y + 22 * k))
            outlined(&c, p, 9, still ? 1 : sin(.pi * f))
        }
    }

    func notes(_ c: inout GraphicsContext) {
        for i in 0..<2 {
            let f = still ? 0.5 : (time / 2.88 + Double(i) / 2).truncatingRemainder(dividingBy: 1)
            let x = (i == 0 ? 208.0 : 22) + 8 * sin(2 * .pi * f), y = (i == 0 ? 58.0 : 214) + 40 * (0.5 - f), a = still ? 1 : sin(.pi * f)
            var stem = Path()
            stem.move(to: CGPoint(x: x + 7, y: y - 2))
            stem.addLine(to: CGPoint(x: x + 7, y: y - 30))
            stem.addQuadCurve(to: CGPoint(x: x + 20, y: y - 18), control: CGPoint(x: x + 10, y: y - 21))
            outlined(&c, stem, 6.5, a)
            c.fill(Path(ellipseIn: CGRect(x: x - 9, y: y - 7, width: 18, height: 14)), with: .color(Self.blue.opacity(a)))
        }
    }

    /// Blue on a white edge: it shows on any window behind it.
    func outlined(_ c: inout GraphicsContext, _ p: Path, _ w: CGFloat, _ a: Double) {
        let s = { StrokeStyle(lineWidth: $0, lineCap: .round, lineJoin: .round) }
        c.stroke(p, with: .color(.white.opacity(a * 0.9)), style: s(w + 7))
        c.stroke(p, with: .color(Self.blue.opacity(a)), style: s(w))
    }

    func cups(_ c: inout GraphicsContext) {
        for x in [57.0, 195] {
            let r = CGRect(x: x - 17, y: 112, width: 34, height: 58)
            c.fill(Path(roundedRect: r, cornerRadius: 17), with: .color(Self.pale))
            c.stroke(Path(roundedRect: r, cornerRadius: 17), with: .color(Self.edge), lineWidth: 4)
            c.fill(Path(roundedRect: r.insetBy(dx: 10.5, dy: 13), cornerRadius: 6.5), with: .color(Self.blue))
        }
    }
}

/// The band of the headphones. It passes behind the drop, so the tip stays whole.
struct HeadphoneBand: View {
    var body: some View {
        Canvas { ctx, size in
            let k = size.width / 28, u = DropShape.radius * k / BuddyFace.logoRadius
            var c = ctx
            c.translateBy(x: DropShape.center.x * k, y: DropShape.center.y * k)
            c.scaleBy(x: u, y: u)
            c.translateBy(x: -BuddyFace.logo.x, y: -BuddyFace.logo.y)
            var p = Path()
            p.move(to: CGPoint(x: 55, y: 140))
            p.addCurve(to: CGPoint(x: 197, y: 140), control1: CGPoint(x: 55, y: 32), control2: CGPoint(x: 197, y: 32))
            c.stroke(p, with: .color(BuddyFace.edge), style: StrokeStyle(lineWidth: 17, lineCap: .round))
            c.stroke(p, with: .color(BuddyFace.pale), style: StrokeStyle(lineWidth: 11, lineCap: .round))
        }
    }
}

/// The logo, standing still: the napping drop. From 24 pt up it has room for
/// the bubble and the z's, which reach a little past `size`.
public struct LogoMark: View {
    let size: CGFloat
    public init(size: CGFloat) { self.size = size }

    public var body: some View {
        let k = size / 28, wide = size + 2 * BuddyFace.margin * k
        ZStack {
            GlassDrop()
            DropShape().stroke(BuddyFace.edge.opacity(0.7), lineWidth: 0.75 * k)
        }
        .frame(width: size, height: size)
        .overlay {
            BuddyFace(eyes: .shut, mood: .asleep(0), still: true, extras: size >= 24).frame(width: wide, height: wide)
        }
        .accessibilityHidden(true)
    }
}
