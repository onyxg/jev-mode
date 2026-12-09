import Foundation

public enum SkillStepKind: String, Codable, CaseIterable, Sendable {
    case openApp
    case openWebsite
    case runShortcut
    case searchWebsite
    case claudeDraft

    public var title: String {
        switch self {
        case .openApp: return "Open an app"
        case .openWebsite: return "Open a website"
        case .runShortcut: return "Run a macOS Shortcut"
        case .searchWebsite: return "Search a website with spoken text"
        case .claudeDraft: return "New Claude draft"
        }
    }
}

public struct SkillStep: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: SkillStepKind
    public var target: String
    public var queryParameter: String?

    public init(id: UUID = UUID(), kind: SkillStepKind, target: String = "", queryParameter: String? = nil) {
        self.id = id
        self.kind = kind
        self.target = target
        self.queryParameter = queryParameter
    }
}

public struct SavedSkill: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var phrases: [String]
    public var steps: [SkillStep]
    public var enabled: Bool
    public var textInput: SkillTextInput?
    public var minimumConfidencePercent: Int?
    public var requiredConfidencePercent: Int { minimumConfidencePercent ?? CommandPolicy.minimumConfidencePercent }

    public init(
        id: UUID = UUID(), name: String = "", phrases: [String] = [],
        steps: [SkillStep] = [], enabled: Bool = true, textInput: SkillTextInput? = nil,
        minimumConfidencePercent: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.phrases = phrases
        self.steps = steps
        self.enabled = enabled
        self.textInput = textInput
        self.minimumConfidencePercent = minimumConfidencePercent
    }
}

public enum SkillRules {
    public static func validate(_ skills: [SavedSkill]) throws {
        guard skills.count <= 256, Set(skills.map(\.id)).count == skills.count else {
            throw JevError.invalidDecision("Keep at most 256 skills, each with a unique ID.")
        }

        var names = Set<String>()
        var phrases = Set<String>()
        for skill in skills {
            guard (1...100).contains(skill.requiredConfidencePercent) else {
                throw JevError.invalidDecision("Each skill's minimum confidence must be between 1% and 100%.")
            }
            let name = normalized(skill.name)
            guard !name.isEmpty, skill.name.count <= 80, names.insert(name).inserted else {
                throw JevError.invalidDecision("Each skill needs a unique name of 1–80 characters.")
            }
            guard (1...12).contains(skill.phrases.count) else {
                throw JevError.invalidDecision("Add 1–12 example phrases to each skill, one per line.")
            }
            for phrase in skill.phrases {
                let key = normalized(phrase)
                guard !key.isEmpty, phrase.count <= 200, phrases.insert(key).inserted else {
                    throw JevError.invalidDecision("Example phrases must be nonempty and unique across all skills, including disabled ones.")
                }
                guard !CommandPolicy.isReservedPhrase(phrase, apps: []) || isSearchSkill(skill) else {
                    throw JevError.invalidDecision("Search phrases are reserved. Give the skill a distinct phrase, such as “start work”.")
                }
            }
            guard (1...20).contains(skill.steps.count),
                  Set(skill.steps.map(\.id)).count == skill.steps.count else {
                throw JevError.invalidDecision("Each skill needs 1–20 steps with unique IDs.")
            }
            for step in skill.steps { try validate(step) }
            let consumesText = skill.steps.contains { [.searchWebsite, .claudeDraft].contains($0.kind) }
            guard consumesText == (skill.textInput != nil) else {
                throw JevError.invalidDecision("Spoken text input is required for website searches and Claude drafts, and only for those steps.")
            }
            if skill.steps.contains(where: { $0.kind == .claudeDraft }) {
                guard skill.textInput == .prompt, skill.steps.count == 1 else {
                    throw JevError.invalidDecision("A Claude draft skill needs prompt input and exactly one draft step.")
                }
            }
            if skill.steps.contains(where: { $0.kind == .searchWebsite }), skill.textInput != .query {
                throw JevError.invalidDecision("A website-search step requires search query input.")
            }
        }
    }

