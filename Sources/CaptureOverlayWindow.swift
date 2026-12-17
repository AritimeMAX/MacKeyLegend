import Cocoa

@MainActor
final class CaptureSessionController {
    static let shared = CaptureSessionController()
    private var overlayWindow: CaptureOverlayWindow?

    private init() {}

    func startCapture() {
        if overlayWindow != nil {
            overlayWindow?.close()
            overlayWindow = nil
        }

        Task { @MainActor in
            guard let result = await ScreenCaptureService.captureCurrentScreen() else { return }
            let window = CaptureOverlayWindow(
                screen: result.screen,
                capturedImage: result.image,
                onDismiss: { [weak self] in
                    self?.overlayWindow = nil
                }
            )
            self.overlayWindow = window
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@MainActor
private final class CaptureOverlayWindow: NSWindow {
    private let onDismiss: () -> Void
    private var overlayView: CaptureOverlayView!

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(screen: NSScreen, capturedImage: CGImage, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        super.init(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )

        self.level = .screenSaver
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.acceptsMouseMovedEvents = true

        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.wantsLayer = true
        container.layer?.contents = capturedImage
        container.layer?.contentsGravity = .resize
        container.layer?.contentsScale = screen.backingScaleFactor

        overlayView = CaptureOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            capturedImage: capturedImage,
            scaleFactor: screen.backingScaleFactor,
            onClose: { [weak self] in
                self?.closeOverlay()
            }
        )
        overlayView.autoresizingMask = [.width, .height]
        container.addSubview(overlayView)

        self.contentView = container
        self.makeFirstResponder(overlayView)
        NSCursor.crosshair.set()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            if overlayView.handleEscape() {
                return
            }
            closeOverlay()
            return
        }
        super.keyDown(with: event)
    }

    private func closeOverlay() {
        NSCursor.arrow.set()
        orderOut(nil)
        let dismiss = onDismiss
        DispatchQueue.main.async {
            dismiss()
        }
    }
}

@MainActor
private final class CaptureOverlayView: NSView, NSTextFieldDelegate {
    private enum ResizeHandle {
        case none, move
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private let capturedImage: CGImage
    private let scaleFactor: CGFloat
    private let onClose: () -> Void
    private var cachedMosaicImage: CGImage?

    private var selectionRect: CGRect = .zero
    private var hasSelection = false
    private var isCreatingSelection = false
    private var dragStartPoint: CGPoint = .zero
    private var initialRectOnDrag: CGRect = .zero
    private var activeHandle: ResizeHandle = .none

    private var currentTool: AnnotationTool = .none
    private var currentColor: NSColor = .systemRed
    private var currentLineWidth: CGFloat = 3.0
    private var annotations: [AnnotationItem] = []
    private var activeAnnotation: AnnotationItem?

    private var activeTextField: NSTextField?
    private var textAnchorPoint: CGPoint = .zero
    private var draggingTextIndex: Int?
    private var draggingTextOffset: CGPoint = .zero
    private var editingTextIndex: Int?
    private var hoveredTextIndex: Int?

    private let toolbarView = NSVisualEffectView()
    private var toolButtons: [AnnotationTool: NSButton] = [:]
    private var colorButtons: [NSButton] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, capturedImage: CGImage, scaleFactor: CGFloat, onClose: @escaping () -> Void) {
        self.capturedImage = capturedImage
        self.scaleFactor = scaleFactor
        self.onClose = onClose
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setupToolbar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Cursor

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        updateCursor(at: pt)
    }

    private func updateCursor(at pt: CGPoint) {
        if !toolbarView.isHidden && toolbarView.frame.contains(pt) {
            setHoveredTextIndex(nil)
            NSCursor.arrow.set()
            return
        }
        guard hasSelection else {
            setHoveredTextIndex(nil)
            NSCursor.crosshair.set()
            return
        }
        if draggingTextIndex != nil {
            NSCursor.closedHand.set()
            return
        }
        if currentTool == .none || currentTool == .text {
            if let textIdx = hitTestTextAnnotation(at: pt) {
                setHoveredTextIndex(textIdx)
                NSCursor.openHand.set()
                return
            }
        }
        setHoveredTextIndex(nil)

        if currentTool == .text {
            NSCursor.iBeam.set()
            return
        }
        if currentTool != .none {
            NSCursor.crosshair.set()
            return
        }
        let handle = hitTestHandle(at: pt)
        switch handle {
        case .move:
            NSCursor.openHand.set()
        case .top, .bottom:
            NSCursor.resizeUpDown.set()
        case .left, .right:
            NSCursor.resizeLeftRight.set()
        case .topLeft, .topRight, .bottomLeft, .bottomRight, .none:
            NSCursor.crosshair.set()
        }
    }

