import Cocoa
import Combine
import IOKit.ps

final class FanMonitor: ObservableObject {
    @Published var fans: [FanInfo] = []
    @Published var sensors: [TemperatureSensor] = []
    @Published var smcError: String?
    @Published var helperReady = false

    /// The hottest sensor temperature from the last poll (diagnostics)
    @Published var peakTemperature: Double = 0
    /// How hot the case feels on a lap: hottest skin / battery / palm-rest sensor. Drives Cool + the scale.
    @Published var lapTemperature: Double = 0
    /// Label of the sensor currently holding `peakTemperature` (e.g. "CPU Die (Peak)")
    @Published var peakTemperatureLabel: String = ""
    /// Peak temperature for the CPU zone (nil if no CPU sensors discovered)
    @Published var peakCpuTemperature: Double = 0
    /// Peak temperature for the GPU zone
    @Published var peakGpuTemperature: Double = 0
    /// Peak temperature for the SSD zone
    @Published var peakSsdTemperature: Double = 0
    /// The target RPM % that Cool is currently requesting while engaged (0–100); 0 when idle
    @Published var performanceCurvePercent: Double = 0
    /// True when battery saver has suppressed Cool
    @Published var batterySaverActive = false
    /// True when Cool is on and hysteresis engagement is active (driving fans)
    @Published var coolingEngaged = false
    /// Live ProcessInfo thermal state for Cool throttle cue (Fair / Serious / Critical).
    @Published var processThermalState: ProcessInfo.ThermalState = .nominal

    /// User overrides that persist across poll cycles
    @Published var manualOverrides: [Int: Bool] = [:]   // fanIndex → manual on/off
    @Published var targetOverrides: [Int: Double] = [:]  // fanIndex → target RPM

    /// Set by AppDelegate after helper is ready
    var helper: HelperConnection?

    /// Set by StatusBarController when the status menu opens/closes — controls adaptive poll interval
    var isMenuVisible = false {
        didSet { updatePollInterval() }
    }

    var smc: SMCConnection?
    private var timer: Timer?
    private var discoveredSensors: [String: TemperatureSensor] = [:]
    /// After initial discovery, only poll keys that have been found at least once
    private var activeSensorKeys: Set<String>?
    private var discoveryPollCount: Int = 0
    /// Track whether performance mode was active last poll so we can reset fans on toggle-off
    private var wasPerformanceModeActive = false

    // MARK: - Static Fan Property Cache
    private var cachedFanCount: Int?
    private var cachedMinRPM: [Int: Double] = [:]
    private var cachedMaxRPM: [Int: Double] = [:]

    // MARK: - Background Queue
    private let smcQueue = DispatchQueue(label: "com.idevtim.ChillMac.smc")
    /// Guard against overlapping poll cycles
    private var pollInFlight = false
    /// Counter for periodic full fan reads when menu is hidden (for diagnostic accuracy)
    private var backgroundPollCount: UInt = 0

    // MARK: - Thermal Zones

    private enum ThermalZone {
        case cpu, gpu, ssd, lap
    }

    /// Which SMC sensor keys belong to each thermal zone
    private static let zoneSensorKeys: [ThermalZone: Set<String>] = [
        .cpu: ["Tp09","Tp0T","Tp01","Tp05","Tp0D","Tp0H","Tp0L","Tp0P","Tp0X","Tp0b",
               "TCDX","TCMb","TCMz","TCHP","TC0P","TC0D"],
        .gpu: ["TPDX","TPMP","TPSP","TG0P","TG0D"],
        .ssd: ["TH0x","TH0a","TH0b"],
        // What a lap feels: skin max, battery cells on the bottom case, palm rest.
        // ponytail: Macs with none of these (desktops) read 0 → Max/Ultra never engage, macOS keeps
        // the fans; Full still works. Add a die-temperature fallback if desktops need Max/Ultra.
        .lap: ["TVSx","TB0T","TB1T","TB2T","Ts0P"],
    ]

    private static let chipSensorKeys = zoneSensorKeys[.cpu, default: []].union(zoneSensorKeys[.gpu, default: []])

    // MARK: - Fan Speed Smoothing

