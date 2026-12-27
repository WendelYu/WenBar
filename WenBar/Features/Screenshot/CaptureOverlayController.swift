import Cocoa
import WenBarCore

private final class CaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Manages synchronized full-screen capture overlays across all connected displays.
@MainActor
final class CaptureOverlayController {
    private var windows: [CaptureOverlayWindow] = []
    private var backdropViews: [NSImageView] = []
    private var canvases: [CaptureCanvasView] = []
    private var previousApp: NSRunningApplication?
    private var onResult: ((CaptureCanvasResult) -> Void)?
    private var isActive = false

    var activeWindowIDs: Set<CGWindowID> {
        Set(windows.map { CGWindowID($0.windowNumber) })
    }

    func present(
        snapshots: [CapturedDisplaySnapshot],
        mode: CaptureSessionMode,
        showMagnifier: Bool,
        enableAXElementSnap: Bool,
        colorSpaceOption: ScreenshotColorSpaceOption,
        defaultRoundedShadow: Bool,
        defaultCornerRadius: CGFloat,
        onResult: @escaping (CaptureCanvasResult) -> Void
    ) {
        dismiss(restorePreviousApp: false)

        self.previousApp = NSWorkspace.shared.frontmostApplication
        self.onResult = onResult
        self.isActive = true

        let mouseLoc = NSEvent.mouseLocation
        var keyTarget: (window: CaptureOverlayWindow, canvas: CaptureCanvasView)?

        for snapshot in snapshots {
            let window = CaptureOverlayWindow(
                contentRect: snapshot.appKitFrame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.setFrame(snapshot.appKitFrame, display: false)
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
            window.backgroundColor = .clear
            window.isOpaque = true
            window.hasShadow = false
            window.hidesOnDeactivate = false
            window.ignoresMouseEvents = false
            window.acceptsMouseMovedEvents = true
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .stationary,
                .ignoresCycle
            ]

            let localBounds = NSRect(origin: .zero, size: snapshot.appKitFrame.size)
            let container = NSView(frame: localBounds)
            container.wantsLayer = true

            // Bottom layer: frozen Retina screenshot rendered upright via NSImageView (GPU cached, zero redraw).
            let backdropView = NSImageView(frame: localBounds)
            backdropView.image = NSImage(cgImage: snapshot.image, size: snapshot.appKitFrame.size)
            backdropView.imageScaling = .scaleAxesIndependently
            backdropView.imageAlignment = .alignCenter
            backdropView.autoresizingMask = [.width, .height]
            container.addSubview(backdropView)
            backdropViews.append(backdropView)

            // Top layer: transparent interactive annotation, mask, crosshair & magnifier canvas.
            let canvas = CaptureCanvasView(
                snapshot: snapshot,
                mode: mode,
                showMagnifier: showMagnifier,
                enableAXElementSnap: enableAXElementSnap,
                colorSpaceOption: colorSpaceOption,
                defaultRoundedShadow: defaultRoundedShadow,
                defaultCornerRadius: defaultCornerRadius
            )
            canvas.frame = localBounds
            canvas.autoresizingMask = [.width, .height]

            canvas.onWillBeginSelection = { [weak self, weak canvas] in
                guard let self, let activeCanvas = canvas else { return }
                for other in self.canvases where other !== activeCanvas {
                    other.resetToIdleBackground()
                }
            }

            canvas.onComplete = { [weak self] result in
                self?.finish(with: result)
            }

            container.addSubview(canvas)
            window.contentView = container
            windows.append(window)
            canvases.append(canvas)

            if snapshot.appKitFrame.contains(mouseLoc) {
                keyTarget = (window, canvas)
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        for window in windows {
            window.orderFrontRegardless()
        }
        if let target = keyTarget ?? (windows.first.flatMap { w in canvases.first.map { (w, $0) } }) {
            target.window.makeKeyAndOrderFront(nil)
            target.window.makeFirstResponder(target.canvas)
        }
        NSCursor.crosshair.set()
    }

    func dismiss(restorePreviousApp: Bool = true) {
        guard isActive || !windows.isEmpty else { return }
        isActive = false

        for canvas in canvases {
            canvas.releaseHeavyResources()
        }
        for backdrop in backdropViews {
            backdrop.image = nil
        }
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        windows.removeAll()
        backdropViews.removeAll()
        canvases.removeAll()
        NSCursor.arrow.set()

        if restorePreviousApp, let prev = previousApp, prev.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            prev.activate()
        }
        previousApp = nil
    }

    private func finish(with result: CaptureCanvasResult) {
        let handler = onResult
        onResult = nil
        let shouldRestorePrev: Bool
        switch result {
        case .copy, .copyColor, .cancel, .scrollRegion:
            shouldRestorePrev = true
        case .save, .pin, .ocr:
            shouldRestorePrev = false
        }
        dismiss(restorePreviousApp: shouldRestorePrev)
        handler?(result)
    }
}
