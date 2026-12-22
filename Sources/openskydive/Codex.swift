import Foundation

/// The person's own Codex CLI as the model, on their ChatGPT plan: no API key.
/// As Freefall does it (github.com/walidboulanouar/freefall,
/// `providers/chatgpt.py`): `codex app-server` over stdio JSON-RPC, locked
/// down so the only thing the model can do is call OpenSkydive's own tools.
///
/// - The CLI is found in the usual install folders (and inside ChatGPT.app or
///   Codex.app), never installed or downloaded, and must be owned by root or
///   this user and not writable by others.
/// - Its credentials are never read: Codex signs in by itself, and
///   `account/read` only says whether it is signed in.
/// - It runs with a trimmed environment (no API keys), an empty working
///   folder, a read-only sandbox, approvals never granted, a thread that is
///   not saved, and its shell, apps, plugins, browser, web search, every MCP
///   server and the like turned off. The running app-server must report no
///   MCP server on, or it is not used. A turn that starts anything but a
///   message, reasoning or one of OpenSkydive's tools is interrupted.
enum CodexCLI {
    static let signInHint = "Codex is not signed in: run `codex login` in Terminal and sign in with ChatGPT."
    static let installHint =
        "No Codex CLI found. Install it (npm i -g @openai/codex, or the ChatGPT or Codex app), then run `codex login`."

    /// Codex features turned off, when this Codex has them (an unknown
    /// `--disable` name makes it refuse to start).
    static let disabledFeatures = [
        "shell_tool", "unified_exec", "apps", "plugins", "browser_use", "browser_use_external", "computer_use",
        "in_app_browser", "image_generation", "view_image", "multi_agent", "multi_agent_v2", "memories", "hooks",
        "goals", "sleep_tool", "tool_suggest", "web_search_request", "web_search_cached", "standalone_web_search",
        "skill_mcp_dependency_install", "request_permissions_tool",
    ]
    /// Not run at all when it cannot turn these off.
    static let requiredDisabled = ["shell_tool"]

    private static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    /// Where `codex` usually lives, before PATH, so an earlier PATH folder
    /// cannot stand in for a normal install.
    private static func candidateDirs() -> [String] {
        var dirs = [
            home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.npm-global/bin", home + "/.bun/bin",
            home + "/.volta/bin", home + "/.cargo/bin",
        ]
        let nvm = home + "/.nvm/versions/node"
        let nodes = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        dirs += nodes.map { "\(nvm)/\($0)/bin" }
        return dirs
    }

    private static let appCopies = ["ChatGPT", "Codex"].flatMap { app in
        ["/Applications/\(app).app", "\(NSHomeDirectory())/Applications/\(app).app"].map {
            "\($0)/Contents/Resources/codex-cli/bin/codex"
        }
    }

    /// Owned by root or this user, not writable by others (nor by a group
    /// other than wheel or admin).
    private static func safeOwner(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        guard st.st_uid == 0 || st.st_uid == getuid() else { return false }
        if st.st_mode & S_IWOTH != 0 { return false }
        return st.st_mode & S_IWGRP == 0 || st.st_gid == 0 || st.st_gid == 80
    }

