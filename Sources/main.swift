import Cocoa
import SwiftUI

// MARK: - Data Models

struct KeyMappingItem: Identifiable {
    let id = UUID()
    let macSymbol: String
    let macName: String
    let winKey: String
    let flag: NSEvent.ModifierFlags?
}

struct SymbolItem: Identifiable {
    let id = UUID()
    let symbol: String
    let name: String
    let winEquivalent: String
}

struct ShortcutItem: Identifiable {
    let id = UUID()
    let action: String
    let keys: String
}

// MARK: - ViewModel

@MainActor
final class KeyLegendViewModel: ObservableObject {
    @Published var swappedWinAlt: Bool {
        didSet {
            UserDefaults.standard.set(swappedWinAlt, forKey: "swappedWinAlt")
        }
    }
    @Published var backgroundBrightness: Double {
        didSet {
            UserDefaults.standard.set(backgroundBrightness, forKey: "panelBrightness")
            onBrightnessChanged?(backgroundBrightness)
        }
    }
    @Published var activeFlags: NSEvent.ModifierFlags = []
    @Published var launchAtLogin: Bool = false

    var onBrightnessChanged: ((Double) -> Void)?

    private var globalMonitor: Any?
    private var localMonitor: Any?

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.local.MacKeyLegend.plist")
    }

    init() {
        self.swappedWinAlt = UserDefaults.standard.bool(forKey: "swappedWinAlt")
        let savedBrightness = UserDefaults.standard.object(forKey: "panelBrightness") as? Double
        self.backgroundBrightness = savedBrightness ?? 0.86
        self.launchAtLogin = FileManager.default.fileExists(atPath: launchAgentURL.path)
        if self.launchAtLogin {
            syncLaunchAgentPathIfNeeded()
        }
        startMonitoringModifiers()
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    var modifierMappings: [KeyMappingItem] {
        [
            KeyMappingItem(
                macSymbol: "⌘",
                macName: "Command",
                winKey: swappedWinAlt ? "Alt" : "Win ⊞",
                flag: .command
            ),
            KeyMappingItem(
                macSymbol: "⌥",
                macName: "Option",
                winKey: swappedWinAlt ? "Win ⊞" : "Alt",
                flag: .option
            ),
            KeyMappingItem(
                macSymbol: "⌃",
                macName: "Control",
                winKey: "Ctrl",
                flag: .control
            ),
            KeyMappingItem(
                macSymbol: "⇧",
                macName: "Shift",
                winKey: "Shift",
                flag: .shift
            ),
            KeyMappingItem(
                macSymbol: "⇪",
                macName: "Caps Lock",
                winKey: "Caps Lock",
                flag: .capsLock
            ),
        ]
    }

    let extraSymbols: [SymbolItem] = [
        SymbolItem(symbol: "⌫", name: "Delete", winEquivalent: "退格"),
        SymbolItem(symbol: "⌦", name: "Del", winEquivalent: "Delete"),
        SymbolItem(symbol: "⏎", name: "Return", winEquivalent: "Enter"),
        SymbolItem(symbol: "⎋", name: "Esc", winEquivalent: "Esc"),
        SymbolItem(symbol: "⇥", name: "Tab", winEquivalent: "Tab"),
        SymbolItem(symbol: "␣", name: "Space", winEquivalent: "空格"),
        SymbolItem(symbol: "↖↘", name: "Home/End", winEquivalent: "Home/End"),
        SymbolItem(symbol: "⇞⇟", name: "PgUp/Dn", winEquivalent: "PgUp/Dn"),
    ]

    var shortcuts: [ShortcutItem] {
        let cmd = swappedWinAlt ? "Alt" : "Win"
        let opt = swappedWinAlt ? "Win" : "Alt"
        return [
            ShortcutItem(action: "复制 / 粘贴", keys: "⌘C/V (\(cmd)+C/V)"),
            ShortcutItem(action: "文件剪切", keys: "⌘C → ⌥⌘V"),
            ShortcutItem(action: "聚焦搜索", keys: "⌘␣ (\(cmd)+空格)"),
            ShortcutItem(action: "切换应用", keys: "⌘⇥ (\(cmd)+Tab)"),
            ShortcutItem(action: "区域截图", keys: "⇧⌘4 (Shift+\(cmd)+4)"),
            ShortcutItem(action: "录屏面板", keys: "⇧⌘5 (Shift+\(cmd)+5)"),
            ShortcutItem(action: "强制退出", keys: "⌥⌘⎋ (\(opt)+\(cmd)+Esc)"),
            ShortcutItem(action: "立即锁屏", keys: "⌃⌘Q (Ctrl+\(cmd)+Q)"),
        ]
    }

    func isPressed(_ flag: NSEvent.ModifierFlags?) -> Bool {
        guard let flag else { return false }
        return activeFlags.contains(flag)
    }

    func toggleLaunchAtLogin() {
        let fm = FileManager.default
        if launchAtLogin {
            try? fm.removeItem(at: launchAgentURL)
            launchAtLogin = false
        } else {
            writeLaunchAgentPlist()
            launchAtLogin = fm.fileExists(atPath: launchAgentURL.path)
        }
    }

    private func syncLaunchAgentPathIfNeeded() {
        guard let execPath = Bundle.main.executablePath,
              let data = try? Data(contentsOf: launchAgentURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String] else {
            return
        }
        if args.first != execPath {
            writeLaunchAgentPlist()
        }
    }

    private func writeLaunchAgentPlist() {
        guard let execPath = Bundle.main.executablePath else { return }
        let fm = FileManager.default
        let plist: [String: Any] = [
            "Label": "com.local.MacKeyLegend",
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
        ]
        let dir = launchAgentURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        ) {
            try? data.write(to: launchAgentURL)
        }
    }

    private func startMonitoringModifiers() {
        let updateFlags: (NSEvent) -> Void = { [weak self] event in
            let next = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            MainActor.assumeIsolated {
                guard let self, self.activeFlags != next else { return }
                self.activeFlags = next
            }
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: updateFlags)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            updateFlags(event)
            return event
        }
    }
}

