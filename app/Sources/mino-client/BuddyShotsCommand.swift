import AppKit
import MinoClient
import SwiftUI

/// `mino-client buddy-shots --out DIR`: every state of the companion and the
/// logo mark, rendered offscreen in light and dark. Nothing on screen is read.
enum BuddyShotsCommand {
    @MainActor
    static func run(_ args: Args) {
        guard let out = args.options["out"] else { fail("buddy-shots: --out DIR") }
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: out)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for dark in [false, true] {
                var failed: Error?
                NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                    do { try pair(dark: dark, in: dir) } catch { failed = error }
                }
                if let failed { throw failed }
            }
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                try? save(ConfirmSceneView(), CGSize(width: 600, height: 360), dir.appendingPathComponent("confirm-light.png"))
                Theme.Buddy.onScreen = .large
                for m in TaskSceneView.Moment.allCases {
                    let scene = TaskSceneView(m).environment(\.colorScheme, .light)
                    for _ in 0..<2 {  // the second time the pill knows its size, as on the next frame on screen
                        try? save(scene, TaskSceneView.size, dir.appendingPathComponent("task-\(m).png"))
                    }
                }
            }
        } catch { fail("buddy-shots: \(error)") }
        print("wrote \(dir.path)")
    }

    @MainActor
    static func pair(dark: Bool, in dir: URL) throws {
        let theme = dark ? "dark" : "light", scheme: ColorScheme = dark ? .dark : .light
        try save(BuddySheetView(moment: 100.35).environment(\.colorScheme, scheme), CGSize(width: 740, height: 608),
                 dir.appendingPathComponent("states-\(theme).png"))
        let marks = HStack(spacing: 40) { ForEach([16, 28, 36, 96], id: \.self) { LogoMark(size: CGFloat($0)) } }
        try save(marks.frame(width: 420, height: 180).background(Theme.Palette.surface).environment(\.colorScheme, scheme),
                 CGSize(width: 420, height: 180), dir.appendingPathComponent("marks-\(theme).png"))
    }

    @MainActor
    static func save<V: View>(_ v: V, _ size: CGSize, _ url: URL) throws {
        guard let image = DrawShots.render(v, size: size, scale: 2) else { fail("buddy-shots: nothing rendered") }
        try DrawShots.writePNG(image, to: url)
    }
}
