import AppKit
import Carbon.HIToolbox
import Security

/// A system-wide shortcut through Carbon's hot keys: needs no permission and
/// works whatever app is in front.
final class HotKey {
    private var ref: EventHotKeyRef?
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false
    private static var nextID: UInt32 = 1

    init(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        HotKey.installHandler()
        let id = HotKey.nextID
        HotKey.nextID += 1
        HotKey.handlers[id] = handler
        let hotKeyID = EventHotKeyID(signature: OSType(0x4F53_4B59), id: id)  // 'OSKY'
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            warn("could not register the shortcut (\(status)); another app may own it")
        }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
    }

    private static func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id)
                warn("shortcut pressed")
                if let handler = HotKey.handlers[id.id] { DispatchQueue.main.async(execute: handler) }
                return noErr
            }, 1, &spec, nil, nil)
    }
}

/// API keys live in the login keychain, never in files.
enum Keychain {
    private static let service = "dev.openskydive.app"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether there is one, without reading it (which can ask the person
    /// for the keychain's permission when another binary made it).
    static func has(_ account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func set(_ account: String, _ value: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// What the person picked, kept between launches.
enum Settings {
    /// The app's own defaults inside OpenSkydive.app; the same domain from
    /// the command line.
    private static let defaults: UserDefaults =
        Bundle.main.bundleIdentifier == "dev.openskydive.app"
        ? .standard : (UserDefaults(suiteName: "dev.openskydive.app") ?? .standard)

    static var provider: String {
        get { defaults.string(forKey: "provider") ?? "gemini" }
        set { defaults.set(newValue, forKey: "provider") }
    }

    static var voice: Bool {
        get { defaults.object(forKey: "voice") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "voice") }
    }

    static func model(for provider: String) -> String? {
        defaults.string(forKey: "model.\(provider)").flatMap { $0.isEmpty ? nil : $0 }
    }

    static func setModel(_ model: String?, for provider: String) {
        defaults.set(model, forKey: "model.\(provider)")
    }

    /// Every live model: two realtime ones, a local server, any other
    /// OpenAI-compatible server (`custom`, with its key), and the person's own
    /// Codex CLI (`codex`, their ChatGPT plan).
    static let providers = ["gemini", "openai", "local", "custom", "codex"]
    /// The ones that take a key from the keychain.
    static let keyed = ["gemini", "openai", "custom"]

    /// The local model server (OpenAI-compatible).
    static var localEndpoint: String? {
        get { endpoint(for: "local") }
        set { setEndpoint(newValue, for: "local") }
    }

    /// The server of `local` or `custom` (OpenAI-compatible, ending in /v1).
    static func endpoint(for provider: String) -> String? {
        defaults.string(forKey: "endpoint.\(provider)").flatMap { $0.isEmpty ? nil : $0 }
    }

    static func setEndpoint(_ endpoint: String?, for provider: String) {
        defaults.set(endpoint.map(ModelServer.trim), forKey: "endpoint.\(provider)")
    }

    /// The language spoken to the local model: Chinese when the Mac lists
    /// it among its languages, else the Mac's own.
    static var speechLocale: Locale {
        get {
            if let id = defaults.string(forKey: "speechLocale") { return Locale(identifier: id) }
            let chinese = Locale.preferredLanguages.contains { $0.hasPrefix("zh-Hans") || $0 == "zh" }
            return chinese ? Locale(identifier: "zh_CN") : Locale.current
        }
        set { defaults.set(newValue.identifier, forKey: "speechLocale") }
    }

    /// Whether the chosen provider is ready to run, without reading keychain
    /// secrets or constructing a provider instance.
    static func hasProvider(_ chosen: String? = nil) -> Bool {
        let provider = chosen ?? self.provider
        let env = ProcessInfo.processInfo.environment
        switch provider {
        case "local":
            if #available(macOS 26, *) { return true }
            return false
        case "codex":
            guard #available(macOS 26, *) else { return false }
            return CodexCLI.find() != nil
        case "custom":
            // The key is optional: a self-hosted server may take none.
            guard #available(macOS 26, *) else { return false }
            return endpoint(for: provider) != nil && model(for: provider) != nil
        case "openai":
            return Keychain.has(provider) || !(env["OPENAI_API_KEY"] ?? "").isEmpty
        default:
            return Keychain.has(provider)
                || !(env["GEMINI_API_KEY"] ?? "").isEmpty
                || !(env["GOOGLE_API_KEY"] ?? "").isEmpty
        }
    }

    /// Builds the live model the person picked.
    static func makeProvider(_ chosen: String? = nil) -> RealtimeProvider? {
        let provider = chosen ?? self.provider
        let model = self.model(for: provider)
        switch provider {
        case "local":
            guard #available(macOS 26, *) else { return nil }
            return LocalModel(endpoint: localEndpoint, model: model, key: apiKey(for: provider), locale: speechLocale)
        case "codex":
            guard #available(macOS 26, *) else { return nil }
            return LocalModel(codexModel: model, locale: speechLocale)
        case "custom":
            guard #available(macOS 26, *), let endpoint = endpoint(for: provider), let model else { return nil }
            return LocalModel(
                endpoint: endpoint, model: model, key: apiKey(for: provider), remote: true, locale: speechLocale)
        case "openai":
            return apiKey(for: provider).map { OpenAIRealtime(key: $0, model: model) }
        default:
            return apiKey(for: provider).map { GeminiLive(key: $0, model: model) }
        }
    }

    /// The key from the keychain, else from the environment.
    static func apiKey(for provider: String) -> String? {
        if let key = Keychain.get(provider), !key.isEmpty { return key }
        let env = ProcessInfo.processInfo.environment
        switch provider {
        case "gemini": return env["GEMINI_API_KEY"] ?? env["GOOGLE_API_KEY"]
        case "openai": return env["OPENAI_API_KEY"]
        case "custom": return env["OPENAI_COMPATIBLE_API_KEY"]
        default: return nil
        }
    }
}

/// The interface follows the speech language: Chinese when that is Chinese.
func L(_ english: String, _ chinese: String) -> String {
    if let forced = interfaceLanguage { return forced == "zh" ? chinese : english }
    return Settings.speechLocale.identifier.hasPrefix("zh") ? chinese : english
}

/// Overrides the interface language (docs previews render in either).
nonisolated(unsafe) var interfaceLanguage: String?
