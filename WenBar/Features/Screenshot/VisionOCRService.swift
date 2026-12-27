import Cocoa
import CoreImage
import Vision
import WenBarCore

struct OCRCustomProviderConfig: Sendable, Equatable {
    let endpointURL: String
    let apiKey: String
    let model: String

    var isValid: Bool {
        !endpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct OCRRecognitionOptions: Sendable, Equatable {
    let languagePreset: OCRLanguagePreset
    let mode: OCRRecognitionMode
    let enableUpscalePreprocess: Bool
    let customProvider: OCRCustomProviderConfig?

    init(
        languagePreset: OCRLanguagePreset,
        mode: OCRRecognitionMode = .document,
        enableUpscalePreprocess: Bool = true,
        customProvider: OCRCustomProviderConfig? = nil
    ) {
        self.languagePreset = languagePreset
        self.mode = mode
        self.enableUpscalePreprocess = enableUpscalePreprocess
        self.customProvider = customProvider
    }
}

protocol OCRRecognitionProvider: Sendable {
    var displayName: String { get }
    func recognize(image: CGImage, options: OCRRecognitionOptions) async throws -> OCRRecognitionOutput
}

enum VisionOCRError: LocalizedError {
    case invalidImage
    case recognitionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取图片内容，请确认图片格式有效。"
        case .recognitionFailed(let reason):
            return "OCR 文字识别失败：\(reason)"
        }
    }
}

/// Default 100% offline Apple Vision OCR provider with small-text CoreImage Lanczos preprocessing
/// and dedicated Document / Code / Table recognition settings.
struct AppleVisionOCRProvider: OCRRecognitionProvider {
    let displayName = "Apple Vision（本地离线）"
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    func recognize(image: CGImage, options: OCRRecognitionOptions) async throws -> OCRRecognitionOutput {
        try await Task.detached(priority: .userInitiated) {
            let start = CFAbsoluteTimeGetCurrent()
            let processedImage = options.enableUpscalePreprocess
                ? Self.preprocessForSmallTextIfNeeded(image)
                : image

            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            textRequest.usesLanguageCorrection = options.mode.usesLanguageCorrection
            textRequest.automaticallyDetectsLanguage = (options.mode != .code)
            textRequest.recognitionLanguages = options.languagePreset.visionLanguageCodes

            let barcodeRequest = VNDetectBarcodesRequest()

            let handler = VNImageRequestHandler(cgImage: processedImage, options: [:])
            do {
                try handler.perform([textRequest, barcodeRequest])
            } catch {
                throw VisionOCRError.recognitionFailed(error.localizedDescription)
            }

            let textObservations = textRequest.results ?? []
            var blocks: [OCRTextBlock] = []
            blocks.reserveCapacity(textObservations.count)

            for obs in textObservations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let str = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !str.isEmpty else { continue }

                let vb = obs.boundingBox
                let topLeftBox = ScreenshotRect(
                    x: Double(vb.origin.x),
                    y: Double(1.0 - vb.origin.y - vb.size.height),
                    width: Double(vb.size.width),
                    height: Double(vb.size.height)
                )
                blocks.append(OCRTextBlock(
                    text: str,
                    confidence: candidate.confidence,
                    boundingBox: topLeftBox
                ))
            }

            let barcodes = Self.extractBarcodes(from: barcodeRequest.results ?? [])
            let formatted = OCRTextLayoutEngine.format(blocks: blocks)
            let elapsedMs = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))

            return OCRRecognitionOutput(
                blocks: blocks,
                barcodes: barcodes,
                rawLineText: formatted.rawLineText,
                mergedParagraphText: formatted.mergedParagraphText,
                codeFormattedText: formatted.codeFormattedText,
                tableMarkdownText: formatted.tableMarkdownText,
                tableTSVText: formatted.tableTSVText,
                durationMilliseconds: elapsedMs,
                engineName: "Apple Vision（本地离线）"
            )
        }.value
    }

    /// Enhances small or low-contrast crops via 2x Lanczos upscaling + gentle sharpen/contrast lift.
    private static func preprocessForSmallTextIfNeeded(_ image: CGImage) -> CGImage {
        let shouldUpscale = image.width < 1100 || image.height < 280
        // Cap upscaled dimensions to avoid excessive memory on huge tall screenshots
        let maxTargetDim = 3600
        let scale: CGFloat = (shouldUpscale && max(image.width, image.height) * 2 <= maxTargetDim) ? 2.0 : 1.0

        guard scale > 1.0 else { return image }

        var ci = CIImage(cgImage: image)
        if let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(ci, forKey: kCIInputImageKey)
            lanczos.setValue(scale, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let out = lanczos.outputImage { ci = out }
        }
        if let sharpen = CIFilter(name: "CISharpenLuminance") {
            sharpen.setValue(ci, forKey: kCIInputImageKey)
            sharpen.setValue(0.42, forKey: kCIInputSharpnessKey)
            if let out = sharpen.outputImage { ci = out }
        }
        if let contrast = CIFilter(name: "CIColorControls") {
            contrast.setValue(ci, forKey: kCIInputImageKey)
            contrast.setValue(1.06, forKey: kCIInputContrastKey)
            if let out = contrast.outputImage { ci = out }
        }
        return ciContext.createCGImage(ci, from: ci.extent) ?? image
    }

    static func detectBarcodesOnly(in image: CGImage) async -> [OCRBarcodeItem] {
        await Task.detached(priority: .utility) {
            let req = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try? handler.perform([req])
            return Self.extractBarcodes(from: req.results ?? [])
        }.value
    }

    private static func extractBarcodes(from observations: [VNBarcodeObservation]) -> [OCRBarcodeItem] {
        var seenPayloads: Set<String> = []
        var barcodes: [OCRBarcodeItem] = []
        for obs in observations {
            guard let payload = obs.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !payload.isEmpty,
                  seenPayloads.insert(payload).inserted else {
                continue
            }
            barcodes.append(OCRBarcodeItem(
                payload: payload,
                symbology: friendlySymbologyName(obs.symbology)
            ))
        }
        return barcodes
    }

    private static func friendlySymbologyName(_ symbology: VNBarcodeSymbology) -> String {
        switch symbology {
        case .qr: return "二维码"
        case .ean13, .ean8: return "EAN 条码"
        case .code128: return "Code 128"
        case .code39: return "Code 39"
        case .pdf417: return "PDF417"
        case .aztec: return "Aztec"
        case .dataMatrix: return "Data Matrix"
        default: return symbology.rawValue.replacingOccurrences(of: "VNBarcodeSymbology", with: "")
        }
    }
}