    /// Exponential moving average of lap temperature while engaged
    private var smoothedLap: Double?
    /// Fan level (0…1) that holds the lap at target — the controller's integral state while engaged
    private var holdFan: Double?
    /// Track the last RPM we actually sent to each fan for gradual ramping
    private var lastSentRPM: [Int: Double] = [:]
    private var lastSentAt: [Int: ContinuousClock.Instant] = [:]
    static let signOfLife = Duration.seconds(10)
    /// The helper said no, or nothing, when macOS should have got the fans. Asked again with the next poll.
    private var stillToGiveBack = false

    /// Fans up while the lid is closed and the chip is really hot, in every mode
    private(set) var closedLid = ClosedLidCooling()
    private var lidHadFansAt: ContinuousClock.Instant?
    /// The last speed macOS wanted, as a part of the top speed. Used only on `smcQueue`.
    private var macOSLevel = 0.0

    /// Track whether system is asleep so we skip fan commands
    private var systemAsleep = false
    /// Guard against double-registering system observers
    private var observersInstalled = false
    /// Track whether performance curve is suspended (screen sleep/lock)
    private var performanceSuspended = false
    /// Hysteresis: seconds lap temperature has stayed at or below the release point while engaged
    private var secondsBelowRelease: TimeInterval = 0
    private var lastEngagementEval: Date?
    /// Cached ProcessInfo thermal gate
    private var thermalForceEngage = false
    private var thermalObserver: NSObjectProtocol?

    // MARK: - System Event Observers

    /// Call once after helper is ready. Listens for sleep/wake/lid-close to reset fans.
    func setupSystemObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true

        let ws = NSWorkspace.shared.notificationCenter

        ws.addObserver(self, selector: #selector(handleSleep), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleWake), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleScreenSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleScreenWake), name: NSWorkspace.screensDidWakeNotification, object: nil)

        // Screen lock/unlock (Ctrl+Cmd+Q, fast user switch, etc.)
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(handleScreenLocked), name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
        dnc.addObserver(self, selector: #selector(handleScreenUnlocked), name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)

        refreshThermalForceEngage()
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshThermalForceEngage()
        }
    }

    private func refreshThermalForceEngage() {
        let state = ProcessInfo.processInfo.thermalState
        if processThermalState != state {
            processThermalState = state
        }
        thermalForceEngage = (state == .serious || state == .critical)
    }

    @objc private func handleSleep() {
        let shouldReset = DisplaySleepFanPolicy.shouldResetFansOnSystemWillSleep(
            keepClosedOnPower: AppSettings.shared.keepFansClosedOnPower,
            keepOnScreenSleep: AppSettings.shared.keepFansOnScreenSleep,
            onAC: PowerSource.isOnAC
        )
        if !shouldReset {
            // Lid-close often posts willSleep after screensDidSleep. Do not undo a keep decision
            // by forcing fans back to auto — especially keepClosedOnPower + AC.
            NSLog("FanMonitor: system willSleep — keeping fans active (user preference)")
            return
        }
        NSLog("FanMonitor: system going to sleep — resetting fans to auto")
        systemAsleep = true
        resetAllFansToAuto()
    }

    @objc private func handleWake() {
        NSLog("FanMonitor: system woke up")
        systemAsleep = false
        // Performance curve will reapply on next poll cycle automatically
    }

    @objc private func handleScreenSleep() {
        if DisplaySleepFanPolicy.shouldKeepFansThroughDisplaySleep(
            keepClosedOnPower: AppSettings.shared.keepFansClosedOnPower,
            keepOnScreenSleep: AppSettings.shared.keepFansOnScreenSleep,
            onAC: PowerSource.isOnAC
        ) {
            NSLog("FanMonitor: screen sleep — keeping fans active (user preference)")
            return
        }
        NSLog("FanMonitor: screen sleep (lid closed) — suspending performance, resetting fans")
        performanceSuspended = true
        resetAllFansToAuto()
    }

    @objc private func handleScreenWake() {
        NSLog("FanMonitor: screen woke (lid opened)")
        performanceSuspended = false
        // Don't wait for the next poll to give the fans back
        if closedLid.level != nil { poll() }
        resumePerformanceImmediately()
    }

