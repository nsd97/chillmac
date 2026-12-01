import Foundation

/// Lap-temperature fan control while a Cool mode is engaged: aggressive to cool, gentle to stay.
/// Idle (not engaged) ⇒ no control — macOS auto owns the fans.
enum PerformanceCurve {
    /// Hold this far under the mode's lap limit so "Under 38°" stays true through sensor noise.
    static let holdMarginCelsius = 0.5
    /// Over target: extra fan per °C on top of the hold level (2 °C over → 100%).
    static let kickPerCelsius = 0.5
    /// Hold level change per °C of error per 2 s poll — climbs fast while too hot, eases down slowly
    /// while cool, so it settles on the least fan that keeps the lap at target.
    static let holdUpPerCelsius = 0.005
    static let holdDownPerCelsius = 0.003
    /// EMA weight per 2 s poll (~20 s time constant) — irons out the sensors' 0.1 °C ticks.
    static let smoothing = 0.1
    /// Slew limits per 2 s poll: min → max in ~10 s when it needs to cool, max → min over ~80 s.
    static let rampUpRPMPerPoll = 800.0
    static let rampDownRPMPerPoll = 100.0

    /// Lap temperature the mode holds. nil for Native (macOS) and Full (always 100%).
    static func targetCelsius(intent: CoolIntent) -> Double? {
        intent.lapLimitCelsius.map { $0 - holdMarginCelsius }
    }

    /// One 2 s control step. `hold` is the fan level (0…1) that keeps the lap at target.
    /// Returns the updated hold and the fan level to apply now.
    static func step(hold: Double, lapCelsius: Double, intent: CoolIntent) -> (hold: Double, fan: Double) {
        if intent == .full { return (1, 1) }
        guard let target = targetCelsius(intent: intent) else { return (0, 0) }
        let error = lapCelsius - target
        let rate = error > 0 ? holdUpPerCelsius : holdDownPerCelsius
        let newHold = min(max(hold + rate * error, 0), 1)
        return (newHold, min(newHold + kickPerCelsius * max(error, 0), 1))
    }
}