    private func setHoveredTextIndex(_ idx: Int?) {
        if hoveredTextIndex != idx {
            hoveredTextIndex = idx
            needsDisplay = true
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Dark overlay outside selection (background image is hardware-accelerated on parent layer)
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        if hasSelection && selectionRect.width > 1 && selectionRect.height > 1 {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(selectionRect)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        guard hasSelection, selectionRect.width > 1, selectionRect.height > 1 else { return }

        // 2. Annotations clipped inside selection
        ctx.saveGState()
        ctx.clip(to: selectionRect)
        var allToDraw: [AnnotationItem] = []
        for (idx, item) in annotations.enumerated() {
            if idx == editingTextIndex { continue }
            allToDraw.append(item)
        }
        if let activeAnnotation {
            allToDraw.append(activeAnnotation)
        }
        if cachedMosaicImage == nil && allToDraw.contains(where: { $0.tool == .mosaic }) {
            cachedMosaicImage = AnnotationRenderer.makeMosaicImage(from: capturedImage, pixelScale: scaleFactor)
        }
        AnnotationRenderer.drawAnnotations(
            allToDraw,
            in: ctx,
            baseCGImage: capturedImage,
            cachedMosaicImage: cachedMosaicImage,
            viewBounds: bounds,
            pixelScale: scaleFactor
        )

        // Subtle dashed box when hovering or dragging a text annotation
        let highlightedIdx = draggingTextIndex ?? hoveredTextIndex
        if let idx = highlightedIdx, idx < annotations.count, idx != editingTextIndex {
            let box = textBoundingRect(for: annotations[idx])
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(box)
            ctx.restoreGState()
        }
        ctx.restoreGState()

        // 4. Selection border + 8 resize handles
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.systemBlue.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(selectionRect)

        for pt in handlePoints(for: selectionRect) {
            let handleRect = CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: handleRect)
            ctx.setStrokeColor(NSColor.systemBlue.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: handleRect)
        }
        ctx.restoreGState()

        // 5. Pixel size badge
        drawSizeBadge(in: ctx)
    }

    private func drawSizeBadge(in ctx: CGContext) {
        let pxW = Int(round(selectionRect.width * scaleFactor))
        let pxH = Int(round(selectionRect.height * scaleFactor))
        let text = "\(pxW) × \(pxH)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 7
        let padY: CGFloat = 3
        let badgeW = size.width + padX * 2
        let badgeH = size.height + padY * 2
        let badgeY = selectionRect.minY >= badgeH + 6 ? selectionRect.minY - badgeH - 6 : selectionRect.minY + 6
        let badgeRect = CGRect(x: selectionRect.minX, y: badgeY, width: badgeW, height: badgeH)

        ctx.saveGState()
        let path = CGPath(roundedRect: badgeRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.75).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        (text as NSString).draw(
            at: CGPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY),
            withAttributes: attrs
        )
        ctx.restoreGState()
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)

        if activeTextField != nil {
            commitTextField()
            return
        }

        if !hasSelection {
            isCreatingSelection = true
            dragStartPoint = pt
            selectionRect = CGRect(origin: pt, size: .zero)
            hasSelection = true
            toolbarView.isHidden = true
            needsDisplay = true
            return
        }

        if (currentTool == .none || currentTool == .text),
           let textIdx = hitTestTextAnnotation(at: pt) {
            if event.clickCount == 2 {
                beginEditingTextAnnotation(at: textIdx)
            } else {
                draggingTextIndex = textIdx
                let origin = annotations[textIdx].startPoint
                draggingTextOffset = CGPoint(x: pt.x - origin.x, y: pt.y - origin.y)
                NSCursor.closedHand.set()
                needsDisplay = true
            }
            return
        }

