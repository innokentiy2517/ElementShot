import Carbon
import Foundation

struct Shortcut: Equatable {
    static let keys: [(String, Int)] = [
        ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23), ("6", 22),
        ("7", 26), ("8", 28), ("9", 25), ("0", 29),
        ("A", 0), ("B", 11), ("C", 8), ("D", 2), ("E", 14), ("F", 3), ("G", 5),
        ("H", 4), ("I", 34), ("J", 38), ("K", 40), ("L", 37), ("M", 46), ("N", 45),
        ("O", 31), ("P", 35), ("Q", 12), ("R", 15), ("S", 1), ("T", 17), ("U", 32),
        ("V", 9), ("W", 13), ("X", 7), ("Y", 16), ("Z", 6)
    ]
    static let modifiers = [("⌃", controlKey), ("⌥", optionKey), ("⇧", shiftKey), ("⌘", cmdKey)]
    let key: Int
    let mask: Int
    var description: String {
        Self.modifiers.filter { mask & $0.1 != 0 }.map { $0.0 }.joined()
            + (Self.keys.first { $0.1 == key }?.0 ?? "?")
    }
    static var saved: Shortcut {
        Shortcut(key: UserDefaults.standard.integer(forKey: "key"),
                 mask: UserDefaults.standard.integer(forKey: "modifiers"))
    }
}

final class HotKey {
    private let identifier: UInt32
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var active: Shortcut?
    private let action: () -> Void

    convenience init(action: @escaping () -> Void) {
        self.init(identifier: 1, action: action)
    }

    static func cancelLoading(_ action: @escaping () -> Void) -> HotKey? {
        let key = HotKey(identifier: 5, action: action)
        return key.bind(Shortcut(key: kVK_Escape, mask: 0)) ? key : nil
    }

    // Keep these registrations only while the panels are up. The original
    // application remains frontmost. No keyboard monitor or event tap is needed.
    // A conflicting registration leaves the panel's local key path in place.
    static func captureControls(_ handle: @escaping (Int, Bool) -> Void) -> [HotKey] {
        let controls = [(kVK_Escape, 0), (kVK_Tab, 0), (kVK_Tab, shiftKey)]
        return controls.enumerated().compactMap { index, control in
            let (code, mask) = control
            let key = HotKey(identifier: UInt32(index + 2)) { handle(code, mask == shiftKey) }
            return key.bind(Shortcut(key: code, mask: mask)) ? key : nil
        }
    }

    private init(identifier: UInt32, action: @escaping () -> Void) {
        self.identifier = identifier
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var id = EventHotKeyID()
            guard let event, let userData,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x45534854 else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            guard id.id == hotKey.identifier else { return OSStatus(eventNotHandledErr) }
            withExtendedLifetime(hotKey) { hotKey.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ shortcut: Shortcut) -> Bool {
        guard shortcut.mask & (cmdKey | controlKey | optionKey) != 0,
              Shortcut.keys.contains(where: { $0.1 == shortcut.key }) else { return false }
        return bind(shortcut, options: OptionBits(kEventHotKeyExclusive))
    }

    private func bind(_ shortcut: Shortcut, options: OptionBits = 0) -> Bool {
        if active == shortcut { return true }
        guard handler != nil else { return false }
        let id = EventHotKeyID(signature: 0x45534854, id: identifier)
        var newRef: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(shortcut.key), UInt32(shortcut.mask), id,
                                  GetApplicationEventTarget(), options, &newRef) == noErr else { return false }
        if let reference { UnregisterEventHotKey(reference) }
        reference = newRef
        active = shortcut
        return true
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
