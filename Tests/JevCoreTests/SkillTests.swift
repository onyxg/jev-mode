import XCTest
@testable import JevCore

final class SkillTests: XCTestCase {
    let app = InstalledApp(id: "com.example.remote", name: "Windows App", path: "/Applications/Windows App.app")

    func skill(name: String = "Workspace", phrase: String = "start workspace") -> SavedSkill {
        SavedSkill(name: name, phrases: [phrase], steps: [
            SkillStep(kind: .openApp, target: app.id),
            SkillStep(kind: .openWebsite, target: "https://example.com/work"),
            SkillStep(kind: .runShortcut, target: "Connect to work")
        ])
    }

    func testDecisionOnlyApprovesEnabledKnownSkillsAtSufficientConfidence() throws {
        let saved = skill()
        let decision = SkillDecision(skillID: saved.id.uuidString, confidencePercent: 95)
        XCTAssertEqual(try decision.approvedSkill(in: [saved]), saved)
        XCTAssertNil(try SkillDecision(skillID: "", confidencePercent: 99).approvedSkill(in: [saved]))
        XCTAssertThrowsError(try decision.approvedSkill(in: []))
        XCTAssertThrowsError(try SkillDecision(skillID: saved.id.uuidString, confidencePercent: 84).approvedSkill(in: [saved]))
        XCTAssertThrowsError(try SkillDecision(skillID: saved.id.uuidString, confidencePercent: 101).approvedSkill(in: [saved]))
        var disabled = saved
        disabled.enabled = false
        XCTAssertThrowsError(try decision.approvedSkill(in: [disabled]))
    }

    func testConflictingPhrasesAndInvalidDefinitionsAreRejected() {
        let first = skill()
        let duplicate = skill(name: "Other", phrase: "Start, workspace!")
        XCTAssertThrowsError(try SkillRules.validate([first, duplicate]))
        var invalid = first
        invalid.steps = []
        XCTAssertThrowsError(try SkillRules.validate([invalid]))
        invalid = first
        invalid.phrases = ["!!!"]
        XCTAssertThrowsError(try SkillRules.validate([invalid]))
        invalid = first
        invalid.steps = Array(repeating: first.steps[0], count: 2)
        XCTAssertThrowsError(try SkillRules.validate([invalid]))
    }

    func testPerSkillThresholdChangesOnlyTheSelectedSkillAndPreservesDefault() throws {
        var saved = skill()
        let decision = SkillDecision(skillID: saved.id.uuidString, confidencePercent: 80)
        XCTAssertEqual(saved.requiredConfidencePercent, 85)
        XCTAssertThrowsError(try decision.approvedSkill(in: [saved]))
        saved.minimumConfidencePercent = 80
        XCTAssertEqual(try decision.approvedSkill(in: [saved]), saved)
        saved.minimumConfidencePercent = 81
        XCTAssertThrowsError(try decision.approvedSkill(in: [saved]))
        saved.minimumConfidencePercent = 1
        var other = skill(name: "Other", phrase: "begin another routine")
        other.minimumConfidencePercent = 90
        XCTAssertEqual(try decision.approvedSkill(in: [saved, other])?.id, saved.id)
        XCTAssertThrowsError(try SkillDecision(skillID: other.id.uuidString, confidencePercent: 89).approvedSkill(in: [saved, other]))
        saved.minimumConfidencePercent = nil
        XCTAssertThrowsError(try decision.approvedSkill(in: [saved]))
        for invalid in [0, -1, 101] {
            saved.minimumConfidencePercent = invalid
            XCTAssertThrowsError(try SkillRules.validate([saved]))
            XCTAssertThrowsError(try decision.approvedSkill(in: [saved]))
        }
        saved.minimumConfidencePercent = 1
        saved.enabled = false
        XCTAssertThrowsError(try decision.approvedSkill(in: [saved]))
        XCTAssertThrowsError(try SkillDecision(skillID: UUID().uuidString, confidencePercent: 100).approvedSkill(in: [saved]))
    }

    func testCustomThresholdRoundTripsAndOldDefinitionsDefaultTo85() throws {
        let oldData = try JSONEncoder().encode(skill())
        var custom = try JSONDecoder().decode(SavedSkill.self, from: oldData)
        XCTAssertNil(custom.minimumConfidencePercent)
        XCTAssertEqual(custom.requiredConfidencePercent, 85)
        custom.minimumConfidencePercent = 72
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("skills.json")
        try SkillStorage.save([custom], to: file)
        XCTAssertEqual(try SkillStorage.load(from: file).first?.requiredConfidencePercent, 72)
        let original = try Data(contentsOf: file)
        custom.minimumConfidencePercent = 0
        XCTAssertThrowsError(try SkillStorage.save([custom], to: file))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testBuiltInCommandsCannotBeOverridden() throws {
        var saved = skill()
        saved.phrases = ["open Windows"]
        XCTAssertThrowsError(try SkillRules.validateTargets(saved, apps: [app]))
        saved.phrases = ["search Google for weather"]
        XCTAssertThrowsError(try SkillRules.validate([saved]))
        saved.phrases = ["start workspace"]
        XCTAssertNoThrow(try SkillRules.validateTargets(saved, apps: [app]))
        XCTAssertThrowsError(try SkillRules.validateTargets(saved, apps: []))
    }

    func testWebsiteAndShortcutTargetsCannotBecomeArbitraryExecution() {
        for target in [
            "javascript:alert(1)", "file:///etc/passwd", "shortcuts://run-shortcut",
            "https://user:password@example.com", "https://", "https://exa mple.com",
            "https://example.com/\nsecret"
        ] {
            XCTAssertThrowsError(try SkillRules.websiteURL(target), target)
        }
        XCTAssertEqual(try SkillRules.websiteURL("https://example.com/?x=1").host, "example.com")
        for target in ["--help", "name\nother", ""] {
            let saved = SavedSkill(name: "Test", phrases: ["do my routine"], steps: [
                SkillStep(kind: .runShortcut, target: target)
            ])
            XCTAssertThrowsError(try SkillRules.validate([saved]))
        }
    }

    func testAtomicRoundTripAndInvalidSavePreservesFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("skills.json")
        XCTAssertEqual(try SkillStorage.load(from: file), [])
        let saved = skill()
        try SkillStorage.save([saved], to: file)
        XCTAssertEqual(try SkillStorage.load(from: file), [saved])
        let original = try Data(contentsOf: file)
        var invalid = saved
        invalid.steps = []
        XCTAssertThrowsError(try SkillStorage.save([invalid], to: file))
        XCTAssertEqual(try Data(contentsOf: file), original)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testCorruptOrFutureFileIsNotSilentlyReset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("skills.json")
        for contents in ["not JSON", #"{"version":99,"skills":[]}"#] {
            try Data(contents.utf8).write(to: file)
            XCTAssertThrowsError(try SkillStorage.load(from: file))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), contents)
        }
    }
}
