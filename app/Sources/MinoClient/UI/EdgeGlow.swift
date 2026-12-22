import AppKit
import MinoCore
import QuartzCore

/// While a task runs, the whole screen shows it: its edges glow sky blue, and
/// a soft band of light crosses it when Mino takes a fresh look. Still and
/// dimmer while Mino waits for an answer.
///
/// One click-through panel per display, behind the companion and the drawings.
/// It is never in the frames the model gets, even when the model may see Mino:
/// light over the whole screen would change every target under it.
/// Core Animation runs it all; nothing is redrawn per frame.
final class EdgeGlow {
    enum Look: Equatable { case off, working, waiting }

    static let fadeIn = Theme.Duration.base, fadeOut = Theme.Duration.slow
    /// Opacity of the breathing edge, and of the still one.
    static let breath = (low: 0.6, high: 1.0), still = 0.7
    static let sweepSeconds = 1.6, sweepEvery = 4.0

    var enabled = true
    var panels: [OverlayPanel] = []
    /// What each display shows; only a change touches a layer.
    private(set) var looks: [CGDirectDisplayID: Look] = [:]
    private var lastState: BuddyState = .idle
    private(set) var lastSweep = -Double.infinity

    static func look(state: BuddyState, enabled: Bool, visible: Bool) -> Look {
        guard enabled, visible else { return .off }
        switch state {
        case .thinking, .working: return .working
        case .waiting: return .waiting
        default: return .off
        }
    }

    func rebuild() {
        hide()
        panels = NSScreen.screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let p = OverlayPanel(screen: screen, displayID: id)
            p.contentView = EdgeGlowView(frame: CGRect(origin: .zero, size: screen.frame.size))
            p.orderFrontRegardless()
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: true)
            return p
        }
    }

    func hide() {
        for p in panels {
            p.orderOut(nil)
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: false)
        }
        panels = []
        looks = [:]
    }

    /// One frame (main thread, 60 Hz).
    func step(_ model: BuddyModel, now t: Double) {
        let look = Self.look(state: model.state, enabled: enabled, visible: model.visible)
        // The display Mino works on: where the companion is.
        let on = look == .off ? nil : OverlayGeometry.display(for: model.pose.tip, in: panels.map(\.geometry))?.id
        for p in panels {
            let l = p.displayID == on ? look : .off
            guard looks[p.displayID, default: .off] != l else { continue }
            looks[p.displayID] = l
            (p.contentView as? EdgeGlowView)?.show(l)
        }
        let looksAgain = model.state == .thinking && lastState != .thinking
        lastState = model.state
        if looksAgain, look == .working, !Theme.Motion.reduce, t - lastSweep >= Self.sweepEvery,
           let v = panels.first(where: { $0.displayID == on })?.contentView as? EdgeGlowView {
            lastSweep = t
            v.sweep()
        }
    }
}

private extension OverlayPanel {
    var geometry: DisplayGeometry {
        let b = CGDisplayBounds(displayID)
        return DisplayGeometry(id: displayID, x: b.minX, y: b.minY, widthPt: b.width, heightPt: b.height, scale: 1)
    }
}

final class EdgeGlowView: NSView {
    let edge = CALayer(), band = CAGradientLayer()
    static let reach = 84  // points the light reaches into the screen

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        edge.contents = Self.image
        edge.contentsCenter = CGRect(x: 0.5, y: 0.5, width: 0, height: 0)  // the middle pixel stretches
        edge.frame = bounds
        edge.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        edge.opacity = 0
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        let c = Self.tint
        band.colors = [c.copy(alpha: 0)!, c.copy(alpha: 0.20)!, CGColor(red: 1, green: 1, blue: 1, alpha: 0.16), c.copy(alpha: 0.20)!, c.copy(alpha: 0)!]
        band.locations = [0, 0.38, 0.5, 0.62, 1]
        band.opacity = 0
        layer?.addSublayer(band)
        layer?.addSublayer(edge)
    }
    required init?(coder: NSCoder) { nil }

    static let tint = CGColor(srgbRed: 0x35 / 255, green: 0xA4 / 255, blue: 1, alpha: 1)

    /// Light that falls off from the edge: one small square, stretched to any screen.
    static let image: CGImage? = {
        let n = reach * 2 + 1, half = Double(n) / 2, corner = 22.0
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let px = ctx.data?.bindMemory(to: UInt8.self, capacity: n * n * 4) else { return nil }
        let rgb = (tint.components ?? [0, 0, 1]).prefix(3).map { $0 }
        for y in 0..<n {
            for x in 0..<n {
                // Distance from the inside of a rounded rectangle.
                let qx = abs(Double(x) + 0.5 - half) - half + corner, qy = abs(Double(y) + 0.5 - half) - half + corner
                let d = corner - min(max(qx, qy), 0) - hypot(max(qx, 0), max(qy, 0))
                let fall = pow(max(0, min(1, 1 - d / Double(reach))), 2.4)
                let a = 0.58 * fall + 0.26 * (1 - min(3, max(0, d)) / 3)  // a brighter line right at the edge
                let i = (y * n + x) * 4
                for k in 0..<3 { px[i + k] = UInt8((rgb[k] * a * 255).rounded()) }
                px[i + 3] = UInt8((a * 255).rounded())
            }
        }
        return ctx.makeImage()
    }()

    func show(_ look: EdgeGlow.Look) {
        let from = Double(edge.presentation()?.opacity ?? edge.opacity)
        let breathes = look == .working && !Theme.Motion.reduce
        let to = look == .off ? 0 : breathes ? EdgeGlow.breath.high : EdgeGlow.still
        edge.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.opacity = Float(to)
        CATransaction.commit()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = look == .off ? EdgeGlow.fadeOut : EdgeGlow.fadeIn
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        edge.add(fade, forKey: "fade")
        if look == .off { band.removeAllAnimations() }
        guard breathes else { return }
        let b = CABasicAnimation(keyPath: "opacity")
        b.fromValue = EdgeGlow.breath.high
        b.toValue = EdgeGlow.breath.low
        b.duration = Theme.Buddy.breathPeriod / 2
        b.autoreverses = true
        b.repeatCount = .infinity
        b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        b.beginTime = edge.convertTime(CACurrentMediaTime(), from: nil) + fade.duration
        edge.add(b, forKey: "breath")
    }

    /// Mino looks at the screen: a band of light crosses it once.
    func sweep() {
        let w = max(320, bounds.width * 0.36)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        band.transform = CATransform3DIdentity
        band.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height * 1.5)
        band.position = CGPoint(x: -w, y: bounds.midY)
        band.transform = CATransform3DMakeRotation(-.pi / 10, 0, 0, 1)
        CATransaction.commit()
        let move = CABasicAnimation(keyPath: "position.x")
        let out = w / 2 + bounds.height * 0.3  // past the edge, with its lean
        move.fromValue = -out
        move.toValue = bounds.width + out
        let show = CAKeyframeAnimation(keyPath: "opacity")
        show.values = [0, 1, 1, 0]
        show.keyTimes = [0, 0.15, 0.8, 1]
        let all = CAAnimationGroup()
        all.animations = [move, show]
        all.duration = EdgeGlow.sweepSeconds
        all.timingFunction = CAMediaTimingFunction(controlPoints: 0.77, 0, 0.175, 1)
        band.add(all, forKey: "sweep")
    }
}
