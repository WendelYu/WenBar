import XCTest
import CryptoKit
@testable import WenBarCore

final class ScreenshotAndOCRTests: XCTestCase {
    func testWindowHitTestPrefersTopmostAndClampsToDisplay() {
        let display = ScreenshotRect(x: 0, y: 0, width: 1440, height: 900)
        let windows = [
            DetectedWindowInfo(
                id: 10,
                ownerName: "TinyHelper",
                title: "",
                bounds: ScreenshotRect(x: 100, y: 100, width: 10, height: 10)
            ),
            DetectedWindowInfo(
                id: 11,
                ownerName: "Safari",
                title: "GitHub",
                bounds: ScreenshotRect(x: -50, y: 40, width: 800, height: 600)
            ),
            DetectedWindowInfo(
                id: 12,
                ownerName: "Finder",
                title: "Desktop",
                bounds: ScreenshotRect(x: 0, y: 0, width: 1440, height: 900)
            )
        ]

        // Point inside Safari (and also inside TinyHelper, which should be skipped due to minimumDimension)
        let hit = WindowHitTestEngine.hitTest(x: 105, y: 105, windowsFrontToBack: windows, displayBounds: display)
        XCTAssertEqual(hit?.id, 11)
        XCTAssertEqual(hit?.bounds, ScreenshotRect(x: 0, y: 40, width: 750, height: 600))
        XCTAssertEqual(hit?.displayLabel, "Safari — GitHub")

        // Point outside Safari hits Finder below it
        let hit2 = WindowHitTestEngine.hitTest(x: 1200, y: 800, windowsFrontToBack: windows, displayBounds: display)
        XCTAssertEqual(hit2?.id, 12)
    }

