import Foundation
import AppKit
import ImageIO
import LumiShotCore

public struct CaptureHistoryEntry: Identifiable, Codable {
    public let id: UUID
    public let createdAt: Date
    public let width: Int
    public let height: Int
    public let sourceLabel: String
    public let fileName: String

    public init(id: UUID = UUID(), createdAt: Date = Date(), width: Int, height: Int, sourceLabel: String, fileName: String) {
        self.id = id
        self.createdAt = createdAt
        self.width = width
        self.height = height
        self.sourceLabel = sourceLabel
        self.fileName = fileName
    }
}

/// Persists the most recent 20 screenshots locally so clipboard overwrites never lose captures.
@MainActor
public final class CaptureHistoryManager {
    public static let shared = CaptureHistoryManager()
    public static let historyDidChangeNotification = Notification.Name("LumiShotHistoryDidChange")

    public private(set) var entries: [CaptureHistoryEntry] = []
    private let maxEntries = 20
    private let historyDir: URL
    private let indexFile: URL
    private var thumbnailCache: [String: NSImage] = [:]

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        self.historyDir = appSupport.appendingPathComponent("LumiShot/History", isDirectory: true)
        self.indexFile = historyDir.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        loadFromDisk()
    }

    public var historyDirectoryURL: URL { historyDir }

    /// Records a capture in history asynchronously so PNG encoding & disk I/O never stall the main thread.
    public func record(cgImage: CGImage, sourceLabel: String, pngData: Data? = nil) {
        let id = UUID()
        let fileName = "\(id.uuidString).png"
        let dir = historyDir
        let fileURL = dir.appendingPathComponent(fileName)
        let width = cgImage.width
        let height = cgImage.height
        let createdAt = Date()

        Task.detached(priority: .utility) { [weak self] in
            let encoded = pngData ?? ImageIOHelper.encodeImage(cgImage: cgImage, format: .png)
            guard let data = encoded else { return }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
            } catch {
                return
            }

            let entry = CaptureHistoryEntry(
                id: id,
                createdAt: createdAt,
                width: width,
                height: height,
                sourceLabel: sourceLabel,
                fileName: fileName
            )

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.entries.insert(entry, at: 0)

                // Trim old items & remove files + cached thumbs
                while self.entries.count > self.maxEntries {
                    let removed = self.entries.removeLast()
                    try? FileManager.default.removeItem(at: self.fileURL(for: removed))
                    self.evictCache(for: removed.id)
                }

                self.saveIndex()
                NotificationCenter.default.post(name: Self.historyDidChangeNotification, object: nil)
            }
        }
    }

    public func fileURL(for entry: CaptureHistoryEntry) -> URL {
        historyDir.appendingPathComponent(entry.fileName)
    }

    public func loadCGImage(for entry: CaptureHistoryEntry) -> CGImage? {
        let url = fileURL(for: entry)
        guard let nsImg = NSImage(contentsOf: url) else { return nil }
        var rect = CGRect(origin: .zero, size: nsImg.size)
        return nsImg.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// Uses ImageIO hardware-accelerated thumbnail decoding + in-memory cache (avoids decoding full 4K PNGs!).
    public func loadThumbnail(for entry: CaptureHistoryEntry, maxSide: CGFloat = 140) -> NSImage? {
        let key = "\(entry.id.uuidString)_\(Int(maxSide))"
        if let cached = thumbnailCache[key] {
            return cached
        }
        let url = fileURL(for: entry)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide * 2)
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            return nil
        }
        let ratio = min(maxSide / max(1, CGFloat(cgThumb.width)), maxSide / max(1, CGFloat(cgThumb.height)), 1.0)
        let targetSize = NSSize(
            width: max(18, CGFloat(cgThumb.width) * ratio),
            height: max(18, CGFloat(cgThumb.height) * ratio)
        )
        let nsImg = NSImage(cgImage: cgThumb, size: targetSize)
        thumbnailCache[key] = nsImg
        return nsImg
    }

    public func delete(entry: CaptureHistoryEntry) {
        try? FileManager.default.removeItem(at: fileURL(for: entry))
        evictCache(for: entry.id)
        entries.removeAll(where: { $0.id == entry.id })
        saveIndex()
        NotificationCenter.default.post(name: Self.historyDidChangeNotification, object: nil)
    }

    public func clearAll() {
        for e in entries {
            try? FileManager.default.removeItem(at: fileURL(for: e))
        }
        thumbnailCache.removeAll()
        entries.removeAll()
        saveIndex()
        NotificationCenter.default.post(name: Self.historyDidChangeNotification, object: nil)
    }

    private func evictCache(for id: UUID) {
        let prefix = id.uuidString
        thumbnailCache = thumbnailCache.filter { !$0.key.hasPrefix(prefix) }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: indexFile),
              let decoded = try? JSONDecoder().decode([CaptureHistoryEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: indexFile, options: .atomic)
        }
    }
}

