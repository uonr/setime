import Foundation
import HotKey
import AppKit
import Carbon

// MARK: - Configuration Models

struct ConfigError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Shortcut: Codable, Equatable {
    let keyCode: String
    let modifiers: [String]

    enum CodingKeys: String, CodingKey {
        case keyCode = "key_code"
        case modifiers
    }
}

struct AppConfig: Codable, Equatable {
    var version = 2
    var shortcuts: [String: Shortcut] = [:]
    var modifierOnlyDelay = 0.12

    enum CodingKeys: String, CodingKey {
        case version, shortcuts
        case modifierOnlyDelay = "modifier_only_delay"
    }

    func validate() throws {
        guard version == 2, (0...2).contains(modifierOnlyDelay) else {
            throw ConfigError(String(localized: "Expected a version 2 shortcut file with a delay between 0 and 2 seconds."))
        }
        var owners: [String: String] = [:]
        for (id, shortcut) in shortcuts {
            let codes = Set(shortcut.modifiers)
            guard !id.isEmpty, !codes.isEmpty, codes.isSubset(of: ConfigManager.availableModifierCodes),
                  shortcut.keyCode.isEmpty || ConfigManager.availableKeyCodes.contains(shortcut.keyCode) else {
                throw ConfigError(String(localized: "Invalid shortcut for \(id)."))
            }
            let chord = (codes.sorted() + [shortcut.keyCode]).joined(separator: "+")
            if let other = owners.updateValue(id, forKey: chord) {
                throw ConfigError(String(localized: "The same shortcut is assigned to \(id) and \(other). No changes were saved."))
            }
        }
    }
}

// MARK: - Configuration Manager

final class ConfigManager: ObservableObject {
    static let shared = ConfigManager()
    static let availableKeyCodes = [
        "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
        "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
        "1", "2", "3", "4", "5", "6", "7", "8", "9", "0"
    ]
    static let availableModifierCodes = ["command", "shift", "option", "control"]
    @Published private(set) var config = AppConfig()
    @Published var configurationErrorMessage: String?
    @Published private(set) var usingSystemOrder = false
    @Published private(set) var followsSystemOrder: Bool
    @Published private(set) var configFileURL: URL
    private let defaults: UserDefaults
    private let localURL: URL
    private var scopedURL: URL?
    private static let bookmarkKey = "sharedShortcutBookmark"
    var isShared: Bool { defaults.data(forKey: Self.bookmarkKey) != nil }

    init(defaults: UserDefaults = .standard, directory: URL = FileManager.default.urls(
        for: .documentDirectory, in: .userDomainMask)[0]) {
        self.defaults = defaults
        localURL = directory.appendingPathComponent("setime-shortcuts.json")
        configFileURL = localURL
        followsSystemOrder = defaults.object(forKey: "followSystemOrder") as? Bool ?? true
        if let bookmark = defaults.data(forKey: Self.bookmarkKey) {
            do {
                try restoreSharedFile(bookmark)
            } catch { report(error) }
        } else {
            useLocalFile()
        }
    }

    deinit { scopedURL?.stopAccessingSecurityScopedResource() }

    // MARK: - Shared and local files

    private func report(_ error: Error) {
        configurationErrorMessage = error.localizedDescription
    }

    private static func read(_ url: URL) throws -> AppConfig {
        let data = try Data(contentsOf: url)
        let value = try JSONDecoder().decode(AppConfig.self, from: data)
        try value.validate()
        return value
    }

