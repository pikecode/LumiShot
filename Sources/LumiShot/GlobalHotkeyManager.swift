import Foundation
import Carbon
import LumiShotCore

/// System-wide global hotkey manager backed by Carbon `RegisterEventHotKey`.
/// Works across all applications without requiring Accessibility permission.
public final class GlobalHotkeyManager {
    public static let shared = GlobalHotkeyManager()
    public static let statusDidChangeNotification = Notification.Name("LumiShotHotkeyStatusDidChange")

    public var onActionTriggered: ((ShortcutAction) -> Void)?
    public private(set) var failedActions: Set<ShortcutAction> = []

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [ShortcutAction: EventHotKeyRef] = [:]
    private var isSuspended = false

    // FourCharCode "LUMS"
    private let signature: OSType = 0x4C554D53

    private init() {
        installEventHandler()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSettingsChanged),
            name: AppSettingsStore.shortcutsDidChangeNotification,
            object: nil
        )
    }

    deinit {
        unregisterAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    @objc private func handleSettingsChanged() {
        if !isSuspended {
            reloadFromSettings()
        }
    }

    public func reloadFromSettings() {
        unregisterAll()
        failedActions.removeAll()
        guard !isSuspended else { return }

        let store = AppSettingsStore.shared
        for action in ShortcutAction.allCases {
            guard let combo = store.combo(for: action) else { continue }
            register(combo: combo, for: action)
        }
        NotificationCenter.default.post(name: Self.statusDidChangeNotification, object: nil)
    }

    public func suspend() {
        isSuspended = true
        unregisterAll()
    }

    public func resume() {
        isSuspended = false
        reloadFromSettings()
    }

    private func register(combo: KeyCombo, for action: ShortcutAction) {
        let hotKeyID = EventHotKeyID(signature: signature, id: action.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref = ref {
            hotKeyRefs[action] = ref
        } else {
            failedActions.insert(action)
        }
    }

    private func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, eventRef, userData -> OSStatus in
            guard let eventRef = eventRef, let userData = userData else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            if err == noErr, hotKeyID.signature == manager.signature {
                if let action = ShortcutAction.allCases.first(where: { $0.hotKeyID == hotKeyID.id }) {
                    DispatchQueue.main.async {
                        manager.onActionTriggered?(action)
                    }
                    return noErr
                }
            }
            return OSStatus(eventNotHandledErr)
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
    }
}
