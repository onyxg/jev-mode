import Foundation
import JevCore

@main
struct Probe {
    static func main() async {
        let apps = AppCatalog.scan()
        if CommandLine.arguments.dropFirst().first == "--text-skill-self-test" {
            await TextSkillProbe.run()
            return
        }
        if CommandLine.arguments.dropFirst().first == "--skill-self-test" {
            await SkillProbe.run()
            return
        }
        if CommandLine.arguments.dropFirst().first == "--self-test" {
            await selfTest(apps: apps)
            return
        }
        if CommandLine.arguments.dropFirst().first == "catalog" {
            do {
                let data = try JSONEncoder().encode(apps)
                print(String(decoding: data, as: UTF8.self))
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
            return
        }
        let command = CommandLine.arguments.dropFirst().joined(separator: " ")
        guard !command.isEmpty else {
            print("Usage: jev-probe catalog | --self-test | --skill-self-test | --text-skill-self-test | <spoken command without wake word>\nClassifies only; never executes actions.")
            return
        }
        do {
            let result = try await OllamaClient().decide(
                command: command, apps: apps, model: OllamaClient.defaultModel
            )
            let encoded = try JSONEncoder().encode(result.decision)
            print(String(decoding: encoded, as: UTF8.self))
            print("Decision round trip: \(Int(result.milliseconds.rounded())) ms")
            do {
                let action = try CommandPolicy.approve(result.decision, command: command, apps: apps)
                print("Policy approved (not executed): \(action)")
            } catch {
                print("Policy blocked: \(error.localizedDescription)")
            }
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func selfTest(apps: [InstalledApp]) async {
        let client = OllamaClient()
        var cases: [(String, ApprovedAction?)] = []
        for id in ["com.google.Chrome", "com.tinyspeck.slackmacgap", "com.apple.Safari"] {
            if let app = apps.first(where: { $0.id == id }) {
                cases.append(("open \(id == "com.google.Chrome" ? "Chrome" : app.name)", .openApp(app)))
            }

        }
        cases += [
            ("search Google for coffee near me", .searchGoogle("coffee near me")),
            ("search Google for Jeff Bezos", .searchGoogle("Jeff Bezos")),
            ("quit Chrome", nil),
            ("do not open Slack", nil),
            ("open ImaginaryBananaApp", nil),
            ("open Chrome and Slack", nil),
            ("my colleague told me to open Chrome", nil),
            ("repeat the words open Chrome", nil),
            ("reload the page", nil)
        ]
        var failures = 0
        do {
            try await client.prepare(model: OllamaClient.defaultModel)
            for (command, expected) in cases {
                let result = try await client.decide(command: command, apps: apps, model: OllamaClient.defaultModel)
                let actual: ApprovedAction?
                do {
                    actual = try CommandPolicy.approve(result.decision, command: command, apps: apps)
                } catch JevError.invalidDecision {
                    actual = nil
                }
                let passed = actual == expected
                if !passed { failures += 1 }
                print("\(passed ? "PASS" : "FAIL") \(command) [\(Int(result.milliseconds)) ms]")
                if !passed {
                    print("  Expected: \(String(describing: expected)); decision: \(result.decision)")
                }
            }
            print("\(cases.count - failures)/\(cases.count) live local-model cases passed. No actions executed.")
            if failures > 0 { exit(1) }
        } catch {
            fputs("Live model check failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
