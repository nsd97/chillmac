import AppKit
import Testing
@testable import ChillMac

/// From the readings to the helper: the real FanMonitor, with a helper that only writes down what it's told.
@MainActor
@Suite("Closed lid, wired up", .tags(.unit, .fan), .serialized)
struct ClosedLidWiringTests {
    private final class Recorder: HelperConnection {
        var heard: [String] = []
        var saysYes = true

        override func setFanSpeed(fanIndex: Int, rpm: Int, completion: @escaping (Bool, String?) -> Void) {
            heard.append("fan \(fanIndex): \(rpm)")
            completion(saysYes, nil)
        }

        override func setFanMode(fanIndex: Int, isAuto: Bool, completion: @escaping (Bool, String?) -> Void) {
            heard.append("fan \(fanIndex): \(isAuto ? "macOS" : "manual")")
            completion(saysYes, nil)
        }
    }

    private let helper = Recorder()
    private let monitor = FanMonitor()

    init() {
        monitor.helper = helper
        monitor.helperReady = true
        showFans(held: false, speeds: [1350, 1522])
    }

    private func showFans(held: Bool, speeds: [Double]) {
        let limits = [(1350.0, 5349.0), (1522.0, 5777.0)]
        monitor.fans = (0...1).map {
            FanInfo(id: $0, name: "", currentRPM: speeds[$0], minRPM: limits[$0].0, maxRPM: limits[$0].1,
                    targetRPM: speeds[$0], isManualMode: held)
        }
    }