    /// `path` when it is an executable nobody but root, admins or this user
    /// can replace: the file, its folder, and what a symlink points to.
    static func trusted(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let real = (path as NSString).resolvingSymlinksInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real, isDirectory: &isDir), !isDir.boolValue,
            FileManager.default.isExecutableFile(atPath: real)
        else { return nil }
        let parts = [
            (path as NSString).deletingLastPathComponent, real, (real as NSString).deletingLastPathComponent,
        ]
        return Set(parts).allSatisfy(safeOwner) ? path : nil
    }

    /// The Codex CLI to run, or nil. `OPENSKYDIVE_CODEX_BIN` (absolute) wins
    /// and nothing else is tried.
    static func find() -> String? {
        let env = ProcessInfo.processInfo.environment
        if let explicit = env["OPENSKYDIVE_CODEX_BIN"], !explicit.isEmpty {
            return trusted((explicit as NSString).expandingTildeInPath)
        }
        var seen = Set<String>()
        let path = (env["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        for folder in candidateDirs() + path where !seen.contains(folder) {
            seen.insert(folder)
            guard safeOwner(folder) else { continue }
            if let found = trusted(folder + "/codex") { return found }
        }
        return appCopies.lazy.compactMap(trusted).first
    }

    private static let keep: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TERM", "CODEX_HOME", "SSL_CERT_FILE", "SSL_CERT_DIR",
        "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "no_proxy", "all_proxy",
        "__CF_USER_TEXT_ENCODING",
    ]

    /// What Codex gets: what it needs to run and reach the network, never an
    /// API key. PATH holds only trusted folders (an npm install runs
    /// `#!/usr/bin/env node`).
    static func environment(for codex: String) -> [String: String] {
        var out = ProcessInfo.processInfo.environment.filter { keep.contains($0.key) || $0.key.hasPrefix("LC_") }
        let real = (codex as NSString).resolvingSymlinksInPath
        var folders = [(codex as NSString).deletingLastPathComponent, (real as NSString).deletingLastPathComponent]
        folders += candidateDirs() + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var path: [String] = []
        for folder in folders where !path.contains(folder) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue, safeOwner(folder) {
                path.append(folder)
            }
        }
        out["PATH"] = path.joined(separator: ":")
        return out
    }

    /// An empty folder of its own to run in, so no project's settings apply.
    static func workdir() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
            ?? NSTemporaryDirectory()
        let dir = base + "/OpenSkydive/codex"
        try? FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    /// Runs a Codex command to its end (15 s at most): its output, or nil.
    static func run(_ codex: String, _ args: [String]) -> (status: Int32, out: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: codex)
        process.arguments = args
        process.environment = environment(for: codex)
        process.currentDirectoryURL = URL(fileURLWithPath: workdir())
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = Locked(Data())
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global().async {
            data.value = out.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        if reading.wait(timeout: .now() + 15) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data.value, as: UTF8.self))
    }

    enum LaunchError: Error, CustomStringConvertible {
        case notFound
        case cannotLockDown(String)
        var description: String {
            switch self {
            case .notFound: return CodexCLI.installHint
            case .cannotLockDown(let why): return why
            }
        }
    }

    /// The locked-down `codex app-server` command line and the MCP servers it
    /// turns off. Fails when this Codex cannot be locked down.
    static func launch(_ codex: String) throws -> (args: [String], mcpOff: Set<String>) {
        let features = Set(
            (run(codex, ["features", "list"])?.out ?? "").split(separator: "\n")
                .compactMap { $0.split(separator: " ").first.map(String.init) })
        let missing = requiredDisabled.filter { !features.contains($0) }
        guard missing.isEmpty else {
            throw LaunchError.cannotLockDown(
                "This Codex cannot turn off \(missing.joined(separator: ", ")), so OpenSkydive will not run it. Update Codex.")
        }
        let flags = disabledFeatures.filter(features.contains).flatMap { ["--disable", $0] }
        guard let listed = run(codex, flags + ["mcp", "list", "--json"]), listed.status == 0,
            let servers = (try? JSONSerialization.jsonObject(with: Data(listed.out.utf8))) as? [JSON]
        else {
            throw LaunchError.cannotLockDown("Could not list Codex's MCP servers, so OpenSkydive cannot turn them off.")
        }
        var args = flags + ["app-server", "-c", "web_search=\"disabled\""]
        var off = Set<String>()
        for server in servers {
            guard let name = server["name"] as? String, !name.isEmpty,
                name.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
            else {
                throw LaunchError.cannotLockDown(
                    "Cannot turn off a Codex MCP server named \(server["name"] ?? "?"); rename or remove it in ~/.codex/config.toml.")
            }
            args += ["-c", "mcp_servers.\(name).enabled=false"]
            off.insert(name)
        }
        return (args, off)
    }
}

