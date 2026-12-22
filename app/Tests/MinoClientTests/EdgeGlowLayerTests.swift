import AppKit
import Testing
@testable import MinoClient

/// The real layers of the glow, drawn offscreen: lit at all four edges of any
/// screen shape, clear in the middle, and gone when the task ends.
@MainActor @Suite struct EdgeGlowLayerTests {
    func alpha(_ v: EdgeGlowView) throws -> (_ x: Int, _ y: Int) -> Int {
        let w = Int(v.bounds.width), h = Int(v.bounds.height)
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        v.edge.render(in: ctx)
        let px = Data(bytes: try #require(ctx.data), count: w * h * 4)
        return { x, y in Int(px[(y * w + x) * 4 + 3]) }
    }

    @Test func itLightsAllFourEdgesOfAnyScreen() throws {
        for size in [CGSize(width: 1512, height: 982), CGSize(width: 1080, height: 1920)] {
            let v = EdgeGlowView(frame: CGRect(origin: .zero, size: size))
            let w = Int(size.width), h = Int(size.height)
            v.show(.working)
            #expect(v.edge.opacity == 1 || Theme.Motion.reduce)
            let a = try alpha(v)
            for (x, y) in [(1, h / 2), (w - 2, h / 2), (w / 2, 1), (w / 2, h - 2)] { #expect(a(x, y) > 90, "\(x), \(y)") }
            #expect(a(w / 2, h / 2) == 0)
            v.show(.off)
            #expect(v.edge.opacity == 0 && v.edge.animation(forKey: "breath") == nil)
        }
    }

    @Test func whileItWaitsForAnAnswerTheLightIsStill() {
        let v = EdgeGlowView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        v.show(.waiting)
        #expect(abs(Double(v.edge.opacity) - EdgeGlow.still) < 0.001 && v.edge.animation(forKey: "breath") == nil)
    }
}
