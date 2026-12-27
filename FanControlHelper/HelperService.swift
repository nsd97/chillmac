import Foundation
import IOKit

class HelperService: NSObject, HelperProtocol {
    private static var hasSetTestMode = false
    private static let logFile = "/tmp/ChillMacHelper.log"

    /// Calls from the app, the timer and the sleep notice come on different threads.
    private static let lock = NSLock()
    private static var watch = FanWatch()
    private static var isLooking = false
    /// Whether the app at the other end of this connection has set a fan.
    private var holdsFans = false

    private static func log(_ message: String) {
        // File logging disabled — uncomment to re-enable
        // let timestamp = ISO8601DateFormatter().string(from: Date())
        // let line = "[\(timestamp)] \(message)\n"
        // if let data = line.data(using: .utf8) {
        //     if FileManager.default.fileExists(atPath: logFile) {
        //         if let handle = FileHandle(forWritingAtPath: logFile) {
        //             handle.seekToEndOfFile()
        //             handle.write(data)
        //             handle.closeFile()
        //         }
        //     } else {
        //         FileManager.default.createFile(atPath: logFile, contents: data)
        //     }
        // }
    }

    func setFanSpeed(fanIndex: Int, rpm: Int, reply: @escaping (Bool, String?) -> Void) {
        HelperService.log("setFanSpeed fan=\(fanIndex) rpm=\(rpm)")
        defer { HelperService.lookAfterFans() }
        HelperService.lock.lock()
        defer { HelperService.lock.unlock() }
        guard HelperService.watch.take(now: .now) else {
            reply(false, "Not now: the Mac goes to sleep, or the chip has just refused a speed")
            return
        }
        holdsFans = true
        do {
            let smc = try SMCConnection()
            defer { smc.close() }

            #if arch(arm64)
            try enableTestModeIfNeeded(smc: smc)
            HelperService.log("  writing F\(fanIndex)Md=1 (manual mode)")
            try smc.writeFanModeKey(index: fanIndex, forced: true)
            #else
            try smc.writeForceMode(fanIndex: fanIndex, forced: true)
            #endif

            // Log key info for debugging encoding
            if let info = try? smc.getKeyInfo(SMCKey.fanTargetSpeed(fanIndex)) {
                let typeStr = fourCharCodeToString(info.dataType)
                HelperService.log("  F\(fanIndex)Tg keyInfo: size=\(info.dataSize) type='\(typeStr)'")
            }
            if let info = try? smc.getKeyInfo(SMCKey.fanMode(fanIndex)) {
                let typeStr = fourCharCodeToString(info.dataType)
                HelperService.log("  F\(fanIndex)Md keyInfo: size=\(info.dataSize) type='\(typeStr)'")
            }
            if let info = try? smc.getKeyInfo(SMCKey.testMode) {
                let typeStr = fourCharCodeToString(info.dataType)
                HelperService.log("  Ftst keyInfo: size=\(info.dataSize) type='\(typeStr)'")
            }

            HelperService.log("  writing F\(fanIndex)Tg=\(rpm)")
            try smc.writeFanSpeed(index: fanIndex, rpm: Double(rpm))

            let took = HelperService.hasSpeed(smc: smc, fanIndex: fanIndex, rpm: rpm)
            if !took { HelperService.watch.refused(now: .now) }
            reply(took, took ? nil : "The fan didn't take the speed")
        } catch {
            HelperService.log("  FAILED: \(error)")
            HelperService.watch.refused(now: .now)
            reply(false, error.localizedDescription)
        }
    }

