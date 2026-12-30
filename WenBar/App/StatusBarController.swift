import Cocoa
import SwiftUI
import WenBarCore

private final class FloatingMenuBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingPanelController: NSObject {
    private let panel: FloatingMenuBarPanel
    private let hostingController: NSHostingController<AnyView>
    private let panelSize: NSSize
    private weak var anchorButton: NSStatusBarButton?

    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var lastOpenedAt: Date = .distantPast
    private let onWillShow: (() -> Void)?

    private let horizontalEdgeMargin: CGFloat = 14
    private let verticalBarGap: CGFloat = 8

    var isShown: Bool { panel.isVisible }

    init<Content: View>(panelSize: NSSize, onWillShow: (() -> Void)? = nil, rootView: Content) {
        self.panelSize = panelSize
        self.onWillShow = onWillShow
        let wrapped = AnyView(
            rootView
                .frame(width: panelSize.width, height: panelSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                )
        )
        let hc = NSHostingController(rootView: wrapped)
        hc.sizingOptions = []
        self.hostingController = hc

        let p = FloatingMenuBarPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isMovable = false
        p.contentViewController = hc
        self.panel = p

        super.init()
    }

    func show(relativeTo button: NSStatusBarButton) {
        anchorButton = button
        lastOpenedAt = Date()
        onWillShow?()
        positionPanel(relativeTo: button)
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installDismissMonitors()
    }

    func close() {
        removeDismissMonitors()
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func positionPanel(relativeTo button: NSStatusBarButton) {
        guard let buttonWindow = button.window else { return }
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonScreenRect = buttonWindow.convertToScreen(buttonRectInWindow)

        let screen = buttonWindow.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let panelWidth = panelSize.width
        let panelHeight = min(panelSize.height, visibleFrame.height - 28)

        var x = buttonScreenRect.midX - panelWidth / 2
        let minX = visibleFrame.minX + horizontalEdgeMargin
        let maxX = visibleFrame.maxX - panelWidth - horizontalEdgeMargin
        x = min(max(x, minX), max(minX, maxX))

        var y = buttonScreenRect.minY - panelHeight - verticalBarGap
        let minY = visibleFrame.minY + horizontalEdgeMargin
        y = max(y, minY)

        panel.setFrame(NSRect(x: round(x), y: round(y), width: panelWidth, height: panelHeight), display: true)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.panel.isVisible, self.panel.attachedSheet == nil else { return }
                if Date().timeIntervalSince(self.lastOpenedAt) < 0.15 {
                    return
                }
                let mouseLoc = NSEvent.mouseLocation
                if let btn = self.anchorButton, let btnWin = btn.window {
                    let btnScreenRect = btnWin.convertToScreen(btn.convert(btn.bounds, to: nil))
                    if btnScreenRect.contains(mouseLoc) {
                        return
                    }
                }
                if !self.panel.frame.contains(mouseLoc) {
                    self.close()
                }
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, self.panel.isKeyWindow, self.panel.attachedSheet == nil else {
                return event
            }
            if event.keyCode == 53 { // Escape
                self.close()
                return nil
            }
            return event
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.panel.isVisible, self.panel.attachedSheet == nil else { return }
                if Date().timeIntervalSince(self.lastOpenedAt) < 0.25 {
                    return
                }
                self.close()
            }
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}

@MainActor
final class StatusBarController: NSObject {
    private var clockStatusItem: NSStatusItem?
    private var diskStatusItem: NSStatusItem?
    private var screenshotStatusItem: NSStatusItem?

    private var mainPanel: FloatingPanelController!
    private var diskPanel: FloatingPanelController?

    private let clockVM: ClockViewModel
    private let calendarVM: CalendarViewModel
    private let diskManager: ExternalDriveManager
    private let archiveManager: ArchiveTaskManager
    private let screenshotCoordinator: ScreenshotCoordinator
    private let settingsStore: SettingsStore
    private let updateService: UpdateService

    private let onOpenSettings: (SettingsTab) -> Void
    private let onOpenOnboarding: () -> Void
    private let onQuit: () -> Void

    private var lastClockRenderSignature: String = ""
    private var lastDiskBadgeCount: Int?

