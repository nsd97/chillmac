import Foundation
import IOKit

/// Decides when Fan Sooner turns the fans up while the lid is closed. It gets every reading and the time
/// handed in, so all cases can be tested without fans.
struct ClosedLidCooling {
    static let startCelsius = 95.0
    static let fullCelsius = 100.0
    static let stopCelsius = 85.0
    static let startLevel = 0.6
    /// One reading says little: the hottest spot jumps by 7 °C within seconds.
    static let averageOver = Duration.seconds(20)
    static let coolFor = Duration.seconds(60)
    /// From here on the app measures every 2 s instead of every 10 s.
    static let watchCelsius = 75.0
    /// No reading for longer than this: the Mac slept, or the sensor is silent. Older readings don't count then.
    static let longestGap = Duration.seconds(15)

    private var readings: [(at: ContinuousClock.Instant, celsius: Double)] = []
    private var coolSince: ContinuousClock.Instant?
    /// How far up the fans are (0…1). nil: macOS has them.
    private(set) var level: Double?

    var isWatchingClosely: Bool {
        level != nil || (readings.last?.celsius ?? 0) >= Self.watchCelsius
    }

    mutating func step(lidClosed: Bool, hottest: Double?, now: ContinuousClock.Instant) -> Double? {
        if let last = readings.last, now - last.at > Self.longestGap { self = Self() }
        guard lidClosed else {
            self = Self()
            return nil
        }
        guard let hottest else { return level }

        readings.append((now, hottest))
        // The oldest one kept is 20 s old or a little more, so the 20 s are covered.
        while readings.count > 1, now - readings[1].at >= Self.averageOver { readings.removeFirst() }
        let covered = now - readings[0].at
        guard covered >= Self.averageOver else { return level }
        let average = zip(readings, readings.dropFirst()).reduce(0) { sum, pair in
            sum + (pair.0.celsius + pair.1.celsius) / 2 * ((pair.1.at - pair.0.at) / covered)
        }

        if average >= Self.stopCelsius { coolSince = nil } else if coolSince == nil { coolSince = now }
        if let coolSince, now - coolSince >= Self.coolFor {
            level = nil
        } else if level != nil || average >= Self.startCelsius {
            let heat = (average - Self.startCelsius) / (Self.fullCelsius - Self.startCelsius)
            level = Self.startLevel + (1 - Self.startLevel) * min(max(heat, 0), 1)
        }
        return level
    }

    /// The speed for one fan, never below what macOS wants. `macOSLevel` is a part of the top speed, because
    /// that's how macOS splits its wish over the two fans.
    static func rpm(level: Double, macOSLevel: Double, minRPM: Double, maxRPM: Double) -> Int {
        let wanted = max(minRPM + level * (maxRPM - minRPM), macOSLevel * maxRPM)
        return Int(min((wanted / 100).rounded(.up) * 100, maxRPM))
    }
}

enum Lid {
    /// What macOS says: true is closed. Unit tests put their own in here.
    static var state: () -> Bool? = {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(root) }
        let state = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return state?.takeRetainedValue() as? Bool
    }

    /// A Mac without a lid doesn't have the value, so it counts as open.
    static var isClosed: Bool { state() ?? false }
}
