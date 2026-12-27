import Cocoa
import SwiftUI
import WenBarCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settingsStore = SettingsStore()
    let updateService = UpdateService()
    let hotkeyManager = GlobalHotkeyManager()

    private(set) var clockVM: ClockViewModel!
    private(set) var calendarVM: CalendarViewModel!
    private(set) var diskManager: ExternalDriveManager!
    private(set) var archiveManager: ArchiveTaskManager!
    private(set) var screenshotCoordinator: ScreenshotCoordinator!
    private(set) var statusBarController: StatusBarController!
    private(set) var actionRouter: ActionRouter!

    private let settingsNavigationState = SettingsNavigationState()
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var customCompressWindow: NSWindow?
    private var passwordWindow: NSWindow?
    private var launchedForBackgroundURL = false

    func application(_ application: NSApplication, open urls: [URL]) {
        // Detect if cold launch was triggered solely by a silent background Finder action
        if actionRouter == nil {
            launchedForBackgroundURL = true
        }
        actionRouter?.handleIncomingURLs(urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        calendarVM = CalendarViewModel(settingsStore: settingsStore)
        clockVM = ClockViewModel(settingsStore: settingsStore) { [weak self] in
            self?.calendarVM?.nextHoliday
        }
        diskManager = ExternalDriveManager(settingsStore: settingsStore)
        archiveManager = ArchiveTaskManager(settingsStore: settingsStore)
        screenshotCoordinator = ScreenshotCoordinator(settingsStore: settingsStore)

        actionRouter = ActionRouter(
            archiveManager: archiveManager,
            settingsStore: settingsStore,
            onRequestCustomCompress: { [weak self] urls in
                self?.openCustomCompressWindow(sources: urls)
            }
        )

        statusBarController = StatusBarController(
            clockVM: clockVM,
            calendarVM: calendarVM,
            diskManager: diskManager,
            archiveManager: archiveManager,
            screenshotCoordinator: screenshotCoordinator,
            settingsStore: settingsStore,
            updateService: updateService,
            onOpenSettings: { [weak self] tab in self?.openSettingsWindow(tab: tab) },
            onOpenOnboarding: { [weak self] in self?.openOnboardingWindow() },
            onQuit: { NSApp.terminate(nil) }
        )

        screenshotCoordinator.onHideAppPanels = { [weak self] in
            self?.statusBarController.closeAllPopovers() ?? false
        }

        settingsStore.onSettingsChanged = { [weak self] in
            self?.clockVM.refreshScheduling()
            self?.statusBarController.rebuildStatusItems()
            self?.registerGlobalHotkey()
        }

        registerGlobalHotkey()
        archiveManager.onPasswordRequired = { [weak self] req in
            self?.archiveManager.pendingPasswordRequest = nil
            self?.openPasswordWindow(request: req)
        }

        if !settingsStore.settings.hasCompletedOnboarding && !launchedForBackgroundURL {
            openOnboardingWindow()
        }

        if settingsStore.settings.autoCheckUpdates && !launchedForBackgroundURL {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                await self?.updateService.checkForUpdates(silent: true)
            }
        }

        if settingsStore.settings.enableScreenshotOCR && !launchedForBackgroundURL {
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                VisionOCRService.warmUpInBackground()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        screenshotCoordinator?.cleanupTemporaryCache()
    }

    func registerGlobalHotkey() {
        let s = settingsStore.settings
        hotkeyManager.register(id: .toggleMainPopover, keyCode: s.hotkeyKeyCode, modifiers: s.hotkeyModifiers) { [weak self] in
            self?.statusBarController.toggleMainPopover()
        }

        if s.enableScreenshotOCR {
            hotkeyManager.register(
                id: .areaScreenshot,
                keyCode: s.screenshotHotkeyKeyCode,
                modifiers: s.screenshotHotkeyModifiers
            ) { [weak self] in
                self?.screenshotCoordinator.startAreaScreenshot()
            }
            hotkeyManager.register(
                id: .ocrScreenshot,
                keyCode: s.ocrHotkeyKeyCode,
                modifiers: s.ocrHotkeyModifiers
            ) { [weak self] in
                self?.screenshotCoordinator.startOCRScreenshot()
            }
            hotkeyManager.register(
                id: .pinClipboard,
                keyCode: s.pinClipboardHotkeyKeyCode,
                modifiers: s.pinClipboardHotkeyModifiers
            ) { [weak self] in
                self?.screenshotCoordinator.pinClipboardOrLastScreenshot()
            }
        } else {
            hotkeyManager.unregister(id: .areaScreenshot)
            hotkeyManager.unregister(id: .ocrScreenshot)
            hotkeyManager.unregister(id: .pinClipboard)
        }
    }

    func openSettingsWindow(tab: SettingsTab = .general) {
        settingsNavigationState.selectedTab = tab
        if let settingsWindow {
            settingsWindow.orderFrontRegardless()
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = SettingsView(
            settingsStore: settingsStore,
            clockVM: clockVM,
            calendarVM: calendarVM,
            diskManager: diskManager,
            screenshotCoordinator: screenshotCoordinator,
            updateService: updateService,
            navigationState: settingsNavigationState,
            hotkeyManager: hotkeyManager,
            onApplyHotkey: { [weak self] in self?.registerGlobalHotkey() },
            onModulesChanged: { [weak self] in
                self?.clockVM.refreshScheduling()
                self?.statusBarController.rebuildStatusItems()
                self?.registerGlobalHotkey()
            }
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "WenBar 设置"
        window.minSize = NSSize(width: 580, height: 520)
        window.center()
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view)
        self.settingsWindow = window

        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openOnboardingWindow() {
        if let onboardingWindow {
            onboardingWindow.orderFrontRegardless()
            onboardingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = OnboardingView(calendarVM: calendarVM) { [weak self] in
            self?.settingsStore.settings.hasCompletedOnboarding = true
            self?.onboardingWindow?.close()
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 480),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "WenBar 权限检测与引导"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view)
        self.onboardingWindow = window

        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openCustomCompressWindow(sources: [URL]) {
        customCompressWindow?.close()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "加密 / 自定义压缩"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: CustomCompressView(
                sources: sources,
                archiveManager: archiveManager,
                settingsStore: settingsStore,
                onClose: { [weak window] in window?.close() }
            )
        )
        self.customCompressWindow = window
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openPasswordWindow(request: PasswordPromptRequest) {
        passwordWindow?.close()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 190),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "输入解压密码"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: PasswordPromptView(
                request: request,
                onSubmit: { [weak self, weak window] pwd in
                    window?.close()
                    self?.archiveManager.enqueueExtract(
                        archives: [request.archiveURL],
                        mode: request.mode,
                        trashAfterExtract: request.trashAfterExtract,
                        password: pwd
                    )
                },
                onCancel: { [weak window] in
                    window?.close()
                }
            )
        )
        self.passwordWindow = window
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
