import Cocoa
import SwiftUI

private struct ToastHUDView: View {
    let icon: String
    let message: String
    let accent: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: NSColor(calibratedWhite: 0.10, alpha: 0.90)), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.32), radius: 10, x: 0, y: 4)
        .fixedSize()
    }
}

private struct CountdownHUDView: View {
    let secondsRemaining: Int
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text("延时截图倒计时：\(secondsRemaining) 秒")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)

            Button("取消") {
                onCancel()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: NSColor(calibratedWhite: 0.10, alpha: 0.92)), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.35), radius: 12, x: 0, y: 4)
        .fixedSize()
    }
}

@MainActor
final class ScreenshotHUDController {
    private var toastPanel: NSPanel?
    private var toastHideTask: Task<Void, Never>?

    private var countdownPanel: NSPanel?

    func showToast(_ message: String, icon: String = "checkmark.circle.fill", accent: Color = .green, duration: Double = 1.8) {
        toastHideTask?.cancel()
        toastPanel?.orderOut(nil)

        let host = NSHostingView(rootView: ToastHUDView(icon: icon, message: message, accent: accent))
        let size = host.fittingSize

        let screen = screenUnderMouse()
        let frame = NSRect(
            x: round(screen.visibleFrame.midX - size.width * 0.5),
            y: round(screen.visibleFrame.minY + 76),
            width: size.width,
            height: size.height
        )

        let panel = makeHUDPanel(frame: frame, ignoresMouse: true)
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        toastPanel = panel

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1
        }

        toastHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let panel = self?.toastPanel else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    panel.animator().alphaValue = 0
                }, completionHandler: {
                    Task { @MainActor in
                        panel.orderOut(nil)
                    }
                })
            }
        }
    }

    func showCountdown(secondsRemaining: Int, onCancel: @escaping () -> Void) {
        let host = NSHostingView(rootView: CountdownHUDView(secondsRemaining: secondsRemaining, onCancel: onCancel))
        let size = host.fittingSize

        let screen = screenUnderMouse()
        let frame = NSRect(
            x: round(screen.visibleFrame.midX - size.width * 0.5),
            y: round(screen.visibleFrame.maxY - size.height - 44),
            width: size.width,
            height: size.height
        )

        if let panel = countdownPanel {
            panel.contentView = host
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
        } else {
            let panel = makeHUDPanel(frame: frame, ignoresMouse: false)
            panel.contentView = host
            panel.orderFrontRegardless()
            countdownPanel = panel
        }
    }

    func hideCountdown() {
        countdownPanel?.orderOut(nil)
        countdownPanel = nil
    }

    var countdownWindowID: CGWindowID? {
        guard let num = countdownPanel?.windowNumber, num > 0 else { return nil }
        return CGWindowID(num)
    }

    private func makeHUDPanel(frame: NSRect, ignoresMouse: Bool) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = ignoresMouse
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        return panel
    }

    private func screenUnderMouse() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens[0]
    }
}
