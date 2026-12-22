import AppKit
import Foundation

enum Version {
    static let string = "0.3.0"
}

/// Everything not meant for the MCP client goes to stderr: stdout carries
/// the JSON-RPC stream and nothing else.
func warn(_ message: String) {
    let line = "openskydive: \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))
    AppLog.write(line)
}

/// The menu bar app has no terminal: it also logs to
/// ~/Library/Logs/OpenSkydive.log.
enum AppLog {
    private static let queue = DispatchQueue(label: "openskydive.log", qos: .utility)
    private static let formatter = ISO8601DateFormatter()
    private static let maxBytes: UInt64 = 2 * 1024 * 1024
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/OpenSkydive.log")
    private static let rotatedURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/OpenSkydive.log.1")
    private static let flagLock = NSLock()
    private static var _enabled = false

    static var enabled: Bool {
        get { flagLock.withLock { _enabled } }
        set { flagLock.withLock { _enabled = newValue } }
    }

    static func write(_ line: String) {
        guard enabled else { return }
        let now = Date()
        queue.async {
            let stamped = formatter.string(from: now) + " " + line
            let data = Data(stamped.utf8)
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
                let size = attrs[.size] as? UInt64, size >= maxBytes
            {
                try? fm.removeItem(at: rotatedURL)
                try? fm.moveItem(at: url, to: rotatedURL)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url)
            }
        }
    }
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
                                   (⌃⌥Space; a local model, Gemini Live or OpenAI Realtime).
          openskydive config       The settings as JSON; `config set <name> <value>`,
                                   `config key <provider>` (the key on stdin).
          openskydive probe <local|custom|codex|gemini|openai> [text]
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

// Renders the setup guide's pages to PNGs (for docs and design checks).
if arguments.first == "setup-preview", arguments.count > 1 {
    _ = NSApplication.shared
    if arguments.count > 2 { interfaceLanguage = arguments[2] }
    Onboarding.shared.snapshot(to: arguments[1])
    exit(0)
}

if arguments.first == "config" {
    ConfigCommand.run(Array(arguments.dropFirst()))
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
// The app is a Dock app like any other; the MCP server stays out of sight.
app.setActivationPolicy(appMode ? .regular : .accessory)
if overlayEnabled {
    Overlay.shared.install()
}
Takeover.install()

if appMode {
    AppLog.enabled = true
    warn("app \(Version.string) starting; accessibility \(AX.isTrusted), screen recording \(Screen.canCapture)")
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
