import Testing
@testable import ChillMac

@Suite("CoolingEngagement", .tags(.unit, .fan))
struct CoolingEngagementTests {
    private func next(
        engaged: Bool,
        lap: Double,
        intent: CoolIntent,
        forced: Bool = false,
        secondsBelowRelease: Double = 0
    ) -> CoolingEngagementState {
        CoolingEngagement.nextState(
            currentlyEngaged: engaged,
            lapCelsius: lap,
            intent: intent,
            thermalForceEngage: forced,
            secondsBelowRelease: secondsBelowRelease
        )
    }

    @Test("Ultra stays idle below its 37.5 °C target and engages at it")
    func ultraEngagesAtTarget() {
        #expect(next(engaged: false, lap: 37.4, intent: .ultra) == .idle)
        #expect(next(engaged: false, lap: 37.5, intent: .ultra) == .engaged)
    }

    @Test("Max engages at 40.5 °C")
    func maxEngagesAtTarget() {
        #expect(next(engaged: false, lap: 40.4, intent: .max) == .idle)
        #expect(next(engaged: false, lap: 40.5, intent: .max) == .engaged)
    }

    @Test("release needs lap ≤ 35.5 °C held for the dwell")
    func releaseNeedsDwell() {
        #expect(next(engaged: true, lap: 35.5, intent: .ultra, secondsBelowRelease: 20) == .idle)
        #expect(next(engaged: true, lap: 35.5, intent: .ultra, secondsBelowRelease: 19) == .engaged)
        #expect(next(engaged: true, lap: 36, intent: .ultra, secondsBelowRelease: 60) == .engaged)
    }

    @Test("Full is always engaged")
    func fullAlwaysEngaged() {
        #expect(next(engaged: false, lap: 20, intent: .full) == .engaged)
        #expect(next(engaged: true, lap: 0, intent: .full, secondsBelowRelease: 999) == .engaged)
    }

    @Test("Native never engages unless thermal pressure forces it")
    func nativeIdleUnlessForced() {
        #expect(next(engaged: false, lap: 50, intent: .native) == .idle)
        #expect(next(engaged: false, lap: 30, intent: .native, forced: true) == .engaged)
    }

    @Test("serious thermal state forces engage even when the lap is cool")
    func thermalForceEngage() {
        #expect(next(engaged: false, lap: 25, intent: .max, forced: true) == .engaged)
    }
}
