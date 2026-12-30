import Cocoa
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import WenBarCore

/// Thread-safe, strongly retained cache for AppKit `NSFont` instances.
///
/// Avoids calling `NSFont.monospacedSystemFont(ofSize:weight:)` (and other font factories)
/// repeatedly inside hot `NSView.draw(_:)` paths. On macOS 26 (AppKit / UIFoundation / CoreText),
/// repeated calls to `+[NSFont monospacedSystemFontOfSize:weight:]` during layer-backed redraws
/// can race with `com.apple.CoreText.InitShapingGlyphs` and return a raw `NULL` (`0x0`) pointer
/// despite its non-optional Obj-C header, causing `CoreText` (`TAttributes::ApplyFont` ->
/// `CFDictionaryCreateMutableCopy`) to abort with `NSInvalidArgumentException`.
enum SafeAppKitFont {
    private struct CacheKey: Hashable {
        enum Kind: UInt8, Hashable {
            case system
            case monospaced
            case monospacedDigit
        }
        let kind: Kind
        let sizeTenths: Int
        let weightThousandths: Int
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [CacheKey: NSFont] = [:]

    static func system(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        cached(kind: .system, size: size, weight: weight) {
            NSFont.systemFont(ofSize: size, weight: weight)
        }
    }

    static func monospaced(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        cached(kind: .monospaced, size: size, weight: weight) {
            // Derive `.AppleSystemUIFontMonospaced` via genuinely optional `NSFontDescriptor` APIs
            // instead of `+[NSFont monospacedSystemFontOfSize:weight:]`, with explicit fallbacks.
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            if let desc = base.fontDescriptor.withDesign(.monospaced),
               let font = NSFont(descriptor: desc, size: size) {
                return font
            }
            let fallbackName = weight.rawValue >= NSFont.Weight.semibold.rawValue ? "Menlo-Bold" : "Menlo-Regular"
            return NSFont(name: fallbackName, size: size)
                ?? NSFont.userFixedPitchFont(ofSize: size)
                ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        }
    }

    static func monospacedDigit(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        cached(kind: .monospacedDigit, size: size, weight: weight) {
            NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        }
    }

    private static func cached(
        kind: CacheKey.Kind,
        size: CGFloat,
        weight: NSFont.Weight,
        builder: () -> NSFont
    ) -> NSFont {
        let key = CacheKey(
            kind: kind,
            sizeTenths: Int((size * 10).rounded()),
            weightThousandths: Int((weight.rawValue * 1000).rounded())
        )
        lock.lock()
        if let existing = cache[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let created = builder()
        lock.lock()
        if let existing = cache[key] {
            lock.unlock()
            return existing
        }
        cache[key] = created
        lock.unlock()
        return created
    }
}

/// Shared high-DPI drawing, mosaic generation, pixel sampling, and export renderer.
enum ScreenshotRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Crops `sourceImage` using display-local top-left coordinates `selectionRect`.
    static func cropImage(
        _ sourceImage: CGImage,
        displaySize: CGSize,
        selectionRect: CGRect
    ) -> CGImage? {
        guard displaySize.width > 0, displaySize.height > 0,
              selectionRect.width >= 1, selectionRect.height >= 1 else {
            return nil
        }
        let scaleX = CGFloat(sourceImage.width) / displaySize.width
        let scaleY = CGFloat(sourceImage.height) / displaySize.height

        let x = max(0, min(CGFloat(sourceImage.width - 1), floor(selectionRect.origin.x * scaleX)))
        let y = max(0, min(CGFloat(sourceImage.height - 1), floor(selectionRect.origin.y * scaleY)))
        let maxW = CGFloat(sourceImage.width) - x
        let maxH = CGFloat(sourceImage.height) - y
        let w = max(1, min(maxW, ceil(selectionRect.width * scaleX)))
        let h = max(1, min(maxH, ceil(selectionRect.height * scaleY)))

        return sourceImage.cropping(to: CGRect(x: x, y: y, width: w, height: h))
    }

    /// Generates a pixelated version of `sourceImage` for fast clipped mosaic brush/rect rendering.
    static func makePixelatedImage(from sourceImage: CGImage, pixelBlockSize: CGFloat) -> CGImage? {
        let clampedScale = max(4, pixelBlockSize)
        let ciImage = CIImage(cgImage: sourceImage)
        let extent = ciImage.extent

        guard let clampFilter = CIFilter(name: "CIAffineClamp") else { return nil }
        clampFilter.setValue(ciImage, forKey: kCIInputImageKey)
        clampFilter.setValue(CGAffineTransform.identity, forKey: kCIInputTransformKey)

        guard let clamped = clampFilter.outputImage,
              let pixellate = CIFilter(name: "CIPixellate") else {
            return nil
        }
        pixellate.setValue(clamped, forKey: kCIInputImageKey)
        pixellate.setValue(clampedScale, forKey: kCIInputScaleKey)
        pixellate.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)