    public static func validateTargets(_ skill: SavedSkill, apps: [InstalledApp]) throws {
        try validate([skill])
        for phrase in skill.phrases where CommandPolicy.isReservedPhrase(phrase, apps: apps)
            && !(isSearchSkill(skill) && CommandPolicy.isReservedPhrase(phrase, apps: [])) {
            throw JevError.invalidDecision("“\(phrase)” is a built-in app or search command. Use a different skill phrase.")
        }
        for step in skill.steps where step.kind == .openApp {
            guard apps.contains(where: { $0.id == step.target }) else {
                throw JevError.invalidDecision("A skill step references an app that is no longer installed. Edit the step or refresh apps.")
            }
        }
    }

    private static func isSearchSkill(_ skill: SavedSkill) -> Bool {
        skill.textInput == .query && !skill.steps.isEmpty && skill.steps.allSatisfy { $0.kind == .searchWebsite }
    }

    public static func websiteURL(_ target: String) throws -> URL {
        guard target.count <= 2048, let components = URLComponents(string: target),
              target.rangeOfCharacter(from: .controlCharacters) == nil,
              ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              components.user == nil, components.password == nil,
              let url = components.url else {
            throw JevError.invalidDecision("Website steps need a complete http:// or https:// URL without embedded credentials.")
        }
        return url
    }

    private static func validate(_ step: SkillStep) throws {
        guard !step.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              step.target.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw JevError.invalidDecision("Choose a target for every step. Control characters are not allowed.")
        }
        switch step.kind {
        case .openApp:
            guard step.target.count <= 512 else {
                throw JevError.invalidDecision("The app identifier is too long.")
            }
        case .openWebsite:
            _ = try websiteURL(step.target)
        case .runShortcut:
            guard step.target.count <= 200, !step.target.hasPrefix("-") else {
                throw JevError.invalidDecision("Choose a Shortcut name of 1–200 characters that does not start with a dash.")
            }
        case .searchWebsite:
            _ = try websiteURL(step.target)
            let parameter = step.queryParameter ?? ""
            guard (1...40).contains(parameter.count),
                  parameter.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-")).contains($0) }) else {
                throw JevError.invalidDecision("Choose a URL query parameter of 1–40 letters, numbers, underscores, or hyphens, such as q.")
            }
        case .claudeDraft:
            guard ClaudeTarget(rawValue: step.target) != nil else {
                throw JevError.invalidDecision("Choose website, desktop, or code for a Claude draft.")
            }
        }
    }

    private static func normalized(_ text: String) -> String {
        WakePhrase.words(text).joined(separator: " ")
    }
}

public enum SkillStorage {
    private struct Document: Codable {
        let version: Int
        let skills: [SavedSkill]
    }

    public static func defaultURL() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("Jev", isDirectory: true).appendingPathComponent("skills.json")
    }

    public static func load(from url: URL) throws -> [SavedSkill] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber, size.intValue <= 1_048_576 else {
            throw JevError.runtime("The skills file is too large to load (limit: 1 MiB). It has not been changed.")
        }
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
        guard [1, 2].contains(document.version) else {
            throw JevError.runtime("Unsupported skills file version. The original file has not been changed.")
        }
        try SkillRules.validate(document.skills)
        return document.skills
    }

    public static func save(_ skills: [SavedSkill], to url: URL) throws {
        try SkillRules.validate(skills)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Document(version: 2, skills: skills))
        guard data.count <= 1_048_576 else {
            throw JevError.runtime("The skills file would exceed 1 MiB. Remove some steps or skills.")
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = try Data(contentsOf: url)
            let original = try JSONDecoder().decode(Document.self, from: existing)
            guard [1, 2].contains(original.version) else {
                throw JevError.runtime("Unsupported skills file version. The original file has not been changed.")
            }
            let backup = url.deletingLastPathComponent().appendingPathComponent("skills-v1-before-text-input.json")
            if original.version == 1, !FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.copyItem(at: url, to: backup)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            }
        }
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
