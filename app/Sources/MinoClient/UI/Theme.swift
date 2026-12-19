import AppKit
import SwiftUI

/// Mino design tokens. Every colour, font,
/// radius, spring and timing used by the overlay and the app comes from here.
public enum Theme {
    /// Light/dark colour from two hex values (alpha optional).
    static func dynamic(_ light: UInt32, _ dark: UInt32, la: CGFloat = 1, da: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { app in
            let isDark = app.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil
            return isDark ? NSColor(hex: dark, alpha: da) : NSColor(hex: light, alpha: la)
        })
    }

    public enum Palette {
        /// The brand blue: accents, links, selected things.
        public static let canopy = dynamic(0x1570DC, 0x3B9BFF)
        public static let canopyHi = dynamic(0x35B0FF, 0x6CC4FF)
        public static let canopySoft = dynamic(0x1570DC, 0x3B9BFF, la: 0.12, da: 0.18)
        /// Behind white text: at least 4.5:1 in light and dark.
        public static let action = dynamic(0x1570DC, 0x1570DC)
        public static let actionDeep = dynamic(0x0F5CC4, 0x0F5CC4)
        /// What the agent draws on the screen when it names no colour. Not the
        /// brand blue: a blue outline gets lost on a window full of blue controls.
        public static let annotation = dynamic(0xFF6233, 0xFF7246)
        public static let sky = dynamic(0x5E9BFF, 0x7EAFFF)
        public static let hold = dynamic(0xF2A600, 0xFFBB2E)
        public static let holdDeep = dynamic(0xD48A00, 0xE8A010)
        public static let cutaway = dynamic(0xE3365A, 0xFF5577)
        public static let landed = dynamic(0x1FA971, 0x38C98B)
        public static let ink = dynamic(0x15171C, 0xF3F4F7)
        public static let ink2 = dynamic(0x5A606C, 0xA4A9B5)
        public static let ink3 = dynamic(0x8C919C, 0x6D7380)
        public static let hairline = dynamic(0x15171C, 0xFFFFFF, la: 0.10, da: 0.09)
        public static let hairlineStrong = dynamic(0x15171C, 0xFFFFFF, la: 0.16, da: 0.16)
        public static let surface = dynamic(0xFFFFFF, 0x1D1F26)
        public static let surfaceSunken = dynamic(0xF2F3F5, 0x15171C)
        public static let materialTint = dynamic(0xFFFFFF, 0x1E2028, la: 0.72, da: 0.78)
        public static let stratos = Color(nsColor: NSColor(hex: 0x0E1222))
    }

    public enum Gradient {
        public static func colors(for s: BuddyState) -> [Color] {
            switch s {
            case .waiting, .paused: return [Palette.hold.opacity(0.85), Palette.hold, Palette.holdDeep]
            case .error: return [Palette.cutaway.opacity(0.85), Palette.cutaway, Palette.cutaway]
            default: return glass
            }
        }
        /// The logo's sky-blue glass, top to bottom; the same in light and dark.
        public static let glass = [0x8AE6FF, 0x3CBCFF, 0x2798FF, 0x1F7DFA].map { Color(nsColor: NSColor(hex: $0)) }
        public static func body(for s: BuddyState) -> LinearGradient {
            LinearGradient(colors: colors(for: s), startPoint: UnitPoint(x: 0.5, y: 0.08), endPoint: UnitPoint(x: 0.5, y: 0.94))
        }
        /// Altitude: high (blue) to horizon (first light), for onboarding art.
        public static let altitude = LinearGradient(
            colors: [Color(nsColor: NSColor(hex: 0x8FD3FF)), Color(nsColor: NSColor(hex: 0xC3E7FF)), Color(nsColor: NSColor(hex: 0xE8F5FF)), Color(nsColor: NSColor(hex: 0xFFE1CD))],
            startPoint: .top, endPoint: .bottom)
    }

    public enum Typography {
        public static let display = Font.system(size: 26, weight: .semibold)
        public static let title = Font.system(size: 15, weight: .semibold)
        public static let headline = Font.system(size: 13, weight: .semibold)
        public static let body = Font.system(size: 13)
        public static let bubble = Font.system(size: 13.5, weight: .medium)
        public static let label = Font.system(size: 12, weight: .semibold)
        public static let callout = Font.system(size: 12)
        public static let caption = Font.system(size: 11, weight: .medium)
        public static let mono = Font.system(size: 11, design: .monospaced)
        public static let monoStrong = Font.system(size: 11, weight: .semibold, design: .monospaced)
    }

    public enum Radius {
        public static let bubble: CGFloat = 14, popover: CGFloat = 14, window: CGFloat = 12, card: CGFloat = 10
        public static let field: CGFloat = 8, button: CGFloat = 7, segment: CGFloat = 7, keycap: CGFloat = 8
    }

    public enum Space {
        public static let s4: CGFloat = 4, s6: CGFloat = 6, s8: CGFloat = 8, s12: CGFloat = 12
        public static let s16: CGFloat = 16, s20: CGFloat = 20, s24: CGFloat = 24, s32: CGFloat = 32
        public static let popoverPadding: CGFloat = 14
    }

    public enum Motion {
        public static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        static func spring(_ r: Double, _ d: Double) -> Animation {
            reduce ? .easeOut(duration: 0.2) : .spring(response: r, dampingFraction: d)
        }
        public static var snappy: Animation { spring(0.28, 0.82) }
        public static var buddy: Animation { spring(0.42, 0.72) }
        public static var soft: Animation { spring(0.55, 0.90) }
        public static var pop: Animation { spring(0.32, 0.60) }
    }

    public enum Duration {
        public static let micro = 0.12, fast = 0.18, base = 0.24, slow = 0.40
    }

    public enum Buddy {
        /// The box the companion is drawn in; the other lengths here are for this size.
        public static let size: CGFloat = 28
        public static let tip = CGPoint(x: 3, y: 3)
        public static let tipToCenter = CGSize(width: 13, height: 13)
        public static let restOffset = CGSize(width: 24, height: 20)
        public static let breathPeriod: Double = 3.6
        public static func flightDuration(_ d: CGFloat) -> Double { min(max(Double(d) / 900, 0.55), 1.2) / speed.factor }

        /// How fast the companion glides to a target (Settings > Drawings).
        public enum Speed: String, CaseIterable, Sendable {
            case slow, normal, fast
            public var factor: Double { self == .slow ? 0.65 : self == .fast ? 1.6 : 1 }
        }
        nonisolated(unsafe) public static var speed: Speed = .normal

        /// How large the companion is on screen (Settings > General). At
        /// `size`, 28 pt, its face was too small to read on a desktop display.
        public enum Size: String, CaseIterable, Sendable {
            case small, normal, large
            public var points: CGFloat { self == .small ? 28 : self == .large ? 84 : 56 }
        }
        nonisolated(unsafe) public static var onScreen: Size = .normal
        public static func arcLift(_ d: CGFloat) -> CGFloat { min(d * 0.22, 110) }
        public static let trailSamples = 12
        public static let trailStep: Double = 0.022
        public static let maxTilt: Double = 40
        public static let pillGap: CGFloat = 22
    }

    public enum Accessibility {
        public static var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
        public static var reduceTransparency: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    }
}

