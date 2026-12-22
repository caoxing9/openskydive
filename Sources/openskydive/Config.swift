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
///   openskydive config set provider gemini  provider, voice, model.<provider>, endpoint.<local|custom>
///   openskydive config key gemini           stores the key read from stdin; empty removes it
///   openskydive config models local         JSON of the model ids the local or custom server (or Codex) offers
enum ConfigCommand {
    static func run(_ args: [String]) -> Never {
        switch args.first {
        case nil, "get":
            print(json())
        case "set" where args.count >= 2:
            let value = args.count > 2 ? args[2] : ""
            switch args[1] {
            case "provider":
                guard Settings.providers.contains(value) else { fail("unknown provider \(value)") }
                Settings.provider = value
            case "voice":
                Settings.voice = value == "true" || value == "1"
            case "endpoint.local", "endpoint.custom":
                let endpoint = ModelServer.trim(value)
                guard endpoint.isEmpty || ModelServer.request(endpoint, "", key: nil) != nil else {
                    fail("not a server address: \(value)")
                }
                Settings.setEndpoint(endpoint.isEmpty ? nil : endpoint, for: String(args[1].dropFirst("endpoint.".count)))
            case let name where name.hasPrefix("model."):
                Settings.setModel(value.isEmpty ? nil : value, for: String(name.dropFirst("model.".count)))
            default:
                fail("unknown setting \(args[1])")
            }
            print(json())
        case "key" where args.count == 2:
            guard Settings.keyed.contains(args[1]) else { fail("unknown provider \(args[1])") }
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Keychain.set(args[1], key.isEmpty ? nil : key)
            print(json())
        case "models" where args.count <= 2:
            models(args.count == 2 ? args[1] : Settings.provider)
        default:
            fail("usage: openskydive config [set <name> <value> | key <provider> | models <local|custom>]")
        }
        exit(0)
    }

    private static func json() -> String {
        var keys: [String: Bool] = [:]
        var models: [String: String] = [:]
        for provider in Settings.providers {
            if Settings.keyed.contains(provider) { keys[provider] = Keychain.has(provider) }
            if let model = Settings.model(for: provider) { models[provider] = model }
        }
        let body: [String: Any] = [
            "provider": Settings.provider,
            "providers": Settings.providers,
            "voice": Settings.voice,
            "keys": keys,
            "models": models,
            "endpoint": Settings.localEndpoint ?? "",
            "endpoints": [
                "local": Settings.endpoint(for: "local") ?? "",
                "custom": Settings.endpoint(for: "custom") ?? "",
            ],
            "codex": CodexCLI.find() != nil,
            "version": Version.string,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Prints `{"models": [...]}`: what the server of `local` or `custom`
    /// offers, asked with its key. Fails with the reason on stderr.
    private static func models(_ provider: String) -> Never {
        if provider == "codex" { codexModels() }
        guard provider == "local" || provider == "custom" else { fail("\(provider) has no model list") }
        guard let endpoint = provider == "local" ? (Settings.localEndpoint ?? "http://localhost:11434/v1") : Settings.endpoint(for: provider)
        else { fail("no server address yet") }
        let key = Settings.apiKey(for: provider)
        let box = ListBox()
        let done = DispatchSemaphore(value: 0)
        Task {
            do {
                box.result = .success(try await ModelServer.models(endpoint: endpoint, key: key))
            } catch {
                box.result = .failure(error)
            }
            done.signal()
        }
        done.wait()
        switch box.result {
        case .success(let ids):
            let data = (try? JSONSerialization.data(withJSONObject: ["models": ids], options: [.sortedKeys])) ?? Data()
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        case .failure(ModelServer.ListError.unreachable(let why)):
            fail("no server at \(endpoint) (\(why))")
        case .failure(ModelServer.ListError.rejected(let status)) where status == 401 || status == 403:
            fail(key == nil ? "the server needs an API key" : "the server turned the API key down")
        case .failure(ModelServer.ListError.rejected(let status)):
            fail("the server answered \(status) for its model list")
        default:
            fail("the server's model list could not be read")
        }
    }

    /// The models the person's ChatGPT plan offers through their Codex CLI, Codex's default first.
    private static func codexModels() -> Never {
        let done = DispatchSemaphore(value: 0)
        let box = Locked<Outcome<[String]>?>(nil)
        CodexClient.models { result in
            box.value = result
            done.signal()
        }
        if done.wait(timeout: .now() + 45) == .timedOut { fail("Codex did not answer") }
        switch box.value {
        case .success(let ids):
            let data = (try? JSONSerialization.data(withJSONObject: ["models": ids], options: [.sortedKeys])) ?? Data()
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        case .failure(let why): fail(why)
        case nil: fail("Codex did not answer")
        }
    }

    private final class ListBox: @unchecked Sendable {
        var result: Result<[String], Error>?
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("openskydive: \(message)\n".utf8))
        exit(2)
    }
}
