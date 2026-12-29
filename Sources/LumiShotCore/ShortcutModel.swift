import Foundation
import AppKit

/// Carbon modifier masks mirrored so LumiShotCore stays lightweight and testable.
public enum CarbonModifierMask {
    public static let command: UInt32 = 1 << 8     // cmdKey (256)
    public static let shift: UInt32   = 1 << 9     // shiftKey (512)
    public static let option: UInt32  = 1 << 11    // optionKey (2048)
    public static let control: UInt32 = 1 << 12    // controlKey (4096)
}

public enum ShortcutAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case capture = "capture"
    case repeatCapture = "repeatCapture"
    case scrollingCapture = "scrollingCapture"
    case recordScreen = "recordScreen"
    case quickOCR = "quickOCR"
    case pinClipboard = "pinClipboard"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .capture: return L10n.tr("区域 / 窗口截图", "Region / Window Capture")
        case .repeatCapture: return L10n.tr("重复上次选区", "Reuse Last Selection")
        case .scrollingCapture: return L10n.tr("滚动长截图", "Scrolling Capture")
        case .recordScreen: return L10n.tr("区域录屏", "Region Screen Recording")
        case .quickOCR: return L10n.tr("截图 OCR 文字识别", "Quick OCR")
        case .pinClipboard: return L10n.tr("剪贴板贴图", "Pin from Clipboard")
        }
    }

    public var defaultCombo: KeyCombo {
        switch self {
        case .capture:
            // Option + A (kVK_ANSI_A = 0x00)
            return KeyCombo(keyCode: 0x00, carbonModifiers: CarbonModifierMask.option)
        case .repeatCapture:
            return KeyCombo(keyCode: 0x00, carbonModifiers: CarbonModifierMask.option | CarbonModifierMask.shift)
        case .scrollingCapture:
            // Option + S (kVK_ANSI_S = 0x01)
            return KeyCombo(keyCode: 0x01, carbonModifiers: CarbonModifierMask.option)
        case .recordScreen:
            // Option + R (kVK_ANSI_R = 0x0F)
            return KeyCombo(keyCode: 0x0F, carbonModifiers: CarbonModifierMask.option)
        case .quickOCR:
            // Option + O (kVK_ANSI_O = 0x1F)
            return KeyCombo(keyCode: 0x1F, carbonModifiers: CarbonModifierMask.option)
        case .pinClipboard:
            // Option + V (kVK_ANSI_V = 0x09)
            return KeyCombo(keyCode: 0x09, carbonModifiers: CarbonModifierMask.option)
        }
    }

    public var hotKeyID: UInt32 {
        switch self {
        case .capture: return 1
        case .repeatCapture: return 6
        case .scrollingCapture: return 2
        case .recordScreen: return 3
        case .quickOCR: return 4
        case .pinClipboard: return 5
        }
    }
}

public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public static func from(event: NSEvent) -> KeyCombo? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let modifiers = carbonModifiers(from: flags)
        // Require at least one modifier so single keys don't hijack normal typing
        guard modifiers != 0 else { return nil }
        let code = UInt32(event.keyCode)
        guard KeyCodeMapper.symbol(for: code) != nil else { return nil }
        return KeyCombo(keyCode: code, carbonModifiers: modifiers)
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= CarbonModifierMask.command }
        if flags.contains(.shift)   { result |= CarbonModifierMask.shift }
        if flags.contains(.option)  { result |= CarbonModifierMask.option }
        if flags.contains(.control) { result |= CarbonModifierMask.control }
        return result
    }

    public var displayString: String {
        var parts: [String] = []
        if (carbonModifiers & CarbonModifierMask.control) != 0 { parts.append("⌃") }
        if (carbonModifiers & CarbonModifierMask.option) != 0  { parts.append("⌥") }
        if (carbonModifiers & CarbonModifierMask.shift) != 0   { parts.append("⇧") }
        if (carbonModifiers & CarbonModifierMask.command) != 0 { parts.append("⌘") }
        let keyName = KeyCodeMapper.symbol(for: keyCode) ?? "Key(\(keyCode))"
        parts.append(keyName)
        return parts.joined()
    }

    /// Key equivalent string suitable for `NSMenuItem.keyEquivalent` so macOS renders native right-aligned shortcuts.
    public var menuKeyEquivalent: String {
        KeyCodeMapper.menuKeyEquivalent(for: keyCode) ?? ""
    }

    /// Modifier flags suitable for `NSMenuItem.keyEquivalentModifierMask`.
    public var menuModifierMask: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if (carbonModifiers & CarbonModifierMask.command) != 0 { flags.insert(.command) }
        if (carbonModifiers & CarbonModifierMask.shift) != 0   { flags.insert(.shift) }
        if (carbonModifiers & CarbonModifierMask.option) != 0  { flags.insert(.option) }
        if (carbonModifiers & CarbonModifierMask.control) != 0 { flags.insert(.control) }
        return flags
    }
}

