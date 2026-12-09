import AppKit
import Combine
import JevCore

@MainActor
final class VoiceController: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var starting = false
    @Published private(set) var busy = false
    @Published private(set) var status = "Ready when you are"
    @Published private(set) var heard = ""
    @Published private(set) var picked = ""
    @Published private(set) var cleanedText = ""
    @Published private(set) var cleanupMS: Double?
    @Published private(set) var confidence: Double?
    @Published private(set) var decisionMS: Double?
    @Published private(set) var problem: String?
    @Published private(set) var apps = AppCatalog.scan()
    @Published private(set) var holding = false
    @Published private(set) var skills: [SavedSkill] = []
    @Published private(set) var skillStorageError: String?
    @Published private(set) var shortcuts: [String] = []
    @Published private(set) var loadingShortcuts = false
    @Published private(set) var shortcutError: String?
    @Published private(set) var decisionSource = "Local model"
    @Published var selectedTab = 0
    @Published private(set) var microphoneDB = -80.0

    var showOverlay: (() -> Void)?
    var dismissOverlay: (() -> Void)?
    let hotkey = HoldToTalk()
    let activity = ActivityStore()
    let runtime = OllamaRuntime()
    private let speech = SpeechInput()
    private let client = OllamaClient()
    private var pending: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var armTimeout: Task<Void, Never>?
    private var operationID = UUID()
    private var candidate = ""
    private var lastSpeech = ""
    private var armed = false
    private var released = false
    private var activeRunID: UUID?
    private var skillsURL: URL?
    private var endpoint = SpeechEndpoint()
    private var carriedCommand = ""

    var wakeAliases: [String] {
        wakeSetting.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
    var wakeSetting: String { UserDefaults.standard.string(forKey: "wake") ?? "Jev, Jeff, Jeev" }
    var model: String { UserDefaults.standard.string(forKey: "model") ?? OllamaClient.defaultModel }
    var locale: String { UserDefaults.standard.string(forKey: "locale") ?? "en-US" }
    var quietSeconds: Double {
        let value = UserDefaults.standard.object(forKey: "quietSeconds") as? Double ?? 0.9
        return value.isFinite ? min(2, max(0.5, value)) : 0.9
    }
    var thresholdDB: Double {
        let value = UserDefaults.standard.object(forKey: "thresholdDB") as? Double ?? -42
        return value.isFinite ? min(-20, max(-55, value)) : -42
    }

    init() {
        if UserDefaults.standard.string(forKey: "model") == "qwen3:1.7b" {
            UserDefaults.standard.set(OllamaClient.defaultModel, forKey: "model")
        }
        speech.onTranscript = { [weak self] text, final in self?.receive(text, final: final) }
        speech.onLevel = { [weak self] db in self?.microphoneDB = db }
        speech.onVoiceActivity = { [weak self] time in
            guard let self, self.listening, !self.busy else { return }
            self.endpoint.voice(at: time)
        }
        speech.onFailure = { [weak self] error in
            self?.fail("Speech stopped: \(error.localizedDescription). Check your microphone, then enable listening again.")
        }
        speech.onBoundary = { [weak self] in
            guard let self, self.listening, !self.busy else { return }
            if self.holding {
                self.fail("Hold-to-talk timed out. Release Right Option and try a shorter command.")
            } else if !self.candidate.isEmpty {
                self.carriedCommand = self.candidate
                self.restartSpeech()
                self.scheduleEndpoint()
            } else {
                self.restartSpeech()
            }
        }
        hotkey.onChange = { [weak self] down in self?.setHolding(down) }
        hotkey.start()
        reloadSkills()
        installTextSkills()
        activity.add(stage: "Lifecycle", message: "Jev started. Microphone and detailed payload capture are off.")
        Task { await runtime.refresh() }
    }

    func startOllama() {
        guard !busy, !starting, !runtime.isChanging else { return }
        pause()
        starting = true
        problem = nil
        status = "Starting Ollama..."
        let id = UUID()
        operationID = id
        operation = Task {
            defer { if operationID == id { starting = false } }
            do {
                try await prepareOllama()
                try Task.checkCancellation()
                guard operationID == id else { return }
                status = "Ollama ready. Microphone off."
            } catch is CancellationError {
                return
            } catch {
                guard operationID == id else { return }
                problem = error.localizedDescription
                status = "Ollama setup failed"
                activity.add(stage: "Ollama", level: .error, message: "Ollama setup failed.", details: error.localizedDescription)
            }
        }
    }

    func stopOllama() {
        guard runtime.isOwned, !runtime.isChanging else { return }
        pause()
        starting = true
        status = "Stopping Ollama..."
        let id = UUID()
        operationID = id
        operation = Task {
            defer { if operationID == id { starting = false } }
            do {
                try await runtime.stop()
                try Task.checkCancellation()
                guard operationID == id else { return }
                status = runtime.isRunning ? "Jev's Ollama stopped; another server is running." : "Ollama stopped. Microphone off."
                activity.add(stage: "Ollama", message: "Stopped only the server process started by Jev.")
            } catch is CancellationError {
                return
            } catch {
                guard operationID == id else { return }
                problem = error.localizedDescription
                status = "Could not stop Ollama"
                activity.add(stage: "Ollama", level: .error, message: "Ollama stop failed.", details: error.localizedDescription)
            }
        }
    }

    private func prepareOllama(trace: TraceSink? = nil, includePayloads: Bool = false) async throws {
        try await runtime.ensureRunning()
        try Task.checkCancellation()
        activity.add(stage: "Ollama", message: runtime.isOwned ? "Local-only Ollama started by Jev." : "Reusing externally managed Ollama; Jev will not stop it.")
        status = "Loading the local model..."
        try await client.prepare(model: model, trace: trace, includePayloads: includePayloads)
        if skills.contains(where: { $0.enabled && $0.textInput != nil }) {
            status = "Loading local query cleanup..."
            try await client.prepareCleanup(trace: trace, includePayloads: includePayloads)
        }
    }

    func shutdown() {
        pause()
        runtime.shutdown()
    }

    func enable() {
        guard !listening, !starting, !busy, !runtime.isChanging else { return }
        starting = true
        busy = false
        problem = nil
        status = "Loading the local model..."
        let id = UUID()
        operationID = id
        activeRunID = id
        let trace = activity.sink(runID: id)
        let includePayloads = activity.captureDetails
        activity.add(runID: id, stage: "Setup", message: "Preparing local intent model.")
        operation = Task {
            do {
                try await prepareOllama(trace: trace, includePayloads: includePayloads)
                try Task.checkCancellation()
                guard operationID == id else { return }
                status = "Checking microphone and speech access..."
                try await SpeechInput.authorize()
                try Task.checkCancellation()
                guard operationID == id else { return }
                starting = false
                listening = true
                endpoint = SpeechEndpoint(quietSeconds: quietSeconds)
                status = "Listening for \(wakeAliases.first ?? "Jev")"
                try startSpeech()
                activeRunID = nil
                activity.add(runID: id, stage: "Speech", message: "On-device microphone listening enabled.")
            } catch is CancellationError {
                return
            } catch {
                guard operationID == id else { return }
                fail(error.localizedDescription)
            }
        }
    }

    func pause() {
        if let activeRunID {
            activity.add(
                runID: activeRunID, stage: "Run", level: .warning,
                message: "Cancelled remaining work. Started actions cannot be undone; a Shortcut may already have side effects."
            )
        }
        activeRunID = nil
        if listening { activity.add(stage: "Speech", message: "Microphone listening paused.") }
        operationID = UUID()
        operation?.cancel()
        operation = nil
        pending?.cancel()
        armTimeout?.cancel()
        speech.stop()
        microphoneDB = -80
        listening = false
        starting = false
        busy = false
        holding = false
        released = false
        armed = false
        candidate = ""
        carriedCommand = ""
        endpoint.reset()
        lastSpeech = ""
        status = "Microphone off"
        dismissOverlay?()
    }

    func save(wake: String, model: String, locale: String, quietSeconds: Double = 0.9, thresholdDB: Double = -42) {
        guard quietSeconds.isFinite, (0.5...2).contains(quietSeconds),
              thresholdDB.isFinite, (-55 ... -20).contains(thresholdDB) else {
            fail("Choose a quiet gap of 0.5–2 seconds and a microphone threshold of −55 to −20 dBFS.")
            return
        }
        let aliases = wake.split(separator: ",").map(String.init)
        guard !aliases.isEmpty, aliases.allSatisfy({ !WakePhrase.words($0).isEmpty }) else {
            fail("Enter at least one wake phrase, with aliases separated by commas.")
            return
        }
        let proposedWake = WakePhrase(aliases: aliases)
        guard !skills.flatMap(\.phrases).contains(where: { proposedWake.command(in: $0) != nil }) else {
            fail("That wake phrase overlaps a saved skill phrase. Edit the skill phrase first so it can still be recognized.")
            return
        }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty, !locale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fail("Enter a local model name and a speech locale, for example en-US.")
            return
        }
        let resume = listening || starting
        pause()
        UserDefaults.standard.set(wake, forKey: "wake")
        UserDefaults.standard.set(cleanModel, forKey: "model")
        UserDefaults.standard.set(locale.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "locale")
        UserDefaults.standard.set(quietSeconds, forKey: "quietSeconds")
        UserDefaults.standard.set(thresholdDB, forKey: "thresholdDB")
        endpoint = SpeechEndpoint(quietSeconds: quietSeconds)
        problem = nil
        status = "Settings saved"
        if resume { enable() }
    }

    func refreshApps() {
        apps = AppCatalog.scan()
        activity.add(stage: "Apps", message: "Refreshed \(apps.count) installed apps.")
    }

    func reloadSkills() {
        guard !busy else { return }
        do {
            let url = try SkillStorage.defaultURL()
            let loaded = try SkillStorage.load(from: url)
            skillsURL = url
            skills = loaded
            skillStorageError = nil
            activity.add(stage: "Skills", message: "Loaded \(loaded.count) saved skills.")
        } catch {
            skillsURL = nil
            skills = []
            skillStorageError = "Could not load skills: \(error.localizedDescription) The file has not been overwritten."
            activity.add(stage: "Skills", level: .error, message: "Skill storage could not be loaded; editing is blocked.", details: error.localizedDescription)
        }
    }

    func saveSkill(_ skill: SavedSkill) throws {
        try SkillRules.validateTargets(skill, apps: apps)
        for phrase in skill.phrases where WakePhrase(aliases: wakeAliases).command(in: phrase) != nil {
            throw JevError.invalidDecision("Enter example phrases without a wake phrase or wake alias inside them.")
        }
        var updated = skills
        if let index = updated.firstIndex(where: { $0.id == skill.id }) { updated[index] = skill }
        else { updated.append(skill) }
        try persistSkills(updated)
        activity.add(stage: "Skills", message: "Saved skill “\(skill.name)” with \(skill.steps.count) steps and a \(skill.requiredConfidencePercent)% minimum confidence.")
    }

    func removeSkill(_ skill: SavedSkill) throws {
        try persistSkills(skills.filter { $0.id != skill.id })
        activity.add(stage: "Skills", message: "Removed a saved skill.", details: skill.name)
    }

    func setSkillEnabled(_ skill: SavedSkill, enabled: Bool) throws {
        var updated = skill
        updated.enabled = enabled
        if enabled { try saveSkill(updated) }
        else {
            try persistSkills(skills.map { $0.id == updated.id ? updated : $0 })
            activity.add(stage: "Skills", message: "Disabled a saved skill.", details: skill.name)
        }
    }

    private func persistSkills(_ updated: [SavedSkill]) throws {
        guard !busy, !starting else {
            throw JevError.runtime("Wait for the current operation to finish before changing skills.")
        }
        guard let skillsURL, skillStorageError == nil else {
            throw JevError.runtime("Fix the skills-file error and reload it before saving. The original file is protected from overwrite.")
        }
        do {
            try SkillStorage.save(updated, to: skillsURL)
            skills = updated
        } catch {
            activity.add(stage: "Skills", level: .error, message: "Saving the skill library failed.", details: error.localizedDescription)
            throw error
        }
    }

    private func installTextSkills() {
        guard !UserDefaults.standard.bool(forKey: "textSkillsInstalledV1"), skillStorageError == nil else { return }
        do {
            let updated = try StarterSkills.addingMissing(to: skills)
            try persistSkills(updated)
            UserDefaults.standard.set(true, forKey: "textSkillsInstalledV1")
            activity.add(stage: "Skills", message: "Installed Google Search and New Claude chat templates. Existing skills were preserved.")
        } catch {
            problem = "Could not install text-skill templates: \(error.localizedDescription)"
            activity.add(stage: "Skills", level: .error, message: "Text-skill installation failed; existing definitions were not replaced.", details: error.localizedDescription)
        }
    }

    func refreshShortcuts() {
        guard !loadingShortcuts else { return }
        loadingShortcuts = true
        shortcutError = nil
        activity.add(stage: "Shortcuts", message: "Listing available macOS Shortcuts.")
        Task {
            do {
                shortcuts = try await ShortcutService.list()
                activity.add(stage: "Shortcuts", message: "Loaded \(shortcuts.count) available Shortcuts.")
            } catch {
                shortcutError = error.localizedDescription
                activity.add(stage: "Shortcuts", level: .error, message: "Could not list Shortcuts.", details: error.localizedDescription)
            }
            loadingShortcuts = false
        }
    }

    func runSkill(_ skill: SavedSkill, text: String? = nil) {
        guard !busy, !starting else { return }
        if skill.textInput != nil {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                problem = "Enter a query or prompt before running this skill."
                return
            }
            beginCommand("\(skill.textInput == .query ? "search for" : "Claude"): \(text)", source: "Manual", explicitSkill: skill)
        } else {
            beginCommand(skill.phrases.first ?? skill.name, source: "Manual", explicitSkill: skill)
        }
    }

    func inspectCommand(_ command: String) {
        guard !busy, !starting else { return }
        beginCommand(command, source: "Inspector", executeActions: false)
    }

    func setHolding(_ down: Bool) {
        guard listening, !busy, down != holding else { return }
        pending?.cancel()
        if down {
            armTimeout?.cancel()
            armed = false
            released = false
            holding = true
            candidate = ""
            carriedCommand = ""
            endpoint.reset()
            lastSpeech = ""
            resetOverlay()
            status = "Talk now. Release Right Option to run."
            showOverlay?()
            restartSpeech()
        } else {
            holding = false
            released = true
            speech.finish()
            // Let the recognizer deliver the final audio buffered at key-up.
            scheduleSubmit(after: 0.4)
        }
    }

    private func startSpeech() throws {
        lastSpeech = ""
        try speech.start(
            locale: locale, hints: wakeAliases + wakeAliases.prefix(2).flatMap { alias in
                ["Claude", "desktop Claude", "code Claude"].map { "\(alias) \($0)" }
            } + skills.filter(\.enabled).flatMap(\.phrases) + apps.map(\.name),
            minimumRMS: Float(pow(10, thresholdDB / 20))
        )
    }

    private func restartSpeech() {
        do { try startSpeech() } catch { fail(error.localizedDescription) }
    }

    private func receive(_ text: String, final: Bool) {
        guard listening, !busy else { return }
        let changed = text != lastSpeech
        lastSpeech = text
        if holding || released {
            heard = text
            candidate = WakePhrase(aliases: wakeAliases).command(in: text) ?? text
            if released && final { submit() }
            return
        }
        let command = WakePhrase(aliases: wakeAliases).command(in: text)
        if let segment = command ?? (armed ? text : nil) {
            let command = [carriedCommand, segment].filter { !$0.isEmpty }.joined(separator: " ")
            if !armed {
                resetOverlay()
                armed = true
                armTimeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    guard let self, !self.busy else { return }
                    if !self.candidate.isEmpty { return }
                    self.armed = false
                    self.candidate = ""
                    self.carriedCommand = ""
                    self.endpoint.reset()
                    self.pending?.cancel()
                    self.status = "No command heard. Say the wake phrase again."
                    self.showOverlay?()
                    self.restartSpeech()
                }
            }
            heard = text
            if command != candidate {
                endpoint.textChanged(at: ProcessInfo.processInfo.systemUptime)
            }
            candidate = command
            status = command.isEmpty ? "Yes? Say a command." : "Listening..."
            showOverlay?()
            if !command.isEmpty && (changed || final) {
                scheduleEndpoint()
                if final {
                    carriedCommand = command
                    restartSpeech()
                }
            } else if final {
                restartSpeech()
            }
        } else if final {
            restartSpeech()
        }
    }

    private func scheduleEndpoint() {
        pending?.cancel()
        pending = Task { [weak self] in
            while let self, self.listening, !self.busy, !self.holding, !self.released {
                let remaining = self.endpoint.remaining(
                    at: ProcessInfo.processInfo.systemUptime,
                    extraQuiet: TextInputPolicy.isDictatingText(self.candidate) ? 0.8 : 0
                )
                if remaining <= 0 {
                    self.activity.add(stage: "Speech", message: "Command ended after a quiet gap and stable transcript.")
                    self.submit()
                    return
                }
                do { try await Task.sleep(for: .seconds(min(remaining, 0.1))) } catch { return }
            }
        }
    }

    private func scheduleSubmit(after seconds: Double) {
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.submit()
        }
    }

    private func submit() {
        guard listening, !busy else { return }
        pending?.cancel()
        armTimeout?.cancel()
        armed = false
        released = false
        holding = false
        let command = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate = ""
        carriedCommand = ""
        endpoint.reset()
        guard !command.isEmpty else {
            status = "No command heard. Try again."
            showOverlay?()
            restartSpeech()
            return
        }
        beginCommand(command, source: "Voice")
    }

    private func beginCommand(
        _ text: String, source: String, explicitSkill: SavedSkill? = nil, executeActions: Bool = true
    ) {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, command.count <= 1500 else {
            problem = "Enter a command of 1–1500 characters."
            return
        }
        pending?.cancel()
        armTimeout?.cancel()
        armed = false
        candidate = ""
        carriedCommand = ""
        endpoint.reset()
        released = false
        holding = false
        speech.stop()
        resetOverlay()
        heard = command
        busy = true
        status = executeActions ? "Choosing an action..." : "Inspecting. No actions will run."
        showOverlay?()
        let id = UUID()
        operationID = id
        activeRunID = id
        let catalog = apps
        let savedSkills = skills
        let modelName = model
        let trace = activity.sink(runID: id)
        let includePayloads = activity.captureDetails
        activity.add(runID: id, stage: "Command", message: "\(source) command received\(executeActions ? "" : " (inspect only)").", details: command)
        operation = Task {
            var executionStarted = false
            var completedSteps = 0
            var failureStage = "Routing"
            do {
                let skill: SavedSkill?
                if let explicitSkill {
                    skill = explicitSkill
                    decisionSource = "Manual selection"
                    activity.add(
                        runID: id, stage: "Skill decision", message: "Manual skill: \(explicitSkill.name)",
                        decision: .manual(explicitSkill)
                    )
                } else {
                    status = "Choosing a skill locally..."
                    activity.add(runID: id, stage: "Route", message: "Offering \(savedSkills.filter(\.enabled).count) enabled skills to the local decision model.")
                    let result = try await client.decideSkill(
                        command: command, skills: savedSkills, model: modelName,
                        trace: trace, includePayloads: includePayloads
                    )
                    try Task.checkCancellation()
                    guard operationID == id else { return }
                    decisionSource = "d3 skill decision + verification"
                    decisionMS = result.milliseconds
                    confidence = result.evidence != nil && (0...100).contains(result.decision.confidencePercent)
                        ? Double(result.decision.confidencePercent) / 100 : nil
                    let audit = DecisionAudit.skill(result, skills: savedSkills)
                    picked = audit.selectedTool
                    activity.add(
                        runID: id, stage: "Skill decision",
                        level: audit.passedConfidenceGate == false ? .warning : .info,
                        message: result.decision.skillID.isEmpty ? audit.selectedTool : "Selected skill: \(audit.selectedTool)",
                        milliseconds: result.milliseconds, decision: audit
                    )
                    failureStage = "Skill policy"
                    skill = try result.decision.approvedSkill(in: savedSkills)
                }
                if let skill {
                    guard skill.enabled else { throw JevError.invalidDecision("This skill is disabled.") }
                    try SkillRules.validateTargets(skill, apps: catalog)
                    picked = skill.name
                    var input: String?
                    var draftTarget: ClaudeTarget?
                    if skill.textInput != nil {
                        failureStage = "Text cleanup"
                        var inputCommand = command
                        if let draftStep = skill.steps.first(where: { $0.kind == .claudeDraft }),
                           let defaultTarget = ClaudeTarget(rawValue: draftStep.target) {
                            let resolved = ClaudeTarget.resolve(command: command, defaultTarget: defaultTarget)
                            draftTarget = resolved.target
                            inputCommand = resolved.command
                        }
                        status = "Cleaning spoken text locally..."
                        activity.add(runID: id, stage: "Cleanup", message: "Qwen is extracting text only; destination is fixed by the approved skill and explicit prefix.")
                        let cleanup = try await client.cleanText(
                            command: inputCommand, skill: skill, trace: trace, includePayloads: includePayloads
                        )
                        try Task.checkCancellation()
                        guard operationID == id else { return }
                        input = cleanup.text
                        cleanedText = cleanup.text
                        cleanupMS = cleanup.milliseconds
                        activity.add(
                            runID: id, stage: "Cleanup", message: "Cleaned text passed preservation checks.",
                            milliseconds: cleanup.milliseconds, details: cleanup.text
                        )
                        for step in skill.steps {
                            if step.kind == .searchWebsite {
                                _ = try TextInputPolicy.searchURL(step: step, text: cleanup.text)
                            } else if step.kind == .claudeDraft {
                                guard let draftTarget else { throw JevError.invalidDecision("Claude target is missing.") }
                                _ = try draftTarget.draftURL(text: cleanup.text)
                                if draftTarget != .website,
                                   NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") == nil {
                                    throw JevError.invalidDecision("Claude Desktop is not installed. No fallback target was opened.")
                                }
                            }
                        }
                        showOverlay?()
                    }
                    activity.add(
                        runID: id, stage: "Policy",
                        message: "Skill “\(skill.name)” passed ID, enabled-state, and target validation. Tools: \(skill.steps.map { $0.kind.title }.joined(separator: ", "))."
                    )
                    failureStage = "Preflight"
                    if skill.steps.contains(where: { $0.kind == .runShortcut }) {
                        activity.add(runID: id, stage: "Preflight", message: "Checking saved Shortcut names before running any steps.")
                        let available = try await ShortcutService.list()
                        for step in skill.steps where step.kind == .runShortcut {
                            guard available.filter({ $0 == step.target }).count == 1 else {
                                throw JevError.invalidDecision("A saved Shortcut is missing or its name is ambiguous. Refresh Shortcuts and edit the skill. No steps ran.")
                            }
                        }
                    }
                    try Task.checkCancellation()
                    guard operationID == id else { return }
                    if executeActions {
                        for (index, step) in skill.steps.enumerated() {
                            try Task.checkCancellation()
                            guard operationID == id else { return }
                            status = "\(skill.name): step \(index + 1) of \(skill.steps.count)"
                            activity.add(runID: id, stage: "Step", message: "Starting step \(index + 1): \(step.kind.title).", details: step.target)
                            showOverlay?()
                            executionStarted = true
                            failureStage = "Execution"
                            try await execute(step, apps: catalog, text: input, draftTarget: draftTarget)
                            completedSteps += 1
                            activity.add(runID: id, stage: "Step", message: "Step \(index + 1) completed. \(completionNote(for: step, draftTarget: draftTarget))")
                        }
                    }
                    if skill.steps.contains(where: { $0.kind == .claudeDraft }), executeActions {
                        status = draftTarget == .website
                            ? "Claude website opened with the draft prefilled. Review it; nothing sent."
                            : "Claude draft link opened. Review in Claude. Nothing sent."
                    }
                } else {
                    failureStage = "Built-in routing"
                    decisionSource = "d3 decision + verification"
                    status = "Deciding locally..."
                    activity.add(runID: id, stage: "Route", message: "No skill selected. Checking built-in app/search intent.")
                    let result = try await client.decide(
                        command: command, apps: catalog, model: modelName,
                        trace: trace, includePayloads: includePayloads
                    )
                    try Task.checkCancellation()
                    guard operationID == id else { return }
                    confidence = (0...100).contains(result.decision.confidencePercent) ? result.decision.confidence : nil
                    decisionMS = (decisionMS ?? 0) + result.milliseconds
                    picked = decisionLabel(result.decision, apps: catalog)
                    let audit = DecisionAudit.builtIn(result, apps: catalog)
                    activity.add(
                        runID: id, stage: "Decision",
                        level: audit.passedConfidenceGate == false ? .warning : .info,
                        message: "Selected action: \(audit.selectedTool)",
                        milliseconds: result.milliseconds, decision: audit
                    )
                    failureStage = "Built-in policy"
                    let action = try CommandPolicy.approve(result.decision, command: command, apps: catalog)
                    activity.add(runID: id, stage: "Policy", message: "Built-in action passed allowlist validation.")
                    if executeActions {
                        executionStarted = true
                        try await execute(action)
                        completedSteps = 1
                    }
                }
                try Task.checkCancellation()
                guard operationID == id else { return }
                if !executeActions { status = "Preview only. Nothing ran." }
                else if skill?.steps.contains(where: { $0.kind == .claudeDraft }) != true { status = "Steps completed" }
                activity.add(
                    runID: id, stage: "Run",
                    message: executeActions
                        ? "Completed \(completedSteps) steps. No screen or app-specific outcome verification was performed."
                        : "Inspection completed. No actions executed."
                )
                busy = false
                activeRunID = nil
                showOverlay?()
                if listening { restartSpeech() }
            } catch is CancellationError {
                return
            } catch {
                guard operationID == id else { return }
                busy = false
                activeRunID = nil
                problem = error.localizedDescription
                status = executionStarted ? "Execution stopped after \(completedSteps) completed steps" : "Nothing ran"
                let publicReason: String
                if case JevError.invalidDecision(let reason) = error {
                    publicReason = reason
                } else if error is DecodingError {
                    publicReason = "The local model returned malformed data. No valid decision or text input was available."
                } else if let network = error as? URLError {
                    publicReason = "Local Ollama request failed: \(network.localizedDescription)"
                } else {
                    publicReason = "A runtime or preflight operation failed. API status is visible above; enable detailed capture before retrying for the full error."
                }
                activity.add(
                    runID: id, stage: failureStage, level: .error,
                    message: "\(publicReason) \(executionStarted ? "\(completedSteps) steps completed; started actions may have side effects." : "No actions executed.")",
                    details: error.localizedDescription
                )
                showOverlay?()
                if listening { restartSpeech() }
            }
        }
    }

    private func execute(_ step: SkillStep, apps: [InstalledApp], text: String?, draftTarget: ClaudeTarget?) async throws {
        switch step.kind {
        case .openApp:
            guard let app = apps.first(where: { $0.id == step.target }) else {
                throw JevError.runtime("The saved app is unavailable. Refresh apps and edit the skill.")
            }
            try await execute(.openApp(app))
        case .openWebsite:
            let url = try SkillRules.websiteURL(step.target)
            guard NSWorkspace.shared.open(url) else {
                throw JevError.runtime("macOS could not open the saved website.")
            }
        case .runShortcut:
            try await ShortcutService.run(name: step.target)
        case .searchWebsite:
            guard let text else { throw JevError.invalidDecision("No query was supplied. Nothing searched.") }
            let url = try TextInputPolicy.searchURL(step: step, text: text)
            guard NSWorkspace.shared.open(url) else { throw JevError.runtime("Could not open the saved search destination.") }
        case .claudeDraft:
            guard let text, let draftTarget else { throw JevError.invalidDecision("No Claude prompt or target was supplied.") }
            let url = try draftTarget.draftURL(text: text)
            if draftTarget == .website {
                guard NSWorkspace.shared.open(url) else { throw JevError.runtime("The Claude website could not open.") }
            } else {
                guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else {
                    throw JevError.runtime("Claude Desktop is unavailable. No other target opened.")
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration) { _, error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume() }
                    }
                }
            }
        }
    }

    private func completionNote(for step: SkillStep, draftTarget: ClaudeTarget?) -> String {
        switch step.kind {
        case .openApp: return "macOS accepted the app launch/activation."
        case .openWebsite: return "URL handed to the browser; page contents are not verified."
        case .runShortcut: return "Shortcuts returned exit status 0; its application-specific outcome is not verified."
        case .searchWebsite: return "Encoded query handed to the browser; search results are not verified."
        case .claudeDraft:
            return draftTarget == .website
                ? "Prefilled Claude link handed to browser; composer contents are not verified. Nothing submitted."
                : "Draft link handed to Claude Desktop; composer contents are not verified. Nothing submitted."
        }
    }

    private func execute(_ action: ApprovedAction) async throws {
        switch action {
        case .openApp(let app):
            let url = URL(fileURLWithPath: app.path)
            guard FileManager.default.fileExists(atPath: app.path),
                  let bundle = Bundle(url: url),
                  (bundle.bundleIdentifier ?? app.path) == app.id else {
                throw JevError.runtime("That app has moved. Refresh the app list and try again.")
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
        case .searchGoogle(let query):
            guard NSWorkspace.shared.open(CommandPolicy.googleURL(query: query)) else {
                throw JevError.runtime("Could not open your default browser. Check the default browser in System Settings.")
            }
        }
    }

    private func decisionLabel(_ decision: ModelDecision, apps: [InstalledApp]) -> String {
        switch decision.action {
        case .openApp: return "Open \(apps.first(where: { $0.id == decision.appID })?.name ?? "unknown app")"
        case .searchGoogle: return "Google: \(decision.query)"
        case .none: return "No supported action"
        }
    }

    private func resetOverlay() {
        heard = ""
        picked = ""
        cleanedText = ""
        cleanupMS = nil
        confidence = nil
        decisionMS = nil
        decisionSource = "Local model"
        problem = nil
    }

    private func fail(_ message: String) {
        pause()
        problem = message
        status = "Setup needs attention"
        activity.add(stage: "Setup", level: .error, message: "Voice setup needs attention.", details: message)
        showOverlay?()
    }
}