        if event.clickCount == 2 && currentTool == .none && selectionRect.contains(pt) {
            copyToPasteboardAndClose()
            return
        }

        if currentTool != .none && selectionRect.contains(pt) {
            startAnnotation(at: pt)
            return
        }

        let handle = hitTestHandle(at: pt)
        if handle != .none {
            activeHandle = handle
            dragStartPoint = pt
            initialRectOnDrag = selectionRect
            toolbarView.isHidden = true
            return
        }

        // Start a fresh selection if user clicks outside when no tool is selected
        if currentTool == .none {
            annotations.removeAll()
            isCreatingSelection = true
            dragStartPoint = pt
            selectionRect = CGRect(origin: pt, size: .zero)
            toolbarView.isHidden = true
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if activeTextField != nil {
            cancelTextField()
            return
        }

        if currentTool != .none {
            currentTool = .none
            for (_, btn) in toolButtons {
                if let hoverBtn = btn as? HoverToolbarButton {
                    hoverBtn.isToolSelected = false
                } else {
                    btn.layer?.backgroundColor = NSColor.clear.cgColor
                }
            }
            updateCursor(at: convert(event.locationInWindow, from: nil))
            return
        }

        if hasSelection {
            hasSelection = false
            selectionRect = .zero
            annotations.removeAll()
            activeAnnotation = nil
            toolbarView.isHidden = true
            updateCursor(at: convert(event.locationInWindow, from: nil))
            needsDisplay = true
            return
        }

        onClose()
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))

        if isCreatingSelection {
            selectionRect = AnnotationRenderer.normalizedRect(from: dragStartPoint, to: pt)
            needsDisplay = true
            return
        }

        if let idx = draggingTextIndex, idx < annotations.count {
            var next = CGPoint(x: pt.x - draggingTextOffset.x, y: pt.y - draggingTextOffset.y)
            next.x = max(selectionRect.minX, min(next.x, selectionRect.maxX - 12))
            next.y = max(selectionRect.minY, min(next.y, selectionRect.maxY - 12))
            annotations[idx].startPoint = next
            needsDisplay = true
            return
        }

        if activeAnnotation != nil {
            updateAnnotation(to: pt)
            needsDisplay = true
            return
        }

        if activeHandle != .none {
            selectionRect = resizedRect(from: initialRectOnDrag, handle: activeHandle, current: pt)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isCreatingSelection {
            isCreatingSelection = false
            if selectionRect.width < 6 || selectionRect.height < 6 {
                hasSelection = false
                selectionRect = .zero
                toolbarView.isHidden = true
            } else {
                positionToolbar()
                toolbarView.isHidden = false
            }
            needsDisplay = true
            return
        }

        if draggingTextIndex != nil {
            draggingTextIndex = nil
            updateCursor(at: convert(event.locationInWindow, from: nil))
            needsDisplay = true
            return
        }

        if let finished = activeAnnotation {
            annotations.append(finished)
            activeAnnotation = nil
            needsDisplay = true
            return
        }

        if activeHandle != .none {
            activeHandle = .none
            positionToolbar()
            toolbarView.isHidden = false
            needsDisplay = true
        }
    }

