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
    /// Positive downward scroll displacement in signature rows.
    public let shiftRows: Int
    /// Mean absolute difference in 0...255 (lower is a stronger match).
    public let meanAbsoluteDiff: Double
    /// Pearson normalized cross-correlation in -1...1 (higher is stronger; ~0.95-1.0 for clean scroll).
    public let correlation: Double
    /// Detected sticky header height at top of frame (excluding blank margins).
    public let topStaticRows: Int
    /// Detected sticky footer height at bottom of frame (excluding blank margins).
    public let bottomStaticRows: Int

    public init(
        shiftRows: Int,
        meanAbsoluteDiff: Double,
        correlation: Double = 1.0,
        topStaticRows: Int,
        bottomStaticRows: Int
    ) {
        self.shiftRows = shiftRows
        self.meanAbsoluteDiff = meanAbsoluteDiff
        self.correlation = correlation
        self.topStaticRows = topStaticRows
        self.bottomStaticRows = bottomStaticRows
    }
}

/// High-precision vertical overlap matcher for scrolling capture.
/// Uses active-row change detection + Pearson Normalized Cross-Correlation (NCC) so it works
/// reliably even on 95%-blank sparse webpages, WeChat chats, dark-mode IDEs, and dense photos.
public enum ScrollStitchPlanner {
    /// Estimates downward scroll shift between `previous` and `current` frames.
    /// Returns `nil` when frames are identical, scrolled upward, or overlap confidence is too low.
    public static func matchDownwardScroll(
        previous: ScrollFrameSignature,
        current: ScrollFrameSignature,
        minShiftRows: Int = 2,
        maxMeanDiff: Double = 18.0
    ) -> ScrollStitchMatch? {
        guard previous.isValid, current.isValid,
              previous.width == current.width,
              previous.height == current.height else {
            return nil
        }

        let w = previous.width
        let h = previous.height
        guard h >= 32, w >= 8 else { return nil }

        // 1. Detect rows that actually changed (handles 95%-blank pages where global MAD is tiny!).
        var changedRows = [Bool](repeating: false, count: h)
        var totalChangedRowCount = 0
        for y in 0..<h {
            let (mad, maxPxDiff) = rowDiffStats(previous: previous, current: current, y1: y, y2: y)
            if maxPxDiff >= 10 || mad >= 1.2 {
                changedRows[y] = true
                totalChangedRowCount += 1
            }
        }
        // Stationary / idle frame
        guard totalChangedRowCount >= 3 else { return nil }

        // 2. Detect genuine sticky header / footer:
        // Only unchanged rows strictly above the first changed row (or below the last changed row)
        // that actually have visual texture/edges count as sticky UI chrome (never solid white/dark margins!).
        let maxSticky = h * 30 / 100
        var topUnchanged = 0
        while topUnchanged < maxSticky && !changedRows[topUnchanged] {
            topUnchanged += 1
        }
        var topStatic = topUnchanged
        while topStatic > 0 && rowHorizontalContrast(in: previous, y: topStatic - 1) < 1.2 {
            topStatic -= 1
        }
        if topStatic < 4 { topStatic = 0 }

        var bottomUnchanged = 0
        while bottomUnchanged < maxSticky
            && (h - 1 - bottomUnchanged) > topStatic + 24
            && !changedRows[h - 1 - bottomUnchanged] {
            bottomUnchanged += 1
        }
        var bottomStatic = bottomUnchanged
        while bottomStatic > 0 && rowHorizontalContrast(in: previous, y: h - bottomStatic) < 1.2 {
            bottomStatic -= 1
        }
        if bottomStatic < 4 { bottomStatic = 0 }

        let contentTop = topStatic
        let contentBottom = h - bottomStatic
        let contentHeight = contentBottom - contentTop
        guard contentHeight >= 24 else { return nil }

        // 3. Pick the lowest textured template band in the dynamic viewport so even huge
        // downward swipes (up to ~80% of viewport height) stay inside the next frame!
        let stripHeight = max(14, min(40, contentHeight / 5))
        let searchMinY = contentTop + max(3, contentHeight * 25 / 100)
        let searchMaxY = contentBottom - stripHeight
        guard searchMaxY >= searchMinY else { return nil }

        let (templatePrevY, templateRange) = chooseLowestTexturedStrip(
            in: previous,
            minY: searchMinY,
            maxY: searchMaxY,
            stripHeight: stripHeight
        )
        // Only reject completely flat single-color rectangles (max - min < 8 across entire dynamic region)
        guard templateRange >= 8 else { return nil }

        let effectiveMinShift = max(2, minShiftRows)
        let maxValidShift = min(contentHeight - stripHeight - 2, templatePrevY - contentTop)
        guard maxValidShift >= effectiveMinShift else { return nil }

        // 4. Exhaustive 1-row-step coarse search over the template strip.
        var topCandidates: [(shift: Int, mad: Double)] = []
        topCandidates.reserveCapacity(9)

        for shift in effectiveMinShift...maxValidShift {
            let currY = templatePrevY - shift
            let mad = bandMAD(
                previous: previous,
                current: current,
                prevStartY: templatePrevY,
                currStartY: currY,
                bandHeight: stripHeight,
                rowStride: 2
            )
            if topCandidates.count < 8 || mad < topCandidates[topCandidates.count - 1].mad {
                topCandidates.append((shift, mad))
                topCandidates.sort { $0.mad < $1.mad }
                if topCandidates.count > 8 {
                    topCandidates.removeLast()
                }
            }
        }

        guard !topCandidates.isEmpty else { return nil }

        // 5. Full-overlap verification using Pearson Normalized Cross-Correlation (NCC) + MAD.
        // NCC is completely invariant to text sparsity (3% text vs 100% photo) and window brightness shifts!
        var bestShift = topCandidates[0].shift
        var bestNCC = -2.0
        var bestMAD = Double.greatestFiniteMagnitude
        var bestScore = -Double.greatestFiniteMagnitude

        for cand in topCandidates {
            let candidate = cand.shift
            let overlapHeight = contentHeight - candidate
            guard overlapHeight >= stripHeight else { continue }
            let prevVerifyY = contentTop + candidate
            let currVerifyY = contentTop

            let stats = bandCorrelationAndMAD(
                previous: previous,
                current: current,
                prevStartY: prevVerifyY,
                currStartY: currVerifyY,
                bandHeight: overlapHeight
            )
            // Combine high NCC with low MAD
            let score = stats.ncc - (stats.mad / 120.0)
            if score > bestScore {
                bestScore = score
                bestNCC = stats.ncc
                bestMAD = stats.mad
                bestShift = candidate
            }
        }

        guard bestMAD <= maxMeanDiff, bestNCC >= 0.78 else { return nil }

        // 6. Compare against shift=0 AND upward scroll shifts (guards against stationary flicker,
        // upward trackpad rubber-band bounce, and periodic repeating lists falsely matching downward).
        let zeroStats = bandCorrelationAndMAD(
            previous: previous,
            current: current,
            prevStartY: contentTop,
            currStartY: contentTop,
            bandHeight: contentHeight
        )
        let clearlyBetterThanZero = (bestNCC > zeroStats.ncc + 0.03) || (bestMAD < zeroStats.mad * 0.80)
        guard clearlyBetterThanZero else { return nil }

        // Check if an upward scroll (negative shift) explains the frame transition equally well or better
        let maxUpCheck = min(contentHeight / 2, max(bestShift, 48))
        if maxUpCheck >= effectiveMinShift {
            var upBestMAD = Double.greatestFiniteMagnitude
            var upBestShift = 0
            let upTemplateY = contentTop
            let upStripH = min(stripHeight, contentHeight - maxUpCheck - 2)
            if upStripH >= 12 {
                for upShift in effectiveMinShift...maxUpCheck {
                    let mad = bandMAD(
                        previous: previous,
                        current: current,
                        prevStartY: upTemplateY,
                        currStartY: upTemplateY + upShift,
                        bandHeight: upStripH,
                        rowStride: 2
                    )
                    if mad < upBestMAD {
                        upBestMAD = mad
                        upBestShift = upShift
                    }
                }
                if upBestShift > 0 {
                    let upStats = bandCorrelationAndMAD(
                        previous: previous,
                        current: current,
                        prevStartY: contentTop,
                        currStartY: contentTop + upBestShift,
                        bandHeight: contentHeight - upBestShift
                    )
                    if upStats.ncc >= bestNCC - 0.015 && upStats.mad <= bestMAD + 1.0 {
                        return nil
                    }
                }
            }
        }

        return ScrollStitchMatch(
            shiftRows: bestShift,
            meanAbsoluteDiff: bestMAD,
            correlation: bestNCC,
            topStaticRows: topStatic,
            bottomStaticRows: bottomStatic
        )
    }