// MARK: - SwiftUI Views

struct PopoverContentView: View {
    @ObservedObject var viewModel: KeyLegendViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header + Quick Actions
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color(red: 0.22, green: 0.45, blue: 0.96).opacity(0.22))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .stroke(Color(red: 0.28, green: 0.54, blue: 1.0), lineWidth: 1.4)
                            )
                            .frame(width: 20, height: 18)
                        Text("⌘")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(red: 0.36, green: 0.62, blue: 1.0))
                    }

                    Text("MacKeyLegend")
                        .font(.system(size: 14, weight: .semibold))

                    Text("F2")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.secondary.opacity(0.16))
                        )
                }

                Spacer()

                Button {
                    NSApp.sendAction(#selector(AppDelegate.triggerCapture), to: nil, from: nil)
                } label: {
                    Label("截图 (F1)", systemImage: "camera.viewfinder")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    NSApp.sendAction(#selector(AppDelegate.triggerPin), to: nil, from: nil)
                } label: {
                    Label("贴图 (F3)", systemImage: "pin")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // Highlighted inner content card (MiniDisplay-style clean white card)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    modifiersSection
                    Divider()
                    extraSymbolsSection
                }
                .frame(width: 234)

                Divider()

                shortcutsSection
                    .frame(width: 262)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.96))
                    .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
            )

            // Footer
            HStack(spacing: 12) {
                Toggle("已互换 Win / Alt", isOn: $viewModel.swappedWinAlt)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .help("如果你在「系统设置 → 键盘 → 修饰键」中互换了 Option 和 Command，请勾选此项")

                Spacer()

                Button {
                    viewModel.toggleLaunchAtLogin()
                } label: {
                    Image(systemName: viewModel.launchAtLogin ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12))
                    Text("自启")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundColor(viewModel.launchAtLogin ? .accentColor : .secondary)

                Text("右键调节亮度 / 退出")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary.opacity(0.75))
            }
        }
        .padding(12)
        .frame(width: 556)
    }

    private var cardPrimaryText: Color { Color(white: 0.12) }
    private var cardSecondaryText: Color { Color(white: 0.45) }
    private var cardChipBg: Color { Color.black.opacity(0.06) }

    private var modifiersSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("修饰键（按下物理键可实时高亮）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(cardSecondaryText)
                Spacer()
            }

            ForEach(viewModel.modifierMappings) { item in
                let active = viewModel.isPressed(item.flag)
                HStack(spacing: 8) {
                    Text(item.macSymbol)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .frame(width: 24, alignment: .center)
                        .foregroundColor(active ? .white : cardPrimaryText)

                    Text(item.macName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(active ? .white : cardPrimaryText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 4)

                    Text(item.winKey)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(active ? Color.white.opacity(0.25) : cardChipBg)
                        )
                        .foregroundColor(active ? .white : cardPrimaryText)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(active ? Color.accentColor : Color.clear)
                )
            }
        }
    }

    private var extraSymbolsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("其他常见图标")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(cardSecondaryText)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                ForEach(viewModel.extraSymbols) { item in
                    HStack(spacing: 4) {
                        Text(item.symbol)
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(cardPrimaryText)
                            .frame(minWidth: 22, alignment: .leading)
                        Text(item.winEquivalent)
                            .font(.system(size: 12))
                            .foregroundColor(cardSecondaryText)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(cardChipBg)
                    )
                }
            }
        }
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("高频操作对照")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(cardSecondaryText)

            ForEach(viewModel.shortcuts) { item in
                HStack(spacing: 6) {
                    Text(item.action)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(cardPrimaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(item.keys)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(cardSecondaryText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(cardChipBg)
                )
            }
        }
    }
}

// MARK: - Panel Container View

