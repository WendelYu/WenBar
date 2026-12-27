import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import WenBarCore

@MainActor
@Observable
final class ScreenshotCoordinator {
    private let settingsStore: SettingsStore
    private let overlayController = CaptureOverlayController()
    private let scrollCaptureController = ScrollCaptureController()
    private let ocrWindowController = OCRResultWindowController()
    private let hudController = ScreenshotHUDController()

    private var pinControllers: [PinImageWindowController] = []
    private var delayedTask: Task<Void, Never>?
    /// Disk-backed cache for the latest captured screenshot so idle RAM never retains 50MB+ Retina bitmaps.
    private var lastCapturedCacheURL: URL?
    private var isCapturingSession = false

    var activePinCount: Int { pinControllers.count }
    /// Returns `true` when at least one WenBar popover was visibly open and had to be dismissed.
    var onHideAppPanels: (() -> Bool)?

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore

        ocrWindowController.onReRecognize = { [weak self] image, preset, mode in
            self?.runOCR(on: image, overridePreset: preset, overrideMode: mode, forceShowWindow: true)
        }
        ocrWindowController.onCopyText = { [weak self] text in
            self?.copyTextToPasteboard(text)
            self?.hudController.showToast("已复制文字到剪贴板", icon: "doc.on.doc.fill")
        }
        ocrWindowController.onPinImage = { [weak self] image in
            self?.pinImageCentered(image)
        }
        ocrWindowController.onSaveImage = { [weak self] image in
            self?.promptSaveImage(image)
        }
    }

    func cleanupTemporaryCache() {
        scrollCaptureController.stop()
        if let url = lastCapturedCacheURL {
            try? FileManager.default.removeItem(at: url)
            lastCapturedCacheURL = nil
        }
    }

    // MARK: - Public Capture Entry Points

    func startAreaScreenshot() {
        startInteractiveCapture(mode: .annotate)
    }

    func startOCRScreenshot() {
        startInteractiveCapture(mode: .ocrOnly)
    }

    func startScrollScreenshot() {
        if scrollCaptureController.isActive {
            scrollCaptureController.stop()
            return
        }
        startInteractiveCapture(mode: .scrollRegion)
    }

    func captureFullScreen() {
        guard ensurePermissionOrPrompt() else { return }
        let didHidePanels = onHideAppPanels?() ?? false
        let colorSpace = settingsStore.settings.screenshotColorSpace

        Task { [weak self] in
            if didHidePanels {
                try? await Task.sleep(for: .milliseconds(70))
            }
            guard let self else { return }
            do {
                let snapshot = try await ScreenCaptureService.captureDisplayUnderCursor(colorSpace: colorSpace)
                var finalImage = snapshot.image
                if self.settingsStore.settings.screenshotRoundedShadow {
                    finalImage = ScreenshotRenderer.applyRoundedCornerShadow(
                        to: finalImage,
                        scale: snapshot.scaleFactor,
                        cornerRadius: CGFloat(self.settingsStore.settings.screenshotCornerRadius)
                    ) ?? finalImage
                }
                let logicalSize = CGSize(
                    width: CGFloat(finalImage.width) / snapshot.scaleFactor,
                    height: CGFloat(finalImage.height) / snapshot.scaleFactor
                )
                self.handleCopiedScreenshot(finalImage, logicalSize: logicalSize, label: "已截取全屏并复制")
            } catch {
                self.handleCaptureError(error)
            }
        }
    }

    func startDelayedScreenshot(seconds: Int) {
        guard ensurePermissionOrPrompt() else { return }
        cancelDelayedScreenshot()
        _ = onHideAppPanels?()

        let total = max(1, seconds)
        delayedTask = Task { [weak self] in
            guard let self else { return }
            for remaining in stride(from: total, through: 1, by: -1) {
                guard !Task.isCancelled else { return }
                self.hudController.showCountdown(secondsRemaining: remaining) { [weak self] in
                    self?.cancelDelayedScreenshot()
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            self.hudController.hideCountdown()
            try? await Task.sleep(for: .milliseconds(50))
            self.startInteractiveCapture(mode: .annotate)
        }
    }

    func cancelDelayedScreenshot() {
        delayedTask?.cancel()
        delayedTask = nil
        hudController.hideCountdown()
    }

    func pinClipboardOrLastScreenshot() {
        if let cg = VisionOCRService.loadCGImage(from: .general) {
            pinImageCentered(cg)
        } else if let cacheURL = lastCapturedCacheURL, let cached = VisionOCRService.loadCGImage(from: cacheURL) {
            pinImageCentered(cached)
        } else {
            hudController.showToast("剪贴板中暂无可贴图的图片", icon: "info.circle.fill", accent: .orange)
        }
    }

    func ocrClipboardImage() {
        guard let cg = VisionOCRService.loadCGImage(from: .general) else {
            hudController.showToast("剪贴板中暂无可识别的图片", icon: "info.circle.fill", accent: .orange)
            return
        }
        runOCR(on: cg, forceShowWindow: true)
    }

    func ocrImageFile() {
        _ = onHideAppPanels?()
        let panel = NSOpenPanel()
        panel.title = "选择要识别文字的图片"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .webP, .bmp, .gif]

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let cg = VisionOCRService.loadCGImage(from: url) else {
            hudController.showToast("无法读取所选图片文件", icon: "exclamationmark.triangle.fill", accent: .orange)
            return
        }
        runOCR(on: cg, forceShowWindow: true)
    }

    func closeAllPins() {
        let current = pinControllers
        pinControllers.removeAll()
        for controller in current {
            controller.onClose = nil
            controller.close()
        }
    }

    // MARK: - Interactive Overlay Flow

    private func startInteractiveCapture(mode: CaptureSessionMode) {
        guard !isCapturingSession else {
            overlayController.dismiss(restorePreviousApp: true)
            isCapturingSession = false
            return
        }
        guard ensurePermissionOrPrompt() else { return }

        cancelDelayedScreenshot()
        scrollCaptureController.stop()
        let didHidePanels = onHideAppPanels?() ?? false
        isCapturingSession = true
        let colorSpace = settingsStore.settings.screenshotColorSpace

        Task { [weak self] in
            // Only wait for UI fade-out when a WenBar popover was actually visible;
            // hotkey triggers bypass sleep completely for instant hover/tooltip freeze!
            if didHidePanels {
                try? await Task.sleep(for: .milliseconds(70))
            }
            guard let self else { return }

            do {
                let snapshots = try await ScreenCaptureService.captureAllDisplays(colorSpace: colorSpace)
                let settings = self.settingsStore.settings
                self.overlayController.present(
                    snapshots: snapshots,
                    mode: mode,
                    showMagnifier: settings.screenshotShowMagnifier,
                    enableAXElementSnap: settings.enableAXElementSnap,
                    colorSpaceOption: settings.screenshotColorSpace,
                    defaultRoundedShadow: settings.screenshotRoundedShadow,
                    defaultCornerRadius: CGFloat(settings.screenshotCornerRadius)
                ) { [weak self] result in
                    self?.isCapturingSession = false
                    self?.handleOverlayResult(result)
                }
            } catch {
                self.isCapturingSession = false
                self.handleCaptureError(error)
            }
        }
    }

    private func handleOverlayResult(_ result: CaptureCanvasResult) {
        switch result {
        case .cancel:
            break

        case let .copy(image, logicalSize):
            handleCopiedScreenshot(image, logicalSize: logicalSize, label: "已复制截图到剪贴板")

        case let .save(image, _):
            cacheLastCapturedImageToDisk(image)
            if settingsStore.settings.screenshotPlaySound {
                ScreenshotRenderer.playCaptureSound()
            }
            promptSaveImage(image)

        case let .pin(image, screenRect):
            cacheLastCapturedImageToDisk(image)
            if settingsStore.settings.screenshotPlaySound {
                ScreenshotRenderer.playCaptureSound()
            }
            pinImage(image, at: screenRect)

        case let .ocr(image):
            cacheLastCapturedImageToDisk(image)
            if settingsStore.settings.screenshotPlaySound {
                ScreenshotRenderer.playCaptureSound()
            }
            runOCR(on: image, forceShowWindow: settingsStore.settings.ocrShowResultWindow)

        case let .scrollRegion(snapshot, selectionRect):
            beginScrollCapture(snapshot: snapshot, selectionRect: selectionRect)

        case let .copyColor(hex):
            copyTextToPasteboard(hex)
            let cs = settingsStore.settings.screenshotColorSpace.shortTag
            hudController.showToast("已复制色值 \(hex) (\(cs))", icon: "eyedropper.halffull", accent: .cyan)
        }
    }

    private func beginScrollCapture(snapshot: CapturedDisplaySnapshot, selectionRect: CGRect) {
        scrollCaptureController.start(
            snapshot: snapshot,
            selectionRect: selectionRect,
            colorSpace: settingsStore.settings.screenshotColorSpace
        ) { [weak self] action in
            guard let self else { return }
            switch action {
            case .cancel:
                break
            case let .copy(image, logicalSize):
                self.handleCopiedScreenshot(image, logicalSize: logicalSize, label: "已拼接长图并复制到剪贴板")
            case let .save(image):
                self.cacheLastCapturedImageToDisk(image)
                self.promptSaveImage(image)
            case let .pin(image):
                self.cacheLastCapturedImageToDisk(image)
                self.pinImageCentered(image)
            case let .ocr(image):
                self.cacheLastCapturedImageToDisk(image)
                self.runOCR(on: image, forceShowWindow: true)
            }
        }
    }

    private func handleCopiedScreenshot(_ image: CGImage, logicalSize: CGSize, label: String) {
        cacheLastCapturedImageToDisk(image)
        ScreenshotRenderer.copyToPasteboard(cgImage: image, logicalSize: logicalSize)

        if settingsStore.settings.screenshotPlaySound {
            ScreenshotRenderer.playCaptureSound()
        }

        if settingsStore.settings.screenshotAutoSaveOnCopy {
            if let savedURL = saveImageDirectlyToDefaultDirectory(image) {
                hudController.showToast("已复制并保存：\(savedURL.lastPathComponent)", icon: "checkmark.circle.fill")
                return
            }
        }
        hudController.showToast(label, icon: "checkmark.circle.fill")
    }

    private func cacheLastCapturedImageToDisk(_ image: CGImage) {
        let oldURL = lastCapturedCacheURL
        let newURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wenbar-last-capture-\(UUID().uuidString).png")
        lastCapturedCacheURL = newURL

        Task.detached(priority: .utility) {
            if let oldURL {
                try? FileManager.default.removeItem(at: oldURL)
            }
            if let png = ScreenshotRenderer.encode(cgImage: image, format: .png) {
                try? png.write(to: newURL, options: .atomic)
            }
        }
    }

    // MARK: - Pin Windows

    func pinImage(_ image: CGImage, at screenRect: CGRect) {
        let controller = PinImageWindowController(cgImage: image, initialScreenRect: screenRect)
        controller.onOCR = { [weak self] cg in
            self?.runOCR(on: cg, forceShowWindow: true)
        }
        controller.onCopy = { [weak self] cg, logicalSize in
            ScreenshotRenderer.copyToPasteboard(cgImage: cg, logicalSize: logicalSize)
            self?.hudController.showToast("已复制贴图到剪贴板", icon: "doc.on.doc.fill")
        }
        controller.onSave = { [weak self] cg in
            self?.promptSaveImage(cg)
        }
        controller.onClose = { [weak self] id in
            self?.pinControllers.removeAll { $0.id == id }
        }
        controller.onCloseAll = { [weak self] in
            self?.closeAllPins()
        }
        pinControllers.append(controller)
        controller.show()
    }

    private func pinImageCentered(_ image: CGImage) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let scale = max(1.0, screen.backingScaleFactor)

        var width = CGFloat(image.width) / scale
        var height = CGFloat(image.height) / scale
        let maxW = screen.visibleFrame.width * 0.72
        let maxH = screen.visibleFrame.height * 0.72
        if width > maxW || height > maxH {
            let ratio = min(maxW / max(1, width), maxH / max(1, height))
            width *= ratio
            height *= ratio
        }

        let rect = CGRect(
            x: screen.visibleFrame.midX - width * 0.5,
            y: screen.visibleFrame.midY - height * 0.5,
            width: max(80, width),
            height: max(60, height)
        )
        pinImage(image, at: rect)
    }

    // MARK: - OCR Pipeline

    func runOCR(
        on image: CGImage,
        overridePreset: OCRLanguagePreset? = nil,
        overrideMode: OCRRecognitionMode? = nil,
        forceShowWindow: Bool = true
    ) {
        let settings = settingsStore.settings
        let preset = overridePreset ?? settings.ocrLanguagePreset
        let mode = overrideMode ?? settings.ocrRecognitionMode
        let smartMerge = settings.ocrSmartMergeLines

        let customConfig: OCRCustomProviderConfig? = settings.ocrCustomProviderEnabled
            ? OCRCustomProviderConfig(
                endpointURL: settings.ocrCustomEndpoint,
                apiKey: settings.ocrCustomAPIKey,
                model: settings.ocrCustomModel
            )
            : nil

        let options = OCRRecognitionOptions(
            languagePreset: preset,
            mode: mode,
            enableUpscalePreprocess: settings.ocrPreprocessUpscale,
            customProvider: customConfig
        )

        if forceShowWindow {
            ocrWindowController.showLoading(
                image: image,
                languagePreset: preset,
                mode: mode,
                smartMerge: smartMerge
            )
        } else {
            hudController.showToast("正在识别文字…", icon: "text.viewfinder", accent: .cyan, duration: 1.2)
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await VisionOCRService.recognize(image: image, options: options)
                let text = output.preferredText(mode: mode, smartMerge: smartMerge)
                let autoCopy = self.settingsStore.settings.ocrAutoCopyResult
                var copied = false

                if autoCopy {
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.copyTextToPasteboard(text)
                        copied = true
                    } else if let firstQR = output.barcodes.first {
                        self.copyTextToPasteboard(firstQR.payload)
                        copied = true
                    }
                }

                if forceShowWindow || output.isEmpty {
                    self.ocrWindowController.showResult(
                        image: image,
                        output: output,
                        languagePreset: preset,
                        mode: mode,
                        smartMerge: smartMerge,
                        autoCopied: copied
                    )
                } else {
                    let count = text.filter { !$0.isWhitespace }.count
                    if count > 0 {
                        self.hudController.showToast(
                            copied ? "已识别 \(count) 字并复制到剪贴板" : "已识别 \(count) 字",
                            icon: "text.viewfinder",
                            accent: .green
                        )
                    } else if let qr = output.barcodes.first {
                        self.hudController.showToast(
                            "已识别\(qr.symbology)：\(qr.payload)",
                            icon: "qrcode",
                            accent: .cyan
                        )
                    }
                }
            } catch {
                if forceShowWindow {
                    self.ocrWindowController.showError(error.localizedDescription)
                } else {
                    self.hudController.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill", accent: .orange, duration: 2.5)
                }
            }
        }
    }

    // MARK: - Save & Pasteboard Helpers

    private func resolvedSaveDirectory() -> URL {
        let custom = settingsStore.settings.screenshotSaveDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: custom, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: custom)
            }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private func saveImageDirectlyToDefaultDirectory(_ image: CGImage) -> URL? {
        let settings = settingsStore.settings
        let dir = resolvedSaveDirectory()
        let url = ScreenshotFileNamer.uniqueURL(in: dir, format: settings.screenshotFormat)
        guard let data = ScreenshotRenderer.encode(
            cgImage: image,
            format: settings.screenshotFormat,
            jpegQuality: settings.screenshotJPEGQuality
        ) else {
            return nil
        }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    func promptSaveImage(_ image: CGImage) {
        let settings = settingsStore.settings
        let dir = resolvedSaveDirectory()
        let defaultName = ScreenshotFileNamer.defaultFilename(format: settings.screenshotFormat)

        let savePanel = NSSavePanel()
        savePanel.title = "保存截图"
        savePanel.directoryURL = dir
        savePanel.nameFieldStringValue = defaultName
        savePanel.canCreateDirectories = true
        savePanel.allowedContentTypes = [utType(for: settings.screenshotFormat)]

        NSApp.activate(ignoringOtherApps: true)
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }

        let targetFormat = formatFromExtension(url.pathExtension) ?? settings.screenshotFormat
        guard let data = ScreenshotRenderer.encode(
            cgImage: image,
            format: targetFormat,
            jpegQuality: settings.screenshotJPEGQuality
        ) else {
            hudController.showToast("图片编码失败", icon: "exclamationmark.triangle.fill", accent: .orange)
            return
        }

        do {
            try data.write(to: url, options: .atomic)
            hudController.showToast("已保存：\(url.lastPathComponent)", icon: "checkmark.circle.fill")
        } catch {
            hudController.showToast("保存失败：\(error.localizedDescription)", icon: "exclamationmark.triangle.fill", accent: .orange, duration: 2.5)
        }
    }

    private func copyTextToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func utType(for format: ScreenshotImageFormat) -> UTType {
        switch format {
        case .png: return .png
        case .jpeg: return .jpeg
        case .tiff: return .tiff
        }
    }

    private func formatFromExtension(_ ext: String) -> ScreenshotImageFormat? {
        switch ext.lowercased() {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "tif", "tiff": return .tiff
        default: return nil
        }
    }

    // MARK: - Permissions & Error Handling

    private func ensurePermissionOrPrompt() -> Bool {
        if ScreenCaptureService.hasScreenRecordingPermission() {
            return true
        }
        ScreenCaptureService.requestScreenRecordingPermission()
        showPermissionAlert(isStaleDrift: false)
        return false
    }

    private func handleCaptureError(_ error: Error) {
        if let captureErr = error as? ScreenCaptureError {
            switch captureErr {
            case .permissionDenied:
                ScreenCaptureService.requestScreenRecordingPermission()
                showPermissionAlert(isStaleDrift: false)
                return
            case .stalePermissionAfterUpdate:
                showPermissionAlert(isStaleDrift: true)
                return
            default:
                break
            }
        }
        hudController.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill", accent: .orange, duration: 2.8)
    }

    private func showPermissionAlert(isStaleDrift: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        if isStaleDrift {
            alert.messageText = "录屏权限因版本更新/重新签名已失效"
            alert.informativeText = "检测到系统设置仍残留旧版本的授权记录（常见于临时 Ad-Hoc 重编译或跨证书升级）。点击「一键重置并重新授权」即可自动清除旧记录并打开系统隐私设置，重新勾选 WenBar 后即可恢复。"
            alert.addButton(withTitle: "一键重置并重新授权")
            alert.addButton(withTitle: "仅打开系统设置")
            alert.addButton(withTitle: "稍后再说")
            let resp = alert.runModal()
            if resp == .alertFirstButtonReturn {
                ScreenCaptureService.resetScreenCaptureTCCAndReauthorize()
            } else if resp == .alertSecondButtonReturn {
                ScreenCaptureService.openScreenRecordingSettings()
            }
        } else {
            alert.messageText = "需要「屏幕录制」权限才能截图与 OCR"
            alert.informativeText = "请前往「系统设置 → 隐私与安全性 → 录屏与系统录音」，勾选并允许 WenBar。首次开启后可能需要重启 WenBar 生效。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "重置权限记录")
            alert.addButton(withTitle: "稍后再说")
            let resp = alert.runModal()
            if resp == .alertFirstButtonReturn {
                ScreenCaptureService.openScreenRecordingSettings()
            } else if resp == .alertSecondButtonReturn {
                ScreenCaptureService.resetScreenCaptureTCCAndReauthorize()
            }
        }
    }
}