    /// Refines an estimated full-resolution pixel shift within `±searchRadius` pixels
    /// using full-resolution 1:1 grayscale bands so stitched seams have 0px quantization tearing.
    public static func refineExactShift(
        previous: ScrollFrameSignature,
        current: ScrollFrameSignature,
        estimatedShift: Int,
        contentTop: Int,
        contentBottom: Int,
        searchRadius: Int = 5
    ) -> Int {
        guard previous.isValid, current.isValid,
              previous.width == current.width,
              previous.height == current.height else {
            return estimatedShift
        }
        let contentHeight = contentBottom - contentTop
        guard contentHeight >= 24 else { return estimatedShift }

        let low = max(1, estimatedShift - searchRadius)
        let high = min(contentHeight - 12, estimatedShift + searchRadius)
        guard low <= high else { return estimatedShift }

        var bestShift = estimatedShift
        var bestMAD = Double.greatestFiniteMagnitude

        for candidate in low...high {
            let overlap = contentHeight - candidate
            let verifyH = min(overlap, 240)
            let prevStart = contentTop + candidate
            let currStart = contentTop
            let mad = bandMAD(
                previous: previous,
                current: current,
                prevStartY: prevStart,
                currStartY: currStart,
                bandHeight: verifyH,
                rowStride: 2
            )
            if mad < bestMAD {
                bestMAD = mad
                bestShift = candidate
            }
        }
        return bestShift
    }

