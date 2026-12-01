import Foundation

/// kadr's commands as tools for AI agents, over the Model Context Protocol.
///
/// `kadr mcp` runs it on standard input and output: one JSON-RPC message per
/// line, as the MCP stdio transport specifies. It offers `inspect`, `thumb` and
/// `render`, the same as the commands, and `project_file_format`, so an agent
/// can write a project file, render it, then look at frames of the result and
/// correct it.
public struct MCPServer: Sendable {

    /// Newest first. A client asking for one of these gets it; any other gets the newest.
    public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    /// What paths that aren't absolute are relative to: the folder the server
    /// was started in, which for an agent is usually the project it's working on.
    public let directory: URL

    public init(directory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) {
        self.directory = directory
    }

    public typealias Notify = @Sendable (JSON) async -> Void

    // MARK: - Messages

    /// The reply to one line, or nil when it needs none: a notification, or a
    /// response to a request this server never sends.
    ///
    /// - Parameter notify: sends a notification while the request runs, such as
    ///   a render's progress.
    public func reply(to line: String, notify: @escaping Notify = { _ in }) async -> JSON? {
        guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
            return Self.failure(id: nil, code: -32700, "Parse error: the line isn't JSON.")
        }
        guard let object = message as? [String: Any] else {
            return Self.failure(id: nil, code: -32600, "Invalid request: expected one JSON-RPC message, an object.")
        }
        let id = object["id"].map(JSON.init(any:))
        guard let method = object["method"] as? String else {
            return id == nil || object["result"] != nil || object["error"] != nil
                ? nil
                : Self.failure(id: id, code: -32600, "Invalid request: no \"method\".")
        }
        guard let id else { return nil }

        do {
            let result = try await answer(method, params: object["params"] as? [String: Any] ?? [:], notify: notify)
            return ["jsonrpc": "2.0", "id": id, "result": result]
        } catch let error as RPCError {
            return Self.failure(id: id, code: error.code, error.message)
        } catch {
            return Self.failure(id: id, code: -32603, "Internal error: \(error)")
        }
    }

    struct RPCError: Error {
        let code: Int
        let message: String
    }

    static func failure(id: JSON?, code: Int, _ message: String) -> JSON {
        ["jsonrpc": "2.0", "id": id ?? .null, "error": ["code": .integer(code), "message": .string(message)]]
    }

    private func answer(_ method: String, params: [String: Any], notify: @escaping Notify) async throws -> JSON {
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String
            let version = asked.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
            return [
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "kadr", "title": "kadr", "version": .string(kadrCLIVersion)],
                "instructions": .string(Self.instructions),
            ]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": .array(Self.tools)]
        case "tools/call":
            guard let name = params["name"] as? String else {
                throw RPCError(code: -32602, message: "Invalid params: no tool \"name\".")
            }
            guard Self.tools.contains(where: { $0["name"]?.string == name }) else {
                throw RPCError(code: -32602, message: "Unknown tool \"\(name)\". The tools are " + Self.toolNames + ".")
            }
            let meta = params["_meta"] as? [String: Any]
            let progress = meta?["progressToken"].map(JSON.init(any:))
            return await call(name, arguments: params["arguments"] ?? [String: Any](), progressToken: progress, notify: notify)
        default:
            throw RPCError(code: -32601, message: "Method not found: \(method).")
        }
    }

    static let instructions = """
        kadr makes and checks video on this Mac. To make a video, read \
        project_file_format, write a project file, and call render with check: true, \
        which reports any mistake at its place without rendering. Then render, and \
        look at the result with thumb at the moments that matter (a title, a \
        transition's middle) and with inspect. Use inspect on source clips first: \
        their rotation, length and frame rate decide what a trim or a preset does.
        """

    // MARK: - Standard input and output

    /// Answers each line of `lines` with `write`, until `lines` ends, then waits
    /// for the requests still running.
    ///
    /// Each request runs in a task of its own, so a ping is answered during a
    /// render, and `notifications/cancelled` stops the request it names.
    public func serve<Lines: AsyncSequence>(
        lines: Lines, write: @escaping @Sendable (String) async -> Void
    ) async where Lines.Element == String {
        let output = Output(write)
        let running = Running()
        do {
            for try await line in lines where !line.allSatisfy(\.isWhitespace) {
                let (id, cancels) = Self.peek(line)
                if let cancels {
                    await running.cancel(cancels)
                    continue
                }
                let token = await running.reserve(id: id)
                let task = Task {
                    let reply = await self.reply(to: line) { await output.send($0) }
                    // A cancelled request gets no response, as the protocol asks.
                    if let reply, !Task.isCancelled { await output.send(reply) }
                    await running.finish(token)
                }
                await running.add(task, token: token)
            }
        } catch {
            // Standard input failed: stop reading, as if it had closed.
        }
        await running.waitForAll()
    }

    /// A request's id, and the request a cancellation names.
    static func peek(_ line: String) -> (id: JSON?, cancels: JSON?) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
            return (nil, nil)
        }
        let id = object["id"].map(JSON.init(any:))
        guard object["method"] as? String == "notifications/cancelled" else { return (id, nil) }
        let cancelled = (object["params"] as? [String: Any])?["requestId"].map(JSON.init(any:))
        return (id, cancelled)
    }

    /// One message at a time: a long line written by two tasks at once would
    /// interleave in the pipe.
    actor Output {
        let write: @Sendable (String) async -> Void
        init(_ write: @escaping @Sendable (String) async -> Void) { self.write = write }
        func send(_ message: JSON) async { await write(message.line) }
    }

    /// The requests still running, so a cancellation can find its request and
    /// the end of input can wait for them.
    actor Running {
        private var next = 0
        private var tasks: [Int: Task<Void, Never>] = [:]
        private var tokens: [JSON: Int] = [:]
        private var ids: [Int: JSON] = [:]
        /// Tasks that finished before they were added.
        private var finished: Set<Int> = []

        func reserve(id: JSON?) -> Int {
            next += 1
            if let id { tokens[id] = next; ids[next] = id }
            return next
        }

        func add(_ task: Task<Void, Never>, token: Int) {
            if finished.remove(token) == nil { tasks[token] = task }
        }

        func finish(_ token: Int) {
            if tasks.removeValue(forKey: token) == nil { finished.insert(token) }
            if let id = ids.removeValue(forKey: token) { tokens[id] = nil }
        }

        func cancel(_ id: JSON) {
            if let token = tokens[id] { tasks[token]?.cancel() }
        }

        func waitForAll() async {
            // Each task removes itself before its value is ready.
            while let task = tasks.values.first { await task.value }
        }
    }
}
