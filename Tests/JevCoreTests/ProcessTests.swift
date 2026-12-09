import XCTest
@testable import JevCore

@MainActor
final class ProcessTests: XCTestCase {
    func testArgumentsAreLiteralAndOutputIsCaptured() async throws {
        let literal = "hello; $(not-a-command)"
        let result = try await ProcessJob().run(
            executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["%s", literal], captureOutput: true
        )
        XCTAssertEqual(String(decoding: result, as: UTF8.self), literal)
    }

    func testFailureAndTimeoutAreErrors() async {
        do {
            _ = try await ProcessJob().run(
                executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], captureOutput: false
            )
            XCTFail("A nonzero exit must throw")
        } catch { XCTAssertTrue(error.localizedDescription.contains("status")) }
        do {
            _ = try await ProcessJob().run(
                executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], captureOutput: false,
                timeoutSeconds: 0.05
            )
            XCTFail("A timed-out process must throw")
        } catch { XCTAssertTrue(error.localizedDescription.contains("timed out")) }
    }

    func testCancellationAndFailedLaunchDoNotHang() async {
        let task = Task {
            try await ProcessJob().run(
                executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], captureOutput: false
            )
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation must throw") }
        catch { XCTAssertTrue(error is CancellationError) }
        do {
            _ = try await ProcessJob().run(
                executable: URL(fileURLWithPath: "/does-not-exist/jev-test"),
                arguments: [], captureOutput: true
            )
            XCTFail("Failed launch must throw")
        } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
    }

    func testOversizedOutputIsDrainedWithoutDeadlockAndRejected() async {
        do {
            _ = try await ProcessJob().run(
                executable: URL(fileURLWithPath: "/usr/bin/printf"),
                arguments: ["%s", String(repeating: "x", count: 70_000)], captureOutput: true,
                timeoutSeconds: 3
            )
            XCTFail("Oversized output must throw")
        } catch { XCTAssertTrue(error.localizedDescription.contains("too large"), error.localizedDescription) }
    }
}