        guard let output = pixellate.outputImage?.cropped(to: extent) else { return nil }
        return ciContext.createCGImage(output, from: extent)
    }

    /// Renders cropped region + all vector/text/mosaic annotations + optional rounded shadow beautification.
    static func renderFinalImage(
        sourceImage: CGImage,
        displaySize: CGSize,
        selectionRect: CGRect,
        annotations: [AnnotationItem],
        applyRoundedShadow: Bool,
        cornerRadius: CGFloat
    ) -> CGImage? {
        guard let cropped = cropImage(sourceImage, displaySize: displaySize, selectionRect: selectionRect) else {
            return nil
        }

        let scaleX = CGFloat(sourceImage.width) / max(1, displaySize.width)
        let scaleY = CGFloat(sourceImage.height) / max(1, displaySize.height)
        let pixelW = cropped.width
        let pixelH = cropped.height

        let colorSpace = sourceImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cropped
        }

        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // Base screenshot drawn upright in standard bottom-left CG coordinates.
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        if !annotations.isEmpty {
            // Pre-build pixelated caches per mosaic block size used.
            var mosaicCache: [Double: CGImage] = [:]
            for item in annotations where item.tool == .mosaic {
                let blockPt = item.strokeSize.mosaicBlockSize
                if mosaicCache[blockPt] == nil {
                    if let pix = makePixelatedImage(from: sourceImage, pixelBlockSize: CGFloat(blockPt) * scaleX) {
                        mosaicCache[blockPt] = pix
                    }
                }
            }

            // Flip into display-local top-left point space shifted by -selectionRect.origin.
            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(pixelH))
            ctx.scaleBy(x: scaleX, y: -scaleY)
            ctx.translateBy(x: -selectionRect.origin.x, y: -selectionRect.origin.y)

