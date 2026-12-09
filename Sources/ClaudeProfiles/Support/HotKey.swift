import Carbon

/// A system-wide shortcut through Carbon's RegisterEventHotKey, which needs no
/// Accessibility permission. Released when the object goes away.
final class HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var handler: EventHandlerRef?
    private static var nextID: UInt32 = 1
    private static let signature = OSType(0x4350_5246)  // "CPRF"

    private var ref: EventHotKeyRef?
    private let id: UInt32

    /// nil when another app already holds the shortcut.
    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        guard Self.installHandler() else { return nil }
        id = Self.nextID
        Self.nextID += 1
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        guard
            RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref)
                == noErr
        else { return nil }
        Self.actions[id] = action
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.actions[id] = nil
    }

    // One handler for every shortcut: each installed handler would see every
    // press and the newest one would swallow the others.
    private static func installHandler() -> Bool {
        if handler != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var pressed = EventHotKeyID()
                let read = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                guard read == noErr, pressed.signature == HotKey.signature, let action = HotKey.actions[pressed.id]
                else { return OSStatus(eventNotHandledErr) }
                action()
                return noErr
            }, 1, &spec, nil, &handler)
        return status == noErr
    }

    /// ⌃⌥⇥, the shortcut that rotates profiles.
    static func cycleProfiles(_ action: @escaping () -> Void) -> HotKey? {
        HotKey(keyCode: kVK_Tab, modifiers: controlKey | optionKey, action: action)
    }

    static func waitingSessions(_ action: @escaping () -> Void) -> HotKey? {
        HotKey(keyCode: kVK_ANSI_Grave, modifiers: controlKey | optionKey, action: action)
    }
}
