import Foundation

/// Closed cooling intensity — Native / Max / Ultra / Full.
enum CoolIntent: String, CaseIterable {
    case native
    case max
    case ultra
    case full

    /// Lap temperatures Max and Ultra keep the Mac under. Also the Warm / Hot edges of the Cool scale.
    static let ultraLapLimit = 38.0
    static let maxLapLimit = 41.0

    var label: String {
        switch self {
        case .native: return "Native"
        case .max: return "Max"
        case .ultra: return "Ultra"
        case .full: return "Full"
        }
    }

    /// Lap temperature this mode keeps the Mac under — fans reach 100% here.
    /// nil: Native leaves fans to macOS; Full always runs them at 100%.
    var lapLimitCelsius: Double? {
        switch self {
        case .max: return Self.maxLapLimit
        case .ultra: return Self.ultraLapLimit
        case .native, .full: return nil
        }
    }

    /// Trailing caption in the Cool menu row — what the mode promises.
    func caption(useFahrenheit: Bool) -> String {
        guard let limit = lapLimitCelsius else {
            return self == .full ? "All out" : "macOS owns fans"
        }
        return "Under " + ThermalStatus.menuBarTemperatureText(celsius: limit, useFahrenheit: useFahrenheit)
    }

    /// SF Symbol inside the mode circle (nil = empty outline for Native).
    var modeSystemImage: String? {
        switch self {
        case .native: return nil
        case .max: return "fan"
        case .ultra: return "fan.fill"
        case .full: return "wind"
        }
    }

    /// One-shot map from the old `performanceLevel` key (max/ultra were both aggressive).
    static func fromLegacyPerformanceLevel(_ raw: String) -> CoolIntent {
        switch raw {
        case "low": return .native
        case "medium", "high": return .max
        case "max", "ultra": return .ultra
        default: return .max
        }
    }

    /// Normalize stored `coolIntent` strings, including pre-rename values (quiet / balanced / performance).
    static func migrated(fromLegacyRaw raw: String?) -> CoolIntent {
        if let raw, let intent = CoolIntent(rawValue: raw) { return intent }
        switch raw {
        case "low", "quiet": return .native
        case "performance": return .ultra
        default: return .max
        }
    }
}

/// Idle (macOS auto) vs engaged (app curve) with hysteresis.
enum CoolingEngagementState: Equatable {
    case idle
    case engaged
}

enum CoolingEngagement {
    /// Hand fans back to macOS this far below the engage point…
    static let releaseMarginCelsius = 2.0
    /// …once lap temperature has stayed there this long with fans eased down to idle.
    static let dwellSeconds: TimeInterval = 20
    /// Fan level at or below which handing back to macOS is seamless (fans already at idle speed).
    static let releaseFanLevel = 0.02

    /// Lap temperature where a mode starts driving fans: its hold target.
    /// nil for Native (never engages) and Full (always engaged).
    static func engageCelsius(intent: CoolIntent) -> Double? {
        PerformanceCurve.targetCelsius(intent: intent)
    }

    static func releaseCelsius(intent: CoolIntent) -> Double? {
        engageCelsius(intent: intent).map { $0 - releaseMarginCelsius }
    }

    static func nextState(
        currentlyEngaged: Bool,
        lapCelsius: Double,
        intent: CoolIntent,
        thermalForceEngage: Bool,
        secondsBelowRelease: TimeInterval
    ) -> CoolingEngagementState {
        if thermalForceEngage || intent == .full { return .engaged }
        guard let engage = engageCelsius(intent: intent),
              let release = releaseCelsius(intent: intent)
        else { return .idle }

        if currentlyEngaged {
            return lapCelsius <= release && secondsBelowRelease >= dwellSeconds ? .idle : .engaged
        }
        return lapCelsius >= engage ? .engaged : .idle
    }
}
