import AppKit
import Foundation

enum Version {
    static let string = "0.1.0"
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
          openskydive --no-overlay Run without the on-screen cursor and border.

        Register it with an agent, e.g.:
          claude mcp add openskydive -- \(CommandLine.arguments[0])
        """)
    exit(0)
}

if arguments.first == "doctor" {
    Doctor.run()
    exit(0)
}

let overlayEnabled =
    !arguments.contains("--no-overlay")
    && ProcessInfo.processInfo.environment["OPENSKYDIVE_OVERLAY"] != "0"

// AppKit owns the main thread (the overlay and the Esc monitor live there);
// the MCP server reads stdin on a thread of its own.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if overlayEnabled {
    Overlay.shared.install()
}
Takeover.install()

let server = Server(toolbox: Toolbox())
let serverThread = Thread {
    server.run()
    exit(0)
}
serverThread.name = "mcp"
serverThread.start()

app.run()
