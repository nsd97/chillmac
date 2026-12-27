import Cocoa
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusBarController: StatusBarController?
    let fanMonitor = FanMonitor()
    let systemInfo = SystemInfo()
    let memoryInfo = MemoryInfo()
    let batteryInfo = BatteryInfo()
    let cpuInfo = CpuInfo()
    let helperConnection = HelperConnection()
    let updateChecker = UpdateChecker()
    /// The unit tests run inside this app. They must not touch the helper, the fans or the login items.
    private let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isRunningTests { return }
        // Two login items, or a second copy, must not end in two apps that both set the fans
        let started = NSRunningApplication.current.launchDate ?? Date()
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        if others.contains(where: { $0 != .current && ($0.launchDate ?? .distantPast) <= started }) { exit(0) }
        AppSettings.shared.turnOnLaunchAtLoginOnce()

        // Only start FanMonitor at launch — it runs continuously for menu bar + Cool.
        // Detail-panel monitors (CPU, Memory, Battery, System) are unused from the Cool menu path.
        fanMonitor.startMonitoring()

        DiagnosticLogger.shared.fanMonitor = fanMonitor
        DiagnosticLogger.shared.startLogging()

        statusBarController = StatusBarController(
            fanMonitor: fanMonitor,
            systemInfo: systemInfo,
            updateChecker: updateChecker
        )
        updateChecker.startPeriodicChecks()

        // Install/load the privileged helper in the background so the UI appears immediately
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            if HelperInstaller.isRegistered() {
                let status = HelperInstaller.checkHelperStatus()
                switch status {
                case .runningCorrectVersion:
                    NSLog("AppDelegate: helper already running with correct version")
                case .runningWrongVersion:
                    NSLog("AppDelegate: helper version mismatch — unregister then register")
                    _ = HelperInstaller.reregister()
                case .notRunning:
                    NSLog("AppDelegate: helper registered but not responding — unregister then register")
                    _ = HelperInstaller.reregister()
                }
            } else {
                NSLog("AppDelegate: helper not registered — installing")
                _ = HelperInstaller.register()
            }

            // Ask once for each new helper. Opening at login must not bring System Settings to the front every time.
            if UserDefaults.standard.string(forKey: "askedForHelper") != kHelperVersion {
                UserDefaults.standard.set(kHelperVersion, forKey: "askedForHelper")
                HelperInstaller.openApprovalSettingsIfNeeded()
            }

            DispatchQueue.main.async { self.fanMonitor.helper = self.helperConnection }

            // Only advertise helper control when XPC actually answers. That can take a while: macOS may first
            // ask the user to allow the helper in System Settings. Looks less and less often, and never opens anything.
            var pause = 0.0
            repeat {
                pause = min(pause + 2, 60)
                Thread.sleep(forTimeInterval: pause)
            } while !HelperReadiness.isReady(HelperInstaller.checkHelperStatus())

            self.resetFansToAuto()
            DispatchQueue.main.async {
                self.fanMonitor.helperReady = true
                self.fanMonitor.setupSystemObservers()
            }
        }
    }

    private func resetFansToAuto() {
        // Use SMC directly to read fan count, then ask helper to set each to auto
        if let smc = try? SMCConnection() {
            let fanCount = (try? smc.readFanCount()) ?? 0
            smc.close()
            for i in 0..<fanCount {
                helperConnection.setFanMode(fanIndex: i, isAuto: true) { _, _ in }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if isRunningTests { return }
        // Reset all fans back to auto so they aren't stuck at a fixed speed
        // while the app is closed. Performance mode preference is preserved
        // and will be re-applied on next launch.
        if let smc = try? SMCConnection() {
            let fanCount = (try? smc.readFanCount()) ?? 0
            smc.close()
            for i in 0..<fanCount {
                helperConnection.setFanMode(fanIndex: i, isAuto: true) { _, _ in }
            }
        }

        DiagnosticLogger.shared.stopLogging()
        fanMonitor.stopMonitoring()
        systemInfo.stopMonitoring()
        memoryInfo.stopMonitoring()
        batteryInfo.stopMonitoring()
        cpuInfo.stopMonitoring()
        helperConnection.disconnect()
    }
}

// Manual entry point — sets AppDelegate as the NSApp delegate and runs
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
