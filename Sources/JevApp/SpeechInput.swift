import AVFoundation
import Speech
import Foundation
import JevCore

@MainActor
final class SpeechInput {
    var onTranscript: ((String, Bool) -> Void)?
    var onFailure: ((Error) -> Void)?
    var onBoundary: (() -> Void)?
    var onVoiceActivity: ((Double) -> Void)?
    var onLevel: ((Double) -> Void)?

    private let engine = AVAudioEngine()
    private var recognition: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognizer: SFSpeechRecognizer?
    private var generation = UUID()
    private var hasTap = false
    private var rotation: Task<Void, Never>?

    static func authorize() async throws {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else {
            throw JevError.runtime("Allow Speech Recognition for Jev in System Settings > Privacy & Security.")
        }
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        guard microphone else {
            throw JevError.runtime("Allow Microphone access for Jev in System Settings > Privacy & Security.")
        }
    }

    func start(locale: String, hints: [String], minimumRMS: Float = 0.008) throws {
        stop()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              recognizer.isAvailable else {
            throw JevError.runtime("Speech recognition is unavailable for \(locale). Try en-US and check macOS speech assets.")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw JevError.runtime("On-device speech is unavailable for \(locale). Install its macOS speech assets or try en-US. Cloud speech is disabled.")
        }
        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .confirmation
        request.contextualStrings = Array(hints.prefix(100))
        self.request = request
        let id = generation
        let meter = AudioActivityMeter(minimumRMS: minimumRMS)
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                if let transcript {
                    self.onTranscript?(transcript, final)
                }
                if let error, !final, self.generation == id {
                    self.stop()
                    self.onFailure?(error)
                }
            }
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            stop()
            throw JevError.runtime("No microphone input is available. Select a microphone in System Settings > Sound.")
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            if let sample = meter.observe(buffer) {
                Task { @MainActor [weak self] in
                    guard let self, self.generation == id else { return }
                    self.onLevel?(Double(20 * log10(max(sample.rms, 0.0001))))
                    if sample.voice { self.onVoiceActivity?(sample.time) }
                }
            }
        }

        hasTap = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
        rotation = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            self?.onBoundary?()
        }
    }

    func finish() {
        engine.stop()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        request?.endAudio()
        rotation?.cancel()
    }

    func stop() {
        generation = UUID()
        rotation?.cancel()
        rotation = nil
        engine.stop()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
        recognizer = nil
    }
}

private final class AudioActivityMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var gate: VoiceEnergyGate
    private var lastReport = 0.0

    init(minimumRMS: Float) {
        gate = VoiceEnergyGate(minimumRMS: minimumRMS)
    }

    func observe(_ buffer: AVAudioPCMBuffer) -> (time: Double, rms: Float, voice: Bool)? {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        var sum: Float = 0
        let count = Int(buffer.frameLength)
        for index in 0..<count { sum += channels[0][index] * channels[0][index] }
        let rms = sqrt(sum / Float(count))
        let time = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        let voice = gate.observe(rms: rms)
        guard time - lastReport >= 0.08 else { return nil }
        lastReport = time
        return (time, rms, voice)
    }
}
