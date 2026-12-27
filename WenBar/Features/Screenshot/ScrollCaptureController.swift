import Cocoa
import CoreImage
import CoreMedia
@preconcurrency import ScreenCaptureKit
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
    var totalPixelWidth: Int = 0
    var totalPixelHeight: Int = 0
    var receivedLiveFrames: Int = 0
    var statusText: String = "正在启动长截图流…"
    var isWarning: Bool = false
    var isAutoScrolling: Bool = false
    var isLimitReached: Bool = false
    var previewStitchedImage: CGImage?
    var previewVersion: Int = 0
}

private struct ScrollBorderOverlayView: View {
    @Bindable var state: ScrollCaptureState

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(
                style: StrokeStyle(lineWidth: 2.5, dash: [8, 5])
            )
            .foregroundStyle(state.isWarning ? Color.orange : Color.accentColor)
            .background(Color.clear)
    }
}

private struct ScrollLivePreviewView: View {
    @Bindable var state: ScrollCaptureState

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(state.isWarning ? Color.orange : (state.receivedLiveFrames > 0 ? Color.green : Color.yellow))
                    .frame(width: 7, height: 7)
                Text("实时长图预览")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(state.totalPixelHeight)px")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.cyan)
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        if let img = state.previewStitchedImage {
                            Image(decorative: img, scale: 2.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("scroll-preview-bottom")
                    }
                }
                .scrollIndicators(.visible)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onChange(of: state.previewVersion) { _, _ in
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo("scroll-preview-bottom", anchor: .bottom)
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.10, alpha: 0.92)))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.38), radius: 10, x: 0, y: 4)
        )
    }
}

