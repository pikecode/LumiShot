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

    private let settings: AppSettingsStore
    private var generation = UUID()
    private var dayGenerations: [Date: UUID] = [:]

    struct Request {
        let date: Date
        let day: Date
        let generation: UUID
        let dayGeneration: UUID?
    }

    private convenience init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        self.init(directory: appSupport.appendingPathComponent("LumiShot/History", isDirectory: true), settings: .shared)
    }

    init(directory: URL, settings: AppSettingsStore) {
        self.settings = settings
        historyDir = directory
        indexFile = directory.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        loadFromDisk()
    }

    public var historyDirectoryURL: URL { historyDir }

    var isEnabled: Bool {
        get { settings.keepCaptureHistory }
        set {
            guard newValue != isEnabled else { return }
            settings.keepCaptureHistory = newValue
            generation = UUID()
            dayGenerations.removeAll()
            notify()
        }
    }

    func entries(on day: Date?) -> [CaptureHistoryEntry] {
        guard let day else { return entries }
        return entries.filter { Calendar.current.isDate($0.createdAt, inSameDayAs: day) }
    }

    func request(at date: Date = Date()) -> Request {
        let day = Calendar.current.startOfDay(for: date)
        return Request(date: date, day: day, generation: generation, dayGeneration: dayGenerations[day])
    }

    private func accepts(_ request: Request) -> Bool {
        isEnabled && request.generation == generation && request.dayGeneration == dayGenerations[request.day]
    }

    // 在主线程核对清理范围后才将临时文件移入历史目录。
    @discardableResult
    func record(cgImage: CGImage, sourceLabel: String, pngData: Data? = nil, request: Request? = nil) -> Task<Void, Never>? {
        let ticket = request ?? self.request()
        guard accepts(ticket) else { return nil }
        let id = UUID()
        let entry = CaptureHistoryEntry(id: id, createdAt: ticket.date, width: cgImage.width, height: cgImage.height,
                                        sourceLabel: sourceLabel, fileName: "\(id.uuidString).png")
        let temp = historyDir.appendingPathComponent(".\(id.uuidString).tmp")
        ImageIOHelper.captureActions.enter()
        return Task {
            defer { ImageIOHelper.captureActions.leave() }
            guard accepts(ticket) else { return }
            do {
                try await Task.detached(priority: .utility) {
                    guard let data = pngData ?? ImageIOHelper.encodeImage(cgImage: cgImage, format: .png) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try data.write(to: temp, options: .atomic)
                }.value
                defer { try? FileManager.default.removeItem(at: temp) }
                guard accepts(ticket) else { return }
                var updated = entries + [entry]
                updated.sort { $0.createdAt > $1.createdAt }
                let removed = updated.dropFirst(maxEntries)
                guard !removed.contains(where: { $0.id == id }) else { return }
                let url = fileURL(for: entry)
                try FileManager.default.moveItem(at: temp, to: url)
                do {
                    try commit(Array(updated.prefix(maxEntries)))
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    throw error
                }
                for old in removed { try removeFile(old) }
            } catch {
                reportFailure(error)
            }
        }
    }

    public func fileURL(for entry: CaptureHistoryEntry) -> URL {
        historyDir.appendingPathComponent(entry.fileName)
    }

    /// Decodes the exact lossless original pixel buffer directly via ImageIO (unaffected by 1x/2x display scaling).
    public func loadCGImage(for entry: CaptureHistoryEntry) -> CGImage? {
        let url = fileURL(for: entry)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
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
        remove(entries.filter { $0.id == entry.id })
    }

    public func clearAll() { clear(on: nil) }

    func clear(on day: Date?) {
        if let day {
            dayGenerations[Calendar.current.startOfDay(for: day)] = UUID()
        } else {
            generation = UUID()
            dayGenerations.removeAll()
        }
        remove(entries(on: day))
    }

    private func remove(_ selected: [CaptureHistoryEntry]) {
        var removed = Set<UUID>()
        var failure: Error?
        for entry in selected {
            do {
                try removeFile(entry)
                removed.insert(entry.id)
            } catch { failure = error }
        }
        do {
            try commit(entries.filter { !removed.contains($0.id) })
        } catch {
            entries.removeAll { removed.contains($0.id) }
            notify()
            failure = error
        }
        if let failure { reportFailure(failure) }
    }

    private func removeFile(_ entry: CaptureHistoryEntry) throws {
        thumbnailCache = thumbnailCache.filter { !$0.key.hasPrefix(entry.id.uuidString) }
        let url = fileURL(for: entry)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        try FileManager.default.removeItem(at: url)
    }

    private func commit(_ updated: [CaptureHistoryEntry]) throws {
        try JSONEncoder().encode(updated).write(to: indexFile, options: .atomic)
        entries = updated
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.historyDidChangeNotification, object: self)
    }

    private func reportFailure(_ error: Error) {
        NSLog("LumiShot history: %@", error.localizedDescription)
        FloatingHUDToast.show(L10n.tr("更新截图历史失败，请检查历史目录", "History update failed. Check the history folder."), icon: "exclamationmark.triangle")
    }

    private func loadFromDisk() {
        // Clean up any orphaned temporary files left over from a prior crash or force-quit
        if let items = try? FileManager.default.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.hasPrefix(".") && item.pathExtension == "tmp" {
                try? FileManager.default.removeItem(at: item)
            }
        }
        guard let data = try? Data(contentsOf: indexFile),
              let decoded = try? JSONDecoder().decode([CaptureHistoryEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded.filter {
            $0.fileName == "\($0.id.uuidString).png" && FileManager.default.fileExists(atPath: fileURL(for: $0).path)
        }.sorted { $0.createdAt > $1.createdAt }
    }
}

