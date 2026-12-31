import AppKit
import Carbon
import HotKey

struct ModifierChord {
    private(set) var held: NSEvent.ModifierFlags = []
    var suppressed = false

    mutating func shouldSchedule(_ active: NSEvent.ModifierFlags, keyDown: Bool) -> Bool {
        let added = !active.subtracting(held).isEmpty
        held = active
        if active.isEmpty { suppressed = false }
        if keyDown && !active.isEmpty { suppressed = true }
        // Releasing a longer chord must never trigger a shorter one.
        return added && !suppressed
    }
}

// Capture only while the shortcut popover is open. Keep the largest chord
// when the user releases a modifier-only combination one key at a time.
struct ShortcutRecorder {
    enum Action: Equatable {
        case pass, cancel, clear, invalid
        case bind(NSEvent.ModifierFlags, String)
    }
    private var peak: NSEvent.ModifierFlags = []
    private var usedKey = false

    mutating func record(key: UInt16, flags: NSEvent.ModifierFlags, isModifier: Bool) -> Action {
        let active = flags.intersection([.control, .option, .shift, .command])
        if isModifier {
            if active.isEmpty {
                defer { peak = []; usedKey = false }
                return usedKey || peak.isEmpty ? .pass : .bind(peak, "")
            }
            if !active.subtracting(peak).isEmpty { peak = active }
            return .pass
        }
        usedKey = !active.isEmpty
        if key == kVK_Escape { return .cancel }
        if active.isEmpty {
            switch Int(key) {
            case kVK_Delete, kVK_ForwardDelete: return .clear
            case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Space: return .pass
            default: return .invalid
            }
        }
        guard let letter = Key(carbonKeyCode: UInt32(key))?.description.lowercased(),
              ConfigManager.availableKeyCodes.contains(letter),
              Key(string: letter)?.carbonKeyCode == UInt32(key) else { return .invalid }
        return .bind(active, letter)
    }
}