private struct ScrollControlBarView: View {
    @Bindable var state: ScrollCaptureState
    let onToggleAutoScroll: () -> Void
    let onOCR: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCopy: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: state.isWarning ? "exclamationmark.triangle.fill" : "arrow.up.and.down.text.horizontal")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(state.isWarning ? Color.orange : Color.cyan)

                Text(state.statusText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(state.isWarning ? Color.orange : Color.white.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text("已拼接 \(state.stitchedFramesCount) 段 · \(state.totalPixelWidth)×\(state.totalPixelHeight)px")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
            }

            HStack(spacing: 6) {
                labeledActionBtn(
                    icon: state.isAutoScrolling ? "stop.circle.fill" : "play.circle.fill",
                    title: state.isAutoScrolling ? "停止滚动" : "自动滚动",
                    tint: state.isAutoScrolling ? .orange : .cyan,
                    action: onToggleAutoScroll
                )

                labeledActionBtn(icon: "text.viewfinder", title: "长图 OCR", tint: .purple, action: onOCR)
                labeledActionBtn(icon: "pin.fill", title: "贴图", tint: .orange, action: onPin)
                labeledActionBtn(icon: "square.and.arrow.down", title: "保存", tint: .white, action: onSave)

                Spacer(minLength: 8)

                Button(action: onCancel) {
                    Text("取消")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)

                Button(action: onCopy) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                        Text("完成并复制")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Color.green.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 0.95)))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.42), radius: 12, x: 0, y: 4)
        )
        .fixedSize()
    }

    private func labeledActionBtn(
        icon: String,
        title: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Off-main-actor serial frame stitcher driven by 24fps `SCStream` (with cached-filter `SCScreenshotManager` fallback).
/// Seeds frame 0 directly from the first live frame so all frames share 100% identical pixel dimensions & alignment.
private final class ScrollStreamStitcher: NSObject, SCStreamOutput, @unchecked Sendable {
    struct ProgressUpdate: Sendable {
        let framesCount: Int
        let receivedLiveFrames: Int
        let totalWidth: Int
        let totalHeight: Int
        let status: String
        let isWarning: Bool
        let isLimitReached: Bool
        let previewImage: CGImage?
    }

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let maxStitchedPixelHeight = 18_000

    private var slices: [CGImage] = []
    private var anchorFrame: CGImage
    private var anchorCoarseSig: ScrollFrameSignature?
    private var anchorFullResSig: ScrollFrameSignature?
    private var latestFrame: CGImage
    private var hasSeededFromLiveStream = false
    private var liveFrameCounter = 0

    private var baseWidthPx: Int
    private var baseHeightPx: Int
    private var detectedBottomStaticPx: Int = 0
    private var totalBodyHeightPx: Int
    private var unmatchedMovingStreak: Int = 0
    private var stationaryStreak: Int = 0
    private var lastPreviewAt: CFAbsoluteTime = 0

    let onProgress: @Sendable (ProgressUpdate) -> Void
    let onReachedBottomDuringAutoScroll: @Sendable () -> Void

    var isAutoScrollingFlag = false

    init(
        seedFrame: CGImage,
        onProgress: @escaping @Sendable (ProgressUpdate) -> Void,
        onReachedBottomDuringAutoScroll: @escaping @Sendable () -> Void
    ) {
        self.baseWidthPx = seedFrame.width
        self.baseHeightPx = seedFrame.height
        self.slices = [seedFrame]
        self.anchorFrame = seedFrame
        self.latestFrame = seedFrame
        self.totalBodyHeightPx = seedFrame.height
        self.onProgress = onProgress
        self.onReachedBottomDuringAutoScroll = onReachedBottomDuringAutoScroll
        super.init()
        self.anchorCoarseSig = Self.makeCoarseSignature(from: seedFrame)
        self.anchorFullResSig = Self.makeFullHeightSignature(from: seedFrame)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer) else { return }

        // Skip idle/blank/suspended status notifications from WindowServer
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if totalBodyHeightPx >= maxStitchedPixelHeight { return }

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let frame = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        ingestLiveFrame(frame)
    }

    /// Accepts a live `CGImage` either from `SCStream` or from the cached-filter `SCScreenshotManager` fallback.
    func ingestLiveFrame(_ rawFrame: CGImage) {
        if totalBodyHeightPx >= maxStitchedPixelHeight { return }
        liveFrameCounter += 1

        // Re-seed from the very first live frame so frame 0 and frame 1..N have 100% identical
        // width, height, color space, and sourceRect alignment (eliminating 1px rounding mismatches!).
        if !hasSeededFromLiveStream {
            hasSeededFromLiveStream = true
            baseWidthPx = rawFrame.width
            baseHeightPx = rawFrame.height
            slices = [rawFrame]
            anchorFrame = rawFrame
            latestFrame = rawFrame
            totalBodyHeightPx = rawFrame.height
            detectedBottomStaticPx = 0
            anchorCoarseSig = Self.makeCoarseSignature(from: rawFrame)
            anchorFullResSig = Self.makeFullHeightSignature(from: rawFrame)

            onProgress(ProgressUpdate(
                framesCount: 1,
                receivedLiveFrames: liveFrameCounter,
                totalWidth: baseWidthPx,
                totalHeight: totalBodyHeightPx,
                status: "长截图流已就绪 — 请在蓝框内向下滚动滚轮，或点击「自动滚动」",
                isWarning: false,
                isLimitReached: false,
                previewImage: rawFrame
            ))
            return
        }

        // Normalize any rare 1-2px dimension drift cleanly rather than silently dropping frames.
        guard let workingFrame = normalizeFrame(rawFrame, targetW: baseWidthPx, targetH: baseHeightPx) else {
            return
        }

        guard let prevCoarse = anchorCoarseSig,
              let newCoarse = Self.makeCoarseSignature(from: workingFrame) else {
            return
        }

        let verticalScaleRatio = Double(workingFrame.height) / Double(max(1, newCoarse.height))
        let minRows = max(2, Int(round(6.0 / max(0.5, verticalScaleRatio))))

        guard let match = ScrollStitchPlanner.matchDownwardScroll(
            previous: prevCoarse,
            current: newCoarse,
            minShiftRows: minRows,
            maxMeanDiff: 18.0
        ) else {
            let maxRowDiff = Self.maxSampledRowDiff(prevCoarse, newCoarse)
            if maxRowDiff < 10 {
                stationaryStreak += 1
                unmatchedMovingStreak = 0
                if isAutoScrollingFlag && stationaryStreak >= 20 {
                    stationaryStreak = 0
                    onReachedBottomDuringAutoScroll()
                }
            } else {
                stationaryStreak = 0
                unmatchedMovingStreak += 1
                if unmatchedMovingStreak == 8 {
                    onProgress(ProgressUpdate(
                        framesCount: slices.count,
                        receivedLiveFrames: liveFrameCounter,
                        totalWidth: baseWidthPx,
                        totalHeight: totalBodyHeightPx + detectedBottomStaticPx,
                        status: "滚动偏快或方向向上，请放慢速度向下匀速滚动",
                        isWarning: true,
                        isLimitReached: false,
                        previewImage: nil
                    ))
                }
            }
            return
        }

        stationaryStreak = 0
        unmatchedMovingStreak = 0

        let coarseShiftPx = max(4, Int(round(Double(match.shiftRows) * verticalScaleRatio)))
        let topStaticPx = Int(round(Double(match.topStaticRows) * verticalScaleRatio))
        let bottomStaticPx = Int(round(Double(match.bottomStaticRows) * verticalScaleRatio))

        // 1px exact full-resolution seam refinement so stitched text lines never tear or double!
        let newFullResSig = Self.makeFullHeightSignature(from: workingFrame)
        let exactShiftPx: Int
        if let prevFull = anchorFullResSig, let currFull = newFullResSig {
            exactShiftPx = ScrollStitchPlanner.refineExactShift(
                previous: prevFull,
                current: currFull,
                estimatedShift: coarseShiftPx,
                contentTop: topStaticPx,
                contentBottom: max(topStaticPx + 24, workingFrame.height - bottomStaticPx),
                searchRadius: max(4, Int(ceil(verticalScaleRatio * 1.5)))
            )
        } else {
            exactShiftPx = coarseShiftPx
        }

        let dynamicBottomY = max(topStaticPx + 6, workingFrame.height - bottomStaticPx)
        let stripStartY = max(topStaticPx, dynamicBottomY - exactShiftPx)
        let stripHeight = dynamicBottomY - stripStartY
        guard stripHeight >= 4 else { return }

        // Trim sticky footer out of initial seed frame once we detect a real sticky footer.
        if slices.count == 1 && bottomStaticPx > 4 {
            let trimmedH = max(8, slices[0].height - bottomStaticPx)
            if let trimmed = slices[0].cropping(to: CGRect(x: 0, y: 0, width: baseWidthPx, height: trimmedH)) {
                slices[0] = trimmed
                totalBodyHeightPx = trimmed.height
            }
        }

        guard let newStrip = workingFrame.cropping(
            to: CGRect(x: 0, y: stripStartY, width: baseWidthPx, height: stripHeight)
        ) else {
            return
        }

        slices.append(newStrip)
        detectedBottomStaticPx = bottomStaticPx
        totalBodyHeightPx += newStrip.height
        anchorFrame = workingFrame
        anchorCoarseSig = newCoarse
        anchorFullResSig = newFullResSig
        latestFrame = workingFrame

        let limitHit = totalBodyHeightPx >= maxStitchedPixelHeight
        let now = CFAbsoluteTimeGetCurrent()
        let shouldRebuildPreview = limitHit || slices.count <= 3 || (now - lastPreviewAt >= 0.14)
        var preview: CGImage? = nil
        if shouldRebuildPreview {
            lastPreviewAt = now
            preview = compositePreviewImage(maxWidth: 320)
        }

        let status = limitHit
            ? "已达单次长图最大高度（\(maxStitchedPixelHeight) px），请点击「完成并复制」"
            : "无缝拼接中… 继续向下滚动或随时点击「完成并复制」"

        onProgress(ProgressUpdate(
            framesCount: slices.count,
            receivedLiveFrames: liveFrameCounter,
            totalWidth: baseWidthPx,
            totalHeight: totalBodyHeightPx + detectedBottomStaticPx,
            status: status,
            isWarning: false,
            isLimitReached: limitHit,
            previewImage: preview
        ))
    }

    func hasReceivedLiveFrames() -> Bool {
        liveFrameCounter > 0
    }

    func buildFinalStitchedImage() -> CGImage? {
        compositeImage(targetWidth: baseWidthPx)
    }

    private func normalizeFrame(_ image: CGImage, targetW: Int, targetH: Int) -> CGImage? {
        if image.width == targetW && image.height == targetH {
            return image
        }
        if image.width >= targetW && image.height >= targetH {
            return image.cropping(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        }
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage()
    }

    private func compositePreviewImage(maxWidth: Int) -> CGImage? {
        let previewW = min(maxWidth, max(80, baseWidthPx))
        return compositeImage(targetWidth: previewW)
    }

    private func compositeImage(targetWidth: Int) -> CGImage? {
        guard !slices.isEmpty else { return nil }
        if slices.count == 1 && targetWidth == baseWidthPx {
            return slices[0]
        }

        var allSlices = slices
        if detectedBottomStaticPx > 4 {
            let footerY = max(0, latestFrame.height - detectedBottomStaticPx)
            let footerH = latestFrame.height - footerY
            if footerH > 0, let footer = latestFrame.cropping(to: CGRect(x: 0, y: footerY, width: baseWidthPx, height: footerH)) {
                allSlices.append(footer)
            }
        }

        let rawTotalHeight = min(maxStitchedPixelHeight, allSlices.reduce(0) { $0 + $1.height })
        guard rawTotalHeight > 0, baseWidthPx > 0 else { return allSlices.first }

        let scale = CGFloat(targetWidth) / CGFloat(baseWidthPx)
        let outW = max(1, targetWidth)
        let outH = max(1, Int(round(CGFloat(rawTotalHeight) * scale)))

        let colorSpace = allSlices[0].colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return allSlices.first
        }

        ctx.interpolationQuality = (targetWidth == baseWidthPx) ? .high : .low

        var currentTopRawY = 0
        for slice in allSlices {
            let remaining = rawTotalHeight - currentTopRawY
            guard remaining > 0 else { break }
            let drawRawH = min(slice.height, remaining)
            let scaledH = CGFloat(drawRawH) * scale
            let cgY = CGFloat(outH) - (CGFloat(currentTopRawY) * scale) - scaledH
            ctx.draw(slice, in: CGRect(x: 0, y: cgY, width: CGFloat(outW), height: scaledH))
            currentTopRawY += drawRawH
        }
        return ctx.makeImage()
    }

    private static func maxSampledRowDiff(_ a: ScrollFrameSignature, _ b: ScrollFrameSignature) -> Int {
        guard a.width == b.width, a.height == b.height, a.rows.count == b.rows.count else { return 255 }
        var maxD = 0
        let step = max(1, a.rows.count / 1500)
        var i = 0
        while i < a.rows.count {
            let d = abs(Int(a.rows[i]) - Int(b.rows[i]))
            if d > maxD { maxD = d }
            i += step
        }
        return maxD
    }

    /// Coarse grayscale signature (middle 78% horizontal band ignoring scrollbar, max 360 rows tall).
    private static func makeCoarseSignature(from image: CGImage) -> ScrollFrameSignature? {
        let cropX = Int(Double(image.width) * 0.10)
        let cropW = max(8, Int(Double(image.width) * 0.78))
        guard let middle = image.cropping(to: CGRect(x: cropX, y: 0, width: cropW, height: image.height)) else {
            return nil
        }

        let sigW = min(96, cropW)
        let sigH = max(32, min(360, image.height / 2))
        return renderGraySignature(from: middle, width: sigW, height: sigH)
    }

    /// Full vertical-resolution narrow grayscale strip (width=64, height=exact pixel height) for 1px seam refinement.
    private static func makeFullHeightSignature(from image: CGImage) -> ScrollFrameSignature? {
        let cropX = Int(Double(image.width) * 0.12)
        let cropW = max(8, Int(Double(image.width) * 0.74))
        guard let middle = image.cropping(to: CGRect(x: cropX, y: 0, width: cropW, height: image.height)) else {
            return nil
        }
        let sigW = min(64, cropW)
        return renderGraySignature(from: middle, width: sigW, height: image.height)
    }

    private static func renderGraySignature(from image: CGImage, width: Int, height: Int) -> ScrollFrameSignature? {
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ScrollFrameSignature(width: width, height: height, rows: pixels)
    }
}

