import XCTest
@testable import JevCore

private final class StubProtocol: URLProtocol {
    static var respond: ((URLRequest) -> (Int, Data))!
    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        let stream = request.httpBodyStream!
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            precondition(count >= 0, "Request body stream failed")
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data) = Self.respond(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class TraceCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [APITrace] = []
    func add(_ trace: APITrace) { lock.lock(); defer { lock.unlock() }; storage.append(trace) }
    var events: [APITrace] { lock.lock(); defer { lock.unlock() }; return storage }
}

final class OllamaTraceTests: XCTestCase {
    private func client(
        status: Int = 200, choice: String = "search_google", verification: Double = 0.99,
        remote: Bool = false, capabilities: [String] = ["decision"],
        unknownChoice: Bool = false, choiceProbability: Double = 0.99
    ) -> OllamaClient {
        StubProtocol.respond = { request in
            XCTAssertEqual(request.url?.host, "127.0.0.1")
            if status != 200 { return (status, Data(#"{"error":"test failure"}"#.utf8)) }
            if request.url?.path == "/api/show" {
                var info: [String: Any] = ["capabilities": capabilities]
                if remote { info["remote_host"] = "https://example.com" }
                return (200, try! JSONSerialization.data(withJSONObject: info))
            }
            XCTAssertEqual(request.url?.path, "/v1/systemone")
            let body = try! JSONSerialization.jsonObject(with: StubProtocol.body(of: request)) as! [String: Any]
            XCTAssertNil(body["messages"])
            XCTAssertNil(body["format"])
            let questions = body["questions"] as! [String: [String: Any]]
            if questions["verify"] != nil {
                return (200, try! JSONSerialization.data(withJSONObject: [
                    "answers": ["verify": ["type": "noul", "noul": verification]]
                ]))
            }
            let options = questions["route"]!["criteria"] as! [String: String]
            let selected = unknownChoice ? "unoffered" : choice
            let probabilities = Dictionary(uniqueKeysWithValues: options.keys.map {
                ($0, $0 == selected ? choiceProbability : (1 - choiceProbability) / Double(options.count - 1))
            })
            return (200, try! JSONSerialization.data(withJSONObject: [
                "answers": ["route": ["type": "choice", "choice": selected, "probabilities": probabilities]]
            ]))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return OllamaClient(session: URLSession(configuration: configuration))
    }

    func testMetadataTracesDoNotContainCommandOrPayloadByDefault() async throws {
        let collector = TraceCollector()
        let result = try await client().decide(
            command: "search Google for coffee", apps: [], model: OllamaClient.defaultModel,
            trace: { collector.add($0) }
        )
        XCTAssertEqual(result.decision.query, "coffee")
        XCTAssertEqual(result.evidence?.selectedOption, "search_google")
        XCTAssertEqual(result.evidence?.probabilities["search_google"], 0.99)
        XCTAssertEqual(result.evidence?.verificationProbability, 0.99)
        XCTAssertEqual(collector.events.count, 6)
        XCTAssertTrue(collector.events.allSatisfy { $0.details == nil })
        XCTAssertEqual(collector.events.last?.statusCode, 200)
        XCTAssertGreaterThan(collector.events.last?.requestBytes ?? 0, 0)
        XCTAssertEqual(collector.events.last?.endpoint, "/v1/systemone")
    }

    func testPayloadCaptureIsExplicitAndRedactsCommonSecrets() async throws {
        let collector = TraceCollector()
        _ = try await client().decide(
            command: "search Google for Bearer private-token", apps: [], model: "test-local",
            trace: { collector.add($0) }, includePayloads: true
        )
        let details = collector.events.compactMap(\.details).joined()
        XCTAssertTrue(details.contains("REQUEST"))
        XCTAssertTrue(details.contains("RESPONSE"))
        XCTAssertTrue(details.contains("[REDACTED]"))
        XCTAssertFalse(details.contains("private-token"))
    }

    func testHTTPFailuresAreVisibleAndStillThrow() async {
        let collector = TraceCollector()
        do {
            try await client(status: 503).prepare(model: "test-local", trace: { collector.add($0) })
            XCTFail("HTTP failure must throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("test failure"))
        }
        XCTAssertEqual(collector.events.last?.phase, "failed")
        XCTAssertEqual(collector.events.last?.statusCode, 503)
        XCTAssertNil(collector.events.last?.details)
    }

    func testUnknownChoiceCannotReachVerification() async {
        let collector = TraceCollector()
        do {
            _ = try await client(unknownChoice: true).decide(
                command: "search Google for coffee", apps: [], model: "test-local",
                trace: { collector.add($0) }
            )
            XCTFail("Unknown selections must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("out-of-list"))
        }
        XCTAssertEqual(collector.events.count, 4)
    }

    func testLowVerificationBlocksSkillInsteadOfFallingThroughToBuiltIns() async throws {
        let skill = SavedSkill(name: "Workspace", phrases: ["start workspace"], steps: [
            SkillStep(kind: .openWebsite, target: "https://example.com")
        ])
        let result = try await client(choice: skill.id.uuidString, verification: 0.84).decideSkill(
            command: "start workspace", skills: [skill], model: "test-local"
        )
        XCTAssertEqual(result.decision.skillID, skill.id.uuidString)
        XCTAssertEqual(result.decision.confidencePercent, 84)
        XCTAssertEqual(result.evidence?.verificationProbability, 0.84)
        XCTAssertEqual(result.evidence?.probabilities[skill.id.uuidString], 0.99)
        XCTAssertThrowsError(try result.decision.approvedSkill(in: [skill]))
        var lowered = skill
        lowered.minimumConfidencePercent = 84
        XCTAssertEqual(try result.decision.approvedSkill(in: [lowered]), lowered)
        let audit = DecisionAudit.skill(result, skills: [lowered])
        XCTAssertEqual(audit.passedConfidenceGate, true)
        XCTAssertEqual(audit.requiredConfidencePercent, 84)
    }

    func testNoMatchIncludesChoiceEvidenceButDoesNotVerify() async throws {
        let collector = TraceCollector()
        let saved = StarterSkills.definitions[1]
        let result = try await client(choice: "none").decideSkill(
            command: "unrelated request", skills: [saved], model: "test-local",
            trace: { collector.add($0) }
        )
        XCTAssertEqual(result.evidence?.selectedOption, "none")
        XCTAssertNil(result.evidence?.verificationProbability)
        XCTAssertEqual(collector.events.count, 4)
        let audit = DecisionAudit.skill(result, skills: [saved])
        XCTAssertEqual(audit.alternatives.first?.tool, saved.name)
        XCTAssertEqual(audit.choiceProbability, 0.99)
    }

    func testConfiguredThresholdAppliesToBothHeadsWithConservativeRounding() async throws {
        var saved = StarterSkills.definitions[1]
        for (choice, verification) in [(0.849, 0.99), (0.99, 0.849)] {
            let result = try await client(
                choice: saved.id.uuidString, verification: verification, choiceProbability: choice
            ).decideSkill(command: "Claude explain Swift", skills: [saved], model: "test-local")
            XCTAssertEqual(result.decision.confidencePercent, 84)
            saved.minimumConfidencePercent = 85
            XCTAssertThrowsError(try result.decision.approvedSkill(in: [saved]))
            saved.minimumConfidencePercent = 84
            XCTAssertEqual(try result.decision.approvedSkill(in: [saved]), saved)
            let audit = DecisionAudit.skill(result, skills: [saved])
            XCTAssertEqual(audit.choiceProbability, choice)
            XCTAssertEqual(audit.verificationProbability, verification)
        }
    }

    func testInvalidVerificationFailsClosed() async {
        do {
            _ = try await client(verification: 1.01).decide(
                command: "search Google for coffee", apps: [], model: "test-local"
            )
            XCTFail("Invalid verification must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("invalid request verification"))
        }
    }

    func testRemoteAndChatOnlyModelsAreRejectedBeforeRouting() async {
        do {
            try await client(remote: true).prepare(model: "namespaced/local")
            XCTFail("Remote model must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("remote service"))
        }
        do {
            try await client(capabilities: ["completion"]).prepare(model: "test-local")
            XCTFail("Chat-only model must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("decision model"))
        }
    }

        func testQwenCleanupUsesSeparateLocalCompletionAndPrivateStructuredOutput() async throws {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubProtocol.self]
            StubProtocol.respond = { request in
                let body = try! JSONSerialization.jsonObject(with: StubProtocol.body(of: request)) as! [String: Any]
                XCTAssertEqual(body["model"] as? String, OllamaClient.cleanupModel)
                if request.url?.path == "/api/show" {
                    return (200, Data(#"{"capabilities":["completion","thinking"]}"#.utf8))
                }
                XCTAssertEqual(request.url?.path, "/api/chat")
                XCTAssertEqual(body["think"] as? Bool, false)
                XCTAssertEqual(body["stream"] as? Bool, false)
                XCTAssertNotNil(body["format"])
                return (200, Data(#"{"done":true,"done_reason":"stop","message":{"content":"{\"text\":\"explain API v2 not v3\"}"}}"#.utf8))
            }
            let collector = TraceCollector()
            let result = try await OllamaClient(session: URLSession(configuration: configuration)).cleanText(
                command: "Claude explain API v2 not v3", skill: StarterSkills.definitions[1],
                trace: { collector.add($0) }
            )
            XCTAssertEqual(result.text, "explain API v2 not v3")
            XCTAssertTrue(collector.events.allSatisfy { $0.details == nil })
        }

        func testCleanupMetadataDoesNotLeakTextAndRejectsChangedContent() async throws {
            for (content, accepted) in [("API v2 not v3", true), ("API v2 v3", false), ("", false)] {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [StubProtocol.self]
                StubProtocol.respond = { request in
                    if request.url?.path == "/api/show" {
                        return (200, Data(#"{"capabilities":["completion"]}"#.utf8))
                    }
                    let payload = try! JSONSerialization.data(withJSONObject: ["text": content])
                    return (200, try! JSONSerialization.data(withJSONObject: [
                        "done": true, "message": ["content": String(decoding: payload, as: UTF8.self)]
                    ]))
                }
                let collector = TraceCollector()
                do {
                    let result = try await OllamaClient(session: URLSession(configuration: configuration)).cleanText(
                        command: "Google API v2 not v3", skill: StarterSkills.definitions[0],
                        trace: { collector.add($0) }
                    )
                    XCTAssertTrue(accepted)
                    XCTAssertEqual(result.text, content)
                } catch {
                    XCTAssertFalse(accepted, error.localizedDescription)
                }
                XCTAssertTrue(collector.events.allSatisfy { $0.details == nil })
            }
    }
}