public enum KeyCodeMapper {
    private static let map: [UInt32: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G", 0x06: "Z",
        0x07: "X", 0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E",
        0x0F: "R", 0x10: "Y", 0x11: "T", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4",
        0x16: "6", 0x17: "5", 0x18: "=", 0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8",
        0x1D: "0", 0x1E: "]", 0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P",
        0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";", 0x2A: "\\", 0x2B: ",",
        0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".", 0x31: "Space", 0x32: "`",
        0x24: "↩", 0x30: "⇥", 0x33: "⌫",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑"
    ]

    public static func symbol(for keyCode: UInt32) -> String? {
        map[keyCode]
    }

    public static func menuKeyEquivalent(for keyCode: UInt32) -> String? {
        switch keyCode {
        case 0x31: return " "
        case 0x24: return "\r"
        case 0x30: return "\t"
        case 0x33: return "\u{08}"
        case 0x7A: return String(UnicodeScalar(NSF1FunctionKey)!)
        case 0x78: return String(UnicodeScalar(NSF2FunctionKey)!)
        case 0x63: return String(UnicodeScalar(NSF3FunctionKey)!)
        case 0x76: return String(UnicodeScalar(NSF4FunctionKey)!)
        case 0x60: return String(UnicodeScalar(NSF5FunctionKey)!)
        case 0x61: return String(UnicodeScalar(NSF6FunctionKey)!)
        case 0x62: return String(UnicodeScalar(NSF7FunctionKey)!)
        case 0x64: return String(UnicodeScalar(NSF8FunctionKey)!)
        case 0x65: return String(UnicodeScalar(NSF9FunctionKey)!)
        case 0x6D: return String(UnicodeScalar(NSF10FunctionKey)!)
        case 0x67: return String(UnicodeScalar(NSF11FunctionKey)!)
        case 0x6F: return String(UnicodeScalar(NSF12FunctionKey)!)
        case 0x7B: return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case 0x7C: return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case 0x7D: return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case 0x7E: return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        default:
            guard let sym = map[keyCode], sym.count == 1 else { return nil }
            return sym.lowercased()
        }
    }
}

public enum ImageSaveFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case png = "png"
    case jpeg = "jpg"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .png: return L10n.tr("PNG (无损)", "PNG (Lossless)")
        case .jpeg: return L10n.tr("JPEG (更小体积)", "JPEG (Smaller)")
        }
    }
}

public enum VideoSaveFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case mp4 = "mp4"
    case gif = "gif"

    public var supportsMicrophone: Bool {
        if #available(macOS 15.0, *) { return self == .mp4 }
        return false
    }

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .mp4: return L10n.tr("MP4 视频 (H.264)", "MP4 Video (H.264)")
        case .gif: return L10n.tr("GIF 动图", "Animated GIF")
        }
    }
}

public final class AppSettingsStore: ObservableObject {
    public static let shared = AppSettingsStore()

    public static let shortcutsDidChangeNotification = Notification.Name("LumiShotShortcutsDidChange")

    private let defaults: UserDefaults
    private let shortcutsKey = "lumishot.shortcuts.v2"

    @Published public var shortcuts: [ShortcutAction: KeyCombo] {
        didSet {
            saveShortcuts()
            NotificationCenter.default.post(name: Self.shortcutsDidChangeNotification, object: nil)
        }
    }

    @Published public var saveDirectoryPath: String {
        didSet { defaults.set(saveDirectoryPath, forKey: "lumishot.saveDirectory") }
    }