/// Real-time 24fps `SCStream` scrolling capture controller with live stitched preview panel,
/// cached-filter fallback watchdog, and optional Accessibility-powered one-click auto-scrolling.
@MainActor
final class ScrollCaptureController {
    private let state = ScrollCaptureState()
    private var borderPanel: NSPanel?
    private var previewPanel: NSPanel?
    private var controlPanel: NSPanel?

    private var stream: SCStream?
    private var stitcher: ScrollStreamStitcher?
    private let streamQueue = DispatchQueue(label: "com.wenbar.scroll-capture.stream", qos: .userInteractive)

    private var fallbackPollingTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var autoScrollTask: Task<Void, Never>?
    private var escapeMonitor: Any?

    private var regionCGGlobalCenter: CGPoint = .zero
    private var scaleFactor: CGFloat = 2.0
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

        // Snap selectionRect cleanly to integer display points so SCStream sourceRect has zero subpixel blur
        let snappedRect = CGRect(
            x: max(0, floor(selectionRect.origin.x)),
            y: max(0, floor(selectionRect.origin.y)),
            width: max(20, min(snapshot.cgFrame.width - floor(selectionRect.origin.x), floor(selectionRect.width))),
            height: max(40, min(snapshot.cgFrame.height - floor(selectionRect.origin.y), floor(selectionRect.height)))
        )