/// Pure AppKit window displaying recent captures with Copy / Pin / Beautify / OCR / Save / Delete actions.
@MainActor
public final class CaptureHistoryWindowController: NSWindowController {
    public static let shared = CaptureHistoryWindowController()

    private let listStack = NSStackView()
    private let dateMenu = NSPopUpButton()
    private let clearBtn = ActionButton()
    private var selectedDay: Date?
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
        win.minSize = NSSize(width: 600, height: 360)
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
        dateMenu.controlSize = .small
        dateMenu.target = self
        dateMenu.action = #selector(selectDay)
        header.addArrangedSubview(dateMenu)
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

        clearBtn.bezelStyle = .rounded
        clearBtn.controlSize = .small
        clearBtn.onClick = { [weak self] in self?.confirmClear() }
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

    @objc private func selectDay() {
        selectedDay = dateMenu.selectedItem?.representedObject as? Date
        reloadList()
    }

    private func confirmClear() {
        let day = selectedDay
        let scope = day?.formatted(date: .numeric, time: .omitted) ?? L10n.tr("全部日期", "all dates")
        let alert = NSAlert()
        alert.messageText = L10n.tr("清除\(scope)的截图历史？", "Clear capture history for \(scope)?")
        alert.informativeText = L10n.tr("此操作无法撤销。另存的文件会保留。", "This cannot be undone. Separately saved files are kept.")
        alert.addButton(withTitle: L10n.tr("取消", "Cancel"))
        alert.addButton(withTitle: L10n.tr("清除", "Clear")).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        CaptureHistoryManager.shared.clear(on: day)
    }

    private func reloadList() {
        for v in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        window?.title = L10n.tr("LumiShot 截图历史", "LumiShot Capture History")
        let history = CaptureHistoryManager.shared
        var days = Set(history.entries.map { Calendar.current.startOfDay(for: $0.createdAt) })
        if let selectedDay { days.insert(selectedDay) }
        dateMenu.removeAllItems()
        dateMenu.addItem(withTitle: L10n.tr("全部日期", "All Dates"))
        for day in days.sorted(by: >) {
            dateMenu.addItem(withTitle: day.formatted(date: .numeric, time: .omitted))
            dateMenu.lastItem?.representedObject = day
            if day == selectedDay { dateMenu.select(dateMenu.lastItem) }
        }
        let entries = history.entries(on: selectedDay)
        let status = history.isEnabled ? "" : L10n.tr(" · 已暂停", " · Paused")
        countLabel.stringValue = L10n.tr("\(entries.count) 条记录", "\(entries.count) captures") + status
        clearBtn.title = selectedDay == nil ? L10n.tr("清空全部历史", "Clear All") : L10n.tr("清除当天", "Clear Day")
        clearBtn.isEnabled = !entries.isEmpty

        if entries.isEmpty {
            let text = history.isEnabled ? L10n.tr("暂无截图记录", "No captures") : L10n.tr("历史记录已暂停，可在设置中重新开启。", "History is paused. Enable it in Settings.")
            let empty = NSTextField(labelWithString: text)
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
        btnRow.addArrangedSubview(makeSmallButton(L10n.tr("标注", "Edit")) {
            guard let image = CaptureHistoryManager.shared.loadCGImage(for: entry) else {
                FloatingHUDToast.show(L10n.tr("无法读取原图", "Could not load image"), icon: "exclamationmark.triangle")
                return
            }
            ImageAnnotationWindow.present(cgImage: image)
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
