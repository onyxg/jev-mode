import XCTest
@testable import JevCore

final class SpeechTimingTests: XCTestCase {
    func testSpeakingWithoutTranscriptUpdatesKeepsCommandOpen() {
        var endpoint = SpeechEndpoint()
        endpoint.textChanged(at: 10)
        endpoint.voice(at: 10.8)
        XCTAssertGreaterThan(endpoint.remaining(at: 10.9), 0)
        XCTAssertGreaterThan(endpoint.remaining(at: 11.69), 0)
        XCTAssertEqual(endpoint.remaining(at: 11.71), 0)
    }

    func testLateTranscriptNeedsStabilityButNotAnotherLongDelay() {
        var endpoint = SpeechEndpoint()
        endpoint.voice(at: 10)
        endpoint.textChanged(at: 10.8)
        XCTAssertGreaterThan(endpoint.remaining(at: 11), 0)
        XCTAssertEqual(endpoint.remaining(at: 11.26), 0)
    }

    func testNoTextNeverEndsAndResetDiscardsPriorSpeech() {
        var endpoint = SpeechEndpoint()
        endpoint.voice(at: 10)
        XCTAssertGreaterThan(endpoint.remaining(at: 100), 0)
        endpoint.textChanged(at: 100)
        XCTAssertEqual(endpoint.remaining(at: 100.46), 0)
        endpoint.reset()
        XCTAssertGreaterThan(endpoint.remaining(at: 200), 0)
    }

    func testEnergyRejectsBackgroundAndOneTransientButTracksVoice() {
        var gate = VoiceEnergyGate()
        for _ in 0..<100 { XCTAssertFalse(gate.observe(rms: 0.002)) }
        XCTAssertFalse(gate.observe(rms: 0.1))
        XCTAssertFalse(gate.observe(rms: 0.002))
        XCTAssertFalse(gate.observe(rms: 0.04))
        XCTAssertTrue(gate.observe(rms: 0.04))
        XCTAssertTrue(gate.observe(rms: 0.04))
        XCTAssertFalse(gate.observe(rms: 0.002))
    }

    func testConfiguredQuietGapKeepsLongerPausesOpen() {
        var endpoint = SpeechEndpoint(quietSeconds: 1.5)
        endpoint.textChanged(at: 10)
        endpoint.voice(at: 10)
        XCTAssertGreaterThan(endpoint.remaining(at: 11), 0)
        XCTAssertEqual(endpoint.remaining(at: 11.51), 0)
    }

    func testConfiguredMicrophoneThresholdRejectsLowerVolume() {
        var gate = VoiceEnergyGate(minimumRMS: 0.03)
        for _ in 0..<20 { XCTAssertFalse(gate.observe(rms: 0.015)) }
        XCTAssertFalse(gate.observe(rms: 0.08))
        XCTAssertTrue(gate.observe(rms: 0.08))
    }
}
