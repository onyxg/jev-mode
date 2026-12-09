import AppKit
import SwiftUI
import Combine

@main
struct JevMain {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = VoiceController()
    private var statusItem: NSStatusItem!
    private var settings: NSWindow?
    private var panel: NSPanel?
    private var overlayTimer: Task<Void, Never>?
    private var subscription: AnyCancellable?
    private let toggleItem = NSMenuItem(title: "Enable listening", action: #selector(toggle), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Jev")
        statusItem.button?.title = " Jev"
        let menu = NSMenu()
        menu.delegate = self
        let settingsItem = NSMenuItem(title: "Open Jev...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Jev", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
        controller.showOverlay = { [weak self] in self?.showOverlay() }
        controller.dismissOverlay = { [weak self] in
            self?.overlayTimer?.cancel()
            self?.panel?.orderOut(nil)
        }
        subscription = controller.$listening.sink { [weak self] listening in
            self?.statusItem.button?.contentTintColor = listening ? .controlAccentColor : nil
            self?.statusItem.button?.toolTip = listening ? "Jev is listening locally" : "Jev: microphone off"
        }
        openSettings()
        #if DEBUG
        if let directory = ProcessInfo.processInfo.environment["JEV_UI_PREVIEW_DIRECTORY"] {
            Task { await capturePreviews(to: URL(fileURLWithPath: directory, isDirectory: true)) }
        }
        #endif
    }

    func menuWillOpen(_ menu: NSMenu) {
        toggleItem.title = controller.busy ? "Cancel remaining steps" : (controller.listening || controller.starting ? "Pause listening" : "Enable listening")
    }

    @objc private func toggle() {
        if controller.listening || controller.starting || controller.busy { controller.pause() }
        else { controller.enable() }
    }

    @objc private func openSettings() {
        if settings == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "Jev"
            window.contentView = NSHostingView(rootView: JevWindowView(controller: controller))
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 820, height: 760))
            window.minSize = NSSize(width: 770, height: 680)
            window.center()
            settings = window
        }
        settings?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private func showOverlay() {
        overlayTimer?.cancel()
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 280),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.contentView = NSHostingView(rootView: OverlayView(controller: controller))
            self.panel = panel
        }
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel?.setFrameOrigin(NSPoint(x: frame.midX - 220, y: frame.minY + 36))
        }
        panel?.orderFrontRegardless()
        guard !controller.busy, !controller.holding else { return }
        overlayTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.panel?.orderOut(nil)
        }
    }

    @objc private func quitApp() {
        controller.shutdown()
        controller.hotkey.stop()
        NSApplication.shared.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
        controller.hotkey.stop()
    }

    #if DEBUG
    private func capturePreviews(to directory: URL) async {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if ProcessInfo.processInfo.environment["JEV_UI_TEST_OLLAMA_LIFECYCLE"] == "1" {
                await controller.runtime.refresh()
                guard !controller.runtime.isRunning, !controller.runtime.isOwned else {
                    throw NSError(domain: "PreviewExistingOllama", code: 1)
                }
                controller.startOllama()
                for _ in 0..<600 where controller.starting {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard controller.runtime.isRunning, controller.runtime.isOwned,
                      !controller.starting, controller.problem == nil, !controller.listening else {
                    throw NSError(domain: "PreviewStartOllama", code: 1)
                }
                try captureWindow(to: directory.appendingPathComponent("ollama-running.png"))
                controller.stopOllama()
                for _ in 0..<100 where controller.starting {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard !controller.runtime.isRunning, !controller.runtime.isOwned,
                      !controller.starting, controller.problem == nil, !controller.listening else {
                    throw NSError(domain: "PreviewStopOllama", code: 1)
                }
                print("Verified app Start/Stop controls, model warm-up, and microphone staying off.")
            }
            if ProcessInfo.processInfo.environment["JEV_UI_TEST_DECISION_LOGS"] == "1" {
                controller.startOllama()
                for _ in 0..<600 where controller.starting {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard !controller.starting, controller.problem == nil else {
                    throw NSError(domain: "PreviewDecisionSetup", code: 1)
                }
                for command in ["Claude explain database indexes", "what is the weather tomorrow"] {
                    controller.inspectCommand(command)
                    for _ in 0..<300 where controller.busy {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    guard !controller.busy else { throw NSError(domain: "PreviewDecisionTimeout", code: 1) }
                }
                let audits = controller.activity.events.compactMap(\.decision)
                guard audits.contains(where: {
                    $0.selectedID == "7B5D9494-2486-4D47-B273-FD2E5E49B002"
                        && $0.choiceProbability != nil && $0.verificationProbability != nil
                        && $0.requiredConfidencePercent != nil
                }), audits.contains(where: {
                    $0.selectedID == nil && $0.choiceProbability != nil && !$0.alternatives.isEmpty
                }), !controller.activity.captureDetails,
                    controller.activity.events.allSatisfy({ $0.details == nil }) else {
                    throw NSError(domain: "PreviewDecisionEvidence", code: 1)
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(controller.activity.events).write(to: directory.appendingPathComponent("decision-metadata.json"))
                print("Verified live skill and no-match evidence without payload capture or action execution.")
            }
            for (tab, name) in ["voice", "skills", "activity"].enumerated() {
                controller.selectedTab = tab
                if tab == 2 {
                    controller.inspectCommand("open Chrome")
                    for _ in 0..<40 where controller.busy {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    guard !controller.busy else { throw NSError(domain: "Preview", code: 1) }
                }
                try await Task.sleep(for: .milliseconds(400))
                try captureWindow(to: directory.appendingPathComponent("\(name).png"))
            }
            if ProcessInfo.processInfo.environment["JEV_UI_TEST_DECISION_LOGS"] == "1",
               var skill = controller.skills.first {
                skill.minimumConfidencePercent = 72
                settings?.contentView = NSHostingView(rootView: SkillsView.previewEditor(controller: controller, skill: skill))
                settings?.setContentSize(NSSize(width: 620, height: 680))
                try await Task.sleep(for: .milliseconds(400))
                try captureWindow(to: directory.appendingPathComponent("skill-threshold-editor.png"))
            }
            print("Captured Jev's own views only; no desktop capture, microphone use, or actions.")
            NSApplication.shared.terminate(nil)
        } catch {
            fputs("UI preview failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private func captureWindow(to url: URL) throws {
        guard let view = settings?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw NSError(domain: "Preview", code: 2)
        }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "Preview", code: 3)
        }
        try png.write(to: url)
    }
    #endif
}
