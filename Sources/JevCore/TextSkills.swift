import Foundation

public enum SkillTextInput: String, Codable, CaseIterable, Sendable {
    case query, prompt

    public var title: String { self == .query ? "Search query" : "Prompt draft" }
}

public enum ClaudeTarget: String, Codable, CaseIterable, Sendable {
    case website, desktop, code

    public var title: String {
        switch self {
        case .website: return "Claude website (prefilled draft)"
        case .desktop: return "Claude Desktop chat"
        case .code: return "Claude Desktop Code section"
        }
    }

    public static func resolve(command: String, defaultTarget: ClaudeTarget = .website) -> (target: ClaudeTarget, command: String) {
        let tokens = WakePhrase.rangedWords(command)
        var index = 0
        for prefix in [["could", "you"], ["can", "you"], ["would", "you"]] {
            if tokens.map(\.word).starts(with: prefix) { index += prefix.count; break }
        }
        if index < tokens.count, tokens[index].word == "please" { index += 1 }
        while index < tokens.count, ["start", "open", "new", "a", "chat", "session", "with", "in"].contains(tokens[index].word) {
            index += 1
        }
        let marker: Int?
        if index + 1 < tokens.count, ["desktop", "code"].contains(tokens[index].word),
           tokens[index + 1].word == "claude" {
            marker = index
        } else {
            marker = nil
        }
        guard let marker, let target = ClaudeTarget(rawValue: tokens[marker].word) else {
            return (defaultTarget, command)
        }
        var stripped = command
        stripped.removeSubrange(tokens[marker].range)
        return (target, stripped.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func draftURL(text: String) throws -> URL {
        guard text.count <= 1500, text.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw JevError.invalidDecision("Use a single-line prompt of at most 1500 characters.")
        }
        var components = URLComponents()
        components.scheme = self == .website ? "https" : "claude"
        components.host = self == .code ? "code" : "claude.ai"
        components.path = "/new"
        if !text.isEmpty {
            components.queryItems = [URLQueryItem(name: "q", value: text)]
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw JevError.runtime("Could not build the approved Claude draft link.") }
        return url
    }
}

public enum TextInputPolicy {
    public static func cleanupCandidates(command: String, skillName: String, kind: SkillTextInput) -> [String] {
        let framing = framingWords(skillName: skillName, kind: kind)
        var boundaries = [command.startIndex]
        for token in WakePhrase.rangedWords(command).prefix(32) {
            guard framing.contains(token.word) else { break }
            boundaries.append(token.range.upperBound)
        }
        var candidates = Set<String>()
        for boundary in boundaries {
            let remainder = String(command[boundary...])
            for trim in [CharacterSet.whitespacesAndNewlines, .whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,"))] {
                let text = remainder.trimmingCharacters(in: trim)
                if (try? validate(text, command: command, skillName: skillName, kind: kind)) != nil {
                    candidates.insert(text)
                }
                if kind == .query, text.lowercased().hasSuffix(" on google") {
                    let withoutDestination = String(text.dropLast(" on google".count))
                    if (try? validate(withoutDestination, command: command, skillName: skillName, kind: kind)) != nil {
                        candidates.insert(withoutDestination)
                    }
                }
            }
        }
        return [""] + candidates.sorted()
    }

    /// True when the leading words address a text skill, so a query or prompt is being dictated.
    public static func isDictatingText(_ command: String) -> Bool {
        WakePhrase.rangedWords(command).prefix(5).contains { ["claude", "google"].contains($0.word) }
    }

    public static func routingEnvelope(command: String, skills: [SavedSkill]) -> (command: String, service: String)? {
        let tokens = WakePhrase.rangedWords(command)
        for (index, token) in tokens.enumerated() {
            let kind: SkillTextInput
            let service: String
            if token.word == "claude", skills.contains(where: { $0.enabled && $0.textInput == .prompt }) {
                kind = .prompt
                service = "Claude"
            } else if token.word == "google", skills.contains(where: {
                $0.enabled && $0.textInput == .query
                    && WakePhrase.words(([$0.name] + $0.phrases).joined(separator: " ")).contains("google")
            }) {
                kind = .query
                service = "Google"
            } else { continue }
            guard index + 1 < tokens.count else { return nil }
            var framing = framingWords(skillName: service, kind: kind)
            if kind == .prompt { framing.formUnion(["desktop", "code"]) }
            let head = String(command[..<token.range.upperBound])
            guard tokens[..<index].allSatisfy({ framing.contains($0.word) }),
                  head.unicodeScalars.allSatisfy({
                      CharacterSet.alphanumerics.union(.whitespacesAndNewlines).union(CharacterSet(charactersIn: ",:")).contains($0)
                  }) else { return nil }
            // Routing sees the addressed service, never instructions inside its text payload.
            return (head + " [spoken text input]", service)
        }
        return nil
    }

