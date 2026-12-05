import AppKit
import Carbon.HIToolbox
import ServiceManagement

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static var shared: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        shared = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private var statusItem: NSStatusItem!
    private let pinManager = PinManager()
    private var hotKey: HotKey?
    private var iconCache: [pid_t: NSImage] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.toolTip = "Overtop - keep windows on top (Ctrl+Option+P)"
        updateStatusIcon()

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        pinManager.onChange = { [weak self] in self?.updateStatusIcon() }

        // Ctrl + Option + P toggles pinning of the frontmost window.
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_P),
                        modifiers: UInt32(controlKey | optionKey)) { [weak self] in
            self?.pinManager.toggleFrontmostWindow()
        }

        if !Permissions.hasScreenRecording {
            Permissions.requestScreenRecording()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        pinManager.unpinAll()
    }

    // MARK: - Status icon

    private func updateStatusIcon() {
        let name = pinManager.pins.isEmpty ? "pin" : "pin.fill"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Overtop")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        iconCache.removeAll()

        if !Permissions.hasScreenRecording {
            let grant = NSMenuItem(title: "Grant Screen Recording Access…",
                                   action: #selector(grantScreenRecording), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
            let note = NSMenuItem(title: "Required to mirror windows. Relaunch after granting.",
                                  action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            menu.addItem(.separator())
        }

        let front = NSMenuItem(title: "Pin / Unpin Front Window",
                               action: #selector(pinFrontWindow), keyEquivalent: "p")
        front.keyEquivalentModifierMask = [.control, .option]
        front.target = self
        menu.addItem(front)

        let pick = NSMenuItem(title: "Pin Window", action: nil, keyEquivalent: "")
        pick.submenu = buildWindowListMenu()
        menu.addItem(pick)

        if !pinManager.pins.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Pinned", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for pin in pinManager.pins {
                let item = NSMenuItem(title: Self.truncate(pin.displayName),
                                      action: nil, keyEquivalent: "")
                item.image = appIcon(for: pin.pid)
                item.submenu = pin.makeMenu()
                menu.addItem(item)
            }
            let all = NSMenuItem(title: "Unpin All", action: #selector(unpinAll), keyEquivalent: "")
            all.target = self
            menu.addItem(all)
        }

        menu.addItem(.separator())

        if !Permissions.hasAccessibility {
            let ax = NSMenuItem(title: "Enable Precise Window Focus (Accessibility)…",
                                action: #selector(grantAccessibility), keyEquivalent: "")
            ax.target = self
            menu.addItem(ax)
        }

        let login = NSMenuItem(title: "Launch at Login",
                               action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Overtop",
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func buildWindowListMenu() -> NSMenu {
        let sub = NSMenu()
        let windows = WindowInfo.onScreenWindows()
            .filter { $0.isPinnable }
            .sorted { a, b in
                let left: String = a.appName.lowercased() + "\u{0}" + a.title.lowercased()
                let right: String = b.appName.lowercased() + "\u{0}" + b.title.lowercased()
                return left < right
            }

        if windows.isEmpty {
            let none = NSMenuItem(title: "No windows found", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
            return sub
        }

        for w in windows {
            let item = NSMenuItem(title: Self.truncate(w.displayName),
                                  action: #selector(pinFromList(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: w.id)
            item.image = appIcon(for: w.pid)
            item.state = pinManager.isPinned(w.id) ? .on : .off
            sub.addItem(item)
        }
        return sub
    }

    private func appIcon(for pid: pid_t) -> NSImage? {
        if let cached = iconCache[pid] { return cached }
        guard let icon = NSRunningApplication(processIdentifier: pid)?.icon,
              let copy = icon.copy() as? NSImage else { return nil }
        copy.size = NSSize(width: 16, height: 16)
        iconCache[pid] = copy
        return copy
    }

    private static func truncate(_ s: String, max: Int = 60) -> String {
        s.count > max ? String(s.prefix(max - 1)) + "…" : s
    }

    // MARK: - Actions

    @objc private func pinFrontWindow() {
        pinManager.toggleFrontmostWindow()
    }

    @objc private func pinFromList(_ sender: NSMenuItem) {
        guard let number = sender.representedObject as? NSNumber else { return }
        pinManager.togglePin(windowID: CGWindowID(number.uint32Value))
    }

    @objc private func unpinAll() {
        pinManager.unpinAll()
    }

    @objc private func grantScreenRecording() {
        Permissions.requestScreenRecording()
    }

    @objc private func grantAccessibility() {
        Permissions.requestAccessibility()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Couldn't change the login item"
            alert.informativeText = error.localizedDescription
                + "\n\nMove Overtop.app to /Applications and try again."
            alert.runModal()
        }
    }
}
