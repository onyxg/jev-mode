import Foundation

public struct InstalledApp: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let path: String

    public init(id: String, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }
}

public enum IntentAction: String, Codable, Sendable {
    case openApp = "open_app"
    case searchGoogle = "search_google"
    case none
}

public struct ModelDecision: Codable, Equatable, Sendable {
    public let action: IntentAction
    public let appID: String
    public let query: String
    public let confidencePercent: Int
    public var confidence: Double { Double(confidencePercent) / 100 }

    enum CodingKeys: String, CodingKey {
        case action, query
        case appID = "app_id"
        case confidencePercent = "confidence_percent"
    }

    public init(action: IntentAction, appID: String, query: String, confidencePercent: Int) {
        self.action = action
        self.appID = appID
        self.query = query
        self.confidencePercent = confidencePercent
    }
}

public enum ApprovedAction: Equatable, Sendable {
    case openApp(InstalledApp)
    case searchGoogle(String)
}

public enum JevError: LocalizedError {
    case invalidDecision(String)
    case runtime(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDecision(let message), .runtime(let message): return message
        }
    }
}

public enum CommandPolicy {
    public static let minimumConfidencePercent = 85
    public static let minimumConfidence = Double(minimumConfidencePercent) / 100
    private static let searchPrefixes = [
        ["search", "google", "for"], ["search", "google"],
        ["search", "the", "web", "for"], ["search", "web", "for"],
        ["search", "for"], ["google"]
    ]

    public static func isReservedPhrase(_ phrase: String, apps: [InstalledApp]) -> Bool {
        let words = removingPoliteness(WakePhrase.words(phrase))
        return searchPrefixes.contains { words.starts(with: $0) }
            || apps.contains { appIsExplicitlyRequested($0, command: phrase, apps: apps) }
    }

    public static func mentionedApps(command: String, apps: [InstalledApp]) -> [InstalledApp] {
        let words = WakePhrase.words(command)
        return apps.filter { app in
            appAliases(app).contains { alias in
                guard words.count >= alias.count else { return false }
                return (0...(words.count - alias.count)).contains {
                    Array(words[$0..<($0 + alias.count)]) == alias
                }
            }
        }
    }

    public static func searchQuery(in command: String) -> String? {
        let tokens = WakePhrase.rangedWords(command)
        let words = removingPoliteness(tokens.map(\.word))
        guard let prefix = searchPrefixes.first(where: { words.starts(with: $0) }),
              words.count > prefix.count else { return nil }
        let boundary = tokens[tokens.count - words.count + prefix.count - 1].range.upperBound
        return String(command[boundary...]).trimmingCharacters(
            in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,"))
        )
    }

    public static func approve(
        _ decision: ModelDecision,
        command: String,
        apps: [InstalledApp]
    ) throws -> ApprovedAction {
        guard (0...100).contains(decision.confidencePercent) else {
            throw JevError.invalidDecision("The model returned an invalid confidence. Nothing ran.")
        }
        guard decision.action != .none else {
            throw JevError.invalidDecision("Not an MVP command. Try “open Chrome” or “search Google for coffee”.")
        }
        guard decision.confidence >= minimumConfidence else {
            throw JevError.invalidDecision("Not sure enough to act. Please say the command again.")
        }
        switch decision.action {
        case .openApp:
            guard decision.query.isEmpty,
                  let app = apps.first(where: { $0.id == decision.appID }) else {
                throw JevError.invalidDecision("The model did not pick an installed app. Nothing ran.")
            }
            guard appIsExplicitlyRequested(app, command: command, apps: apps) else {
                throw JevError.invalidDecision("Say “open” followed by the installed app’s name. No matching app was requested.")
            }
            return .openApp(app)
        case .searchGoogle:
            let query = decision.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedQuery = WakePhrase.words(query)
            let spokenWords = removingPoliteness(WakePhrase.words(command))
            guard decision.appID.isEmpty, !normalizedQuery.isEmpty, query.count <= 1000,
                  searchPrefixes.contains(where: { spokenWords == $0 + normalizedQuery }) else {
                throw JevError.invalidDecision("The search query did not match what you said. Nothing ran.")
            }
            return .searchGoogle(query)
        case .none:
            throw JevError.invalidDecision("No action selected.")
        }
    }

