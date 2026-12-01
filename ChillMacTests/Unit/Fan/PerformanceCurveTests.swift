import Testing
@testable import ChillMac

@Suite("PerformanceCurve", .tags(.unit, .fan))
struct PerformanceCurveTests {
    @Test("Ultra holds 37.5 °C and Max 40.5 °C — just under their 38 / 41 °C limits")
    func targets() {
        #expect(PerformanceCurve.targetCelsius(intent: .ultra) == 37.5)
        #expect(PerformanceCurve.targetCelsius(intent: .max) == 40.5)
    }

    @Test("too hot: kicks hard on top of a climbing hold")
    func aggressiveWhenHot() {
        let step = PerformanceCurve.step(hold: 0.2, lapCelsius: 40.5, intent: .ultra) // 3 °C over
        #expect(abs(step.hold - 0.215) < 1e-9)
        #expect(step.fan == 1)
    }

    @Test("cool: eases the hold down gently, no kick")
    func gentleWhenCool() {
        let step = PerformanceCurve.step(hold: 0.5, lapCelsius: 36.5, intent: .ultra) // 1 °C under
        #expect(abs(step.hold - 0.497) < 1e-9)
        #expect(step.fan == step.hold)
    }

    @Test("at target the hold stays put; hold is clamped to 0…1")
    func steadyAndClamped() {
        #expect(PerformanceCurve.step(hold: 0.4, lapCelsius: 37.5, intent: .ultra) == (0.4, 0.4))
        #expect(PerformanceCurve.step(hold: 0, lapCelsius: 20, intent: .ultra).hold == 0)
        #expect(PerformanceCurve.step(hold: 1, lapCelsius: 60, intent: .ultra).hold == 1)
    }

    @Test("closed loop: pulls down fast, then settles on the least fan that holds the target without hunting")
    func settlesOnLeastFan() {
        // Toy plant: holding 37.5 °C needs exactly 75% fan; lap time constant 90 polls (3 min).
        var lap = 44.0, hold = 0.0, fans: [Double] = []
        for _ in 0..<1800 { // 1 hour of 2 s polls
            let step = PerformanceCurve.step(hold: hold, lapCelsius: lap, intent: .ultra)
            hold = step.hold
            fans.append(step.fan)
            lap += ((45 - 10 * step.fan) - lap) / 90
        }
        #expect(fans.prefix(5).allSatisfy { $0 == 1 }) // aggressive: full fans straight away when 6.5 °C over
        #expect(abs(lap - 37.5) < 0.2)
        #expect(abs(fans.last! - 0.75) < 0.05)
        let lastTenMinutes = fans.suffix(300)
        #expect(lastTenMinutes.max()! - lastTenMinutes.min()! < 0.02)
    }

    @Test("Full is always 100%; Native never drives fans")
    func fullAndNative() {
        #expect(PerformanceCurve.step(hold: 0, lapCelsius: 20, intent: .full) == (1, 1))
        #expect(PerformanceCurve.step(hold: 0.5, lapCelsius: 60, intent: .native) == (0, 0))
    }
}

@Suite("CoolIntent", .tags(.unit, .fan))
struct CoolIntentTests {
    @Test(arguments: [
        ("low", CoolIntent.native),
        ("medium", CoolIntent.max),
        ("high", CoolIntent.max),
        ("quiet", CoolIntent.native),
        ("native", CoolIntent.native),
        ("balanced", CoolIntent.max),
        ("performance", CoolIntent.ultra),
        ("max", CoolIntent.max),
        ("ultra", CoolIntent.ultra),
        ("full", CoolIntent.full),
    ])
    func migratesLegacy(raw: String, expected: CoolIntent) {
        #expect(CoolIntent.migrated(fromLegacyRaw: raw) == expected)
    }

    @Test("missing stored intent defaults to Max")
    func migratesNil() {
        #expect(CoolIntent.migrated(fromLegacyRaw: nil) == .max)
    }

    @Test(arguments: [
        ("low", CoolIntent.native),
        ("medium", CoolIntent.max),
        ("high", CoolIntent.max),
        ("max", CoolIntent.ultra),
        ("ultra", CoolIntent.ultra),
    ])
    func migratesLegacyPerformanceLevel(raw: String, expected: CoolIntent) {
        #expect(CoolIntent.fromLegacyPerformanceLevel(raw) == expected)
    }

    @Test("labels are Native / Max / Ultra / Full, in menu order")
    func labels() {
        #expect(CoolIntent.allCases.map(\.label) == ["Native", "Max", "Ultra", "Full"])
    }

    @Test("captions state each mode's promise in °C and °F")
    func captions() {
        #expect(CoolIntent.native.caption(useFahrenheit: false) == "macOS owns fans")
        #expect(CoolIntent.max.caption(useFahrenheit: false) == "Under 41°")
        #expect(CoolIntent.ultra.caption(useFahrenheit: false) == "Under 38°")
        #expect(CoolIntent.ultra.caption(useFahrenheit: true) == "Under 100°")
        #expect(CoolIntent.full.caption(useFahrenheit: false) == "All out")
    }
}