    /// Reads back whether the speed arrived. The chip gets a second for it, because a "no" here gives the fans back.
    private static func hasSpeed(smc: SMCConnection, fanIndex: Int, rpm: Int) -> Bool {
        for _ in 0..<10 {
            #if arch(arm64)
            let isHeld = (try? smc.readFanMode(index: fanIndex)) == true
            #else
            let isHeld = true
            #endif
            if isHeld, let target = try? smc.readFanTargetSpeed(index: fanIndex), abs(target - Double(rpm)) < 100 {
                return true
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    /// Gives back all fans, whichever one is named: macOS runs them together.
    func setFanMode(fanIndex: Int, isAuto: Bool, reply: @escaping (Bool, String?) -> Void) {
        HelperService.log("setFanMode fan=\(fanIndex) auto=\(isAuto)")
        guard isAuto else {
            // A fan that's held without a speed would stay at its old one, even at 0
            reply(false, "Set a speed instead")
            return
        }
        HelperService.lock.withLock { HelperService.watch.appGivesBack() }
        HelperService.lookAfterFans()
        let isBack = HelperService.lock.withLock { HelperService.watch.macOSHasFans }
        reply(isBack, isBack ? nil : "Not back yet, the helper goes on trying")
    }

    func getVersion(reply: @escaping (String) -> Void) {
        reply(kHelperVersion)
    }

    func dumpFanKeys(reply: @escaping (String) -> Void) {
        // Also scan for all temperature keys
        scanTemperatureKeys()

        var result = ""
        do {
            let smc = try SMCConnection()
            defer { smc.close() }

            let fanCount = try smc.readFanCount()
            result += "Fan count: \(fanCount)\n"

            for i in 0..<fanCount {
                result += "\n--- Fan \(i) ---\n"
                for key in [
                    SMCKey.fanActualSpeed(i),
                    SMCKey.fanMinSpeed(i),
                    SMCKey.fanMaxSpeed(i),
                    SMCKey.fanTargetSpeed(i),
                    SMCKey.fanMode(i)
                ] {
                    do {
                        let info = try smc.getKeyInfo(key)
                        let output = try smc.readKey(key)
                        let b = output.bytes
                        let typeStr = fourCharCodeToString(info.dataType)
                        let rawHex = String(format: "%02X %02X %02X %02X", b.0, b.1, b.2, b.3)
                        let fpe2 = decodeFPE2(b.0, b.1)
                        let flt = decodeFloat32(b.0, b.1, b.2, b.3)
                        result += "  \(key): size=\(info.dataSize) type='\(typeStr)' raw=[\(rawHex)] fpe2=\(fpe2) flt=\(flt)\n"
                    } catch {
                        result += "  \(key): ERROR \(error)\n"
                    }
                }
            }
        } catch {
            result += "ERROR: \(error)\n"
        }
        HelperService.log("dumpFanKeys:\n\(result)")
        reply(result)
    }

    private func scanTemperatureKeys() {
        do {
            let smc = try SMCConnection()
            defer { smc.close() }

            let keyCount = try smc.getKeyCount()
            HelperService.log("Scanning \(keyCount) SMC keys for temperature sensors...")

            var tempKeys: [(key: String, value: Double, size: UInt32, type: String)] = []

            for i in 0..<keyCount {
                guard let keyName = try? smc.getKeyAtIndex(i) else { continue }
                guard keyName.hasPrefix("T") else { continue }
                guard let info = try? smc.getKeyInfo(keyName) else { continue }
                guard let output = try? smc.readKey(keyName) else { continue }

                let typeStr = fourCharCodeToString(info.dataType)
                var temp: Double = 0

                if info.dataSize >= 4 {
                    temp = decodeFloat32(output.bytes.0, output.bytes.1, output.bytes.2, output.bytes.3)
                } else {
                    temp = decodeSP78(output.bytes.0, output.bytes.1)
                }

                if temp > 0 && temp < 150 {
                    tempKeys.append((keyName, temp, info.dataSize, typeStr))
                }
            }

            var result = "Found \(tempKeys.count) temperature keys:\n"
            for tk in tempKeys {
                result += "  \(tk.key): \(String(format: "%.1f", tk.value))°C (size=\(tk.size) type='\(tk.type)')\n"
            }
            HelperService.log(result)
        } catch {
            HelperService.log("Temperature scan failed: \(error)")
        }
    }

    #if arch(arm64)
    private func enableTestModeIfNeeded(smc: SMCConnection) throws {
        if !HelperService.hasSetTestMode {
            HelperService.log("  enabling test mode (Ftst=1)")
            try smc.writeTestMode(enabled: true)
            HelperService.hasSetTestMode = true
            HelperService.log("  test mode enabled")
        }
    }
    #endif

    // MARK: - Giving the fans back

    /// The app quit, crashed or closed the connection.
    func appLeft() {
        HelperService.lock.withLock {
            if holdsFans { HelperService.watch.appLeft() }
        }
        HelperService.lookAfterFans()
    }

    /// Gives the fans back when it's time, and looks again every 5 s until macOS has them.
    static func lookAfterFans() {
        lock.withLock {
            if watch.mustGiveBack(now: .now) { giveBack() }
            guard !watch.macOSHasFans, !isLooking else { return }
            isLooking = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                lock.withLock { isLooking = false }
                lookAfterFans()
            }
        }
    }

    /// Gives the fans back before the Mac sleeps.
    ///
    /// Not with IORegisterForSystemPower: when a Mac with its lid closed was only half awake ("dark wake") and
    /// sleeps again, the kernel doesn't tell those clients. It does tell these, and macOS waits for the answer.
    static func watchForSleep() {
        var created: IOPMConnection?
        let result = IOPMConnectionCreate("Fan Sooner Helper" as CFString, FanWatch.cpuCapability, &created)
        guard result == kIOReturnSuccess, let created else {
            NSLog("HelperService: no sleep notice from macOS (%d)", result)
            return
        }
        _ = IOPMConnectionSetNotification(created, nil) { _, connection, token, capabilities in
            HelperService.lock.withLock { HelperService.watch.powerChanged(capabilities: capabilities, now: .now) }
            HelperService.lookAfterFans()
            _ = IOPMConnectionAcknowledgeEvent(connection, token)
        }
        IOPMConnectionSetDispatchQueue(created, .main)
    }

    static func cleanupOnExit() {
        lock.withLock {
            if !watch.macOSHasFans { giveBack() }
        }
    }

    /// Needs `lock`. If a fan doesn't go back, `lookAfterFans` tries again.
    private static func giveBack() {
        guard let smc = try? SMCConnection() else { return }
        defer { smc.close() }
        guard let fanCount = try? smc.readFanCount() else { return }
        var allBack = true
        #if arch(arm64)
        try? smc.writeTestMode(enabled: false)
        hasSetTestMode = false
        #endif
        for i in 0..<fanCount {
            #if arch(arm64)
            try? smc.writeFanModeKey(index: i, forced: false)
            if (try? smc.readFanMode(index: i)) != false { allBack = false }
            #else
            do { try smc.writeForceMode(fanIndex: i, forced: false) } catch { allBack = false }
            #endif
        }
        if allBack { watch.gaveBack() }
    }
}