    private static func write(_ value: AppConfig, to url: URL) throws {
        try value.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    private func restoreSharedFile(_ bookmark: Data) throws {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        try activate(url, renewBookmark: stale)
    }

    private func activate(_ url: URL, renewBookmark: Bool) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        do {
            let value = try Self.read(url)
            if renewBookmark {
                let data = try url.bookmarkData(options: .withSecurityScope,
                                                includingResourceValuesForKeys: nil, relativeTo: nil)
                defaults.set(data, forKey: Self.bookmarkKey)
            }
            scopedURL?.stopAccessingSecurityScopedResource()
            scopedURL = accessing ? url : nil
            configFileURL = url
            config = value
            configurationErrorMessage = nil
        } catch {
            if accessing { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    func useSharedFile(_ url: URL) {
        if url.standardizedFileURL == localURL.standardizedFileURL { useLocalFile(); return }
        do { try activate(url, renewBookmark: true) } catch { report(error) }
    }

    func useLocalFile() {
        do {
            if !FileManager.default.fileExists(atPath: localURL.path) {
                try Self.write(AppConfig(), to: localURL)
            }
            let value = try Self.read(localURL)
            scopedURL?.stopAccessingSecurityScopedResource()
            scopedURL = nil
            defaults.removeObject(forKey: Self.bookmarkKey)
            configFileURL = localURL
            config = value
            configurationErrorMessage = nil
        } catch { report(error) }
    }

    private func activeURL() throws -> URL {
        if isShared && configFileURL == localURL {
            throw ConfigError(String(localized: "Shared file unavailable. Choose the file again or switch to local settings."))
        }
        return configFileURL
    }

    func loadConfiguration() {
        do {
            if configFileURL == localURL, let bookmark = defaults.data(forKey: Self.bookmarkKey) {
                try restoreSharedFile(bookmark)
                return
            }
            let value = try Self.read(activeURL())
            if config != value { config = value }
        } catch { report(error) }
    }

    func exportConfiguration(to url: URL) {
        do {
            let latest = try Self.read(activeURL())
            try Self.write(latest, to: url)
        } catch { report(error) }
    }

    func importConfiguration(from url: URL) {
        do {
            let imported = try Self.read(url)
            edit { current in
                current.shortcuts.merge(imported.shortcuts) { _, new in new }
                current.modifierOnlyDelay = imported.modifierOnlyDelay
            }
        } catch { report(error) }
    }

    // Read the latest disk version inside the coordinated write so another Mac's
    // changes to unrelated input sources survive a local edit.
    private func edit(_ change: (inout AppConfig) -> Void) {
        do {
            let url = try activeURL()
            var coordinationError: NSError?
            var result: Result<AppConfig, Error>?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging,
                                            error: &coordinationError) { target in
                result = Result {
                    var current = try Self.read(target)
                    change(&current)
                    try Self.write(current, to: target)
                    return current
                }
            }
            if let coordinationError { throw coordinationError }
            if let result { config = try result.get() }
        } catch { report(error) }
    }

    // MARK: - Local input sources

    // The public TIS list enumerates enabled sources in registration order.
    // Resolve the private UI-order function at runtime so older systems can fall back.
    private typealias CopyMenuSources = @convention(c) () -> Unmanaged<CFArray>?
    private static let copyMenuSources: CopyMenuSources? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "_TSMCopySelectableInputSourcesInUIOrder") else { return nil }
        return unsafeBitCast(symbol, to: CopyMenuSources.self)
    }()

    private static func keyboardSources(_ list: CFArray) -> [(id: String, name: String)] {
        let sources = list as! [TISInputSource]
        return sources.compactMap { source in
            func property(_ key: CFString) -> AnyObject? {
                guard let value = TISGetInputSourceProperty(source, key) else { return nil }
                return Unmanaged<AnyObject>.fromOpaque(value).takeUnretainedValue()
            }
            guard property(kTISPropertyInputSourceIsSelectCapable) as? Bool == true,
                  property(kTISPropertyInputSourceCategory) as? String == kTISCategoryKeyboardInputSource as String,
                  let id = property(kTISPropertyInputSourceID) as? String else { return nil }
            return (id, property(kTISPropertyLocalizedName) as? String ?? id)
        }
    }

    private func getAvailableInputMethods() -> [(id: String, name: String)] {
        Self.keyboardSources(TISCreateInputSourceList(nil, false).takeRetainedValue())
    }

