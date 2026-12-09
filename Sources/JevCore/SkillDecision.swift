import Foundation

public struct SkillDecision: Codable, Equatable, Sendable {
    public let skillID: String
    public let confidencePercent: Int

    enum CodingKeys: String, CodingKey {
        case skillID = "skill_id"
        case confidencePercent = "confidence_percent"
    }

    public init(skillID: String, confidencePercent: Int) {
        self.skillID = skillID
        self.confidencePercent = confidencePercent
    }

    public func approvedSkill(in skills: [SavedSkill]) throws -> SavedSkill? {
        guard (0...100).contains(confidencePercent) else {
            throw JevError.invalidDecision("The skill model returned an invalid confidence. Nothing ran.")
        }
        guard !skillID.isEmpty else { return nil }
        guard let skill = skills.first(where: { $0.id.uuidString == skillID && $0.enabled }) else {
            throw JevError.invalidDecision("The model selected an unavailable skill. Nothing ran.")
        }
        guard (1...100).contains(skill.requiredConfidencePercent) else {
            throw JevError.invalidDecision("This skill has an invalid confidence threshold. Nothing ran.")
        }
        guard confidencePercent >= skill.requiredConfidencePercent else {
            throw JevError.invalidDecision("Skill “\(skill.name)” was selected but blocked: score \(confidencePercent)% is below its \(skill.requiredConfidencePercent)% minimum. Nothing ran; no fallback action was attempted.")
        }
        return skill
    }
}

public struct TimedSkillDecision: Sendable {
    public let decision: SkillDecision
    public let milliseconds: Double
    public let evidence: DecisionEvidence?

    public init(decision: SkillDecision, milliseconds: Double, evidence: DecisionEvidence? = nil) {
        self.decision = decision
        self.milliseconds = milliseconds
        self.evidence = evidence
    }
}

public struct DecisionEvidence: Sendable {
    public let selectedOption: String
    public let probabilities: [String: Double]
    public let verificationProbability: Double?

    public init(selectedOption: String, probabilities: [String: Double], verificationProbability: Double?) {
        self.selectedOption = selectedOption
        self.probabilities = probabilities
        self.verificationProbability = verificationProbability
    }
}
