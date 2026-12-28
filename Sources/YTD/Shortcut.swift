// The keyboard shortcut that works in every program (Carbon's hot keys: no permission needed).

import AppKit
import Carbon.HIToolbox

struct Shortcut: Equatable {
    var keyCode: Int
    var modifiers: Int           // Carbon's: cmdKey, optionKey, controlKey, shiftKey

    static let standard = Shortcut(keyCode: kVK_ANSI_Y, modifiers: controlKey | optionKey)

    /// Keys that can be used, by their place on the keyboard: the same in every language's layout.
    static let keys: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
        kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
        kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5",
        kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]

    var label: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { modifiers & $0.0 != 0 }.map(\.1).joined() + (Self.keys[keyCode] ?? "?")
    }

    init(keyCode: Int, modifiers: Int) { self.keyCode = keyCode; self.modifiers = modifiers }

    /// What was pressed, if it can be a shortcut. With one modifier it would take over a key other programs need (⌘C).
    init?(_ e: NSEvent) {
        let on = [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)].filter { e.modifierFlags.contains($0.0) }.map(\.1)
        guard let key = Self.keys[Int(e.keyCode)], key.count > 1 || (on.count >= 2 && on != [shiftKey]) else { return nil }
        self.init(keyCode: Int(e.keyCode), modifiers: on.reduce(0, |))
    }
}

@MainActor
enum GlobalShortcut {
    private static var ref: EventHotKeyRef?
    private static var listening = false
    static var pressed: () -> Void = {}

    /// nil = none. false = another program has this one.
    static func set(_ s: Shortcut?, _ action: @escaping () -> Void) -> Bool {
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
        pressed = action
        guard let s else { return true }
        if !listening {
            listening = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { GlobalShortcut.pressed() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        return RegisterEventHotKey(UInt32(s.keyCode), UInt32(s.modifiers), EventHotKeyID(signature: 0x59544420, id: 1), GetApplicationEventTarget(), 0, &ref) == noErr
    }
}
