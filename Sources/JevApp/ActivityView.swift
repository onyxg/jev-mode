import SwiftUI
import JevCore

struct ActivityView: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var activity: ActivityStore
    @State private var selectedID: UUID?
    @State private var filter = ""
    @State private var errorsOnly = false
    @State private var followLatest = true
    @State private var command = ""
    @State private var confirmCapture = false

    private var filtered: [ActivityEvent] {
        activity.events.filter {
            (!errorsOnly || $0.level != .info)
                && (filter.isEmpty || "\($0.stage) \($0.message)".localizedCaseInsensitiveContains(filter))
        }
    }
    private var selected: ActivityEvent? { activity.events.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Activity & Debug").font(.title2.weight(.semibold))
                    Text("Selected tools, confidence scores, rejection reasons, and step outcomes.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Export...") { activity.export() }.disabled(activity.events.isEmpty)
                Button("Clear") { activity.clear() }.disabled(activity.events.isEmpty)
            }
            HStack {
                TextField("Inspect a command without running it", text: $command)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Command to inspect without executing")
                Button("Inspect only") { controller.inspectCommand(command) }
                    .disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.busy || controller.starting)
                if controller.busy {
                    Button("Cancel", role: .destructive) { controller.pause() }
                }
            }
            HStack {
                TextField("Filter activity", text: $filter)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Filter activity")
                Toggle("Warnings & errors", isOn: $errorsOnly)
                Toggle("Follow latest", isOn: $followLatest)
            }
            VSplitView {
                List(selection: $selectedID) {
                    ForEach(filtered.reversed()) { event in
                        HStack(alignment: .top, spacing: 12) {
                            Text(event.date, format: .dateTime.hour().minute().second())
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 78)
                            Image(systemName: event.level == .error ? "exclamationmark.circle" : (event.level == .warning ? "exclamationmark.triangle" : "circle"))
                                .foregroundStyle(event.level == .error ? Color.red : (event.level == .warning ? .orange : .secondary))
                                .accessibilityLabel(event.level.rawValue)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(event.message).lineLimit(2)
                                if let decision = event.decision {
                                    Text(decision.scoreSummary)
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(decision.reason).font(.caption).lineLimit(3)
                                }
                                HStack(spacing: 10) {
                                    Text(event.stage)
                                    if let id = event.runID { Text("Run \(id.uuidString.prefix(8))") }
                                    if let ms = event.milliseconds { Text("\(Int(ms.rounded())) ms").monospacedDigit() }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .tag(event.id)
                    }
                }
                .overlay {
                    if filtered.isEmpty {
                        ContentUnavailableView(
                            "No matching activity", systemImage: "list.bullet.rectangle",
                            description: Text("Enable listening, run a skill, or inspect a command above.")
                        )
                    }
                }
                .frame(minHeight: 180)
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 10) {
                        if let event = selected {
                            Text("\(event.stage) · \(event.date.formatted(.iso8601))").font(.headline)
                            Text(event.message)
                            if let decision = event.decision {
                                DecisionAuditDetails(decision: decision)
                            }
                            if let id = event.runID { Text("Run: \(id.uuidString)").foregroundStyle(.secondary) }
                            Divider()
                            Text(event.details ?? (event.decision == nil
                                ? "Detailed content was not captured for this event. Enable payload capture before reproducing it. Metadata is always visible."
                                : "Command text and raw API payloads were not captured. The decision evidence above is always available."))
                                .font(.system(.caption, design: .monospaced))
                        } else {
                            Text("Select an event to inspect its details.").foregroundStyle(.secondary)
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
                .frame(minHeight: 140)
            }
            HStack {
                Toggle("Capture command & API content", isOn: Binding(
                    get: { activity.captureDetails },
                    set: { enabled in
                        if enabled { confirmCapture = true }
                        else { activity.captureDetails = false }
                    }
                ))
                .alert("Capture detailed content?", isPresented: $confirmCapture) {
                    Button("Cancel", role: .cancel) {}
                    Button("Enable capture") { activity.captureDetails = true }
                } message: {
                    Text("Command text and local API payloads may contain personal data. Common credential fields are redacted, but secrets in free text may remain. Keep passwords out. Capture stays in memory unless you export it; switching it off removes retained payloads.")
                }
                Spacer()
                Text("\(activity.events.count)/300 events · memory only")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Tool names, model scores, thresholds, and policy reasons are always logged in memory. Commands and API bodies require capture. Scores are estimates, not calibrated certainty. Review exports before sharing.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .onReceive(activity.$events) { events in
            if followLatest {
                selectedID = events.last {
                    (!errorsOnly || $0.level != .info)
                        && (filter.isEmpty || "\($0.stage) \($0.message)".localizedCaseInsensitiveContains(filter))
                }?.id
            }
        }
        .alert("Export failed", isPresented: Binding(
            get: { activity.exportError != nil }, set: { if !$0 { activity.exportError = nil } }
        )) { Button("OK") {} } message: { Text(activity.exportError ?? "") }
    }
}

private struct DecisionAuditDetails: View {
    let decision: DecisionAudit

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Selected tool", value: decision.selectedTool)
            if let id = decision.selectedID {
                LabeledContent("Tool ID", value: id)
            }
            if let probability = decision.choiceProbability {
                LabeledContent("Choice probability") {
                    Text(probability, format: .percent.precision(.fractionLength(2)))
                }
            }
            if let probability = decision.verificationProbability {
                LabeledContent("Verification probability") {
                    Text(probability, format: .percent.precision(.fractionLength(2)))
                }
            } else {
                Text("Verification: not run for no match, an empty catalog, or manual selection.")
                    .foregroundStyle(.secondary)
            }
            if let score = decision.confidencePercent, let threshold = decision.requiredConfidencePercent {
                LabeledContent("Effective confidence / required", value: "\(score)% / \(threshold)%")
                Text("Effective confidence is the lower of Choice and verification, rounded down.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(decision.reason)
            if !decision.alternatives.isEmpty {
                Text("Other options (Choice scores only)").font(.headline)
                ForEach(Array(decision.alternatives.enumerated()), id: \.offset) { _, alternative in
                    LabeledContent(alternative.tool) {
                        Text(alternative.probability, format: .percent.precision(.fractionLength(2)))
                    }
                }
                Text("Alternative scores are not execution approvals or explanations of the model's reasoning.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
