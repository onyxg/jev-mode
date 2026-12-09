import SwiftUI
import JevCore

// A compact native instrument, not a chat window: speech first, action second,
// measured decision timing last. System materials and type follow Mac appearance.
struct OverlayView: View {
    @ObservedObject var controller: VoiceController

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: controller.problem == nil ? "waveform" : "exclamationmark.triangle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(controller.problem == nil ? Color.accentColor : .orange)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(controller.status).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 8)
                    if controller.busy { ProgressView().controlSize(.small) }
                }
                if !controller.heard.isEmpty {
                    Text(controller.heard).font(.system(size: 16, weight: .medium))
                        .lineLimit(2)
                }
                if !controller.picked.isEmpty {
                    Text(controller.picked).font(.system(size: 13))
                        .foregroundStyle(.secondary).lineLimit(2)
                }
                if !controller.cleanedText.isEmpty {
                    Text("Text: \(controller.cleanedText)")
                        .font(.system(size: 13)).lineLimit(3).textSelection(.enabled)
                }
                if let problem = controller.problem {
                    Text(problem).font(.system(size: 12)).lineLimit(3)
                }
                if let confidence = controller.confidence, let time = controller.decisionMS {
                    HStack(spacing: 12) {
                        Text("\(Int((confidence * 100).rounded()))% model estimate")
                        Text("\(Int(time.rounded())) ms decision")
                    }
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                } else if let time = controller.decisionMS {
                    Text("\(controller.decisionSource) · \(Int(time.rounded())) ms routing")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
                if let time = controller.cleanupMS {
                    Text("\(Int(time.rounded())) ms local text cleanup")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .frame(width: 420, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.1), lineWidth: 1)
        }
        .padding(10)
        .accessibilityElement(children: .combine)
    }
}

struct JevWindowView: View {
    @ObservedObject var controller: VoiceController