    @objc private func handleScreenLocked() {
        if DisplaySleepFanPolicy.shouldKeepFansThroughDisplaySleep(
            keepClosedOnPower: AppSettings.shared.keepFansClosedOnPower,
            keepOnScreenSleep: AppSettings.shared.keepFansOnScreenSleep,
            onAC: PowerSource.isOnAC
        ) {
            NSLog("FanMonitor: screen locked — keeping fans active (user preference)")
            return
        }
        NSLog("FanMonitor: screen locked — suspending performance, resetting fans")
        performanceSuspended = true
        resetAllFansToAuto()
    }

    @objc private func handleScreenUnlocked() {
        NSLog("FanMonitor: screen unlocked")
        performanceSuspended = false
        resumePerformanceImmediately()
    }

    /// Reset all fans back to auto mode.
    /// Uses SMC fan count directly so this works even if `fans` array is empty or stale.
    func resetAllFansToAuto() {
        guard let helper = helper else { return }

        // Read fan count from SMC directly — fans array may be empty on sleep
        let fanCount: Int
        if let smc = try? SMCConnection() {
            fanCount = max((try? smc.readFanCount()) ?? 0, fans.count)
            smc.close()
        } else {
            fanCount = fans.count
        }

        for i in 0..<fanCount {
            giveBack(i, helper: helper)
        }

        wasPerformanceModeActive = false
        smoothedLap = nil
        holdFan = nil
        lastSentRPM.removeAll()
        DispatchQueue.main.async {
            self.manualOverrides.removeAll()
            self.targetOverrides.removeAll()
            self.performanceCurvePercent = 0
        }
    }