    public static func googleURL(query: String) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.google.com"
        components.path = "/search"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        // The fixed scheme and host plus URLQueryItem always produce a valid URL.
        return components.url!
    }

    private static func removingPoliteness(_ words: [String]) -> [String] {
        var result = words
        for prefix in [["could", "you"], ["can", "you"], ["would", "you"]] {
            if result.starts(with: prefix) { result.removeFirst(prefix.count); break }
        }
        if result.first == "please" { result.removeFirst() }
        return result
    }

    private static func appAliases(_ app: InstalledApp) -> [[String]] {
        let name = WakePhrase.words(app.name)
        var short = name
        if ["google", "microsoft", "apple"].contains(short.first ?? "") { short.removeFirst() }
        if ["app", "browser"].contains(short.last ?? "") { short.removeLast() }
        var aliases = [name, short].filter { !$0.isEmpty }
        if app.id == "com.microsoft.VSCode" { aliases += [["vs", "code"], ["visual", "studio", "code"]] }
        return aliases
    }

    private static func appIsExplicitlyRequested(_ app: InstalledApp, command: String, apps: [InstalledApp]) -> Bool {
        var words = removingPoliteness(WakePhrase.words(command))
        if words.last == "please" { words.removeLast() }
        let verbs = [["open"], ["launch"], ["start"], ["activate"], ["switch", "to"], ["bring", "up"]]
        guard let verb = verbs.first(where: { words.starts(with: $0) }) else { return false }
        let target = Array(words.dropFirst(verb.count))
        guard appAliases(app).contains(target) else { return false }
        // A shortened alias must identify one app, never an arbitrary model choice.
        return apps.filter { appAliases($0).contains(target) }.count == 1
    }
}

public struct WakePhrase: Sendable {
    public let aliases: [String]

    public init(aliases: [String]) {
        self.aliases = aliases.filter { !Self.words($0).isEmpty }
    }

    public static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    public func command(in transcript: String) -> String? {
        let tokens = Self.rangedWords(transcript)
        var firstMatch: (start: Int, end: Int)?
        for alias in aliases {
            let phrase = Self.words(alias)
            guard tokens.count >= phrase.count else { continue }
            for start in 0...(tokens.count - phrase.count) {
                if Array(tokens[start..<(start + phrase.count)].map(\.word)) == phrase {
                    let end = start + phrase.count - 1
                    if firstMatch == nil || start < firstMatch!.start
                        || (start == firstMatch!.start && end > firstMatch!.end) {
                        firstMatch = (start, end)
                    }
                }
            }
        }
        guard let firstMatch else { return nil }
        var end = firstMatch.end
        // Consume only repeated wake phrases immediately after the first one.
        // Names later in a search query (such as Jeff Bezos) must remain intact.
        let phrases = aliases.map(Self.words).sorted { $0.count > $1.count }
        while end + 1 < tokens.count {
            let start = end + 1
            var matched: Int?
            for phrase in phrases {
                for offset in [0, tokens[start].word == "hey" ? 1 : 0] {
                    let beginning = start + offset
                    guard beginning + phrase.count <= tokens.count else { continue }
                    if Array(tokens[beginning..<(beginning + phrase.count)].map(\.word)) == phrase {
                        matched = beginning + phrase.count - 1
                        break
                    }
                }
                if matched != nil { break }
            }
            guard let matched else { break }
            end = matched
        }
        let remainder = transcript[tokens[end].range.upperBound...]
        return String(remainder).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    static func rangedWords(_ text: String) -> [(word: String, range: Range<String.Index>)] {
        var result: [(String, Range<String.Index>)] = []
        var start: String.Index?
        for index in text.indices {
            if text[index].unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
                if start == nil { start = index }
            } else if let beginning = start {
                result.append((words(String(text[beginning..<index])).joined(), beginning..<index))
                start = nil
            }
        }
        if let start {
            result.append((words(String(text[start...])).joined(), start..<text.endIndex))
        }
        return result
    }
}
