import Cocoa
import SwiftUI
import WenBarCore

enum CaptureSessionMode: Sendable, Equatable {
    case annotate
    case ocrOnly
    case scrollRegion
}

enum CaptureCanvasResult {
    case copy(CGImage, logicalSize: CGSize)
    case save(CGImage, logicalSize: CGSize)
    case pin(CGImage, screenRect: CGRect)
    case ocr(CGImage)
    case scrollRegion(snapshot: CapturedDisplaySnapshot, selectionRect: CGRect)
    case copyColor(String)
    case cancel
}

@MainActor
final class CaptureCanvasView: NSView, NSTextFieldDelegate {
    private enum Phase {
        case detecting
        case selecting(origin: CGPoint)
        case editing
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private enum DragOperation {
        case none
        case creatingSelection(origin: CGPoint)
        case movingSelection(offset: CGPoint)
        case resizingSelection(handle: ResizeHandle, initialRect: CGRect, startPoint: CGPoint)
        case drawingAnnotation
        case movingAnnotation(id: UUID, previousItems: [AnnotationItem], initialItem: AnnotationItem, startPoint: CGPoint)
    }

    let snapshot: CapturedDisplaySnapshot
    let mode: CaptureSessionMode
    let showMagnifier: Bool
    let enableAXElementSnap: Bool
    let colorSpaceOption: ScreenshotColorSpaceOption
    let defaultCornerRadius: CGFloat

    var onWillBeginSelection: (() -> Void)?
    var onComplete: ((CaptureCanvasResult) -> Void)?

    private var phase: Phase = .detecting
    private var selectionRect: CGRect = .zero
    private var hoveredWindow: DetectedWindowInfo?
    private var lastAXQueryTime: CFAbsoluteTime = 0
    private var mousePosition: CGPoint = CGPoint(x: -1000, y: -1000)
    private var isMouseInside: Bool = false
    private var dragOp: DragOperation = .none
    private var mouseDownPoint: CGPoint = .zero

    private var document = AnnotationDocument()
    private var draftAnnotation: AnnotationItem?
    private var selectedAnnotationID: UUID?
    private var mosaicCache: [Double: CGImage] = [:]

    private let toolbarState: CaptureToolbarState
    private var toolbarHostingView: NSHostingView<CaptureToolbarView>?
    private var inlineTextField: NSTextField?
    private var pendingTextOrigin: CGPoint = .zero
    private var editingExistingTextID: UUID?

    private let handleSize: CGFloat = 8
    private let handleHitRadius: CGFloat = 10

    // Pre-cached text attribute dictionaries so hot 120Hz `draw(_:)` redraws never recreate
    // `NSFont` instances or trigger AppKit/CoreText font cache races on macOS 26.
    private static let infoPillAttributes: [NSAttributedString.Key: Any] = [
        .font: SafeAppKitFont.monospacedDigit(ofSize: 11.5, weight: .medium),
        .foregroundColor: NSColor.white
    ]
    private static let guideBannerAttributes: [NSAttributedString.Key: Any] = [
        .font: SafeAppKitFont.system(ofSize: 12.5, weight: .medium),
        .foregroundColor: NSColor.white
    ]
    private static let loupeHexAttributes: [NSAttributedString.Key: Any] = [
        .font: SafeAppKitFont.monospaced(ofSize: 11, weight: .semibold),
        .foregroundColor: NSColor.white
    ]
    private static let loupeSubAttributes: [NSAttributedString.Key: Any] = [
        .font: SafeAppKitFont.monospacedDigit(ofSize: 10, weight: .regular),
        .foregroundColor: NSColor.white.withAlphaComponent(0.72)
    ]

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        snapshot: CapturedDisplaySnapshot,
        mode: CaptureSessionMode,
        showMagnifier: Bool,
        enableAXElementSnap: Bool,
        colorSpaceOption: ScreenshotColorSpaceOption,
        defaultRoundedShadow: Bool,
        defaultCornerRadius: CGFloat
    ) {
        self.snapshot = snapshot
        self.mode = mode
        self.showMagnifier = showMagnifier
        self.enableAXElementSnap = enableAXElementSnap
        self.colorSpaceOption = colorSpaceOption
        self.defaultCornerRadius = defaultCornerRadius
        self.toolbarState = CaptureToolbarState(applyRoundedShadow: defaultRoundedShadow)

        super.init(frame: CGRect(origin: .zero, size: snapshot.appKitFrame.size))

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true

        if mode == .annotate {
            setupToolbar()
        }
    }

    func releaseHeavyResources() {
        mosaicCache.removeAll()
        draftAnnotation = nil
        selectedAnnotationID = nil
        document.clear()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let globalMouse = NSEvent.mouseLocation
        if window.frame.contains(globalMouse) {
            let winPoint = window.convertPoint(fromScreen: globalMouse)
            let localPoint = convert(winPoint, from: nil)
            mousePosition = localPoint
            isMouseInside = true
            updateHoveredWindow(at: localPoint)
            needsDisplay = true
        }
    }

    func resetToIdleBackground() {
        commitInlineTextIfNeeded()
        phase = .detecting
        selectionRect = .zero
        hoveredWindow = nil
        dragOp = .none
        draftAnnotation = nil
        selectedAnnotationID = nil
        document.clear()
        syncToolbarUndoState()
        toolbarHostingView?.isHidden = true
        needsDisplay = true
    }

