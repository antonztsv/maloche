import Foundation

/// MCP over stdio for `maloche mcp`: one JSON-RPC message per line, the read tools handed to the app.
public struct MCPServer: Sendable {
    /// Initialization-based revisions, newest first; a client asking for another one gets the newest.
    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    let version: String
    let callTool: @Sendable (ToolRequest) async -> ToolResult

    public init(version: String, callTool: @escaping @Sendable (ToolRequest) async -> ToolResult) {
        self.version = version
        self.callTool = callTool
    }

    /// Reads messages until the input ends; answers may leave in another order than their requests came.
    public func run(input: FileHandle, output: FileHandle) async {
        let writer = LineWriter(output: output)
        await withTaskGroup(of: Void.self) { group in
            var line = Data()
            do {
                // only a newline ends a message, other line separators may stand inside JSON strings
                for try await byte in input.bytes {
                    guard byte == 0x0A else {
                        line.append(byte)
                        continue
                    }
                    let message = line
                    line = Data()
                    guard !message.allSatisfy({ $0 == 0x0D || $0 == 0x20 }) else { continue }
                    group.addTask {
                        if let answer = await handle(message) { await writer.write(answer) }
                    }
                }
            } catch {
                return
            }
        }
    }

    /// The answer line to a message line or a batch, nil for notifications and responses.
    public func handle(_ line: Data) async -> Data? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else {
            return Self.encode(Self.error(id: .null, code: -32700, "Parse error: a message is one line of JSON."))
        }
        guard case .array(let batch) = message else { return await respond(to: message).map(Self.encode) }
        guard !batch.isEmpty else {
            return Self.encode(Self.error(id: .null, code: -32600, "Invalid request: an empty batch."))
        }
        var answers: [JSONValue] = []
        for message in batch {
            if let answer = await respond(to: message) { answers.append(answer) }
        }
        return answers.isEmpty ? nil : Self.encode(.array(answers))
    }

    private func respond(to message: JSONValue) async -> JSONValue? {
        let id = message["id"]
        guard case .object = message, message["jsonrpc"] == "2.0", let method = message["method"]?.string else {
            if message["result"] != nil || message["error"] != nil { return nil }
            return Self.error(id: id ?? .null, code: -32600, "Invalid request: expected JSON-RPC 2.0 with a method.")
        }
        guard let id else { return nil }
        let params = message["params"]
        switch method {
        case "initialize":
            let asked = params?["protocolVersion"]?.string ?? ""
            let chosen = Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0]
            return Self.result(
                id: id,
                .object([
                    "protocolVersion": .string(chosen),
                    "capabilities": .object(["tools": .object([:])]),
                    "serverInfo": .object(["name": "maloche", "version": .string(version)]),
                    "instructions": .string(Self.instructions),
                ]))
        case "ping":
            return Self.result(id: id, .object([:]))
        case "tools/list":
            return Self.result(id: id, .object(["tools": .array(Self.tools)]))
        case "tools/call":
            guard let name = params?["name"]?.string, ReadCommands.tools.contains(name) else {
                return Self.error(
                    id: id, code: -32602, "Unknown tool. maloche has list_activities, list_entries and summarize.")
            }
            var arguments: [String: JSONValue] = [:]
            if case .object(let object) = params?["arguments"] { arguments = object }
            let result = await callTool(ToolRequest(tool: name, arguments: arguments))
            return Self.result(
                id: id,
                .object([
                    "content": .array([.object(["type": "text", "text": .string(result.text)])]),
                    "isError": .bool(result.isError),
                ]))
        default:
            return Self.error(id: id, code: -32601, "Method not found: \(method)")
        }
    }

    static let instructions =
        "maloche is a time tracker on this Mac. Days are local calendar days written as YYYY-MM-DD. "
        + "Entries keep exact times; summarize rounds totals as set in maloche and says how."

    static let tools: [JSONValue] = {
        let day: (String) -> JSONValue = { description in
            .object(["type": "string", "format": "date", "description": .string(description)])
        }
        let range: [String: JSONValue] = [
            "from": day("First local day, YYYY-MM-DD."),
            "to": day("Last local day, YYYY-MM-DD, included. At most 366 days after from."),
        ]
        func tool(_ name: String, _ description: String, _ properties: [String: JSONValue], required: [String])
            -> JSONValue
        {
            .object([
                "name": .string(name),
                "description": .string(description),
                "inputSchema": .object([
                    "type": "object", "properties": .object(properties),
                    "required": .array(required.map(JSONValue.string)),
                ]),
                "annotations": .object(["readOnlyHint": .bool(true)]),
            ])
        }
        return [
            tool(
                "list_activities",
                "All activities with project, customer, kind (work, break or private) and whether they are archived.",
                [:], required: []),
            tool(
                "list_entries",
                "Time entries of the local days from through to: start and end in local time with offset, minutes, "
                    + "activity, project, customer and kind. Entries past midnight are split at midnight.",
                range, required: ["from", "to"]),
            tool(
                "summarize",
                "Totals in minutes for the days from through to, grouped by day, activity, project or customer. "
                    + "Work and break are apart, private time is not counted. Rounded as set in maloche.",
                range.merging([
                    "group_by": .object([
                        "type": "string", "enum": .array(["day", "activity", "project", "customer"]),
                        "description": "How to group the totals.",
                    ])
                ]) { $1 }, required: ["from", "to", "group_by"]),
        ]
    }()

    private static func result(id: JSONValue, _ result: JSONValue) -> JSONValue {
        .object(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func error(id: JSONValue, code: Int, _ message: String) -> JSONValue {
        .object(["jsonrpc": "2.0", "id": id, "error": .object(["code": .integer(code), "message": .string(message)])])
    }

    private static func encode(_ value: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data()
    }
}

/// Keeps answers from running into each other on the output.
private actor LineWriter {
    let output: FileHandle

    init(output: FileHandle) {
        self.output = output
    }

    func write(_ line: Data) {
        output.write(line + Data([0x0A]))
    }
}

/// Hands tool calls to the running app; only when nothing listens it starts the app once and asks again until
/// `timeout`, an app that answers late is never started again.
public struct MCPForwarder: Sendable {
    let path: String
    let timeout: TimeInterval
    let answerTimeout: TimeInterval
    let launch: @Sendable () -> Void

    static let noAnswer = ToolResult(text: "maloche didn’t answer. Open maloche and ask again.", isError: true)

    public init(
        path: String, timeout: TimeInterval, answerTimeout: TimeInterval = 10, launch: @escaping @Sendable () -> Void
    ) {
        self.path = path
        self.timeout = timeout
        self.answerTimeout = answerTimeout
        self.launch = launch
    }

    public func call(_ request: ToolRequest) async -> ToolResult {
        guard let line = try? JSONEncoder().encode(request) else { return Self.noAnswer }
        do {
            return try ask(line)
        } catch SocketError.notListening {
            launch()
        } catch {
            return Self.noAnswer
        }
        let deadline = Date.now + timeout
        while Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            do {
                return try ask(line)
            } catch SocketError.notListening {
                continue
            } catch {
                return Self.noAnswer
            }
        }
        return Self.noAnswer
    }

    private func ask(_ line: Data) throws -> ToolResult {
        let answer = try SocketClient.send(line, to: path, timeout: answerTimeout)
        return (try? JSONDecoder().decode(ToolResult.self, from: answer))
            ?? ToolResult(text: "maloche sent an answer this version doesn’t understand.", isError: true)
    }
}
