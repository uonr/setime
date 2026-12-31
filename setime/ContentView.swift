import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import HotKey
import SwiftUI

struct ContentView: View {
    @State private var recordingMonitor: Any?
    @State private var recorder = ShortcutRecorder()
    @State private var manualEntry = false
    @State private var recordingError = false

    @State private var systemShortcuts: SystemShortcutConflicts?
    @State private var nextShortcut: NextInputShortcut.Status = .unavailable

    private static let disabledShortcutValue = "__disabled__"
    @State private var inputText = ""
    @StateObject private var configManager = ConfigManager.shared
    @State private var inputMethods: [(String, Key?)] = []
    @State private var hotKeyList: [HotKey] = []
    @State private var localModifierOnlyMonitor: Any?
    @State private var globalModifierOnlyMonitor: Any?
    @State private var pendingModifierOnlyShortcut: DispatchWorkItem?
    @State private var showAccessibilityPermissionAlert = false
    @State private var currentSourceID = ""
    @State private var showingSettings = false
    @State private var editingID: String?
    @State private var draftModifiers: NSEvent.ModifierFlags = []
    @State private var draftKey = ""
    @State private var modifierTargets: [UInt: String] = [:]
    @State private var chord = ModifierChord()

    private static let modifierKeys: [(flag: NSEvent.ModifierFlags, symbol: String, name: String)] = [
        (.control, "⌃", "Control"), (.option, "⌥", "Option"),
        (.shift, "⇧", "Shift"), (.command, "⌘", "Command")
    ]

    private func configurationAlert(inSettings: Bool) -> Binding<Bool> {
        Binding(get: {
            showingSettings == inSettings && configManager.configurationErrorMessage != nil
        }, set: { presented in
            if !presented { configManager.configurationErrorMessage = nil }
        })
    }

    // MARK: - Shortcut editor