    private func menuSources() -> [(id: String, name: String)]? {
        guard let list = Self.copyMenuSources?()?.takeRetainedValue() else { return nil }
        let menu = Self.keyboardSources(list)
        let ids = Set(menu.map(\.id))
        guard !menu.isEmpty, ids.count == menu.count,
              ids == Set(getAvailableInputMethods().map(\.id)) else { return nil }
        return menu
    }

    func setFollowSystemOrder(_ enabled: Bool) {
        if !enabled && defaults.stringArray(forKey: "manualOrder") == nil {
            defaults.set(getInputMethodList().map { $0.0 }, forKey: "manualOrder")
        }
        defaults.set(enabled, forKey: "followSystemOrder")
        followsSystemOrder = enabled
    }

    func getInputMethodList() -> [(String, Key?)] {
        let menu = followsSystemOrder ? menuSources() : nil
        if usingSystemOrder != (menu != nil) { usingSystemOrder = menu != nil }
        let ids = menu?.map(\.id) ?? localOrder(getAvailableInputMethods().map(\.id))
        return ids.map { ($0, convertStringToKey(getInputMethodKeyCode(for: $0))) }
    }

    func localOrder(_ installed: [String]) -> [String] {
        let saved = defaults.stringArray(forKey: "manualOrder") ?? []
        var remaining = Set(installed)
        return (saved + installed).filter { remaining.remove($0) != nil }
    }

    func getInputMethodKeyCode(for id: String) -> String? { config.shortcuts[id]?.keyCode }

    func getModifiers(for id: String) -> NSEvent.ModifierFlags {
        Self.flags(for: config.shortcuts[id]?.modifiers ?? [])
    }

    func duplicateShortcut(for id: String, keyCode: String?, modifiers: NSEvent.ModifierFlags) -> String? {
        guard let keyCode else { return nil }
        return config.shortcuts.first {
            $0.key != id && $0.value.keyCode == keyCode && Self.flags(for: $0.value.modifiers) == modifiers
        }?.key
    }

    func getModifierOnlyDelay() -> TimeInterval { config.modifierOnlyDelay }

    static func flags(for codes: [String]) -> NSEvent.ModifierFlags {
        var modifiers: NSEvent.ModifierFlags = []

        for modifier in codes {
            switch modifier.lowercased() {
            case "command", "cmd":
                modifiers.insert(.command)
            case "shift":
                modifiers.insert(.shift)
            case "option", "alt":
                modifiers.insert(.option)
            case "control", "ctrl":
                modifiers.insert(.control)
            default:
                break
            }
        }

        return modifiers.isEmpty ? [.command, .shift] : modifiers
    }

    func convertStringToKey(_ keyString: String?) -> Key? {
        guard let code = keyString?.lowercased(), Self.availableKeyCodes.contains(code) else { return nil }
        return Key(string: code)
    }

    /// Get configuration file path (for display to user)
    func getConfigFilePath() -> String {
        if isShared && configFileURL == localURL { return String(localized: "Shared file unavailable") }
        return configFileURL.path
    }

    /// Get display name by input method ID
    func getInputMethodDisplayName(for id: String) -> String {
        let availableInputMethods = getAvailableInputMethods()
        return availableInputMethods.first(where: { $0.id == id })?.name ?? id
    }

    func updateInputMethodOrder(_ newOrder: [(String, Key?)]) {
        defaults.set(newOrder.map { $0.0 }, forKey: "manualOrder")
    }

    func updateInputMethodHotKey(id: String, keyCode: String?, modifiers: NSEvent.ModifierFlags) {
        let codes = Self.availableModifierCodes.filter { modifiers.contains(Self.flags(for: [$0])) }
        edit { config in
            config.shortcuts[id] = keyCode.map { Shortcut(keyCode: $0.lowercased(), modifiers: codes) }
        }
    }

    func updateModifierOnlyDelay(_ delay: Double) {
        edit { $0.modifierOnlyDelay = min(max(delay, 0), 2) }
    }
}
