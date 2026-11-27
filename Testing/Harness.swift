import Foundation

/// A minimal test runner: SwiftPM and Swift Testing are not usable with this Mac's command-line tools,
/// so tests are plain functions compiled with swiftc. Names read as specs.
struct TestCase {
    let name: String
    let body: () throws -> Void
}

nonisolated(unsafe) var currentFailures: [String] = []

func expect(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "", file: String = #fileID, line: Int = #line) {
    do {
        if try !condition() { currentFailures.append("\(file):\(line) \(message())") }
    } catch { currentFailures.append("\(file):\(line) threw \(error)") }
}

func expectEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", file: String = #fileID, line: Int = #line) {
    if a != b { currentFailures.append("\(file):\(line) expected \(b), got \(a) \(message)") }
}

func test(_ name: String, _ body: @escaping () throws -> Void) -> TestCase { TestCase(name: name, body: body) }

/// Runs every case (or those whose name or suite contains the first argument) and prints one line per case.
func runAll(_ suites: [(String, [TestCase])]) -> Int32 {
    var failed = 0, passed = 0
    let filter = CommandLine.arguments.dropFirst().first.flatMap { $0.isEmpty ? nil : $0 }
    for (suite, cases) in suites {
        for c in cases where filter == nil || c.name.contains(filter!) || suite.contains(filter!) {
            currentFailures = []
            do { try c.body() } catch { currentFailures.append("threw \(error)") }
            if currentFailures.isEmpty {
                passed += 1
                print("  ok   \(suite): \(c.name)")
            } else {
                failed += 1
                print("  FAIL \(suite): \(c.name)")
                for f in currentFailures { print("       \(f)") }
            }
        }
    }
    print("\n\(passed) passed, \(failed) failed")
    return failed == 0 ? 0 : 1
}
