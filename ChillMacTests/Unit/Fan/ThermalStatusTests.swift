import SwiftUI
import Testing
@testable import ChillMac

@Suite("ThermalStatus", .tags(.unit, .fan))
struct ThermalStatusTests {
    @Test("lap thresholds: Good below Ultra's 38 °C, Warm up to Max's 41 °C, Hot above")
    func thresholds() {
        #expect(ThermalStatus.from(lapCelsius: 0) == .unknown)
        #expect(ThermalStatus.from(lapCelsius: 37.9) == .good)
        #expect(ThermalStatus.from(lapCelsius: 38) == .warm)
        #expect(ThermalStatus.from(lapCelsius: 40.9) == .warm)
        #expect(ThermalStatus.from(lapCelsius: 41) == .hot)
    }

    @Test("menu bar only when Warm or Hot")
    func menuBar() {
        #expect(!ThermalStatus.good.showsMenuBarTemperature)
        #expect(ThermalStatus.warm.showsMenuBarTemperature)
        #expect(ThermalStatus.hot.showsMenuBarTemperature)
    }

    @Test("Good emphasis stays calm; Warm/Hot use hue")
    func emphasisColor() {
        #expect(ThermalStatus.good.emphasisColor == Color.secondary)
        #expect(ThermalStatus.warm.emphasisColor == Color.orange)
        #expect(ThermalStatus.hot.emphasisColor == Color.red)
    }

    @Test("zone track puts the lap limits on the gradient's orange and red stops")
    func zoneTrack() {
        #expect(abs(ThermalStatus.zoneTrackPosition(lapCelsius: 30) - 0) < 0.001)
        #expect(abs(ThermalStatus.zoneTrackPosition(lapCelsius: 38) - 0.55) < 0.001)
        #expect(abs(ThermalStatus.zoneTrackPosition(lapCelsius: 41) - 0.75) < 0.001)
        #expect(abs(ThermalStatus.zoneTrackPosition(lapCelsius: 46) - 1.0) < 0.001)
        #expect(abs(ThermalStatus.zoneTrackPosition(lapCelsius: 60) - 1.0) < 0.001)
    }

    @Test("sensor row colors keep die-scale thresholds")
    func sensorRowColors() {
        #expect(ThermalStatus.color(forCelsius: 74) == Color.green)
        #expect(ThermalStatus.color(forCelsius: 75) == Color.orange)
        #expect(ThermalStatus.color(forCelsius: 90) == Color.red)
    }

    @Test("severity suffix only when Fair+")
    func severitySuffix() {
        #expect(ThermalStatus.severitySuffix(thermalState: .nominal) == nil)
        #expect(ThermalStatus.severitySuffix(thermalState: .fair) == "Limited")
        #expect(ThermalStatus.severitySuffix(thermalState: .serious) == "Throttled")
        #expect(ThermalStatus.severitySuffix(thermalState: .critical) == "Throttled")
    }
}