            let displayBounds = CGRect(origin: .zero, size: displaySize)
            for item in annotations {
                drawAnnotation(
                    item,
                    in: ctx,
                    displayBounds: displayBounds,
                    mosaicImageProvider: { blockPt in mosaicCache[blockPt] }
                )
            }
            ctx.restoreGState()
        }

        guard let composited = ctx.makeImage() else { return cropped }

        if applyRoundedShadow {
            let avgScale = (scaleX + scaleY) * 0.5
            return applyRoundedCornerShadow(
                to: composited,
                scale: avgScale,
                cornerRadius: cornerRadius
            ) ?? composited
        }
        return composited
    }

    /// Shared annotation drawing routine for both live flipped `NSView` and exported `CGContext`.
    /// Expects `ctx` to already have top-left origin coordinate transform in display points.
    static func drawAnnotation(
        _ item: AnnotationItem,
        in ctx: CGContext,
        displayBounds: CGRect,
        mosaicImageProvider: (Double) -> CGImage?
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let cgColor = CGColor(
            red: item.color.r,
            green: item.color.g,
            blue: item.color.b,
            alpha: item.color.a
        )
        let lineWidth = CGFloat(item.strokeSize.lineWidth)
        let start = CGPoint(x: item.startPoint.x, y: item.startPoint.y)
        let end = CGPoint(x: item.endPoint.x, y: item.endPoint.y)
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )

        switch item.tool {
        case .select:
            break

        case .rectangle:
            guard rect.width >= 1 || rect.height >= 1 else { break }
            let path = CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)
            if item.filled {
                ctx.setFillColor(cgColor.copy(alpha: 0.28) ?? cgColor)
                ctx.addPath(path)
                ctx.fillPath()
            }
            ctx.setStrokeColor(cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            ctx.addPath(path)
            ctx.strokePath()

        case .ellipse:
            guard rect.width >= 1 || rect.height >= 1 else { break }
            if item.filled {
                ctx.setFillColor(cgColor.copy(alpha: 0.28) ?? cgColor)
                ctx.fillEllipse(in: rect)
            }
            ctx.setStrokeColor(cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect)

        case .line:
            ctx.setStrokeColor(cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()

        case .arrow:
            drawArrow(from: start, to: end, color: cgColor, lineWidth: lineWidth, in: ctx)

        case .pen:
            drawSmoothFreehand(points: item.points, color: cgColor, lineWidth: lineWidth, alpha: 1.0, in: ctx)

        case .highlighter:
            drawSmoothFreehand(
                points: item.points,
                color: cgColor,
                lineWidth: CGFloat(item.strokeSize.highlighterWidth),
                alpha: 0.36,
                in: ctx
            )

        case .mosaic:
            guard let mosaicImage = mosaicImageProvider(item.strokeSize.mosaicBlockSize) else { break }
            if item.points.count >= 2 {
                let rawPath = makeFreehandPath(points: item.points)
                let strokeW = CGFloat(item.strokeSize.mosaicBlockSize * 2.2)
                let stroked = rawPath.copy(
                    strokingWithWidth: strokeW,
                    lineCap: .round,
                    lineJoin: .round,
                    miterLimit: 4
                )
                ctx.addPath(stroked)
                ctx.clip()
            } else if rect.width >= 2 && rect.height >= 2 {
                ctx.clip(to: rect)
            } else {
                break
            }
            drawCGImageTopLeft(mosaicImage, in: displayBounds, context: ctx)

        case .text:
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { break }
            drawTextLabel(
                trimmed,
                at: start,
                color: NSColor(red: item.color.r, green: item.color.g, blue: item.color.b, alpha: item.color.a),
                fontSize: CGFloat(item.strokeSize.fontSize),
                in: ctx
            )

        case .stepNumber:
            drawStepBadge(
                number: item.stepIndex,
                center: start,
                color: cgColor,
                radius: CGFloat(item.strokeSize.stepRadius),
                in: ctx
            )
        }
    }

    /// Draws a `CGImage` upright inside a flipped (top-left origin) `CGContext`.
    static func drawCGImageTopLeft(_ image: CGImage, in rect: CGRect, context ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.origin.x, y: rect.origin.y + rect.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    private static func drawArrow(
        from start: CGPoint,
        to end: CGPoint,
        color: CGColor,
        lineWidth: CGFloat,
        in ctx: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 3 else { return }

        let angle = atan2(dy, dx)
        let headLength = min(length * 0.55, max(12, lineWidth * 4.2))
        let headWidth = headLength * 0.72
        let tailWidth = max(1.6, lineWidth * 0.45)
        let neckWidth = max(3.0, lineWidth * 1.15)
        let neckLength = max(0, length - headLength * 0.78)

        let path = CGMutablePath()
        // Build tapered iShot-style arrow along +X axis then rotate & translate.
        let transform = CGAffineTransform(translationX: start.x, y: start.y)
            .rotated(by: angle)

        path.move(to: CGPoint(x: 0, y: -tailWidth * 0.5), transform: transform)
        path.addLine(to: CGPoint(x: neckLength, y: -neckWidth * 0.5), transform: transform)
        path.addLine(to: CGPoint(x: length - headLength, y: -headWidth * 0.5), transform: transform)
        path.addLine(to: CGPoint(x: length, y: 0), transform: transform)
        path.addLine(to: CGPoint(x: length - headLength, y: headWidth * 0.5), transform: transform)
        path.addLine(to: CGPoint(x: neckLength, y: neckWidth * 0.5), transform: transform)
        path.addLine(to: CGPoint(x: 0, y: tailWidth * 0.5), transform: transform)
        path.closeSubpath()

        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
    }

    private static func makeFreehandPath(points: [AnnotationPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: first.x, y: first.y))
        if points.count == 2 {
            path.addLine(to: CGPoint(x: points[1].x, y: points[1].y))
            return path
        }
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
            path.addQuadCurve(to: mid, control: CGPoint(x: prev.x, y: prev.y))
        }
        if let last = points.last {
            path.addLine(to: CGPoint(x: last.x, y: last.y))
        }
        return path
    }

    private static func drawSmoothFreehand(
        points: [AnnotationPoint],
        color: CGColor,
        lineWidth: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        guard points.count >= 2 else { return }
        let path = makeFreehandPath(points: points)
        ctx.setStrokeColor(color.copy(alpha: alpha) ?? color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawTextLabel(
        _ text: String,
        at origin: CGPoint,
        color: NSColor,
        fontSize: CGFloat,
        in ctx: CGContext
    ) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowOffset = NSSize(width: 0, height: 0)
        shadow.shadowBlurRadius = 3.0

        let attrs: [NSAttributedString.Key: Any] = [
            .font: SafeAppKitFont.system(ofSize: fontSize, weight: .semibold),
            .foregroundColor: color,
            .shadow: shadow
        ]
        (text as NSString).draw(at: origin, withAttributes: attrs)
    }

    private static func drawStepBadge(
        number: Int,
        center: CGPoint,
        color: CGColor,
        radius: CGFloat,
        in ctx: CGContext
    ) {
        let circleRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4, color: CGColor(gray: 0, alpha: 0.35))
        ctx.setFillColor(color)
        ctx.fillEllipse(in: circleRect)
        ctx.restoreGState()

        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: circleRect)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let label = "\(number)"
        let font = SafeAppKitFont.system(ofSize: radius * 1.15, weight: .bold)
        let textColor: NSColor = {
            if let comps = color.components, comps.count >= 3 {
                let lum = 0.299 * comps[0] + 0.587 * comps[1] + 0.114 * comps[2]
                return lum > 0.78 ? .black : .white
            }
            return .white
        }()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        let size = (label as NSString).size(withAttributes: attrs)
        let drawPoint = CGPoint(x: center.x - size.width * 0.5, y: center.y - size.height * 0.5)
        (label as NSString).draw(at: drawPoint, withAttributes: attrs)
    }

    static func applyRoundedCornerShadow(
        to image: CGImage,
        scale: CGFloat,
        cornerRadius: CGFloat
    ) -> CGImage? {
        let padding = max(16, round(24 * scale))
        let radius = max(4, round(cornerRadius * scale))
        let outW = image.width + Int(padding * 2)
        let outH = image.height + Int(padding * 2)

        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let imageRect = CGRect(
            x: padding,
            y: padding,
            width: CGFloat(image.width),
            height: CGFloat(image.height)
        )
        let clipPath = CGPath(roundedRect: imageRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Draw soft drop shadow
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -4 * scale),
            blur: 14 * scale,
            color: CGColor(gray: 0, alpha: 0.34)
        )
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.addPath(clipPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Draw rounded screenshot
        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()
        ctx.draw(image, in: imageRect)
        ctx.restoreGState()

        // Subtle crisp 0.5pt border highlight
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
        ctx.setLineWidth(max(1, 0.75 * scale))
        ctx.addPath(clipPath)
        ctx.strokePath()

        return ctx.makeImage()
    }

    /// Samples the RGB byte values at display-local top-left point `point`,
    /// explicitly converting into the configured target color space (sRGB or Display P3).
    static func samplePixelRGB(
        in image: CGImage,
        displaySize: CGSize,
        at point: CGPoint,
        colorSpace: ScreenshotColorSpaceOption = .sRGB
    ) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard displaySize.width > 0, displaySize.height > 0 else { return nil }
        let scaleX = CGFloat(image.width) / displaySize.width
        let scaleY = CGFloat(image.height) / displaySize.height
        let px = max(0, min(image.width - 1, Int(floor(point.x * scaleX))))
        let py = max(0, min(image.height - 1, Int(floor(point.y * scaleY))))

        guard let singlePixel = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return nil
        }

        let targetSpaceName = (colorSpace == .displayP3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        let targetSpace = CGColorSpace(name: targetSpaceName) ?? CGColorSpaceCreateDeviceRGB()

        var rgba: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: targetSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(singlePixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (rgba[0], rgba[1], rgba[2])
    }

    /// Extracts a small pixel patch centered around `point` for the zoom magnifier loupe.
    static func extractMagnifierPatch(
        in image: CGImage,
        displaySize: CGSize,
        around point: CGPoint,
        pixelRadius: Int = 9
    ) -> CGImage? {
        guard displaySize.width > 0, displaySize.height > 0 else { return nil }
        let scaleX = CGFloat(image.width) / displaySize.width
        let scaleY = CGFloat(image.height) / displaySize.height
        let cx = Int(floor(point.x * scaleX))
        let cy = Int(floor(point.y * scaleY))

        let size = pixelRadius * 2 + 1
        let startX = max(0, min(image.width - size, cx - pixelRadius))
        let startY = max(0, min(image.height - size, cy - pixelRadius))
        let clampedW = max(1, min(size, image.width - startX))
        let clampedH = max(1, min(size, image.height - startY))
        return image.cropping(to: CGRect(x: startX, y: startY, width: clampedW, height: clampedH))
    }

    /// Encodes `cgImage` using ImageIO so the embedded ICC Color Profile (sRGB / Display P3) is faithfully preserved.
    static func encode(
        cgImage: CGImage,
        format: ScreenshotImageFormat,
        jpegQuality: Double = 0.9
    ) -> Data? {
        let uti: CFString
        var properties: [CFString: Any] = [:]
        switch format {
        case .png:
            uti = UTType.png.identifier as CFString
        case .jpeg:
            uti = UTType.jpeg.identifier as CFString
            properties[kCGImageDestinationLossyCompressionQuality] = max(0.1, min(1.0, jpegQuality))
        case .tiff:
            uti = UTType.tiff.identifier as CFString
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, uti, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, properties.isEmpty ? nil : (properties as CFDictionary))
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    @MainActor
    static func copyToPasteboard(cgImage: CGImage, logicalSize: CGSize? = nil) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let size = logicalSize ?? CGSize(width: cgImage.width, height: cgImage.height)
        let nsImage = NSImage(cgImage: cgImage, size: size)
        pb.writeObjects([nsImage])
        if let pngData = encode(cgImage: cgImage, format: .png) {
            pb.setData(pngData, forType: .png)
        }
    }

    @MainActor
    static func playCaptureSound() {
        let sysPath = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        if FileManager.default.fileExists(atPath: sysPath),
           let sound = NSSound(contentsOfFile: sysPath, byReference: true) {
            sound.play()
        } else {
            NSSound(named: NSSound.Name("Tink"))?.play()
        }
    }
}
