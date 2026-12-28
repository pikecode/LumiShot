import Foundation
import AppKit
import LumiShotCore
import Vision

public enum OCRService {
    /// Performs offline text recognition using macOS native Vision framework (Chinese + English).
    public static func recognizeText(in cgImage: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest { req, error in
                    if let error = error {
                        continuation.resume(throwing: error)
                        return
                    }
                    let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
                    let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                    continuation.resume(returning: lines.joined(separator: "\n"))
                }
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Detects QR codes and barcodes using Vision framework.
    public static func detectBarcodes(in cgImage: CGImage) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNDetectBarcodesRequest { req, error in
                    if let error = error {
                        continuation.resume(throwing: error)
                        return
                    }
                    let obs = (req.results as? [VNBarcodeObservation]) ?? []
                    let payloads = obs.compactMap { $0.payloadStringValue }.filter { !$0.isEmpty }
                    continuation.resume(returning: payloads)
                }

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// Pure AppKit result window displaying recognized OCR text or QR code payloads with copy & URL-open support.
@MainActor
public final class TextResultWindowController: NSWindowController, NSTextViewDelegate {
    private static var openControllers: [TextResultWindowController] = []

    private var closeObserver: NSObjectProtocol?
    private let textView = NSTextView()
    private let countLabel = NSTextField(labelWithString: "")
    private let copyButton = NSButton(title: L10n.tr("复制全部", "Copy All"), target: nil, action: nil)
    private let openLinkButton = NSButton(title: L10n.tr("打开链接", "Open Link"), target: nil, action: nil)

    public static func present(title: String, text: String, previewImage: CGImage? = nil) {
        let controller = TextResultWindowController(title: title, initialText: text)
        openControllers.append(controller)
        controller.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: controller.window,
            queue: .main
        ) { _ in
            Task { @MainActor in
                if let obs = controller.closeObserver {
                    NotificationCenter.default.removeObserver(obs)
                    controller.closeObserver = nil
                }
                openControllers.removeAll(where: { $0 === controller })
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    deinit {
        if let obs = closeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private init(title: String, initialText: String) {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.minSize = NSSize(width: 400, height: 240)
        win.center()
        win.isReleasedWhenClosed = false
        win.level = .floating
        super.init(window: win)

        buildUI(initialText: initialText)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI(initialText: String) {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        // Top action bar
        let topBar = NSStackView()
        topBar.orientation = .horizontal
        topBar.spacing = 8

        countLabel.font = NSFont.systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        topBar.addArrangedSubview(countLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topBar.addArrangedSubview(spacer)

        openLinkButton.bezelStyle = .rounded
        openLinkButton.controlSize = .small
        openLinkButton.target = self
        openLinkButton.action = #selector(openDetectedLink)
        topBar.addArrangedSubview(openLinkButton)

        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.keyEquivalent = "\r"
        copyButton.target = self
        copyButton.action = #selector(copyAllText)
        topBar.addArrangedSubview(copyButton)

        root.addArrangedSubview(topBar)

        // Editable scrollable text area
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        textView.string = initialText
        textView.font = NSFont.systemFont(ofSize: 13.5)
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.delegate = self

        scroll.documentView = textView
        root.addArrangedSubview(scroll)

        updateMeta()
    }

    public func textDidChange(_ notification: Notification) {
        updateMeta()
    }

    private func detectedURL() -> URL? {
        let trimmed = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") {
            return url
        }
        return nil
    }

    private func updateMeta() {
        countLabel.stringValue = L10n.tr("\(textView.string.count) 个字符", "Characters: \(textView.string.count)")
        openLinkButton.isHidden = (detectedURL() == nil)
    }

    @objc private func openDetectedLink() {
        if let url = detectedURL() {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyAllText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textView.string, forType: .string)
        copyButton.title = L10n.tr("已复制 ✓", "Copied ✓")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copyButton.title = L10n.tr("复制全部", "Copy All")
        }
    }
}
