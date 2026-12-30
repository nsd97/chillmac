import ServiceManagement
import SwiftUI

enum AppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var launchAtLogin: Bool = false

    @AppStorage("useFahrenheit") var useFahrenheit = false
    @AppStorage("appearanceMode") var appearanceMode: AppearanceMode = .dark
    /// Cool engaged (Max / Ultra / Full). Native sets this false.
    @AppStorage("performanceMode") var performanceMode = false
    @AppStorage("coolIntent") private var coolIntentRaw: String = CoolIntent.max.rawValue
    @AppStorage("showScrollIndicators") var showScrollIndicators = true

    @AppStorage("detailPanelHeight") var detailPanelHeight: Double = 560

    @AppStorage("batterySaverEnabled") var batterySaverEnabled = true
    @AppStorage("batterySaverThreshold") var batterySaverThreshold = 20
    @AppStorage("forcePerformanceOnBattery") var forcePerformanceOnBattery = false
    @AppStorage("keepFansOnScreenSleep") var keepFansOnScreenSleep = false
    @AppStorage("keepFansClosedOnPower") var keepFansClosedOnPower = false
    /// In every mode: fans up while the lid is closed and the chip is really hot
    @AppStorage("closedLidCooling") var closedLidCooling = true
    @AppStorage("launchAtLoginWasSet") private var launchAtLoginWasSet = false
    @AppStorage("showFPS") var showFPS = false
    @AppStorage("showMenuBarTemp") var showMenuBarTemp = true

    static let detailPanelMinHeight: CGFloat = 350
    static let detailPanelMaxHeight: CGFloat = 800
    static let detailPanelDefaultHeight: CGFloat = 560

    /// Intent used by the engagement curve while Cool is on (Max / Ultra / Full).
    var coolIntent: CoolIntent {
        get { CoolIntent.migrated(fromLegacyRaw: coolIntentRaw) }
        set { coolIntentRaw = newValue.rawValue }
    }

    /// Single source of truth for the Cool menu: Native · Max · Ultra · Full.
    var coolMode: CoolIntent {
        guard performanceMode else { return .native }
        let intent = coolIntent
        return intent == .native ? .native : intent
    }

    /// Selects a Cool menu mode, collapsing the old Cool on/off toggle.
    func setCoolMode(_ mode: CoolIntent) {
        switch mode {
        case .native:
            performanceMode = false
            coolIntentRaw = CoolIntent.native.rawValue
        case .max, .ultra, .full:
            performanceMode = true
            coolIntentRaw = mode.rawValue
        }
        objectWillChange.send()
    }

    var preferredColorScheme: ColorScheme? {
        switch appearanceMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch appearanceMode {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    func setAppearanceMode(_ mode: AppearanceMode) {
        appearanceMode = mode
        DispatchQueue.main.async {
            self.objectWillChange.send()
        }
    }

    private init() {
        migrateCoolIntentIfNeeded()
        syncLaunchAtLogin()
    }

    private func migrateCoolIntentIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "coolIntent") == nil,
           let legacy = defaults.string(forKey: "performanceLevel") {
            coolIntentRaw = CoolIntent.fromLegacyPerformanceLevel(legacy).rawValue
        }

        // Quiet / low / balanced / performance → Native / Max / Ultra.
        let migrated = CoolIntent.migrated(fromLegacyRaw: coolIntentRaw)
        if coolIntentRaw != migrated.rawValue {
            coolIntentRaw = migrated.rawValue
        }
        if migrated == .native, performanceMode {
            performanceMode = false
        }
    }

    func syncLaunchAtLogin() {
        let enabled = SMAppService.mainApp.status == .enabled
        if launchAtLogin != enabled {
            launchAtLogin = enabled
        }
    }

    /// Opening at login is on by default. Only the first start sees to it, so whoever turns it off, here or in
    /// System Settings, keeps it off. Not for a copy outside of Applications: macOS would open that one.
    func turnOnLaunchAtLoginOnce() {
        guard !launchAtLoginWasSet, Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        if !Self.isLaunchAtLoginSet(SMAppService.mainApp.status) { setLaunchAtLogin(true) }
        launchAtLoginWasSet = Self.isLaunchAtLoginSet(SMAppService.mainApp.status)
    }

    /// On, or turned off by hand in System Settings (`.requiresApproval`).
    static func isLaunchAtLoginSet(_ status: SMAppService.Status) -> Bool {
        status == .enabled || status == .requiresApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = enabled
        } catch {
            NSLog("Launch at login failed: \(error)")
            syncLaunchAtLogin()
        }
    }

    func formatTemperature(_ celsius: Double) -> String {
        if useFahrenheit {
            let f = celsius * 9.0 / 5.0 + 32.0
            return String(format: "%.1f°F", f)
        }
        return String(format: "%.1f°C", celsius)
    }
}
