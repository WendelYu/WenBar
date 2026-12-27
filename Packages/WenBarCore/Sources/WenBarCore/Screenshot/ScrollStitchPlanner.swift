import Foundation

/// Compact row-major grayscale representation of a captured frame for fast vertical scroll stitching.
public struct ScrollFrameSignature: Sendable, Equatable {
    public let width: Int
    public let height: Int
    /// Luminance bytes (0...255), length == `width * height`.
    public let rows: [UInt8]

    public init(width: Int, height: Int, rows: [UInt8]) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.rows = rows
    }

    public var isValid: Bool {
        width > 0 && height > 0 && rows.count >= width * height
    }
}

public struct ScrollStitchMatch: Sendable, Equatable {
    /// Positive downward scroll displacement in signature rows (pixels when unscaled).
    public let shiftRows: Int
    /// Mean absolute difference in 0...255 (lower is a stronger match).
    public let meanAbsoluteDiff: Double
    /// Detected sticky header height at top of frame.
    public let topStaticRows: Int
    /// Detected sticky footer height at bottom of frame.
    public let bottomStaticRows: Int

    public init(shiftRows: Int, meanAbsoluteDiff: Double, topStaticRows: Int, bottomStaticRows: Int) {
        self.shiftRows = shiftRows
        self.meanAbsoluteDiff = meanAbsoluteDiff
        self.topStaticRows = topStaticRows
        self.bottomStaticRows = bottomStaticRows
    }
}

/// Pure overlap matcher for zero-Accessibility manual scrolling capture.
/// Automatically detects sticky headers/footers and finds exact downward scroll displacement.
public enum ScrollStitchPlanner {
    /// Estimates downward scroll shift between `previous` and `current` frames.
    /// Returns `nil` when frames are identical (no scroll) or overlap confidence is too low.
    public static func matchDownwardScroll(
        previous: ScrollFrameSignature,
        current: ScrollFrameSignature,
        maxMeanDiff: Double = 14.0
    ) -> ScrollStitchMatch? {
        guard previous.isValid, current.isValid,
              previous.width == current.width,
              previous.height == current.height else {
            return nil
        }

        let w = previous.width
        let h = previous.height
        guard h >= 32, w >= 8 else { return nil }

        // 1. Check if frames are practically identical (user paused scrolling)
        let wholeDiff = bandMAD(previous: previous, current: current, prevStartY: 0, currStartY: 0, bandHeight: h, rowStride: 4)
        if wholeDiff < 1.8 {
            return nil
        }

        // 2. Detect sticky header at top and sticky footer at bottom (max 30% each)
        let maxSticky = h * 3 / 10
        var topStatic = 0
        while topStatic < maxSticky && rowMAD(previous: previous, current: current, y1: topStatic, y2: topStatic) < 2.5 {
            topStatic += 1
        }
        var bottomStatic = 0
        while bottomStatic < maxSticky
            && (h - 1 - bottomStatic) > topStatic + 20
            && rowMAD(previous: previous, current: current, y1: h - 1 - bottomStatic, y2: h - 1 - bottomStatic) < 2.5 {
            bottomStatic += 1
        }

        let contentTop = topStatic
        let contentBottom = h - bottomStatic
        let contentHeight = contentBottom - contentTop
        guard contentHeight >= 24 else { return nil }

        // 3. Pick a high-texture template strip near the lower part of the previous dynamic content.
        let stripHeight = max(14, min(48, contentHeight / 4))
        let maxShift = contentHeight - stripHeight - 2
        guard maxShift >= 3 else { return nil }

        let templatePrevY = chooseTemplateStartY(
            in: previous,
            minY: contentTop + max(4, contentHeight / 3),
            maxY: contentBottom - stripHeight,
            stripHeight: stripHeight
        )

        // When the viewport scrolls DOWN by `shift` rows, the content that was at `templatePrevY`
        // moves UP to `templatePrevY - shift` in the current frame.
        let maxValidShift = min(maxShift, templatePrevY - contentTop)
        guard maxValidShift >= 3 else { return nil }

        // Check every integer shift so sharp 1px text/UI lines are never skipped over.
        // Keep top-4 candidates and verify them across the broader dynamic overlap.
        var topCandidates: [(shift: Int, diff: Double)] = []
        topCandidates.reserveCapacity(5)

        for shift in 2...maxValidShift {
            let currY = templatePrevY - shift
            let diff = bandMAD(
                previous: previous,
                current: current,
                prevStartY: templatePrevY,
                currStartY: currY,
                bandHeight: stripHeight,
                rowStride: 2
            )
            if topCandidates.count < 4 || diff < topCandidates[topCandidates.count - 1].diff {
                topCandidates.append((shift, diff))
                topCandidates.sort { $0.diff < $1.diff }
                if topCandidates.count > 4 {
                    topCandidates.removeLast()
                }
            }
        }

        guard !topCandidates.isEmpty else { return nil }

        var refinedShift = topCandidates[0].shift
        var refinedDiff = Double.greatestFiniteMagnitude

        for cand in topCandidates {
            let candidate = cand.shift
            let overlapHeight = contentHeight - candidate
            let verifyHeight = min(overlapHeight, max(stripHeight, contentHeight / 2))
            let prevVerifyY = contentTop + candidate
            let currVerifyY = contentTop
            let diff = bandMAD(
                previous: previous,
                current: current,
                prevStartY: prevVerifyY,
                currStartY: currVerifyY,
                bandHeight: verifyHeight,
                rowStride: 1
            )
            if diff < refinedDiff {
                refinedDiff = diff
                refinedShift = candidate
            }
        }

        guard refinedDiff <= maxMeanDiff else { return nil }

        return ScrollStitchMatch(
            shiftRows: refinedShift,
            meanAbsoluteDiff: refinedDiff,
            topStaticRows: topStatic,
            bottomStaticRows: bottomStatic
        )
    }

