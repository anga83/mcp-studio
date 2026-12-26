import Foundation

public actor MCPSession {
    private let wire: any Wire
    private var context = WireContext()
    private var information: ServerInformation?
    private var closed = false

    public init(endpoint: URL, headers: [String: String] = [:]) throws {
        wire = try HTTPWire(endpoint: endpoint, headers: headers)
    }

    public init(executable: URL, arguments: [String] = [], directory: URL? = nil, environment: [String: String] = [:]) throws {
        wire = try StdioWire(executable: executable, arguments: arguments, directory: directory, environment: environment)
    }

    public func connect() async throws -> ServerInformation {
        if let information { return information }
        let modernContext = WireContext(version: MCPVersion.modern)
        let stdio = await wire.isStdio
        do {
            let exchange = try await request("server/discover", context: modernContext, timeout: stdio ? .seconds(3) : .seconds(15))
            guard let versions = exchange.result?["supportedVersions"]?.array?.compactMap(\.string),
                  versions.contains(MCPVersion.modern) else { throw incompatible }
            context = modernContext
            return storeInformation(exchange)
        } catch {
            guard allowLegacy(error, stdio: stdio) else {
                if let code = (error as? MCPFailure)?.envelope?["error"]?["code"]?.integer, code == -32022 { throw incompatible }
                throw error
            }
        }
        let params: JSON = .object([
            "protocolVersion": .string(MCPVersion.legacy[0]),
            "clientInfo": MCPVersion.clientInfo,
            "capabilities": .object([:])
        ])
        let exchange = try await request("initialize", params: params, context: context, timeout: .seconds(20))
        guard let version = exchange.result?["protocolVersion"]?.string, MCPVersion.legacy.contains(version) else {
            throw incompatible
        }
        context.version = version
        try await wire.notify(rpcMessage("notifications/initialized"), context: context)
        try Task.checkCancellation()
        await wire.listening(context)
        return storeInformation(exchange)
    }

    private var incompatible: MCPFailure { .protocolError("Server und App unterstützen keine gemeinsame MCP-Protokollversion.") }

    private func allowLegacy(_ error: any Error, stdio: Bool) -> Bool {
        guard !Task.isCancelled, let failure = error as? MCPFailure else { return false }
        let code = failure.envelope?["error"]?["code"]?.integer
        if let code, (-32029 ... -32020).contains(code) { return false }
        switch failure {
        case .timeout: return stdio
        case .remote: return stdio || code == -32601
        case .http(let status, let body):
            return status == 400
                || ((status == 404 || status == 405) && body?["error"]?["code"]?.integer == nil)
        default: return false
        }
    }

    private func storeInformation(_ exchange: Exchange) -> ServerInformation {
        let info = ServerInformation(version: context.version ?? MCPVersion.modern, raw: exchange.response)
        information = info
        return info
    }

    public func catalog() async throws -> Catalog {
        guard let information else { throw MCPFailure.disconnected }
        let kinds = CatalogKind.allCases.filter { information.capabilities[$0.capability] != nil }
        return try await withThrowingTaskGroup(of: (CatalogKind, [CatalogItem], StudioMessage?).self) { group in
            for kind in kinds {
                group.addTask {
                    do { return (kind, try await self.list(kind), nil) }
                    catch is CancellationError { throw CancellationError() }
                    catch { return (kind, [], StudioMessage.error(error)) }
                }
            }
            var catalog = Catalog()
            for try await (kind, items, error) in group {
                catalog.items[kind] = items
                catalog.failures[kind] = error
            }
            return catalog
        }
    }

    private func list(_ kind: CatalogKind) async throws -> [CatalogItem] {
        var items: [CatalogItem] = []
        var cursor: String?
        var visited = Set<String>()
        var identifiers = Set<String>()
        repeat {
            guard visited.count < 1000 else { throw MCPFailure.protocolError("Der Katalog enthält mehr als 1000 Seiten.") }
            let params: JSON? = cursor.map { .object(["cursor": .string($0)]) }
            let exchange = try await request(kind.listMethod, params: params, context: context)
            guard let rows = exchange.result?[kind.rawValue]?.array else {
                throw MCPFailure.protocolError(StudioMessage("Die Antwort enthält keine gültige Liste für %@.", kind.rawValue))
            }
            for row in rows {
                guard let item = CatalogItem(kind: kind, raw: row) else {
                    throw MCPFailure.protocolError("Ein Katalogeintrag hat keinen gültigen Namen oder URI.")
                }
                if identifiers.insert(item.id).inserted { items.append(item) }
            }
            cursor = exchange.result?["nextCursor"]?.string
            if let cursor, !visited.insert(cursor).inserted {
                throw MCPFailure.protocolError("Der Server wiederholt einen Katalog-Cursor.")
            }
        } while cursor != nil
        return items
    }

    public func operation(for item: CatalogItem, arguments: [String: JSON], uri: String? = nil) throws -> JSON {
        let method: String
        let params: JSON
        switch item.kind {
        case .tools:
            method = "tools/call"
            params = .object(["name": .string(item.key), "arguments": .object(arguments)])
        case .prompts:
            guard arguments.values.allSatisfy({ $0.string != nil }) else {
                throw MCPFailure.configuration("Prompt-Argumente müssen Text sein.")
            }
            method = "prompts/get"
            params = .object(["name": .string(item.key), "arguments": .object(arguments)])
        case .resources, .resourceTemplates:
            let target = item.kind == .resources ? item.key : (uri ?? "")
            guard let scheme = URLComponents(string: target)?.scheme, !scheme.isEmpty,
                  !target.contains("{"), !target.contains("}") else {
                throw MCPFailure.configuration("Gib eine vollständige Ressourcen-URI ein.")
            }
            method = "resources/read"
            params = .object(["uri": .string(target)])
        }
        return makeRequest(method, params: params, context: context)
    }

    public func perform(_ message: JSON, for item: CatalogItem) async throws -> Exchange {
        guard information != nil, !closed else { throw MCPFailure.disconnected }
        var context = self.context
        context.inputSchema = item.inputSchema
        return try await exchange(message, context: context, timeout: .seconds(60))
    }

    private func makeRequest(_ method: String, params: JSON?, context: WireContext) -> JSON {
        var fields = params?.object ?? [:]
        if context.modern {
            fields["_meta"] = .object([
                "io.modelcontextprotocol/protocolVersion": .string(MCPVersion.modern),
                "io.modelcontextprotocol/clientInfo": MCPVersion.clientInfo,
                "io.modelcontextprotocol/clientCapabilities": .object([:])
            ])
        }
        return rpcMessage(method, id: .string(UUID().uuidString), params: fields.isEmpty ? nil : .object(fields))
    }

    private func request(_ method: String, params: JSON? = nil, context: WireContext,
                         timeout: Duration = .seconds(30)) async throws -> Exchange {
        try await exchange(makeRequest(method, params: params, context: context), context: context, timeout: timeout)
    }

    private func exchange(_ message: JSON, context: WireContext, timeout: Duration) async throws -> Exchange {
        guard !closed else { throw MCPFailure.disconnected }
        let reply: WireReply
        do {
            reply = try await wire.exchange(message, context: context, timeout: timeout)
        } catch let error as URLError {
            if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
            if error.code == .timedOut { throw MCPFailure.timeout }
            throw MCPFailure.network(StudioMessage("Netzwerkfehler: %@", error.localizedDescription))
        }
        try Task.checkCancellation()
        let raw = reply.json
        guard raw["jsonrpc"]?.string == "2.0", raw["id"] == message["id"],
              (raw["error"] != nil) != (raw["result"] != nil) else {
            throw MCPFailure.protocolError("Die JSON-RPC-Antwort passt nicht zur Anfrage.")
        }
        if raw["error"] != nil { throw MCPFailure.remote(raw) }
        if let session = reply.session, message["method"]?.string == "initialize" { self.context.session = session }
        return Exchange(request: message, response: raw)
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        await wire.close(context)
    }
}