    private func startRecording() {
        guard recordingMonitor == nil else { return }
        stopModifierOnlyMonitor()
        hotKeyList.removeAll()
        recorder = ShortcutRecorder()
        recordingError = false
        manualEntry = false
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            guard editingID != nil, !manualEntry else { return event }
            if event.type == .keyDown && event.isARepeat { return nil }
            let action = recorder.record(key: event.keyCode, flags: event.modifierFlags,
                                         isModifier: event.type == .flagsChanged)
            switch action {
            case .pass: return event
            case .cancel: editingID = nil
            case .clear: draftKey = Self.disabledShortcutValue; recordingError = false
            case .invalid: recordingError = true
            case .bind(let flags, let key):
                draftModifiers = flags
                draftKey = key
                recordingError = false
            }
            return nil
        }
    }

    private func stopRecording() {
        guard let recordingMonitor else { return }
        NSEvent.removeMonitor(recordingMonitor)
        self.recordingMonitor = nil
        registerHotKeys()
    }

    private func shortcutCaps(_ flags: NSEvent.ModifierFlags, code: String) -> some View {
        HStack(spacing: 4) {
            ForEach(Self.modifierKeys, id: \.name) { item in
                if flags.contains(item.flag) { keycap(item.symbol) }
            }
            if !code.isEmpty { keycap(code.uppercased()) }
        }.fixedSize()
    }

    private func shortcutEditor(_ id: String) -> some View {
        let key = draftKey == Self.disabledShortcutValue ? nil : draftKey
        let unchanged = key == configManager.getInputMethodKeyCode(for: id) && (key == nil || draftModifiers == configManager.getModifiers(for: id))
        let duplicate = configManager.duplicateShortcut(for: id, keyCode: key, modifiers: draftModifiers)
        return VStack(alignment: .leading, spacing: 14) {
            Text(configManager.getInputMethodDisplayName(for: id)).font(.headline)
            if manualEntry {
                HStack(spacing: 6) {
                    ForEach(Self.modifierKeys, id: \.name) { item in
                        let selected = draftModifiers.contains(item.flag)
                        Button {
                            draftModifiers.formSymmetricDifference(item.flag)
                        } label: {
                            VStack(spacing: 3) {
                                Text(item.symbol).font(.title2)
                                Text(item.name).font(.caption)
                            }
                            .frame(width: 75, height: 54)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(selected ? Color.accentColor : Color.secondary.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(selected ? String(localized: "Selected") : String(localized: "Not selected"))
                    }
                }
                Picker("Key", selection: $draftKey) {
                    Text("Off").tag(Self.disabledShortcutValue)
                    Text("Modifiers only").tag("")
                    Divider()
                    ForEach(ConfigManager.availableKeyCodes, id: \.self) { Text($0.uppercased()).tag($0) }
                }
            } else {
                VStack(spacing: 8) {
                    if let key {
                        shortcutCaps(draftModifiers, code: key)
                    } else {
                        Text("Press a shortcut").font(.headline)
                    }
                    Text("Use modifiers alone or with a letter or number.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 82)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.6)))
            }
            HStack {
                Button(manualEntry ? String(localized: "Record shortcut") : String(localized: "Choose manually")) {
                    manualEntry.toggle()
                    recorder = ShortcutRecorder()
                    recordingError = false
                }.buttonStyle(.link)
                Spacer()
                Button("Clear") {
                    draftKey = Self.disabledShortcutValue
                    recordingError = false
                }.disabled(key == nil)
            }
            if recordingError {
                Text("Use ⌃, ⌥, ⇧ or ⌘ with an optional A–Z or 0–9 key.").foregroundStyle(.orange)
            } else if draftModifiers.isEmpty && key != nil {
                Text("Choose at least one modifier.").foregroundStyle(.secondary)
            } else if let duplicate {
                Text("Already assigned to \(configManager.getInputMethodDisplayName(for: duplicate)).")
                    .foregroundStyle(.orange)
            } else if let warning = systemShortcuts?.warning(
                for: configManager.convertStringToKey(key), modifiers: draftModifiers
            ) {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else if key == "" {
                Text("Hold for \(configManager.getModifierOnlyDelay(), specifier: "%.2f") seconds to switch.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { editingID = nil }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    configManager.updateInputMethodHotKey(id: id, keyCode: key,
                        modifiers: draftModifiers.isEmpty ? configManager.getModifiers(for: id) : draftModifiers)
                    editingID = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(unchanged || recordingError || (draftModifiers.isEmpty && key != nil) || duplicate != nil)
            }
        }.padding(18).frame(width: 354)
            .onAppear(perform: startRecording)
            .onDisappear(perform: stopRecording)
    }

    // MARK: - Input source list

    private func sourceRow(_ id: String, key: Key?) -> some View {
        let flags = configManager.getModifiers(for: id)
        let code = configManager.getInputMethodKeyCode(for: id)
        let name = configManager.getInputMethodDisplayName(for: id)
        return HStack(spacing: 14) {
            if !configManager.usingSystemOrder {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Button { setInputSource(targetInputSourceId: id) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill").font(.caption).foregroundStyle(.green)
                            .opacity(currentSourceID == id ? 1 : 0)
                        Text(name).font(.body.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                    }.frame(minHeight: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(currentSourceID == id ? String(localized: "Current input source") : "")
                .help("Switch to \(name) · \(id)")
                if let warning = systemShortcuts?.warning(for: key, modifiers: flags) {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 16)
                } else if code == "" {
                    Text("Modifiers only").font(.caption).foregroundStyle(.secondary).padding(.leading, 16)
                }
            }
            Spacer(minLength: 8)
            Button {
                draftModifiers = flags
                draftKey = code?.lowercased() ?? Self.disabledShortcutValue
                editingID = id
            } label: {
                HStack(spacing: 4) {
                    if let code {
                        shortcutCaps(flags, code: code)
                    } else {
                        Text("Set shortcut").foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                }.padding(.vertical, 5).contentShape(Rectangle())
            }
            .fixedSize()
            .buttonStyle(.plain).help("Edit shortcut for \(name)")
            .popover(isPresented: Binding(get: { editingID == id }, set: { if !$0 { editingID = nil } })) {
                shortcutEditor(id)
            }
        }.frame(minHeight: 40).padding(.horizontal, 2)
    }

    private func keycap(_ symbol: String) -> some View {
        Text(symbol).font(.system(size: 15, weight: .medium, design: .rounded))
            .frame(width: 29, height: 28)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.18)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !configManager.usingSystemOrder {
                Text(configManager.followsSystemOrder
                     ? String(localized: "System order unavailable. Drag to match the macOS menu.")
                     : String(localized: "Drag to match the macOS menu order.")).foregroundStyle(.secondary)
            }
            if systemShortcuts == nil {
                Text("Couldn’t check macOS shortcut conflicts.").foregroundStyle(.secondary)
            }
            List {
                ForEach(inputMethods, id: \.0) { item in
                    sourceRow(item.0, key: item.1)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                }
                .onMove(perform: configManager.usingSystemOrder ? nil : moveInputMethods)
            }
            .listStyle(.plain)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.18)))
            .frame(height: CGFloat(max(1, min(inputMethods.count, 8))) * 52 + 6)
            .overlay {
                if inputMethods.isEmpty {
                    Text("No input sources available").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "keyboard").foregroundStyle(.secondary)
                TextField("Type here to test your shortcuts", text: $inputText).textFieldStyle(.plain)
                if !inputText.isEmpty {
                    Button { inputText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear")
                }
            }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                switch nextShortcut {
                case .active(let shortcut):
                    Label("Next input source  \(shortcut.label)", systemImage: "arrow.right.circle")
                        .foregroundStyle(.secondary)
                case .disabled:
                    Label("Enable “Select next source in Input menu” in Keyboard Shortcuts → Input Sources.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .unavailable:
                    Label("Cannot read the next input source shortcut.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("Keyboard Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(.link)
            }.font(.caption)
        }
        .padding(16)
        .frame(minWidth: 480, idealWidth: 510, maxWidth: 800)
        .navigationTitle("setIME")
        .toolbar {
            Button {
                showingSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }.keyboardShortcut(",", modifiers: .command).help("Settings")
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showingSettings) {
            SettingsView(configManager: configManager, errorPresented: configurationAlert(inSettings: true),
                         refreshConfiguredInputMethods: refreshConfiguredInputMethods) {
                refreshSystemShortcuts()
                refreshSystemOrder()
            }
        }
        .onChange(of: configManager.config.shortcuts) { _, _ in
            refreshConfiguredInputMethods()
        }
        .onAppear {
            refreshSystemShortcuts()
            refreshConfiguredInputMethods()

            checkAccessibilityPermission()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            editingID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if configManager.isShared { configManager.loadConfiguration() }
            refreshSystemShortcuts()
            refreshSystemOrder()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        ).receive(on: RunLoop.main)) { _ in
            currentSourceID = getCurrentInputMethodId()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
        ).receive(on: RunLoop.main)) { _ in
            refreshSystemOrder()
        }
        .onDisappear {
            stopRecording()
            stopModifierOnlyMonitor()
        }
        .alert("Configuration Error", isPresented: configurationAlert(inSettings: false)) {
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
    }

    private func checkAccessibilityPermission() {
        showAccessibilityPermissionAlert = !AXIsProcessTrusted()
    }

    private func requestAccessibilityPermission() {
        let options = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func openAccessibilitySettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            )
        else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    private func refreshSystemShortcuts() {
        currentSourceID = getCurrentInputMethodId()
        nextShortcut = NextInputShortcut.read()
        systemShortcuts = SystemShortcutConflicts.read()
    }

    private func refreshSystemOrder() {
        let updated = configManager.getInputMethodList()
        guard !inputMethods.elementsEqual(updated, by: { $0.0 == $1.0 }) else { return }
        inputMethods = updated
        registerHotKeys()
    }

    private func refreshConfiguredInputMethods() {
        inputMethods = configManager.getInputMethodList()
        registerHotKeys()
    }

    // MARK: - Global shortcuts

    private func registerHotKeys() {
        guard recordingMonitor == nil else { return }
        stopModifierOnlyMonitor()
        modifierTargets.removeAll()

        hotKeyList.removeAll()
        hotKeyList = inputMethods.compactMap { id, maybeKey in
            let modifiers = configManager.getModifiers(for: id)
            guard let key = maybeKey else {
                if configManager.getInputMethodKeyCode(for: id) == "" {
                    modifierTargets[modifiers.rawValue] = id
                }
                return nil
            }
            let hotKey = HotKey(
                key: key,
                modifiers: modifiers
            )
            hotKey.keyDownHandler = {
                cancelPendingModifierOnlyShortcut()
                chord.suppressed = true
                setInputSource(
                    targetInputSourceId: id
                )
            }
            return hotKey
        }

        registerModifierOnlyMonitor()
    }

    private func registerModifierOnlyMonitor() {
        guard !modifierTargets.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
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

    private func stopModifierOnlyMonitor() {
        chord = ModifierChord()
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

    private func handleModifierOnlyEvent(_ event: NSEvent) {
        let active = event.modifierFlags.intersection(shortcutModifierMask())
        guard event.type == .keyDown || active != chord.held else { return }
        cancelPendingModifierOnlyShortcut()
        guard chord.shouldSchedule(active, keyDown: event.type == .keyDown),
              let id = modifierTargets[active.rawValue] else { return }
        let workItem = DispatchWorkItem {
            guard chord.held == active, !chord.suppressed else { return }
            chord.suppressed = true
            setInputSource(targetInputSourceId: id)
        }
        pendingModifierOnlyShortcut = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + configManager.getModifierOnlyDelay(),
            execute: workItem
        )
    }

    private func cancelPendingModifierOnlyShortcut() {
        pendingModifierOnlyShortcut?.cancel()
        pendingModifierOnlyShortcut = nil
    }

    private func shortcutModifierMask() -> NSEvent.ModifierFlags {
        [.command, .shift, .option, .control]
    }

    private func moveInputMethods(from source: IndexSet, to destination: Int) {
        inputMethods.move(fromOffsets: source, toOffset: destination)

        configManager.updateInputMethodOrder(inputMethods)
    }

    private func setInputSource(targetInputSourceId: String) {
        let ids = inputMethods.map { $0.0 }
        guard let current = ids.firstIndex(of: getCurrentInputMethodId()),
              let target = ids.firstIndex(of: targetInputSourceId),
              current != target else { return }
        guard case .active(let shortcut) = nextShortcut else {
            NSSound.beep()
            return
        }
        shortcut.send(count: (target - current + ids.count) % ids.count)
    }

    private func getCurrentInputMethodId() -> String {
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
