import Foundation
import Security
import ServiceManagement
import Testing
@testable import ChillMac

@Suite("FanWatch: never stuck", .tags(.unit, .fan))
struct FanWatchTests {
    private let start = ContinuousClock.now

    /// A helper that has started, and whose app holds the fans.
    private func holding() -> FanWatch {
        var watch = FanWatch()
        watch.gaveBack()
        let took = watch.take(now: start)
        #expect(took)
        return watch
    }

    @Test("a helper that starts gives the fans back, whatever was before")
    func helperStarts() {
        var watch = FanWatch()
        #expect(watch.mustGiveBack(now: start))
        #expect(!watch.macOSHasFans)
        watch.gaveBack()
        #expect(!watch.mustGiveBack(now: start + .seconds(3600)))
        #expect(watch.macOSHasFans)
    }

    @Test("the app dies: at once")
    func appDies() {
        var watch = holding()
        watch.appLeft()
        #expect(watch.mustGiveBack(now: start))
    }

    @Test("an app that never held the fans leaves: nothing to do")
    func strangerLeaves() {
        var watch = FanWatch()
        watch.gaveBack()
        watch.appLeft()
        #expect(watch.macOSHasFans)
    }

    @Test("the app is silent: after 30 s, and signs of life every 10 s prevent it")
    func appSilent() {
        var watch = holding()
        for seconds in stride(from: 10, through: 120, by: 10) {
            #expect(!watch.mustGiveBack(now: start + .seconds(seconds)))
            let stillAllowed = watch.take(now: start + .seconds(seconds))
            #expect(stillAllowed)
        }
        #expect(!watch.mustGiveBack(now: start + .seconds(149)))
        #expect(watch.mustGiveBack(now: start + .seconds(150)))
    }

    @Test("a fan that didn't go back is tried again until it did")
    func triesAgain() {
        var watch = holding()
        watch.appLeft()
        #expect(watch.mustGiveBack(now: start + .seconds(5)))
        #expect(watch.mustGiveBack(now: start + .seconds(10)))
        watch.gaveBack()
        #expect(!watch.mustGiveBack(now: start + .seconds(15)))
    }

    @Test("before sleep: back to macOS, and nobody takes the fans until the Mac wakes")
    func sleep() {
        var watch = holding()
        watch.powerChanged(capabilities: 0, now: start + .seconds(1))
        #expect(watch.mustGiveBack(now: start + .seconds(1)))
        watch.gaveBack()
        let whileGoingToSleep = watch.take(now: start + .seconds(2))
        #expect(!whileGoingToSleep)
        #expect(watch.macOSHasFans)
        watch.powerChanged(capabilities: FanWatch.cpuCapability, now: start + .seconds(3))
        #expect(!watch.mustGiveBack(now: start + .seconds(3)))
        let afterWaking = watch.take(now: start + .seconds(3))
        #expect(afterWaking)
    }

    @Test("sleep called off, or no word of the wake: the app can go on after 30 s")
    func sleepCalledOff() {
        var watch = holding()
        watch.powerChanged(capabilities: 0, now: start)
        watch.gaveBack()
        let tooEarly = watch.take(now: start + .seconds(29))
        #expect(!tooEarly)
        let afterThirtySeconds = watch.take(now: start + .seconds(30))
        #expect(afterThirtySeconds)
    }

    @Test("the chip refuses a speed: back at once, and no new try for a minute")
    func speedRefused() {
        var watch = holding()
        watch.refused(now: start)
        #expect(watch.mustGiveBack(now: start))
        // The app keeps asking every 2 s. That's no sign of life, also not for the other fan.
        for seconds in stride(from: 0, to: 60, by: 2) {
            let tooEarly = watch.take(now: start + .seconds(seconds))
            #expect(!tooEarly)
            #expect(watch.mustGiveBack(now: start + .seconds(seconds)))
        }
        watch.gaveBack()
        let afterThePause = watch.take(now: start + .seconds(60))
        #expect(afterThePause)
    }

    @Test("slept without a notice: the time asleep counts as silence")
    func sleepWithoutNotice() {
        #expect(holding().mustGiveBack(now: start + .seconds(600)))
    }
}

@Suite("Who may talk to the helper", .tags(.unit))
struct XPCSecurityTests {
    @Test("the requirement is valid, and Apple's own apps don't meet it")
    func requirement() throws {
        var requirement: SecRequirement?
        #expect(SecRequirementCreateWithString(XPCSecurity.clientRequirement as CFString, [], &requirement) == errSecSuccess)
        var calculator: SecStaticCode?
        let url = URL(fileURLWithPath: "/System/Applications/Calculator.app") as CFURL
        #expect(SecStaticCodeCreateWithPath(url, [], &calculator) == errSecSuccess)
        let code = try #require(calculator)
        #expect(SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess)
        #expect(SecStaticCodeCheckValidity(code, [], try #require(requirement)) == errSecCSReqFailed)
    }

    @Test("it names Noah's team, this app and Apple's marks for Developer ID")
    func names() {
        for part in ["\"G73HRYY9K6\"", "\"com.idevtim.ChillMac\"", "100.6.2.6] exists", "100.6.1.13] exists"] {
            #expect(XPCSecurity.clientRequirement.contains(part))
        }
    }
}

@Suite("Open at login", .tags(.unit))
struct LaunchAtLoginTests {
    @Test("turned off in System Settings counts as set, so the first start leaves it off", arguments: [
        (SMAppService.Status.enabled, true),
        (.requiresApproval, true),
        (.notRegistered, false),
        (.notFound, false),
    ])
    func isSet(status: SMAppService.Status, expected: Bool) {
        #expect(AppSettings.isLaunchAtLoginSet(status) == expected)
    }
}
