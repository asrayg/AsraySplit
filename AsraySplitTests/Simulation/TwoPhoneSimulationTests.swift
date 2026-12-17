import XCTest
@testable import AsraySplit

/// Thousands of randomized trips between two or three phones (see docs/SCENARIOS.md). Every run ends with all
/// phones back online and checks that they agree with each other and with the server, and that nothing anyone
/// saved was lost or duplicated.
///
/// Default 200 trips (about a minute). Bigger runs:
///   TEST_RUNNER_SIM_SEEDS=5000 TEST_RUNNER_SIM_FIRST_SEED=1 xcodebuild test … -only-testing:AsraySplitTests/TwoPhoneSimulationTests
@MainActor
final class TwoPhoneSimulationTests: XCTestCase {
    private var seeds: Int { Int(ProcessInfo.processInfo.environment["SIM_SEEDS"] ?? "") ?? 200 }
    private var firstSeed: UInt64 { UInt64(ProcessInfo.processInfo.environment["SIM_FIRST_SEED"] ?? "") ?? 1 }

    func testRandomTripsConverge() async throws {
        var byKind: [String: (seed: UInt64, count: Int, example: String)] = [:]
        var steps = 0
        let started = Date()
        for seed in firstSeed..<(firstSeed + UInt64(seeds)) {
            let config = SimGenerator.make(seed: seed)
            let runner = SimRunner(config: config, seed: seed)
            let findings = await runner.run(quiesceEvery: seed % 3 == 0 ? 15 : 0)
            steps += runner.stepsRun
            for finding in findings {
                let kind = Self.kind(finding)
                if let existing = byKind[kind] { byKind[kind] = (existing.seed, existing.count + 1, existing.example) }
                else { byKind[kind] = (seed, 1, finding) }
            }
        }
        print("SIM: \(seeds) trips, \(steps) steps in \(Int(Date().timeIntervalSince(started)))s, \(byKind.count) kinds of finding")
        for (kind, value) in byKind.sorted(by: { $0.key < $1.key }) {
            let minimal = await Self.shrink(seed: value.seed, kind: kind)
            XCTFail("\(value.count)× \(value.example)\n  first seed \(value.seed); minimal steps (\(minimal.count)):\n    " + minimal.map(\.label).joined(separator: "\n    "))
        }
    }

    /// "end: Ben's expenses differ…" → "Ben's expenses differ" without names, numbers or labels, so findings group by cause.
    static func kind(_ finding: String) -> String {
        var text = finding
        if let colon = text.firstIndex(of: ":"), text[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "@" }) { text = String(text[text.index(after: colon)...]) }
        for name in ["Ana", "Ben", "Cleo"] { text = text.replacingOccurrences(of: name, with: "X") }
        return text.replacingOccurrences(of: #"\(.*\)|-?\d+"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// Removes steps one at a time while the same kind of finding still happens.
    static func shrink(seed: UInt64, kind: String) async -> [SimStep] {
        var config = SimGenerator.make(seed: seed)
        func fails(_ steps: [SimStep]) async -> Bool {
            var trial = config
            trial.steps = steps
            let findings = await SimRunner(config: trial, seed: seed).run()
            return findings.contains { Self.kind($0) == kind }
        }
        var steps = config.steps
        var index = steps.count - 1
        while index >= 0 {
            var candidate = steps
            candidate.remove(at: index)
            if await fails(candidate) { steps = candidate }
            index -= 1
        }
        config.steps = steps
        return steps
    }
}
