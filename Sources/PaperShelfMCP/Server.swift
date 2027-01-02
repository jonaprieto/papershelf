import Foundation

/// The client that said who it is in `initialize`, which signs the marks it makes unless
/// it names an author itself.
var connectedClient = ""

/// Newline-delimited JSON-RPC over stdin and stdout, which is what the stdio transport is.
///
/// Nothing but JSON-RPC ever goes to stdout: the specification is explicit that a stdio
/// server logs to stderr, and a stray print here corrupts the stream for the client.
struct Server {
    let tools: [Tool]
    let name: String
    let version: String
    let instructions: String

    private var byName: [String: Tool] { Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) }) }

    func run(input: FileHandle = .standardInput, output: FileHandle = .standardOutput) {
        var buffer = Data()
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = buffer[buffer.index(after: newline)...]
                guard !line.isEmpty else { continue }
                if let reply = respond(to: Data(line)) {
                    output.write(reply)
                    output.write(Data([0x0A]))
                }
            }
        }
    }

    /// Nil when the message was a notification, which by JSON-RPC gets no reply at all.
    func respond(to line: Data) -> Data? {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(),
                           "error": ["code": -32700, "message": "not JSON-RPC"]])
        }
        // A client's answer to something it was asked is not a request, and gets no reply.
        if message["result"] != nil || message["error"] != nil { return nil }
        guard let method = message["method"] as? String else {
            return encode(["jsonrpc": "2.0", "id": message["id"] ?? NSNull(),
                           "error": ["code": -32600, "message": "a request names a method"]])
        }
        guard let id = message["id"] else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]

        // A modern client states its version on every request. An older one negotiated it
        // once in initialize, so its absence here is not an error.
        if let meta = params["_meta"] as? [String: Any],
           let asked = meta["io.modelcontextprotocol/protocolVersion"] as? String,
           !Revision.supported.contains(asked) {
            return encode(["jsonrpc": "2.0", "id": id,
                           "error": ["code": RPCError.unsupportedProtocolVersion,
                                     "message": "unsupported protocol version: \(asked)",
                                     "data": ["supportedVersions": Revision.supported]]])
        }

        switch method {
        case "server/discover":
            return encode(["jsonrpc": "2.0", "id": id, "result": cacheable([
                "resultType": "complete",
                "supportedVersions": Revision.supported,
                "capabilities": ["tools": [String: Any]()],
                "instructions": instructions,
                "_meta": ["io.modelcontextprotocol/serverInfo": ["name": name, "version": version]],
            ], seconds: 3600)])

        case "initialize":
            if let info = params["clientInfo"] as? [String: Any] {
                connectedClient = (info["title"] as? String) ?? (info["name"] as? String) ?? ""
            }
            // The pre-2026 handshake. Answer in the version the client asked for when it
            // is one this server knows, which is what negotiation means here.
            let asked = params["protocolVersion"] as? String
            let agreed = Revision.supported.contains(asked ?? "") ? asked! : "2025-06-18"
            return encode(["jsonrpc": "2.0", "id": id, "result": [
                "protocolVersion": agreed,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": name, "version": version],
                "instructions": instructions,
            ]])

        case "tools/list":
            let listed = tools.map { tool -> [String: Any] in
                ["name": tool.name, "title": tool.title, "description": tool.description,
                 "inputSchema": tool.inputSchema]
            }
            return encode(["jsonrpc": "2.0", "id": id,
                           "result": cacheable(["resultType": "complete", "tools": listed],
                                               seconds: 300)])

        case "tools/call":
            guard let called = params["name"] as? String, let tool = byName[called] else {
                return encode(["jsonrpc": "2.0", "id": id,
                               "error": ["code": RPCError.invalidParams,
                                         "message": "Unknown tool: \(params["name"] ?? "")"]])
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            // `readableMessage` (`WriteTools.swift`) is the one place that already knows how
            // to turn a thrown error into a sentence: `ToolFailure.message` for a tool's own
            // refusals, `LibraryError.description` for one that escaped `Library`/
            // `LibraryReader` unwrapped, and `String(describing:)` for anything else. Calling
            // it here, rather than `error.localizedDescription`, matters because
            // `LibraryError` conforms to neither `LocalizedError` nor `CustomNSError`:
            // `localizedDescription` on it falls back to Foundation's generic "The operation
            // couldn't be completed. (...LibraryError error 0.)", discarding the real
            // message, while `readableMessage` reads it correctly. Two of this server's tools
            // already had their own private copy of this fix for their per-document errors;
            // this is every other tool's coverage, at the one place all of them funnel through.
            let outcome: ToolOutput
            do {
                outcome = Prefs.aiEnabled ? try tool.run(arguments)
                    : .failure("AI features and MCP assistant access are off. Enable AI features in PaperShelf Settings > General to use this tool.")
            } catch {
                outcome = .failure(readableMessage(for: error))
            }
            var result: [String: Any] = [
                "resultType": "complete",
                "content": [["type": "text", "text": outcome.text]],
                "isError": outcome.isError,
            ]
            if let structured = outcome.structured { result["structuredContent"] = structured }
            return encode(["jsonrpc": "2.0", "id": id, "result": result])

        case "ping":
            return encode(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])

        // Declared unsupported rather than left to time out.
        case "resources/list", "prompts/list":
            let key = method.hasPrefix("resources") ? "resources" : "prompts"
            return encode(["jsonrpc": "2.0", "id": id,
                           "result": cacheable(["resultType": "complete", key: [Any]()],
                                               seconds: 3600)])

        default:
            return encode(["jsonrpc": "2.0", "id": id,
                           "error": ["code": -32601, "message": "method not found: \(method)"]])
        }
    }

    /// Every list result in this revision has to say how long it may be cached for.
    private func cacheable(_ result: [String: Any], seconds: Int) -> [String: Any] {
        var out = result
        out["ttlMs"] = seconds * 1000
        out["cacheScope"] = "private"
        return out
    }

    private func encode(_ value: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]))
            ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"encode failed"}}"#.utf8)
    }
}

func note(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