    func testOCRLayoutGroupsSameVisualLineAndSmartMergesParagraphs() {
        let blocks = [
            // First visual line split across two horizontal fragments
            OCRTextBlock(text: "这是一段", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.05, y: 0.10, width: 0.40, height: 0.05)),
            OCRTextBlock(text: "中文测试文本", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.46, y: 0.105, width: 0.45, height: 0.05)),
            // Continuation line right below (small vertical gap)
            OCRTextBlock(text: "自动合并换行效果。", confidence: 0.98, boundingBox: ScreenshotRect(x: 0.05, y: 0.17, width: 0.50, height: 0.05)),
            // New paragraph after large vertical gap
            OCRTextBlock(text: "Hello", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.05, y: 0.35, width: 0.25, height: 0.05)),
            OCRTextBlock(text: "World", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.32, y: 0.35, width: 0.25, height: 0.05)),
            // Bullet list item immediately below
            OCRTextBlock(text: "1. 第一条事项", confidence: 0.95, boundingBox: ScreenshotRect(x: 0.05, y: 0.42, width: 0.40, height: 0.05))
        ]

        let formatted = OCRTextLayoutEngine.format(blocks: blocks)
        XCTAssertEqual(
            formatted.rawLineText,
            """
            这是一段中文测试文本
            自动合并换行效果。
            Hello World
            1. 第一条事项
            """
        )
        XCTAssertEqual(
            formatted.mergedParagraphText,
            """
            这是一段中文测试文本自动合并换行效果。
            Hello World
            1. 第一条事项
            """
        )
    }

    func testOCRLayoutJoinsEnglishHyphenationAndSpaces() {
        let blocks = [
            OCRTextBlock(text: "Swift multi-line recog-", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.05, y: 0.10, width: 0.85, height: 0.05)),
            OCRTextBlock(text: "nition with Vision", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.05, y: 0.17, width: 0.80, height: 0.05)),
            OCRTextBlock(text: "framework works cleanly.", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.05, y: 0.24, width: 0.70, height: 0.05))
        ]

        let formatted = OCRTextLayoutEngine.format(blocks: blocks)
        XCTAssertEqual(
            formatted.mergedParagraphText,
            "Swift multi-line recognition with Vision framework works cleanly."
        )
    }

    func testAnnotationDocumentUndoRedoAndStepNumbers() {
        var doc = AnnotationDocument()
        XCTAssertFalse(doc.canUndo)
        XCTAssertFalse(doc.canRedo)
        XCTAssertEqual(doc.nextStepNumber(), 1)

        let step1 = AnnotationItem(
            tool: .stepNumber,
            color: .red,
            strokeSize: .medium,
            startPoint: AnnotationPoint(x: 10, y: 20),
            endPoint: AnnotationPoint(x: 10, y: 20),
            stepIndex: doc.nextStepNumber()
        )
        doc.append(step1)
        XCTAssertEqual(doc.nextStepNumber(), 2)

        let rect = AnnotationItem(
            tool: .rectangle,
            color: .blue,
            strokeSize: .small,
            startPoint: AnnotationPoint(x: 50, y: 50),
            endPoint: AnnotationPoint(x: 10, y: 20)
        )
        XCTAssertEqual(rect.boundingRect, ScreenshotRect(x: 10, y: 20, width: 40, height: 30))
        doc.append(rect)

        XCTAssertEqual(doc.items.count, 2)
        XCTAssertNotNil(doc.undo())
        XCTAssertEqual(doc.items.count, 1)
        XCTAssertTrue(doc.canRedo)
        XCTAssertNotNil(doc.redo())
        XCTAssertEqual(doc.items.count, 2)
        XCTAssertFalse(doc.canRedo)

        // Hit-test, move, delete & snapshot undo
        let hit = doc.hitTestTopmost(x: 10, y: 20)
        XCTAssertEqual(hit?.id, rect.id)

        let beforeMove = doc.items
        XCTAssertTrue(doc.update(id: rect.id, recordUndo: false) { $0 = $0.translated(dx: 25, dy: 15) })
        doc.commitExternalSnapshot(previousItems: beforeMove)
        XCTAssertEqual(doc.items.last?.boundingRect.x, 35)

        doc.undo()
        XCTAssertEqual(doc.items.last?.boundingRect.x, 10)

        let removed = doc.remove(id: step1.id)
        XCTAssertEqual(removed?.id, step1.id)
        XCTAssertEqual(doc.items.count, 1)
        doc.undo()
        XCTAssertEqual(doc.items.count, 2)

        // Appending after undo clears redo stack
        doc.undo()
        doc.append(AnnotationItem(
            tool: .arrow,
            color: .green,
            strokeSize: .large,
            startPoint: AnnotationPoint(x: 0, y: 0),
            endPoint: AnnotationPoint(x: 100, y: 100)
        ))
        XCTAssertFalse(doc.canRedo)
    }

    func testScrollStitchPlannerDetectsShiftAndStickyHeaderFooter() {
        let w = 24
        let h = 120
        let stickyTop = 14
        let stickyBottom = 12
        let trueShift = 22

        // Build a deterministic virtual tall document with distinct high-contrast row patterns
        func docRowPixel(docY: Int, x: Int) -> UInt8 {
            let v = ((docY * 37) ^ (x * 19) ^ ((docY / 5) * 91)) & 0xFF
            return UInt8(v)
        }

        func renderViewport(scrollOffset: Int) -> ScrollFrameSignature {
            var rows = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let val: UInt8
                    if y < stickyTop {
                        val = UInt8((y * 11 + x * 5) & 0xFF) // fixed navbar
                    } else if y >= h - stickyBottom {
                        val = UInt8(((h - y) * 13 + x * 7) & 0xFF) // fixed footer
                    } else {
                        val = docRowPixel(docY: (y - stickyTop) + scrollOffset, x: x)
                    }
                    rows[y * w + x] = val
                }
            }
            return ScrollFrameSignature(width: w, height: h, rows: rows)
        }

        let frame0 = renderViewport(scrollOffset: 0)
        let frameSame = renderViewport(scrollOffset: 0)
        let frame1 = renderViewport(scrollOffset: trueShift)

        // Identical frame should be ignored (no scroll)
        XCTAssertNil(ScrollStitchPlanner.matchDownwardScroll(previous: frame0, current: frameSame))

        let match = ScrollStitchPlanner.matchDownwardScroll(previous: frame0, current: frame1)
        XCTAssertNotNil(match)
        XCTAssertEqual(match?.shiftRows, trueShift)
        XCTAssertEqual(match?.topStaticRows, stickyTop)
        XCTAssertEqual(match?.bottomStaticRows, stickyBottom)
        XCTAssertLessThan(match?.meanAbsoluteDiff ?? 99, 1.0)
    }

    func testOCRCodeIndentationAndTableClustering() {
        let codeBlocks = [
            OCRTextBlock(text: "func greet() {", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.10, y: 0.10, width: 0.28, height: 0.05)),
            OCRTextBlock(text: "let x = 10", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.18, y: 0.18, width: 0.20, height: 0.05)),
            OCRTextBlock(text: "}", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.10, y: 0.26, width: 0.03, height: 0.05))
        ]
        let codeFormatted = OCRTextLayoutEngine.format(blocks: codeBlocks)
        let codeLines = codeFormatted.codeFormattedText.components(separatedBy: "\n")
        XCTAssertEqual(codeLines.count, 3)
        XCTAssertEqual(codeLines[0], "func greet() {")
        XCTAssertTrue(codeLines[1].hasPrefix("  "))
        XCTAssertTrue(codeLines[1].trimmingCharacters(in: .whitespaces) == "let x = 10")
        XCTAssertEqual(codeLines[2], "}")

        let tableBlocks = [
            OCRTextBlock(text: "姓名", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.05, y: 0.10, width: 0.12, height: 0.05)),
            OCRTextBlock(text: "城市", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.40, y: 0.10, width: 0.12, height: 0.05)),
            OCRTextBlock(text: "分数", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.75, y: 0.10, width: 0.12, height: 0.05)),
            OCRTextBlock(text: "张三", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.05, y: 0.20, width: 0.12, height: 0.05)),
            OCRTextBlock(text: "上海", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.40, y: 0.20, width: 0.12, height: 0.05)),
            OCRTextBlock(text: "98", confidence: 0.99, boundingBox: ScreenshotRect(x: 0.75, y: 0.20, width: 0.08, height: 0.05))
        ]
        let tableFormatted = OCRTextLayoutEngine.format(blocks: tableBlocks)
        XCTAssertTrue(tableFormatted.tableMarkdownText.contains("| 姓名 | 城市 | 分数 |"))
        XCTAssertTrue(tableFormatted.tableMarkdownText.contains("| --- | --- | --- |"))
        XCTAssertTrue(tableFormatted.tableMarkdownText.contains("| 张三 | 上海 | 98 |"))
        XCTAssertEqual(tableFormatted.tableTSVText, "姓名\t城市\t分数\n张三\t上海\t98")
    }

    func testEd25519UpdateSignatureVerificationAndExtraction() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let pubBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        let payload = Data("WenBar-v1.0.7-release-binary".utf8)
        let sigBase64 = try privateKey.signature(for: payload).base64EncodedString()

        XCTAssertEqual(
            UpdateSignatureVerifier.verify(data: payload, signatureBase64: sigBase64, publicKeyBase64: pubBase64),
            .verified
        )

        var tampered = payload
        tampered.append(0x01)
        XCTAssertEqual(
            UpdateSignatureVerifier.verify(data: tampered, signatureBase64: sigBase64, publicKeyBase64: pubBase64),
            .invalidSignature
        )

        XCTAssertEqual(
            UpdateSignatureVerifier.verify(data: payload, signatureBase64: "", publicKeyBase64: ""),
            .notConfigured
        )

        let body = """
        ### Release v1.0.7
        - ed25519(WenBar-1.0.7.zip): `\(sigBase64)`
        """
        XCTAssertEqual(
            UpdateSignatureVerifier.extractSignatureFromReleaseBody(body, forAssetName: "WenBar-1.0.7.zip"),
            sigBase64
        )
    }

    func testScreenshotFileNamerCollisionResolutionAndColorFormat() {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 26
        comps.hour = 9
        comps.minute = 8
        comps.second = 7
        comps.timeZone = TimeZone(identifier: "Asia/Shanghai")
        let date = Calendar(identifier: .gregorian).date(from: comps)!

        let name = ScreenshotFileNamer.defaultFilename(
            format: .png,
            date: date,
            timeZone: TimeZone(identifier: "Asia/Shanghai")!
        )
        XCTAssertEqual(name, "WenBar_20261226_090807.png")

        let dir = URL(fileURLWithPath: "/tmp/test_shots")
        let existing: Set<String> = [
            "/tmp/test_shots/\(ScreenshotFileNamer.defaultFilename(format: .jpeg, date: date))"
        ]
        let resolved = ScreenshotFileNamer.uniqueURL(
            in: dir,
            format: .jpeg,
            date: date,
            fileExists: { existing.contains($0) }
        )
        XCTAssertTrue(resolved.lastPathComponent.hasSuffix("-2.jpg"))

        XCTAssertEqual(PixelColorFormatter.hexString(r: 58, g: 134, b: 255), "#3A86FF")
        XCTAssertEqual(PixelColorFormatter.rgbString(r: 58, g: 134, b: 255), "RGB(58, 134, 255)")
    }

    func testSettingsScreenshotDefaultsAndLegacyDecoding() throws {
        let legacyJSON = """
        {
          "enableClockCalendar": true,
          "enableDiskManager": true,
          "enableArchiveTools": true
        }
        """
        let decoded = try JSONDecoder().decode(WenBarSettingsModel.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.enableScreenshotOCR)
        XCTAssertTrue(decoded.showStandaloneScreenshotIcon)
        XCTAssertEqual(decoded.screenshotHotkeyKeyCode, 0)
        XCTAssertEqual(decoded.ocrHotkeyKeyCode, 1)
        XCTAssertEqual(decoded.pinClipboardHotkeyKeyCode, 35)
        XCTAssertEqual(decoded.screenshotFormat, .png)
        XCTAssertEqual(decoded.ocrLanguagePreset, .autoChineseEnglish)
        XCTAssertTrue(decoded.ocrAutoCopyResult)
        XCTAssertTrue(decoded.ocrShowResultWindow)
    }

    func testBarcodeWebURLDetection() {
        let link = OCRBarcodeItem(payload: "https://github.com/WendelYu/WenBar", symbology: "QR")
        XCTAssertNotNil(link.webURL)

        let plain = OCRBarcodeItem(payload: "WIFI:T:WPA;S:MyNet;P:123456;;", symbology: "QR")
        XCTAssertNil(plain.webURL)
    }
}