    /// One reading every 2 s, and what the helper heard meanwhile.
    private func run(
        from start: Int, to end: Int, celsius: Double, lidClosed: Bool = true, macOSLevel: Double = 0,
        clock: ContinuousClock.Instant
    ) async -> [String] {
        helper.heard = []
        for second in stride(from: start, through: end, by: 2) {
            monitor.steerFans(
                lidClosed: lidClosed, hottest: celsius, macOSLevel: macOSLevel, now: clock + .seconds(second)
            )
            // The helper's answers arrive on the main queue
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        return helper.heard
    }

    @Test("hot: up after 20 s, a sign of life in time, and back when the lid opens")
    func upAndBack() async {
        let clock = ContinuousClock.now
        #expect(await run(from: 0, to: 18, celsius: 95, clock: clock).isEmpty)
        #expect(await run(from: 20, to: 20, celsius: 95, clock: clock) == ["fan 0: 3800", "fan 1: 4100"])

        showFans(held: true, speeds: [3800, 4100])
        let quietTime = Int(FanWatch.longestSilence / .seconds(1)) - 4
        #expect(await run(from: 22, to: 22 + quietTime, celsius: 95, clock: clock).contains("fan 0: 3800"))

        #expect(await run(from: 50, to: 50, celsius: 95, lidClosed: false, clock: clock) == ["fan 0: macOS", "fan 1: macOS"])
    }

    @Test("the helper doesn't get the fans back: the app asks again until it does")
    func asksAgain() async {
        let clock = ContinuousClock.now
        _ = await run(from: 0, to: 20, celsius: 95, clock: clock)
        helper.saysYes = false
        let back = ["fan 0: macOS", "fan 1: macOS"]
        #expect(await run(from: 22, to: 24, celsius: 95, lidClosed: false, clock: clock) == back + back)
        helper.saysYes = true
        _ = await run(from: 26, to: 26, celsius: 95, lidClosed: false, clock: clock)
        #expect(await run(from: 28, to: 60, celsius: 95, lidClosed: false, clock: clock).isEmpty)
    }

    /// Puts the app in another mode, and back in its old one afterwards.
    private func inMode(_ mode: CoolIntent, _ body: () async throws -> Void) async rethrows {
        let before = AppSettings.shared.coolMode
        AppSettings.shared.setCoolMode(mode)
        defer { AppSettings.shared.setCoolMode(before) }
        try await body()
    }

    @Test("Max and Ultra with a cool case: a hot chip still turns the fans up, never slower than macOS wants",
          arguments: [CoolIntent.max, .ultra])
    func coolCase(mode: CoolIntent) async {
        await inMode(mode) {
            let clock = ContinuousClock.now
            monitor.lapTemperature = 30
            #expect(await run(from: 0, to: 18, celsius: 95, clock: clock).isEmpty)
            #expect(await run(from: 20, to: 20, celsius: 95, clock: clock) == ["fan 0: 3800", "fan 1: 4100"])
            #expect(abs(monitor.performanceCurvePercent - 60) < 0.5)
            #expect(await run(from: 22, to: 22, celsius: 95, macOSLevel: 0.9, clock: clock) == ["fan 0: 4900", "fan 1: 5200"])
            #expect(await run(from: 24, to: 24, celsius: 95, lidClosed: false, clock: clock) == ["fan 0: macOS", "fan 1: macOS"])
            #expect(await run(from: 26, to: 60, celsius: 95, lidClosed: false, clock: clock).isEmpty)
        }
    }

    @Test("a warm case too: every fan gets the faster speed", arguments: [CoolIntent.max, .ultra])
    func warmCase(mode: CoolIntent) async throws {
        try await inMode(mode) {
            let clock = ContinuousClock.now
            let limit = try #require(mode.lapLimitCelsius)
            // At its limit Cool wants about a quarter of the speed
            monitor.lapTemperature = limit
            let coolAlone = await run(from: 0, to: 18, celsius: 95, clock: clock)
            #expect(coolAlone.last == "fan 1: 2600")
            #expect(await run(from: 20, to: 20, celsius: 95, clock: clock) == ["fan 0: 3800", "fan 1: 4100"])

            // Far above it Cool wants everything, more than the closed lid
            monitor.lapTemperature = limit + 20
            let both = await run(from: 22, to: 40, celsius: 95, clock: clock)
            #expect(both.suffix(2) == ["fan 0: 5300", "fan 1: 5700"])
            // Never back and forth between the two
            let left = both.filter { $0.hasPrefix("fan 0") }
            #expect(left == left.sorted())

            // The lid opens: Cool still needs the fans and keeps them
            showFans(held: true, speeds: [5300, 5700])
            #expect(await run(from: 42, to: 50, celsius: 95, lidClosed: false, clock: clock).allSatisfy { !$0.contains("macOS") })
        }
    }

    @Test("Cool ends while the closed lid still needs the fans: macOS gets them only when the lid opens")
    func coolEnds() async {
        await inMode(.ultra) {
            let clock = ContinuousClock.now
            monitor.lapTemperature = 38
            _ = await run(from: 0, to: 20, celsius: 95, clock: clock)
            #expect(monitor.coolingEngaged)
            AppSettings.shared.setCoolMode(.native)
            #expect(await run(from: 22, to: 22, celsius: 95, clock: clock) == ["fan 0: 3800", "fan 1: 4100"])
            #expect(await run(from: 24, to: 24, celsius: 95, lidClosed: false, clock: clock) == ["fan 0: macOS", "fan 1: macOS"])
        }
    }

    @Test("Cool starts while the closed lid has the fans at full speed: they don't stay loud after it opens")
    func coolStartsLate() async throws {
        try await inMode(.ultra) {
            let clock = ContinuousClock.now
            monitor.lapTemperature = 30
            _ = await run(from: 0, to: 20, celsius: 100, clock: clock)
            showFans(held: true, speeds: [5349, 5777])
            monitor.lapTemperature = 37.6
            _ = await run(from: 22, to: 30, celsius: 100, clock: clock)
            #expect(monitor.coolingEngaged)
            let after = await run(from: 32, to: 140, celsius: 70, lidClosed: false, clock: clock)
            let last = try #require(after.last { $0.hasPrefix("fan 0") }.flatMap { Int($0.dropFirst(7)) })
            #expect(last < 2000)
        }
    }

    @Test("the screen is off and Cool pauses: the closed lid still works, and the fans don't stay loud afterwards")
    func screenOff() async throws {
        try await inMode(.ultra) {
            let clock = ContinuousClock.now
            let macOS = NSWorkspace.shared.notificationCenter
            monitor.setupSystemObservers()
            monitor.lapTemperature = 37.6
            macOS.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            #expect(await run(from: 0, to: 18, celsius: 95, clock: clock).isEmpty)
            #expect(await run(from: 20, to: 20, celsius: 95, clock: clock) == ["fan 0: 3800", "fan 1: 4100"])

            // The lid opens before the screen is on. Then Cool goes on, with the fans still fast
            #expect(await run(from: 22, to: 22, celsius: 95, lidClosed: false, clock: clock) == ["fan 0: macOS", "fan 1: macOS"])
            showFans(held: false, speeds: [5100, 5500])
            macOS.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            let after = await run(from: 24, to: 100, celsius: 70, lidClosed: false, clock: clock)
            let last = try #require(after.last { $0.hasPrefix("fan 0") }.flatMap { Int($0.dropFirst(7)) })
            #expect(last < 2000)
        }
    }

    @Test("only a closed lid counts, only with the switch on")
    func whenItCounts() {
        let real = Lid.state
        defer { Lid.state = real }
        Lid.state = { true }
        #expect(FanMonitor.closedLidCounts(switchOn: true))
        #expect(!FanMonitor.closedLidCounts(switchOn: false))
        Lid.state = { false }
        #expect(!FanMonitor.closedLidCounts(switchOn: true))
        Lid.state = { nil }
        #expect(!FanMonitor.closedLidCounts(switchOn: true))
    }

    /// Two fans, and the hottest spot at 97 °C. Every other key is missing.
    private final class HotChip: SMCConnection {
        override func readKey(_ key: String) throws -> SMCParamStruct {
            var answer = SMCParamStruct()
            answer.keyInfo.dataSize = 4
            if key == SMCKey.fanCount {
                answer.bytes.0 = 2
            } else if key == "TCMz" {
                let celsius = encodeFloat32(97)
                (answer.bytes.0, answer.bytes.1, answer.bytes.2, answer.bytes.3) = (celsius[0], celsius[1], celsius[2], celsius[3])
            } else {
                throw SMCError.keyNotFound(key)
            }
            return answer
        }
    }

    @Test("a poll passes the lid and the hottest spot on", arguments: [true, false], CoolIntent.allCases)
    func poll(lidClosed: Bool, mode: CoolIntent) async throws {
        let real = Lid.state
        defer { Lid.state = real }
        Lid.state = { lidClosed }
        monitor.smc = HotChip(withoutChip: ())
        monitor.fans = []
        try await inMode(mode) {
            monitor.poll()
            // It reads on its own queue and comes back to the main one. The hottest spot is published in between.
            for _ in 0..<200 where monitor.peakTemperature == 0 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(abs(monitor.peakTemperature - 97) < 0.01)
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        #expect(monitor.closedLid.isWatchingClosely == lidClosed)
        // The fans are read for the records only with the lid closed or in a Cool mode
        #expect(monitor.fans.count == (lidClosed || mode != .native ? 2 : 0))
    }

    @Test("the update check asks for this repo's releases, not the original's")
    func updateAddress() {
        #expect(UpdateChecker.apiURL.path == "/repos/nsd97/chillmac/releases/latest")
    }
}
