import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var configManager: ConfigManager
    @Binding var errorPresented: Bool
    let refreshConfiguredInputMethods: () -> Void
    let reloadSystemSettings: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draftDelay: Double?
    @State private var draggingDelay = false

    @State private var launchAtLoginEnabled = false
    @State private var launchAtLoginRequiresApproval = false
    @State private var launchAtLoginErrorMessage: String?

    @State private var fileSettings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Settings", selection: $fileSettings) {
                    Text("General").tag(false)
                    Text("Configuration").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(20)
            if !fileSettings {
                Form {
                    Section {
                        Toggle("Follow macOS order", isOn: Binding(
                            get: { configManager.followsSystemOrder },
                            set: { enabled in
                                configManager.setFollowSystemOrder(enabled)
                                refreshConfiguredInputMethods()
                            }
                        )).toggleStyle(.switch)
                        Toggle("Open at login", isOn: launchAtLoginBinding())
                        if launchAtLoginRequiresApproval {
                            Button("Approve in Login Items") { openLoginItemsSettings() }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Modifier-only delay")
                                Spacer()
                                Text(delayLabel).monospacedDigit()
                            }
                            Slider(value: delayBinding, in: 0...2) { editing in
                                draggingDelay = editing
                                if !editing, let draftDelay {
                                    configManager.updateModifierOnlyDelay(draftDelay)
                                    self.draftDelay = nil
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Modifier-only delay")
                            .accessibilityValue(delayLabel)
                            Text("How long to hold the modifiers before switching (0–2 seconds).")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.formStyle(.grouped)
            } else {
                Form {
                    Section("Shortcut file") {
                        HStack {
                            Image(systemName: "doc.text").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(configManager.configFileURL.lastPathComponent).font(.headline).lineLimit(1)
                                Text(configManager.isShared ? String(localized: "Shared file") : String(localized: "Local file"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([configManager.configFileURL])
                            } label: {
                                Image(systemName: "magnifyingglass")
                            }.help("Show in Finder")
                        }.help(configManager.getConfigFilePath())
                        HStack {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(configManager.getConfigFilePath(), forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }.help("Copy path").accessibilityLabel("Copy path")
                            Button("Reload") {
                                configManager.loadConfiguration()
                                reloadSystemSettings()
                            }
                            Spacer()
                            if configManager.isShared {
                                Button("Use local file") { configManager.useLocalFile() }
                            }
                            Button("Choose shared file…") { chooseFile(shared: true) }
                        }
                        Text("Choose the same synced JSON file on each Mac. Shortcuts and delay are shared. Input source order stays on this Mac.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("Transfer shortcuts") {
                        HStack {
                            Button("Import…") { chooseFile(shared: false) }
                            Button("Export…") {
                                let panel = NSSavePanel()
                                panel.allowedContentTypes = [.json]
                                panel.nameFieldStringValue = "setime-shortcuts.json"
                                if panel.runModal() == .OK, let url = panel.url {
                                    configManager.exportConfiguration(to: url)
                                }
                            }
                        }
                        Text("Import updates matching input sources and the delay in the active file. Other shortcuts are kept.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.formStyle(.grouped)
            }
        }.frame(width: 520, height: fileSettings ? 445 : (launchAtLoginRequiresApproval ? 320 : 275))
        .onAppear(perform: refreshLaunchAtLoginState)
        .alert("Configuration Error", isPresented: $errorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(configManager.configurationErrorMessage ?? "")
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

    private func chooseFile(shared: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = shared ? String(localized: "Use shared file") : String(localized: "Import")
        panel.message = shared ? String(localized: "Edits will be saved directly to this file.") :
            String(localized: "Merge shortcuts and delay into the active file.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if shared {
            configManager.useSharedFile(url)
        } else {
            configManager.importConfiguration(from: url)
        }
    }

    private func launchAtLoginBinding() -> Binding<Bool> {
        Binding(
            get: {
                launchAtLoginEnabled
            },
            set: { isEnabled in
                updateLaunchAtLogin(isEnabled: isEnabled)
            }
        )
    }

    private func refreshLaunchAtLoginState() {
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

    private func updateLaunchAtLogin(isEnabled: Bool) {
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

    private func openLoginItemsSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
            )
        else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    private var delayLabel: String {
        let delay = draftDelay ?? configManager.getModifierOnlyDelay()
        let value = delay.formatted(.number.precision(.fractionLength(2...3)))
        return String(localized: "\(value) s")
    }

    private var delayBinding: Binding<Double> {
        Binding(
            get: { draftDelay ?? configManager.getModifierOnlyDelay() },
            set: { value in
                let delay = (value * 100).rounded() / 100
                // Keep dragging local to avoid rewriting the shared JSON on every tick.
                if draggingDelay {
                    draftDelay = delay
                } else {
                    configManager.updateModifierOnlyDelay(delay)
                }
            }
        )
    }
}
