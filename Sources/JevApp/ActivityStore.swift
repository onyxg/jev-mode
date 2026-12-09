import AppKit
import Combine
import UniformTypeIdentifiers
import JevCore

@MainActor
final class ActivityStore: ObservableObject {
    @Published private(set) var events: [ActivityEvent] = []
    @Published var exportError: String?
    @Published var captureDetails = false {
        didSet {
            privacyRevision = UUID()
            if !captureDetails {
                buffer.removeDetails()
                events = buffer.events
            }
        }
    }
    private var buffer = ActivityBuffer()
    private var privacyRevision = UUID()

    func add(
        runID: UUID? = nil, stage: String, level: ActivityLevel = .info,
        message: String, milliseconds: Double? = nil, details: String? = nil,
        decision: DecisionAudit? = nil
    ) {
        buffer.append(ActivityEvent(
            runID: runID, stage: stage, level: level, message: message,
            milliseconds: milliseconds, details: captureDetails ? details : nil, decision: decision
        ))
        events = buffer.events
    }

    func clear() {
        privacyRevision = UUID()
        buffer.clear()
        events = []
    }

    func sink(runID: UUID) -> TraceSink {
        let revision = privacyRevision
        return { [weak self] trace in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let code = trace.statusCode.map { " · HTTP \($0)" } ?? ""
                let details = self.captureDetails && self.privacyRevision == revision ? trace.details : nil
                self.add(
                    runID: runID, stage: "API",
                    level: trace.phase == "failed" ? .error : (trace.phase == "cancelled" ? .warning : .info),
                    message: "POST \(trace.endpoint) \(trace.phase)\(code) · \(trace.requestBytes) B sent / \(trace.responseBytes) B received",
                    milliseconds: trace.milliseconds, details: details
                )
            }
        }
    }

    func export() {
        let snapshot = events
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "jev-activity.json"
        panel.message = "Exports retained events, including any opt-in payloads. Review the file before sharing it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(snapshot).write(to: url, options: [.atomic])
        } catch {
            exportError = "Could not export activity: \(error.localizedDescription)"
        }
    }
}