    /// Prefers the lowest strip with sufficient visual texture so large downward scrolls
    /// never push the template off the top edge of the next frame.
    private static func chooseLowestTexturedStrip(
        in frame: ScrollFrameSignature,
        minY: Int,
        maxY: Int,
        stripHeight: Int
    ) -> (y: Int, dynamicRange: Int) {
        guard maxY > minY else {
            let y = max(0, maxY)
            return (y, stripStats(in: frame, startY: y, height: stripHeight).range)
        }
        var bestFallbackY = maxY
        var bestFallbackEnergy = -1.0
        var bestFallbackRange = 0
        let step = max(3, stripHeight / 3)
        var y = maxY
        while y >= minY {
            let s = stripStats(in: frame, startY: y, height: stripHeight)
            if s.range >= 24 && s.energy >= 0.8 {
                return (y, s.range)
            }
            if s.energy > bestFallbackEnergy {
                bestFallbackEnergy = s.energy
                bestFallbackRange = s.range
                bestFallbackY = y
            }
            y -= step
        }
        return (bestFallbackY, bestFallbackRange)
    }

    private static func stripStats(in frame: ScrollFrameSignature, startY: Int, height: Int) -> (energy: Double, range: Int) {
        let w = frame.width
        var accum = 0
        var count = 0
        var minV = 255
        var maxV = 0
        var y = startY
        let endY = min(frame.height - 1, startY + height)
        while y < endY {
            let base = y * w
            let nextBase = (y + 1) * w
            var x = 0
            while x < w - 1 {
                let p = Int(frame.rows[base + x])
                if p < minV { minV = p }
                if p > maxV { maxV = p }
                let right = Int(frame.rows[base + x + 1])
                let down = Int(frame.rows[nextBase + x])
                accum += abs(p - right) + abs(p - down)
                count += 1
                x += 2
            }
            y += 2
        }
        let energy = count > 0 ? Double(accum) / Double(count) : 0
        return (energy, max(0, maxV - minV))
    }

    private static func rowHorizontalContrast(in frame: ScrollFrameSignature, y: Int) -> Double {
        let w = frame.width
        guard y >= 0, y < frame.height, w >= 2 else { return 0 }
        let base = y * w
        var accum = 0
        for x in 0..<(w - 1) {
            accum += abs(Int(frame.rows[base + x]) - Int(frame.rows[base + x + 1]))
        }
        return Double(accum) / Double(w - 1)
    }

    private static func rowDiffStats(
        previous: ScrollFrameSignature,
        current: ScrollFrameSignature,
        y1: Int,
        y2: Int
    ) -> (mad: Double, maxDiff: Int) {
        let w = previous.width
        let base1 = y1 * w
        let base2 = y2 * w
        var sum = 0
        var maxD = 0
        for x in 0..<w {
            let d = abs(Int(previous.rows[base1 + x]) - Int(current.rows[base2 + x]))
            sum += d
            if d > maxD { maxD = d }
        }
        return (Double(sum) / Double(max(1, w)), maxD)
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

    private static func bandCorrelationAndMAD(
        previous: ScrollFrameSignature,
        current: ScrollFrameSignature,
        prevStartY: Int,
        currStartY: Int,
        bandHeight: Int
    ) -> (ncc: Double, mad: Double) {
        let w = previous.width
        let rowStride = bandHeight > 120 ? 2 : 1
        var n = 0.0
        var sumX = 0.0
        var sumY = 0.0
        var sumXX = 0.0
        var sumYY = 0.0
        var sumXY = 0.0
        var sumAbs = 0.0

        var offset = 0
        while offset < bandHeight {
            let b1 = (prevStartY + offset) * w
            let b2 = (currStartY + offset) * w
            for x in 0..<w {
                let vx = Double(previous.rows[b1 + x])
                let vy = Double(current.rows[b2 + x])
                sumX += vx
                sumY += vy
                sumXX += vx * vx
                sumYY += vy * vy
                sumXY += vx * vy
                sumAbs += abs(vx - vy)
                n += 1.0
            }
            offset += rowStride
        }

        guard n > 0 else { return (-1, 255) }
        let mad = sumAbs / n
        let cov = n * sumXY - sumX * sumY
        let varX = n * sumXX - sumX * sumX
        let varY = n * sumYY - sumY * sumY
        let denom = sqrt(max(0, varX) * max(0, varY))
        if denom < 1e-6 {
            // Both bands are flat solid color -> match only if identical
            return (mad < 2.0 ? 0.5 : -1.0, mad)
        }
        return (cov / denom, mad)
    }
}