    // MARK: - Keyboard Events

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 { // Esc
            if !handleEscape() {
                onClose()
            }
            return
        }

        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if hasSelection {
                copyToPasteboardAndClose()
            }
            return
        }

        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z":
                undoLastAnnotation()
                return
            case "c":
                if hasSelection {
                    copyToPasteboardAndClose()
                }
                return
            default:
                break
            }
        }

        super.keyDown(with: event)
    }

    func handleEscape() -> Bool {
        if activeTextField != nil {
            cancelTextField()
            return true
        }
        return false
    }

    // MARK: - Annotations

    private func startAnnotation(at pt: CGPoint) {
        if currentTool == .text {
            showTextField(at: pt)
            return
        }

        var item = AnnotationItem(
            tool: currentTool,
            color: currentColor,
            lineWidth: currentLineWidth,
            startPoint: pt,
            endPoint: pt
        )
        if currentTool == .pen || currentTool == .mosaic {
            item.points = [pt]
        }
        activeAnnotation = item
    }

    private func updateAnnotation(to pt: CGPoint) {
        guard var item = activeAnnotation else { return }
        switch item.tool {
        case .rect, .arrow:
            item.endPoint = pt
        case .pen, .mosaic:
            item.points.append(pt)
        case .none, .text:
            break
        }
        activeAnnotation = item
    }

    private func textBoundingRect(for item: AnnotationItem) -> CGRect {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: item.fontSize, weight: .semibold),
        ]
        let size = (item.text as NSString).size(withAttributes: attrs)
        return CGRect(
            x: item.startPoint.x - 4,
            y: item.startPoint.y - 2,
            width: max(20, size.width + 8),
            height: max(22, size.height + 4)
        )
    }

    private func hitTestTextAnnotation(at pt: CGPoint) -> Int? {
        for idx in annotations.indices.reversed() {
            guard annotations[idx].tool == .text, idx != editingTextIndex else { continue }
            if textBoundingRect(for: annotations[idx]).contains(pt) {
                return idx
            }
        }
        return nil
    }

    private func beginEditingTextAnnotation(at idx: Int) {
        guard idx < annotations.count else { return }
        let item = annotations[idx]
        editingTextIndex = idx
        showTextField(at: CGPoint(x: item.startPoint.x, y: item.startPoint.y + 10), initialText: item.text, color: item.color)
        needsDisplay = true
    }

    private func showTextField(at pt: CGPoint, initialText: String = "", color: NSColor? = nil) {
        if editingTextIndex == nil {
            commitTextField()
        }
        textAnchorPoint = pt

        let tf = NSTextField(frame: NSRect(x: pt.x, y: pt.y - 12, width: 220, height: 26))
        tf.font = NSFont.systemFont(ofSize: 18, weight: .semibold)
        tf.textColor = color ?? currentColor
        tf.stringValue = initialText
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.55)
        tf.isBordered = true
        tf.focusRingType = .none
        tf.placeholderString = "输入文本，回车确认"
        tf.delegate = self
        addSubview(tf)
        window?.makeFirstResponder(tf)
        activeTextField = tf
    }

    private func commitTextField() {
        guard let tf = activeTextField else { return }
        let content = tf.stringValue.trimmingCharacters(in: .newlines)
        if let idx = editingTextIndex, idx < annotations.count {
            if content.isEmpty {
                annotations.remove(at: idx)
            } else {
                annotations[idx].text = content
            }
            editingTextIndex = nil
        } else if !content.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                color: currentColor,
                lineWidth: currentLineWidth,
                startPoint: CGPoint(x: textAnchorPoint.x, y: textAnchorPoint.y - 10),
                text: content,
                fontSize: 18
            )
            annotations.append(item)
        }
        tf.removeFromSuperview()
        activeTextField = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func cancelTextField() {
        editingTextIndex = nil
        activeTextField?.removeFromSuperview()
        activeTextField = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(insertNewline(_:)) {
            commitTextField()
            return true
        }
        if commandSelector == #selector(cancelOperation(_:)) {
            cancelTextField()
            return true
        }
        return false
    }

    // MARK: - Toolbar Setup

    private func setupToolbar() {
        toolbarView.material = .hudWindow
        toolbarView.blendingMode = .withinWindow
        toolbarView.state = .active
        toolbarView.wantsLayer = true
        toolbarView.layer?.cornerRadius = 10
        toolbarView.layer?.masksToBounds = true
        toolbarView.isHidden = true

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 11, bottom: 7, right: 11)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let tools: [(AnnotationTool, String, String)] = [
            (.rect, "square", "矩形"),
            (.arrow, "arrow.up.right", "箭头"),
            (.pen, "pencil.tip", "画笔"),
            (.mosaic, "checkerboard.rectangle", "马赛克"),
        ]

        for (tool, symbol, tip) in tools {
            let btn = makeIconButton(symbol: symbol, tooltip: tip, target: self, action: #selector(selectTool(_:)))
            btn.tag = tool.rawValue
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }

        let textBtn = makeTextButton(title: "文本", tooltip: "文本标注（写完可拖动/双击修改）", target: self, action: #selector(selectTool(_:)))
        textBtn.tag = AnnotationTool.text.rawValue
        toolButtons[.text] = textBtn
        stack.addArrangedSubview(textBtn)

        let undoBtn = makeIconButton(symbol: "arrow.uturn.backward", tooltip: "撤销 (⌘Z)", target: self, action: #selector(undoLastAnnotation))
        stack.addArrangedSubview(undoBtn)

        stack.addArrangedSubview(makeSeparator())

        // Color dots
        for (idx, color) in AnnotationRenderer.presetColors.enumerated() {
            let dot = HoverColorDotButton(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
            dot.title = ""
            dot.isBordered = false
            dot.wantsLayer = true
            dot.layer?.backgroundColor = color.cgColor
            dot.layer?.cornerRadius = 8
            dot.layer?.borderWidth = idx == 0 ? 2 : 1
            dot.layer?.borderColor = (idx == 0 ? NSColor.white : NSColor.gray.withAlphaComponent(0.6)).cgColor
            dot.tag = idx
            dot.target = self
            dot.action = #selector(selectColor(_:))
            dot.widthAnchor.constraint(equalToConstant: 16).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 16).isActive = true
            colorButtons.append(dot)
            stack.addArrangedSubview(dot)
        }

        stack.addArrangedSubview(makeSeparator())

        let ocrBtn = makeTextButton(title: "OCR", tooltip: "识别文字并展示", target: self, action: #selector(runOCR))
        let translateBtn = makeTextButton(title: "译", tooltip: "识别并翻译文字", target: self, action: #selector(runOCRAndTranslate))
        let saveBtn = makeIconButton(symbol: "square.and.arrow.down", tooltip: "保存 PNG", target: self, action: #selector(saveImage))
        let pinBtn = makeIconButton(symbol: "pin", tooltip: "贴图置顶", target: self, action: #selector(pinSelection))
        let cancelBtn = makeIconButton(symbol: "xmark", tooltip: "取消 (Esc)", target: self, action: #selector(cancelCapture))
        let copyBtn = makeIconButton(symbol: "checkmark.circle.fill", tooltip: "复制到剪贴板 (Enter)", target: self, action: #selector(copyToPasteboardAndClose))
        copyBtn.contentTintColor = .systemGreen

        for btn in [ocrBtn, translateBtn, saveBtn, pinBtn, cancelBtn, copyBtn] {
            stack.addArrangedSubview(btn)
        }

        toolbarView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: toolbarView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toolbarView.bottomAnchor),
        ])

        addSubview(toolbarView)
        toolbarView.frame.size = stack.fittingSize
    }

    private func makeIconButton(symbol: String, tooltip: String, target: AnyObject, action: Selector) -> HoverToolbarButton {
        let btn = HoverToolbarButton()
        btn.isBordered = false
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(config)
        btn.toolTip = tooltip
        btn.target = target
        btn.action = action
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6
        btn.widthAnchor.constraint(equalToConstant: 32).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return btn
    }

    private func makeTextButton(title: String, tooltip: String, target: AnyObject, action: Selector) -> HoverToolbarButton {
        let btn = HoverToolbarButton(title: title, target: target, action: action)
        btn.isBordered = false
        btn.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        btn.toolTip = tooltip
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6
        btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return btn
    }

    private func makeSeparator() -> NSView {
        let sep = NSView()
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.separatorColor.cgColor
        sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
        sep.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return sep
    }

    private func positionToolbar() {
        toolbarView.layoutSubtreeIfNeeded()
        let size = toolbarView.fittingSize
        var x = selectionRect.maxX - size.width
        x = max(8, min(x, bounds.width - size.width - 8))

        let spaceBelow = bounds.height - selectionRect.maxY
        let y: CGFloat
        if spaceBelow >= size.height + 10 {
            y = selectionRect.maxY + 8
        } else if selectionRect.minY >= size.height + 10 {
            y = selectionRect.minY - size.height - 8
        } else {
            y = max(8, selectionRect.maxY - size.height - 8)
        }

        toolbarView.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    // MARK: - Actions

    @objc private func selectTool(_ sender: NSButton) {
        guard let clicked = AnnotationTool(rawValue: sender.tag) else { return }
        currentTool = (currentTool == clicked) ? .none : clicked
        for (tool, btn) in toolButtons {
            let active = (tool == currentTool)
            if let hoverBtn = btn as? HoverToolbarButton {
                hoverBtn.isToolSelected = active
            } else {
                btn.layer?.backgroundColor = active ? NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor : NSColor.clear.cgColor
            }
        }
    }

    @objc private func selectColor(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < AnnotationRenderer.presetColors.count else { return }
        currentColor = AnnotationRenderer.presetColors[idx]
        for (i, dot) in colorButtons.enumerated() {
            dot.layer?.borderWidth = (i == idx) ? 2 : 1
            dot.layer?.borderColor = (i == idx ? NSColor.white : NSColor.gray.withAlphaComponent(0.6)).cgColor
        }
    }

    @objc private func undoLastAnnotation() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        needsDisplay = true
    }

    @objc private func runOCR() {
        performOCR(autoTranslate: false)
    }

    @objc private func runOCRAndTranslate() {
        performOCR(autoTranslate: true)
    }

    private func performOCR(autoTranslate: Bool) {
        commitTextField()
        guard let rendered = AnnotationRenderer.renderCroppedImage(
            baseCGImage: capturedImage,
            cropRectInView: selectionRect,
            viewSize: bounds.size,
            annotations: annotations
        ) else { return }

        let screenOrigin = window?.frame.origin ?? .zero
        let screenHeight = window?.frame.height ?? bounds.height
        let anchorScreenRect = CGRect(
            x: screenOrigin.x + selectionRect.minX,
            y: screenOrigin.y + (screenHeight - selectionRect.maxY),
            width: selectionRect.width,
            height: selectionRect.height
        )
        onClose()
        OCRService.recognizeAndShow(
            image: rendered.cgImage,
            anchorScreenRect: anchorScreenRect,
            autoTranslate: autoTranslate
        )
    }

    @objc private func saveImage() {
        commitTextField()
        guard let rendered = AnnotationRenderer.renderCroppedImage(
            baseCGImage: capturedImage,
            cropRectInView: selectionRect,
            viewSize: bounds.size,
            annotations: annotations
        ) else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "Screenshot-\(formatter.string(from: Date())).png"

        onClose()
        if panel.runModal() == .OK, let url = panel.url,
           let tiff = rendered.nsImage.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let pngData = rep.representation(using: .png, properties: [:]) {
            try? pngData.write(to: url)
            ToastHUD.show("已保存截图")
        }
    }

    @objc private func pinSelection() {
        commitTextField()
        guard let rendered = AnnotationRenderer.renderCroppedImage(
            baseCGImage: capturedImage,
            cropRectInView: selectionRect,
            viewSize: bounds.size,
            annotations: annotations
        ) else { return }

        let screenOrigin = window?.frame.origin ?? .zero
        let screenHeight = window?.frame.height ?? bounds.height
        // Convert flipped view rect to global bottom-left screen coordinates
        let pinFrame = CGRect(
            x: screenOrigin.x + selectionRect.minX,
            y: screenOrigin.y + (screenHeight - selectionRect.maxY),
            width: selectionRect.width,
            height: selectionRect.height
        )
        onClose()
        PinWindowManager.shared.createPin(image: rendered.nsImage, frame: pinFrame)
    }

    @objc private func cancelCapture() {
        onClose()
    }

    @objc private func copyToPasteboardAndClose() {
        commitTextField()
        guard let rendered = AnnotationRenderer.renderCroppedImage(
            baseCGImage: capturedImage,
            cropRectInView: selectionRect,
            viewSize: bounds.size,
            annotations: annotations
        ) else { return }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([rendered.nsImage])
        onClose()
        ToastHUD.show("已复制到剪贴板")
    }

    // MARK: - Geometry Helpers

    private func handlePoints(for rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.midX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.midY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.midX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.midY),
        ]
    }

    private func hitTestHandle(at pt: CGPoint) -> ResizeHandle {
        let handles: [(ResizeHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: selectionRect.minX, y: selectionRect.minY)),
            (.top, CGPoint(x: selectionRect.midX, y: selectionRect.minY)),
            (.topRight, CGPoint(x: selectionRect.maxX, y: selectionRect.minY)),
            (.right, CGPoint(x: selectionRect.maxX, y: selectionRect.midY)),
            (.bottomRight, CGPoint(x: selectionRect.maxX, y: selectionRect.maxY)),
            (.bottom, CGPoint(x: selectionRect.midX, y: selectionRect.maxY)),
            (.bottomLeft, CGPoint(x: selectionRect.minX, y: selectionRect.maxY)),
            (.left, CGPoint(x: selectionRect.minX, y: selectionRect.midY)),
        ]
        for (handle, center) in handles {
            if hypot(pt.x - center.x, pt.y - center.y) <= 9 {
                return handle
            }
        }
        if selectionRect.contains(pt) {
            return .move
        }
        return .none
    }

    private func resizedRect(from base: CGRect, handle: ResizeHandle, current: CGPoint) -> CGRect {
        let dx = current.x - dragStartPoint.x
        let dy = current.y - dragStartPoint.y
        var minX = base.minX
        var minY = base.minY
        var maxX = base.maxX
        var maxY = base.maxY

        switch handle {
        case .move:
            var moved = base.offsetBy(dx: dx, dy: dy)
            moved.origin.x = max(0, min(moved.origin.x, bounds.width - moved.width))
            moved.origin.y = max(0, min(moved.origin.y, bounds.height - moved.height))
            return moved
        case .topLeft:
            minX = min(base.maxX - 10, base.minX + dx)
            minY = min(base.maxY - 10, base.minY + dy)
        case .top:
            minY = min(base.maxY - 10, base.minY + dy)
        case .topRight:
            maxX = max(base.minX + 10, base.maxX + dx)
            minY = min(base.maxY - 10, base.minY + dy)
        case .right:
            maxX = max(base.minX + 10, base.maxX + dx)
        case .bottomRight:
            maxX = max(base.minX + 10, base.maxX + dx)
            maxY = max(base.minY + 10, base.maxY + dy)
        case .bottom:
            maxY = max(base.minY + 10, base.maxY + dy)
        case .bottomLeft:
            minX = min(base.maxX - 10, base.minX + dx)
            maxY = max(base.minY + 10, base.maxY + dy)
        case .left:
            minX = min(base.maxX - 10, base.minX + dx)
        case .none:
            break
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func clampedPoint(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(pt.x, bounds.width)),
            y: max(0, min(pt.y, bounds.height))
        )
    }
}

@MainActor
private final class HoverToolbarButton: NSButton {
    var isToolSelected: Bool = false {
        didSet { updateAppearance(animated: true) }
    }
    private var isHovered: Bool = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance(animated: true)
    }

    private func updateAppearance(animated: Bool) {
        let targetBg: CGColor
        if isToolSelected {
            targetBg = NSColor.controlAccentColor.withAlphaComponent(isHovered ? 0.5 : 0.35).cgColor
        } else {
            targetBg = isHovered ? NSColor.white.withAlphaComponent(0.18).cgColor : NSColor.clear.cgColor
        }

        let scale: CGFloat = isHovered ? 1.12 : 1.0
        let cx = bounds.width / 2
        let cy = bounds.height / 2
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, cx, cy, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -cx, -cy, 0)

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.layer?.backgroundColor = targetBg
                self.layer?.transform = transform
            }
        } else {
            layer?.backgroundColor = targetBg
            layer?.transform = transform
        }
    }
}

@MainActor
private final class HoverColorDotButton: NSButton {
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        animateScale(1.22)
    }

    override func mouseExited(with event: NSEvent) {
        animateScale(1.0)
    }

    private func animateScale(_ scale: CGFloat) {
        let cx = bounds.width / 2
        let cy = bounds.height / 2
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, cx, cy, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -cx, -cy, 0)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.layer?.transform = transform
        }
    }
}
