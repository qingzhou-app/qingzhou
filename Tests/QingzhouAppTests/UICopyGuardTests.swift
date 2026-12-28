import Foundation
import XCTest

final class UICopyGuardTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // QingzhouAppTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    func testCheckUICopyScriptSelfTestAndRepositoryScan() throws {
        try runGuard(arguments: ["scripts/check-ui-copy.py", "--self-test"])
        try runGuard(arguments: ["scripts/check-ui-copy.py"])
    }

    private func runGuard(arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.currentDirectoryURL = repoRoot
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        XCTAssertEqual(
            process.terminationStatus,
            0,
            "Command failed: python3 \(arguments.joined(separator: " "))\nstdout:\n\(stdout)\nstderr:\n\(stderr)"
        )
    }
}
