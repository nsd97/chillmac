import Foundation

/// Decides when the helper has to give the fans back to macOS. It gets told what happens and what time it is,
/// so all cases can be tested without fans.
struct FanWatch {
    static let longestSilence = Duration.seconds(30)
    /// Once the Mac goes to sleep, nobody may take the fans until it wakes. This is for a sleep that was called off.
    static let sleepBlock = Duration.seconds(30)

    /// True from the start: an earlier helper may have died while it held the fans.
    private var owesFans = true
    /// When the app last set a speed. nil: the app doesn't hold the fans.
    private var lastSign: ContinuousClock.Instant?
    private var sleepNotice: ContinuousClock.Instant?

    var macOSHasFans: Bool { !owesFans && lastSign == nil }

    /// The app sets a speed. False: not now, the Mac is going to sleep.
    mutating func take(now: ContinuousClock.Instant) -> Bool {
        if let sleepNotice, now - sleepNotice < Self.sleepBlock { return false }
        sleepNotice = nil
        owesFans = false
        lastSign = now
        return true
    }

    mutating func appLeft() {
        if lastSign != nil { owesFans = true }
    }

    mutating func willSleep(now: ContinuousClock.Instant) {
        sleepNotice = now
        if lastSign != nil { owesFans = true }
    }

    mutating func didWake() {
        sleepNotice = nil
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
