import Foundation

public struct DecisionAlternative: Codable, Equatable, Sendable {
    public let tool: String
    public let probability: Double
}

public struct DecisionAudit: Codable, Equatable, Sendable {
    public let selectedTool: String
    public let selectedID: String?
    public let choiceProbability: Double?
    public let verificationProbability: Double?
    public let confidencePercent: Int?
    public let requiredConfidencePercent: Int?
    public let passedConfidenceGate: Bool?
    public let reason: String
    public let alternatives: [DecisionAlternative]

    public var scoreSummary: String {
        var parts: [String] = []
        if let choiceProbability { parts.append("Choice \(Self.percent(choiceProbability))") }
        if let verificationProbability { parts.append("Verify \(Self.percent(verificationProbability))") }
        if let confidencePercent, let requiredConfidencePercent {
            parts.append("Score \(confidencePercent)% / min \(requiredConfidencePercent)%")
        }
        return parts.isEmpty ? "No model score" : parts.joined(separator: " · ")
    }

    private static func percent(_ value: Double) -> String { String(format: "%.2f%%", value * 100) }

    public static func skill(_ result: TimedSkillDecision, skills: [SavedSkill]) -> DecisionAudit {
        let selected = skills.first { $0.id.uuidString == result.decision.skillID }
        var labels = Dictionary(uniqueKeysWithValues: skills.map { ($0.id.uuidString, $0.name) })
        labels["none"] = "No matching skill"
        let none = result.decision.skillID.isEmpty
        return make(
            tool: none ? "No skill selected" : selected?.name ?? "Unavailable skill",
            id: none ? nil : result.decision.skillID, evidence: result.evidence,
            confidence: result.evidence == nil ? nil : result.decision.confidencePercent,
            threshold: none ? nil : selected?.requiredConfidencePercent,
            labels: labels,
            noSelectionReason: none
                ? (result.evidence == nil
                    ? "No enabled skills were offered. No skill-model call was made; checking built-in actions next."
                    : "The model chose none rather than an enabled skill. The API supplies probabilities, not a specific explanation. Checking built-in actions next.")
                : nil
        )
    }

    public static func builtIn(_ result: TimedDecision, apps: [InstalledApp]) -> DecisionAudit {
        var labels = Dictionary(uniqueKeysWithValues: apps.map { ("app:\($0.id)", "Open \($0.name)") })
        labels["search_google"] = "Search Google"
        labels["none"] = "No supported action"
        let id: String
        switch result.decision.action {
        case .openApp: id = "app:\(result.decision.appID)"
        case .searchGoogle: id = "search_google"
        case .none: id = "none"
        }
        return make(
            tool: labels[id] ?? "Unavailable action", id: id == "none" ? nil : id,
            evidence: result.evidence, confidence: result.evidence == nil ? nil : result.decision.confidencePercent,
            threshold: id == "none" ? nil : CommandPolicy.minimumConfidencePercent,
            labels: labels,
            noSelectionReason: id == "none"
                ? "The model chose none from the supported app/search actions. The API supplies probabilities, not a specific explanation. Nothing will run."
                : nil
        )
    }

    public static func manual(_ skill: SavedSkill) -> DecisionAudit {
        make(
            tool: skill.name, id: skill.id.uuidString, evidence: nil,
            confidence: nil, threshold: nil, labels: [:],
            noSelectionReason: "Selected manually. Model routing and its confidence gate were bypassed; independent policy checks still apply."
        )
    }

    private static func make(
        tool: String, id: String?, evidence: DecisionEvidence?, confidence: Int?,
        threshold: Int?, labels: [String: String], noSelectionReason: String?
    ) -> DecisionAudit {
        let passed = confidence.flatMap { score in threshold.map { score >= $0 } }
        let reason: String
        if let noSelectionReason { reason = noSelectionReason }
        else if let confidence, let threshold {
            reason = confidence >= threshold
                ? "Confidence gate passed: \(confidence)% >= \(threshold)% required. Independent policy checks still apply."
                : "Blocked by confidence gate: \(confidence)% < \(threshold)% required. Nothing ran; no fallback action was attempted."
        } else {
            reason = "The selected tool has no valid confidence evidence or threshold; policy validation is required."
        }
        let alternatives = (evidence?.probabilities ?? [:])
            .filter { $0.key != evidence?.selectedOption }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(3)
            .map { DecisionAlternative(tool: DebugRedactor.text(labels[$0.key] ?? "Unavailable option"), probability: $0.value) }
        return DecisionAudit(
            selectedTool: DebugRedactor.text(tool), selectedID: id,
            choiceProbability: evidence.flatMap { $0.probabilities[$0.selectedOption] },
            verificationProbability: evidence?.verificationProbability,
            confidencePercent: confidence, requiredConfidencePercent: threshold,
            passedConfidenceGate: passed, reason: reason, alternatives: alternatives
        )
    }
}
