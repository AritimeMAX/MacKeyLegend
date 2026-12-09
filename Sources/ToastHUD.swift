import Cocoa

@MainActor
enum ToastHUD {
    private static var currentWindow: NSWindow?
    private static var hideWorkItem: DispatchWorkItem?

    static func show(_ message: String, duration: TimeInterval = 1.8) {
        hideWorkItem?.cancel()
        currentWindow?.orderOut(nil)

        let screen = ScreenCaptureService.currentMouseScreen()
        let label = NSTextField(labelWithString: message)
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.sizeToFit()

        let padX: CGFloat = 18
        let padY: CGFloat = 10
        let width = min(screen.frame.width - 80, label.frame.width + padX * 2)
        let height = label.frame.height + padY * 2

        let originX = screen.frame.midX - width / 2
        let originY = screen.frame.minY + 90

        let window = NSWindow(
            contentRect: NSRect(x: originX, y: originY, width: width, height: height),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.level = .statusBar
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .transient]

        let container = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.material = .hudWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = height / 2
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor

        label.frame = NSRect(x: padX, y: padY, width: width - padX * 2, height: label.frame.height)
        container.addSubview(label)

        window.contentView = container
        window.alphaValue = 1.0
        window.orderFrontRegardless()
        currentWindow = window

        let workItem = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                window.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    window.orderOut(nil)
                    if currentWindow === window {
                        currentWindow = nil
                    }
                }
            })
        }
        hideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }
}
