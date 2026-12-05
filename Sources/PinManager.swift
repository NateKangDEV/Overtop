import AppKit

/// Owns every pinned window and drives one shared update loop.
@MainActor
final class PinManager: NSObject {
    private(set) var pins: [PinnedWindow] = []
    var onChange: (() -> Void)?

    private var timer: Timer?
    private var lastSpaceChange = Date.distantPast

    override init() {
        super.init()
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(activeSpaceChanged(_:)),
                       name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(appActivated(_:)),
                       name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func isPinned(_ id: CGWindowID) -> Bool {
        pins.contains { $0.windowID == id }
    }

    func togglePin(windowID: CGWindowID) {
        if let existing = pins.first(where: { $0.windowID == windowID }) {
            unpin(existing)
        } else {
            pin(windowID: windowID)
        }
    }

    /// Pins (or unpins) the frontmost window of the frontmost app.
    func toggleFrontmostWindow() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ownPID else {
            NSSound.beep()
            return
        }
        // The on-screen list is ordered front to back, so the first match is the front window.
        guard let target = WindowInfo.onScreenWindows()
            .first(where: { $0.pid == app.processIdentifier && $0.isPinnable }) else {
            NSSound.beep()
            return
        }
        togglePin(windowID: target.id)
    }

    func pin(windowID: CGWindowID) {
        guard !isPinned(windowID) else { return }
        guard Permissions.hasScreenRecording else {
            Permissions.requestScreenRecording()
            return
        }
        guard let info = WindowInfo.info(for: windowID) else {
            NSSound.beep()
            return
        }

        let pin = PinnedWindow(info: info, manager: self)
        pins.append(pin)
        startTimerIfNeeded()
        onChange?()

        Task {
            do {
                try await pin.start()
            } catch {
                self.unpin(pin)
                self.presentError(error)
            }
        }
    }

    func unpin(_ pin: PinnedWindow) {
        guard let index = pins.firstIndex(where: { $0 === pin }) else { return }
        pins.remove(at: index)
        pin.stop()
        if pins.isEmpty { stopTimer() }
        onChange?()
    }

    func unpinAll() {
        let current = pins
        pins.removeAll()
        current.forEach { $0.stop() }
        stopTimer()
        onChange?()
    }

    // MARK: - Update loop

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 20.0, target: self,
                      selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func tick() {
        guard !pins.isEmpty else { return }
        let onScreen = WindowInfo.onScreenWindows()
        let now = Date()
        for pin in pins {
            let alive = pin.update(onScreen: onScreen, now: now, lastSpaceChange: lastSpaceChange)
            if !alive { unpin(pin) }
        }
    }

    @objc private func activeSpaceChanged(_ note: Notification) {
        lastSpaceChange = Date()
        tick()
    }

    @objc private func appActivated(_ note: Notification) {
        tick()
    }

    private func presentError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Couldn't pin that window"
        alert.informativeText = error.localizedDescription
            + "\n\nCheck that Overtop is allowed under System Settings > Privacy & Security > Screen & System Audio Recording, then relaunch Overtop."
        alert.runModal()
    }
}
