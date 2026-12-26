import Foundation

struct SSEEvent {
    var id: String?
    var data: Data?
}

struct SSEParser {
    private var line: [UInt8] = []
    private var data: [String] = []
    private var lastID: String?
    private var firstLine = true
    private var skipLF = false
    private var size = 0

    mutating func push(_ byte: UInt8) throws -> SSEEvent? {
        if skipLF {
            skipLF = false
            if byte == 10 { return nil }
        }
        size += 1
        guard size <= 32 * 1024 * 1024 else { throw MCPFailure.protocolError("SSE-Ereignis überschreitet 32 MB.") }
        guard byte == 10 || byte == 13 else {
            line.append(byte)
            return nil
        }
        skipLF = byte == 13
        var field = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)
        if firstLine {
            firstLine = false
            if field.hasPrefix("\u{FEFF}") { field.removeFirst() }
        }
        if field.isEmpty {
            size = 0
            let event = SSEEvent(id: lastID, data: data.isEmpty ? nil : Data(data.joined(separator: "\n").utf8))
            data.removeAll(keepingCapacity: true)
            return event
        }
        let parts = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let raw = parts.count == 2 ? parts[1] : ""
        let value = raw.first == " " ? raw.dropFirst() : raw
        switch parts[0] {
        case "data": data.append(String(value))
        case "id":
            if !value.contains("\0") { lastID = value.isEmpty ? nil : String(value) }
        default: break
        }
        return nil
    }
}

private final class BlockRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor HTTPWire: Wire {
    nonisolated let isStdio = false
    private let endpoint: URL
    private let headers: [String: String]
    private let session: URLSession
    private var listener: Task<Void, Never>?
    private var closed = false