@MainActor
private final class LegendPanelBackgroundView: NSVisualEffectView {
    var contextMenuProvider: (() -> NSMenu)?

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?()
    }
}

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private var panelBackground: LegendPanelBackgroundView!
    private var outsideClickMonitor: Any?
    private var isContextMenuOpen = false
    private let viewModel = KeyLegendViewModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "⌘⌥"
            button.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.action = #selector(handleStatusItemClick(_:))
            button.target = self
        }

        let hosting = NSHostingController(rootView: PopoverContentView(viewModel: viewModel))
        let fitting = hosting.view.fittingSize

        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: fitting),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .transient]

        let bg = LegendPanelBackgroundView(frame: NSRect(origin: .zero, size: fitting))
        bg.material = .popover
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 10
        bg.layer?.masksToBounds = true
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        bg.contextMenuProvider = { [weak self] in
            self?.makeContextMenu() ?? NSMenu()
        }

        hosting.view.frame = bg.bounds
        hosting.view.autoresizingMask = [.width, .height]
        bg.addSubview(hosting.view)
        p.contentView = bg
        self.panelBackground = bg
        self.panel = p

        applyBrightness(viewModel.backgroundBrightness)
        viewModel.onBrightnessChanged = { [weak self] val in
            self?.applyBrightness(val)
        }

        HotKeyManager.shared.onCaptureHotKey = { [weak self] in
            self?.triggerCapture()
        }
        HotKeyManager.shared.onTogglePanelHotKey = { [weak self] in
            self?.togglePopover(nil)
        }
        HotKeyManager.shared.onPinHotKey = { [weak self] in
            self?.triggerPin()
        }
        HotKeyManager.shared.registerDefaultHotKeys()
        ScreenCaptureService.warmup()
    }

    private func applyBrightness(_ value: Double) {
        let clamped = max(0.1, min(1.0, value))
        // Blend subtle white lift so dragging right visibly brightens even in Dark Mode
        let lift = max(0.0, clamped - 0.35) * 0.45
        let baseColor = NSColor.controlBackgroundColor.withAlphaComponent(0.35 + clamped * 0.45)
        if lift > 0 {
            let whiteOverlay = NSColor.white.withAlphaComponent(lift)
            panelBackground?.layer?.backgroundColor = blendColor(base: baseColor, overlay: whiteOverlay).cgColor
        } else {
            panelBackground?.layer?.backgroundColor = baseColor.cgColor
        }
    }

    private func blendColor(base: NSColor, overlay: NSColor) -> NSColor {
        let b = base.usingColorSpace(.sRGB) ?? base
        let o = overlay.usingColorSpace(.sRGB) ?? overlay
        let a = o.alphaComponent
        let r = b.redComponent * (1 - a) + o.redComponent * a
        let g = b.greenComponent * (1 - a) + o.greenComponent * a
        let bl = b.blueComponent * (1 - a) + o.blueComponent * a
        let alpha = min(1.0, b.alphaComponent + a * (1 - b.alphaComponent))
        return NSColor(srgbRed: r, green: g, blue: bl, alpha: alpha)
    }

    @objc private func handleStatusItemClick(_ sender: AnyObject?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = makeContextMenu()
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        togglePopover(sender)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if panel.isVisible {
            closePanel()
        } else {
            showPanel()
        }
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        let sliderItem = NSMenuItem()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 48))

        let label = NSTextField(labelWithString: "背景亮度")
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: 14, y: 26, width: 172, height: 16)
        container.addSubview(label)

        let slider = NSSlider(
            value: viewModel.backgroundBrightness,
            minValue: 0.1,
            maxValue: 1.0,
            target: self,
            action: #selector(brightnessSliderChanged(_:))
        )
        slider.isContinuous = true
        slider.frame = NSRect(x: 14, y: 5, width: 172, height: 20)
        container.addSubview(slider)

        sliderItem.view = container
        menu.addItem(sliderItem)

        menu.addItem(.separator())

        let toggleItem = NSMenuItem(
            title: panel.isVisible ? "收起面板 (F2)" : "打开面板 (F2)",
            action: #selector(togglePopover(_:)),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let captureItem = NSMenuItem(title: "截图 (F1)", action: #selector(triggerCapture), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)

        let pinItem = NSMenuItem(title: "贴图 (F3)", action: #selector(triggerPin), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 MacKeyLegend", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func brightnessSliderChanged(_ sender: NSSlider) {
        viewModel.backgroundBrightness = sender.doubleValue
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    func menuWillOpen(_ menu: NSMenu) {
        isContextMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        isContextMenuOpen = false
    }

    private func showPanel() {
        guard let button = statusItem.button,
              let btnWindow = button.window else { return }

        let btnFrameOnScreen = btnWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = btnWindow.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame

        let size = panel.frame.size
        var x = btnFrameOnScreen.midX - size.width / 2
        x = min(x, visible.maxX - size.width - 8)
        x = max(visible.minX + 8, x)

        var y = btnFrameOnScreen.minY - size.height - 6
        y = max(visible.minY + 8, y)

        viewModel.activeFlags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        panel.makeKeyAndOrderFront(nil)

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isContextMenuOpen else { return }
                self.closePanel()
            }
        }
    }

    private func closePanel() {
        panel.orderOut(nil)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    @objc func triggerCapture() {
        closePanel()
        CaptureSessionController.shared.startCapture()
    }

    @objc func triggerPin() {
        closePanel()
        PinWindowManager.shared.pinFromPasteboard()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

// MARK: - Entry Point

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
