import Foundation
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
    private func run(from start: Int, to end: Int, celsius: Double, lidClosed: Bool = true, clock: ContinuousClock.Instant) async -> [String] {
        helper.heard = []
        for second in stride(from: start, through: end, by: 2) {
            monitor.applyClosedLidCooling(
                lidClosed: lidClosed, hottest: celsius, macOSLevel: 0, now: clock + .seconds(second)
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

    @Test("only a closed lid counts, only in Native, only with the switch on")
    func whenItCounts() {
        let real = Lid.state
        defer { Lid.state = real }
        Lid.state = { true }
        #expect(FanMonitor.closedLidCounts(switchOn: true, performanceMode: false))
        #expect(!FanMonitor.closedLidCounts(switchOn: false, performanceMode: false))
        #expect(!FanMonitor.closedLidCounts(switchOn: true, performanceMode: true))
        Lid.state = { false }
        #expect(!FanMonitor.closedLidCounts(switchOn: true, performanceMode: false))
        Lid.state = { nil }
        #expect(!FanMonitor.closedLidCounts(switchOn: true, performanceMode: false))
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

    @Test("a poll passes the lid and the hottest spot on", arguments: [true, false])
    func poll(lidClosed: Bool) async throws {
        let real = Lid.state
        defer { Lid.state = real }
        Lid.state = { lidClosed }
        monitor.smc = HotChip(withoutChip: ())
        monitor.fans = []
        monitor.poll()
        // It reads on its own queue and comes back to the main one. The hottest spot is published in between.
        for _ in 0..<200 where monitor.peakTemperature == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(abs(monitor.peakTemperature - 97) < 0.01)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(monitor.closedLid.isWatchingClosely == lidClosed)
        // Only with the lid closed the fans are read for the records
        #expect(monitor.fans.count == (lidClosed ? 2 : 0))
    }

    @Test("the update check asks for this repo's releases, not the original's")
    func updateAddress() {
        #expect(UpdateChecker.apiURL.path == "/repos/nsd97/chillmac/releases/latest")
    }
}