    // MARK: - Toolbar Setup & Positioning

    private func setupToolbar() {
        let actions = CaptureToolbarActions(
            onToolChanged: { [weak self] nextTool in
                guard let self else { return }
                self.commitInlineTextIfNeeded()
                if nextTool.isDrawingTool {
                    self.selectedAnnotationID = nil
                    self.syncToolbarUndoState()
                }
                self.updateCursor(at: self.mousePosition)
                self.repositionToolbar()
                self.needsDisplay = true
                DispatchQueue.main.async { [weak self] in
                    self?.repositionToolbar()
                    if self?.inlineTextField == nil {
                        self?.window?.makeFirstResponder(self)
                    }
                }
            },
            onDeleteSelected: { [weak self] in
                self?.deleteSelectedAnnotation()
                if self?.inlineTextField == nil {
                    self?.window?.makeFirstResponder(self)
                }
            },
            onUndo: { [weak self] in
                self?.performUndo()
                if self?.inlineTextField == nil {
                    self?.window?.makeFirstResponder(self)
                }
            },
            onRedo: { [weak self] in
                self?.performRedo()
                if self?.inlineTextField == nil {
                    self?.window?.makeFirstResponder(self)
                }
            },
            onScrollCapture: { [weak self] in self?.finishWithScrollCapture() },
            onOCR: { [weak self] in self?.finishWithOCR() },
            onPin: { [weak self] in self?.finishWithPin() },
            onSave: { [weak self] in self?.finishWithSave() },
            onCopy: { [weak self] in self?.finishWithCopy() },
            onCancel: { [weak self] in self?.onComplete?(.cancel) }
        )

        let view = CaptureToolbarView(state: toolbarState, actions: actions)
        let hosting = NSHostingView(rootView: view)
        hosting.isHidden = true
        addSubview(hosting)
        self.toolbarHostingView = hosting
    }

    private func syncToolbarUndoState() {
        toolbarState.canUndo = document.canUndo
        toolbarState.canRedo = document.canRedo
        if let selID = selectedAnnotationID, !document.items.contains(where: { $0.id == selID }) {
            selectedAnnotationID = nil
        }
        let hadSelection = toolbarState.hasSelectedAnnotation
        toolbarState.hasSelectedAnnotation = (selectedAnnotationID != nil)
        if hadSelection != toolbarState.hasSelectedAnnotation {
            DispatchQueue.main.async { [weak self] in
                self?.repositionToolbar()
            }
        }
    }

    private func repositionToolbar() {
        guard let toolbar = toolbarHostingView else { return }
        guard case .editing = phase, selectionRect.width >= 4, selectionRect.height >= 4 else {
            toolbar.isHidden = true
            return
        }

        toolbar.isHidden = false
        toolbar.layoutSubtreeIfNeeded()
        let size = toolbar.fittingSize
        let gap: CGFloat = 10
        let edgePad: CGFloat = 10

        // Prefer right-aligned below selection (classic iShot)
        var x = selectionRect.maxX - size.width
        x = max(edgePad, min(x, bounds.width - size.width - edgePad))

        var y = selectionRect.maxY + gap
        if y + size.height + edgePad > bounds.height {
            // Flip above selection if bottom lacks room
            let aboveY = selectionRect.minY - size.height - gap
            if aboveY >= edgePad {
                y = aboveY
            } else {
                // Full-screen selection: inset cleanly inside bottom-right
                y = max(edgePad, bounds.height - size.height - 16)
            }
        }

        toolbar.frame = CGRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }

