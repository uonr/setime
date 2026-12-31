import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import HotKey
import ServiceManagement
import SwiftUI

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
        return prefix + (Key(carbonKeyCode: UInt32(key))?.description ?? "Key \(key)")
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

    static func read() -> Status {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        if let check = dlsym(handle, "CGSIsSymbolicHotKeyEnabled"),
           let get = dlsym(handle, "CGSGetSymbolicHotKeyValue") {
            let enabled = unsafeBitCast(check, to: IsEnabled.self)
            guard enabled(61) else { return .disabled }
            var character: UInt16 = 0, key: UInt16 = 0
            var flags: UInt32 = 0
            let readValue = unsafeBitCast(get, to: GetValue.self)
            guard readValue(61, &character, &key, &flags) == 0 else { return .unavailable }
            return validate(key: Int(key), modifiers: Int(flags))
        }

        let domain = UserDefaults.standard.persistentDomain(forName: "com.apple.symbolichotkeys")
        let bindings = domain?["AppleSymbolicHotKeys"] as? [String: Any]
        guard let item = bindings?["61"] as? [String: Any],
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

struct ContentView: View {
    @State private var nextShortcut: NextInputShortcut.Status = .unavailable

    private static let disabledShortcutValue = "__disabled__"
    private static let delayFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.minimum = 0
        formatter.maximum = 2
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 3
        formatter.numberStyle = .decimal
        return formatter
    }()

    @State private var inputText = ""
    @StateObject private var configManager = ConfigManager.shared
    @State private var orderedInputSourceIdList:
        [(
            String,
            Key?
        )] = []
    @State private var hotKeyList: [HotKey] = []
    @State private var localModifierOnlyMonitor: Any?
    @State private var globalModifierOnlyMonitor: Any?
    @State private var modifierOnlyShortcutIsPressed = false
    @State private var pendingModifierOnlyShortcut: DispatchWorkItem?
    @State private var suppressModifierOnlyUntilRelease = false
    @State private var showAccessibilityPermissionAlert = false
    @State private var launchAtLoginEnabled = false
    @State private var launchAtLoginRequiresApproval = false
    @State private var launchAtLoginErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "globe")
                    .imageScale(.large)
                    .foregroundStyle(.tint)

                VStack(alignment: .leading, spacing: 2) {
                    Text("setIME")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text("Assign shortcuts and switch input methods.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Configuration")
                    .font(.headline)

                HStack {
                    TextField("", text: .constant(configManager.getConfigFilePath()))
                        .font(.caption)
                        .monospaced()
                        .textFieldStyle(.plain)
                        .padding(6)
                        .background(Color.gray.opacity(0.1))
                        .cornerRadius(6)

                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(configManager.getConfigFilePath(), forType: .string)
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy path to clipboard")
                }

                HStack(spacing: 8) {
                    Button("Reload") {
                        configManager.loadConfiguration()
                        nextShortcut = NextInputShortcut.read()
                        refreshConfiguredInputMethods()
                    }

                    Button("Regenerate") {
                        configManager.regenerateConfiguration()
                        refreshConfiguredInputMethods()
                    }
                }

                Toggle("Open at Login", isOn: launchAtLoginBinding())

                HStack {
                    switch nextShortcut {
                    case .active(let shortcut):
                        Text("Next input source: \(shortcut.label)")
                            .foregroundStyle(.secondary)
                    case .disabled:
                        Label("Enable “Select next source in Input menu” in Keyboard Shortcuts → Input Sources.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    case .unavailable:
                        Label("Cannot read the next input source shortcut. Check Keyboard Shortcuts → Input Sources.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Button("Keyboard Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .font(.caption)

                if launchAtLoginRequiresApproval {
                    HStack(spacing: 8) {
                        Text("Approve setIME in Login Items to finish enabling this.")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Button("Open Login Items") {
                            openLoginItemsSettings()
                        }
                        .font(.caption)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Shortcut Modifiers")
                    .font(.headline)

                HStack(spacing: 12) {
                    ForEach(ConfigManager.availableModifierCodes, id: \.self) { modifier in
                        Toggle(modifierDisplayName(modifier), isOn: modifierBinding(for: modifier))
                    }
                }

                HStack(spacing: 8) {
                    Text("None delay")
                    TextField(
                        "0.12",
                        value: modifierOnlyDelayBinding(),
                        formatter: Self.delayFormatter
                    )
                    .frame(width: 72)
                    Text("seconds")
                        .foregroundColor(.secondary)
                }

                Text("At least one modifier is required. Changes are saved immediately.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Test Input")
                    .font(.headline)
                TextField("Type here to test the current input method", text: $inputText)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Input Methods")
                        .font(.headline)
                    Spacer()
                    Toggle("Follow macOS order", isOn: Binding(
                        get: { configManager.followsSystemOrder },
                        set: { enabled in
                            configManager.setFollowSystemOrder(enabled)
                            refreshConfiguredInputMethods()
                        }
                    ))
                }

                if !configManager.usingSystemOrder {
                    Text(configManager.followsSystemOrder
                         ? "System order unavailable. Drag to match the macOS menu."
                         : "Drag to match the macOS menu order.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                List {
                    ForEach(
                        Array(orderedInputSourceIdList.enumerated()),
                        id: \.element.0
                    ) { _, element in
                        let (id, _) = element

                        HStack(spacing: 12) {
                            if !configManager.usingSystemOrder {
                                Image(systemName: "line.3.horizontal")
                                    .foregroundColor(.secondary)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text(configManager.getInputMethodDisplayName(for: id))
                                    .fontWeight(.medium)
                                Text(verbatim: id)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(verbatim: hotKeyDescription(for: id))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Picker("Shortcut", selection: hotKeyBinding(for: id)) {
                                Text("Disable").tag(Self.disabledShortcutValue)
                                Text("None").tag("")
                                ForEach(ConfigManager.availableKeyCodes, id: \.self) { keyCode in
                                    Text(keyCode.uppercased()).tag(keyCode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 112)

                            Button("Switch Now") {
                                setInputSource(targetInputSourceId: id)
                            }
                        }
                        .padding(.vertical, 6)
                        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                    }
                    .onMove(perform: configManager.usingSystemOrder ? nil : moveInputMethods)
                }
                .listStyle(.plain)
                .frame(minHeight: 220, maxHeight: 380)
            }
        }
        .padding(18)
        .frame(minWidth: 640, minHeight: 620)
        .onAppear {
            nextShortcut = NextInputShortcut.read()
            refreshConfiguredInputMethods()

            // Print configuration file path for user reference
            print("Configuration file path: \(configManager.getConfigFilePath())")

            checkAccessibilityPermission()
            refreshLaunchAtLoginState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            nextShortcut = NextInputShortcut.read()
            refreshSystemOrder()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
        ).receive(on: RunLoop.main)) { _ in
            refreshSystemOrder()
        }
        .onDisappear {
            stopModifierOnlyMonitor()
        }
        .alert(
            "Configuration Error",
            isPresented: Binding(
                get: {
                    configManager.configurationErrorMessage != nil
                },
                set: { isPresented in
                    if !isPresented {
                        configManager.configurationErrorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(configManager.configurationErrorMessage ?? "")
        }
        .alert("Accessibility Permission Required", isPresented: $showAccessibilityPermissionAlert) {
            Button("Open System Settings") {
                requestAccessibilityPermission()
                openAccessibilitySettings()
            }
            Button("Later", role: .cancel) {}
        } message: {
            Text("setIME needs Accessibility permission to send the keyboard events used for switching input methods.")
        }
        .alert(
            "Login Item Error",
            isPresented: Binding(
                get: {
                    launchAtLoginErrorMessage != nil
                },
                set: { isPresented in
                    if !isPresented {
                        launchAtLoginErrorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(launchAtLoginErrorMessage ?? "")
        }
    }

    func launchAtLoginBinding() -> Binding<Bool> {
        Binding(
            get: {
                launchAtLoginEnabled
            },
            set: { isEnabled in
                updateLaunchAtLogin(isEnabled: isEnabled)
            }
        )
    }

    func refreshLaunchAtLoginState() {
        switch SMAppService.mainApp.status {
        case .enabled:
            launchAtLoginEnabled = true
            launchAtLoginRequiresApproval = false
        case .requiresApproval:
            launchAtLoginEnabled = false
            launchAtLoginRequiresApproval = true
        default:
            launchAtLoginEnabled = false
            launchAtLoginRequiresApproval = false
        }
    }

    func updateLaunchAtLogin(isEnabled: Bool) {
        do {
            if isEnabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginErrorMessage = error.localizedDescription
        }

        refreshLaunchAtLoginState()
    }

    func openLoginItemsSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
            )
        else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    func checkAccessibilityPermission() {
        showAccessibilityPermissionAlert = !AXIsProcessTrusted()
    }

    func requestAccessibilityPermission() {
        let options = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            )
        else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    func refreshSystemOrder() {
        guard configManager.followsSystemOrder else { return }
        let updated = configManager.getInputMethodList()
        guard !orderedInputSourceIdList.elementsEqual(updated, by: { $0.0 == $1.0 }) else { return }
        orderedInputSourceIdList = updated
        registerHotKeys()
    }

    func refreshConfiguredInputMethods() {
        orderedInputSourceIdList = configManager.getInputMethodList()
        registerHotKeys()
    }

    func hotKeyBinding(for id: String) -> Binding<String> {
        Binding(
            get: {
                configManager.getInputMethodKeyCode(for: id) ?? Self.disabledShortcutValue
            },
            set: { keyCode in
                configManager.updateInputMethodHotKey(
                    id: id,
                    keyCode: keyCode == Self.disabledShortcutValue ? nil : keyCode
                )
                refreshConfiguredInputMethods()
            }
        )
    }

    func modifierBinding(for modifier: String) -> Binding<Bool> {
        Binding(
            get: {
                configManager.getHotKeyModifierCodes().contains(modifier)
            },
            set: { isEnabled in
                var modifiers = configManager.getHotKeyModifierCodes()

                if isEnabled {
                    if !modifiers.contains(modifier) {
                        modifiers.append(modifier)
                    }
                } else {
                    guard modifiers.count > 1 else {
                        return
                    }
                    modifiers.removeAll(where: { $0 == modifier })
                }

                configManager.updateHotKeyModifiers(modifiers)
                registerHotKeys()
            }
        )
    }

    func modifierOnlyDelayBinding() -> Binding<Double> {
        Binding(
            get: {
                configManager.getModifierOnlyDelay()
            },
            set: { delay in
                configManager.updateModifierOnlyDelay(delay)
            }
        )
    }

    func modifierDisplayName(_ modifier: String) -> String {
        switch modifier {
        case "command":
            return "Command"
        case "shift":
            return "Shift"
        case "option":
            return "Option"
        case "control":
            return "Control"
        default:
            return modifier.capitalized
        }
    }

    func hotKeyDescription(for id: String) -> String {
        let modifiers = configManager.getHotKeyModifierCodes()
            .map(modifierDisplayName)
            .joined(separator: " + ")
        guard let keyCode = configManager.getInputMethodKeyCode(for: id) else {
            return "Shortcut: Disable"
        }

        guard !keyCode.isEmpty else {
            return "Shortcut: \(modifiers)"
        }

        return "Shortcut: \(modifiers) + \(keyCode.uppercased())"
    }
    
    func registerHotKeys() {
        let modifiers = configManager.getModifiers()
        stopModifierOnlyMonitor()

        hotKeyList.removeAll()
        hotKeyList = orderedInputSourceIdList.compactMap {
            (
                id,
                maybeKey
            ) in
            guard let key = maybeKey else {
                return nil
            }
            let hotKey = HotKey(
                key: key,
                modifiers: modifiers
            )
            hotKey.keyDownHandler = {
                cancelPendingModifierOnlyShortcut()
                suppressModifierOnlyUntilRelease = true
                setInputSource(
                    targetInputSourceId: id
                )
            }
            return hotKey
        }

        registerModifierOnlyMonitor()

        print("Registered \(hotKeyList.count) hotkeys with modifiers: \(modifiers)")
    }

    func registerModifierOnlyMonitor() {
        guard configManager.getModifierOnlyInputMethodId() != nil else {
            modifierOnlyShortcutIsPressed = false
            suppressModifierOnlyUntilRelease = false
            cancelPendingModifierOnlyShortcut()
            return
        }

        let mask: NSEvent.EventTypeMask = .flagsChanged
        localModifierOnlyMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            handleModifierOnlyEvent(event)
            return event
        }
        globalModifierOnlyMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            DispatchQueue.main.async {
                handleModifierOnlyEvent(event)
            }
        }
    }

    func stopModifierOnlyMonitor() {
        cancelPendingModifierOnlyShortcut()

        if let localModifierOnlyMonitor {
            NSEvent.removeMonitor(localModifierOnlyMonitor)
            self.localModifierOnlyMonitor = nil
        }

        if let globalModifierOnlyMonitor {
            NSEvent.removeMonitor(globalModifierOnlyMonitor)
            self.globalModifierOnlyMonitor = nil
        }
    }

    func handleModifierOnlyEvent(_ event: NSEvent) {
        let activeModifiers = event.modifierFlags.intersection(shortcutModifierMask())
        let expectedModifiers = configManager.getModifiers().intersection(shortcutModifierMask())

        if suppressModifierOnlyUntilRelease {
            if activeModifiers.isSuperset(of: expectedModifiers) {
                return
            }

            suppressModifierOnlyUntilRelease = false
            modifierOnlyShortcutIsPressed = false
        }

        let isPressed = activeModifiers == expectedModifiers

        guard isPressed != modifierOnlyShortcutIsPressed else {
            return
        }

        modifierOnlyShortcutIsPressed = isPressed

        guard isPressed else {
            return
        }

        scheduleModifierOnlyShortcut()
    }

    func scheduleModifierOnlyShortcut() {
        cancelPendingModifierOnlyShortcut()

        let workItem = DispatchWorkItem {
            triggerModifierOnlyShortcut()
        }
        pendingModifierOnlyShortcut = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + configManager.getModifierOnlyDelay(),
            execute: workItem
        )
    }

    func cancelPendingModifierOnlyShortcut() {
        pendingModifierOnlyShortcut?.cancel()
        pendingModifierOnlyShortcut = nil
    }

    func triggerModifierOnlyShortcut() {
        guard let targetInputSourceId = configManager.getModifierOnlyInputMethodId() else {
            return
        }

        suppressModifierOnlyUntilRelease = true
        setInputSource(targetInputSourceId: targetInputSourceId)
    }

    func shortcutModifierMask() -> NSEvent.ModifierFlags {
        [.command, .shift, .option, .control]
    }

    // Drag to reorder input methods
    func moveInputMethods(from source: IndexSet, to destination: Int) {
        orderedInputSourceIdList.move(fromOffsets: source, toOffset: destination)
        
        // Sync update to configuration manager
        configManager.updateInputMethodOrder(orderedInputSourceIdList)
    }
    
    func setInputSource(
        targetInputSourceId: String
    ) {
        let inputSourceIdList = orderedInputSourceIdList.map({
            $0.0
        })
        let currentInputMode = getCurrentInputMethodId()
        guard
            let currentPosition = inputSourceIdList.firstIndex(
                of: currentInputMode
            )
        else {
            print(
                "Unknown current"
            )
            return
        }
        guard
            let targetPosition = inputSourceIdList.firstIndex(
                of: targetInputSourceId
            )
        else {
            print(
                "Unknown target"
            )
            return
        }
        guard currentPosition != targetPosition else { return }
        guard case .active(let shortcut) = nextShortcut else {
            NSSound.beep()
            return
        }
        let count = (targetPosition - currentPosition + inputSourceIdList.count) % inputSourceIdList.count
        simulateKeyPress(shortcut, count: count)
    }

    func simulateKeyPress(_ shortcut: NextInputShortcut, count: Int) {
        let source = CGEventSource(stateID: .hidSystemState)
        let modifiers = NextInputShortcut.modifiers.filter { shortcut.flags.contains($0.0) }
        var flags = CGEventFlags()

        func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }

        for (flag, key, _) in modifiers {
            flags.insert(flag)
            post(CGKeyCode(key), down: true, flags: flags)
        }
        for _ in 0..<count {
            post(shortcut.key, down: true, flags: shortcut.flags)
            usleep(16000)
            post(shortcut.key, down: false, flags: shortcut.flags)
        }
        usleep(16000)
        for (flag, key, _) in modifiers.reversed() {
            flags.remove(flag)
            post(CGKeyCode(key), down: false, flags: flags)
        }
    }

    func getCurrentInputMethodId() -> String {
        let kbdType = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        if let id = TISGetInputSourceProperty(
            kbdType,
            kTISPropertyInputSourceID
        ) {
            return Unmanaged<CFString>.fromOpaque(
                id
            ).takeUnretainedValue() as String
        }
        return "Unknown"
    }

}

#Preview {
    ContentView()
}