    var body: some View {
        TabView(selection: $controller.selectedTab) {
            SettingsView(controller: controller)
                .tabItem { Label("Voice", systemImage: "waveform") }
                .tag(0)
            SkillsView(controller: controller)
                .tabItem { Label("Skills", systemImage: "bolt") }
                .tag(1)
            ActivityView(controller: controller, activity: controller.activity)
                .tabItem { Label("Activity", systemImage: "list.bullet.rectangle") }
                .tag(2)
        }
        .padding(12)
        .frame(minWidth: 740, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SettingsView: View {
    @ObservedObject var controller: VoiceController
    @State private var wake = ""
    @State private var model = ""
    @State private var locale = ""
    @State private var holdingButton = false
    @State private var quietSeconds = 0.9
    @State private var thresholdDB = -42.0

    private static var versionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "development"
        guard let build = info?["CFBundleVersion"] as? String else { return version }
        return "\(version) (build \(build))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 14) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 42)).foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Jev").font(.largeTitle.weight(.semibold))
                        Text("A voice shortcut for your Mac.").foregroundStyle(.secondary)
                        Text("Version \(Self.versionLabel)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 12) {
                    Label(controller.status, systemImage: controller.listening ? "mic.fill" : "mic.slash")
                        .font(.headline)
                    Text("Say “Jev, open Chrome” or “Jev, search Google for coffee near me”.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Button(controller.busy ? "Cancel remaining steps" : (controller.listening || controller.starting ? "Pause listening" : "Enable listening")) {
                            if controller.listening || controller.starting || controller.busy { controller.pause() }
                            else { controller.enable() }
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        Text(controller.listening ? "Microphone on" : "Microphone off")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let problem = controller.problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.callout).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
                OllamaControls(controller: controller, runtime: controller.runtime)
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    Text("Make it yours").font(.title3.weight(.semibold))
                    LabeledContent("Wake phrases") {
                        TextField("Jev, Jeff, Jeev", text: $wake).frame(width: 280)
                            .accessibilityLabel("Wake phrases, separated by commas")
                    }

                    Text("Comma-separated aliases help with spelling: macOS may hear “Jev” as “Jeff”. This is a speech-transcript wake phrase, not a trained acoustic keyword detector.")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Decision model") {
                        TextField(OllamaClient.defaultModel, text: $model).frame(width: 280)
                            .accessibilityLabel("Installed local Ollama model")
                    }
                    Text("Text skills use \(OllamaClient.cleanupModel) separately to extract your query or prompt, without paraphrasing it. The decision model chooses the skill; neither model chooses a URL.")
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Speech locale") {
                        TextField("en-US", text: $locale).frame(width: 280)
                            .accessibilityLabel("On-device speech locale")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Quiet gap before running")
                            Spacer()
                            Text("\(quietSeconds, specifier: "%.1f") s").monospacedDigit()
                        }
                        Slider(value: $quietSeconds, in: 0.5...2, step: 0.1)
                            .accessibilityLabel("Quiet gap before running, in seconds")
                        HStack {
                            Text("Microphone activity threshold")
                            Spacer()
                            Text("\(Int(thresholdDB)) dBFS").monospacedDigit()
                        }
                        Slider(value: $thresholdDB, in: -55 ... -20, step: 1)
                            .accessibilityLabel("Microphone activity threshold in dBFS")
                        HStack {
                            ProgressView(value: min(1, max(0, (controller.microphoneDB + 80) / 80)))
                                .accessibilityLabel("Live microphone volume")
                            Text(controller.listening && !controller.busy ? "\(Int(controller.microphoneDB)) dBFS" : "Mic idle")
                                .font(.caption).monospacedDigit().frame(width: 84, alignment: .trailing)
                        }
                        Text("A lower threshold hears quieter speech; a higher threshold ignores more noise. Jev also adapts to the noise floor. Start with −42 dBFS and 0.9 seconds; increase the quiet gap for longer pauses. Save to apply.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Save settings") {
                            controller.save(
                                wake: wake, model: model, locale: locale,
                                quietSeconds: quietSeconds, thresholdDB: thresholdDB
                            )
                        }
                        Spacer()
                        Button("Refresh apps") { controller.refreshApps() }
                        Text("\(controller.apps.count) apps").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Text("Hold instead of saying Jev").font(.title3.weight(.semibold))
                    Text("While listening is enabled, hold Right Option, speak, then release. No wake phrase needed. Hold-to-talk uses the same local pipeline.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Allow global shortcut") { controller.hotkey.requestPermission() }
                        Button("Hold to talk") {}
                            .buttonStyle(.bordered)
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in
                                        if !holdingButton {
                                            holdingButton = true
                                            controller.setHolding(true)
                                        }
                                    }
                                    .onEnded { _ in
                                        holdingButton = false
                                        controller.setHolding(false)
                                    }
                            )
                            .disabled(!controller.listening || controller.busy)
                    }
                    Text("The global key needs Input Monitoring permission; macOS may require reopening Jev after granting it. The on-screen button works without that permission.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Label("Local by design", systemImage: "lock.shield")
                        .font(.headline)
                    Text("Audio stays in macOS on-device speech recognition. Wake-gated or explicitly inspected command text and enabled skill examples go only to Ollama on this Mac. The local model chooses a saved skill or built-in action. No audio or command history is written to disk unless you explicitly export opted-in debug content.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Skills add approved app, website, Shortcut, text-search, and Claude-draft steps. Executing a search sends the query to its saved website. Claude drafts may reach Claude history or sync, but Jev never sends a message. Website drafts open a prefilled composer for you to review. Skills use their own minimum confidence (default 85%); built-in actions require 85%. Scores are model estimates.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(28)
        }
        .frame(minWidth: 520, idealWidth: 550, maxWidth: .infinity)
        .onAppear {
            wake = controller.wakeSetting
            model = controller.model
            locale = controller.locale
            quietSeconds = controller.quietSeconds
            thresholdDB = controller.thresholdDB
        }
    }
}

private struct OllamaControls: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject var runtime: OllamaRuntime

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Local Ollama server").font(.title3.weight(.semibold))
                Spacer()
                if runtime.isChanging { ProgressView().controlSize(.small) }
                Text(runtime.status).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Start Ollama") { controller.startOllama() }
                    .disabled(runtime.isRunning || runtime.isOwned || runtime.isChanging || controller.busy || controller.starting)
                Button("Stop Ollama") { controller.stopOllama() }
                    .disabled(!runtime.isOwned || runtime.isChanging)
                Button("Refresh status") { Task { await runtime.refresh() } }
                    .disabled(runtime.isChanging)
            }
            Text("Enable listening starts Ollama automatically if needed. Pausing keeps models warm. Stop pauses listening and stops only the server Jev started; quitting Jev stops that server too. Externally started servers are never stopped.")
                .font(.caption).foregroundStyle(.secondary)
            if let problem = runtime.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout).textSelection(.enabled)
            }
        }
        .task {
            while !Task.isCancelled {
                await runtime.refresh()
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
            }
        }
    }
}
