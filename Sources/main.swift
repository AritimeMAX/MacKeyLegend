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
    @Published var activeFlags: NSEvent.ModifierFlags = []
    @Published var launchAtLogin: Bool = false

    private var globalMonitor: Any?
    private var localMonitor: Any?

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.local.MacKeyLegend.plist")
    }

    init() {
        self.swappedWinAlt = UserDefaults.standard.bool(forKey: "swappedWinAlt")
        self.launchAtLogin = FileManager.default.fileExists(atPath: launchAgentURL.path)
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
        SymbolItem(symbol: "⌫", name: "Delete (向后)", winEquivalent: "Backspace"),
        SymbolItem(symbol: "⌦", name: "Forward Del", winEquivalent: "Delete"),
        SymbolItem(symbol: "⏎ / ↩", name: "Return", winEquivalent: "Enter"),
        SymbolItem(symbol: "⎋", name: "Escape", winEquivalent: "Esc"),
        SymbolItem(symbol: "⇥", name: "Tab", winEquivalent: "Tab"),
        SymbolItem(symbol: "␣", name: "Space", winEquivalent: "空格"),
        SymbolItem(symbol: "↖ / ↘", name: "Home / End", winEquivalent: "Home / End"),
        SymbolItem(symbol: "⇞ / ⇟", name: "Page Up / Dn", winEquivalent: "PgUp / PgDn"),
    ]

    var shortcuts: [ShortcutItem] {
        let cmd = swappedWinAlt ? "Alt" : "Win"
        let opt = swappedWinAlt ? "Win" : "Alt"
        return [
            ShortcutItem(action: "复制 / 粘贴", keys: "⌘C / ⌘V (\(cmd)+C/V)"),
            ShortcutItem(action: "文件剪切(移动)", keys: "⌘C 后 ⌥⌘V (\(opt)+\(cmd)+V)"),
            ShortcutItem(action: "聚焦搜索", keys: "⌘␣ (\(cmd)+Space)"),
            ShortcutItem(action: "切换应用", keys: "⌘⇥ (\(cmd)+Tab)"),
            ShortcutItem(action: "区域截图", keys: "⇧⌘4 (Shift+\(cmd)+4)"),
            ShortcutItem(action: "录屏/截图面板", keys: "⇧⌘5 (Shift+\(cmd)+5)"),
            ShortcutItem(action: "强制退出应用", keys: "⌥⌘⎋ (\(opt)+\(cmd)+Esc)"),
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
            guard let execPath = Bundle.main.executablePath else { return }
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
                launchAtLogin = fm.fileExists(atPath: launchAgentURL.path)
            }
        }
    }

    private func startMonitoringModifiers() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor in
                self?.activeFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor in
                self?.activeFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            }
            return event
        }
    }
}

// MARK: - SwiftUI Views

struct PopoverContentView: View {
    @ObservedObject var viewModel: KeyLegendViewModel
    @State private var selectedTab: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack {
                Text("Mac 键位对照")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Picker("", selection: $selectedTab) {
                    Text("键位").tag(0)
                    Text("快捷键").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 120)
            }

            // Quick Capture & Pin Bar
            HStack(spacing: 8) {
                Button {
                    NSApp.sendAction(#selector(AppDelegate.triggerCapture), to: nil, from: nil)
                } label: {
                    Label("截图 (F1)", systemImage: "camera.viewfinder")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    NSApp.sendAction(#selector(AppDelegate.triggerPin), to: nil, from: nil)
                } label: {
                    Label("贴图 (F3)", systemImage: "pin")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if selectedTab == 0 {
                modifiersSection
                Divider()
                extraSymbolsSection
            } else {
                shortcutsSection
            }

            Divider()

            // Footer
            HStack(spacing: 10) {
                Toggle("已互换 Win / Alt", isOn: $viewModel.swappedWinAlt)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .help("如果你在「系统设置 → 键盘 → 修饰键」中互换了 Option 和 Command，请勾选此项")

                Spacer()

                Button {
                    viewModel.toggleLaunchAtLogin()
                } label: {
                    Image(systemName: viewModel.launchAtLogin ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11))
                    Text("自启")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundColor(viewModel.launchAtLogin ? .accentColor : .secondary)

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .frame(width: 310)
    }

    private var modifiersSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("修饰键（按下物理键可实时高亮）")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
            }

            ForEach(viewModel.modifierMappings) { item in
                let active = viewModel.isPressed(item.flag)
                HStack(spacing: 8) {
                    Text(item.macSymbol)
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .frame(width: 24, alignment: .center)
                        .foregroundColor(active ? .white : .primary)

                    Text(item.macName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(active ? .white : .primary)

                    Spacer()

                    Text(item.winKey)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(active ? Color.white.opacity(0.25) : Color.secondary.opacity(0.14))
                        )
                        .foregroundColor(active ? .white : .primary)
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
        VStack(alignment: .leading, spacing: 4) {
            Text("其他常见图标")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                ForEach(viewModel.extraSymbols) { item in
                    HStack(spacing: 4) {
                        Text(item.symbol)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .frame(minWidth: 22, alignment: .leading)
                        Text(item.winEquivalent)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.secondary.opacity(0.08))
                    )
                }
            }
        }
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("高频操作对照")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)

            ForEach(viewModel.shortcuts) { item in
                HStack {
                    Text(item.action)
                        .font(.system(size: 11.5))
                    Spacer()
                    Text(item.keys)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.08))
                )
            }
        }
    }
}

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private let viewModel = KeyLegendViewModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "⌘⌥"
            button.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: PopoverContentView(viewModel: viewModel)
        )

        HotKeyManager.shared.onCaptureHotKey = { [weak self] in
            self?.triggerCapture()
        }
        HotKeyManager.shared.onPinHotKey = { [weak self] in
            self?.triggerPin()
        }
        HotKeyManager.shared.registerDefaultHotKeys()
        ScreenCaptureService.warmup()
    }

    @objc func triggerCapture() {
        popover.performClose(nil)
        CaptureSessionController.shared.startCapture()
    }

    @objc func triggerPin() {
        popover.performClose(nil)
        PinWindowManager.shared.pinFromPasteboard()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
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
