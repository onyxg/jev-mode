import XCTest
@testable import JevCore

final class TextSkillTests: XCTestCase {
    func testVersionOneMigrationPreservesDefinitionsAndBackup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("skills.json")
        let original = Data(#"{"version":1,"skills":[{"id":"11111111-1111-1111-1111-111111111111","name":"Work","phrases":["begin work"],"enabled":true,"steps":[{"id":"22222222-2222-2222-2222-222222222222","kind":"openWebsite","target":"https://example.com"}]}]}"#.utf8)
        try original.write(to: file)
        let previous = try SkillStorage.load(from: file)
        XCTAssertNil(previous[0].textInput)
        XCTAssertNil(previous[0].steps[0].queryParameter)
        let updated = try StarterSkills.addingMissing(to: previous)
        try SkillStorage.save(updated, to: file)
        let backup = directory.appendingPathComponent("skills-v1-before-text-input.json")
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual(try SkillStorage.load(from: file), updated)
        XCTAssertEqual(updated.first, previous.first)
        XCTAssertEqual(try StarterSkills.addingMissing(to: updated), updated)
        try SkillStorage.save(updated, to: file)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testTextContractsAndReservedSearchExceptionAreNarrow() throws {
        let templates = StarterSkills.definitions
        XCTAssertNoThrow(try SkillRules.validateTargets(templates[0], apps: []))
        var invalid = templates[0]
        invalid.textInput = nil
        XCTAssertThrowsError(try SkillRules.validate([invalid]))
        invalid = templates[0]
        invalid.steps.append(SkillStep(kind: .runShortcut, target: "Dangerous"))
        XCTAssertThrowsError(try SkillRules.validate([invalid]))
        invalid = templates[1]
        invalid.steps.append(SkillStep(kind: .openWebsite, target: "https://example.com"))
        XCTAssertThrowsError(try SkillRules.validate([invalid]))
        invalid = templates[1]
        invalid.steps[0].target = "claude://code/new?folder=/tmp"
        XCTAssertThrowsError(try SkillRules.validate([invalid]))
        invalid = templates[0]
        invalid.steps[0].queryParameter = "q&folder"
        XCTAssertThrowsError(try SkillRules.validate([invalid]))
    }

    func testCleanupPreservesExactNamesOperatorsQuotesAndNegation() throws {
        let payload = #""Um" C++ & C# -site:example.com API v2 not 23 café 日本語"#
        let command = "could you please Google \(payload)"
        XCTAssertEqual(try TextInputPolicy.validate(payload, command: command, skillName: "Google Search", kind: .query), payload)
        for changed in [
            "C++ & C# -site:example.com API v2 not 23 café 日本語",
            #""Um" C++ & C# -site:example.com API v2 23 café 日本語"#,
            #""Um" C++ & C# -site:example.com API v2 not 23"#,
            payload + " more",
            ""
        ] {
            XCTAssertThrowsError(try TextInputPolicy.validate(changed, command: command, skillName: "Google Search", kind: .query))
        }
        XCTAssertThrowsError(try TextInputPolicy.validate("weather", command: "do not Google weather", skillName: "Google Search", kind: .query))
        XCTAssertThrowsError(try TextInputPolicy.validate("weather", command: "my colleague said Google weather", skillName: "Google Search", kind: .query))
        XCTAssertThrowsError(try TextInputPolicy.validate("print hello", command: "Claude explain how to print hello", skillName: "New Claude chat", kind: .prompt))
        XCTAssertEqual(try TextInputPolicy.validate("coffee", command: "look up coffee on Google", skillName: "Google Search", kind: .query), "coffee")
    }

    func testClaudeTargetOnlyComesFromInitialCommandFraming() throws {
        for (command, expected) in [
            ("desktop Claude explain v2", ClaudeTarget.desktop),
            ("code Claude explain v2", .code),
            ("please open desktop Claude explain v2", .desktop),
            ("start a new code Claude session explain v2", .code),
            ("Claude code a Swift function", .website),
            ("Claude explain desktop code examples", .website),
            ("Claude write code for a desktop application", .website),
            ("Claude explain the word code", .website)
        ] {
            let result = ClaudeTarget.resolve(command: command)
            XCTAssertEqual(result.target, expected, command)
            XCTAssertTrue(result.command.contains("Claude"), command)
        }
        XCTAssertEqual(ClaudeTarget.resolve(command: "Claude explain code", defaultTarget: .desktop).target, .desktop)
        let prompt = #"do not change API v2 & q=x#fragment "quoted" 日本語"#
        for target in [ClaudeTarget.desktop, .code] {
            let url = try target.draftURL(text: prompt)
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.scheme, "claude")
            XCTAssertEqual(parts.host, target == .code ? "code" : "claude.ai")
            XCTAssertEqual(parts.path, "/new")
            XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "q", value: prompt)])
        }
        let website = try XCTUnwrap(URLComponents(url: ClaudeTarget.website.draftURL(text: prompt), resolvingAgainstBaseURL: false))
        XCTAssertEqual(website.scheme, "https")
        XCTAssertEqual(website.host, "claude.ai")
        XCTAssertEqual(website.path, "/new")
        XCTAssertEqual(website.queryItems, [URLQueryItem(name: "q", value: prompt)])
        XCTAssertTrue(try ClaudeTarget.desktop.draftURL(text: "explain C++").absoluteString.contains("C%2B%2B"))
    }

    func testRoutingEnvelopeSeparatesPayloadWithoutConvertingNegatedOrReportedRequests() {
        let skills = StarterSkills.definitions
        XCTAssertEqual(
            TextInputPolicy.routingEnvelope(command: "Claude do not rewrite this prompt", skills: skills)?.command,
            "Claude [spoken text input]"
        )
        XCTAssertEqual(
            TextInputPolicy.routingEnvelope(command: "code Claude help write a test", skills: skills)?.command,
            "code Claude [spoken text input]"
        )
        for command in ["do not Google weather", "my colleague said Claude explain Swift", "open Google Chrome", #"repeat "Claude explain Swift""#] {
            XCTAssertNil(TextInputPolicy.routingEnvelope(command: command, skills: skills), command)
        }
        XCTAssertThrowsError(try TextInputPolicy.validate(
            "start a new Claude chat", command: "start a new Claude chat", skillName: "New Claude chat", kind: .prompt
        ))
        XCTAssertThrowsError(try TextInputPolicy.validate(
            "Google Search algorithms", command: "Google Search algorithms", skillName: "Google Search", kind: .query
        ))
        let command = "please start a new Claude chat with the prompt explain why 23 is prime"
        let candidates = TextInputPolicy.cleanupCandidates(command: command, skillName: "New Claude chat", kind: .prompt)
        XCTAssertTrue(candidates.contains("explain why 23 is prime"))
        XCTAssertFalse(candidates.contains(command))
        XCTAssertFalse(candidates.contains("chat with the prompt explain why 23 is prime"))
    }

    func testSearchQueryCannotChangeSavedDestinationOrInjectParameters() throws {
        let step = SkillStep(kind: .searchWebsite, target: "https://example.com/search?lang=en&q=old", queryParameter: "q")
        let query = "https://evil.example/?q=x&folder=/tmp #fragment + café"
        let url = try TextInputPolicy.searchURL(step: step, text: query)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.host, "example.com")
        XCTAssertEqual(parts.path, "/search")
        XCTAssertNil(parts.fragment)
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "lang", value: "en"), URLQueryItem(name: "q", value: query)])
        XCTAssertThrowsError(try TextInputPolicy.searchURL(step: step, text: ""))
        XCTAssertTrue(try TextInputPolicy.searchURL(step: step, text: "C++").absoluteString.contains("q=C%2B%2B"))
        XCTAssertTrue(CommandPolicy.googleURL(query: "C++").absoluteString.contains("q=C%2B%2B"))
    }

    func testDictatedTextExtendsQuietGapOnly() {
        var endpoint = SpeechEndpoint(quietSeconds: 0.9)
        endpoint.textChanged(at: 0)
        endpoint.voice(at: 0)
        XCTAssertEqual(endpoint.remaining(at: 1, extraQuiet: 0), 0)
        XCTAssertEqual(endpoint.remaining(at: 1, extraQuiet: 0.8), 0.7, accuracy: 0.001)
        XCTAssertTrue(TextInputPolicy.isDictatingText("Claude explain actors"))
        XCTAssertFalse(TextInputPolicy.isDictatingText("open Chrome"))
    }
}
