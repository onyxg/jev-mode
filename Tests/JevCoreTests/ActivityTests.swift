import XCTest
@testable import JevCore

final class ActivityTests: XCTestCase {
    func testBufferEvictsOldEventsAndCanScrubPayloads() {
        var buffer = ActivityBuffer(capacity: 2)
        for number in 1...3 {
            buffer.append(ActivityEvent(stage: "Test", message: "Event \(number)", details: "private content"))
        }
        XCTAssertEqual(buffer.events.map(\.message), ["Event 2", "Event 3"])
        buffer.removeDetails()
        XCTAssertTrue(buffer.events.allSatisfy { $0.details == nil })
        buffer.clear()
        XCTAssertTrue(buffer.events.isEmpty)
    }

    func testCommonCredentialsAreRedactedRecursively() {
        let input = Data(#"{"Authorization":"Bearer abc-secret","nested":{"api_key":"key-secret","password":"password-secret"},"content":"Bearer inline-secret and https://example.com/?token=url-secret&x=visible","message":"sk-abcdefghijklmnop"}"#.utf8)
        let result = DebugRedactor.json(input)
        for secret in ["abc-secret", "key-secret", "password-secret", "inline-secret", "url-secret", "sk-abcdefghijklmnop"] {
            XCTAssertFalse(result.contains(secret), secret)
        }
        XCTAssertTrue(result.contains("[REDACTED]"))
        XCTAssertTrue(result.contains("visible"))
    }

    func testDebugPayloadMemoryIsBounded() {
        let text = DebugRedactor.text(String(repeating: "x", count: 100_000))
        XCTAssertLessThan(text.utf8.count, 16_500)
        XCTAssertTrue(text.contains("Truncated"))
        XCTAssertTrue(DebugRedactor.json(Data(repeating: 65, count: 70_000)).contains("omitted"))
    }
}