    init(
        clockVM: ClockViewModel,
        calendarVM: CalendarViewModel,
        diskManager: ExternalDriveManager,
        archiveManager: ArchiveTaskManager,
        screenshotCoordinator: ScreenshotCoordinator,
        settingsStore: SettingsStore,
        updateService: UpdateService,
        onOpenSettings: @escaping (SettingsTab) -> Void,
        onOpenOnboarding: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.clockVM = clockVM
        self.calendarVM = calendarVM
        self.diskManager = diskManager
        self.archiveManager = archiveManager
        self.screenshotCoordinator = screenshotCoordinator
        self.settingsStore = settingsStore
        self.updateService = updateService
        self.onOpenSettings = onOpenSettings
        self.onOpenOnboarding = onOpenOnboarding
        self.onQuit = onQuit
        super.init()

        configurePanels()
        rebuildStatusItems()
        bindStatusCallbacks()
    }

    func rebuildStatusItems() {
        if clockStatusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.target = self
                button.action = #selector(handleClockButtonClick(_:))
                button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            }
            clockStatusItem = item
        }

        lastClockRenderSignature = ""
        updateClockButtonTitle()
        updateStandaloneDiskItem()
        updateStandaloneScreenshotItem()
    }

    @discardableResult
    func closeAllPopovers() -> Bool {
        var didClose = false
        if mainPanel.isShown {
            mainPanel.close()
            didClose = true
        }
        if diskPanel?.isShown == true {
            diskPanel?.close()
            didClose = true
        }
        return didClose
    }

    func updateStandaloneScreenshotItem() {
        let shouldShow = settingsStore.settings.enableScreenshotOCR
            && settingsStore.settings.showStandaloneScreenshotIcon

        if shouldShow {
            if screenshotStatusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                if let button = item.button {
                    let icon = NSImage(
                        systemSymbolName: "camera.viewfinder",
                        accessibilityDescription: "WenBar 截图与 OCR"
                    )
                    icon?.isTemplate = true
                    button.image = icon
                    button.toolTip = "WenBar 截图与 OCR"
                    button.target = self
                    button.action = #selector(handleScreenshotButtonClick(_:))
                    button.sendAction(on: [.leftMouseDown, .rightMouseDown])
                }
                screenshotStatusItem = item
            }
        } else if let existing = screenshotStatusItem {
            NSStatusBar.system.removeStatusItem(existing)
            screenshotStatusItem = nil
        }
    }

    func updateStandaloneDiskItem() {
        let shouldShow = settingsStore.settings.enableDiskManager
            && settingsStore.settings.showStandaloneDiskIcon
            && !diskManager.externalVolumes.isEmpty

        if shouldShow {
            let count = diskManager.externalVolumes.count
            if diskStatusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let button = item.button {
                    button.image = NSImage(
                        systemSymbolName: "externaldrive.fill.badge.minus",
                        accessibilityDescription: "外接磁盘"
                    )
                    button.target = self
                    button.action = #selector(handleDiskButtonClick(_:))
                    button.sendAction(on: [.leftMouseDown, .rightMouseDown])
                }
                diskStatusItem = item
                lastDiskBadgeCount = nil
            }
            if lastDiskBadgeCount != count {
                lastDiskBadgeCount = count
                diskStatusItem?.button?.title = " \(count)"
            }
        } else {
            lastDiskBadgeCount = nil
            if let existing = diskStatusItem {
                NSStatusBar.system.removeStatusItem(existing)
                diskStatusItem = nil
            }
            if diskPanel?.isShown == true {
                diskPanel?.close()
            }
        }
    }

    func toggleMainPopover() {
        if mainPanel.isShown {
            mainPanel.close()
        } else if let button = clockStatusItem?.button {
            if diskPanel?.isShown == true { diskPanel?.close() }
            mainPanel.show(relativeTo: button)
        }
    }

    private func ensureDiskPanel() -> FloatingPanelController {
        if let diskPanel {
            return diskPanel
        }
        let panel = FloatingPanelController(
            panelSize: NSSize(width: 370, height: 380),
            rootView: DiskPopoverView(diskManager: diskManager, settingsStore: settingsStore)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(
                    ZStack {
                        Rectangle().fill(.thickMaterial)
                        Color(nsColor: .windowBackgroundColor).opacity(0.76)
                    }
                )
        )
        diskPanel = panel
        return panel
    }

    private func configurePanels() {
        mainPanel = FloatingPanelController(
            panelSize: NSSize(width: 420, height: 640),
            onWillShow: { [weak self] in
                self?.calendarVM.refreshForPanelOpen()
                self?.clockVM.refreshScheduling()
            },
            rootView: MainPopoverView(
                clockVM: clockVM,
                calendarVM: calendarVM,
                diskManager: diskManager,
                archiveManager: archiveManager,
                screenshotCoordinator: screenshotCoordinator,
                settingsStore: settingsStore,
                updateService: updateService,
                onOpenSettings: { [weak self] in
                    self?.mainPanel.close()
                    self?.onOpenSettings(.general)
                },
                onOpenOnboarding: { [weak self] in
                    self?.mainPanel.close()
                    self?.onOpenOnboarding()
                }
            )
        )
    }

    private func bindStatusCallbacks() {
        clockVM.onDisplayChanged = { [weak self] in
            self?.updateClockButtonTitle()
        }
        archiveManager.onProgressChanged = { [weak self] in
            self?.updateClockButtonTitle()
        }
        diskManager.onVolumesChanged = { [weak self] in
            self?.updateStandaloneDiskItem()
        }
    }

    private func updateClockButtonTitle() {
        guard let button = clockStatusItem?.button else { return }
        let settings = settingsStore.settings
        var text = clockVM.menuBarTitle

        if let task = archiveManager.activeTask, settings.showArchiveProgressInMenuBar {
            let pct = task.isIndeterminate ? "…" : "\(Int(task.fraction * 100))%"
            text += " 📦\(pct)"
        }

        let signature = "\(text)|\(settings.clockShowCalendarIcon)|\(settings.clockFontSize)|\(settings.clockFontWeight.rawValue)|\(settings.clockUseMonospacedDigits)"
        guard signature != lastClockRenderSignature else { return }
        lastClockRenderSignature = signature

        if settings.clockShowCalendarIcon {
            let icon = NSImage(systemSymbolName: "calendar", accessibilityDescription: "WenBar")
            icon?.isTemplate = true
            button.image = icon
            button.imagePosition = .imageLeading
        } else {
            button.image = nil
        }

        let isTwoLine = text.contains("\n")
        let baseSize = CGFloat(settings.clockFontSize)
        let effectiveSize = isTwoLine ? max(9.5, baseSize - 3.5) : baseSize
        let nsWeight = mapFontWeight(settings.clockFontWeight)
        let font = settings.clockUseMonospacedDigits
            ? SafeAppKitFont.monospacedDigit(ofSize: effectiveSize, weight: nsWeight)
            : SafeAppKitFont.system(ofSize: effectiveSize, weight: nsWeight)

        let paragraph = NSMutableParagraphStyle()
        if isTwoLine {
            paragraph.alignment = .center
            paragraph.lineSpacing = -1.5
            paragraph.maximumLineHeight = effectiveSize + 1.5
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph
        ]
        button.attributedTitle = NSAttributedString(string: text, attributes: attrs)
    }

    private func mapFontWeight(_ option: ClockFontWeightOption) -> NSFont.Weight {
        switch option {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }

    @objc private func handleClockButtonClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseDown {
            showContextMenu(from: sender)
        } else {
            toggleMainPopover()
        }
    }

    @objc private func handleDiskButtonClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseDown {
            showContextMenu(from: sender)
        } else if let panel = diskPanel, panel.isShown {
            panel.close()
        } else {
            if mainPanel.isShown { mainPanel.close() }
            ensureDiskPanel().show(relativeTo: sender)
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "打开日历面板", action: #selector(menuOpenPopover), keyEquivalent: "").target = self
        if settingsStore.settings.enableScreenshotOCR {
            menu.addItem(.separator())
            let areaHint = GlobalHotkeyManager.describeHotkey(
                keyCode: settingsStore.settings.screenshotHotkeyKeyCode,
                modifiers: settingsStore.settings.screenshotHotkeyModifiers
            )
            let ocrHint = GlobalHotkeyManager.describeHotkey(
                keyCode: settingsStore.settings.ocrHotkeyKeyCode,
                modifiers: settingsStore.settings.ocrHotkeyModifiers
            )
            menu.addItem(withTitle: "区域 / 窗口截图  (\(areaHint))", action: #selector(menuAreaScreenshot), keyEquivalent: "").target = self
            menu.addItem(withTitle: "OCR 文字识别  (\(ocrHint))", action: #selector(menuOCRScreenshot), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "设置…", action: #selector(menuOpenSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "权限检查与引导…", action: #selector(menuOpenOnboarding), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 WenBar", action: #selector(menuQuit), keyEquivalent: "q").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func handleScreenshotButtonClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseDown {
            showContextMenu(from: sender)
            return
        }
        showScreenshotMenu(from: sender)
    }

    private func showScreenshotMenu(from button: NSStatusBarButton) {
        let s = settingsStore.settings
        let areaHint = GlobalHotkeyManager.describeHotkey(keyCode: s.screenshotHotkeyKeyCode, modifiers: s.screenshotHotkeyModifiers)
        let ocrHint = GlobalHotkeyManager.describeHotkey(keyCode: s.ocrHotkeyKeyCode, modifiers: s.ocrHotkeyModifiers)
        let pinHint = GlobalHotkeyManager.describeHotkey(keyCode: s.pinClipboardHotkeyKeyCode, modifiers: s.pinClipboardHotkeyModifiers)

        let menu = NSMenu()

        let areaItem = menu.addItem(withTitle: "区域 / 窗口截图  \(areaHint)", action: #selector(menuAreaScreenshot), keyEquivalent: "")
        areaItem.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
        areaItem.target = self

        let ocrItem = menu.addItem(withTitle: "OCR 文字识别  \(ocrHint)", action: #selector(menuOCRScreenshot), keyEquivalent: "")
        ocrItem.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)
        ocrItem.target = self

        let scrollItem = menu.addItem(withTitle: "滚动长截图（免辅助功能）", action: #selector(menuScrollScreenshot), keyEquivalent: "")
        scrollItem.image = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil)
        scrollItem.target = self

        let fullItem = menu.addItem(withTitle: "截取当前全屏", action: #selector(menuFullScreenScreenshot), keyEquivalent: "")
        fullItem.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        fullItem.target = self

        let delay3Item = menu.addItem(withTitle: "延时 3 秒截图", action: #selector(menuDelayed3sScreenshot), keyEquivalent: "")
        delay3Item.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        delay3Item.target = self

        let delay5Item = menu.addItem(withTitle: "延时 5 秒截图", action: #selector(menuDelayed5sScreenshot), keyEquivalent: "")
        delay5Item.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        delay5Item.target = self

        menu.addItem(.separator())

        let pinItem = menu.addItem(withTitle: "贴图剪贴板图片  \(pinHint)", action: #selector(menuPinClipboard), keyEquivalent: "")
        pinItem.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        pinItem.target = self

        let clipOCRItem = menu.addItem(withTitle: "识别剪贴板图片文字", action: #selector(menuOCRClipboard), keyEquivalent: "")
        clipOCRItem.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
        clipOCRItem.target = self

        let fileOCRItem = menu.addItem(withTitle: "从图片文件识别文字…", action: #selector(menuOCRFile), keyEquivalent: "")
        fileOCRItem.image = NSImage(systemSymbolName: "photo.badge.magnifyingglass", accessibilityDescription: nil)
        fileOCRItem.target = self

        if screenshotCoordinator.activePinCount > 0 {
            menu.addItem(.separator())
            let closePins = menu.addItem(
                withTitle: "关闭全部贴图 (\(screenshotCoordinator.activePinCount))",
                action: #selector(menuCloseAllPins),
                keyEquivalent: ""
            )
            closePins.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
            closePins.target = self
        }

        menu.addItem(.separator())
        menu.addItem(withTitle: "截图与 OCR 设置…", action: #selector(menuOpenScreenshotSettings), keyEquivalent: ",").target = self

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuAreaScreenshot() { screenshotCoordinator.startAreaScreenshot() }
    @objc private func menuOCRScreenshot() { screenshotCoordinator.startOCRScreenshot() }
    @objc private func menuScrollScreenshot() { screenshotCoordinator.startScrollScreenshot() }
    @objc private func menuFullScreenScreenshot() { screenshotCoordinator.captureFullScreen() }
    @objc private func menuDelayed3sScreenshot() { screenshotCoordinator.startDelayedScreenshot(seconds: 3) }
    @objc private func menuDelayed5sScreenshot() { screenshotCoordinator.startDelayedScreenshot(seconds: 5) }
    @objc private func menuPinClipboard() { screenshotCoordinator.pinClipboardOrLastScreenshot() }
    @objc private func menuOCRClipboard() { screenshotCoordinator.ocrClipboardImage() }
    @objc private func menuOCRFile() { screenshotCoordinator.ocrImageFile() }
    @objc private func menuCloseAllPins() { screenshotCoordinator.closeAllPins() }

    @objc private func menuOpenPopover() { toggleMainPopover() }
    @objc private func menuOpenSettings() { onOpenSettings(.general) }
    @objc private func menuOpenScreenshotSettings() { onOpenSettings(.screenshotOCR) }
    @objc private func menuOpenOnboarding() { onOpenOnboarding() }
    @objc private func menuQuit() { onQuit() }
}
