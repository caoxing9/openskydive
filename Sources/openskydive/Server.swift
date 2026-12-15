import Foundation

typealias JSON = [String: Any]

/// A minimal MCP server over stdio: newline-delimited JSON-RPC 2.0,
/// requests handled one at a time (actions on one screen are serial anyway).
final class Server {
    private let toolbox: Toolbox
    private let out = FileHandle.standardOutput

    init(toolbox: Toolbox) {
        self.toolbox = toolbox
    }

    func run() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard let data = trimmed.data(using: .utf8),
                let message = (try? JSONSerialization.jsonObject(with: data)) as? JSON
            else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                continue
            }
            handle(message)
        }
    }

    private func handle(_ message: JSON) {
        let id = message["id"]
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? JSON ?? [:]

        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            reply(
                id,
                [
                    "protocolVersion": version,
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "openskydive", "version": Version.string],
                    "instructions": Toolbox.instructions,
                ])
        case "ping":
            reply(id, [:])
        case "tools/list":
            reply(id, ["tools": toolbox.definitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? JSON ?? [:]
            reply(id, toolbox.call(name, args).json)
        default:
            // Notifications (no id) such as notifications/initialized need no answer.
            if id != nil {
                send(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Method not found: \(method)"]])
            }
        }
    }

    private func reply(_ id: Any?, _ result: JSON) {
        guard let id else { return }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(_ message: JSON) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
        else {
            warn("could not encode a message")
            return
        }
        data.append(0x0A)
        out.write(data)
    }
}

/// What a tool call answers: text, and an image when one was taken.
struct ToolResult {
    var text: String
    var image: Data? = nil
    var isError = false

    static func error(_ text: String) -> ToolResult {
        ToolResult(text: text, isError: true)
    }

    var json: JSON {
        var content: [JSON] = [["type": "text", "text": text]]
        if let image {
            content.append(["type": "image", "data": image.base64EncodedString(), "mimeType": "image/jpeg"])
        }
        return ["content": content, "isError": isError]
    }
}

struct ToolError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
