import Cocoa
import SwiftUI
import WenBarCore

enum ScrollCaptureOutputAction {
    case copy(CGImage, logicalSize: CGSize)
    case save(CGImage)
    case pin(CGImage)
    case ocr(CGImage)
    case cancel
}

@MainActor
@Observable
final class ScrollCaptureState {
    var stitchedFramesCount: Int = 1
    var totalPixelHeight: Int = 0
    var statusText: String = "请将鼠标移入蓝框内，向下匀速滚动滚轮…"
    var previewImage: CGImage?
    var isLimitReached: Bool = false
}

private struct ScrollBorderOverlayView: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(
                style: StrokeStyle(lineWidth: 2.5, dash: [8, 5])
            )
            .foregroundStyle(Color.accentColor)
            .background(Color.clear)
    }
}

private struct ScrollControlBarView: View {
    @Bindable var state: ScrollCaptureState
    let onOCR: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCopy: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let preview = state.previewImage {
                Image(decorative: preview, scale: 2.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 28, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.75)
                    )
            } else {
                Image(systemName: "arrow.up.and.down.text.horizontal")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("滚动长截图")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("已拼接 \(state.stitchedFramesCount) 段 · \(state.totalPixelHeight) px")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.cyan)
                }
                Text(state.statusText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Group {
                iconBtn("text.viewfinder", tip: "OCR 识字", action: onOCR)
                iconBtn("pin.fill", tip: "贴图置顶", action: onPin)
                iconBtn("square.and.arrow.down", tip: "保存长图", action: onSave)
                iconBtn("xmark", tip: "取消 (Esc)", action: onCancel)
            }

            Button(action: onCopy) {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                    Text("完成复制")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Color.green.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 0.94)))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.4), radius: 12, x: 0, y: 4)
        )
        .fixedSize()
    }

    private func iconBtn(_ name: String, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }
}

/// Zero-Accessibility manual scrolling long-screenshot controller.
/// Uses a click-through outline frame while sampling via ScreenCaptureKit and stitching with `ScrollStitchPlanner`.
@MainActor
final class ScrollCaptureController {
    private struct StitchedSlice {
        let image: CGImage
    }

    private let state = ScrollCaptureState()
    private var borderPanel: NSPanel?
    private var controlPanel: NSPanel?
    private var captureTask: Task<Void, Never>?
    private var escapeMonitor: Any?

    private var displayID: CGDirectDisplayID = 0
    private var regionCGLocalRect: CGRect = .zero
    private var scaleFactor: CGFloat = 2.0
    private var colorSpaceOption: ScreenshotColorSpaceOption = .sRGB

    private var slices: [StitchedSlice] = []
    private var lastFrame: CGImage?
    private var lastSignature: ScrollFrameSignature?
    private var detectedTopStaticPx: Int = 0
    private var detectedBottomStaticPx: Int = 0
    private var totalBodyHeightPx: Int = 0
    private var baseWidthPx: Int = 0

    private let maxStitchedPixelHeight = 16_000
    private var onComplete: ((ScrollCaptureOutputAction) -> Void)?

    var isActive: Bool {
        borderPanel != nil
    }

    func start(
        snapshot: CapturedDisplaySnapshot,
        selectionRect: CGRect,
        colorSpace: ScreenshotColorSpaceOption,
        onComplete: @escaping (ScrollCaptureOutputAction) -> Void
    ) {
        stop()

        self.displayID = snapshot.displayID
        self.regionCGLocalRect = selectionRect
        self.scaleFactor = snapshot.scaleFactor
        self.colorSpaceOption = colorSpace
        self.onComplete = onComplete

        // Seed first frame directly from initial cropped selection
        guard let initialCrop = ScreenshotRenderer.cropImage(
            snapshot.image,
            displaySize: snapshot.appKitFrame.size,
            selectionRect: selectionRect
        ) else {
            onComplete(.cancel)
            return
        }

        self.baseWidthPx = initialCrop.width
        self.slices = [StitchedSlice(image: initialCrop)]
        self.lastFrame = initialCrop
        self.lastSignature = Self.makeSignature(from: initialCrop)
        self.detectedTopStaticPx = 0
        self.detectedBottomStaticPx = 0
        self.totalBodyHeightPx = initialCrop.height

        state.stitchedFramesCount = 1
        state.totalPixelHeight = initialCrop.height
        state.statusText = "请将鼠标移入虚线框内，向下匀速滚动滚轮…"
        state.previewImage = initialCrop
        state.isLimitReached = false

        // Compute AppKit screen frame for the selected region
        let screenRect = CGRect(
            x: snapshot.appKitFrame.origin.x + selectionRect.origin.x,
            y: snapshot.appKitFrame.maxY - selectionRect.maxY,
            width: selectionRect.width,
            height: selectionRect.height
        )

        setupBorderPanel(around: screenRect)
        setupControlPanel(anchoredTo: screenRect, in: snapshot.appKitFrame)
        installEscapeMonitor()
        startPollingLoop()
    }