/// Optional pluggable OpenAI-compatible Vision OCR provider (supports Ollama local VLM, LM Studio, or cloud VLM APIs
/// for complex multi-column tables, handwriting, and LaTeX math formulas).
struct OpenAICompatibleVisionOCRProvider: OCRRecognitionProvider {
    let config: OCRCustomProviderConfig

    var displayName: String {
        "自定义引擎（\(config.model)）"
    }

    func recognize(image: CGImage, options: OCRRecognitionOptions) async throws -> OCRRecognitionOutput {
        let start = CFAbsoluteTimeGetCurrent()
        guard let url = URL(string: config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw VisionOCRError.recognitionFailed("自定义 OCR 接口地址无效。")
        }
        guard let pngData = ScreenshotRenderer.encode(cgImage: image, format: .png) else {
            throw VisionOCRError.invalidImage
        }

        async let barcodesTask = AppleVisionOCRProvider.detectBarcodesOnly(in: image)

        let prompt: String
        switch options.mode {
        case .document:
            prompt = "Extract all text from this image accurately. Preserve reading order and LaTeX formulas ($...$) if present. Output only the extracted text without extra commentary."
        case .code:
            prompt = "Transcribe the exact source code shown in this image. Preserve indentation, line breaks, and exact ASCII symbols without commentary or markdown fences."
        case .table:
            prompt = "Extract the table or structured content in this image as a clean Markdown table. Output only the Markdown table without commentary."
        }

        let dataURL = "data:image/png;base64,\(pngData.base64EncodedString())"
        let bodyDict: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "temperature": 0,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": prompt],
                        ["type": "image_url", "image_url": ["url": dataURL]]
                    ]
                ]
            ]
        ]

        let bodyData = try JSONSerialization.data(withJSONObject: bodyDict)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = bodyData
        request.timeoutInterval = 45

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw VisionOCRError.recognitionFailed("自定义 OCR 服务返回无效响应。")
        }
        guard (200..<300).contains(http.statusCode) else {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw VisionOCRError.recognitionFailed("自定义 OCR 接口 HTTP \(http.statusCode)：\(preview)")
        }

        let extracted = try Self.parseChatCompletionText(from: data)
        let barcodes = await barcodesTask
        let elapsedMs = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
        let lineCount = max(1, extracted.components(separatedBy: .newlines).count)
        let syntheticBlocks = extracted.isEmpty ? [] : [
            OCRTextBlock(text: extracted, confidence: 1.0, boundingBox: ScreenshotRect(x: 0, y: 0, width: 1, height: 1))
        ]
        _ = lineCount

        return OCRRecognitionOutput(
            blocks: syntheticBlocks,
            barcodes: barcodes,
            rawLineText: extracted,
            mergedParagraphText: extracted,
            codeFormattedText: extracted,
            tableMarkdownText: extracted,
            tableTSVText: extracted,
            durationMilliseconds: elapsedMs,
            engineName: displayName
        )
    }

    private static func parseChatCompletionText(from data: Data) throws -> String {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw VisionOCRError.recognitionFailed("无法解析自定义 OCR 返回格式。")
        }
        if let content = message["content"] as? String {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let parts = message["content"] as? [[String: Any]] {
            let joined = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            return joined.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }
}

enum VisionOCRService {
    static func recognize(
        image: CGImage,
        options: OCRRecognitionOptions
    ) async throws -> OCRRecognitionOutput {
        if let custom = options.customProvider, custom.isValid {
            let provider = OpenAICompatibleVisionOCRProvider(config: custom)
            return try await provider.recognize(image: image, options: options)
        }
        let localProvider = AppleVisionOCRProvider()
        return try await localProvider.recognize(image: image, options: options)
    }

    static func recognize(
        image: CGImage,
        languagePreset: OCRLanguagePreset
    ) async throws -> OCRRecognitionOutput {
        try await recognize(
            image: image,
            options: OCRRecognitionOptions(languagePreset: languagePreset)
        )
    }

    static func loadCGImage(from pasteboard: NSPasteboard) -> CGImage? {
        if let image = NSImage(pasteboard: pasteboard),
           let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                if let cg = loadCGImage(from: url) {
                    return cg
                }
            }
        }
        return nil
    }

    static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
