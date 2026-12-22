import Foundation

/// `openskydive probe <local|custom|codex|gemini|openai> [text]`: one text-only round with a
/// live model, printing every event — to check a key and the protocol
/// without a microphone or the menu bar app.
enum Probe {
    static func run(_ args: [String]) -> Never {
        let provider = args.first ?? Settings.provider
        let text = args.dropFirst().joined(separator: " ").isEmpty
            ? "Say hello in five words, then call observe once and tell me which app is in front."
            : args.dropFirst().joined(separator: " ")
        guard let live = Settings.makeProvider(provider) else {
            if provider == "codex" {
                print(CodexCLI.find() == nil ? CodexCLI.installHint : "Codex needs macOS 26.")
            } else if provider == "custom" {
                print("No custom server: openskydive config set endpoint.custom <url> and model.custom <id> (needs macOS 26).")
            } else {
                print("No \(provider) key: set it in the app's menu or export \(provider == "openai" ? "OPENAI_API_KEY" : "GEMINI_API_KEY").")
            }
            exit(2)
        }
        let toolbox = Toolbox()
        let done = DispatchSemaphore(value: 0)
        var turns = 0
        live.onEvent = { event in
            switch event {
            case .ready:
                print("[ready] \(live.label)")
                live.sendText(text)
            case .audio(let d): print("[audio] \(d.count) bytes")
            case .heard(let t): print("[heard] \(t)")
            case .said(let t): print("[said] \(t)")
            case .toolCall(let id, let name, let a):
                print("[tool] \(name) \(a)")
                let r = AX.isTrusted ? toolbox.call(name, a) : ToolResult(text: "observe unavailable in probe")
                live.sendToolResult(id: id, name: name, output: Outline.clean(r.text, 2000))
            case .interrupted: print("[interrupted]")
            case .turnDone:
                turns += 1
                print("[turn done]")
                if turns >= (["local", "custom", "codex"].contains(provider) ? 1 : 2) { done.signal() }
            case .error(let m): print("[error] \(m)")
            case .closed(let r):
                print("[closed] \(r ?? "")")
                done.signal()
            }
        }
        live.connect(instructions: LiveBrief.instructions, tools: LiveBrief.tools(toolbox), voice: false)
        _ = done.wait(timeout: .now() + 45)
        live.close()
        exit(0)
    }
}
