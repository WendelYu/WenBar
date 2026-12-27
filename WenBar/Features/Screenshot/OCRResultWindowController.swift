import Cocoa
import SwiftUI
import WenBarCore

@MainActor
@Observable
final class OCRResultState {
    var sourceImage: CGImage?
    var output: OCRRecognitionOutput?
    var editableText: String = ""
    var isRecognizing: Bool = false
    var errorMessage: String?
    var recognitionMode: OCRRecognitionMode = .document
    var smartMergeLines: Bool = false
    var tableUseTSV: Bool = false
    var languagePreset: OCRLanguagePreset = .autoChineseEnglish
    var showImagePreview: Bool = false
    var autoCopiedBanner: Bool = false
    var justCopiedFeedback: Bool = false

    func applyOutput(_ result: OCRRecognitionOutput, mode: OCRRecognitionMode, smartMerge: Bool, autoCopied: Bool) {
        self.output = result
        self.recognitionMode = mode
        self.smartMergeLines = smartMerge
        self.editableText = formattedText(for: result)
        self.isRecognizing = false
        self.errorMessage = nil
        self.autoCopiedBanner = autoCopied
    }

    func refreshDisplayedTextFromOutput() {
        guard let output else { return }
        editableText = formattedText(for: output)
    }

    private func formattedText(for result: OCRRecognitionOutput) -> String {
        switch recognitionMode {
        case .document:
            return smartMergeLines ? result.mergedParagraphText : result.rawLineText
        case .code:
            return result.codeFormattedText
        case .table:
            return tableUseTSV ? result.tableTSVText : result.tableMarkdownText
        }
    }
}

private struct OCRResultView: View {
    @Bindable var state: OCRResultState
    let onReRecognize: (OCRLanguagePreset, OCRRecognitionMode) -> Void
    let onCopyText: (String) -> Void
    let onPinImage: (CGImage) -> Void
    let onSaveImage: (CGImage) -> Void
    let onOpenURL: (URL) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            headerBar

            if let output = state.output, !output.barcodes.isEmpty {
                barcodesCard(output.barcodes)
            }

            if state.isRecognizing {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在识别文字与二维码…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = state.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    Button("重新识别") {
                        onReRecognize(state.languagePreset, state.recognitionMode)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                contentBody
            }

            footerBar
        }
        .padding(14)
        .frame(minWidth: 520, minHeight: 360)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("OCR 文字识别")
                        .font(.headline)

