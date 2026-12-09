import Cocoa
import SwiftUI
@preconcurrency import Vision

@MainActor
final class OCRResultViewModel: ObservableObject {
    @Published var text: String = ""
    @Published var isLoading: Bool = true
    @Published var errorMessage: String?
}

enum OCRService {
    @MainActor
    static func recognizeAndShow(image: CGImage, anchorScreenRect: CGRect) {
        let vm = OCRResultViewModel()
        OCRResultWindowController.shared.show(viewModel: vm, anchorScreenRect: anchorScreenRect)

        let request = VNRecognizeTextRequest { request, error in
            if let error {
                Task { @MainActor in
                    vm.isLoading = false
                    vm.errorMessage = "识别失败：\(error.localizedDescription)"
                }
                return
            }

            let observations = request.results as? [VNRecognizedTextObservation] ?? []
            let lines = observations.compactMap { $0.topCandidates(1).first?.string }
            let result = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

            Task { @MainActor in
                vm.isLoading = false
                if result.isEmpty {
                    vm.errorMessage = "未识别到文字"
                } else {
                    vm.text = result
                }
            }
        }

        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

        DispatchQueue.global(qos: .userInitiated).async {
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                Task { @MainActor in
                    vm.isLoading = false
                    vm.errorMessage = "执行失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

@MainActor
final class OCRResultWindowController {
    static let shared = OCRResultWindowController()
    private var panel: OCRResultPanel?

    private init() {}

    func show(viewModel: OCRResultViewModel, anchorScreenRect: CGRect) {
        close()

        let panelWidth: CGFloat = 320
        let panelHeight: CGFloat = max(240, min(420, anchorScreenRect.height))
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorScreenRect) })
            ?? ScreenCaptureService.currentMouseScreen()
        let visible = screen.visibleFrame

        // Prefer right side of selection; fallback to left side or inside right edge
        var x = anchorScreenRect.maxX + 10
        if x + panelWidth > visible.maxX - 8 {
            let leftX = anchorScreenRect.minX - panelWidth - 10
            if leftX >= visible.minX + 8 {
                x = leftX
            } else {
                x = visible.maxX - panelWidth - 12
            }
        }

        var y = anchorScreenRect.maxY - panelHeight
        y = max(visible.minY + 12, min(y, visible.maxY - panelHeight - 12))

        let frame = CGRect(x: x, y: y, width: panelWidth, height: panelHeight)
        let newPanel = OCRResultPanel(contentRect: frame, viewModel: viewModel) { [weak self] in
            self?.close()
        }
        self.panel = newPanel
        newPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
private final class OCRResultPanel: NSPanel {
    private let onClose: () -> Void

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(contentRect: CGRect, viewModel: OCRResultViewModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.title = "OCR 识别结果"
        self.titlebarAppearsTransparent = true
        self.isFloatingPanel = true
        self.level = .floating
        self.isMovableByWindowBackground = true
        self.isReleasedWhenClosed = false
        self.minSize = NSSize(width: 240, height: 180)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        self.contentViewController = NSHostingController(
            rootView: OCRResultView(viewModel: viewModel, onClose: onClose)
        )
    }

    override func cancelOperation(_ sender: Any?) {
        onClose()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onClose()
            return
        }
        super.keyDown(with: event)
    }
}

private struct OCRResultView: View {
    @ObservedObject var viewModel: OCRResultViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if viewModel.isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在识别文字…")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage = viewModel.errorMessage {
                VStack(spacing: 8) {
                    Image(systemName: "text.magnifyingglass")
                        .font(.system(size: 24))
                        .foregroundColor(.secondary)
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextEditor(text: $viewModel.text)
                    .font(.system(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                    )
            }

            HStack(spacing: 8) {
                if !viewModel.isLoading && viewModel.errorMessage == nil {
                    Text("\(viewModel.text.count) 字")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("关闭") {
                    onClose()
                }
                .controlSize(.small)

                if !viewModel.text.isEmpty {
                    Button("复制全部") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(viewModel.text, forType: .string)
                        ToastHUD.show("已复制识别文字")
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(minWidth: 240, minHeight: 180)
    }
}
