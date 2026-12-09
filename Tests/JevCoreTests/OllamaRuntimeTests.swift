import XCTest
@testable import JevCore

@MainActor
private final class FakeOllamaProcess: OllamaServerProcess {
    var isRunning = false
    var exitStatus: Int32 = 1
    var launches = 0
    var terminations = 0
    var onRun: (() -> Void)?
    var ignoresTermination = false

    func run() throws { launches += 1; isRunning = true; onRun?() }
    func terminate() {
        terminations += 1
        if !ignoresTermination { isRunning = false }
    }
}

@MainActor
final class OllamaRuntimeTests: XCTestCase {
    func testExistingServerIsReusedAndNeverStoppedOrAdopted() async throws {
        let process = FakeOllamaProcess()
        let runtime = OllamaRuntime(healthCheck: { true }, makeProcess: { process })
        try await runtime.ensureRunning()
        XCTAssertTrue(runtime.isRunning)
        XCTAssertFalse(runtime.isOwned)
        XCTAssertEqual(process.launches, 0)
        do {
            try await runtime.stop()
            XCTFail("An external server must not be stopped")
        } catch { XCTAssertTrue(error.localizedDescription.contains("not started by Jev")) }
        runtime.shutdown()
        XCTAssertEqual(process.terminations, 0)
    }

    func testOwnedServerWaitsForHealthAndStopsOnlyItsProcess() async throws {
        let process = FakeOllamaProcess()
        var probes = 0
        let runtime = OllamaRuntime(healthCheck: {
            probes += 1
            return process.isRunning && probes >= 3
        }, makeProcess: { process }, attempts: 5, interval: .milliseconds(1))
        try await runtime.ensureRunning()
        XCTAssertGreaterThanOrEqual(probes, 3)
        XCTAssertTrue(runtime.isRunning)
        XCTAssertTrue(runtime.isOwned)
        try await runtime.ensureRunning()
        XCTAssertEqual(process.launches, 1)
        try await runtime.stop()
        XCTAssertEqual(process.terminations, 1)
        XCTAssertFalse(runtime.isRunning)
        XCTAssertFalse(runtime.isOwned)
    }

    func testMissingInstallationAndInvalidHealthSurfaceErrorsWithoutLaunching() async {
        let process = FakeOllamaProcess()
        for healthFails in [false, true] {
            let runtime = OllamaRuntime(healthCheck: {
                if healthFails { throw JevError.runtime("Invalid local service") }
                return false
            }, makeProcess: {
                if !healthFails { throw JevError.runtime("Ollama not installed") }
                return process
            })
            do {
                try await runtime.ensureRunning()
                XCTFail("Setup must fail")
            } catch {
                XCTAssertNotNil(runtime.problem)
                XCTAssertFalse(runtime.isChanging)
                XCTAssertFalse(runtime.isOwned)
            }
        }
        XCTAssertEqual(process.launches, 0)
    }

    func testStartupTimeoutTerminatesChildAndRetainsNoUntrackedProcess() async {
        let process = FakeOllamaProcess()
        let runtime = OllamaRuntime(healthCheck: { false }, makeProcess: { process }, attempts: 2, interval: .milliseconds(1))
        do {
            try await runtime.ensureRunning()
            XCTFail("Unresponsive server must fail startup")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("ready"))
        }
        XCTAssertEqual(process.terminations, 1)
        XCTAssertFalse(runtime.isOwned)
        XCTAssertFalse(runtime.isRunning)
    }

    func testUnexpectedExitIsVisibleAndReplacementServerIsNotAdopted() async throws {
        let process = FakeOllamaProcess()
        var external = false
        let runtime = OllamaRuntime(healthCheck: { external || process.isRunning }, makeProcess: { process })
        try await runtime.ensureRunning()
        process.isRunning = false
        external = true
        await runtime.refresh()
        XCTAssertTrue(runtime.isRunning)
        XCTAssertFalse(runtime.isOwned)
        XCTAssertTrue(runtime.problem?.contains("exited") == true)
        runtime.shutdown()
        XCTAssertEqual(process.terminations, 0)
    }

    func testCancellationDuringReadinessStopsOwnedChild() async {
        let process = FakeOllamaProcess()
        let runtime = OllamaRuntime(healthCheck: { false }, makeProcess: { process }, interval: .milliseconds(1))
        let task = Task { try await runtime.ensureRunning() }
        while process.launches == 0 { await Task.yield() }
        task.cancel()
        do {
            try await task.value
            XCTFail("Cancelled startup must not succeed")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(process.isRunning)
        XCTAssertFalse(runtime.isOwned)
        XCTAssertNil(runtime.problem)
    }

    func testStopTimeoutRetainsOwnershipAndAllowsRetry() async throws {
        let process = FakeOllamaProcess()
        let runtime = OllamaRuntime(healthCheck: { process.isRunning }, makeProcess: { process }, attempts: 2, interval: .milliseconds(1))
        try await runtime.ensureRunning()
        process.ignoresTermination = true
        do {
            try await runtime.stop()
            XCTFail("Stop timeout must be visible")
        } catch { XCTAssertTrue(error.localizedDescription.contains("not exited")) }
        XCTAssertTrue(runtime.isOwned)
        process.ignoresTermination = false
        try await runtime.stop()
        XCTAssertFalse(runtime.isOwned)
    }

    func testLiveLocalServerStartStop() async throws {
        guard ProcessInfo.processInfo.environment["JEV_TEST_OLLAMA_LIFECYCLE"] == "1" else {
            throw XCTSkip("Opt-in real Ollama lifecycle check")
        }
        let runtime = OllamaRuntime()
        await runtime.refresh()
        guard !runtime.isRunning, runtime.problem == nil else {
            throw XCTSkip("An existing service must not be disturbed")
        }
        defer { runtime.shutdown() }
        try await runtime.ensureRunning()
        XCTAssertTrue(runtime.isOwned)
        XCTAssertTrue(runtime.isRunning)
        try await runtime.stop()
        XCTAssertFalse(runtime.isOwned)
        XCTAssertFalse(runtime.isRunning)
    }
}