    @Published public var imageFormat: ImageSaveFormat {
        didSet { defaults.set(imageFormat.rawValue, forKey: "lumishot.imageFormat") }
    }

    @Published public var videoFormat: VideoSaveFormat {
        didSet { defaults.set(videoFormat.rawValue, forKey: "lumishot.videoFormat") }
    }

    @Published public var recordingFPS: Int {
        didSet { defaults.set(recordingFPS, forKey: "lumishot.recordingFPS") }
    }

    @Published public var recordSystemAudio: Bool {
        didSet { defaults.set(recordSystemAudio, forKey: "lumishot.recordSystemAudio") }
    }

    @Published public var recordMicrophone: Bool {
        didSet { defaults.set(recordMicrophone, forKey: "lumishot.recordMicrophone") }
    }

    @Published public var showCursorInRecording: Bool {
        didSet { defaults.set(showCursorInRecording, forKey: "lumishot.showCursorInRecording") }
    }

    @Published public var playCaptureSound: Bool {
        didSet { defaults.set(playCaptureSound, forKey: "lumishot.playCaptureSound") }
    }

    @Published public var recordingCountdown: Bool {
        didSet { defaults.set(recordingCountdown, forKey: "lumishot.recordingCountdown") }
    }

    @Published public var showClicksInRecording: Bool {
        didSet { defaults.set(showClicksInRecording, forKey: "lumishot.showClicksInRecording") }
    }

    @Published public var showKeystrokesInRecording: Bool {
        didSet { defaults.set(showKeystrokesInRecording, forKey: "lumishot.showKeystrokesInRecording") }
    }

    @Published public var autoSaveOnCopy: Bool {
        didSet { defaults.set(autoSaveOnCopy, forKey: "lumishot.autoSaveOnCopy") }
    }

    @Published public var keepCaptureHistory: Bool {
        didSet { defaults.set(keepCaptureHistory, forKey: "lumishot.keepCaptureHistory") }
    }

    @Published public var showCapturePreview: Bool {
        didSet { defaults.set(showCapturePreview, forKey: "lumishot.showCapturePreview") }
    }

    @Published public var appLanguage: AppLanguage {
        didSet {
            defaults.set(appLanguage.rawValue, forKey: "lumishot.appLanguage")
            L10n.currentLanguage = appLanguage
        }
    }

    // Persisted annotation style defaults
    public var lastAnnotationColorIndex: Int {
        get {
            let v = defaults.integer(forKey: "lumishot.lastAnnotationColorIndex")
            return (v >= 0 && v < RGBAColor.palette.count) ? v : 0
        }
        set { defaults.set(newValue, forKey: "lumishot.lastAnnotationColorIndex") }
    }

    public var lastAnnotationLineWidth: CGFloat {
        get {
            let v = defaults.double(forKey: "lumishot.lastAnnotationLineWidth")
            return v > 0 ? CGFloat(v) : 3.5
        }
        set { defaults.set(Double(newValue), forKey: "lumishot.lastAnnotationLineWidth") }
    }

    public var lastTextHasBackground: Bool {
        get {
            if defaults.object(forKey: "lumishot.lastTextHasBackground") == nil { return true }
            return defaults.bool(forKey: "lumishot.lastTextHasBackground")
        }
        set { defaults.set(newValue, forKey: "lumishot.lastTextHasBackground") }
    }