/// How a request to Codex went: its answer, or why not in words.
enum Outcome<Value> {
    case success(Value)
    case failure(String)
}

/// A value shared between threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

/// `codex app-server` as a child process, spoken to in JSON-RPC (one JSON
/// object per line). Everything happens on `queue`.
final class CodexClient {
    let queue: DispatchQueue
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var nextId = 0
    private var pending: [Int: (Outcome<JSON>) -> Void] = [:]
    private(set) var closed = false
    /// Notifications and requests from Codex.
    var onMessage: ((JSON) -> Void)?
    /// It stopped, or its output ended.
    var onClosed: (() -> Void)?

    init(queue: DispatchQueue) { self.queue = queue }

    /// Starts it; the reason when it cannot.
    func start(_ codex: String, args: [String]) -> String? {
        // A write to a Codex that just quit must fail, not end this process.
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = URL(fileURLWithPath: codex)
        process.arguments = args
        process.environment = CodexCLI.environment(for: codex)
        process.currentDirectoryURL = URL(fileURLWithPath: CodexCLI.workdir())
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            self?.queue.async { self?.ended() }
        }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { self?.received(data) }
        }
        do { try process.run() } catch {
            return "Could not start Codex: \(error.localizedDescription)"
        }
        return nil
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return ended() }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let message = (try? JSONSerialization.jsonObject(with: line)) as? JSON else { continue }
            if message["method"] == nil, let id = message["id"] as? Int, let done = pending.removeValue(forKey: id) {
                if let error = message["error"] as? JSON {
                    done(.failure(error["message"] as? String ?? "\(error)"))
                } else {
                    done(.success(message["result"] as? JSON ?? [:]))
                }
            } else if message["method"] != nil {
                onMessage?(message)
            }
        }
    }

    private func ended() {
        guard !closed else { return }
        closed = true
        output.fileHandleForReading.readabilityHandler = nil
        for (_, done) in pending { done(.failure("Codex stopped.")) }
        pending.removeAll()
        onClosed?()
    }

    private func send(_ message: JSON) {
        guard !closed, let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        do {
            try input.fileHandleForWriting.write(contentsOf: data + Data([0x0A]))
        } catch {
            ended()
        }
    }

    func request(_ method: String, _ params: JSON, timeout: Double = 60, _ done: @escaping (Outcome<JSON>) -> Void) {
        guard !closed else { return done(.failure("Codex is not running.")) }
        nextId += 1
        let id = nextId
        pending[id] = done
        send(["method": method, "id": id, "params": params])
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let done = self?.pending.removeValue(forKey: id) else { return }
            done(.failure("Codex did not answer \(method) in \(Int(timeout)) s."))
        }
    }

    func notify(_ method: String, _ params: JSON = [:]) {
        send(["method": method, "params": params])
    }

    func reply(to request: JSON, result: JSON? = nil, error: String? = nil) {
        guard let id = request["id"] else { return }
        if let error {
            send(["id": id, "error": ["code": -32601, "message": error]])
        } else {
            send(["id": id, "result": result ?? [:]])
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        pending.removeAll()
    }

    /// Starts a locked-down Codex and checks it: initialized, signed in, and
    /// no MCP server on. Calls back on `queue` with the client, or why not.
    static func open(queue: DispatchQueue, _ done: @escaping (Outcome<CodexClient>) -> Void) {
        DispatchQueue.global().async {
            guard let codex = CodexCLI.find() else { return queue.async { done(.failure(CodexCLI.installHint)) } }
            let launch: (args: [String], mcpOff: Set<String>)
            do { launch = try CodexCLI.launch(codex) } catch {
                return queue.async { done(.failure("\(error)")) }
            }
            queue.async {
                let client = CodexClient(queue: queue)
                if let why = client.start(codex, args: launch.args) { return done(.failure(why)) }
                let fail = { (why: String) in
                    client.close()
                    done(.failure(why))
                }
                let initialize: JSON = [
                    "clientInfo": ["name": "openskydive", "title": "OpenSkydive", "version": Version.string],
                    // Needed for dynamicTools.
                    "capabilities": ["experimentalApi": true],
                ]
                client.request("initialize", initialize, timeout: 30) { result in
                    if case .failure(let why) = result { return fail(why) }
                    client.notify("initialized")
                    client.request("account/read", [:], timeout: 30) { result in
                        guard case .success(let answer) = result, answer["account"] is JSON else {
                            return fail(CodexCLI.signInHint)
                        }
                        client.checkNoMCP(launch.mcpOff, cursor: nil, pages: 0) { why in
                            if let why { return fail(why) }
                            done(.success(client))
                        }
                    }
                }
            }
        }
    }

    /// Every MCP server the running Codex has must be one turned off, with no tools.
    private func checkNoMCP(_ off: Set<String>, cursor: String?, pages: Int, _ done: @escaping (String?) -> Void) {
        guard pages < 50 else { return done("Could not confirm that Codex's MCP servers are off.") }
        var params: JSON = ["detail": "toolsAndAuthOnly"]
        if let cursor { params["cursor"] = cursor }
        request("mcpServerStatus/list", params, timeout: 30) { [weak self] result in
            guard case .success(let page) = result, let data = page["data"] as? [JSON] else {
                return done("Could not confirm that Codex's MCP servers are off.")
            }
            for server in data {
                let name = server["name"] as? String ?? "?"
                let tools = server["tools"]
                let hasTools = (tools as? [Any]).map { !$0.isEmpty } ?? (tools as? JSON).map { !$0.isEmpty } ?? false
                if !off.contains(name) || hasTools {
                    return done("Codex's MCP server \(name) is still on; turn it off in ~/.codex/config.toml.")
                }
            }
            if let next = page["nextCursor"] as? String, !next.isEmpty {
                self?.checkNoMCP(off, cursor: next, pages: pages + 1, done)
            } else {
                done(nil)
            }
        }
    }

    /// The models this ChatGPT plan offers through Codex, the default first.
    static func models(_ done: @escaping (Outcome<[String]>) -> Void) {
        let queue = DispatchQueue(label: "openskydive.codex.models")
        open(queue: queue) { result in
            switch result {
            case .failure(let why): done(.failure(why))
            case .success(let client):
                client.request("model/list", [:], timeout: 30) { result in
                    client.close()
                    switch result {
                    case .failure(let why): done(.failure(why))
                    case .success(let answer):
                        let items = answer["data"] as? [JSON] ?? []
                        let sorted = items.filter { $0["isDefault"] as? Bool == true }
                            + items.filter { $0["isDefault"] as? Bool != true }
                        done(.success(sorted.compactMap { ($0["model"] as? String) ?? ($0["id"] as? String) }))
                    }
                }
            }
        }
    }
}