        self.scaleFactor = snapshot.scaleFactor
        self.onComplete = onComplete
        self.regionCGGlobalCenter = CGPoint(
            x: snapshot.cgFrame.origin.x + snappedRect.midX,
            y: snapshot.cgFrame.origin.y + snappedRect.midY
        )

        guard let initialCrop = ScreenshotRenderer.cropImage(
            snapshot.image,
            displaySize: snapshot.appKitFrame.size,
            selectionRect: snappedRect
        ) else {
            onComplete(.cancel)
            return
        }

        state.stitchedFramesCount = 1
        state.receivedLiveFrames = 0
        state.totalPixelWidth = initialCrop.width
        state.totalPixelHeight = initialCrop.height
        state.statusText = "正在启动长截图流…"
        state.isWarning = false
        state.isAutoScrolling = false
        state.isLimitReached = false
        state.previewStitchedImage = initialCrop
        state.previewVersion = 1

        let screenRect = CGRect(
            x: snapshot.appKitFrame.origin.x + snappedRect.origin.x,
            y: snapshot.appKitFrame.maxY - snappedRect.maxY,
            width: snappedRect.width,
            height: snappedRect.height
        )

        setupBorderPanel(around: screenRect)
        setupPreviewPanel(beside: screenRect, in: snapshot.appKitFrame)
        setupControlPanel(anchoredTo: screenRect, in: snapshot.appKitFrame)
        installEscapeMonitor()

