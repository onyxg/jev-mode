import Foundation
import JevCore

enum SkillProbe {
    static func run() async {
        let workspace = SavedSkill(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            name: "Start workspace", phrases: ["start workspace", "connect to my remote desktop"],
            steps: [SkillStep(kind: .openWebsite, target: "https://example.com/work")]
        )
        let focus = SavedSkill(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            name: "Focus time", phrases: ["start focus mode", "help me concentrate"],
            steps: [SkillStep(kind: .runShortcut, target: "Focus")]
        )
        let disabled = SavedSkill(
            name: "End work", phrases: ["finish work"], steps: focus.steps, enabled: false
        )
        let skills = [workspace, focus, disabled]
        let cases: [(String, UUID?)] = [
            ("start workspace", workspace.id),
            ("could you please start my workspace for me", workspace.id),
            ("um can you get my remote desktop ready please", workspace.id),
            ("please help me focus for a bit", focus.id),
            ("do not start my workspace", nil),
            ("start workspace and focus mode", nil),
            ("finish work", nil),
            ("search Google for workspace furniture", nil),
            ("open Chrome", nil),
            ("what is the weather tomorrow", nil),
            ("my colleague told me to start workspace", nil),
            ("repeat the words start workspace", nil)
        ]
        let client = OllamaClient()
        var failures = 0
        do {
            for (command, expected) in cases {
                let result = try await client.decideSkill(
                    command: command, skills: skills, model: OllamaClient.defaultModel
                )
                let actual: UUID?
                do {
                    actual = try result.decision.approvedSkill(in: skills)?.id
                } catch JevError.invalidDecision {
                    actual = nil
                }
                let passed = actual == expected
                if !passed { failures += 1 }
                print("\(passed ? "PASS" : "FAIL") \(command) [\(Int(result.milliseconds)) ms; \(result.decision.confidencePercent)%]")
                if !passed { print("  Decision: \(result.decision)") }
            }
            print("\(cases.count - failures)/\(cases.count) skill decision cases passed. Synthetic definitions only; no actions executed or skills saved.")
            if failures > 0 { exit(1) }
        } catch {
            fputs("Skill model check failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