    public var lastRectMaskMode: Bool {
        get { defaults.bool(forKey: "lumishot.lastRectMaskMode") }
        set { defaults.set(newValue, forKey: "lumishot.lastRectMaskMode") }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let defaultSaveDir = (FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path)
            ?? NSHomeDirectory()
        self.saveDirectoryPath = defaults.string(forKey: "lumishot.saveDirectory") ?? defaultSaveDir

        if let fmtRaw = defaults.string(forKey: "lumishot.imageFormat"),
           let fmt = ImageSaveFormat(rawValue: fmtRaw) {
            self.imageFormat = fmt
        } else {
            self.imageFormat = .png
        }

        if let vFmtRaw = defaults.string(forKey: "lumishot.videoFormat"),
           let vFmt = VideoSaveFormat(rawValue: vFmtRaw) {
            self.videoFormat = vFmt
        } else {
            self.videoFormat = .mp4
        }

        let fps = defaults.integer(forKey: "lumishot.recordingFPS")
        self.recordingFPS = (fps == 30 || fps == 60 || fps == 15) ? fps : 30

        if defaults.object(forKey: "lumishot.recordSystemAudio") == nil {
            self.recordSystemAudio = true
        } else {
            self.recordSystemAudio = defaults.bool(forKey: "lumishot.recordSystemAudio")
        }

        self.recordMicrophone = defaults.bool(forKey: "lumishot.recordMicrophone")

        if defaults.object(forKey: "lumishot.showCursorInRecording") == nil {
            self.showCursorInRecording = true
        } else {
            self.showCursorInRecording = defaults.bool(forKey: "lumishot.showCursorInRecording")
        }

        if defaults.object(forKey: "lumishot.playCaptureSound") == nil {
            self.playCaptureSound = true
        } else {
            self.playCaptureSound = defaults.bool(forKey: "lumishot.playCaptureSound")
        }

        if defaults.object(forKey: "lumishot.recordingCountdown") == nil {
            self.recordingCountdown = true
        } else {
            self.recordingCountdown = defaults.bool(forKey: "lumishot.recordingCountdown")
        }

        self.showClicksInRecording = defaults.bool(forKey: "lumishot.showClicksInRecording")
        self.showKeystrokesInRecording = defaults.bool(forKey: "lumishot.showKeystrokesInRecording")
        self.autoSaveOnCopy = defaults.bool(forKey: "lumishot.autoSaveOnCopy")
        self.keepCaptureHistory = defaults.object(forKey: "lumishot.keepCaptureHistory") as? Bool ?? true
        self.showCapturePreview = defaults.object(forKey: "lumishot.showCapturePreview") as? Bool ?? true
        if let langRaw = defaults.string(forKey: "lumishot.appLanguage"),
           let lang = AppLanguage(rawValue: langRaw) {
            self.appLanguage = lang
        } else {
            self.appLanguage = .system
        }

        // 已保存的映射中缺失的动作表示用户清除了快捷键。
        var loaded: [ShortcutAction: KeyCombo] = [:]
        let current = defaults.data(forKey: shortcutsKey)
        if let data = current ?? defaults.data(forKey: "lumishot.shortcuts.v1"),
           let decoded = try? JSONDecoder().decode([String: KeyCombo].self, from: data) {
            for (k, v) in decoded {
                if let action = ShortcutAction(rawValue: k) {
                    loaded[action] = v
                }
            }
            let combo = ShortcutAction.repeatCapture.defaultCombo
            if current == nil && !loaded.values.contains(combo) {
                loaded[.repeatCapture] = combo
            }
        } else {
            for action in ShortcutAction.allCases {
                loaded[action] = action.defaultCombo
            }
        }
        self.shortcuts = loaded
    }

    public func combo(for action: ShortcutAction) -> KeyCombo? {
        shortcuts[action]
    }

    public func setCombo(_ combo: KeyCombo?, for action: ShortcutAction) {
        var copy = shortcuts
        if let combo = combo {
            // Avoid conflicts with other actions
            for (existingAction, existingCombo) in copy where existingAction != action && existingCombo == combo {
                copy.removeValue(forKey: existingAction)
            }
            copy[action] = combo
        } else {
            copy.removeValue(forKey: action)
        }
        shortcuts = copy
    }

    public func resetShortcutsToDefault() {
        var defaultsMap: [ShortcutAction: KeyCombo] = [:]
        for action in ShortcutAction.allCases {
            defaultsMap[action] = action.defaultCombo
        }
        shortcuts = defaultsMap
    }

    private func saveShortcuts() {
        var dict: [String: KeyCombo] = [:]
        for (k, v) in shortcuts {
            dict[k.rawValue] = v
        }
        if let data = try? JSONEncoder().encode(dict) {
            defaults.set(data, forKey: shortcutsKey)
        }
    }

    public func defaultFileURL(prefix: String, ext: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = "\(prefix)_\(formatter.string(from: Date())).\(ext)"
        let dirURL = URL(fileURLWithPath: saveDirectoryPath, isDirectory: true)
        return dirURL.appendingPathComponent(name)
    }
}
