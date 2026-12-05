import Carbon

/// System-wide keyboard shortcuts via Carbon's RegisterEventHotKey,
/// which needs no Accessibility permission.
@MainActor
final class HotKeys {
    struct Shortcut {
        let keyCode: UInt32
        let symbol: String
        let title: String
        let action: () -> Void
    }

    /// Every shortcut uses Control-Option-Command plus a key.
    static let modifierSymbols = "⌃⌥⌘"
    private static var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private(set) var shortcuts: [Shortcut] = []

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            DispatchQueue.main.async { MainActor.assumeIsolated { HotKeys.actions[id]?() } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    func register(_ shortcut: Shortcut) {
        let id = UInt32(shortcuts.count + 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, UInt32(controlKey | optionKey | cmdKey),
                                         EventHotKeyID(signature: OSType(0x4C57_5050), id: id), // 'LWPP'
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return } // taken by another app: skip quietly
        refs.append(ref)
        HotKeys.actions[id] = shortcut.action
        shortcuts.append(shortcut)
    }
}

enum KeyCode {
    static let left: UInt32 = 123
    static let right: UInt32 = 124
    static let p: UInt32 = 35
    static let l: UInt32 = 37
    static let m: UInt32 = 46
    static let w: UInt32 = 13
    static let digits: [UInt32] = [18, 19, 20, 21, 23] // 1 … 5
}
