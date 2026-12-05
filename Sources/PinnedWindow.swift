import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

enum OvertopError: LocalizedError {
    case windowNotFound

    var errorDescription: String? {
        switch self {
        case .windowNotFound:
            return "The window could not be found by ScreenCaptureKit."
        }
    }
}

/// One pinned window: a live ScreenCaptureKit mirror shown in a floating panel
/// that sits exactly over the original window whenever the original is covered.
@MainActor
final class PinnedWindow: NSObject {
    let windowID: CGWindowID
    let pid: pid_t
    let appName: String
    private(set) var title: String

    var displayName: String { title.isEmpty ? appName : "\(appName) - \(title)" }

    var opacity: CGFloat = 1 {
        didSet { panel.alphaValue = opacity }
    }

    var clickThrough = false {
        didSet { panel.ignoresMouseEvents = clickThrough }
    }

    weak var manager: PinManager?

    private let panel: OverlayPanel
    private let captureView: CaptureView
    private let receiver = FrameReceiver()
    private let frameQueue = DispatchQueue(label: "overtop.frames", qos: .userInteractive)
    private var stream: SCStream?

    private var lastBounds: CGRect
    private var lastCaptureSize: CGSize
    private var isShown = false
    private var lastOnScreenAt = Date.distantPast
    private var followingAcrossSpaces = false
    private var suppressUntil = Date.distantPast

    init(info: WindowInfo, manager: PinManager) {
        windowID = info.id
        pid = info.pid
        appName = info.appName
        title = info.title
        lastBounds = info.bounds
        lastCaptureSize = info.bounds.size
        self.manager = manager

        captureView = CaptureView(frame: NSRect(origin: .zero, size: info.bounds.size))
        panel = OverlayPanel.make(frame: Geometry.cocoaRect(fromCG: info.bounds))
        super.init()

        panel.contentView = captureView
        receiver.layer = captureView.imageLayer
        captureView.onClick = { [weak self] in self?.focusOriginal() }
        captureView.menuProvider = { [weak self] in self?.makeMenu() }
        receiver.onStop = { [weak self] _ in
            guard let self else { return }
            self.manager?.unpin(self)
        }
    }

    // MARK: - Capture

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            throw OvertopError.windowNotFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = Self.makeConfiguration(size: lastBounds.size, scale: scaleFactor(for: lastBounds))
        let stream = SCStream(filter: filter, configuration: config, delegate: receiver)
        try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: frameQueue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() {
        panel.orderOut(nil)
        panel.close()
        if let stream {
            Task { try? await stream.stopCapture() }
        }
        stream = nil
    }

