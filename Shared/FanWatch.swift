import Foundation

/// Decides when the helper has to give the fans back to macOS. It gets told what happens and what time it is,
/// so all cases can be tested without fans.
struct FanWatch {
    static let longestSilence = Duration.seconds(30)
    /// After "the Mac goes to sleep", in case the sleep is called off. Waking ends the pause at once.
    static let sleepPause = Duration.seconds(30)
    /// After the chip didn't take a speed, so that the fans don't jump back and forth. Not longer: in the recorded
    /// nights the fans would have come up only 42 to 82 s before macOS's emergency sleep.
    static let refusedPause = Duration.seconds(10)
    /// macOS says what the Mac can do at the moment. Without this one it sleeps.
    static let cpuCapability: UInt32 = 1

    /// True from the start: an earlier helper may have died while it held the fans.
    private var owesFans = true
    /// When the app last set a speed. nil: the app doesn't hold the fans.
    private var lastSign: ContinuousClock.Instant?
    private var pausedUntil: ContinuousClock.Instant?

    var macOSHasFans: Bool { !owesFans && lastSign == nil }

    /// The app sets a speed. False: not now, and it doesn't count as a sign of life.
    mutating func take(now: ContinuousClock.Instant) -> Bool {
        if let pausedUntil, now < pausedUntil { return false }
        pausedUntil = nil
        owesFans = false
        lastSign = now
        return true
    }

    /// The chip didn't take the speed. The fan would stay held at its old one, even at 0.
    mutating func refused(now: ContinuousClock.Instant) {
        owesFans = true
        pausedUntil = now + Self.refusedPause
    }

    mutating func appGivesBack() {
        owesFans = true
    }

    mutating func appLeft() {
        if lastSign != nil { owesFans = true }
    }

    mutating func powerChanged(capabilities: UInt32, now: ContinuousClock.Instant) {
        if capabilities & Self.cpuCapability != 0 {
            pausedUntil = nil
        } else {
            pausedUntil = now + Self.sleepPause
            if lastSign != nil { owesFans = true }
        }
    }

    func mustGiveBack(now: ContinuousClock.Instant) -> Bool {
        owesFans || lastSign.map { now - $0 >= Self.longestSilence } ?? false
    }

    /// Only after reading back from the chip that macOS has every fan.
    mutating func gaveBack() {
        owesFans = false
        lastSign = nil
    }
}
