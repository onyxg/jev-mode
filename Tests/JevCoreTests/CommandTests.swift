import XCTest
@testable import JevCore

final class CommandTests: XCTestCase {
    let chrome = InstalledApp(id: "com.google.Chrome", name: "Google Chrome", path: "/Applications/Google Chrome.app")

    func testWakePhraseBoundariesAndFirstOccurrence() {
        let wake = WakePhrase(aliases: ["Jev", "hey computer"])
        XCTAssertNil(wake.command(in: "rejuvenate the project"))
        XCTAssertNil(wake.command(in: "open Chrome"))
        XCTAssertEqual(wake.command(in: "JEV, open Chrome!"), "open Chrome")
        XCTAssertEqual(wake.command(in: "background conversation. Hey computer, open Slack"), "open Slack")
        XCTAssertEqual(wake.command(in: "Jev open Chrome Jev search Google for coffee"), "open Chrome Jev search Google for coffee")
        XCTAssertEqual(wake.command(in: "Jev"), "")
    }

    func testCustomWakePhraseAndAliases() {
        let wake = WakePhrase(aliases: ["", "!!!", "Jeev", "Hey Mac"])
        XCTAssertEqual(wake.command(in: "Jeev open Slack"), "open Slack")
        XCTAssertEqual(wake.command(in: "hey mac: search google for cafés"), "search google for cafés")
        XCTAssertNil(wake.command(in: "Hey machine open Slack"))
    }

    func testWakeAliasesInsideSearchTermsArePreserved() {
        let wake = WakePhrase(aliases: ["Jev", "Jeff", "hey Jev"])
        XCTAssertEqual(wake.command(in: "Jev search Google for Jeff Bezos"), "search Google for Jeff Bezos")
        XCTAssertEqual(wake.command(in: "Hey Jev, open Chrome"), "open Chrome")
    }

    func testRepeatedWakePrefixesAreNotCommands() {
        let wake = WakePhrase(aliases: ["Jev", "Jeff", "Jeev"])
        XCTAssertEqual(wake.command(in: "hey Jev, Jev"), "")
        XCTAssertEqual(wake.command(in: "Jev hey Jev, open Chrome"), "open Chrome")
        XCTAssertEqual(wake.command(in: "Hey Jev Jev search Google for Jeff Bezos"), "search Google for Jeff Bezos")
        XCTAssertEqual(wake.command(in: "Jev open Chrome Jev open Slack"), "open Chrome Jev open Slack")
    }

    func testOnlyCatalogAppsAreApproved() throws {
        let valid = ModelDecision(action: .openApp, appID: chrome.id, query: "", confidencePercent: 95)
        XCTAssertEqual(try CommandPolicy.approve(valid, command: "open Chrome", apps: [chrome]), .openApp(chrome))
        let unknown = ModelDecision(action: .openApp, appID: "/bin/sh", query: "", confidencePercent: 100)
        XCTAssertThrowsError(try CommandPolicy.approve(unknown, command: "open Chrome", apps: [chrome]))
        let mixed = ModelDecision(action: .openApp, appID: chrome.id, query: "extra", confidencePercent: 100)
        XCTAssertThrowsError(try CommandPolicy.approve(mixed, command: "open Chrome", apps: [chrome]))
    }

    func testUncertainAndInvalidDecisionsNeverExecute() {
        for confidence in [0, 84, -1, 101, Int.max] {
            let decision = ModelDecision(action: .openApp, appID: chrome.id, query: "", confidencePercent: confidence)
            XCTAssertThrowsError(try CommandPolicy.approve(decision, command: "open Chrome", apps: [chrome]))
        }
        let none = ModelDecision(action: .none, appID: "", query: "", confidencePercent: 100)
        XCTAssertThrowsError(try CommandPolicy.approve(none, command: "quit Chrome", apps: [chrome]))
    }

