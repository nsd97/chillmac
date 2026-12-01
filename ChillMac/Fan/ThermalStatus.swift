import SwiftUI

/// Shared Good / Warm / Hot vocabulary for the Cool menu scale + menu bar, keyed to lap temperature.
enum ThermalStatus: Equatable {
    case unknown
    case good
    case warm
    case hot

    /// Warm from Ultra's lap limit, Hot from Max's — Ultra keeps you Good, Max keeps you out of Hot.
    static func from(lapCelsius: Double) -> ThermalStatus {
        guard lapCelsius > 0 else { return .unknown }
        if lapCelsius >= CoolIntent.maxLapLimit { return .hot }
        if lapCelsius >= CoolIntent.ultraLapLimit { return .warm }
        return .good
    }

    var label: String {
        switch self {
        case .unknown, .good: return "Good"
        case .warm: return "Warm"
        case .hot: return "Hot"
        }
    }

    /// Menu bar stays quiet unless the machine is Warm or Hot.
    var showsMenuBarTemperature: Bool {
        self == .warm || self == .hot
    }

    /// Saturated hue only when Warm/Hot — Good stays calm secondary.
    var emphasisColor: Color {
        switch self {
        case .unknown, .good: return Color.secondary
        case .warm: return .orange
        case .hot: return .red
        }
    }

    /// Detail-row mapping still uses semantic ramps (green→orange→red).
    var color: Color {
        switch self {
        case .unknown, .good: return .green
        case .warm: return .orange
        case .hot: return .red
        }
    }

    /// Marker position 0…1 on the Cool zone track: 30 °C → 0, Warm edge → 0.55, Hot edge → 0.75,
    /// Hot + 5 °C → 1 — lines up with the track's green / orange / red stops.
    static func zoneTrackPosition(lapCelsius: Double) -> Double {
        let warm = CoolIntent.ultraLapLimit, hot = CoolIntent.maxLapLimit
        let x = max(30, min(hot + 5, lapCelsius))
        if x <= warm { return (x - 30) / (warm - 30) * 0.55 }
        if x <= hot { return 0.55 + (x - warm) / (hot - warm) * 0.20 }
        return 0.75 + (x - hot) / 5 * 0.25
    }

    /// Appends Limited / Throttled from ProcessInfo thermal state when not nominal.
    static func severitySuffix(thermalState: ProcessInfo.ThermalState) -> String? {
        switch thermalState {
        case .fair: return "Limited"
        case .serious, .critical: return "Throttled"
        default: return nil
        }
    }

    /// Compact monochrome readout for the status item (integer degrees).
    static func menuBarTemperatureText(celsius: Double, useFahrenheit: Bool) -> String {
        if useFahrenheit {
            let f = celsius * 9.0 / 5.0 + 32.0
            return "\(Int(f.rounded()))°"
        }
        return "\(Int(celsius.rounded()))°"
    }

    /// Raw sensor rows (CPU / GPU / SSD) — die-scale thresholds, not lap comfort.
    static func color(forCelsius celsius: Double) -> Color {
        if celsius >= 90 { return .red }
        if celsius >= 75 { return .orange }
        return .green
    }
}