    /// After screen wake/unlock, trigger an immediate poll so fans don't wait up to 2s.
    /// Runs on main thread to avoid "Publishing changes from within view updates" warnings.
    private func resumePerformanceImmediately() {
        guard AppSettings.shared.performanceMode, helperReady, smc != nil else { return }
        // Small delay to let the auto-reset XPC calls complete first
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.poll()
        }
    }

    // MARK: - Battery State (lightweight check for battery saver)

    private struct BatterySaverPolicy {
        let enabled: Bool
        let forcePerformanceOnBattery: Bool
        let threshold: Int
    }

    private func checkBatterySaver(policy: BatterySaverPolicy) -> Bool {
        guard policy.enabled, !policy.forcePerformanceOnBattery else { return false }

        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let firstSource = sources.first,
              let info = IOPSGetPowerSourceDescription(snapshot, firstSource)?.takeUnretainedValue() as? [String: Any]
        else { return false }

        let isOnAC = (info[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
        if isOnAC { return false }

        let charge = info[kIOPSCurrentCapacityKey] as? Int ?? 100
        return charge <= policy.threshold
    }

    func startMonitoring() {
        do {
            smc = try SMCConnection()
            smcError = nil
        } catch {
            smcError = error.localizedDescription
            return
        }

        poll()
        schedulePollTimer()
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        smc?.close()
        smc = nil
        cachedFanCount = nil
        cachedMinRPM.removeAll()
        cachedMaxRPM.removeAll()
        removeSystemObservers()
    }

    /// Current poll interval: 2s when menu visible, performance mode active or getting hot with the lid closed, 10s idle
    private var currentPollInterval: TimeInterval {
        if isMenuVisible || AppSettings.shared.performanceMode || closedLid.isWatchingClosely { return 2.0 }
        return 10.0
    }

    private func schedulePollTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: currentPollInterval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        // .common: also while the menu is open, or the helper takes the silence for a crash
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Re-evaluate poll interval when conditions change
    func updatePollInterval() {
        guard let timer, timer.timeInterval != currentPollInterval else { return }
        schedulePollTimer()
    }

    private func removeSystemObservers() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func poll() {
        guard let smc = smc, !pollInFlight else { return }
        pollInFlight = true
        let menuVisible = isMenuVisible
        let performanceMode = AppSettings.shared.performanceMode
        let lidClosed = Self.closedLidCounts(switchOn: AppSettings.shared.closedLidCooling)
        let helperReadySnapshot = helperReady
        let manualOverridesSnapshot = manualOverrides
        let targetOverridesSnapshot = targetOverrides
        let batterySaverPolicy = BatterySaverPolicy(
            enabled: AppSettings.shared.batterySaverEnabled,
            forcePerformanceOnBattery: AppSettings.shared.forcePerformanceOnBattery,
            threshold: AppSettings.shared.batterySaverThreshold
        )

        smcQueue.async { [weak self] in
            guard let self else { return }
            var updatedFans: [FanInfo]?
            var pollError: String?

            // Read fans
            do {
                let fanCount = try self.cachedFanCount ?? smc.readFanCount()
                if self.cachedFanCount == nil { self.cachedFanCount = fanCount }

                var fanSnapshot: [FanInfo] = []

                // Full read every cycle when visible or when the app may hold the fans, to see that the last
                // command worked; every 15th cycle when hidden to keep diagnostic samples accurate
                // without constant IOKit overhead
                self.backgroundPollCount += 1
                let needsFullRead = menuVisible || performanceMode || lidClosed || self.backgroundPollCount % 15 == 0

                for i in 0..<fanCount {
                    let current = self.clampRPM((try? smc.readFanSpeed(index: i)) ?? 0)

                    // Use cached min/max — they're hardware constants
                    let minRPM: Double
                    if let cached = self.cachedMinRPM[i] {
                        minRPM = cached
                    } else {
                        var raw = self.clampRPM((try? smc.readFanMinSpeed(index: i)) ?? 0)
                        if raw < 100 { raw = 1000 }
                        self.cachedMinRPM[i] = raw
                        minRPM = raw
                    }

                    let maxRPM: Double
                    if let cached = self.cachedMaxRPM[i] {
                        maxRPM = cached
                    } else {
                        var raw = self.clampRPM((try? smc.readFanMaxSpeed(index: i)) ?? 6500)
                        if raw < 1000 || raw <= minRPM { raw = 15000 }
                        self.cachedMaxRPM[i] = raw
                        maxRPM = raw
                    }

                    // Skip target/mode reads when menu is hidden — saves 2 IOKit calls per fan
                    let target: Double
                    let isManual: Bool
                    if needsFullRead {
                        target = self.clampRPM((try? smc.readFanTargetSpeed(index: i)) ?? 0)
                        isManual = (try? smc.readFanMode(index: i)) ?? manualOverridesSnapshot[i] ?? false
                    } else {
                        target = targetOverridesSnapshot[i] ?? 0
                        isManual = manualOverridesSnapshot[i] ?? false
                    }

                    let name: String
                    if fanCount == 1 {
                        name = "Fan"
                    } else if i == 0 {
                        name = "Left Fan"
                    } else if i == 1 {
                        name = "Right Fan"
                    } else {
                        name = "Fan \(i + 1)"
                    }

                    fanSnapshot.append(FanInfo(
                        id: i,
                        name: name,
                        currentRPM: current,
                        minRPM: minRPM,
                        maxRPM: maxRPM,
                        targetRPM: target,
                        isManualMode: isManual
                    ))
                }

                updatedFans = fanSnapshot
                if lidClosed, let fan = fanSnapshot.first,
                   let wanted = (try? smc.readMacOSFanSpeed()) ?? (fan.isManualMode ? nil : fan.targetRPM) {
                    self.macOSLevel = self.clampRPM(wanted) / fan.maxRPM
                }
            } catch {
                pollError = error.localizedDescription
            }

            // Read temperature sensors — after 5 full discovery passes, only poll active keys
            self.discoveryPollCount += 1
            let keysToProbe: [(key: String, label: String)]
            if let activeKeys = self.activeSensorKeys {
                keysToProbe = SMCKey.temperatureKeys.filter { activeKeys.contains($0.key) }
            } else {
                keysToProbe = SMCKey.temperatureKeys
            }

            // Only what the chip answered just now: `discoveredSensors` keeps old values
            var hottestNow: Double?
            for (key, label) in keysToProbe {
                if let temp = try? smc.readTemperature(key: key), temp > 0, temp < 150 {
                    self.discoveredSensors[key] = TemperatureSensor(id: key, label: label, temperature: temp)
                    if Self.chipSensorKeys.contains(key) { hottestNow = max(hottestNow ?? 0, temp) }
                }
            }

            // After 5 discovery passes, lock to only discovered keys
            if self.activeSensorKeys == nil && self.discoveryPollCount >= 5 && !self.discoveredSensors.isEmpty {
                self.activeSensorKeys = Set(self.discoveredSensors.keys)
            }

            let stableSensors = SMCKey.temperatureKeys.compactMap { key, _ in
                self.discoveredSensors[key]
            }
            let hottest = stableSensors.max { $0.temperature < $1.temperature }
            let peak = hottest?.temperature ?? 0
            let peakLabel = hottest?.label ?? ""

            // Categorical peaks by thermal zone (used by DiagnosticLogger)
            func zonePeak(_ zone: ThermalZone) -> Double {
                guard let keys = Self.zoneSensorKeys[zone] else { return 0 }
                return keys.compactMap { self.discoveredSensors[$0]?.temperature }.max() ?? 0
            }
            let cpuPeak = zonePeak(.cpu)
            let gpuPeak = zonePeak(.gpu)
            let ssdPeak = zonePeak(.ssd)
            let lapPeak = zonePeak(.lap)
            let macOSLevel = self.macOSLevel
            let batterySaverShouldSuppress = performanceMode && helperReadySnapshot
                ? self.checkBatterySaver(policy: batterySaverPolicy)
                : false

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                defer { self.pollInFlight = false }

                if let pollError {
                    self.smcError = pollError
                } else if self.smcError != nil {
                    self.smcError = nil
                }

                // Only publish when menu is visible or somebody needs fan data (a Cool mode, the closed lid),
                // to avoid unnecessary SwiftUI view diffs while the menu is closed.
                if let updatedFans,
                   (self.isMenuVisible || performanceMode || lidClosed),
                   self.fans != updatedFans {
                    self.fans = updatedFans
                }

                // Threshold @Published updates — EMA produces hundredths-of-a-degree noise that
                // would otherwise fire SwiftUI invalidations every 2s for the entire 24/7 lifetime
                // of the app, even with the menu closed.
                let tempEpsilon = 0.1
                if abs(self.peakTemperature - peak) >= tempEpsilon {
                    self.peakTemperature = peak
                }
                if self.peakTemperatureLabel != peakLabel {
                    self.peakTemperatureLabel = peakLabel
                }
                if abs(self.peakCpuTemperature - cpuPeak) >= tempEpsilon {
                    self.peakCpuTemperature = cpuPeak
                }
                if abs(self.peakGpuTemperature - gpuPeak) >= tempEpsilon {
                    self.peakGpuTemperature = gpuPeak
                }
                if abs(self.peakSsdTemperature - ssdPeak) >= tempEpsilon {
                    self.peakSsdTemperature = ssdPeak
                }
                if abs(self.lapTemperature - lapPeak) >= tempEpsilon {
                    self.lapTemperature = lapPeak
                }
                // Only publish sensor array UI data when the menu is visible
                if self.isMenuVisible {
                    if self.sensors != stableSensors {
                        self.sensors = stableSensors
                    }
                }
                // Defer curve/UI publishes to the next turn so they don't land mid-body
                // while SwiftUI is still applying the fan/sensor updates above.
                DispatchQueue.main.async {
                    self.steerFans(
                        lidClosed: lidClosed, hottest: hottestNow, macOSLevel: macOSLevel,
                        batterySaverShouldSuppress: batterySaverShouldSuppress
                    )
                    self.updatePollInterval()
                }
            }
        }
    }

    // MARK: - Fans Up With the Lid Closed

    /// The lid is closed, and that matters: the switch is on.
    static func closedLidCounts(switchOn: Bool) -> Bool {
        switchOn && Lid.isClosed
    }

    /// Cool and the closed lid each say how fast. Every fan gets the faster one, and macOS gets the fans back only
    /// when neither needs them.
    ///
    /// The closed lid doesn't look at `systemAsleep` or `performanceSuspended`: macOS mostly doesn't say
    /// "did wake" or "screen woke" then, so they would stay set all night.
    func steerFans(
        lidClosed: Bool, hottest: Double?, macOSLevel: Double, batterySaverShouldSuppress: Bool = false,
        now: ContinuousClock.Instant = .now
    ) {
        var speeds = coolSpeeds(batterySaverShouldSuppress: batterySaverShouldSuppress, at: now)
        guard let helper, helperReady else { return }
        let hadFans = closedLid.level != nil
        if let level = closedLid.step(lidClosed: lidClosed, hottest: hottest, now: now) {
            lidHadFansAt = now
            let percent = max(level * 100, speeds.isEmpty ? 0 : performanceCurvePercent)
            if performanceCurvePercent != percent { performanceCurvePercent = percent }
            for fan in fans {
                let rpm = ClosedLidCooling.rpm(
                    level: level, macOSLevel: macOSLevel, minRPM: fan.minRPM, maxRPM: fan.maxRPM
                )
                speeds[fan.id] = max(speeds[fan.id] ?? 0, rpm)
            }
        } else if speeds.isEmpty, hadFans || (stillToGiveBack && !coolingEngaged) {
            handFansToAuto(helper: helper)
        }
        for fan in fans {
            if let rpm = speeds[fan.id] { send(rpm, to: fan, helper: helper, now: now) }
        }
    }

    /// Sends a speed if it's new, if the chip doesn't have the last one (macOS or the helper took the fan back),
    /// and every 10 s as a sign of life: after 30 s without one the helper gives the fans back.
    private func send(_ rpm: Int, to fan: FanInfo, helper: HelperConnection, now: ContinuousClock.Instant = .now) {
        stillToGiveBack = false
        let target = targetOverrides[fan.id] ?? -1
        let chipHasIt = manualOverrides[fan.id] == true && fan.isManualMode && abs(fan.targetRPM - target) < 100
        let isDue = lastSentAt[fan.id].map { now - $0 >= Self.signOfLife } ?? true
        guard Double(rpm) != target || !chipHasIt || isDue else { return }
        lastSentAt[fan.id] = now

        let fanId = fan.id
        helper.setFanSpeed(fanIndex: fanId, rpm: rpm) { [weak self] ok, _ in
            guard let self else { return }
            DispatchQueue.main.async {
                FanTargetCommit.apply(
                    ok: ok,
                    fanId: fanId,
                    rpm: Double(rpm),
                    manualOverrides: &self.manualOverrides,
                    targetOverrides: &self.targetOverrides,
                    lastSentRPM: &self.lastSentRPM
                )
            }
        }
    }

    // MARK: - Performance Mode Fan Curve

    /// The speed Cool wants for each fan. Empty: it doesn't need them.
    private func coolSpeeds(batterySaverShouldSuppress: Bool, at time: ContinuousClock.Instant) -> [Int: Int] {
        // Skip fan commands while system is asleep or performance is suspended (screen lock/sleep)
        guard !systemAsleep, !performanceSuspended else { return [:] }

        let performanceEnabled = AppSettings.shared.performanceMode && helperReady

        // Re-evaluate poll interval when performance mode changes
        if performanceEnabled != wasPerformanceModeActive || (performanceEnabled && !wasPerformanceModeActive) {
            updatePollInterval()
        }

        // Battery saver: suppress Cool when on battery below threshold
        let batterySaving = performanceEnabled && batterySaverShouldSuppress
        let coolOn = performanceEnabled && !batterySaving
        if batterySaverActive != batterySaving {
            batterySaverActive = batterySaving
        }

        guard let helper = helper else { return [:] }

        // Cool turned off (or battery saver) → hand fans back to macOS auto
        if wasPerformanceModeActive && !coolOn {
            wasPerformanceModeActive = false
            coolingEngaged = false
            secondsBelowRelease = 0
            lastEngagementEval = nil
            handFansToAuto(helper: helper)
            return [:]
        }

        guard coolOn else {
            if coolingEngaged { coolingEngaged = false }
            return [:]
        }
        wasPerformanceModeActive = true

        let intent = AppSettings.shared.coolIntent
        let lap = lapTemperature

        // Hysteresis: how long the lap has sat at or below the release point, fans eased to idle
        let now = Date()
        let dt = lastEngagementEval.map { min(now.timeIntervalSince($0), 5) } ?? 2
        lastEngagementEval = now
        if coolingEngaged, (holdFan ?? 0) <= CoolingEngagement.releaseFanLevel,
           let release = CoolingEngagement.releaseCelsius(intent: intent), lap <= release {
            secondsBelowRelease += dt
        } else {
            secondsBelowRelease = 0
        }

        let next = CoolingEngagement.nextState(
            currentlyEngaged: coolingEngaged,
            lapCelsius: lap,
            intent: intent,
            thermalForceEngage: thermalForceEngage,
            secondsBelowRelease: secondsBelowRelease
        )

        if next == .idle {
            if coolingEngaged {
                coolingEngaged = false
                secondsBelowRelease = 0
                handFansToAuto(helper: helper)
            }
            if performanceCurvePercent != 0 {
                performanceCurvePercent = 0
            }
            return [:]
        }

        if !coolingEngaged {
            coolingEngaged = true
            secondsBelowRelease = 0
        }

        // One smoothed lap temperature drives every fan. The hold starts from the fans' current speed
        // so taking over from macOS is seamless. Not from the closed lid's speed, also not while they still slow
        // down from it: they would stay loud for minutes. Serious/critical thermal state → 100%
        // (Apple: "Fans are running at maximum speed"), still slew-limited below.
        let smoothed = smoothedLap.map { $0 + PerformanceCurve.smoothing * (lap - $0) } ?? lap
        smoothedLap = smoothed
        let lidHadFans = lidHadFansAt.map { time - $0 < .seconds(10) } ?? false
        let currentLevel = lidHadFans ? 0
            : fans.map { min(max(($0.currentRPM - $0.minRPM) / ($0.maxRPM - $0.minRPM), 0), 1) }.max() ?? 0
        let control = PerformanceCurve.step(hold: holdFan ?? currentLevel, lapCelsius: smoothed, intent: intent)
        holdFan = control.hold
        let pct = thermalForceEngage ? 1 : control.fan

        let curvePercent = pct * 100
        if abs(performanceCurvePercent - curvePercent) >= 0.5 {
            performanceCurvePercent = curvePercent
        }

        var speeds: [Int: Int] = [:]
        for fan in fans {
            let desiredRPM = fan.minRPM + pct * (fan.maxRPM - fan.minRPM)
            // Glide from the last command, or from the fan's actual speed when taking over from macOS.
            let fromRPM = lastSentRPM[fan.id] ?? max(fan.currentRPM, fan.minRPM)
            let rampedRPM = min(
                max(desiredRPM, fromRPM - PerformanceCurve.rampDownRPMPerPoll),
                fromRPM + PerformanceCurve.rampUpRPMPerPoll
            )
            let rounded = (rampedRPM / 100).rounded() * 100

            // Deadband on the unrounded value: a demand sitting on a rounding boundary must not
            // flip the target ±100 RPM every few polls.
            let currentTarget = targetOverrides[fan.id] ?? -1
            speeds[fan.id] = Int(abs(rampedRPM - currentTarget) >= 100 ? rounded : currentTarget)
        }
        return speeds
    }

    private func giveBack(_ fanId: Int, helper: HelperConnection) {
        helper.setFanMode(fanIndex: fanId, isAuto: true) { [weak self] ok, _ in
            if !ok { DispatchQueue.main.async { self?.stillToGiveBack = true } }
        }
    }

    private func handFansToAuto(helper: HelperConnection) {
        stillToGiveBack = false
        // Cool may be done while the closed lid still needs the fans. `steerFans` gives them back later.
        for fan in fans where closedLid.level == nil {
            giveBack(fan.id, helper: helper)
        }
        manualOverrides.removeAll()
        targetOverrides.removeAll()
        if performanceCurvePercent != 0 {
            performanceCurvePercent = 0
        }
        smoothedLap = nil
        holdFan = nil
        lastSentRPM.removeAll()
    }

    /// Clamp RPM to a sane range — guards against bad float/fpe2 decoding
    private func clampRPM(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 20000)
    }
}
