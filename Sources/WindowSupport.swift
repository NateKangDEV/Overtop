import AppKit
import ApplicationServices

// MARK: - Window list

/// A snapshot of one window from the window server (CGWindowList).
struct WindowInfo {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    let bounds: CGRect   // global coordinates, origin at the top-left of the primary display
    let layer: Int
    let alpha: Double

    var displayName: String { title.isEmpty ? appName : "\(appName) - \(title)" }

    var isPinnable: Bool {
        layer == 0
            && alpha > 0.05
            && bounds.width >= 60
            && bounds.height >= 40
            && pid != ProcessInfo.processInfo.processIdentifier
    }

    init?(_ d: [String: Any]) {
        guard let number = d[kCGWindowNumber as String] as? Int,
              let owner = d[kCGWindowOwnerPID as String] as? Int,
              let boundsDict = d[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
        else { return nil }

        id = CGWindowID(number)
        pid = pid_t(owner)
        appName = d[kCGWindowOwnerName as String] as? String ?? "Unknown"
        title = d[kCGWindowName as String] as? String ?? ""
        bounds = rect
        layer = d[kCGWindowLayer as String] as? Int ?? 0
        alpha = d[kCGWindowAlpha as String] as? Double ?? 1
    }

    /// Windows on the current Space(s), ordered front to back.
    static func onScreenWindows() -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { WindowInfo($0) }
    }

    /// One window by ID, whether or not it is on screen. Nil if it no longer exists.
    static func info(for id: CGWindowID) -> WindowInfo? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] else {
            return nil
        }
        return list.compactMap { WindowInfo($0) }.first { $0.id == id }
    }
}

// MARK: - Geometry

@MainActor
enum Geometry {
    /// Converts a CGWindowList rect (top-left origin) to an AppKit rect (bottom-left origin).
    static func cocoaRect(fromCG r: CGRect) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.origin.x,
                      y: primaryHeight - r.origin.y - r.height,
                      width: r.width,
                      height: r.height)
    }
}

// MARK: - Bringing the original window forward

// Widely used private call that maps an Accessibility window element to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement,
                                   _ identifier: UnsafeMutablePointer<CGWindowID>) -> AXError

@MainActor
enum WindowRaiser {
    static func raise(windowID: CGWindowID, pid: pid_t) {
        let app = NSRunningApplication(processIdentifier: pid)

        if AXIsProcessTrusted() {
            let axApp = AXUIElementCreateApplication(pid)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
               let windows = value as? [AXUIElement] {
                for window in windows {
                    var wid: CGWindowID = 0
                    if _AXUIElementGetWindow(window, &wid) == .success, wid == windowID {
                        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                        break
                    }
                }
            }
            AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            return
        }

        // Without Accessibility: bring the app forward. Its front window may not be the pinned one.
        if let url = app?.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
        } else if #available(macOS 14.0, *) {
            app?.activate()
        } else {
            app?.activate(options: [.activateIgnoringOtherApps])
        }
    }
}

// MARK: - Permissions

@MainActor
enum Permissions {
    static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static func requestScreenRecording() {
        // Shows the system prompt the first time only. After that, open System Settings.
        if !CGRequestScreenCaptureAccess() {
            openPrivacyPane("Privacy_ScreenCapture")
        }
    }

    static func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            openPrivacyPane("Privacy_Accessibility")
        }
    }

    private static func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