                    if state.autoCopiedBanner {
                        Text("已自动复制")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.15), in: Capsule())
                    }
                }

                if let out = state.output {
                    let charCount = state.editableText.filter { !$0.isWhitespace }.count
                    let confPct = Int(round(out.averageConfidence * 100))
                    Text("\(out.engineName) · \(charCount) 字 · 置信度 \(confPct)% · \(out.durationMilliseconds) ms")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Picker("", selection: $state.languagePreset) {
                ForEach(OCRLanguagePreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .labelsHidden()
            .frame(width: 148)
            .controlSize(.small)
            .onChange(of: state.languagePreset) { _, newValue in
                onReRecognize(newValue, state.recognitionMode)
            }

            if state.sourceImage != nil {
                Toggle(isOn: $state.showImagePreview) {
                    Image(systemName: "sidebar.left")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("显示 / 隐藏原图对照")
            }
        }
    }

    private func barcodesCard(_ barcodes: [OCRBarcodeItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(barcodes) { code in
                HStack(spacing: 8) {
                    Label(code.symbology, systemImage: "qrcode")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)

                    Text(code.payload)
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Spacer()

                    Button("复制") {
                        onCopyText(code.payload)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)

                    if let url = code.webURL {
                        Button("打开链接") {
                            onOpenURL(url)
                        }
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.75)
        )
    }

    private var contentBody: some View {
        HStack(spacing: 10) {
            if state.showImagePreview, let cgImage = state.sourceImage {
                VStack(spacing: 4) {
                    Image(decorative: cgImage, scale: 2.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(6)
                }
                .frame(minWidth: 180, maxWidth: 260)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )
            }

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Picker("识别模式", selection: $state.recognitionMode) {
                        ForEach(OCRRecognitionMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 155)
                    .controlSize(.small)
                    .onChange(of: state.recognitionMode) { oldMode, newMode in
                        if oldMode == .code || newMode == .code {
                            // Code mode toggles language correction in Vision; re-run OCR cleanly when source image exists.
                            if state.sourceImage != nil {
                                onReRecognize(state.languagePreset, newMode)
                                return
                            }
                        }
                        state.refreshDisplayedTextFromOutput()
                    }

                    if state.recognitionMode == .document {
                        Toggle("合并段落", isOn: $state.smartMergeLines)
                            .toggleStyle(.button)
                            .controlSize(.mini)
                            .onChange(of: state.smartMergeLines) { _, _ in
                                state.refreshDisplayedTextFromOutput()
                            }
                    } else if state.recognitionMode == .table {
                        Toggle(state.tableUseTSV ? "TSV (Excel)" : "Markdown", isOn: $state.tableUseTSV)
                            .toggleStyle(.button)
                            .controlSize(.mini)
                            .onChange(of: state.tableUseTSV) { _, _ in
                                state.refreshDisplayedTextFromOutput()
                            }
                    }

                    Spacer()

                    Button("去空行") {
                        state.editableText = OCRTextLayoutEngine.removeEmptyLines(from: state.editableText)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)

                    if state.recognitionMode != .code {
                        Button("去空格") {
                            state.editableText = state.editableText
                                .replacingOccurrences(of: " ", with: "")
                                .replacingOccurrences(of: "\t", with: "")
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                    }
                }

                if state.editableText.isEmpty && (state.output?.barcodes.isEmpty ?? true) {
                    VStack(spacing: 6) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("未在图片中识别到文字")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("可尝试切换右上角识别语言或模式后重试")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    TextEditor(text: $state.editableText)
                        .font(
                            state.recognitionMode == .code || state.recognitionMode == .table
                                ? .system(size: 12.5, design: .monospaced)
                                : .system(size: 13.5)
                        )
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                        )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let cgImage = state.sourceImage {
                Button {
                    onPinImage(cgImage)
                } label: {
                    Label("贴图", systemImage: "pin")
                }
                .controlSize(.small)

                Button {
                    onSaveImage(cgImage)
                } label: {
                    Label("保存原图", systemImage: "square.and.arrow.down")
                }
                .controlSize(.small)
            }

            Button {
                onReRecognize(state.languagePreset, state.recognitionMode)
            } label: {
                Label("重新识别", systemImage: "arrow.clockwise")
            }
            .controlSize(.small)
            .disabled(state.isRecognizing || state.sourceImage == nil)

            Spacer()

            Button("关闭") {
                onClose()
            }
            .keyboardShortcut(.cancelAction)

            Button {
                onCopyText(state.editableText)
                state.justCopiedFeedback = true
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    state.justCopiedFeedback = false
                }
            } label: {
                Label(state.justCopiedFeedback ? "已复制 ✓" : "复制全部文字", systemImage: state.justCopiedFeedback ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.editableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .keyboardShortcut(.return, modifiers: .command)
        }
    }
}

@MainActor
final class OCRResultWindowController: NSObject, NSWindowDelegate {
    let state = OCRResultState()
    private var window: NSWindow?

    var onReRecognize: ((CGImage, OCRLanguagePreset, OCRRecognitionMode) -> Void)?
    var onCopyText: ((String) -> Void)?
    var onPinImage: ((CGImage) -> Void)?
    var onSaveImage: ((CGImage) -> Void)?

    func showLoading(
        image: CGImage,
        languagePreset: OCRLanguagePreset,
        mode: OCRRecognitionMode,
        smartMerge: Bool
    ) {
        state.sourceImage = image
        state.output = nil
        state.editableText = ""
        state.errorMessage = nil
        state.autoCopiedBanner = false
        state.isRecognizing = true
        state.languagePreset = languagePreset
        state.recognitionMode = mode
        state.smartMergeLines = smartMerge
        presentWindow()
    }

    func showResult(
        image: CGImage,
        output: OCRRecognitionOutput,
        languagePreset: OCRLanguagePreset,
        mode: OCRRecognitionMode,
        smartMerge: Bool,
        autoCopied: Bool
    ) {
        state.sourceImage = image
        state.languagePreset = languagePreset
        state.applyOutput(output, mode: mode, smartMerge: smartMerge, autoCopied: autoCopied)
        presentWindow()
    }

    func showError(_ message: String) {
        state.isRecognizing = false
        state.errorMessage = message
        presentWindow()
    }

    func close() {
        window?.close()
    }

    /// Release high-resolution bitmap immediately when the user closes the OCR panel to keep idle RAM tiny.
    func windowWillClose(_ notification: Notification) {
        state.sourceImage = nil
        state.showImagePreview = false
    }

    private func presentWindow() {
        if let window {
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = OCRResultView(
            state: state,
            onReRecognize: { [weak self] preset, mode in
                guard let self, let img = self.state.sourceImage else { return }
                self.onReRecognize?(img, preset, mode)
            },
            onCopyText: { [weak self] text in
                self?.onCopyText?(text)
            },
            onPinImage: { [weak self] img in
                self?.onPinImage?(img)
            },
            onSaveImage: { [weak self] img in
                self?.onSaveImage?(img)
            },
            onOpenURL: { url in
                NSWorkspace.shared.open(url)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )

        let win = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 430),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        win.title = "WenBar OCR 文字识别"
        win.minSize = NSSize(width: 520, height: 360)
        win.level = .floating
        win.isFloatingPanel = true
        win.hidesOnDeactivate = false
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.contentViewController = NSHostingController(rootView: rootView)
        win.center()
        self.window = win

        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
