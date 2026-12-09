import AppKit
import CoreGraphics

@MainActor
final class HoldToTalk {
    var onChange: ((Bool) -> Void)?
    private var global: Any?
    private var local: Any?
    private var pressed = false

    var hasGlobalPermission: Bool { CGPreflightListenEventAccess() }

    func requestPermission() {
        CGRequestListenEventAccess()
    }

    func start() {
        global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    func stop() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
        pressed = false
    }

    private func handle(_ event: NSEvent) {
        guard event.keyCode == 61 else { return }
        let down = CGEventSource.keyState(.combinedSessionState, key: 61)
        guard down != pressed else { return }
        pressed = down
        onChange?(down)
    }
}
