import AppKit
import Foundation

enum Version {
    static let string = "0.2.0"
}

/// Everything not meant for the MCP client goes to stderr: stdout carries
/// the JSON-RPC stream and nothing else.
func warn(_ message: String) {
    FileHandle.standardError.write(Data("openskydive: \(message)\n".utf8))
}

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.contains("--version") || arguments.contains("-v") {
    print(Version.string)
    exit(0)
}

if arguments.contains("--help") || arguments.contains("-h") {
    print(
        """
        openskydive \(Version.string) — let any agent see and drive your Mac, fast.

        Usage:
          openskydive              Run the MCP server on stdio (what agents launch).
          openskydive doctor       Check permissions and what the server can see.
          openskydive app          Run the menu bar app with live voice sessions
                                   (⌃⌥Space; Gemini Live or OpenAI Realtime).
          openskydive probe <gemini|openai> [text]
                                   One text-only round with a live model, to check a key.
          openskydive --no-overlay Run without the on-screen cursor and border.

        Register it with an agent, e.g.:
          claude mcp add openskydive -- \(CommandLine.arguments[0])
        """)
    exit(0)
}

if arguments.first == "probe" {
    Probe.run(Array(arguments.dropFirst()))
}

if arguments.first == "doctor" {
    Doctor.run()
    exit(0)
}

let overlayEnabled =
    !arguments.contains("--no-overlay")
    && ProcessInfo.processInfo.environment["OPENSKYDIVE_OVERLAY"] != "0"

// Opened as OpenSkydive.app (or `openskydive app`): the menu bar app with
// live voice sessions. Otherwise: the MCP server on stdio.
let appMode = arguments.first == "app" || (Bundle.main.bundlePath.hasSuffix(".app") && arguments.isEmpty)
    || arguments.contains(where: { $0.hasPrefix("-psn_") })

// AppKit owns the main thread (overlay, Esc monitor, menu bar); the MCP
// server reads stdin on a thread of its own.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if overlayEnabled {
    Overlay.shared.install()
}
Takeover.install()

if appMode {
    AppController.shared.start()
} else {
    let server = Server(toolbox: Toolbox())
    let serverThread = Thread {
        server.run()
        exit(0)
    }
    serverThread.name = "mcp"
    serverThread.start()
}

app.run()
