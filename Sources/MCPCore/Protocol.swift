import Foundation

public enum MCPFailure: LocalizedError, Sendable {
    case configuration(StudioMessage)
    case network(StudioMessage)
    case http(Int, JSON?)
    case protocolError(StudioMessage)
    case remote(JSON)
    case timeout
    case disconnected
    case expired

    public var envelope: JSON? {
        switch self {
        case .http(_, let value): value
        case .remote(let value): value
        default: nil
        }
    }

    public var kind: String {
        switch self {
        case .configuration: "Konfiguration"
        case .network, .http, .timeout, .disconnected, .expired: "Verbindung"
        case .protocolError, .remote: "MCP-Protokoll"
        }
    }

    public var errorDescription: String? { message.resolved(in: .system()) }

    public var message: StudioMessage {
        switch self {
        case .configuration(let message), .network(let message), .protocolError(let message): message
        case .http(let code, let body):
            switch code {
            case 401, 403: StudioMessage("HTTP %@ – Anmeldung abgelehnt. Prüfe Token und Header.", String(code))
            case 300..<400: StudioMessage("HTTP %@ – Verwende die endgültige Endpunkt-URL.", String(code))
            case 405: "HTTP 405 – Die HTTP-Methode wurde abgelehnt. Prüfe den vollständigen MCP-Endpunkt."
            default: StudioMessage("HTTP %@", String(code) + (body?["error"]?["message"]?.string.map { " – " + $0 } ?? ""))
            }
        case .remote(let response):
            if let code = response["error"]?["code"]?.text(pretty: false),
               let message = response["error"]?["message"]?.string {
                StudioMessage("JSON-RPC %@ – %@", code, message)
            } else {
                "Unbekannter JSON-RPC-Fehler."
            }
        case .timeout: "Zeitlimit erreicht. Der Server hat keine vollständige Antwort gesendet."
        case .disconnected: "Die Verbindung wurde geschlossen."
        case .expired: "Die MCP-Sitzung ist abgelaufen. Verbinde den Server erneut."
        }
    }
}

public enum MCPVersion {
    public static let modern = "2026-07-28"
    public static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26"]
    public static let clientInfo: JSON = .object(["name": .string("MCP Studio"), "version": .string("1.2.0")])
}

public enum CatalogKind: String, CaseIterable, Identifiable, Sendable {
    case tools, resources, resourceTemplates, prompts
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .tools: "Tools"
        case .resources: "Ressourcen"
        case .resourceTemplates: "Ressourcenvorlagen"
        case .prompts: "Prompts"
        }
    }
    public var icon: String {
        switch self {
        case .tools: "wrench.and.screwdriver"
        case .resources: "doc.text"
        case .resourceTemplates: "doc.badge.gearshape"
        case .prompts: "text.bubble"
        }
    }
    public var capability: String { self == .resourceTemplates ? "resources" : rawValue }
    public var listMethod: String { self == .resourceTemplates ? "resources/templates/list" : rawValue + "/list" }
    public var identifierField: String {
        switch self {
        case .tools, .prompts: "name"
        case .resources: "uri"
        case .resourceTemplates: "uriTemplate"
        }
    }
}

public struct CatalogItem: Identifiable, Equatable, Sendable {
    public let kind: CatalogKind
    public let key: String
    public let raw: JSON
    public var id: String { kind.rawValue + ":" + key }
    public var title: String {
        raw["title"]?.string ?? raw["annotations"]?["title"]?.string ?? raw["name"]?.string ?? key
    }
    public var description: String? { raw["description"]?.string }
    public var inputSchema: JSON? { raw["inputSchema"] }
    public var outputSchema: JSON? { raw["outputSchema"] }
    public var effect: Effect? {
        guard kind == .tools else { return nil }
        let annotations = raw["annotations"]
        if annotations?["readOnlyHint"]?.bool == true { return .readOnly }
        if annotations?["destructiveHint"]?.bool == true { return .destructive }
        if annotations?["readOnlyHint"]?.bool == false || annotations?["destructiveHint"]?.bool == false { return .write }
        return .unspecified
    }

    public enum Effect: String, Sendable {
        case readOnly = "Nur lesend"
        case write = "Kann Änderungen vornehmen"
        case destructive = "Potenziell destruktiv"
        case unspecified = "Nicht angegeben"
    }

    public init?(kind: CatalogKind, raw: JSON) {
        guard let key = raw[kind.identifierField]?.string, !key.isEmpty else { return nil }
        self.kind = kind
        self.key = key
        self.raw = raw
    }
}

public struct ServerInformation: Sendable {
    public let version: String
    public let raw: JSON
    public var result: JSON { raw["result"] ?? .null }
    public var capabilities: JSON { result["capabilities"] ?? .object([:]) }
    public var identity: JSON? { result["serverInfo"] ?? result["_meta"]?["io.modelcontextprotocol/serverInfo"] }
}

public struct Catalog: Sendable {
    public var items: [CatalogKind: [CatalogItem]] = [:]
    public var failures: [CatalogKind: StudioMessage] = [:]
    public init() {}
}

public struct Exchange: Sendable {
    public let request: JSON
    public let response: JSON
    public var result: JSON? { response["result"] }
    public var payload: JSON {
        guard let result else { return response["error"] ?? response }
        return result["structuredContent"] ?? result["contents"] ?? result["messages"] ?? result["content"] ?? result
    }
}

struct WireContext: Sendable {
    var version: String?
    var session: String?
    var inputSchema: JSON?
    var modern: Bool { version == MCPVersion.modern }
}

protocol Wire: Actor {
    var isStdio: Bool { get }
    func exchange(_ message: JSON, context: WireContext, timeout: Duration) async throws -> WireReply
    func notify(_ message: JSON, context: WireContext) async throws
    func listening(_ context: WireContext) async
    func close(_ context: WireContext) async
}

extension Wire {
    func listening(_ context: WireContext) async {}
}

struct WireReply: Sendable {
    let json: JSON
    var session: String? = nil
}

func rpcMessage(_ method: String, id: JSON? = nil, params: JSON? = nil) -> JSON {
    var fields: [String: JSON] = ["jsonrpc": .string("2.0"), "method": .string(method)]
    fields["id"] = id
    fields["params"] = params
    return .object(fields)
}

func answerToServerRequest(_ message: JSON) -> JSON? {
    guard message["jsonrpc"]?.string == "2.0", let id = message["id"], let method = message["method"]?.string else { return nil }
    var reply: [String: JSON] = ["jsonrpc": .string("2.0"), "id": id]
    if method == "ping" {
        reply["result"] = .object([:])
    } else {
        reply["error"] = .object(["code": .integer(-32601), "message": .string("Client capability not supported")])
    }
    return .object(reply)
}

func within<T: Sendable>(_ duration: Duration, operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await Task.sleep(for: duration)
            throw MCPFailure.timeout
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw MCPFailure.disconnected }
        return result
    }
}
