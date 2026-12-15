import AppKit
import Foundation

/// Run by Aries: from Aries's own copy (`~/.aries/openskydive`, as ChatGPT
/// runs Skydive from `~/.codex/skydive`) or from inside an app bundle.
/// Then Aries holds the settings: no menu bar item and no setup guide for
/// the key. It keeps its Dock icon while it runs, as Skydive does.
let embedded =
    Bundle.main.bundlePath.contains(".app/Contents/") || Bundle.main.bundlePath.contains("/.aries/openskydive/")

enum Host {
    /// Where the host app sets OpenSkydive up (Aries: Settings › Computer use).
    static func openSettings() {
        warn("opening the host's settings")
        if let url = URL(string: "aries://settings/computer") { NSWorkspace.shared.open(url) }
    }
}

/// `openskydive config …`: what the host app's settings read and write.
/// The key goes in on stdin, never on the command line.
///
///   openskydive config                      JSON of the settings (keys as set or not)
///   openskydive config set provider gemini  provider, voice, model.<provider>, endpoint.local
///   openskydive config key gemini           stores the key read from stdin; empty removes it
enum ConfigCommand {
    static func run(_ args: [String]) -> Never {
        switch args.first {
        case nil, "get":
            print(json())
        case "set" where args.count >= 2:
            let value = args.count > 2 ? args[2] : ""
            switch args[1] {
            case "provider":
                guard ["gemini", "openai", "local"].contains(value) else { fail("unknown provider \(value)") }
                Settings.provider = value
            case "voice":
                Settings.voice = value == "true" || value == "1"
            case "endpoint.local":
                Settings.localEndpoint = value.isEmpty ? nil : value
            case let name where name.hasPrefix("model."):
                Settings.setModel(value.isEmpty ? nil : value, for: String(name.dropFirst("model.".count)))
            default:
                fail("unknown setting \(args[1])")
            }
            print(json())
        case "key" where args.count == 2:
            guard ["gemini", "openai"].contains(args[1]) else { fail("unknown provider \(args[1])") }
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Keychain.set(args[1], key.isEmpty ? nil : key)
            print(json())
        default:
            fail("usage: openskydive config [set <name> <value> | key <provider>]")
        }
        exit(0)
    }

    private static func json() -> String {
        var keys: [String: Bool] = [:]
        var models: [String: String] = [:]
        for provider in ["gemini", "openai", "local"] {
            if provider != "local" { keys[provider] = Keychain.has(provider) }
            if let model = Settings.model(for: provider) { models[provider] = model }
        }
        let body: [String: Any] = [
            "provider": Settings.provider,
            "voice": Settings.voice,
            "keys": keys,
            "models": models,
            "endpoint": Settings.localEndpoint ?? "",
            "version": Version.string,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("openskydive: \(message)\n".utf8))
        exit(2)
    }
}
