import Cocoa

@MainActor
final class PinWindowManager {
    static let shared = PinWindowManager()
    private var windows: [PinWindow] = []

    private init() {}

    func createPin(image: NSImage, frame: CGRect? = nil) {
        let targetFrame: CGRect
        if let frame {
            targetFrame = frame
        } else {
            let screen = ScreenCaptureService.currentMouseScreen()
            let maxW = screen.visibleFrame.width * 0.65
            let maxH = screen.visibleFrame.height * 0.65
            var size = image.size
            if size.width > maxW || size.height > maxH {
                let ratio = min(maxW / max(1, size.width), maxH / max(1, size.height))
                size = NSSize(width: round(size.width * ratio), height: round(size.height * ratio))
            }
            size.width = max(80, size.width)
            size.height = max(40, size.height)
            let mouse = NSEvent.mouseLocation
            let x = max(screen.visibleFrame.minX, min(mouse.x - size.width / 2, screen.visibleFrame.maxX - size.width))
            let y = max(screen.visibleFrame.minY, min(mouse.y - size.height / 2, screen.visibleFrame.maxY - size.height))
            targetFrame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        }

        let pinWindow = PinWindow(image: image, contentRect: targetFrame) { [weak self] closed in
            self?.windows.removeAll { $0 === closed }
        }
        windows.append(pinWindow)
        pinWindow.makeKeyAndOrderFront(nil)
    }

    func pinFromPasteboard() {
        let pb = NSPasteboard.general
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let img = images.first {
            createPin(image: img)
            return
        }

        if let text = pb.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rendered = renderTextImage(text)
            createPin(image: rendered)
            return
        }

        ToastHUD.show("剪贴板中没有可贴图的图片或文字")
    }

    func closeAll() {
        let copy = windows
        for win in copy {
            win.closePin()
        }
    }

    private func renderTextImage(_ text: String) -> NSImage {
        let trimmed = String(text.prefix(1500))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]
        let maxSize = NSSize(width: 480, height: 600)
        let rect = (trimmed as NSString).boundingRect(
            with: maxSize,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let pad: CGFloat = 14
        let size = NSSize(width: max(120, ceil(rect.width) + pad * 2), height: max(48, ceil(rect.height) + pad * 2))

        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 8, yRadius: 8).fill()
        (trimmed as NSString).draw(
            in: NSRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2),
            withAttributes: attrs
        )
        image.unlockFocus()
        return image
    }
}

@MainActor
private final class PinWindow: NSWindow {
    private let image: NSImage
    private let pinAspectRatio: CGFloat
    private let onClose: (PinWindow) -> Void

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(image: NSImage, contentRect: CGRect, onClose: @escaping (PinWindow) -> Void) {
        self.image = image
        self.pinAspectRatio = max(0.1, contentRect.width / max(1, contentRect.height))
        self.onClose = onClose
        super.init(
            contentRect: contentRect,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )

        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isReleasedWhenClosed = false
        self.isMovableByWindowBackground = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = PinContentView(image: image, owner: self)
        self.contentView = view
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Esc
            closePin()
            return
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            copyImage()
            return
        }
        super.keyDown(with: event)
    }

    func scale(by deltaY: CGFloat) {
        let factor = deltaY > 0 ? 1.06 : 0.94
        var newW = frame.width * factor
        newW = max(80, min(2800, newW))
        let newH = newW / pinAspectRatio

        let center = CGPoint(x: frame.midX, y: frame.midY)
        let newOrigin = CGPoint(x: center.x - newW / 2, y: center.y - newH / 2)
        setFrame(CGRect(origin: newOrigin, size: CGSize(width: newW, height: newH)), display: true)
    }

    @objc func copyImage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        ToastHUD.show("已复制贴图到剪贴板")
    }

    @objc func saveImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "Pin-\(formatter.string(from: Date())).png"

        if panel.runModal() == .OK, let url = panel.url,
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let pngData = rep.representation(using: .png, properties: [:]) {
            try? pngData.write(to: url)
            ToastHUD.show("已保存贴图")
        }
    }

    @objc func closePin() {
        orderOut(nil)
        DispatchQueue.main.async {
            self.onClose(self)
        }
    }

    @objc func closeAllPins() {
        PinWindowManager.shared.closeAll()
    }
}

@MainActor
private final class PinContentView: NSView {
    private let imageView: NSImageView
    private weak var owner: PinWindow?
    private var dragStartMouseLocation: NSPoint?
    private var dragStartWindowOrigin: NSPoint?

    init(image: NSImage, owner: PinWindow) {
        self.owner = owner
        self.imageView = NSImageView(image: image)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        layer?.masksToBounds = true

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        dragStartMouseLocation = NSEvent.mouseLocation
        dragStartWindowOrigin = owner?.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startMouse = dragStartMouseLocation,
              let startOrigin = dragStartWindowOrigin,
              let owner else { return }
        let current = NSEvent.mouseLocation
        let newOrigin = NSPoint(
            x: startOrigin.x + (current.x - startMouse.x),
            y: startOrigin.y + (current.y - startMouse.y)
        )
        owner.setFrameOrigin(newOrigin)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartMouseLocation = nil
        dragStartWindowOrigin = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > 0.1 else { return }
        owner?.scale(by: event.scrollingDeltaY)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "复制图片 (⌘C)", action: #selector(PinWindow.copyImage), keyEquivalent: "")
        copyItem.target = owner
        menu.addItem(copyItem)

        let saveItem = NSMenuItem(title: "另存为 PNG…", action: #selector(PinWindow.saveImage), keyEquivalent: "")
        saveItem.target = owner
        menu.addItem(saveItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭贴图 (Esc)", action: #selector(PinWindow.closePin), keyEquivalent: "")
        closeItem.target = owner
        menu.addItem(closeItem)

        let closeAllItem = NSMenuItem(title: "关闭所有贴图", action: #selector(PinWindow.closeAllPins), keyEquivalent: "")
        closeAllItem.target = owner
        menu.addItem(closeAllItem)
        return menu
    }
}
