#if os(macOS)
import AppKit
import TVCore

/// Hold ⌘Q to Quit (#6078), off unless switched on in Settings: as in Chrome, a quick ⌘Q only says to hold it, and
/// holding it for a moment quits. Quit chosen with the pointer, from the Dock or at log out quits at once.
@MainActor enum MacHoldToQuit {
    static let key = "macHoldToQuit"
    private static let hold: TimeInterval = 1
    private static var timer: Timer?
    private static var monitor: Any?
    private static var hint: NSPanel?
    private static var hideTask: Task<Void, Never>?

    static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? L10n.text("Yingxia")
    }

    static func quit() {
        guard UserDefaults.standard.bool(forKey: key), let event = NSApp.currentEvent, event.type == .keyDown else {
            NSApp.terminate(nil)
            return
        }
        // The key repeats while it is held: the first press counts.
        guard timer == nil else { return }
        showHint()
        // Letting go of Q or ⌘ first takes it back.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .flagsChanged]) { event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated {
                // 12 is Q's key code.
                if (event.type == .keyUp && event.keyCode == 12) || (event.type == .flagsChanged && !event.modifierFlags.contains(.command)) {
                    cancel()
                }
            }
            return event
        }
        timer = Timer.scheduledTimer(withTimeInterval: hold, repeats: false) { _ in
            MainActor.assumeIsolated {
                reset()
                NSApp.terminate(nil)
            }
        }
    }

    private static func cancel() {
        reset()
        // The hint stays a moment, so a quick press can be read.
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            hint?.orderOut(nil)
        }
    }

    private static func reset() {
        timer?.invalidate(); timer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private static func showHint() {
        hideTask?.cancel()
        let panel = hint ?? makeHint()
        hint = panel
        if let screen = NSApp.keyWindow?.screen ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        }
        panel.orderFrontRegardless()
    }

    private static func makeHint() -> NSPanel {
        let label = NSTextField(labelWithString: L10n.text("Hold ⌘Q to Quit"))
        label.font = .systemFont(ofSize: 22, weight: .semibold)
        label.alignment = .center
        let size = NSSize(width: max(300, label.intrinsicContentSize.width + 64), height: 72)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        let backing = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        backing.material = .hudWindow
        backing.state = .active
        backing.wantsLayer = true
        backing.layer?.cornerRadius = 16
        backing.layer?.masksToBounds = true
        label.frame = NSRect(x: 0, y: (size.height - label.intrinsicContentSize.height) / 2, width: size.width,
                             height: label.intrinsicContentSize.height)
        backing.addSubview(label)
        panel.contentView = backing
        return panel
    }
}
#endif
