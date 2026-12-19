import Foundation

/// What the companion does with itself while nobody talks to it.
public enum BuddyMood: Equatable, Sendable {
    case awake
    /// Seconds into this nap.
    case asleep(Double)
    /// Seconds since its bubble popped and it woke with a start.
    case woken(Double)
    /// Headphones on, seconds into this song. A picture only: no sound plays.
    case music(Double)
}

/// The quiet-time routine: rest a moment, nap, wake with a start, look
/// around, listen to some music, and begin again. `BuddyModel` starts the
/// clock when the last thing that involves the user ends, and any new one
/// (the microphone opens, a task runs, a bubble shows) ends the routine.
enum BuddyRest {
    static let settle = 15.0, nap = 32.0, start = 1.4, look = 6.0, song = 18.0, pause = 5.0
    static let cycle = nap + start + look + song + pause

    static func mood(quiet: Double) -> BuddyMood {
        guard quiet >= settle else { return .awake }
        var t = (quiet - settle).truncatingRemainder(dividingBy: cycle)
        if t < nap { return .asleep(t) }
        t -= nap
        if t < start { return .woken(t) }
        t -= start + look
        return t >= 0 && t < song ? .music(t) : .awake
    }

    /// Size of the sleep bubble, 1 = as in the logo. It grows and shrinks with
    /// each 4 s breath, and the last breath blows it up until it pops.
    static func bubble(_ t: Double) -> Double {
        let breath = 0.65 - 0.3 * cos(2 * .pi * t / 4)
        let last = min(1, max(0, (t - (nap - 1.2)) / 1.2))
        return min(1, t / 0.8) * (breath + (1.35 - breath) * last * last)
    }

    /// The hop after waking: up and down once in 0.45 s, 0...1.
    static func hop(_ t: Double) -> Double { t < 0.45 ? sin(.pi * t / 0.45) : 0 }
}