/// Pure AppKit window displaying recent captures with Copy / Pin / Beautify / OCR / Save / Delete actions.
@MainActor
public final class CaptureHistoryWindowController: NSWindowController {
    public static let shared = CaptureHistoryWindowController()

    private let listStack = NSStackView()
    private let countLabel = NSTextField(labelWithString: "")
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    private init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.tr("LumiShot 截图历史", "LumiShot Capture History")
        win.minSize = NSSize(width: 520, height: 360)
        win.center()
        win.isReleasedWhenClosed = false
        super.init(window: win)

        buildUI()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleHistoryChanged),
            name: CaptureHistoryManager.historyDidChangeNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowWillClose),
            name: NSWindow.willCloseNotification,
            object: win
        )
    }

    @objc private func handleWindowWillClose() {
        // Release card NSImageViews when the history window is closed to keep idle memory minimal
        for v in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func show() {
        reloadList()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func handleHistoryChanged() {
        if window?.isVisible == true {
            reloadList()
        }
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        // Top bar
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 10
        header.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)

        countLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        header.addArrangedSubview(countLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.addArrangedSubview(spacer)

        let openFolderBtn = ActionButton()
        openFolderBtn.title = L10n.tr("打开目录", "Open Folder")
        openFolderBtn.bezelStyle = .rounded
        openFolderBtn.controlSize = .small
        openFolderBtn.onClick = {
            NSWorkspace.shared.open(CaptureHistoryManager.shared.historyDirectoryURL)
        }
        header.addArrangedSubview(openFolderBtn)

        let clearBtn = ActionButton()
        clearBtn.title = L10n.tr("清空全部历史", "Clear All")
        clearBtn.bezelStyle = .rounded
        clearBtn.controlSize = .small
        clearBtn.onClick = {
            CaptureHistoryManager.shared.clearAll()
        }
        header.addArrangedSubview(clearBtn)
        root.addArrangedSubview(header)

        let sep = NSBox()
        sep.boxType = .separator
        root.addArrangedSubview(sep)

        // Scrollable list
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .windowBackgroundColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let docContainer = FlippedView()
        docContainer.translatesAutoresizingMaskIntoConstraints = false

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 10
        listStack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        listStack.translatesAutoresizingMaskIntoConstraints = false
        docContainer.addSubview(listStack)
        NSLayoutConstraint.activate([
            listStack.leadingAnchor.constraint(equalTo: docContainer.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: docContainer.trailingAnchor),
            listStack.topAnchor.constraint(equalTo: docContainer.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: docContainer.bottomAnchor)
        ])

        scroll.documentView = docContainer
        root.addArrangedSubview(scroll)

        NSLayoutConstraint.activate([
            docContainer.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
    }

    private func reloadList() {
        for v in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        window?.title = L10n.tr("LumiShot 截图历史", "LumiShot Capture History")
        let entries = CaptureHistoryManager.shared.entries
        countLabel.stringValue = L10n.tr("保留最近 \(entries.count) / 20 条截图记录", "Keeping \(entries.count) / 20 recent captures")

        if entries.isEmpty {
            let empty = NSTextField(labelWithString: L10n.tr(
                "暂无截图历史。按下 ⌥A 截一张图就会自动保存在这里，再也不怕剪贴板被覆盖。",
                "No capture history yet. Press ⌥A to take a screenshot and it will be saved here automatically."
            ))
            empty.font = NSFont.systemFont(ofSize: 13)
            empty.textColor = .secondaryLabelColor
            listStack.addArrangedSubview(empty)
            return
        }

        for entry in entries {
            let card = makeEntryCard(entry)
            listStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: listStack.widthAnchor, constant: -32).isActive = true
        }
    }

    private func makeEntryCard(_ entry: CaptureHistoryEntry) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        card.layer?.cornerRadius = 10
        card.layer?.borderWidth = 0.6
        card.layer?.borderColor = NSColor.separatorColor.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false

        let hStack = NSStackView()
        hStack.orientation = .horizontal
        hStack.spacing = 14
        hStack.alignment = .centerY
        hStack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        hStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(hStack)
        NSLayoutConstraint.activate([
            hStack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            hStack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            hStack.topAnchor.constraint(equalTo: card.topAnchor),
            hStack.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])

        // Thumbnail
        let thumbView = NSImageView()
        thumbView.image = CaptureHistoryManager.shared.loadThumbnail(for: entry, maxSide: 96)
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 6
        thumbView.layer?.masksToBounds = true
        thumbView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            thumbView.widthAnchor.constraint(equalToConstant: 96),
            thumbView.heightAnchor.constraint(equalToConstant: 64)
        ])
        hStack.addArrangedSubview(thumbView)

        // Info + buttons
        let infoStack = NSStackView()
        infoStack.orientation = .vertical
        infoStack.alignment = .leading
        infoStack.spacing = 6

        let title = NSTextField(labelWithString: "\(entry.sourceLabel)  ·  \(entry.width) × \(entry.height) px")
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        infoStack.addArrangedSubview(title)

        let time = NSTextField(labelWithString: timeFormatter.string(from: entry.createdAt))
        time.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        time.textColor = .secondaryLabelColor
        infoStack.addArrangedSubview(time)

        let btnRow = NSStackView()
        btnRow.orientation = .horizontal
        btnRow.spacing = 6

        btnRow.addArrangedSubview(makeSmallButton(L10n.tr("复制", "Copy")) {
            if let img = CaptureHistoryManager.shared.loadCGImage(for: entry) {
                ImageIOHelper.copyToPasteboard(cgImage: img)
                FloatingHUDToast.show(L10n.tr("已重新复制到剪贴板", "Copied to clipboard"))
            }
        })
        btnRow.addArrangedSubview(makeSmallButton(L10n.tr("贴图", "Pin")) {
            if let img = CaptureHistoryManager.shared.loadCGImage(for: entry) {
                let scale = NSScreen.main?.backingScaleFactor ?? 2.0
                let w = min(560, max(100, CGFloat(img.width) / scale))
                let h = w * (CGFloat(img.height) / max(1, CGFloat(img.width)))
                let sf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                PinWindowManager.shared.pin(cgImage: img, at: CGRect(x: sf.midX - w / 2, y: sf.midY - h / 2, width: w, height: h))
            }
        })
        btnRow.addArrangedSubview(makeSmallButton(L10n.tr("美化", "Beautify")) {
            if let img = CaptureHistoryManager.shared.loadCGImage(for: entry) {
                BeautifyWindowController.present(cgImage: img)
            }
        })
        btnRow.addArrangedSubview(makeSmallButton("OCR") {
            if let img = CaptureHistoryManager.shared.loadCGImage(for: entry) {
                Task {
                    if let text = try? await OCRService.recognizeText(in: img), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        await MainActor.run {
                            TextResultWindowController.present(title: L10n.tr("OCR 文字识别结果", "OCR Result"), text: text, previewImage: img)
                        }
                    } else {
                        await MainActor.run {
                            FloatingHUDToast.show(L10n.tr("未识别到文字", "No text detected"), icon: "exclamationmark.circle")
                        }
                    }
                }
            }
        })
        btnRow.addArrangedSubview(makeSmallButton(L10n.tr("保存", "Save")) {
            if let img = CaptureHistoryManager.shared.loadCGImage(for: entry),
               let url = ImageIOHelper.saveWithDialog(cgImage: img) {
                FloatingHUDToast.show(L10n.tr("已保存：\(url.lastPathComponent)", "Saved: \(url.lastPathComponent)"))
            }
        })
        btnRow.addArrangedSubview(makeSmallButton(L10n.tr("删除", "Delete")) {
            CaptureHistoryManager.shared.delete(entry: entry)
        })

        infoStack.addArrangedSubview(btnRow)
        hStack.addArrangedSubview(infoStack)

        return card
    }

    private func makeSmallButton(_ title: String, action: @escaping () -> Void) -> NSButton {
        let b = ActionButton()
        b.title = title
        b.bezelStyle = .rounded
        b.controlSize = .small
        b.onClick = action
        return b
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
