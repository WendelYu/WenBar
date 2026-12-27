import Foundation

public enum OCRRecognitionMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case document
    case code
    case table

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .document: return "文档"
        case .code: return "代码"
        case .table: return "表格"
        }
    }

    public var usesLanguageCorrection: Bool {
        self != .code
    }
}

public struct OCRTextBlock: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    public let confidence: Float
    /// Normalized 0...1 coordinates using top-left origin (x right, y down).
    public let boundingBox: ScreenshotRect

    public init(
        id: UUID = UUID(),
        text: String,
        confidence: Float,
        boundingBox: ScreenshotRect
    ) {
        self.id = id
        self.text = text
        self.confidence = confidence
        self.boundingBox = boundingBox
    }
}

public struct OCRBarcodeItem: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let payload: String
    public let symbology: String

    public init(id: UUID = UUID(), payload: String, symbology: String) {
        self.id = id
        self.payload = payload
        self.symbology = symbology
    }

    public var webURL: URL? {
        guard let url = URL(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}

public struct OCRRecognitionOutput: Sendable, Equatable {
    public let blocks: [OCRTextBlock]
    public let barcodes: [OCRBarcodeItem]
    public let rawLineText: String
    public let mergedParagraphText: String
    public let codeFormattedText: String
    public let tableMarkdownText: String
    public let tableTSVText: String
    public let durationMilliseconds: Int
    public let engineName: String
    public let averageConfidence: Float

    public init(
        blocks: [OCRTextBlock],
        barcodes: [OCRBarcodeItem] = [],
        rawLineText: String,
        mergedParagraphText: String,
        codeFormattedText: String? = nil,
        tableMarkdownText: String? = nil,
        tableTSVText: String? = nil,
        durationMilliseconds: Int,
        engineName: String = "Apple Vision（本地离线）",
        averageConfidence: Float? = nil
    ) {
        self.blocks = blocks
        self.barcodes = barcodes
        self.rawLineText = rawLineText
        self.mergedParagraphText = mergedParagraphText
        self.codeFormattedText = codeFormattedText ?? rawLineText
        self.tableMarkdownText = tableMarkdownText ?? rawLineText
        self.tableTSVText = tableTSVText ?? rawLineText
        self.durationMilliseconds = durationMilliseconds
        self.engineName = engineName
        if let averageConfidence {
            self.averageConfidence = averageConfidence
        } else if blocks.isEmpty {
            self.averageConfidence = 0
        } else {
            self.averageConfidence = blocks.reduce(0) { $0 + $1.confidence } / Float(blocks.count)
        }
    }

    public var isEmpty: Bool {
        rawLineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && barcodes.isEmpty
    }

    public func preferredText(mode: OCRRecognitionMode = .document, smartMerge: Bool) -> String {
        switch mode {
        case .document:
            return smartMerge ? mergedParagraphText : rawLineText
        case .code:
            return codeFormattedText
        case .table:
            return tableMarkdownText
        }
    }
}

/// Reading-order sorting and smart paragraph/code/table reconstruction for OCR observations.
public enum OCRTextLayoutEngine {
    public struct FormattedResult: Sendable, Equatable {
        public let rawLineText: String
        public let mergedParagraphText: String
        public let codeFormattedText: String
        public let tableMarkdownText: String
        public let tableTSVText: String
    }

    private struct VisualLine {
        var blocks: [OCRTextBlock]
        var minY: Double
        var maxY: Double
        var minX: Double
        var maxX: Double

        var midY: Double { (minY + maxY) / 2 }
        var height: Double { max(0.0001, maxY - minY) }
        var width: Double { max(0, maxX - minX) }

        mutating func add(_ block: OCRTextBlock) {
            blocks.append(block)
            minY = min(minY, block.boundingBox.minY)
            maxY = max(maxY, block.boundingBox.maxY)
            minX = min(minX, block.boundingBox.minX)
            maxX = max(maxX, block.boundingBox.maxX)
        }

        func joinedText() -> String {
            let sorted = blocks.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            var result = ""
            var previous: OCRTextBlock?

            for block in sorted {
                let piece = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !piece.isEmpty else { continue }
                if let prev = previous {
                    let gap = block.boundingBox.minX - prev.boundingBox.maxX
                    let avgHeight = (prev.boundingBox.height + block.boundingBox.height) / 2
                    let shouldInsertTabLikeSpace = gap > avgHeight * 1.4
                    if shouldInsertTabLikeSpace {
                        result += "  "
                    } else if shouldInsertSpace(between: result, and: piece) {
                        result += " "
                    }
                }
                result += piece
                previous = block
            }
            return result
        }
    }

    public static func format(blocks: [OCRTextBlock]) -> FormattedResult {
        let nonEmpty = blocks.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmpty.isEmpty else {
            return FormattedResult(
                rawLineText: "",
                mergedParagraphText: "",
                codeFormattedText: "",
                tableMarkdownText: "",
                tableTSVText: ""
            )
        }

        let fullLines = buildVisualLines(from: nonEmpty)
        let codeText = formatCodeLines(lines: fullLines)
        let (mdTable, tsvTable) = formatTable(lines: fullLines)

        // For Document reading order, detect clean two-column layouts (e.g. papers / side-by-side panels)
        // so left column reads completely before right column instead of scrambling across columns.
        if let split = splitTwoColumnDocument(nonEmpty) {
            var docRawParts: [String] = []
            var docMergedParts: [String] = []
            for group in [split.header, split.left, split.right] where !group.isEmpty {
                let gLines = buildVisualLines(from: group)
                let gTexts = gLines.map { $0.joinedText() }
                docRawParts.append(gTexts.joined(separator: "\n"))
                docMergedParts.append(mergeParagraphs(lines: gLines, texts: gTexts))
            }
            return FormattedResult(
                rawLineText: docRawParts.joined(separator: "\n\n"),
                mergedParagraphText: docMergedParts.joined(separator: "\n\n"),
                codeFormattedText: codeText,
                tableMarkdownText: mdTable,
                tableTSVText: tsvTable
            )
        }

        let lineTexts = fullLines.map { $0.joinedText() }
        let rawLineText = lineTexts.joined(separator: "\n")
        let merged = mergeParagraphs(lines: fullLines, texts: lineTexts)
        return FormattedResult(
            rawLineText: rawLineText,
            mergedParagraphText: merged,
            codeFormattedText: codeText,
            tableMarkdownText: mdTable,
            tableTSVText: tsvTable
        )
    }

    private static func buildVisualLines(from blocks: [OCRTextBlock]) -> [VisualLine] {
        let topSorted = blocks.sorted {
            if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.002 {
                return $0.boundingBox.midY < $1.boundingBox.midY
            }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }

        var lines: [VisualLine] = []
        for block in topSorted {
            let box = block.boundingBox
            if let idx = lines.firstIndex(where: { line in
                let overlapTop = max(line.minY, box.minY)
                let overlapBottom = min(line.maxY, box.maxY)
                let overlap = max(0, overlapBottom - overlapTop)
                let minH = max(0.0001, min(line.height, box.height))
                return (overlap / minH) >= 0.45 || abs(line.midY - box.midY) <= minH * 0.35
            }) {
                lines[idx].add(block)
            } else {
                lines.append(VisualLine(
                    blocks: [block],
                    minY: box.minY,
                    maxY: box.maxY,
                    minX: box.minX,
                    maxX: box.maxX
                ))
            }
        }
        lines.sort { $0.minY < $1.minY }
        return lines
    }

    private struct TwoColumnSplit {
        let header: [OCRTextBlock]
        let left: [OCRTextBlock]
        let right: [OCRTextBlock]
    }

    /// Detects a clean vertical gutter splitting a two-column document (only when both columns have multi-line paragraphs).
    private static func splitTwoColumnDocument(_ blocks: [OCRTextBlock]) -> TwoColumnSplit? {
        guard blocks.count >= 8 else { return nil }

        // Sweep candidate gutter X positions across the central region [0.30, 0.70]
        var bestGutterX: Double?
        var bestGapWidth: Double = 0

        for step in 30...70 {
            let gx = Double(step) / 100.0
            let crossing = blocks.filter { $0.boundingBox.minX < gx && $0.boundingBox.maxX > gx }
            // Allow at most 2 full-width title/header blocks crossing the gutter near the very top
            if crossing.count > 2 { continue }
            if crossing.contains(where: { $0.boundingBox.minY > 0.25 }) { continue }

            let leftSide = blocks.filter { $0.boundingBox.maxX <= gx }
            let rightSide = blocks.filter { $0.boundingBox.minX >= gx }
            guard leftSide.count >= 4, rightSide.count >= 4 else { continue }

            let leftMaxX = leftSide.map(\.boundingBox.maxX).max() ?? 0
            let rightMinX = rightSide.map(\.boundingBox.minX).min() ?? 1
            let gap = rightMinX - leftMaxX
            guard gap >= 0.045 else { continue }

            // Ensure both columns actually span overlapping vertical ranges (not just left-aligned & right-aligned single lines)
            let leftMinY = leftSide.map(\.boundingBox.minY).min() ?? 0
            let leftMaxY = leftSide.map(\.boundingBox.maxY).max() ?? 0
            let rightMinY = rightSide.map(\.boundingBox.minY).min() ?? 0
            let rightMaxY = rightSide.map(\.boundingBox.maxY).max() ?? 0
            let vOverlap = min(leftMaxY, rightMaxY) - max(leftMinY, rightMinY)
            guard vOverlap >= 0.18 else { continue }

            // Avoid splitting key-value tables: require left and right columns to each contain multi-word/longer lines
            let leftAvgW = leftSide.map(\.boundingBox.width).reduce(0, +) / Double(leftSide.count)
            let rightAvgW = rightSide.map(\.boundingBox.width).reduce(0, +) / Double(rightSide.count)
            guard leftAvgW >= 0.16, rightAvgW >= 0.16 else { continue }

            if gap > bestGapWidth {
                bestGapWidth = gap
                bestGutterX = (leftMaxX + rightMinX) * 0.5
            }
        }

        guard let gutterX = bestGutterX else { return nil }
        let header = blocks.filter { $0.boundingBox.minX < gutterX && $0.boundingBox.maxX > gutterX }
        let left = blocks.filter { $0.boundingBox.maxX <= gutterX }
        let right = blocks.filter { $0.boundingBox.minX >= gutterX }
        return TwoColumnSplit(header: header, left: left, right: right)
    }

    /// Reconstructs relative left indentation for monospace code snippets from normalized X coordinates.
    private static func formatCodeLines(lines: [VisualLine]) -> String {
        guard !lines.isEmpty else { return "" }
        let baseLeft = lines.map(\.minX).min() ?? 0
        // Estimate single character width from median (boxWidth / charCount)
        var charWidths: [Double] = []
        for line in lines {
            for b in line.blocks {
                let count = b.text.count
                if count >= 4 && b.boundingBox.width > 0.01 {
                    charWidths.append(b.boundingBox.width / Double(count))
                }
            }
        }
        let estimatedCharWidth: Double = {
            guard !charWidths.isEmpty else { return 0.015 }
            let sorted = charWidths.sorted()
            return max(0.004, sorted[sorted.count / 2])
        }()

        return lines.map { line in
            let deltaX = max(0, line.minX - baseLeft)
            let rawSpaces = Int(round(deltaX / estimatedCharWidth))
            // Snap to multiples of 2 spaces for crisp indentation
            let snappedSpaces = min(32, max(0, ((rawSpaces + 1) / 2) * 2))
            let indent = String(repeating: " ", count: snappedSpaces)
            return indent + line.joinedText()
        }.joined(separator: "\n")
    }

    /// Clusters block X-anchors across rows to emit aligned Markdown and TSV tables.
    private static func formatTable(lines: [VisualLine]) -> (markdown: String, tsv: String) {
        guard !lines.isEmpty else { return ("", "") }

        let allStarts = lines.flatMap { $0.blocks.map(\.boundingBox.minX) }.sorted()
        guard !allStarts.isEmpty else { return ("", "") }

        let medianHeight: Double = {
            let heights = lines.map(\.height).sorted()
            return heights[heights.count / 2]
        }()
        let colTolerance = max(0.04, medianHeight * 1.4)

        // Discover column anchor centers via 1D clustering
        var colAnchors: [Double] = []
        var colCounts: [Int] = []
        for x in allStarts {
            if let last = colAnchors.last, abs(x - last) <= colTolerance {
                let idx = colAnchors.count - 1
                let count = colCounts[idx]
                colAnchors[idx] = (last * Double(count) + x) / Double(count + 1)
                colCounts[idx] = count + 1
            } else {
                colAnchors.append(x)
                colCounts.append(1)
            }
        }

        let colCount = max(1, colAnchors.count)
        if colCount == 1 {
            let plain = lines.map { $0.joinedText() }.joined(separator: "\n")
            return (plain, plain)
        }

        var grid: [[String]] = []
        grid.reserveCapacity(lines.count)
        for line in lines {
            var row = Array(repeating: "", count: colCount)
            let sortedBlocks = line.blocks.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            for block in sortedBlocks {
                let piece = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !piece.isEmpty else { continue }
                var bestCol = 0
                var bestDist = Double.greatestFiniteMagnitude
                for (cIdx, anchor) in colAnchors.enumerated() {
                    let dist = abs(block.boundingBox.minX - anchor)
                    if dist < bestDist {
                        bestDist = dist
                        bestCol = cIdx
                    }
                }
                if row[bestCol].isEmpty {
                    row[bestCol] = piece
                } else {
                    row[bestCol] += " " + piece
                }
            }
            grid.append(row)
        }

        let tsv = grid.map { $0.joined(separator: "\t") }.joined(separator: "\n")

        var mdLines: [String] = []
        for (idx, row) in grid.enumerated() {
            let escaped = row.map { $0.replacingOccurrences(of: "|", with: "\\|") }
            mdLines.append("| " + escaped.joined(separator: " | ") + " |")
            if idx == 0 {
                mdLines.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
            }
        }
        return (mdLines.joined(separator: "\n"), tsv)
    }

    public static func removeEmptyLines(from text: String) -> String {
        text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func mergeParagraphs(lines: [VisualLine], texts: [String]) -> String {
        guard !lines.isEmpty else { return "" }
        if lines.count == 1 { return texts[0] }

        let maxLineWidth = lines.map(\.width).max() ?? 0.001
        let medianHeight: Double = {
            let heights = lines.map(\.height).sorted()
            return heights[heights.count / 2]
        }()

        var output = texts[0]
        for idx in 1..<lines.count {
            let prevLine = lines[idx - 1]
            let currLine = lines[idx]
            let prevText = texts[idx - 1]
            let currText = texts[idx]

            let verticalGap = currLine.minY - prevLine.maxY
            let isLargeVerticalGap = verticalGap > medianHeight * 0.85
            let isListItem = startsLikeListOrHeading(currText)
            let prevEndsSentence = endsWithHardTerminator(prevText)
            let prevNoticeablyShort = prevLine.width < maxLineWidth * 0.72
            let significantIndentShift = (currLine.minX - prevLine.minX) > medianHeight * 1.3

            if isLargeVerticalGap || isListItem || (prevEndsSentence && prevNoticeablyShort) || significantIndentShift {
                output += "\n"
                output += currText
            } else {
                if output.hasSuffix("-") && isASCIIAlpha(currText.first) {
                    output.removeLast()
                    output += currText
                } else if shouldInsertSpace(between: output, and: currText) {
                    output += " " + currText
                } else {
                    output += currText
                }
            }
        }
        return output
    }

    private static func shouldInsertSpace(between lhs: String, and rhs: String) -> Bool {
        guard let last = lhs.last, let first = rhs.first else { return false }
        if last.isWhitespace || first.isWhitespace { return false }
        if isCJKOrFullWidth(last) || isCJKOrFullWidth(first) {
            return false
        }
        return true
    }

    private static func isCJKOrFullWidth(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x3000...0x303F, // CJK punctuation
                 0x3040...0x30FF, // Hiragana / Katakana
                 0x3400...0x4DBF, // CJK Ext A
                 0x4E00...0x9FFF, // CJK Unified
                 0xAC00...0xD7AF, // Hangul
                 0xF900...0xFAFF, // CJK Compatibility
                 0xFF00...0xFFEF: // Fullwidth forms
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func isASCIIAlpha(_ ch: Character?) -> Bool {
        guard let ch, let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else {
            return false
        }
        return (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func endsWithHardTerminator(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return false }
        return "。！？.!?；;:：".contains(last)
    }

    private static func startsLikeListOrHeading(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return false }
        if "•·▪▫◦-–—*✅❌📌🔹🔸".contains(first) {
            return true
        }
        // Matches "1. ", "1、", "(1)", "（一）", "# "
        if trimmed.hasPrefix("#") { return true }
        if let firstDot = trimmed.firstIndex(where: { $0 == "." || $0 == "、" || $0 == ")" || $0 == "）" }) {
            let prefix = trimmed[..<firstDot]
            if !prefix.isEmpty && prefix.count <= 3 && prefix.allSatisfy({ $0.isNumber }) {
                return true
            }
        }
        return false
    }
}
