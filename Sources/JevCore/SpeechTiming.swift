import Foundation

public struct SpeechEndpoint {
    public static let quietSeconds = 0.9
    public static let stableTextSeconds = 0.45
    private let quietGap: Double
    private var lastVoice: Double?
    private var lastText: Double?

    public init(quietSeconds: Double = Self.quietSeconds) {
        quietGap = quietSeconds.isFinite ? min(2, max(0.5, quietSeconds)) : Self.quietSeconds
    }

    public mutating func voice(at time: Double) { lastVoice = time }
    public mutating func textChanged(at time: Double) { lastText = time }
    public mutating func reset() { lastVoice = nil; lastText = nil }

    public func remaining(at time: Double) -> Double {
        guard let lastText else { return quietGap }
        return max(
            0, Self.stableTextSeconds - (time - lastText),
            quietGap - (time - (lastVoice ?? lastText))
        )
    }
}

// Energy detection is only an endpoint guard, not a wake-word recognizer.
public struct VoiceEnergyGate {
    private var noise: Float = 0.002
    private var consecutive = 0
    private let minimumRMS: Float

    public init(minimumRMS: Float = 0.008) {
        self.minimumRMS = minimumRMS.isFinite ? min(0.1, max(0.001, minimumRMS)) : 0.008
    }

    public mutating func observe(rms: Float) -> Bool {
        guard rms.isFinite, rms >= 0 else { return false }
        let threshold = max(minimumRMS, noise * 3)
        if rms > threshold {
            consecutive += 1
        } else {
            consecutive = 0
            noise = noise * 0.98 + rms * 0.02
        }
        return consecutive >= 2
    }
}