    private static func makeConfiguration(size: CGSize, scale: CGFloat) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = max(1, Int(size.width * scale))
        config.height = max(1, Int(size.height * scale))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 5
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        if #available(macOS 14.0, *) {
            config.ignoreShadowsSingleWindow = true
        }
        return config
    }

    private func scaleFactor(for cgBounds: CGRect) -> CGFloat {
        let rect = Geometry.cocoaRect(fromCG: cgBounds)
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? NSScreen.main
        return screen?.backingScaleFactor ?? 2
    }

    // MARK: - Tracking

    /// Called by the manager on every tick. Returns false once the window no longer exists.
    func update(onScreen: [WindowInfo], now: Date, lastSpaceChange: Date) -> Bool {
        let onScreenIndex = onScreen.firstIndex(where: { $0.id == windowID })
        let info: WindowInfo
        if let i = onScreenIndex {
            info = onScreen[i]
        } else if let offScreen = WindowInfo.info(for: windowID) {
            info = offScreen
        } else {
            return false // window closed or app quit
        }

        if !info.title.isEmpty { title = info.title }
        if info.bounds != lastBounds { applyBounds(info.bounds) }

        let appHidden = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
        let shouldShow: Bool

        if appHidden || now < suppressUntil {
            shouldShow = false
        } else if let i = onScreenIndex {
            // Original is on this Space: show the mirror only where something covers it,
            // so clicks go straight to the real window when nothing is in the way.
            lastOnScreenAt = now
            followingAcrossSpaces = false
            shouldShow = isCovered(bounds: info.bounds, by: onScreen[..<i])
        } else {
            // Original left the screen. If that happened because the user switched Spaces
            // (including into a full-screen app), keep the mirror visible there.
            // If it happened for another reason (minimized, closed into the background),
            // hide the mirror until the original returns.
            if !followingAcrossSpaces,
               now.timeIntervalSince(lastOnScreenAt) < 1.5,
               now.timeIntervalSince(lastSpaceChange) < 1.5 {
                followingAcrossSpaces = true
            }
            shouldShow = followingAcrossSpaces
        }

        setShown(shouldShow)
        return true
    }

    private func isCovered(bounds: CGRect, by windowsAbove: ArraySlice<WindowInfo>) -> Bool {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for w in windowsAbove where w.layer == 0 && w.pid != ownPID && w.alpha > 0.05 {
            let overlap = w.bounds.intersection(bounds)
            if !overlap.isNull, overlap.width > 2, overlap.height > 2 {
                return true
            }
        }
        return false
    }

    private func applyBounds(_ bounds: CGRect) {
        lastBounds = bounds
        panel.setFrame(Geometry.cocoaRect(fromCG: bounds), display: false)
        if bounds.size != lastCaptureSize, let stream {
            lastCaptureSize = bounds.size
            let config = Self.makeConfiguration(size: bounds.size, scale: scaleFactor(for: bounds))
            Task { try? await stream.updateConfiguration(config) }
        }
    }

    private func setShown(_ show: Bool) {
        guard show != isShown else { return }
        isShown = show
        if show {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    // MARK: - Interaction

    func focusOriginal() {
        suppressUntil = Date().addingTimeInterval(0.6)
        setShown(false)
        WindowRaiser.raise(windowID: windowID, pid: pid)
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()

        let focus = NSMenuItem(title: "Focus Original Window",
                               action: #selector(focusAction), keyEquivalent: "")
        focus.target = self
        menu.addItem(focus)

        let opacityItem = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for value in [1.0, 0.9, 0.75, 0.5, 0.3] {
            let item = NSMenuItem(title: "\(Int(value * 100))%",
                                  action: #selector(setOpacityAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: value)
            item.state = abs(opacity - CGFloat(value)) < 0.01 ? .on : .off
            opacityMenu.addItem(item)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        let through = NSMenuItem(title: "Click-Through",
                                 action: #selector(toggleClickThrough), keyEquivalent: "")
        through.target = self
        through.state = clickThrough ? .on : .off
        through.toolTip = "Mouse clicks pass through the mirror. Manage it from the menu bar while on."
        menu.addItem(through)

        menu.addItem(.separator())

        let unpin = NSMenuItem(title: "Unpin", action: #selector(unpinAction), keyEquivalent: "")
        unpin.target = self
        menu.addItem(unpin)

        return menu
    }

    @objc private func focusAction() { focusOriginal() }

    @objc private func setOpacityAction(_ sender: NSMenuItem) {
        guard let number = sender.representedObject as? NSNumber else { return }
        opacity = CGFloat(number.doubleValue)
    }

    @objc private func toggleClickThrough() { clickThrough.toggle() }

    @objc private func unpinAction() { manager?.unpin(self) }
}

// MARK: - Overlay panel

final class OverlayPanel: NSPanel {
    static func make(frame: NSRect) -> OverlayPanel {
        let panel = OverlayPanel(contentRect: frame,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.animationBehavior = .none
        return panel
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Capture view

final class CaptureView: NSView {
    let imageLayer = CALayer()
    var onClick: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        // Layer-hosting: AppKit leaves the layer's contents alone.
        layer = imageLayer
        wantsLayer = true
        toolTip = "Pinned by Overtop - click to use the real window, right-click for options"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?()
    }
}

// MARK: - Frame receiver (runs off the main thread)

final class FrameReceiver: NSObject, SCStreamOutput, SCStreamDelegate {
    weak var layer: CALayer?
    var onStop: (@MainActor (Error) -> Void)?

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: statusRaw) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue()
        else { return }

        DispatchQueue.main.async { [weak self] in
            self?.layer?.contents = surface
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let handler = onStop
        Task { @MainActor in handler?(error) }
    }
}