/// What the Drop shows. One mapping from protocol labels, in one place.
public enum BuddyState: String, CaseIterable, Sendable {
    case idle, listening, thinking, working, waiting, paused, error, done

    public init(label: String) {
        switch label {
        case "Listening": self = .listening
        case "Thinking": self = .thinking
        case "Working": self = .working
        case "Paused": self = .paused
        case "Waiting for you": self = .waiting
        default: self = .idle
        }
    }

    public var word: String {
        switch self {
        case .idle: return ""
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .working: return "Working"
        case .waiting: return "Waiting for you"
        case .paused: return "Paused"
        case .error: return "Error"
        case .done: return "Done"
        }
    }

    public var dot: Color {
        switch self {
        case .waiting, .paused: return Theme.Palette.hold
        case .error: return Theme.Palette.cutaway
        case .done: return Theme.Palette.landed
        default: return Theme.Palette.canopy
        }
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Material that honours Reduce Transparency and Increase Contrast.
public struct FloatingSurface<S: Shape>: ViewModifier {
    let shape: S
    let material: Material
    public func body(content: Content) -> some View {
        let solid = Theme.Accessibility.reduceTransparency || Theme.Accessibility.increaseContrast
            || ProcessInfo.processInfo.environment["MINO_SOLID"] == "1"
        content
            .background {
                if solid {
                    shape.fill(Theme.Palette.surface)
                } else {
                    shape.fill(material).overlay(shape.fill(Theme.Palette.materialTint))
                }
            }
            .overlay(shape.stroke(Theme.Accessibility.increaseContrast ? Theme.Palette.ink.opacity(0.35) : Theme.Palette.hairline,
                                  lineWidth: Theme.Accessibility.increaseContrast ? 1 : 0.5))
            .shadow(color: .black.opacity(0.16), radius: 9, y: 6)
            .shadow(color: .black.opacity(0.10), radius: 1, y: 1)
    }
}

extension View {
    public func floatingSurface<S: Shape>(_ shape: S, material: Material = .ultraThinMaterial) -> some View {
        modifier(FloatingSurface(shape: shape, material: material))
    }
}
