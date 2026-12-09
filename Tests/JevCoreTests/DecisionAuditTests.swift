import XCTest
@testable import JevCore

final class DecisionAuditTests: XCTestCase {
    private func skill() -> SavedSkill { StarterSkills.definitions[1] }

    func testRejectedSelectionShowsToolBothScoresThresholdAndNoFallbackReason() {
        var saved = skill()
        saved.minimumConfidencePercent = 90
        let result = TimedSkillDecision(
            decision: SkillDecision(skillID: saved.id.uuidString, confidencePercent: 83), milliseconds: 234,
            evidence: DecisionEvidence(
                selectedOption: saved.id.uuidString,
                probabilities: [saved.id.uuidString: 0.96, "none": 0.04], verificationProbability: 0.839
            )
        )
        let audit = DecisionAudit.skill(result, skills: [saved])
        XCTAssertEqual(audit.selectedTool, saved.name)
        XCTAssertEqual(audit.choiceProbability, 0.96)
        XCTAssertEqual(audit.verificationProbability, 0.839)
        XCTAssertEqual(audit.confidencePercent, 83)
        XCTAssertEqual(audit.requiredConfidencePercent, 90)
        XCTAssertEqual(audit.passedConfidenceGate, false)
        XCTAssertTrue(audit.reason.contains("83% < 90%"))
        XCTAssertTrue(audit.reason.contains("no fallback"))
        XCTAssertTrue(audit.scoreSummary.contains("Verify 83.90%"))
    }

    func testNoMatchShowsRankedAlternativesWithoutInventingAReasonOrVerification() {
        let saved = skill()
        let result = TimedSkillDecision(
            decision: SkillDecision(skillID: "", confidencePercent: 70), milliseconds: 20,
            evidence: DecisionEvidence(
                selectedOption: "none", probabilities: ["none": 0.7, saved.id.uuidString: 0.3],
                verificationProbability: nil
            )
        )
        let audit = DecisionAudit.skill(result, skills: [saved])
        XCTAssertNil(audit.selectedID)
        XCTAssertNil(audit.requiredConfidencePercent)
        XCTAssertNil(audit.verificationProbability)
        XCTAssertNil(audit.passedConfidenceGate)
        XCTAssertEqual(audit.choiceProbability, 0.7)
        XCTAssertEqual(audit.alternatives.first?.tool, saved.name)
        XCTAssertEqual(audit.alternatives.first?.probability, 0.3)
        XCTAssertTrue(audit.reason.contains("not a specific explanation"))
        XCTAssertTrue(audit.reason.contains("built-in"))
    }

    func testEmptyCatalogAndManualSelectionDoNotInventModelScores() {
        let empty = DecisionAudit.skill(
            TimedSkillDecision(decision: SkillDecision(skillID: "", confidencePercent: 100), milliseconds: 0),
            skills: []
        )
        XCTAssertNil(empty.confidencePercent)
        XCTAssertTrue(empty.reason.contains("No skill-model call"))
        let manual = DecisionAudit.manual(skill())
        XCTAssertNil(manual.confidencePercent)
        XCTAssertNil(manual.requiredConfidencePercent)
        XCTAssertNil(manual.passedConfidenceGate)
        XCTAssertTrue(manual.reason.contains("bypassed"))
    }

    func testBuiltInAuditDoesNotIncludeQueryOrCommandAndKeeps85Percent() throws {
        let result = TimedDecision(
            decision: ModelDecision(action: .searchGoogle, appID: "", query: "private-payload", confidencePercent: 88),
            milliseconds: 123,
            evidence: DecisionEvidence(
                selectedOption: "search_google", probabilities: ["search_google": 0.92, "none": 0.08],
                verificationProbability: 0.88
            )
        )
        let audit = DecisionAudit.builtIn(result, apps: [])
        XCTAssertEqual(audit.selectedTool, "Search Google")
        XCTAssertEqual(audit.requiredConfidencePercent, 85)
        XCTAssertEqual(audit.passedConfidenceGate, true)
        let event = ActivityEvent(stage: "Decision", message: "Selected action: Search Google", decision: audit)
        var buffer = ActivityBuffer()
        buffer.append(event)
        buffer.removeDetails()
        XCTAssertEqual(buffer.events.first?.decision, audit)
        let json = try JSONEncoder().encode(buffer.events)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("private-payload"))
        XCTAssertEqual(try JSONDecoder().decode([ActivityEvent].self, from: json).first?.decision, audit)
    }
}