/// One conversation with Codex for a capsule session: one thread kept for
/// the whole session (so it remembers what was said), a turn per request.
/// Its tool calls go out as OpenSkydive tool calls and their results go back
/// with the newest screenshot. Callbacks come on the queue given.
final class CodexBrain {
    let model: String?
    private let queue: DispatchQueue
    private var client: CodexClient?
    private var threadId = ""
    private var turnId = ""
    /// What it said since its last tool call.
    private var said: [String] = []
    private var calls: [String: JSON] = [:]
    private var seen = Set<String>()
    private var turnTimer: DispatchWorkItem?
    private var lastImage: Data?

    var onToolCall: ((String, String, JSON) -> Void)?
    var onSaid: ((String) -> Void)?
    /// The turn ended: what it said, or what went wrong.
    var onDone: ((String?, String?) -> Void)?

    static let preamble = """
        You are the model of OpenSkydive, a voice assistant that sees and works this Mac. Use only the \
        OpenSkydive tools you were given to act on the screen; you have no shell, files or web. Keep what \
        you say to one or two short sentences, in the language the person spoke.


        """
    /// What a Codex turn may contain; anything else stops it.
    private static let allowed: Set<String> = [
        "userMessage", "agentMessage", "reasoning", "plan", "dynamicToolCall", "contextCompaction",
    ]