        let stitcher = ScrollStreamStitcher(
            seedFrame: initialCrop,
            onProgress: { [weak self] update in
                Task { @MainActor in
                    guard let self else { return }
                    self.state.stitchedFramesCount = update.framesCount
                    self.state.receivedLiveFrames = update.receivedLiveFrames
                    self.state.totalPixelWidth = update.totalWidth
                    self.state.totalPixelHeight = update.totalHeight
                    self.state.statusText = update.status
                    self.state.isWarning = update.isWarning
                    self.state.isLimitReached = update.isLimitReached
                    if let preview = update.previewImage {
                        self.state.previewStitchedImage = preview
                        self.state.previewVersion += 1
                    }
                    if update.isLimitReached {
                        self.stopAutoScroll()
                    }
                }
            },
            onReachedBottomDuringAutoScroll: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.stopAutoScroll()
                    self.state.statusText = "已自动滚动到底部，点击「完成并复制」即可保存长图"
                    self.state.isWarning = false
                }
            }
        )
        self.stitcher = stitcher

        let targetDisplayID = snapshot.displayID
        let targetScale = snapshot.scaleFactor

        Task { [weak self] in
            await self?.startCapturePipeline(
                displayID: targetDisplayID,
                localRect: snappedRect,
                scaleFactor: targetScale,
                colorSpace: colorSpace,
                outputDelegate: stitcher
            )
        }
    }

    func stop() {
        stopAutoScroll()
        watchdogTask?.cancel()
        watchdogTask = nil
        fallbackPollingTask?.cancel()
        fallbackPollingTask = nil

        if let activeStream = stream {
            stream = nil
            Task.detached {
                try? await activeStream.stopCapture()
            }
        }
        stitcher = nil

        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }

        borderPanel?.orderOut(nil)
        borderPanel?.close()
        borderPanel = nil

        previewPanel?.orderOut(nil)
        previewPanel?.close()
        previewPanel = nil

        controlPanel?.orderOut(nil)
        controlPanel?.close()
        controlPanel = nil

        state.previewStitchedImage = nil
    }

    private func startCapturePipeline(
        displayID: CGDirectDisplayID,
        localRect: CGRect,
        scaleFactor: CGFloat,
        colorSpace: ScreenshotColorSpaceOption,
        outputDelegate: ScrollStreamStitcher
    ) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                state.statusText = "未能启动长截图：未找到目标显示器"
                state.isWarning = true
                return
            }

            // Exclude our entire WenBar process so border/preview/control panels can NEVER contaminate frames!
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let ownApps = content.applications.filter { $0.processID == ownPID }
            let filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])

            let config = SCStreamConfiguration()
            config.sourceRect = localRect
            let rawW = max(2, Int(round(localRect.width * scaleFactor)))
            let rawH = max(2, Int(round(localRect.height * scaleFactor)))
            config.width = rawW - (rawW % 2)
            config.height = rawH - (rawH % 2)
            // CRITICAL: scalesToFit MUST be true when sourceRect is set so sourceRect maps edge-to-edge into width×height!
            config.scalesToFit = true
            config.showsCursor = false
            config.minimumFrameInterval = CMTime(value: 1, timescale: 24)
            config.queueDepth = 4
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = (colorSpace == .displayP3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB

            let newStream = SCStream(filter: filter, configuration: config, delegate: nil)
            try newStream.addStreamOutput(outputDelegate, type: .screen, sampleHandlerQueue: streamQueue)
            try await newStream.startCapture()
            self.stream = newStream

            // Watchdog: if SCStream delivers 0 frames within 750ms (e.g. static screen waiting for first dirty rect
            // or virtual display quirk), grab an immediate seed frame & start cached-filter fallback polling cleanly.
            watchdogTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(750))
                guard !Task.isCancelled, let self, self.isActive else { return }
                let gotFrames: Bool = self.streamQueue.sync { outputDelegate.hasReceivedLiveFrames() }
                if !gotFrames {
                    if let stalled = self.stream {
                        self.stream = nil
                        Task.detached { try? await stalled.stopCapture() }
                    }
                    self.startCachedFilterFallbackPolling(filter: filter, config: config, outputDelegate: outputDelegate)
                }
            }
        } catch {
            // If SCStream fails to start, fall back cleanly to cached-filter SCScreenshotManager polling
            state.statusText = "已切换兼容采样模式 — 请向下匀速滚动滚轮"
            state.isWarning = false
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                if let scDisplay = content.displays.first(where: { $0.displayID == displayID }) {
                    let ownPID = ProcessInfo.processInfo.processIdentifier
                    let ownApps = content.applications.filter { $0.processID == ownPID }
                    let filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
                    let config = SCStreamConfiguration()
                    config.sourceRect = localRect
                    let rawW = max(2, Int(round(localRect.width * scaleFactor)))
                    let rawH = max(2, Int(round(localRect.height * scaleFactor)))
                    config.width = rawW - (rawW % 2)
                    config.height = rawH - (rawH % 2)
                    config.scalesToFit = true
                    config.showsCursor = false
                    config.captureResolution = .best
                    config.pixelFormat = kCVPixelFormatType_32BGRA
                    config.colorSpaceName = (colorSpace == .displayP3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB
                    startCachedFilterFallbackPolling(filter: filter, config: config, outputDelegate: outputDelegate)
                }
            } catch {
                state.statusText = "长截图启动失败：\(error.localizedDescription)"
                state.isWarning = true
            }
        }
    }

    private struct CachedCaptureBox: @unchecked Sendable {
        let filter: SCContentFilter
        let config: SCStreamConfiguration
    }

    /// Ultra-lightweight fallback reusing the single pre-built `SCContentFilter` (~15-20ms per frame, zero window enumeration).
    private func startCachedFilterFallbackPolling(
        filter: SCContentFilter,
        config: SCStreamConfiguration,
        outputDelegate: ScrollStreamStitcher
    ) {
        fallbackPollingTask?.cancel()
        let box = CachedCaptureBox(filter: filter, config: config)
        let queue = streamQueue

        fallbackPollingTask = Task.detached(priority: .userInitiated) {
            while !Task.isCancelled {
                if let frame = try? await SCScreenshotManager.captureImage(
                    contentFilter: box.filter,
                    configuration: box.config
                ) {
                    queue.async {
                        outputDelegate.ingestLiveFrame(frame)
                    }
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    // MARK: - Optional Auto-Scroll (uses Accessibility only when user clicks "自动滚动")

    private func toggleAutoScroll() {
        if state.isAutoScrolling {
            stopAutoScroll()
            state.statusText = "已暂停自动滚动，可继续手动滚动或点击「完成并复制」"
            return
        }

        guard AccessibilityElementInspector.isTrusted() else {
            state.statusText = "「自动滚动」需要辅助功能权限（也可直接用鼠标滚轮手动拼接）"
            state.isWarning = true
            _ = AccessibilityElementInspector.requestPermissionAndOpenSettings()
            return
        }

        state.isAutoScrolling = true
        state.isWarning = false
        state.statusText = "正在自动匀速滚动拼接… 点击「停止滚动」或按 Esc 停止"

        let centerCG = regionCGGlobalCenter
        streamQueue.async { [weak stitcher] in
            stitcher?.isAutoScrollingFlag = true
        }

        CGWarpMouseCursorPosition(centerCG)

        autoScrollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled, let self, self.state.isAutoScrolling else { break }
                if let scrollEvent = CGEvent(
                    scrollWheelEvent2Source: nil,
                    units: .pixel,
                    wheelCount: 1,
                    wheel1: -32,
                    wheel2: 0,
                    wheel3: 0
                ) {
                    scrollEvent.location = centerCG
                    scrollEvent.post(tap: .cghidEventTap)
                }
            }
        }
    }

    private func stopAutoScroll() {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        state.isAutoScrolling = false
        streamQueue.async { [weak stitcher] in
            stitcher?.isAutoScrollingFlag = false
        }
    }

    // MARK: - Floating Panels Setup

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
        panel.contentView = NSHostingView(rootView: ScrollBorderOverlayView(state: state))
        panel.orderFrontRegardless()
        self.borderPanel = panel
    }

    private func setupPreviewPanel(beside screenRect: CGRect, in displayFrame: CGRect) {
        let previewW: CGFloat = 176
        let previewH: CGFloat = min(max(220, screenRect.height), min(540, displayFrame.height - 90))
        let gap: CGFloat = 12

        var x = screenRect.maxX + gap
        if x + previewW + 10 > displayFrame.maxX {
            let leftX = screenRect.minX - previewW - gap
            if leftX >= displayFrame.minX + 10 {
                x = leftX
            } else {
                x = displayFrame.maxX - previewW - 14
            }
        }
        var y = screenRect.maxY - previewH
        y = max(displayFrame.minY + 70, min(y, displayFrame.maxY - previewH - 12))

        let panel = NSPanel(
            contentRect: CGRect(x: round(x), y: round(y), width: previewW, height: round(previewH)),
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
        panel.contentView = NSHostingView(rootView: ScrollLivePreviewView(state: state))
        panel.orderFrontRegardless()
        self.previewPanel = panel
    }

    private func setupControlPanel(anchoredTo screenRect: CGRect, in displayFrame: CGRect) {
        let controls = ScrollControlBarView(
            state: state,
            onToggleAutoScroll: { [weak self] in self?.toggleAutoScroll() },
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
            if event.keyCode == 53 {
                Task { @MainActor in
                    self?.finish(with: .cancel)
                }
            }
        }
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

        stopAutoScroll()
        let finalImage: CGImage? = streamQueue.sync {
            stitcher?.buildFinalStitchedImage()
        }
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
}
