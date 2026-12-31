import AppKit
import Carbon
import HotKey

struct NextInputShortcut {
    let key: CGKeyCode
    let flags: CGEventFlags

    static let modifiers: [(CGEventFlags, Int, String)] = [
        (.maskControl, kVK_Control, "⌃"),
        (.maskAlternate, kVK_Option, "⌥"),
        (.maskShift, kVK_Shift, "⇧"),
        (.maskCommand, kVK_Command, "⌘"),
        (.maskSecondaryFn, kVK_Function, "fn ")
    ]

    var label: String {
        let prefix = Self.modifiers.filter { flags.contains($0.0) }.map { $0.2 }.joined()
        return prefix + (Key(carbonKeyCode: UInt32(key))?.description ?? String(localized: "Key \(Int(key))"))
    }

    func send(count: Int) {
        let source = CGEventSource(stateID: .hidSystemState)
        let modifiers = NextInputShortcut.modifiers.filter { flags.contains($0.0) }
        var held = CGEventFlags()

        func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }

        for (flag, key, _) in modifiers {
            held.insert(flag)
            post(CGKeyCode(key), down: true, flags: held)
        }
        for _ in 0..<count {
            post(key, down: true, flags: flags)
            usleep(16000)
            post(key, down: false, flags: flags)
        }
        usleep(16000)
        for (flag, key, _) in modifiers.reversed() {
            held.remove(flag)
            post(CGKeyCode(key), down: false, flags: held)
        }
    }

    enum Status {
        case active(NextInputShortcut)
        case disabled
        case unavailable
    }

    // Symbolic hotkey 61 selects the next source. 60 selects the previous one.
    // Query the live binding because defaults may be absent from the preferences file.
    private typealias IsEnabled = @convention(c) (Int32) -> Bool
    private typealias GetValue = @convention(c) (Int32, UnsafeMutablePointer<UInt16>,
        UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt32>) -> Int32

    static func read(id: Int32 = 61) -> Status {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        if let check = dlsym(handle, "CGSIsSymbolicHotKeyEnabled"),
           let get = dlsym(handle, "CGSGetSymbolicHotKeyValue") {
            let enabled = unsafeBitCast(check, to: IsEnabled.self)
            guard enabled(id) else { return .disabled }
            var character: UInt16 = 0, key: UInt16 = 0
            var flags: UInt32 = 0
            let readValue = unsafeBitCast(get, to: GetValue.self)
            guard readValue(id, &character, &key, &flags) == 0 else { return .unavailable }
            return validate(key: Int(key), modifiers: Int(flags))
        }

        let domain = UserDefaults.standard.persistentDomain(forName: "com.apple.symbolichotkeys")
        let bindings = domain?["AppleSymbolicHotKeys"] as? [String: Any]
        guard let item = bindings?[String(id)] as? [String: Any],
              let enabled = item["enabled"] as? Bool else { return .unavailable }
        guard enabled else { return .disabled }
        guard let value = item["value"] as? [String: Any],
              let params = value["parameters"] as? [Int], params.count == 3 else { return .unavailable }
        return validate(key: params[1], modifiers: params[2])
    }

    static func validate(key: Int, modifiers: Int) -> Status {
        guard key != 0xffff else { return .disabled }
        guard (0...127).contains(key), modifiers >= 0,
              !Self.modifiers.contains(where: { $0.1 == key }) else { return .unavailable }
        let flags = CGEventFlags(rawValue: UInt64(modifiers))
        let supported = Self.modifiers.reduce(CGEventFlags.maskNumericPad) { $0.union($1.0) }
        guard flags.isSubset(of: supported) else { return .unavailable }
        return .active(NextInputShortcut(key: CGKeyCode(key), flags: flags))
    }
}

struct SystemShortcutConflicts {
    private var enabled: [KeyCombo] = []
    private var named: [(KeyCombo, String)] = []

    // The public list has live combinations but no action names. Use the
    // settings bundle only for labels, never for its default key assignments.
    private static let labels: [Int32: String] = {
        guard let bundle = Bundle(path: "/System/Library/ExtensionKit/Extensions/KeyboardSettings.appex")
        else { return [:] }
        var names: [Int32: String] = [:]
        func collect(_ entries: [[String: Any]]) {
            for entry in entries {
                // The system plist spells this key "sybmolichotkey".
                if let id = (entry["sybmolichotkey"] ?? entry["symbolichotkey"]) as? Int32,
                   let name = entry["name"] as? String {
                    let key = name.replacingOccurrences(of: "DO_NOT_LOCALIZE: ", with: "")
                    names[id] = bundle.localizedString(forKey: key, value: key, table: "DefaultShortcutsTable")
                }
                if let children = entry["elements"] as? [[String: Any]] { collect(children) }
            }
        }
        for file in ["DefaultShortcutsTable", "DefaultSpacesShortcuts"] {
            guard let url = bundle.url(forResource: file, withExtension: "xml"),
                  let data = try? Data(contentsOf: url),
                  let entries = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [[String: Any]] else { continue }
            collect(entries)
        }
        return names
    }()

    static func read() -> Self? {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let rows = list?.takeRetainedValue() as? [[String: Any]] else { return nil }
        var result = Self()
        result.enabled = rows.compactMap { row in
            guard row[kHISymbolicHotKeyEnabled] as? Bool == true,
                  let key = row[kHISymbolicHotKeyCode] as? UInt32,
                  let flags = row[kHISymbolicHotKeyModifiers] as? UInt32 else { return nil }
            return KeyCombo(carbonKeyCode: key, carbonModifiers: flags)
        }
        for (id, name) in labels {
            guard case .active(let binding) = NextInputShortcut.read(id: id),
                  !binding.flags.contains(.maskSecondaryFn),
                  !binding.flags.contains(.maskNumericPad) else { continue }
            let flags = NSEvent.ModifierFlags(rawValue: UInt(binding.flags.rawValue))
            result.named.append((KeyCombo(carbonKeyCode: UInt32(binding.key), carbonModifiers: flags.carbonFlags), name))
        }
        return result
    }

    func warning(for key: Key?, modifiers: NSEvent.ModifierFlags) -> String? {
        guard let key else { return nil }
        let combo = KeyCombo(key: key, modifiers: modifiers)
        guard enabled.contains(combo) else { return nil }
        let names = named.filter { $0.0 == combo }.map { $0.1 }.sorted()
        return names.isEmpty ? String(localized: "Conflicts with a macOS shortcut") : String(localized: "Conflicts with \(names.formatted(.list(type: .and)))")
    }
}
