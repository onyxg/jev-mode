import SwiftUI
import JevCore

struct SkillsView: View {
    @ObservedObject var controller: VoiceController
    @State private var selectedID: UUID?
    @State private var draft: SavedSkill?
    @State private var deleting: SavedSkill?
    @State private var error: String?
    @State private var running: SavedSkill?
    @State private var inputText = ""

    private var selected: SavedSkill? { controller.skills.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Teach Jev a routine").font(.title2.weight(.semibold))
                    Text("One phrase. Your approved steps, in order.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add skill", systemImage: "plus") {
                    draft = SavedSkill()
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.skillStorageError != nil || controller.busy || controller.starting)
            }
            if let storageError = controller.skillStorageError {
                Label(storageError, systemImage: "exclamationmark.triangle")
                    .textSelection(.enabled).font(.callout)
            }
            HSplitView {
                List(selection: $selectedID) {
                    ForEach(controller.skills) { skill in
                        VStack(alignment: .leading, spacing: 5) {
                            Label(skill.name, systemImage: skill.enabled ? "bolt" : "pause.circle")
                                .font(.headline)
                            Text(skill.phrases.first ?? "").foregroundStyle(.secondary).lineLimit(1)
                        }
                        .padding(.vertical, 6)
                        .tag(skill.id)
                    }
                }
                .frame(minWidth: 200, idealWidth: 240)
                Group {
                    if let skill = selected {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                Text(skill.name).font(.title2.weight(.semibold))
                                Toggle("Enabled", isOn: Binding(
                                    get: { skill.enabled },
                                    set: { enabled in perform { try controller.setSkillEnabled(skill, enabled: enabled) } }
                                ))
                                .disabled(controller.busy || controller.starting)
                                Text("Minimum model confidence: \(skill.requiredConfidencePercent)%\(skill.minimumConfidencePercent == nil ? " (default)" : "")")
                                    .font(.callout).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Say any of these").font(.headline)
                                    ForEach(skill.phrases, id: \.self) { phrase in
                                        Text("“\(controller.wakeAliases.first ?? "Jev"), \(phrase)”")
                                            .textSelection(.enabled)
                                    }
                                    Text("The local decision model uses these examples to understand similar wording, filler words, and dictation variations.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Divider()
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Then run").font(.headline)
                                    ForEach(Array(skill.steps.enumerated()), id: \.element.id) { index, step in
                                        HStack(alignment: .top, spacing: 10) {
                                            Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(step.kind.title).fontWeight(.medium)
                                                Text(targetLabel(step)).foregroundStyle(.secondary).textSelection(.enabled)
                                            }
                                        }
                                    }
                                }
                                Text("Stops on the first failure. Completed steps are not undone. Website contents and app-specific outcomes are not verified.")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let input = skill.textInput {
                                    Text("\(input.title): Qwen copies and lightly cleans your words. Claude drafts are never sent; website drafts prefill the composer for you to review.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Button("Run skill", systemImage: "play") {
                                        if skill.textInput != nil {
                                            inputText = ""
                                            running = skill
                                        } else { controller.runSkill(skill) }
                                    }
                                        .disabled(!skill.enabled || controller.busy || controller.starting)
                                    Button("Edit") { draft = skill }
                                        .disabled(controller.busy || controller.starting)
                                    Spacer()
                                    Button("Delete", role: .destructive) { deleting = skill }
                                        .disabled(controller.busy || controller.starting)
                                }
                            }
                            .padding(20)
                        }
                    } else {
                        ContentUnavailableView(
                            controller.skills.isEmpty ? "Your first skill starts here" : "Select a skill",
                            systemImage: "bolt",
                            description: Text("For example, “start workspace” can open Windows App and run a Shortcut you choose.")
                        )
                    }
                }
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Text("\(controller.skills.count) skills · saved locally").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Reload skills") { controller.reloadSkills() }
                    .disabled(controller.busy || controller.starting)
            }
            if controller.busy {
                Button("Cancel remaining steps", role: .destructive) { controller.pause() }
            }
        }
        .padding(24)
        .sheet(item: $draft) { skill in
            SkillEditor(controller: controller, skill: skill) { saved in
                try controller.saveSkill(saved)
                selectedID = saved.id
            }
            .sheet(item: $running) { skill in
                VStack(alignment: .leading, spacing: 16) {
                    Text(skill.name).font(.title2.weight(.semibold))
                    Text("Enter the \(skill.textInput?.title.lowercased() ?? "text"). Jev will clean it locally before using the approved destination.")
                        .foregroundStyle(.secondary)
                    TextEditor(text: $inputText)
                        .frame(height: 130)
                        .accessibilityLabel("Text for this skill")
                        .overlay { RoundedRectangle(cornerRadius: 4).stroke(.quaternary) }
                    HStack {
                        Button("Cancel") { running = nil }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("Run skill") {
                            controller.runSkill(skill, text: inputText)
                            running = nil
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(24).frame(width: 520)
            }
        }
        .confirmationDialog("Delete this skill?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("Delete skill", role: .destructive) {
                if let deleting { perform { try controller.removeSkill(deleting) } }
                deleting = nil
            }
        } message: {
            Text("The saved definition will be removed. Apps, websites, and Shortcuts are not deleted.")
        }
        .alert("Could not change skill", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK") {} } message: { Text(error ?? "") }
    }

    #if DEBUG
    static func previewEditor(controller: VoiceController, skill: SavedSkill) -> some View {
        SkillEditor(controller: controller, skill: skill) { _ in }
            .background(Color(nsColor: .windowBackgroundColor))
    }
    #endif

    private func targetLabel(_ step: SkillStep) -> String {
        if step.kind == .openApp {
            return controller.apps.first { $0.id == step.target }?.name ?? "Missing app: \(step.target)"
        }
        if step.kind == .claudeDraft { return ClaudeTarget(rawValue: step.target)?.title ?? step.target }
        if step.kind == .searchWebsite { return "\(step.target) · \(step.queryParameter ?? "") = spoken text" }
        return step.target
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }
}

private struct SkillEditor: View {
    @ObservedObject var controller: VoiceController
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SavedSkill
    @State private var phrases: String
    @State private var error: String?
    let onSave: (SavedSkill) throws -> Void

    init(controller: VoiceController, skill: SavedSkill, onSave: @escaping (SavedSkill) throws -> Void) {
        self.controller = controller
        _draft = State(initialValue: skill)
        _phrases = State(initialValue: skill.phrases.joined(separator: "\n"))
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(draft.name.isEmpty ? "Add a skill" : "Edit skill").font(.title2.weight(.semibold))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    TextField("Skill name, e.g. Start workspace", text: $draft.name)
                        .textFieldStyle(.roundedBorder).accessibilityLabel("Skill name")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Example phrases").font(.headline)
                        Text("One per line, without the wake phrase. Example: start workspace")
                            .font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $phrases)
                            .font(.body).frame(height: 76)
                            .overlay { RoundedRectangle(cornerRadius: 4).stroke(.quaternary) }
                            .accessibilityLabel("Example voice phrases, one per line")
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Stepper(
                            "Minimum model confidence: \(draft.requiredConfidencePercent)%",
                            value: Binding(
                                get: { draft.requiredConfidencePercent },
                                set: { draft.minimumConfidencePercent = $0 }
                            ), in: 1...100
                        )
                        .accessibilityLabel("Minimum model confidence for this skill")
                        HStack {
                            Text("Applies to both Choice and verification; the lower score must pass.")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Reset to 85%") { draft.minimumConfidencePercent = nil }
                                .disabled(draft.minimumConfidencePercent == nil)
                        }
                        if draft.requiredConfidencePercent < CommandPolicy.minimumConfidencePercent {
                            Label("Lower thresholds increase accidental triggers. Use Inspect only before enabling this skill.", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        Text("Scores are model estimates, not calibrated certainty. Independent policy checks still apply. Manual Run skill bypasses this gate. Built-in app/search actions stay at 85%.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Spoken text input", selection: $draft.textInput) {
                        Text("None (fixed steps)").tag(SkillTextInput?.none)
                        ForEach(SkillTextInput.allCases, id: \.self) {
                            Text($0.title).tag(Optional($0))
                        }
                    }
                    Text("Text input requires a website-search or Claude-draft step. Queries are URL-encoded; Claude drafts wait for you to send.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Approved steps").font(.headline)
                    ForEach($draft.steps) { $step in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Step \((draft.steps.firstIndex(where: { $0.id == step.id }) ?? 0) + 1)")
                                    .font(.headline)
                                Spacer()
                                Button { move(step.id, offset: -1) } label: { Image(systemName: "arrow.up") }
                                    .help("Move step up").accessibilityLabel("Move step up")
                                    .disabled(draft.steps.first?.id == step.id)
                                Button { move(step.id, offset: 1) } label: { Image(systemName: "arrow.down") }
                                    .help("Move step down").accessibilityLabel("Move step down")
                                    .disabled(draft.steps.last?.id == step.id)
                                Button(role: .destructive) { draft.steps.removeAll { $0.id == step.id } } label: {
                                    Image(systemName: "trash")
                                }
                                .accessibilityLabel("Remove step")
                            }
                            StepEditor(controller: controller, step: $step, textInput: $draft.textInput)
                            Divider()
                        }
                    }
                    Menu("Add step", systemImage: "plus") {
                        ForEach(SkillStepKind.allCases, id: \.self) { kind in
                            Button(kind.title) {
                                if kind == .searchWebsite { draft.textInput = .query }
                                if kind == .claudeDraft { draft.textInput = .prompt }
                                draft.steps.append(SkillStep(
                                    kind: kind,
                                    target: kind == .openApp ? controller.apps.first?.id ?? "" : (kind == .claudeDraft ? "website" : ""),
                                    queryParameter: kind == .searchWebsite ? "q" : nil
                                ))
                            }
                        }
                    }
                    .disabled(draft.steps.count >= 20)
                    Toggle("Enable this skill", isOn: $draft.enabled)
                    Text("Saving approves these exact steps. A Shortcut can access files, send messages, or use the network under its own permissions. Do not put passwords or tokens in phrases, URLs, or Shortcut names.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout).textSelection(.enabled)
                    }
                }
                .padding(24)
                .disabled(controller.busy || controller.starting)
            }
            Divider()
            HStack {
                Text("No model training or rebuild needed.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Save & approve skill") {
                    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.phrases = phrases.split(whereSeparator: \.isNewline).map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    }.filter { !$0.isEmpty }
                    do {
                        try onSave(draft)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(controller.busy || controller.starting)
            }
            .padding(20)
        }
        .frame(width: 620, height: 680)
    }

    private func move(_ id: UUID, offset: Int) {
        guard let index = draft.steps.firstIndex(where: { $0.id == id }),
              draft.steps.indices.contains(index + offset) else { return }
        draft.steps.swapAt(index, index + offset)
    }
}