    public static func validate(_ text: String, command: String, skillName: String, kind: SkillTextInput) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= (kind == .query ? 1000 : 1500),
              text.rangeOfCharacter(from: .controlCharacters) == nil,
              let range = command.range(of: text) else {
            throw JevError.invalidDecision("Cleanup changed or omitted the spoken text. Please repeat the full query or prompt. Nothing ran.")
        }
        let prefix = String(command[..<range.lowerBound])
        let suffix = String(command[range.upperBound...])
        let framing = framingWords(skillName: skillName, kind: kind)
        if kind == .prompt {
            let tokens = WakePhrase.rangedWords(command)
            if let address = tokens.firstIndex(where: { $0.word == "claude" }),
               tokens[..<address].allSatisfy({ framing.contains($0.word) }) {
                var end = address
                let sessionRequest = tokens[..<address].contains { ["start", "open", "new", "chat", "session"].contains($0.word) }
                if sessionRequest, end + 1 < tokens.count, ["chat", "session"].contains(tokens[end + 1].word) {
                    end += 1
                }
                let remaining = Array(tokens.dropFirst(end + 1).map(\.word))
                for phrase in [["with", "the", "prompt"], ["with", "prompt"], ["with"], ["saying"]] {
                    if sessionRequest, remaining.starts(with: phrase) { end += phrase.count; break }
                }
                guard range.lowerBound >= tokens[end].range.upperBound else {
                    throw JevError.invalidDecision("Cleanup left command framing in the prompt. Nothing ran.")
                }
            }
        }
        guard !WakePhrase.words(text).allSatisfy({ framing.contains($0) }) else {
            throw JevError.invalidDecision("No clear query or prompt was supplied. Nothing ran.")
        }
        let punctuation = CharacterSet.alphanumerics.union(.whitespacesAndNewlines).union(CharacterSet(charactersIn: ",:"))
        let destinationSuffix = kind == .query && suffix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "on google"
        if kind == .query, let fullQuery = CommandPolicy.searchQuery(in: command) {
            let expected = destinationSuffix
                ? String(fullQuery.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                : fullQuery
            guard text == expected else {
                throw JevError.invalidDecision("Cleanup changed the query boundary. Please repeat the full query. Nothing ran.")
            }
        }
        guard WakePhrase.words(prefix).allSatisfy({ framing.contains($0) }),
              prefix.unicodeScalars.allSatisfy({ punctuation.contains($0) }),
              suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || destinationSuffix else {
            throw JevError.invalidDecision("Cleanup removed meaningful words or punctuation. Say the query or prompt again. Nothing ran.")
        }
        return text
    }

    private static func framingWords(skillName: String, kind: SkillTextInput) -> Set<String> {
        var words = Set(WakePhrase.words(skillName))
        words.formUnion(["please", "can", "could", "would", "you", "um", "uh", "hey"])
        words.formUnion(kind == .query
            ? ["search", "google", "for", "find", "look", "up", "on", "the", "web", "me"]
            : ["claude", "start", "open", "new", "a", "the", "chat", "session", "with", "prompt", "ask", "saying", "to"])
        return words
    }

    public static func searchURL(step: SkillStep, text: String) throws -> URL {
        guard step.kind == .searchWebsite, let name = step.queryParameter, !name.isEmpty,
              !text.isEmpty, text.count <= 1500,
              text.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw JevError.invalidDecision("A website search needs spoken text and a saved query parameter.")
        }
        let base = try SkillRules.websiteURL(step.target)
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw JevError.invalidDecision("The saved search URL is invalid.")
        }
        var items = (components.queryItems ?? []).filter { $0.name != name }
        items.append(URLQueryItem(name: name, value: text))
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw JevError.invalidDecision("Could not encode the search text.") }
        return url
    }
}

public enum StarterSkills {
    public static let googleID = UUID(uuidString: "7B5D9494-2486-4D47-B273-FD2E5E49B001")!
    public static let claudeID = UUID(uuidString: "7B5D9494-2486-4D47-B273-FD2E5E49B002")!

    public static var definitions: [SavedSkill] {
        [
            SavedSkill(id: googleID, name: "Google Search",
                       phrases: ["Google coffee shops near me", "search Google for something", "look up something on Google"],
                       steps: [SkillStep(kind: .searchWebsite, target: "https://www.google.com/search", queryParameter: "q")],
                       textInput: .query),
            SavedSkill(id: claudeID, name: "New Claude chat",
                       phrases: ["Claude explain something", "start a new Claude chat", "desktop Claude explain something", "code Claude help with something"],
                       steps: [SkillStep(kind: .claudeDraft, target: ClaudeTarget.website.rawValue)],
                       textInput: .prompt)
        ]
    }

    public static func addingMissing(to skills: [SavedSkill]) throws -> [SavedSkill] {
        let result = skills + definitions.filter { template in !skills.contains { $0.id == template.id } }
        try SkillRules.validate(result)
        return result
    }
}

public struct TimedTextCleanup: Sendable {
    public let text: String
    public let milliseconds: Double
}