    func stop() {
        captureTask?.cancel()
        captureTask = nil
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
        borderPanel?.orderOut(nil)
        borderPanel?.close()
        borderPanel = nil

        controlPanel?.orderOut(nil)
        controlPanel?.close()
        controlPanel = nil

        slices.removeAll()
        lastFrame = nil
        lastSignature = nil
        state.previewImage = nil
    }

    private func setupBorderPanel(around screenRect: CGRect) {
        let frame = screenRect.insetBy(dx: -3, dy: -3)
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: ScrollBorderOverlayView())
        panel.orderFrontRegardless()
        self.borderPanel = panel
    }

    private func setupControlPanel(anchoredTo screenRect: CGRect, in displayFrame: CGRect) {
        let controls = ScrollControlBarView(
            state: state,
            onOCR: { [weak self] in self?.finish(with: .ocr) },
            onPin: { [weak self] in self?.finish(with: .pin) },
            onSave: { [weak self] in self?.finish(with: .save) },
            onCopy: { [weak self] in self?.finish(with: .copy) },
            onCancel: { [weak self] in self?.finish(with: .cancel) }
        )
        let host = NSHostingView(rootView: controls)
        let size = host.fittingSize

        let edge: CGFloat = 12
        var x = screenRect.midX - size.width * 0.5
        x = max(displayFrame.minX + edge, min(x, displayFrame.maxX - size.width - edge))

        var y = screenRect.minY - size.height - 12
        if y < displayFrame.minY + edge {
            let aboveY = screenRect.maxY + 12
            if aboveY + size.height + edge <= displayFrame.maxY {
                y = aboveY
            } else {
                y = displayFrame.minY + edge + 8
            }
        }

        let panel = NSPanel(
            contentRect: CGRect(x: round(x), y: round(y), width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        panel.orderFrontRegardless()
        self.controlPanel = panel
    }

    private func installEscapeMonitor() {
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    self?.finish(with: .cancel)
                }
            }
        }
    }

    private var ownWindowIDs: Set<CGWindowID> {
        var ids: Set<CGWindowID> = []
        if let n = borderPanel?.windowNumber, n > 0 { ids.insert(CGWindowID(n)) }
        if let n = controlPanel?.windowNumber, n > 0 { ids.insert(CGWindowID(n)) }
        return ids
    }

    private func startPollingLoop() {
        let targetDisplay = displayID
        let targetRect = regionCGLocalRect
        let targetScale = scaleFactor
        let targetColorSpace = colorSpaceOption

        captureTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(130))
                guard !Task.isCancelled, let self else { break }
                if self.totalBodyHeightPx >= self.maxStitchedPixelHeight {
                    self.state.isLimitReached = true
                    self.state.statusText = "已达单次长图最大高度（\(self.maxStitchedPixelHeight) px），请点击完成"
                    break
                }

                let excluded = self.ownWindowIDs
                do {
                    let frame = try await ScreenCaptureService.captureRegion(
                        displayID: targetDisplay,
                        localRect: targetRect,
                        scaleFactor: targetScale,
                        colorSpace: targetColorSpace,
                        excludingWindowIDs: excluded
                    )
                    guard !Task.isCancelled else { break }
                    self.processIncomingFrame(frame)
                } catch {
                    // Transient frame drop; continue polling cleanly
                    continue
                }
            }
        }
    }

    private func processIncomingFrame(_ newFrame: CGImage) {
        guard newFrame.width == baseWidthPx,
              let prevSig = lastSignature,
              let newSig = Self.makeSignature(from: newFrame) else {
            return
        }

        let verticalScaleRatio = Double(newFrame.height) / Double(max(1, newSig.height))
        guard let match = ScrollStitchPlanner.matchDownwardScroll(previous: prevSig, current: newSig) else {
            return
        }

        let shiftPx = max(2, Int(round(Double(match.shiftRows) * verticalScaleRatio)))
        let topStaticPx = Int(round(Double(match.topStaticRows) * verticalScaleRatio))
        let bottomStaticPx = Int(round(Double(match.bottomStaticRows) * verticalScaleRatio))

        let dynamicBottomY = max(topStaticPx + 4, newFrame.height - bottomStaticPx)
        let stripStartY = max(topStaticPx, dynamicBottomY - shiftPx)
        let stripHeight = dynamicBottomY - stripStartY
        guard stripHeight >= 2 else { return }

        // On first detected sticky footer, trim the sticky footer out of the initial seed frame
        if slices.count == 1 && bottomStaticPx > 4 {
            let trimmedHeight = max(8, slices[0].image.height - bottomStaticPx)
            if let trimmed = slices[0].image.cropping(to: CGRect(x: 0, y: 0, width: baseWidthPx, height: trimmedHeight)) {
                slices[0] = StitchedSlice(image: trimmed)
                totalBodyHeightPx = trimmed.height
            }
        }

        guard let newStrip = newFrame.cropping(to: CGRect(x: 0, y: stripStartY, width: baseWidthPx, height: stripHeight)) else {
            return
        }

        slices.append(StitchedSlice(image: newStrip))
        detectedTopStaticPx = max(detectedTopStaticPx, topStaticPx)
        detectedBottomStaticPx = bottomStaticPx
        totalBodyHeightPx += newStrip.height
        lastFrame = newFrame
        lastSignature = newSig

        state.stitchedFramesCount = slices.count
        state.totalPixelHeight = totalBodyHeightPx + detectedBottomStaticPx
        state.statusText = "正在自动拼接… 滚到底后点击「完成复制」"
        state.previewImage = newFrame
    }

    private enum FinishKind {
        case copy, save, pin, ocr, cancel
    }

    private func finish(with kind: FinishKind) {
        let handler = onComplete
        onComplete = nil

        if kind == .cancel {
            stop()
            handler?(.cancel)
            return
        }

        let finalImage = compositeStitchedImage()
        let scale = scaleFactor
        stop()

        guard let image = finalImage else {
            handler?(.cancel)
            return
        }

        switch kind {
        case .copy:
            let logical = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
            handler?(.copy(image, logicalSize: logical))
        case .save:
            handler?(.save(image))
        case .pin:
            handler?(.pin(image))
        case .ocr:
            handler?(.ocr(image))
        case .cancel:
            handler?(.cancel)
        }
    }

    private func compositeStitchedImage() -> CGImage? {
        guard !slices.isEmpty else { return nil }
        if slices.count == 1 {
            return slices[0].image
        }

        // Append sticky footer once from the last frame if one was detected
        var finalSlices = slices.map(\.image)
        if detectedBottomStaticPx > 4, let last = lastFrame {
            let footerY = max(0, last.height - detectedBottomStaticPx)
            let footerH = last.height - footerY
            if footerH > 0, let footer = last.cropping(to: CGRect(x: 0, y: footerY, width: baseWidthPx, height: footerH)) {
                finalSlices.append(footer)
            }
        }

        let totalHeight = min(maxStitchedPixelHeight, finalSlices.reduce(0) { $0 + $1.height })
        guard totalHeight > 0, baseWidthPx > 0 else { return finalSlices.first }

        let colorSpace = finalSlices[0].colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: baseWidthPx,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return finalSlices.first
        }

        // Draw top-to-bottom in standard CG bottom-left coordinates
        var currentTopY = 0
        for slice in finalSlices {
            let remaining = totalHeight - currentTopY
            guard remaining > 0 else { break }
            let drawH = min(slice.height, remaining)
            let cgY = totalHeight - currentTopY - drawH
            ctx.draw(slice, in: CGRect(x: 0, y: cgY, width: baseWidthPx, height: drawH))
            currentTopY += drawH
        }
        return ctx.makeImage()
    }

    /// Downsamples the middle 78% horizontal band (ignoring scrollbar on right) into a fast grayscale signature.
    private static func makeSignature(from image: CGImage) -> ScrollFrameSignature? {
        let cropX = Int(Double(image.width) * 0.10)
        let cropW = max(8, Int(Double(image.width) * 0.78))
        guard let middle = image.cropping(to: CGRect(x: cropX, y: 0, width: cropW, height: image.height)) else {
            return nil
        }

        let sigW = min(96, cropW)
        let sigH = max(32, min(420, image.height / 2))
        var pixels = [UInt8](repeating: 0, count: sigW * sigH)

        guard let ctx = CGContext(
            data: &pixels,
            width: sigW,
            height: sigH,
            bitsPerComponent: 8,
            bytesPerRow: sigW,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(middle, in: CGRect(x: 0, y: 0, width: sigW, height: sigH))
        return ScrollFrameSignature(width: sigW, height: sigH, rows: pixels)
    }
}