    // MARK: - Mouse Events

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        if inlineTextField == nil {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        if case .detecting = phase {
            updateHoveredWindow(at: pt)
        }
        updateCursor(at: pt)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        if case .detecting = phase {
            hoveredWindow = nil
        }
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        isMouseInside = true
        if case .detecting = phase {
            updateHoveredWindow(at: pt)
        }
        updateCursor(at: pt)
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        if inlineTextField != nil {
            cancelInlineText()
            return
        }
        switch phase {
        case .editing:
            // Classic iShot/Snipaste: first right-click clears selection back to detection
            resetToIdleBackground()
            let pt = convert(event.locationInWindow, from: nil)
            mousePosition = pt
            isMouseInside = true
            updateHoveredWindow(at: pt)
            needsDisplay = true
        case .detecting, .selecting:
            onComplete?(.cancel)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)

        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        mousePosition = pt
        mouseDownPoint = pt

        if inlineTextField != nil {
            commitInlineTextIfNeeded()
        }

        switch phase {
        case .detecting:
            onWillBeginSelection?()
            phase = .selecting(origin: pt)
            selectionRect = CGRect(origin: pt, size: .zero)
            dragOp = .creatingSelection(origin: pt)
            needsDisplay = true

        case .selecting:
            break

        case .editing:
            // Check resize handles first
            if let handle = hitTestResizeHandle(at: pt) {
                selectedAnnotationID = nil
                syncToolbarUndoState()
                dragOp = .resizingSelection(handle: handle, initialRect: selectionRect, startPoint: pt)
                needsDisplay = true
                return
            }

            if toolbarState.activeTool.isDrawingTool && selectionRect.contains(pt) {
                selectedAnnotationID = nil
                syncToolbarUndoState()
                beginAnnotation(at: pt)
                return
            }

            // In select mode: hit-test existing vector annotations for select / drag-move / double-click text re-edit
            if toolbarState.activeTool == .select && selectionRect.contains(pt) {
                if let hit = document.hitTestTopmost(x: Double(pt.x), y: Double(pt.y)) {
                    selectedAnnotationID = hit.id
                    syncToolbarUndoState()
                    if event.clickCount == 2 && hit.tool == .text {
                        beginInlineText(at: CGPoint(x: hit.startPoint.x, y: hit.startPoint.y), editingItem: hit)
                        return
                    }
                    dragOp = .movingAnnotation(
                        id: hit.id,
                        previousItems: document.items,
                        initialItem: hit,
                        startPoint: pt
                    )
                    needsDisplay = true
                    return
                }

                // Double-click empty area inside selection -> Copy & Finish!
                if event.clickCount == 2 {
                    finishWithCopy()
                    return
                }

                selectedAnnotationID = nil
                syncToolbarUndoState()
                dragOp = .movingSelection(offset: CGPoint(x: pt.x - selectionRect.origin.x, y: pt.y - selectionRect.origin.y))
                needsDisplay = true
                return
            }

            // Clicking outside selection while no annotation exists starts a fresh selection
            if document.items.isEmpty {
                phase = .selecting(origin: pt)
                selectionRect = CGRect(origin: pt, size: .zero)
                dragOp = .creatingSelection(origin: pt)
                toolbarHostingView?.isHidden = true
                needsDisplay = true
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        mousePosition = pt

        switch dragOp {
        case .none:
            break

        case .creatingSelection(let origin):
            var dx = pt.x - origin.x
            var dy = pt.y - origin.y
            if event.modifierFlags.contains(.shift) {
                let side = max(abs(dx), abs(dy))
                dx = dx >= 0 ? side : -side
                dy = dy >= 0 ? side : -side
            }
            selectionRect = CGRect(
                x: min(origin.x, origin.x + dx),
                y: min(origin.y, origin.y + dy),
                width: abs(dx),
                height: abs(dy)
            ).intersection(bounds)
            needsDisplay = true

        case .movingSelection(let offset):
            let newX = max(0, min(bounds.width - selectionRect.width, pt.x - offset.x))
            let newY = max(0, min(bounds.height - selectionRect.height, pt.y - offset.y))
            selectionRect.origin = CGPoint(x: round(newX), y: round(newY))
            repositionToolbar()
            needsDisplay = true

        case .resizingSelection(let handle, let initial, _):
            selectionRect = resizedRect(from: initial, handle: handle, to: pt)
            repositionToolbar()
            needsDisplay = true

        case .drawingAnnotation:
            updateDraftAnnotation(to: pt, shiftPressed: event.modifierFlags.contains(.shift))
            needsDisplay = true

        case let .movingAnnotation(id, _, initialItem, startPoint):
            let dx = Double(pt.x - startPoint.x)
            let dy = Double(pt.y - startPoint.y)
            let moved = initialItem.translated(dx: dx, dy: dy)
            _ = document.update(id: id, recordUndo: false) { $0 = moved }
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        mousePosition = pt

        switch dragOp {
        case .none:
            break

        case .creatingSelection(let origin):
            let dragDist = hypot(pt.x - origin.x, pt.y - origin.y)
            if dragDist < 4 {
                // Single click -> snap to hovered window (or full display if none)
                if let win = hoveredWindow {
                    selectionRect = CGRect(
                        x: win.bounds.x,
                        y: win.bounds.y,
                        width: win.bounds.width,
                        height: win.bounds.height
                    )
                } else {
                    selectionRect = bounds
                }
            }
            dragOp = .none

            guard selectionRect.width >= 4, selectionRect.height >= 4 else {
                phase = .detecting
                selectionRect = .zero
                needsDisplay = true
                return
            }

            if mode == .ocrOnly {
                finishWithOCR()
                return
            }

            if mode == .scrollRegion {
                onComplete?(.scrollRegion(snapshot: snapshot, selectionRect: selectionRect))
                return
            }

            phase = .editing
            repositionToolbar()
            needsDisplay = true

        case .movingSelection, .resizingSelection:
            dragOp = .none
            repositionToolbar()
            needsDisplay = true

        case .drawingAnnotation:
            dragOp = .none
            if let draft = draftAnnotation {
                if isMeaningfulAnnotation(draft) {
                    document.append(draft)
                    syncToolbarUndoState()
                }
                draftAnnotation = nil
                needsDisplay = true
            }

        case let .movingAnnotation(_, previousItems, _, _):
            dragOp = .none
            document.commitExternalSnapshot(previousItems: previousItems)
            syncToolbarUndoState()
            needsDisplay = true
        }
    }

    // MARK: - Keyboard Shortcuts

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = Int(event.keyCode)

        // Escape
        if keyCode == 53 {
            if inlineTextField != nil {
                cancelInlineText()
            } else {
                onComplete?(.cancel)
            }
            return
        }

        // In detecting mode: press C to copy pixel HEX color!
        if case .detecting = phase, flags.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if let rgb = ScreenshotRenderer.samplePixelRGB(
                in: snapshot.image,
                displaySize: bounds.size,
                at: mousePosition,
                colorSpace: colorSpaceOption
            ) {
                let hex = PixelColorFormatter.hexString(r: rgb.r, g: rgb.g, b: rgb.b)
                onComplete?(.copyColor(hex))
            }
            return
        }

        guard case .editing = phase else { return }

        // Delete / Forward-Delete -> Delete selected annotation
        if (keyCode == 51 || keyCode == 117), selectedAnnotationID != nil {
            deleteSelectedAnnotation()
            return
        }

        // V -> Switch to Select/Edit Annotation tool
        if flags.isEmpty && event.charactersIgnoringModifiers?.lowercased() == "v" {
            toolbarState.activeTool = .select
            updateCursor(at: mousePosition)
            repositionToolbar()
            needsDisplay = true
            return
        }

        // Return / Enter -> Copy & Finish
        if keyCode == 36 || keyCode == 76 {
            finishWithCopy()
            return
        }

        // Cmd+Z / Shift+Cmd+Z -> Undo / Redo
        if flags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "z" {
            if flags.contains(.shift) {
                performRedo()
            } else {
                performUndo()
            }
            return
        }

        // Cmd+C -> Copy
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "c" {
            finishWithCopy()
            return
        }

        // Cmd+S -> Save
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "s" {
            finishWithSave()
            return
        }

        // Cmd+P or T -> Pin
        if (flags == .command && event.charactersIgnoringModifiers?.lowercased() == "p")
            || (flags.isEmpty && event.charactersIgnoringModifiers?.lowercased() == "t") {
            finishWithPin()
            return
        }

        // O -> OCR
        if flags.isEmpty && event.charactersIgnoringModifiers?.lowercased() == "o" {
            finishWithOCR()
            return
        }

        // L -> Start Scrolling Long Screenshot directly on current selection!
        if flags.isEmpty && event.charactersIgnoringModifiers?.lowercased() == "l" {
            finishWithScrollCapture()
            return
        }

        // Arrow key micro-nudging
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        switch keyCode {
        case 123: // Left
            selectionRect.origin.x = max(0, selectionRect.origin.x - step)
            repositionToolbar()
            needsDisplay = true
        case 124: // Right
            selectionRect.origin.x = min(bounds.width - selectionRect.width, selectionRect.origin.x + step)
            repositionToolbar()
            needsDisplay = true
        case 125: // Down
            selectionRect.origin.y = min(bounds.height - selectionRect.height, selectionRect.origin.y + step)
            repositionToolbar()
            needsDisplay = true
        case 126: // Up
            selectionRect.origin.y = max(0, selectionRect.origin.y - step)
            repositionToolbar()
            needsDisplay = true
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - Annotation Editing

    private func beginAnnotation(at pt: CGPoint) {
        let tool = toolbarState.activeTool
        let ap = AnnotationPoint(x: Double(pt.x), y: Double(pt.y))

        switch tool {
        case .select:
            return

        case .stepNumber:
            let item = AnnotationItem(
                tool: .stepNumber,
                color: toolbarState.selectedColor,
                strokeSize: toolbarState.strokeSize,
                startPoint: ap,
                endPoint: ap,
                stepIndex: document.nextStepNumber()
            )
            document.append(item)
            syncToolbarUndoState()
            needsDisplay = true

        case .text:
            beginInlineText(at: pt)

        case .pen, .highlighter, .mosaic:
            draftAnnotation = AnnotationItem(
                tool: tool,
                color: toolbarState.selectedColor,
                strokeSize: toolbarState.strokeSize,
                filled: toolbarState.fillShape,
                startPoint: ap,
                endPoint: ap,
                points: [ap]
            )
            dragOp = .drawingAnnotation
            needsDisplay = true

        case .rectangle, .ellipse, .arrow, .line:
            draftAnnotation = AnnotationItem(
                tool: tool,
                color: toolbarState.selectedColor,
                strokeSize: toolbarState.strokeSize,
                filled: toolbarState.fillShape,
                startPoint: ap,
                endPoint: ap
            )
            dragOp = .drawingAnnotation
            needsDisplay = true
        }
    }

    private func updateDraftAnnotation(to pt: CGPoint, shiftPressed: Bool) {
        guard var draft = draftAnnotation else { return }
        let clamped = CGPoint(
            x: max(selectionRect.minX, min(selectionRect.maxX, pt.x)),
            y: max(selectionRect.minY, min(selectionRect.maxY, pt.y))
        )
        var target = AnnotationPoint(x: Double(clamped.x), y: Double(clamped.y))

        switch draft.tool {
        case .pen, .highlighter, .mosaic:
            if let last = draft.points.last, last.distance(to: target) >= 1.5 {
                draft.points.append(target)
            }
            draft.endPoint = target

        case .rectangle, .ellipse:
            if shiftPressed {
                let dx = target.x - draft.startPoint.x
                let dy = target.y - draft.startPoint.y
                let side = max(abs(dx), abs(dy))
                target = AnnotationPoint(
                    x: draft.startPoint.x + (dx >= 0 ? side : -side),
                    y: draft.startPoint.y + (dy >= 0 ? side : -side)
                )
            }
            draft.endPoint = target

        case .line, .arrow:
            if shiftPressed {
                let dx = target.x - draft.startPoint.x
                let dy = target.y - draft.startPoint.y
                let angle = round(atan2(dy, dx) / (.pi / 4)) * (.pi / 4)
                let dist = hypot(dx, dy)
                target = AnnotationPoint(
                    x: draft.startPoint.x + cos(angle) * dist,
                    y: draft.startPoint.y + sin(angle) * dist
                )
            }
            draft.endPoint = target

        default:
            draft.endPoint = target
        }

        draftAnnotation = draft
    }

    private func isMeaningfulAnnotation(_ item: AnnotationItem) -> Bool {
        switch item.tool {
        case .pen, .highlighter, .mosaic:
            return item.points.count >= 2 || item.startPoint.distance(to: item.endPoint) >= 3
        case .rectangle, .ellipse, .line, .arrow:
            return item.startPoint.distance(to: item.endPoint) >= 3
        case .text:
            return !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .stepNumber:
            return true
        case .select:
            return false
        }
    }

    private func beginInlineText(at pt: CGPoint, editingItem: AnnotationItem? = nil) {
        cancelInlineText()
        pendingTextOrigin = pt
        editingExistingTextID = editingItem?.id

        let color = editingItem?.color ?? toolbarState.selectedColor
        let sizePreset = editingItem?.strokeSize ?? toolbarState.strokeSize
        let fontSize = CGFloat(sizePreset.fontSize)
        let maxW = max(140, min(360, selectionRect.maxX - pt.x - 8))
        let field = NSTextField(frame: CGRect(x: pt.x, y: pt.y - 2, width: maxW, height: fontSize + 12))
        field.font = SafeAppKitFont.system(ofSize: fontSize, weight: .semibold)
        field.textColor = NSColor(red: color.r, green: color.g, blue: color.b, alpha: 1.0)
        field.backgroundColor = NSColor.black.withAlphaComponent(0.38)
        field.drawsBackground = true
        field.isBezeled = false
        field.focusRingType = .none
        field.wantsLayer = true
        field.layer?.cornerRadius = 4
        field.layer?.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
        field.layer?.borderWidth = 1
        field.placeholderString = "输入标注文字，回车确认"
        field.stringValue = editingItem?.text ?? ""
        field.delegate = self

        addSubview(field)
        inlineTextField = field
        window?.makeFirstResponder(field)
    }

    private func commitInlineTextIfNeeded() {
        guard let field = inlineTextField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let editingID = editingExistingTextID
        field.removeFromSuperview()
        inlineTextField = nil
        editingExistingTextID = nil

        if let editingID {
            if text.isEmpty {
                document.remove(id: editingID)
            } else {
                _ = document.update(id: editingID, recordUndo: true) { item in
                    item.text = text
                }
            }
            syncToolbarUndoState()
            needsDisplay = true
        } else if !text.isEmpty {
            let origin = AnnotationPoint(x: Double(pendingTextOrigin.x), y: Double(pendingTextOrigin.y))
            let item = AnnotationItem(
                tool: .text,
                color: toolbarState.selectedColor,
                strokeSize: toolbarState.strokeSize,
                startPoint: origin,
                endPoint: origin,
                text: text
            )
            document.append(item)
            syncToolbarUndoState()
            needsDisplay = true
        }
        window?.makeFirstResponder(self)
    }

    private func cancelInlineText() {
        inlineTextField?.removeFromSuperview()
        inlineTextField = nil
        editingExistingTextID = nil
        window?.makeFirstResponder(self)
    }

    private func deleteSelectedAnnotation() {
        guard let id = selectedAnnotationID else { return }
        document.remove(id: id)
        selectedAnnotationID = nil
        syncToolbarUndoState()
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineTextIfNeeded()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineText()
            return true
        }
        return false
    }

    private func performUndo() {
        commitInlineTextIfNeeded()
        document.undo()
        syncToolbarUndoState()
        needsDisplay = true
    }

    private func performRedo() {
        commitInlineTextIfNeeded()
        document.redo()
        syncToolbarUndoState()
        needsDisplay = true
    }

    // MARK: - Export Actions

    private func renderSelectionImage(includeRoundedShadow: Bool) -> CGImage? {
        commitInlineTextIfNeeded()
        guard selectionRect.width >= 2, selectionRect.height >= 2 else { return nil }
        return ScreenshotRenderer.renderFinalImage(
            sourceImage: snapshot.image,
            displaySize: bounds.size,
            selectionRect: selectionRect,
            annotations: document.items,
            applyRoundedShadow: includeRoundedShadow,
            cornerRadius: defaultCornerRadius
        )
    }

    private func finishWithCopy() {
        guard let image = renderSelectionImage(includeRoundedShadow: toolbarState.applyRoundedShadow) else {
            onComplete?(.cancel)
            return
        }
        let logicalSize = CGSize(
            width: CGFloat(image.width) / snapshot.scaleFactor,
            height: CGFloat(image.height) / snapshot.scaleFactor
        )
        onComplete?(.copy(image, logicalSize: logicalSize))
    }

    private func finishWithSave() {
        guard let image = renderSelectionImage(includeRoundedShadow: toolbarState.applyRoundedShadow) else {
            onComplete?(.cancel)
            return
        }
        let logicalSize = CGSize(
            width: CGFloat(image.width) / snapshot.scaleFactor,
            height: CGFloat(image.height) / snapshot.scaleFactor
        )
        onComplete?(.save(image, logicalSize: logicalSize))
    }

    private func finishWithPin() {
        guard let image = renderSelectionImage(includeRoundedShadow: false) else {
            onComplete?(.cancel)
            return
        }
        // Convert flipped local selectionRect back into AppKit global screen coordinates
        let screenRect = CGRect(
            x: snapshot.appKitFrame.origin.x + selectionRect.origin.x,
            y: snapshot.appKitFrame.maxY - selectionRect.maxY,
            width: selectionRect.width,
            height: selectionRect.height
        )
        onComplete?(.pin(image, screenRect: screenRect))
    }

    private func finishWithOCR() {
        guard let image = renderSelectionImage(includeRoundedShadow: false) else {
            onComplete?(.cancel)
            return
        }
        onComplete?(.ocr(image))
    }

    private func finishWithScrollCapture() {
        commitInlineTextIfNeeded()
        guard selectionRect.width >= 20, selectionRect.height >= 40 else {
            return
        }
        onComplete?(.scrollRegion(snapshot: snapshot, selectionRect: selectionRect))
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let activeRect: CGRect?
        switch phase {
        case .detecting:
            if let win = hoveredWindow {
                activeRect = CGRect(x: win.bounds.x, y: win.bounds.y, width: win.bounds.width, height: win.bounds.height)
            } else {
                activeRect = nil
            }
        case .selecting, .editing:
            activeRect = selectionRect.width >= 1 && selectionRect.height >= 1 ? selectionRect : nil
        }

        // 1. Dimmed backdrop with punch-out for active window/selection
        ctx.saveGState()
        let maskPath = CGMutablePath()
        maskPath.addRect(bounds)
        if let activeRect {
            maskPath.addRect(activeRect)
        }
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.40))
        ctx.addPath(maskPath)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 2. Render annotations clipped to selectionRect
        if case .editing = phase, let activeRect {
            ctx.saveGState()
            ctx.clip(to: activeRect)
            for item in document.items {
                if item.id == editingExistingTextID { continue }
                ScreenshotRenderer.drawAnnotation(
                    item,
                    in: ctx,
                    displayBounds: bounds,
                    mosaicImageProvider: { [weak self] blockPt in
                        self?.cachedMosaicImage(for: blockPt)
                    }
                )
            }
            if let draft = draftAnnotation {
                ScreenshotRenderer.drawAnnotation(
                    draft,
                    in: ctx,
                    displayBounds: bounds,
                    mosaicImageProvider: { [weak self] blockPt in
                        self?.cachedMosaicImage(for: blockPt)
                    }
                )
            }
            // Highlight selected editable annotation with dashed cyan bounding box
            if let selID = selectedAnnotationID,
               let selectedItem = document.items.first(where: { $0.id == selID }),
               editingExistingTextID != selID {
                let r = selectedItem.boundingRect
                let box = CGRect(x: r.x - 5, y: r.y - 5, width: max(12, r.width + 10), height: max(12, r.height + 10))
                ctx.saveGState()
                ctx.setStrokeColor(CGColor(red: 0.12, green: 0.78, blue: 1.0, alpha: 0.95))
                ctx.setLineWidth(1.5)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.stroke(box)
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }

        // 3. Selection / Window border & handles & HUD badges
        let accentCGColor: CGColor
        switch mode {
        case .annotate:
            accentCGColor = CGColor(red: 0.14, green: 0.56, blue: 1.0, alpha: 1)
        case .ocrOnly:
            accentCGColor = CGColor(red: 0.56, green: 0.34, blue: 0.98, alpha: 1)
        case .scrollRegion:
            accentCGColor = CGColor(red: 0.12, green: 0.74, blue: 0.62, alpha: 1)
        }

        if let activeRect {
            ctx.saveGState()
            ctx.setStrokeColor(accentCGColor)
            ctx.setLineWidth(phaseIsDetecting ? 2.5 : 1.5)
            ctx.stroke(activeRect.insetBy(dx: 0.5, dy: 0.5))
            ctx.restoreGState()

            if case .editing = phase {
                drawResizeHandles(around: activeRect, accentColor: accentCGColor, in: ctx)
            }

            // Dimension / window label pill above selection
            let pixelW = Int(round(activeRect.width * snapshot.scaleFactor))
            let pixelH = Int(round(activeRect.height * snapshot.scaleFactor))
            let modePrefix: String
            switch mode {
            case .annotate: modePrefix = ""
            case .ocrOnly: modePrefix = "OCR · "
            case .scrollRegion: modePrefix = "长截图区域 · "
            }
            let badgeText: String
            if case .detecting = phase, let win = hoveredWindow {
                badgeText = "\(modePrefix)\(win.displayLabel)  \(Int(round(activeRect.width))) × \(Int(round(activeRect.height)))"
            } else {
                badgeText = "\(modePrefix)\(Int(round(activeRect.width))) × \(Int(round(activeRect.height)))  (\(pixelW)×\(pixelH)px)"
            }
            drawInfoPill(text: badgeText, anchoredAbove: activeRect, in: ctx)
        } else if isMouseInside && phaseIsDetecting {
            // Subtle top-center guidance banner
            let guide: String
            switch mode {
            case .annotate:
                guide = "拖拽框选区域 · 单击选中窗口 · 按 C 取色 · 右键/Esc 取消"
            case .ocrOnly:
                guide = "OCR 文字识别 · 框选区域或单击窗口立即提取文字  (Esc 退出)"
            case .scrollRegion:
                guide = "滚动长截图 · 框选可滚动区域或单击窗口后开始滚动拼接  (Esc 退出)"
            }
            drawTopGuideBanner(text: guide, in: ctx)
        }

        // 4. Crosshair + Zoom Magnifier Loupe in detecting & selecting states
        if isMouseInside && (phaseIsDetecting || phaseIsSelecting) {
            drawCrosshair(at: mousePosition, in: ctx)
            if showMagnifier {
                drawMagnifierLoupe(near: mousePosition, in: ctx)
            }
        }
    }

    private var phaseIsDetecting: Bool {
        if case .detecting = phase { return true }
        return false
    }

    private var phaseIsSelecting: Bool {
        if case .selecting = phase { return true }
        return false
    }

    private func drawResizeHandles(around rect: CGRect, accentColor: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        for handle in ResizeHandle.allCases {
            let center = handleCenter(for: handle, in: rect)
            let box = CGRect(
                x: center.x - handleSize * 0.5,
                y: center.y - handleSize * 0.5,
                width: handleSize,
                height: handleSize
            )
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fillEllipse(in: box)
            ctx.setStrokeColor(accentColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: box)
        }
        ctx.restoreGState()
    }

    private func drawInfoPill(text: String, anchoredAbove rect: CGRect, in ctx: CGContext) {
        let attrs = Self.infoPillAttributes
        let textSize = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 9
        let padY: CGFloat = 4
        let pillW = textSize.width + padX * 2
        let pillH = textSize.height + padY * 2

        let x = max(8, min(rect.minX, bounds.width - pillW - 8))
        let y: CGFloat = (rect.minY - pillH - 8 >= 8) ? (rect.minY - pillH - 8) : (rect.minY + 8)
        let pillRect = CGRect(x: round(x), y: round(y), width: ceil(pillW), height: ceil(pillH))

        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.84))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.16))
        ctx.setLineWidth(0.75)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        (text as NSString).draw(
            at: CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY),
            withAttributes: attrs
        )
    }

    private func drawTopGuideBanner(text: String, in ctx: CGContext) {
        let attrs = Self.guideBannerAttributes
        let size = (text as NSString).size(withAttributes: attrs)
        let pillW = size.width + 24
        let pillH = size.height + 12
        let rect = CGRect(x: round((bounds.width - pillW) * 0.5), y: 42, width: pillW, height: pillH)

        ctx.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.82))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()

        (text as NSString).draw(at: CGPoint(x: rect.minX + 12, y: rect.minY + 6), withAttributes: attrs)
    }

    private func drawCrosshair(at pt: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.45))
        ctx.setLineWidth(0.75)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.move(to: CGPoint(x: 0, y: pt.y))
        ctx.addLine(to: CGPoint(x: bounds.width, y: pt.y))
        ctx.move(to: CGPoint(x: pt.x, y: 0))
        ctx.addLine(to: CGPoint(x: pt.x, y: bounds.height))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawMagnifierLoupe(near pt: CGPoint, in ctx: CGContext) {
        let loupeW: CGFloat = 148
        let previewH: CGFloat = 104
        let footerH: CGFloat = 52
        let totalH = previewH + footerH
        let offset: CGFloat = 22

        var x = pt.x + offset
        var y = pt.y + offset
        if x + loupeW + 10 > bounds.width { x = pt.x - loupeW - offset }
        if y + totalH + 10 > bounds.height { y = pt.y - totalH - offset }
        x = max(8, x)
        y = max(8, y)

        let cardRect = CGRect(x: round(x), y: round(y), width: loupeW, height: totalH)
        let previewRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: loupeW, height: previewH)

        ctx.saveGState()
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 12, color: CGColor(gray: 0, alpha: 0.45))
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 0.94))
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Clip inside rounded card
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        if let patch = ScreenshotRenderer.extractMagnifierPatch(
            in: snapshot.image,
            displaySize: bounds.size,
            around: pt,
            pixelRadius: 8
        ) {
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ScreenshotRenderer.drawCGImageTopLeft(patch, in: previewRect, context: ctx)
            ctx.restoreGState()
        }

        // Crosshair overlay inside magnifier
        let centerX = previewRect.midX
        let centerY = previewRect.midY
        ctx.setStrokeColor(CGColor(red: 0.16, green: 0.62, blue: 1.0, alpha: 0.85))
        ctx.setLineWidth(1.2)
        ctx.move(to: CGPoint(x: previewRect.minX, y: centerY))
        ctx.addLine(to: CGPoint(x: previewRect.maxX, y: centerY))
        ctx.move(to: CGPoint(x: centerX, y: previewRect.minY))
        ctx.addLine(to: CGPoint(x: centerX, y: previewRect.maxY))
        ctx.strokePath()

        let centerBox = CGRect(x: centerX - 4, y: centerY - 4, width: 8, height: 8)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        ctx.setLineWidth(1.2)
        ctx.stroke(centerBox)

        // Footer background
        let footerRect = CGRect(x: cardRect.minX, y: previewRect.maxY, width: loupeW, height: footerH)
        ctx.setFillColor(CGColor(gray: 0.10, alpha: 0.96))
        ctx.fill(footerRect)

        // Color swatch + HEX + Color Space + Coordinates
        let rgb = ScreenshotRenderer.samplePixelRGB(
            in: snapshot.image,
            displaySize: bounds.size,
            at: pt,
            colorSpace: colorSpaceOption
        ) ?? (0, 0, 0)
        let hex = PixelColorFormatter.hexString(r: rgb.r, g: rgb.g, b: rgb.b)

        let swatchRect = CGRect(x: footerRect.minX + 10, y: footerRect.minY + 10, width: 14, height: 14)
        let swatchPath = CGPath(roundedRect: swatchRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        ctx.setFillColor(CGColor(red: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1))
        ctx.addPath(swatchPath)
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.45))
        ctx.setLineWidth(0.8)
        ctx.addPath(swatchPath)
        ctx.strokePath()

        ("\(hex) \(colorSpaceOption.shortTag)" as NSString).draw(
            at: CGPoint(x: swatchRect.maxX + 6, y: footerRect.minY + 9),
            withAttributes: Self.loupeHexAttributes
        )

        let coordText = "(\(Int(round(pt.x))), \(Int(round(pt.y)))) · 按 C 取色"
        (coordText as NSString).draw(
            at: CGPoint(x: footerRect.minX + 10, y: footerRect.minY + 30),
            withAttributes: Self.loupeSubAttributes
        )

        ctx.restoreGState()

        // Outer crisp rim
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.25))
        ctx.setLineWidth(1)
        ctx.addPath(cardPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - Helpers

    private func cachedMosaicImage(for blockPt: Double) -> CGImage? {
        if let existing = mosaicCache[blockPt] {
            return existing
        }
        let scale = CGFloat(snapshot.image.width) / max(1, bounds.width)
        if let generated = ScreenshotRenderer.makePixelatedImage(
            from: snapshot.image,
            pixelBlockSize: CGFloat(blockPt) * scale
        ) {
            mosaicCache[blockPt] = generated
            return generated
        }
        return nil
    }

    private func updateHoveredWindow(at pt: CGPoint) {
        let displayBounds = ScreenshotRect(x: 0, y: 0, width: Double(bounds.width), height: Double(bounds.height))
        let windowHit = WindowHitTestEngine.hitTest(
            x: Double(pt.x),
            y: Double(pt.y),
            windowsFrontToBack: snapshot.windows,
            displayBounds: displayBounds
        )

        // Optional opt-in Accessibility sub-element snap (hold Option to force full-window snap)
        if enableAXElementSnap && !NSEvent.modifierFlags.contains(.option) {
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastAXQueryTime >= 0.035 {
                lastAXQueryTime = now
                let cgGlobal = CGPoint(
                    x: snapshot.cgFrame.origin.x + pt.x,
                    y: snapshot.cgFrame.origin.y + pt.y
                )
                if let axElement = AccessibilityElementInspector.elementAt(
                    cgGlobalPoint: cgGlobal,
                    displayCGFrame: snapshot.cgFrame
                ) {
                    hoveredWindow = axElement
                    return
                }
            } else if let prev = hoveredWindow, prev.bounds.contains(x: Double(pt.x), y: Double(pt.y)) {
                return
            }
        }

        hoveredWindow = windowHit
    }

    private func clampedPoint(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(bounds.width, pt.x)),
            y: max(0, min(bounds.height, pt.y))
        )
    }

    private func handleCenter(for handle: ResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func hitTestResizeHandle(at pt: CGPoint) -> ResizeHandle? {
        for handle in ResizeHandle.allCases {
            let center = handleCenter(for: handle, in: selectionRect)
            if hypot(pt.x - center.x, pt.y - center.y) <= handleHitRadius {
                return handle
            }
        }
        return nil
    }

    private func resizedRect(from initial: CGRect, handle: ResizeHandle, to pt: CGPoint) -> CGRect {
        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY

        switch handle {
        case .topLeft: minX = pt.x; minY = pt.y
        case .top: minY = pt.y
        case .topRight: maxX = pt.x; minY = pt.y
        case .right: maxX = pt.x
        case .bottomRight: maxX = pt.x; maxY = pt.y
        case .bottom: maxY = pt.y
        case .bottomLeft: minX = pt.x; maxY = pt.y
        case .left: minX = pt.x
        }

        let norm = CGRect(
            x: min(minX, maxX),
            y: min(minY, maxY),
            width: max(8, abs(maxX - minX)),
            height: max(8, abs(maxY - minY))
        )
        return norm.intersection(bounds)
    }

    private func updateCursor(at pt: CGPoint) {
        switch phase {
        case .detecting, .selecting:
            NSCursor.crosshair.set()
        case .editing:
            if let toolbar = toolbarHostingView, !toolbar.isHidden, toolbar.frame.contains(pt) {
                NSCursor.arrow.set()
                return
            }
            if let handle = hitTestResizeHandle(at: pt) {
                switch handle {
                case .left, .right: NSCursor.resizeLeftRight.set()
                case .top, .bottom: NSCursor.resizeUpDown.set()
                default: NSCursor.crosshair.set()
                }
                return
            }
            if selectionRect.contains(pt) {
                switch toolbarState.activeTool {
                case .select: NSCursor.openHand.set()
                case .text: NSCursor.iBeam.set()
                default: NSCursor.crosshair.set()
                }
            } else {
                NSCursor.arrow.set()
            }
        }
    }
}