    init(endpoint: URL, headers: [String: String]) throws {
        guard let host = endpoint.host, !host.isEmpty,
              endpoint.user == nil, endpoint.password == nil, endpoint.fragment == nil,
              let scheme = endpoint.scheme?.lowercased(), ["https", "http"].contains(scheme)
        else { throw MCPFailure.configuration("Gib eine vollständige HTTP- oder HTTPS-Endpunkt-URL ohne eingebettete Zugangsdaten oder Fragment ein.") }
        var names = Set<String>()
        for (name, value) in headers {
            let lower = name.lowercased()
            let reserved = ["accept", "content-type", "content-length", "host", "connection", "transfer-encoding", "last-event-id", "cookie"]
            guard Self.isHeaderName(name), names.insert(lower).inserted, !reserved.contains(lower), !lower.hasPrefix("mcp-"),
                  value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) })
            else { throw MCPFailure.configuration("Ein HTTP-Header ist ungültig, doppelt oder für das Protokoll reserviert.") }
        }
        self.endpoint = endpoint
        self.headers = headers
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        self.session = URLSession(configuration: config, delegate: BlockRedirects(), delegateQueue: nil)
    }

    private func request(_ verb: String, _ body: JSON?, _ context: WireContext) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = verb
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue(verb == "GET" ? "text/event-stream" : "application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(context.version, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(context.session, forHTTPHeaderField: "Mcp-Session-Id")
        if let body {
            request.httpBody = try body.data()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if context.modern {
                let method = body["method"]?.string
                let params = body["params"]
                request.setValue(method, forHTTPHeaderField: "Mcp-Method")
                let name: String?
                switch method {
                case "tools/call", "prompts/get": name = params?["name"]?.string
                case "resources/read": name = params?["uri"]?.string
                default: name = nil
                }
                request.setValue(name.map(Self.headerValue), forHTTPHeaderField: "Mcp-Name")
                for (key, value) in try Self.parameterHeaders(schema: context.inputSchema, arguments: params?["arguments"]) {
                    request.setValue(value, forHTTPHeaderField: key)
                }
            }
        }
        return request
    }

    static func isHeaderName(_ name: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~")
        return !name.isEmpty && name.unicodeScalars.allSatisfy(allowed.contains)
    }

    static func headerValue(_ value: String) -> String {
        if value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }),
           value == value.trimmingCharacters(in: .whitespacesAndNewlines),
           !(value.hasPrefix("=?base64?") && value.hasSuffix("?=")) { return value }
        return "=?base64?\(Data(value.utf8).base64EncodedString())?="
    }

    static func parameterHeaders(schema: JSON?, arguments: JSON?) throws -> [String: String] {
        var result: [String: String] = [:]
        var names = Set<String>()
        func visit(_ schema: JSON?, _ argument: JSON?) throws {
            if let alias = schema?["x-mcp-header"]?.string {
                guard isHeaderName(alias), names.insert(alias.lowercased()).inserted else {
                    throw MCPFailure.protocolError("Das Eingabeschema enthält einen ungültigen oder doppelten x-mcp-header.")
                }
                if let argument, argument != .null {
                    let value: String
                    switch argument {
                    case .string(let text): value = text
                    case .bool(let flag): value = flag ? "true" : "false"
                    case .integer(let number) where (-9_007_199_254_740_991...9_007_199_254_740_991).contains(number):
                        value = String(number)
                    default: throw MCPFailure.configuration(StudioMessage("Der Wert für den MCP-Parameterheader %@ muss Text, Boolean oder eine sichere Ganzzahl sein.", alias))
                    }
                    result["Mcp-Param-" + alias] = headerValue(value)
                }
            }
            for (key, property) in schema?["properties"]?.object ?? [:] {
                try visit(property, argument?[key])
            }
        }
        try visit(schema, arguments)
        return result
    }

    func exchange(_ message: JSON, context: WireContext, timeout: Duration) async throws -> WireReply {
        guard !closed else { throw MCPFailure.disconnected }
        let post = try request("POST", message, context)
        return try await within(timeout) { try await self.receive(post, id: message["id"], context: context) }
    }

    private func receive(_ request: URLRequest, id: JSON?, context: WireContext, resumeCount: Int = 0) async throws -> WireReply {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw MCPFailure.network("Der Endpunkt hat keine HTTP-Antwort gesendet.") }
        let sessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id")
        var streamContext = context
        streamContext.session = sessionID ?? context.session
        if http.statusCode == 404, context.session != nil { throw MCPFailure.expired }
        let type = http.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first?.lowercased()
        if !(200..<300).contains(http.statusCode) {
            var errorData = Data()
            if type == "application/json" {
                for try await byte in bytes {
                    guard errorData.count < 1024 * 1024 else { break }
                    errorData.append(byte)
                }
            }
            throw MCPFailure.http(http.statusCode, try? JSON.parse(errorData))
        }
        guard let id else { return WireReply(json: .null, session: sessionID) }
        if type == "text/event-stream" {
            var parser = SSEParser()
            var lastID: String?
            do {
                for try await byte in bytes {
                    guard let event = try parser.push(byte) else { continue }
                    lastID = event.id ?? lastID
                    guard let data = event.data, !data.isEmpty else { continue }
                    let message = try decode(data)
                    if message["id"] == id, message["method"] == nil {
                        return WireReply(json: message, session: sessionID ?? context.session)
                    }
                    if !context.modern, let reply = answerToServerRequest(message) {
                        try await notify(reply, context: streamContext)
                    }
                }
            } catch let error as URLError where error.code == .networkConnectionLost && lastID != nil && !context.modern {
                try Task.checkCancellation()
            }
            if !context.modern, let lastID, resumeCount < 3 {
                try Task.checkCancellation()
                var resumed = try self.request("GET", nil, streamContext)
                resumed.setValue(lastID, forHTTPHeaderField: "Last-Event-ID")
                return try await receive(resumed, id: id, context: streamContext, resumeCount: resumeCount + 1)
            }
            throw MCPFailure.protocolError("Der SSE-Stream endete vor der Antwort.")
        }
        guard type == "application/json" else { throw MCPFailure.protocolError("Unerwarteter HTTP-Inhaltstyp. Prüfe die MCP-Endpunkt-URL.") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 32 * 1024 * 1024 else { throw MCPFailure.protocolError("Die Antwort überschreitet 32 MB.") }
            data.append(byte)
        }
        return WireReply(json: try decode(data), session: sessionID)
    }

    private func decode(_ data: Data) throws -> JSON {
        do { return try JSON.parse(data) }
        catch { throw MCPFailure.protocolError("Der Endpunkt hat ungültiges JSON gesendet.") }
    }

    func notify(_ message: JSON, context: WireContext) async throws {
        guard !closed else { throw MCPFailure.disconnected }
        let post = try request("POST", message, context)
        _ = try await within(.seconds(10)) { try await self.receive(post, id: nil, context: context) }
    }

    func listening(_ context: WireContext) {
        guard !closed, !context.modern, listener == nil else { return }
        listener = Task { [weak self] in await self?.listenLegacy(context) }
    }

    private func listenLegacy(_ context: WireContext) async {
        defer { listener = nil }
        do {
            let (bytes, response) = try await session.bytes(for: request("GET", nil, context))
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/event-stream") == true
            else { return }
            var parser = SSEParser()
            for try await byte in bytes {
                guard let event = try parser.push(byte), let data = event.data,
                      let message = try? JSON.parse(data), let reply = answerToServerRequest(message) else { continue }
                try await notify(reply, context: context)
            }
        } catch { /* The legacy standalone stream is optional. */ }
    }

    func close(_ context: WireContext) async {
        guard !closed else { return }
        closed = true
        listener?.cancel()
        if context.session != nil, let delete = try? request("DELETE", nil, context) {
            _ = try? await within(.seconds(2)) { try await self.receive(delete, id: nil, context: context) }
        }
        session.invalidateAndCancel()
    }
}