private struct StepEditor: View {
    @ObservedObject var controller: VoiceController
    @Binding var step: SkillStep
    @Binding var textInput: SkillTextInput?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Action", selection: $step.kind) {
                ForEach(SkillStepKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: step.kind) { _, kind in
                step.target = kind == .openApp ? controller.apps.first?.id ?? "" : (kind == .claudeDraft ? "website" : "")
                step.queryParameter = kind == .searchWebsite ? "q" : nil
                if kind == .searchWebsite { textInput = .query }
                if kind == .claudeDraft { textInput = .prompt }
            }
            switch step.kind {
            case .openApp:
                Picker("Application", selection: $step.target) {
                    Text("Choose an app").tag("")
                    if !step.target.isEmpty, !controller.apps.contains(where: { $0.id == step.target }) {
                        Text("Missing app: \(step.target)").tag(step.target)
                    }
                    ForEach(controller.apps, id: \.id) { Text($0.name).tag($0.id) }
                }
            case .openWebsite:
                TextField("https://example.com", text: $step.target)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Website URL")
            case .searchWebsite:
                TextField("https://www.google.com/search", text: $step.target)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Fixed search destination URL")
                TextField("Query parameter, e.g. q", text: Binding(
                    get: { step.queryParameter ?? "" }, set: { step.queryParameter = $0 }
                ))
                .textFieldStyle(.roundedBorder).accessibilityLabel("URL query parameter")
            case .claudeDraft:
                Picker("Default destination", selection: $step.target) {
                    ForEach(ClaudeTarget.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                Text("A leading “desktop Claude” or “code Claude” overrides this destination. Words inside the prompt do not. Code means the Claude Desktop Code section, not a terminal. Nothing is sent.")
                    .font(.caption).foregroundStyle(.secondary)
            case .runShortcut:
                Picker("Shortcut", selection: $step.target) {
                    Text("Choose a Shortcut").tag("")
                    if !step.target.isEmpty, !controller.shortcuts.contains(step.target) {
                        Text("\(step.target) (refresh to check)").tag(step.target)
                    }
                    ForEach(controller.shortcuts, id: \.self) { Text($0).tag($0) }
                }
                HStack {
                    Button("Refresh Shortcuts") { controller.refreshShortcuts() }
                        .disabled(controller.loadingShortcuts)
                    if controller.loadingShortcuts { ProgressView().controlSize(.small) }
                }
                if let error = controller.shortcutError {
                    Text(error).font(.caption).textSelection(.enabled)
                } else if controller.shortcuts.isEmpty, !controller.loadingShortcuts {
                    Text("Refresh to load workflows from the macOS Shortcuts app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

        }
    }
}
