import AppKit
import Foundation
import SwiftUI
import Testing

@testable import MinoClient

/// The companion's quiet-time routine: it naps, wakes and listens to music
/// only while nobody talks to it and nothing runs.
@Suite struct BuddyMoodTests {
    static let nap = BuddyRest.settle + 5
    static let wake = BuddyRest.settle + BuddyRest.nap + 0.2
    static let song = BuddyRest.settle + BuddyRest.nap + BuddyRest.start + BuddyRest.look + 2

    /// A model on its own clock, quiet since t = 100.
    func quietModel() -> BuddyModel {
        let m = BuddyModel()
        m.advance(pointer: .zero, now: 100)
        return m
    }

    @Test func quietGoesFromRestToNapToWakingToMusicAndRoundAgain() {
        #expect(BuddyRest.mood(quiet: 0) == .awake)
        #expect(BuddyRest.mood(quiet: BuddyRest.settle - 0.01) == .awake)
        #expect(BuddyRest.mood(quiet: BuddyRest.settle) == .asleep(0))
        #expect(BuddyRest.mood(quiet: Self.nap) == .asleep(5))
        guard case .woken(let w) = BuddyRest.mood(quiet: Self.wake) else { Issue.record("not awake"); return }
        #expect(abs(w - 0.2) < 1e-9)
        #expect(BuddyRest.mood(quiet: BuddyRest.settle + BuddyRest.nap + BuddyRest.start + 1) == .awake)
        guard case .music(let s) = BuddyRest.mood(quiet: Self.song) else { Issue.record("no music"); return }
        #expect(abs(s - 2) < 1e-9)
        #expect(BuddyRest.mood(quiet: BuddyRest.settle + BuddyRest.cycle - 1) == .awake)
        guard case .asleep(let again) = BuddyRest.mood(quiet: BuddyRest.settle + BuddyRest.cycle + 5) else { Issue.record("no nap"); return }
        #expect(abs(again - 5) < 1e-9)
    }

    @Test func theBubbleGrowsWithEachBreathAndIsBiggestWhenItPops() {
        #expect(BuddyRest.bubble(0) == 0)
        let sizes = stride(from: 0.0, through: BuddyRest.nap, by: 0.05).map(BuddyRest.bubble)
        #expect(sizes.allSatisfy { $0 >= 0 && $0 <= 1.36 })
        #expect(abs(BuddyRest.bubble(BuddyRest.nap) - 1.35) < 0.01)
        #expect(BuddyRest.hop(0.225) > 0.99)
        #expect(BuddyRest.hop(1) == 0)
    }

    @Test func aQuietCompanionNapsAndThenListensToMusic() {
        let m = quietModel()
        #expect(m.pose.mood == .awake)
        m.advance(pointer: .zero, now: 100 + Self.nap)
        #expect(m.pose.mood == .asleep(5))
        m.advance(pointer: .zero, now: 100 + Self.song)
        guard case .music = m.pose.mood else { Issue.record("no music: \(m.pose.mood)"); return }
    }

    /// The microphone opening is the Listening state: it wakes at once, smiles,
    /// and stays awake however long it stays open.
    @Test func talkingWakesItAtOnceAndAnOpenMicNeverLooksAsleep() {
        let m = quietModel()
        m.advance(pointer: .zero, now: 100 + Self.nap)
        m.set(state: .listening)
        for dt in [0.0, 1, 30, 300, 4000] {
            m.advance(pointer: .zero, now: 100 + Self.nap + dt)
            #expect(m.pose.mood == .awake)
        }
        #expect(BuddyView(state: .listening).face?.eyes == .happy)
        // The quiet starts again only once the microphone closes.
        m.set(state: .idle, text: "")
        let closed = 100 + Self.nap + 4000
        m.advance(pointer: .zero, now: closed + BuddyRest.settle - 1)
        #expect(m.pose.mood == .awake)
        m.advance(pointer: .zero, now: closed + Self.nap)
        #expect(m.pose.mood == .asleep(5))
    }

