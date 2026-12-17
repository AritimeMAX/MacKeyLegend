import Cocoa
import NaturalLanguage
import SwiftUI
import Translation
@preconcurrency import Vision

enum TranslationPairOption: String, CaseIterable, Identifiable {
    case auto = "自动"
    case enToZh = "英 → 中"
    case zhToEn = "中 → 英"
    case jaToZh = "日 → 中"
    case koToZh = "韩 → 中"

    var id: String { rawValue }
}

@MainActor
final class OCRResultViewModel: ObservableObject {
    @Published var text: String = ""
    @Published var translatedText: String = ""
    @Published var isLoading: Bool = true
    @Published var isTranslating: Bool = false
    @Published var showTranslation: Bool = false
    @Published var autoTranslateOnFinish: Bool = false
    @Published var translationOption: TranslationPairOption = .auto
    @Published var errorMessage: String?
    @Published var translationError: String?
}

enum OCRService {
    @MainActor
    static func recognizeAndShow(image: CGImage, anchorScreenRect: CGRect, autoTranslate: Bool = false) {
        let vm = OCRResultViewModel()
        vm.autoTranslateOnFinish = autoTranslate
        vm.showTranslation = autoTranslate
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
                    vm.showTranslation = false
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
    @State private var translationConfig: Any?

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 8) {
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

                if viewModel.showTranslation {
                    Divider()
                    HStack(spacing: 8) {
                        Text("翻译结果")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)

                        Picker("", selection: $viewModel.translationOption) {
                            ForEach(TranslationPairOption.allCases) { opt in
                                Text(opt.rawValue).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .frame(width: 88)
                        .onChange(of: viewModel.translationOption) { _, _ in
                            triggerTranslation()
                        }

                        Spacer()
                        if viewModel.isTranslating {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }

                    if let tErr = viewModel.translationError {
                        Text(tErr)
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.secondary.opacity(0.08))
                            )
                    } else {
                        TextEditor(text: $viewModel.translatedText)
                            .font(.system(size: 12.5))
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
                            )
                    }
                }
            }

            HStack(spacing: 6) {
                if !viewModel.isLoading && viewModel.errorMessage == nil {
                    Text("\(viewModel.text.count) 字")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()

                if !viewModel.text.isEmpty {
                    Button(viewModel.showTranslation ? "重新翻译" : "翻译") {
                        triggerTranslation()
                    }
                    .controlSize(.small)

                    if !viewModel.translatedText.isEmpty {
                        Button("复制译文") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(viewModel.translatedText, forType: .string)
                            ToastHUD.show("已复制译文")
                            onClose()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button("复制原文") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(viewModel.text, forType: .string)
                        ToastHUD.show("已复制识别文字")
                        onClose()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("关闭") {
                    onClose()
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(minWidth: 260, minHeight: 200)
        .onChange(of: viewModel.isLoading) { _, loading in
            if !loading && viewModel.autoTranslateOnFinish && !viewModel.text.isEmpty {
                viewModel.autoTranslateOnFinish = false
                triggerTranslation()
            }
        }

        if #available(macOS 15.0, *) {
            content.translationTask(translationConfig as? TranslationSession.Configuration) { session in
                await performTranslation(using: session)
            }
        } else {
            content
        }
    }

    private func triggerTranslation() {
        let trimmed = viewModel.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.showTranslation = true
        viewModel.translationError = nil

        if #available(macOS 15.0, *) {
            let (source, target) = detectLanguagePair(for: trimmed)

            viewModel.isTranslating = true
            if var existing = translationConfig as? TranslationSession.Configuration {
                existing.source = source
                existing.target = target
                existing.invalidate()
                translationConfig = existing
            } else {
                translationConfig = TranslationSession.Configuration(source: source, target: target)
            }
        } else {
            viewModel.translationError = "原生翻译需要 macOS 15.0 或更高版本"
        }
    }

    @available(macOS 15.0, *)
    private func detectLanguagePair(for text: String) -> (Locale.Language, Locale.Language) {
        switch viewModel.translationOption {
        case .enToZh:
            return (Locale.Language(identifier: "en"), Locale.Language(identifier: "zh-Hans"))
        case .zhToEn:
            return (Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en"))
        case .jaToZh:
            return (Locale.Language(identifier: "ja"), Locale.Language(identifier: "zh-Hans"))
        case .koToZh:
            return (Locale.Language(identifier: "ko"), Locale.Language(identifier: "zh-Hans"))
        case .auto:
            break
        }

        if containsSignificantChinese(text) {
            return (Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en"))
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let dominant = recognizer.dominantLanguage {
            switch dominant {
            case .simplifiedChinese, .traditionalChinese:
                return (Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en"))
            case .japanese:
                return (Locale.Language(identifier: "ja"), Locale.Language(identifier: "zh-Hans"))
            case .korean:
                return (Locale.Language(identifier: "ko"), Locale.Language(identifier: "zh-Hans"))
            case .french, .german, .spanish, .italian, .portuguese, .russian:
                return (Locale.Language(identifier: dominant.rawValue), Locale.Language(identifier: "zh-Hans"))
            default:
                break
            }
        }

        // Always provide an explicit source language so Apple Translation never fails with "unable to detect source language"
        return (Locale.Language(identifier: "en"), Locale.Language(identifier: "zh-Hans"))
    }

    @available(macOS 15.0, *)
    private func performTranslation(using session: TranslationSession) async {
        let sourceText = viewModel.text
        do {
            let response = try await session.translate(sourceText)
            await MainActor.run {
                viewModel.translatedText = response.targetText
                viewModel.isTranslating = false
                viewModel.translationError = nil
            }
        } catch {
            await MainActor.run {
                viewModel.isTranslating = false
                viewModel.translationError = "翻译失败：\(error.localizedDescription)"
            }
        }
    }

    private func containsSignificantChinese(_ str: String) -> Bool {
        var cjkCount = 0
        var total = 0
        for scalar in str.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            total += 1
            if (0x4E00...0x9FFF).contains(scalar.value) {
                cjkCount += 1
            }
        }
        return total > 0 && Double(cjkCount) / Double(total) > 0.25
    }
}
