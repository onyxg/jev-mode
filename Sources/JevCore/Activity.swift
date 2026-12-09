import Foundation

public enum ActivityLevel: String, Codable, Sendable {
    case info, warning, error
}

public struct ActivityEvent: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let runID: UUID?
    public let stage: String
    public let level: ActivityLevel
    public let message: String
    public let milliseconds: Double?
    public var details: String?
    public let decision: DecisionAudit?

    public init(
        runID: UUID? = nil, stage: String, level: ActivityLevel = .info,
        message: String, milliseconds: Double? = nil, details: String? = nil,
        decision: DecisionAudit? = nil
    ) {
        id = UUID()
        date = Date()
        self.runID = runID
        self.stage = stage
        self.level = level
        self.message = DebugRedactor.text(message)
        self.milliseconds = milliseconds
        self.details = details.map { DebugRedactor.text($0) }
        self.decision = decision
    }
}

public struct ActivityBuffer {
    public private(set) var events: [ActivityEvent] = []
    private let capacity: Int

    public init(capacity: Int = 300) {
        self.capacity = max(1, min(capacity, 300))
    }

    public mutating func append(_ event: ActivityEvent) {
        events.append(event)
        if events.count > capacity { events.removeFirst(events.count - capacity) }
    }

    public mutating func clear() { events.removeAll() }

    public mutating func removeDetails() {
        for index in events.indices { events[index].details = nil }
    }
}

public struct APITrace: Sendable {
    public let endpoint: String
    public let phase: String
    public let statusCode: Int?
    public let milliseconds: Double?
    public let requestBytes: Int
    public let responseBytes: Int
    public let details: String?

    public init(
        endpoint: String, phase: String, statusCode: Int? = nil, milliseconds: Double? = nil,
        requestBytes: Int, responseBytes: Int = 0, details: String? = nil
    ) {
        self.endpoint = endpoint
        self.phase = phase
        self.statusCode = statusCode
        self.milliseconds = milliseconds
        self.requestBytes = requestBytes
        self.responseBytes = responseBytes
        self.details = details
    }
}

public typealias TraceSink = @Sendable (APITrace) -> Void

public enum DebugRedactor {
    private static let secretKeys: Set<String> = [
        "authorization", "proxyauthorization", "cookie", "setcookie", "apikey",
        "token", "accesstoken", "refreshtoken", "password", "passwd", "secret", "clientsecret"
    ]

    public static func json(_ data: Data) -> String {
        guard data.count <= 65_536 else { return "[Payload omitted: larger than 64 KiB]" }
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let redacted = try? JSONSerialization.data(
                withJSONObject: sanitize(value), options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]
              ) else {
            return text(String(decoding: data, as: UTF8.self))
        }
        return text(String(decoding: redacted, as: UTF8.self))
    }

    public static func text(_ value: String) -> String {
        var result = value
        let patterns = [
            #"(?i)\bBearer\s+[A-Za-z0-9._~+/\-=]+"#,
            #"\bsk-[A-Za-z0-9_-]{8,}"#,
            #"(?i)([?&](?:api[_-]?key|access[_-]?token|refresh[_-]?token|token|password|secret)=)[^&\s"'<>]+"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: pattern.contains("[?&]") ? "$1[REDACTED]" : "[REDACTED]"
            )
        }
        let data = Data(result.utf8)
        if data.count > 16_384 {
            result = String(decoding: data.prefix(16_384), as: UTF8.self) + "\n[Truncated at 16 KiB]"
        }
        return result
    }

    private static func sanitize(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            return dictionary.mapValues { item in sanitize(item) }.reduce(into: [String: Any]()) { result, pair in
                let key = pair.key.lowercased().filter(\.isLetter)
                result[pair.key] = secretKeys.contains(key) ? "[REDACTED]" : pair.value
            }
        }
        if let array = value as? [Any] { return array.map(sanitize) }
        if let string = value as? String { return text(string) }
        return value
    }
}
