import Carbon

/// Global hotkey with separate key-down and key-up callbacks (needed for hold-to-talk).
/// Uses Carbon hot keys, which need no special permission. Callbacks arrive on the main thread.
final class HotKey {
    typealias Handler = () -> Void

    private static var handlers: [UInt32: (down: Handler?, up: Handler?)] = [:]
    private static var nextID: UInt32 = 1
    private static var installed = false

    private let id: UInt32
    private var ref: EventHotKeyRef?

    init?(keyCode: Int, modifiers: Int, onDown: Handler? = nil, onUp: Handler? = nil) {
        HotKey.installHandler()
        id = HotKey.nextID
        HotKey.nextID += 1

        let hotKeyID = EventHotKeyID(signature: 0x4D49_4453 /* 'MIDS' */, id: id)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID,
                                         GetEventDispatcherTarget(), 0, &newRef)
        guard status == 0, newRef != nil else { return nil }
        ref = newRef
        HotKey.handlers[id] = (down: onDown, up: onUp)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        HotKey.handlers[id] = nil
    }

    private static func installHandler() {
        guard !installed else { return }
        installed = true
        let specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard err == 0, let entry = HotKey.handlers[hotKeyID.id] else {
                return OSStatus(eventNotHandledErr)
            }
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) {
                entry.down?()
            } else {
                entry.up?()
            }
            return 0
        }, specs.count, specs, nil, nil)
    }
}