    @Test(arguments: [BuddyState.thinking, .working, .paused])
    func aRunningTaskKeepsItAwake(state: BuddyState) {
        let m = quietModel()
        m.set(state: state)
        m.advance(pointer: .zero, now: 100 + Self.nap)
        #expect(m.pose.mood == .awake)
    }

    @Test func anAnswerOnScreenKeepsItAwake() {
        let m = quietModel()
        m.bubble = .init(text: "Found Jev.", style: .say, start: 100 + Self.nap)
        m.advance(pointer: .zero, now: 100 + Self.nap)
        #expect(m.pose.mood == .awake)
    }

    @Test func moodsShowOnlyWhileIdle() {
        #expect(BuddyView(state: .idle, mood: .asleep(3)).face?.eyes == .shut)
        #expect(BuddyView(state: .idle, mood: .music(3)).face?.eyes == .happy)
        #expect(BuddyView(state: .listening, mood: .asleep(3)).mood == .awake)
        #expect(BuddyView(state: .working, mood: .music(3)).mood == .awake)
        // Only an error has a glyph instead of a face.
        #expect(BuddyView(state: .error).face == nil)
        #expect(BuddyView(state: .paused).face?.eyes == .shut && BuddyView(state: .paused).face?.still == true)
        #expect(BuddyView(state: .waiting).face?.asks == true)
    }

    /// The tip is the hotspot: the new outline still touches (3, 3), and no
    /// extra may push the drop away from it or resize it.
    @Test func theTipStaysOnTheHotspot() {
        let box = CGRect(x: 0, y: 0, width: 28, height: 28)
        let p = DropShape().path(in: box)
        #expect(p.contains(CGPoint(x: 3.2, y: 3.2)))
        #expect(!p.contains(CGPoint(x: 2.8, y: 2.8)))
        #expect(p.contains(DropShape.center))
        #expect(box.contains(p.boundingRect))
    }

    @MainActor
    @Test(arguments: [BuddyMood.awake, .asleep(20), .woken(0.1), .music(4)])
    func everyMoodTakesTheSameSpace(mood: BuddyMood) {
        let host = NSHostingView(rootView: BuddyView(state: .idle, time: 3, mood: mood))
        #expect(host.fittingSize == CGSize(width: 28, height: 28))
    }

    /// Reported: the companion was too small to see. It is drawn at its size,
    /// not zoomed, and grows away from the tip: the tip stays on the target.
    @MainActor
    @Test(arguments: Theme.Buddy.Size.allCases)
    func itGrowsFromItsTip(size: Theme.Buddy.Size) throws {
        #expect(Theme.Buddy.onScreen == .normal && Theme.Buddy.Size.normal.points >= 2 * Theme.Buddy.size)
        let side = size.points
        #expect(NSHostingView(rootView: BuddyView(state: .listening, micLevel: 1, time: 3, size: side)).fittingSize == CGSize(width: side, height: side))

        defer { Theme.Buddy.onScreen = .normal }
        Theme.Buddy.onScreen = size
        let model = BuddyModel()
        let rest = Theme.Buddy.restOffset
        for i in 0...110 {  // settles at its rest place by the pointer
            model.advance(pointer: CGPoint(x: 150 - rest.width, y: 150 - rest.height), now: 100 + Double(i) / 60)
        }
        #expect(abs(model.pose.tip.x - 150) < 0.5 && abs(model.pose.tip.y - 150) < 0.5)
        let view = OverlayRootView(model: model, origin: .zero, size: CGSize(width: 400, height: 300))
        let image = try #require(DrawShots.render(view, size: CGSize(width: 400, height: 300), scale: 1))
        let rep = NSBitmapImageRep(cgImage: image)
        func alpha(_ x: Int, _ y: Int) -> Double { Double(rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) }
        let k = side / 28
        #expect(alpha(150 + Int(2 * k), 150 + Int(2 * k)) > 0.9)  // just inside the tip
        #expect(alpha(150 + Int(21 * k), 150 + Int(13 * k)) > 0.9)  // near the far edge of the body
        #expect(alpha(150 - Int(8 * k), 150 - Int(8 * k)) < 0.1)  // nothing past the tip
    }
}
