import Foundation

/// Small XCTest-free test runner. The Command Line Tools installation on this
/// Mac does not ship XCTest, so tests are plain async functions reported by
/// this harness. It exits non-zero when any expectation fails.
@MainActor
final class TestRunner {
    private(set) var passed = 0
    private(set) var failed = 0
    private var failureMessages: [String] = []

    func run(_ name: String, _ body: @MainActor () async throws -> Void) async {
        let failuresBefore = failed
        let started = Date()
        do {
            try await body()
        } catch {
            recordFailure("unexpected thrown error: \(error)")
        }
        let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        if failed == failuresBefore {
            passed += 1
            print("  PASS  \(name) (\(milliseconds) ms)")
        } else {
            print("  FAIL  \(name) (\(milliseconds) ms)")
        }
    }

    func expect(_ condition: Bool, _ message: String = "", line: UInt = #line) {
        if condition { return }
        recordFailure("line \(line): \(message)")
    }

    func expectEqual<T: Equatable>(
        _ actual: T,
        _ expected: T,
        _ message: String = "",
        line: UInt = #line
    ) {
        if actual == expected { return }
        let prefix = message.isEmpty ? "" : "\(message) — "
        recordFailure("line \(line): \(prefix)expected \(expected), got \(actual)")
    }

    func expectNil<T>(_ value: T?, _ message: String = "", line: UInt = #line) {
        if value == nil { return }
        let prefix = message.isEmpty ? "" : "\(message) — "
        recordFailure("line \(line): \(prefix)expected nil, got \(String(describing: value))")
    }

    func expectClose(_ actual: Date, _ expected: Date, tolerance: TimeInterval = 0.002, _ message: String = "", line: UInt = #line) {
        if abs(actual.timeIntervalSince(expected)) <= tolerance { return }
        let prefix = message.isEmpty ? "" : "\(message) — "
        recordFailure("line \(line): \(prefix)dates differ by \(actual.timeIntervalSince(expected))s")
    }

    private func recordFailure(_ message: String) {
        failed += 1
        failureMessages.append(message)
        print("        ✗ \(message)")
    }

    func finish() -> Int32 {
        print("")
        print("Results: \(passed) passed, \(failed) failed")
        if !failureMessages.isEmpty {
            print("")
            print("Failures:")
            for message in failureMessages {
                print("  - \(message)")
            }
        }
        return failed == 0 ? 0 : 1
    }
}

/// Polls a main-actor condition until it becomes true or the timeout elapses.
@MainActor
func waitUntil(
    timeout: TimeInterval = 3.0,
    intervalNanoseconds: UInt64 = 2_000_000,
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: intervalNanoseconds)
    }
    return condition()
}

/// Records conversation activity callbacks without capturing mutable state in a
/// concurrently-executing closure.
actor ActivityRecorder {
    private var entries: [String?] = []

    func record(_ prompt: String?) {
        entries.append(prompt)
    }

    func snapshot() -> [String?] {
        entries
    }
}

/// Creates an isolated `UserDefaults` suite and returns its cleanup name too.
func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "com.jobpilot.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}
