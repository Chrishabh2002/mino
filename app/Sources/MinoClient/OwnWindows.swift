import CoreGraphics
import Foundation

/// Mino's own windows as the drive-mode click check sees them. AppKit
/// state lives on the main thread, but commands run on the input queue, and
/// `ClientSession.halt` waits on that queue from main, so the check cannot
/// ask main. The overlay publishes here instead and the check reads a copy.
public enum OwnWindows {
    private static let lock = NSLock()
    private static var clickThrough: Set<Int> = []
    private static var takingClicks: [String: [CGRect]] = [:]

    /// Record whether window `number` ignores mouse events right now.
    public static func set(_ number: Int, ignoresMouseEvents: Bool) {
        guard number > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        if ignoresMouseEvents { clickThrough.insert(number) } else { clickThrough.remove(number) }
    }

    /// Parts of click-through windows that still take clicks (Quartz global
    /// points), e.g. the overlay's pill, which turns mouse events on as soon
    /// as the pointer reaches it. Each `source` (the pill, the drawings)
    /// keeps its own list.
    public static func setTakingClicks(_ rects: [CGRect], source: String = "pill") {
        lock.lock()
        defer { lock.unlock() }
        takingClicks[source] = rects
    }

    public static func snapshot() -> (clickThrough: Set<Int>, takingClicks: [CGRect]) {
        lock.lock()
        defer { lock.unlock() }
        return (clickThrough, yields > 0 ? [] : takingClicks.keys.sorted().flatMap { takingClicks[$0] ?? [] })
    }

    /// Mino is clicking: the pill and the drawings let clicks through until it
    /// is done. They sit right under what it clicks, and its own clicks never
    /// count on them anyway (OverlayPanel.dropsInjected), so the click was lost.
    private static var yields = 0
    public static var yielding: Bool {
        lock.lock()
        defer { lock.unlock() }
        return yields > 0
    }

    /// Waits for the panels to let go when one takes clicks now (they follow
    /// at 60 Hz on the main thread).
    public static func yieldClicks() {
        lock.lock()
        yields += 1
        let wait = takingClicks.values.contains { !$0.isEmpty }
        lock.unlock()
        if wait { usleep(40_000) }
    }

    /// A little later: the window server may still be delivering the click.
    public static func takeClicksAgain(after delay: Double = 0.08) {
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) {
            lock.lock()
            yields = max(0, yields - 1)
            lock.unlock()
        }
    }

    /// The drawing layer's windows and whether frames may show them
    /// (Settings > Drawings: "Let the model see its drawings"). Read by the
    /// capture filter.
    private static var drawWindows: [UInt32] = []
    private static var drawVisible = true

    public static func setDrawWindows(_ ids: [UInt32], visible: Bool) {
        lock.lock()
        defer { lock.unlock() }
        drawWindows = ids
        drawVisible = visible
    }

    public static func drawLayer() -> (ids: [UInt32], visible: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (drawWindows, drawVisible)
    }
}
