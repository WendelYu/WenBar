import Cocoa
import SwiftUI
import WenBarCore

private final class FloatingPinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PinImageCanvasView: NSView {
    let image: NSImage
    var onZoomDelta: ((CGFloat) -> Void)?
    var onOpacityDelta: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onContextAction: ((PinContextAction) -> Void)?
    var onKeyAction: ((PinKeyAction) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private var isHovering = false

    enum PinContextAction {
        case ocr
        case copy
        case save
        case resetScale
        case toggleShadow
        case setOpacity(CGFloat)
        case close
        case closeAll
    }

    enum PinKeyAction {
        case close
        case copy
        case save
        case ocr
        case resetScale
    }

    init(image: NSImage, frame: NSRect) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        layer?.borderWidth = 1.5
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        layer?.borderWidth = 1
        onHoverChanged?(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        let normalized = event.hasPreciseScrollingDeltas ? delta * 0.005 : delta * 0.06
        if event.modifierFlags.contains(.option) {
            onOpacityDelta?(normalized)
        } else {
            onZoomDelta?(normalized)
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = Int(event.keyCode)
        let ch = event.charactersIgnoringModifiers?.lowercased()

        if keyCode == 53 || (flags == .command && ch == "w") {
            onKeyAction?(.close)
        } else if flags == .command && ch == "c" {
            onKeyAction?(.copy)
        } else if flags == .command && ch == "s" {
            onKeyAction?(.save)
        } else if ch == "o" && (flags.isEmpty || flags == .command) {
            onKeyAction?(.ocr)
        } else if ch == "0" && (flags.isEmpty || flags == .command) {
            onKeyAction?(.resetScale)
        } else {
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        addItem(to: menu, title: "OCR 识别文字", action: #selector(menuOCR), key: "o")
        addItem(to: menu, title: "复制图片", action: #selector(menuCopy), key: "c")
        addItem(to: menu, title: "保存图片…", action: #selector(menuSave), key: "s")
        menu.addItem(.separator())
        addItem(to: menu, title: "重置为原始尺寸 (100%)", action: #selector(menuReset), key: "0")
        addItem(to: menu, title: "切换窗口阴影", action: #selector(menuToggleShadow), key: "")

        let opacityItem = NSMenuItem(title: "窗口透明度（Option+滚轮）", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for pct in [100, 85, 70, 50, 30] {
            let sub = NSMenuItem(title: "\(pct)%", action: #selector(menuSetOpacity(_:)), keyEquivalent: "")
            sub.target = self
            sub.tag = pct
            opacityMenu.addItem(sub)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        menu.addItem(.separator())
        addItem(to: menu, title: "关闭此贴图 (Esc)", action: #selector(menuClose), key: "")
        addItem(to: menu, title: "关闭全部贴图", action: #selector(menuCloseAll), key: "")
        return menu
    }

    private func addItem(to menu: NSMenu, title: String, action: Selector, key: String) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }

    @objc private func menuOCR() { onContextAction?(.ocr) }
    @objc private func menuCopy() { onContextAction?(.copy) }
    @objc private func menuSave() { onContextAction?(.save) }
    @objc private func menuReset() { onContextAction?(.resetScale) }
    @objc private func menuToggleShadow() { onContextAction?(.toggleShadow) }
    @objc private func menuClose() { onContextAction?(.close) }
    @objc private func menuCloseAll() { onContextAction?(.closeAll) }
    @objc private func menuSetOpacity(_ sender: NSMenuItem) {
        onContextAction?(.setOpacity(CGFloat(sender.tag) / 100.0))
    }
}

private struct PinMiniControlsView: View {
    let onOCR: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            miniButton("text.viewfinder", tip: "OCR 识别", action: onOCR)
            miniButton("doc.on.doc", tip: "复制", action: onCopy)
            miniButton("square.and.arrow.down", tip: "保存", action: onSave)
            miniButton("xmark", tip: "关闭 (Esc / 双击)", action: onClose)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.68), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
    }

    private func miniButton(_ icon: String, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }
}

@MainActor
final class PinImageWindowController: Identifiable {
    let id = UUID()
    let cgImage: CGImage
    private let baseLogicalSize: CGSize
    private let panel: FloatingPinPanel
    private let canvasView: PinImageCanvasView
    private var miniControlsHost: NSHostingView<PinMiniControlsView>?
    private let badgeLabel = NSTextField(labelWithString: "")
    private var badgeHideTask: Task<Void, Never>?

    private var currentScale: CGFloat = 1.0
    private var currentOpacity: CGFloat = 1.0

    var onOCR: ((CGImage) -> Void)?
    var onCopy: ((CGImage, CGSize) -> Void)?
    var onSave: ((CGImage) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onCloseAll: (() -> Void)?

    init(cgImage: CGImage, initialScreenRect: CGRect) {
        self.cgImage = cgImage
        let safeW = max(60, initialScreenRect.width)
        let safeH = max(40, initialScreenRect.height)
        self.baseLogicalSize = CGSize(width: safeW, height: safeH)

        let frame = CGRect(x: round(initialScreenRect.origin.x), y: round(initialScreenRect.origin.y), width: round(safeW), height: round(safeH))
        let panel = FloatingPinPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel

        let nsImage = NSImage(cgImage: cgImage, size: baseLogicalSize)
        let canvas = PinImageCanvasView(image: nsImage, frame: NSRect(origin: .zero, size: frame.size))
        canvas.autoresizingMask = [.width, .height]
        self.canvasView = canvas
        panel.contentView = canvas

        setupOverlays()
        wireCallbacks()
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func close() {
        badgeHideTask?.cancel()
        panel.orderOut(nil)
        panel.close()
        onClose?(id)
    }

    private func setupOverlays() {
        let controls = PinMiniControlsView(
            onOCR: { [weak self] in
                guard let self else { return }
                self.onOCR?(self.cgImage)
            },
            onCopy: { [weak self] in
                guard let self else { return }
                self.onCopy?(self.cgImage, self.baseLogicalSize)
            },
            onSave: { [weak self] in
                guard let self else { return }
                self.onSave?(self.cgImage)
            },
            onClose: { [weak self] in self?.close() }
        )
        let host = NSHostingView(rootView: controls)
        host.alphaValue = 0
        host.translatesAutoresizingMaskIntoConstraints = false
        canvasView.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: canvasView.topAnchor, constant: 8),
            host.trailingAnchor.constraint(equalTo: canvasView.trailingAnchor, constant: -8)
        ])
        self.miniControlsHost = host

        badgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.alignment = .center
        badgeLabel.wantsLayer = true
        badgeLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        badgeLabel.layer?.cornerRadius = 8
        badgeLabel.alphaValue = 0
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        canvasView.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeLabel.centerXAnchor.constraint(equalTo: canvasView.centerXAnchor),
            badgeLabel.centerYAnchor.constraint(equalTo: canvasView.centerYAnchor),
            badgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            badgeLabel.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    private func wireCallbacks() {
        canvasView.onHoverChanged = { [weak self] hovering in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                self?.miniControlsHost?.animator().alphaValue = hovering ? 1.0 : 0.0
            }
        }

        canvasView.onDoubleClick = { [weak self] in
            self?.close()
        }

        canvasView.onZoomDelta = { [weak self] delta in
            self?.adjustScale(by: delta)
        }

        canvasView.onOpacityDelta = { [weak self] delta in
            self?.adjustOpacity(by: delta)
        }

        canvasView.onKeyAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .close: self.close()
            case .copy: self.onCopy?(self.cgImage, self.baseLogicalSize)
            case .save: self.onSave?(self.cgImage)
            case .ocr: self.onOCR?(self.cgImage)
            case .resetScale: self.setScale(1.0)
            }
        }

        canvasView.onContextAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .ocr: self.onOCR?(self.cgImage)
            case .copy: self.onCopy?(self.cgImage, self.baseLogicalSize)
            case .save: self.onSave?(self.cgImage)
            case .resetScale: self.setScale(1.0)
            case .toggleShadow:
                self.panel.hasShadow.toggle()
                self.panel.invalidateShadow()
            case .setOpacity(let value):
                self.setOpacity(value)
            case .close:
                self.close()
            case .closeAll:
                self.onCloseAll?()
            }
        }
    }

    private func adjustScale(by delta: CGFloat) {
        setScale(currentScale * (1.0 + delta))
    }

    private func setScale(_ newScale: CGFloat) {
        let clamped = max(0.2, min(4.0, newScale))
        guard abs(clamped - currentScale) > 0.002 else { return }
        currentScale = clamped

        let oldFrame = panel.frame
        let newW = max(50, round(baseLogicalSize.width * currentScale))
        let newH = max(36, round(baseLogicalSize.height * currentScale))
        let newX = round(oldFrame.midX - newW * 0.5)
        let newY = round(oldFrame.midY - newH * 0.5)
        panel.setFrame(CGRect(x: newX, y: newY, width: newW, height: newH), display: true)
        showTransientBadge("\(Int(round(currentScale * 100)))%")
    }

    private func adjustOpacity(by delta: CGFloat) {
        setOpacity(currentOpacity + delta)
    }

    private func setOpacity(_ value: CGFloat) {
        let clamped = max(0.2, min(1.0, value))
        currentOpacity = clamped
        panel.alphaValue = clamped
        showTransientBadge("透明度 \(Int(round(clamped * 100)))%")
    }

    private func showTransientBadge(_ text: String) {
        badgeLabel.stringValue = "  \(text)  "
        badgeLabel.alphaValue = 1.0
        badgeHideTask?.cancel()
        badgeHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    self?.badgeLabel.animator().alphaValue = 0
                }
            }
        }
    }
}