    init(model: String?, queue: DispatchQueue) {
        self.model = model.flatMap { $0.isEmpty || $0 == "default" ? nil : $0 }
        self.queue = queue
    }

    /// Starts Codex and a thread; nil when ready, else why not.
    func start(instructions: String, tools: [JSON], _ done: @escaping (String?) -> Void) {
        CodexClient.open(queue: queue) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let why): done(why)
            case .success(let client):
                self.client = client
                client.onMessage = { [weak self] message in self?.handle(message) }
                client.onClosed = { [weak self] in self?.stopped("Codex stopped.") }
                var params: JSON = [
                    "baseInstructions": CodexBrain.preamble + instructions,
                    "sandbox": "read-only",
                    "approvalPolicy": "never",
                    "ephemeral": true,
                    "dynamicTools": tools.map { tool -> JSON in
                        [
                            "type": "function",
                            "name": tool["name"] ?? "",
                            "description": tool["description"] ?? "",
                            "inputSchema": tool["inputSchema"] ?? ["type": "object"],
                        ]
                    },
                    "config": ["web_search": "disabled"],
                    "serviceName": "openskydive",
                    "cwd": CodexCLI.workdir(),
                ]
                if let model = self.model { params["model"] = model }
                client.request("thread/start", params) { [weak self] result in
                    guard let self else { return }
                    guard case .success(let answer) = result, let thread = answer["thread"] as? JSON,
                        let id = thread["id"] as? String, !id.isEmpty
                    else {
                        if case .failure(let why) = result { return done(CodexBrain.plain(why, model: self.model)) }
                        return done("Codex started no thread.")
                    }
                    self.threadId = id
                    done(nil)
                }
            }
        }
    }

    /// A request from the person, with the screen as it is now.
    func ask(_ text: String, frame: Data?) {
        guard let client, !threadId.isEmpty else { return finish(error: "Codex is not running.") }
        said = []
        turnId = ""
        var input: [JSON] = []
        if let frame {
            input.append(["type": "image", "url": "data:image/jpeg;base64,\(frame.base64EncodedString())"])
            lastImage = frame
        }
        input.append(["type": "text", "text": text, "text_elements": [] as [Any]])
        let params: JSON = ["threadId": threadId, "input": input, "effort": "low"]
        armTimer()
        client.request("turn/start", params) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let why): self.finish(error: CodexBrain.plain(why, model: self.model))
            case .success(let answer):
                if let turn = answer["turn"] as? JSON, let id = turn["id"] as? String { self.turnId = id }
            }
        }
    }

    /// What a tool call gave, with the newest screenshot when it changed.
    func result(id: String, output: String, frame: Data?) {
        guard let request = calls.removeValue(forKey: id) else { return }
        var items: [JSON] = [["type": "inputText", "text": output]]
        if let frame, frame != lastImage {
            items.append(["type": "inputImage", "imageUrl": "data:image/jpeg;base64,\(frame.base64EncodedString())"])
            lastImage = frame
        }
        client?.reply(to: request, result: ["success": true, "contentItems": items])
        armTimer()
    }

    /// Stops the turn under way (Esc, a new request, the session ending).
    func interrupt() {
        guard let client, !threadId.isEmpty, !turnId.isEmpty else { return }
        client.request("turn/interrupt", ["threadId": threadId, "turnId": turnId], timeout: 5) { _ in }
    }

    func close() {
        turnTimer?.cancel()
        interrupt()
        client?.close()
        client = nil
    }

    private func armTimer() {
        turnTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            self?.interrupt()
            self?.finish(error: "Codex took longer than two minutes.")
        }
        turnTimer = timer
        queue.asyncAfter(deadline: .now() + 120, execute: timer)
    }

    private func handle(_ message: JSON) {
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? JSON ?? [:]
        if let thread = params["threadId"] as? String, thread != threadId { return }
        if message["id"] != nil {
            // A request from Codex: only calls of our own tools are answered.
            if method == "item/tool/call", (params["namespace"] as? String ?? "").isEmpty,
                let call = params["callId"] as? String, let tool = params["tool"] as? String
            {
                if seen.contains(call) {
                    // Delivered again (a retry): answer, run nothing twice.
                    client?.reply(to: message, result: [
                        "success": true, "contentItems": [["type": "inputText", "text": "Already done."]],
                    ])
                    return
                }
                seen.insert(call)
                calls[call] = message
                let raw = params["arguments"]
                let args: JSON =
                    (raw as? JSON)
                    ?? (raw as? String).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? JSON } ?? [:]
                turnTimer?.cancel()
                // What it said before acting is said now.
                if !said.isEmpty { onSaid?(said.joined(separator: " ")) }
                said = []
                onToolCall?(call, tool, args)
                return
            }
            deny(message)
            interrupt()
            finish(error: "Codex asked for \(method.isEmpty ? "a tool" : method), which OpenSkydive does not allow; stopped.")
            return
        }
        switch method {
        case "item/started":
            let item = params["item"] as? JSON ?? [:]
            let kind = item["type"] as? String ?? ""
            if !CodexBrain.allowed.contains(kind) {
                interrupt()
                finish(error: "Codex started a \(kind) step, which OpenSkydive does not allow; stopped.")
            }
        case "item/completed":
            let item = params["item"] as? JSON ?? [:]
            if item["type"] as? String == "agentMessage" {
                let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { said.append(text) }
            }
        case "error":
            if params["willRetry"] as? Bool == true {
                // Retried: what the failed attempt said is dropped.
                said = []
            } else {
                let error = params["error"] as? JSON ?? [:]
                finish(error: CodexBrain.plain(error["message"] as? String ?? "Codex error.", model: model))
            }
        case "turn/completed":
            let turn = params["turn"] as? JSON ?? [:]
            if turn["status"] as? String == "failed" {
                let error = turn["error"] as? JSON ?? [:]
                finish(error: CodexBrain.plain(error["message"] as? String ?? "Codex's turn failed.", model: model))
            } else {
                finish(reply: said.joined(separator: " "))
            }
        default:
            break
        }
    }

    private func deny(_ request: JSON) {
        switch request["method"] as? String ?? "" {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            client?.reply(to: request, result: ["decision": "cancel"])
        case "execCommandApproval", "applyPatchApproval":
            client?.reply(to: request, result: ["decision": "abort"])
        default:
            client?.reply(to: request, error: "not supported by OpenSkydive")
        }
    }

    private func stopped(_ why: String) {
        client = nil
        if !threadId.isEmpty { finish(error: why) }
        threadId = ""
    }

    private func finish(reply: String? = nil, error: String? = nil) {
        turnTimer?.cancel()
        turnTimer = nil
        turnId = ""
        // Calls left unanswered are not waited for.
        for (_, request) in calls { client?.reply(to: request, error: "the turn ended") }
        calls.removeAll()
        said = []
        onDone?(reply?.trimmingCharacters(in: .whitespacesAndNewlines), error)
    }

    /// Codex's error in plain words: the API's inner message rather than its
    /// JSON, and what to do about a model the plan does not have.
    static func plain(_ raw: String, model: String?) -> String {
        var text = raw
        if let start = raw.firstIndex(of: "{"),
            let body = (try? JSONSerialization.jsonObject(with: Data(raw[start...].utf8))) as? JSON
        {
            let inner = body["error"] as? JSON ?? body
            if let message = inner["message"] as? String, !message.isEmpty { text = message }
        }
        text = String(text.prefix(300))
        if raw.range(of: "model_not_found|model is not supported|does not exist", options: [.regularExpression, .caseInsensitive]) != nil {
            text += model.map { " Codex has no model \"\($0)\" on this plan: pick another, or Codex's default." }
                ?? " Check the model line in ~/.codex/config.toml."
        }
        return "Codex: " + text
    }
}
