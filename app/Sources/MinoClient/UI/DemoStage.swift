import AppKit
import SwiftUI

/// A self-contained backdrop for overlay demos and screenshots: an Altitude
/// sky with a small search card, so captures never include the user's own
/// windows. Used by `mino-client overlay-demo` and the app's onboarding preview.
public struct DemoStageView: View {
    @ObservedObject var card: DemoCard
    public init(card: DemoCard) { self.card = card }

    public var body: some View {
        ZStack {
            Theme.Gradient.altitude
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Circle().fill(Color(nsColor: NSColor(hex: 0xFF5F57))).frame(width: 11, height: 11)
                    Circle().fill(Color(nsColor: NSColor(hex: 0xFEBC2E))).frame(width: 11, height: 11)
                    Circle().fill(Color(nsColor: NSColor(hex: 0x28C840))).frame(width: 11, height: 11)
                    Spacer()
                }
                Text("Directory").font(Theme.Typography.title).foregroundStyle(Color(nsColor: NSColor(hex: 0x15171C)))
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.gray)
                        Text(card.query.isEmpty ? "Search" : card.query)
                            .font(Theme.Typography.body)
                            .foregroundStyle(card.query.isEmpty ? Color.gray : Color(nsColor: NSColor(hex: 0x15171C)))
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .frame(width: 220, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7).fill(.white))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(card.query.isEmpty ? Color.black.opacity(0.12) : Color.black.opacity(0.35), lineWidth: card.query.isEmpty ? 0.5 : 1.5))
                    Text("Search").font(Theme.Typography.headline).foregroundStyle(Color(nsColor: NSColor(hex: 0x15171C)))
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: NSColor(hex: 0xF2F3F5))))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.black.opacity(0.12), lineWidth: 0.5))
                }
                Text(card.result).font(Theme.Typography.mono).foregroundStyle(Color(nsColor: NSColor(hex: 0x5A606C)))
                Spacer()
            }
            .padding(16)
            .frame(width: 360, height: 190)
            .background(
                RoundedRectangle(cornerRadius: 12).fill(.white)
                    .shadow(color: Color(white: 0, opacity: 0.18), radius: 20, y: 12)
            )
            .environment(\.colorScheme, .light)
            .offset(x: -60, y: -20)
        }
    }
}

public final class DemoCard: ObservableObject {
    @Published public var query = ""
    @Published public var result = "No search yet"
    public init() {}
}

/// A risky step waiting for the user: the stage, the amber companion on the
/// Search button and the countdown pill. A still picture for the README.
public struct ConfirmSceneView: View {
    let card = DemoCard()
    public init() { card.query = "Jev" }
    public var body: some View {
        ZStack(alignment: .topLeading) {
            DemoStageView(card: card)
            BuddyView(state: .waiting).position(x: 316 - 3 + 14, y: 152 - 3 + 14)
            ConfirmPill(summary: "Press Search", remaining: 30, total: 30, onApprove: { _ in }, onCancel: {})
                .environment(\.colorScheme, .light)
                .position(x: 329, y: 152 + 13 + Theme.Buddy.pillGap + 17)
        }
        .frame(width: 600, height: 360)
    }
}

/// Every buddy state side by side, with its pill, like the design strip.
public struct BuddySheetView: View {
    /// A fixed moment, for a still picture; nil runs live.
    let moment: Double?
    public init(moment: Double? = nil) { self.moment = moment }

    struct Tile { let state: BuddyState; var mood: BuddyMood = .awake; let title, note: String; var pill: String? }
    static let rows: [[Tile]] = [
        [
            Tile(state: .listening, title: "Listening", note: "Smiles and nods along", pill: "Listening"),
            Tile(state: .thinking, title: "Thinking", note: "Looks up, shimmers", pill: "Thinking"),
            Tile(state: .working, title: "Working", note: "Flies, leaves a trail", pill: "Working"),
            Tile(state: .done, title: "Done", note: "Landed, verified", pill: "Done"),
        ],
        [
            Tile(state: .idle, title: "Idle", note: "Follows your cursor"),
            Tile(state: .idle, mood: .asleep(30.9), title: "Napping", note: "When it stays quiet"),
            Tile(state: .idle, mood: .woken(0.14), title: "Waking up", note: "The bubble pops"),
            Tile(state: .idle, mood: .music(3), title: "Music", note: "Between naps"),
        ],
        [
            Tile(state: .waiting, title: "Waiting", note: "Asks you first", pill: "Waiting for you"),
            Tile(state: .paused, title: "Paused", note: "Amber and still", pill: "Paused"),
            Tile(state: .error, title: "Error", note: "One shake, plain words", pill: "Can't find it"),
        ],
    ]

    public var body: some View {
        if let moment {
            sheet(moment)
        } else {
            TimelineView(.animation) { sheet($0.date.timeIntervalSinceReferenceDate) }
        }
    }

    func sheet(_ t: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Self.rows.indices, id: \.self) { r in
                HStack(spacing: 12) {
                    ForEach(Self.rows[r], id: \.title) { tile($0, t) }
                }
            }
        }
        .frame(width: 708)
        .padding(16)
        .background(Theme.Palette.surfaceSunken)
    }

    func tile(_ s: Tile, _ t: Double) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Theme.Palette.surfaceSunken
                VStack(spacing: 14) {
                    BuddyView(state: s.state, micLevel: 0.45 + 0.35 * sin(t * 5), time: t, mood: s.mood)
                        .scaleEffect(1.8)
                        .frame(width: 48, height: 48)
                        .offset(y: s.pill == nil ? 18 : 0)
                    if let pill = s.pill {
                        LabelPill(state: s.state, text: pill, time: t, onStop: {})
                    } else {
                        Color.clear.frame(height: 26)
                    }
                }
            }
            .frame(height: 124)
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title).font(Theme.Typography.headline).foregroundStyle(Theme.Palette.ink)
                Text(s.note).font(Theme.Typography.callout).foregroundStyle(Theme.Palette.ink2)
            }
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .topLeading)
            .padding(10)
        }
        .frame(maxWidth: .infinity)
        .background(Theme.Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(Theme.Palette.hairline, lineWidth: 0.5))
    }
}