    func testSearchQueryMustComeFromSpeech() throws {
        let decision = ModelDecision(action: .searchGoogle, appID: "", query: "coffee & cafés", confidencePercent: 99)
        XCTAssertEqual(
            try CommandPolicy.approve(decision, command: "search Google for coffee & cafés", apps: []),
            .searchGoogle("coffee & cafés")
        )
        for query in ["", "!!!", "invented content", "coffee & cafés plus invented words"] {
            let invalid = ModelDecision(action: .searchGoogle, appID: "", query: query, confidencePercent: 100)
            XCTAssertThrowsError(try CommandPolicy.approve(invalid, command: "search Google for coffee & cafés", apps: []))
        }
        let substring = ModelDecision(action: .searchGoogle, appID: "", query: "cat", confidencePercent: 100)
        XCTAssertThrowsError(try CommandPolicy.approve(substring, command: "search for education", apps: []))
    }

    func testHallucinatedAppAndUnsupportedRequestsCannotLaunchApps() {
        let choice = ModelDecision(action: .openApp, appID: chrome.id, query: "", confidencePercent: 100)
        for command in [
            "open ImaginaryBananaApp", "quit Chrome", "do not open Chrome",
            "open Slack", "open Chrome and Slack", "if I say open Chrome", "search Google for Chrome"
        ] {
            XCTAssertThrowsError(try CommandPolicy.approve(choice, command: command, apps: [chrome]), command)
        }
    }

    func testAppCandidatesUseWholeNamesNotSubstrings() {
        XCTAssertEqual(CommandPolicy.mentionedApps(command: "open Chrome", apps: [chrome]), [chrome])
        XCTAssertEqual(CommandPolicy.mentionedApps(command: "search Google for coffee", apps: [chrome]), [])
        XCTAssertEqual(CommandPolicy.mentionedApps(command: "open Chromedriver", apps: [chrome]), [])
    }

    func testExplicitAppAliasesAndPoliteness() throws {
        let choice = ModelDecision(action: .openApp, appID: chrome.id, query: "", confidencePercent: 85)
        for command in ["open Google Chrome", "could you open Chrome please", "please launch Chrome", "switch to Chrome"] {
            XCTAssertEqual(try CommandPolicy.approve(choice, command: command, apps: [chrome]), .openApp(chrome))
        }
        let duplicate = InstalledApp(id: "other.chrome", name: "Chrome", path: "/Applications/Other Chrome.app")
        XCTAssertThrowsError(try CommandPolicy.approve(choice, command: "open Chrome", apps: [chrome, duplicate]))
    }

    func testNegatedOrTruncatedSearchNeverRuns() {
        let choice = ModelDecision(action: .searchGoogle, appID: "", query: "coffee", confidencePercent: 99)
        for command in ["do not search Google for coffee", "search Google for coffee shops", "open coffee", "quit Chrome then search Google for coffee"] {
            XCTAssertThrowsError(try CommandPolicy.approve(choice, command: command, apps: []), command)
        }
    }

    func testSearchExtractionPreservesFullTranscriptQueryAndPunctuation() throws {
        for (command, query) in [
            ("search Google for coffee & cafés", "coffee & cafés"),
            ("could you please search Google for \"Jeff Bezos\" and café prices?", "\"Jeff Bezos\" and café prices?"),
            ("Google: C++ & C# tutorials", "C++ & C# tutorials"),
            ("search the web for HTTPS://example.com/?x=1", "HTTPS://example.com/?x=1")
        ] {
            XCTAssertEqual(CommandPolicy.searchQuery(in: command), query)
            let decision = ModelDecision(action: .searchGoogle, appID: "", query: query, confidencePercent: 99)
            XCTAssertEqual(try CommandPolicy.approve(decision, command: command, apps: []), .searchGoogle(query))
        }
        for command in ["do not search Google for coffee", "what is Google", "search Google for", ""] {
            XCTAssertNil(CommandPolicy.searchQuery(in: command), command)
        }
    }

    func testSearchURLCannotChangeHostOrInjectParameters() {
        let query = "café &q=other #fragment https://evil.example/?x=1"
        let url = CommandPolicy.googleURL(query: query)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(components.host, "www.google.com")
        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.path, "/search")
        XCTAssertNil(components.fragment)
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "q", value: query)])
    }
}
