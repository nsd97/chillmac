import Foundation
import Testing
@testable import ChillMac

@Suite("ClosedLidCooling", .tags(.unit, .fan))
struct ClosedLidCoolingTests {
    /// Feeds one reading every 2 s and keeps the last answer.
    private struct Night {
        var cooling = ClosedLidCooling()
        var now = ContinuousClock.now
        var level: Double?

        mutating func run(_ seconds: Int, _ celsius: Double?, lidClosed: Bool = true) {
            for _ in 0..<(seconds / 2) {
                now += .seconds(2)
                level = cooling.step(lidClosed: lidClosed, hottest: celsius, now: now)
            }
        }
    }

    @Test("hot with the lid open: macOS keeps the fans")
    func lidOpen() {
        var night = Night()
        night.run(300, 110, lidClosed: false)
        #expect(night.level == nil)
    }

    @Test("hot with the lid closed: 60 % after 20 s, not before")
    func lidClosed() {
        var night = Night()
        night.run(20, 95)
        #expect(night.level == nil)
        night.run(2, 95)
        #expect(night.level == 0.6)
    }

    @Test("just under 95 °C nothing happens")
    func almostHot() {
        var night = Night()
        night.run(600, 94.9)
        #expect(night.level == nil)
    }

    @Test("a short peak isn't enough, the average counts")
    func shortPeak() {
        var night = Night()
        night.run(60, 88)
        night.run(6, 104)
        #expect(night.level == nil)
        night.run(60, 88)
        #expect(night.level == nil)
    }

    @Test("from 60 % at 95 °C to 100 % at 100 °C and above", arguments: [
        (95.0, 0.6), (97.5, 0.8), (100.0, 1.0), (113.0, 1.0),
    ])
    func ramp(celsius: Double, expected: Double) throws {
        var night = Night()
        night.run(30, celsius)
        #expect(abs(try #require(night.level) - expected) < 0.001)
    }

    @Test("between 85 and 95 °C the fans stay up")
    func staysOn() {
        var night = Night()
        night.run(30, 97)
        night.run(600, 86)
        #expect(night.level == 0.6)
    }

    @Test("below 85 °C for a minute: back to macOS")
    func coolsDown() {
        var night = Night()
        night.run(30, 97)
        night.run(56, 80)
        #expect(night.level != nil)
        night.run(30, 80)
        #expect(night.level == nil)
    }

    @Test("warm again within the minute: the minute starts over")
    func coolMinuteStartsOver() {
        var night = Night()
        night.run(30, 97)
        night.run(50, 82)
        night.run(30, 90)
        night.run(50, 82)
        #expect(night.level != nil)
    }

    @Test("the lid opens in the middle: macOS has the fans with the next reading")
    func lidOpens() {
        var night = Night()
        night.run(60, 99)
        #expect(night.level != nil)
        night.run(2, 99, lidClosed: false)
        #expect(night.level == nil)
        // Closed again, it takes the full 20 s again
        night.run(20, 99)
        #expect(night.level == nil)
        night.run(2, 99)
        #expect(night.level != nil)
    }

    @Test("after a sleep the readings from before don't count, and it goes on by itself")
    func afterSleep() {
        var night = Night()
        night.run(60, 99)
        night.now += .seconds(600)
        night.run(2, 99)
        #expect(night.level == nil)
        night.run(20, 99)
        #expect(night.level != nil)
    }

    @Test("wakes of a few seconds never turn the fans up")
    func shortWakes() {
        var night = Night()
        for _ in 0..<20 {
            night.run(12, 99)
            #expect(night.level == nil)
            night.now += .seconds(900)
        }
    }

    @Test("a sensor that never answers: macOS keeps the fans")
    func deadSensor() {
        var night = Night()
        night.run(300, nil)
        #expect(night.level == nil)
        #expect(!night.cooling.isWatchingClosely)
    }

    @Test("a sensor that stops answering: hold for a moment, then back to macOS")
    func sensorStops() {
        var night = Night()
        night.run(30, 97)
        night.run(10, nil)
        #expect(night.level != nil)
        night.run(10, nil)
        #expect(night.level == nil)
    }

    @Test("measures closely only when it's getting hot")
    func watchesClosely() {
        var night = Night()
        night.run(2, 60)
        #expect(!night.cooling.isWatchingClosely)
        night.run(2, 76)
        #expect(night.cooling.isWatchingClosely)
    }

    @Test("with one reading every 10 s before it gets hot, it still counts by time")
    func slowThenFast() {
        var night = Night()
        for _ in 0..<3 {
            night.now += .seconds(10)
            night.level = night.cooling.step(lidClosed: true, hottest: 70, now: night.now)
        }
        // Six quick hot readings outnumber the slow cool ones, but they are only 12 s
        night.run(12, 105)
        #expect(night.level == nil)
    }

    @Test("speeds of the two fans of an M2 Max")
    func speeds() {
        func rpm(_ level: Double, _ macOS: Double) -> [Int] {
            [(1350.0, 5349.0), (1522.0, 5777.0)].map {
                ClosedLidCooling.rpm(level: level, macOSLevel: macOS, minRPM: $0.0, maxRPM: $0.1)
            }
        }
        #expect(rpm(0.6, 0) == [3800, 4100])
        #expect(rpm(1, 0) == [5349, 5777])
        // macOS wants more than we do: it gets it, on both fans
        #expect(rpm(0.6, 4236.0 / 5349) == [4300, 4600])
        #expect(rpm(0.6, 1) == [5349, 5777])
    }
}