    /// Prefers a strip with actual visual texture (variance) so flat solid backgrounds don't cause false shift matches.
    private static func chooseTemplateStartY(
        in frame: ScrollFrameSignature,
        minY: Int,
        maxY: Int,
        stripHeight: Int
    ) -> Int {
        guard maxY > minY else { return max(0, maxY) }
        var bestY = maxY
        var bestVariance = -1.0
        let step = max(4, stripHeight / 3)
        var y = maxY
        while y >= minY {
            let variance = stripContrast(in: frame, startY: y, height: stripHeight)
            if variance > bestVariance {
                bestVariance = variance
                bestY = y
            }
            y -= step
        }
        return bestY
    }

    private static func stripContrast(in frame: ScrollFrameSignature, startY: Int, height: Int) -> Double {
        let w = frame.width
        var accum = 0.0
        var count = 0
        var y = startY
        let endY = min(frame.height - 1, startY + height)
        while y < endY {
            let base = y * w
            let nextBase = (y + 1) * w
            var x = 0
            while x < w - 1 {
                let p = Int(frame.rows[base + x])
                let right = Int(frame.rows[base + x + 1])
                let down = Int(frame.rows[nextBase + x])
                accum += Double(abs(p - right) + abs(p - down))
                count += 1
                x += 2
            }
            y += 2
        }
        return count > 0 ? accum / Double(count) : 0
    }

    private static func rowMAD(
        previous: ScrollFrameSignature,
        current: ScrollFrameSignature,
        y1: Int,
        y2: Int
    ) -> Double {
        let w = previous.width
        let base1 = y1 * w
        let base2 = y2 * w
        var sum = 0
        for x in 0..<w {
            sum += abs(Int(previous.rows[base1 + x]) - Int(current.rows[base2 + x]))
        }
        return Double(sum) / Double(max(1, w))
    }

    private static func bandMAD(
        previous: ScrollFrameSignature,
        current: ScrollFrameSignature,
        prevStartY: Int,
        currStartY: Int,
        bandHeight: Int,
        rowStride: Int
    ) -> Double {
        let w = previous.width
        var sum = 0
        var samples = 0
        var offset = 0
        while offset < bandHeight {
            let b1 = (prevStartY + offset) * w
            let b2 = (currStartY + offset) * w
            for x in 0..<w {
                sum += abs(Int(previous.rows[b1 + x]) - Int(current.rows[b2 + x]))
            }
            samples += w
            offset += rowStride
        }
        return samples > 0 ? Double(sum) / Double(samples) : 255.0
    }
}
