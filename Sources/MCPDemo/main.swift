import Foundation
import MCPCore

let arguments = CommandLine.arguments.dropFirst()
let legacyVersion = arguments.first { MCPVersion.legacy.contains($0) }
let t = arguments.first { $0.hasPrefix("--language=") }
    .flatMap { StudioLanguage(rawValue: String($0.dropFirst("--language=".count))) } ?? .system()
let modern = legacyVersion == nil
let version = legacyVersion ?? MCPVersion.modern
let capabilities: JSON = .object(["tools": .object([:]), "resources": .object([:]), "prompts": .object([:])])
let identity: JSON = .object(["name": .string(t("Stadtarchiv")), "version": .string("1.1.0")])
let instructions: JSON = .string(t("Dieses Stadtarchiv enthält fiktive Ausstellungen. Suche nach Fotografie, öffne einen Katalogeintrag oder lade einen Prompt als Beispiel."))

func json(_ text: String) -> JSON {
    func localize(_ value: JSON) -> JSON {
        switch value {
        case .string(let key): .string(t(key))
        case .object(let fields): .object(fields.mapValues(localize))
        case .array(let entries): .array(entries.map(localize))
        default: value
        }
    }
    return localize(try! JSON.parse(text))
}

let search = json("""
{
  "name": "search_exhibitions",
  "title": "Ausstellungen suchen",
  "description": "Durchsucht das fiktive Stadtarchiv nach Titel, Jahr, Ort und Thema. Lass den Suchbegriff leer, um alle Ausstellungen zu sehen.",
  "annotations": {"readOnlyHint": true, "openWorldHint": false},
  "inputSchema": {
    "type": "object",
    "properties": {
      "query": {"type": "string", "title": "Suchbegriff", "description": "Zum Beispiel Fotografie oder 2024."},
      "limit": {"type": "integer", "title": "Maximale Treffer", "minimum": 1, "maximum": 10, "default": 3},
      "sort": {"type": "string", "title": "Sortierung", "enum": ["neueste", "älteste"]}
    },
    "required": ["query"]
  },
  "outputSchema": {
    "type": "object",
    "properties": {
      "exhibitions": {"type": "array", "items": {"type": "object"}},
      "count": {"type": "integer"}
    },
    "required": ["exhibitions", "count"]
  }
}
""")

let echo = json("""
{
  "name": "echo",
  "title": "Daten spiegeln",
  "description": "Gibt ein beliebiges JSON-Objekt zurück. Gut geeignet, um die Baumansicht mit verschachtelten Daten auszuprobieren.",
  "inputSchema": {"type": "object", "additionalProperties": true}
}
""")

let reset = json("""
{
  "name": "reset_demo",
  "title": "Demo-Zähler zurücksetzen",
  "description": "Setzt den Suchzähler im laufenden Demo-Prozess auf null.",
  "annotations": {"readOnlyHint": false, "destructiveHint": true},
  "inputSchema": {"type": "object", "properties": {}}
}
""")

let exhibitions = json("""
[
  {"id":"lichtspuren","titel":"Lichtspuren","jahr":2025,"ort":"Nordhalle","thema":"Fotografie"},
  {"id":"stadt-am-fluss","titel":"Stadt am Fluss","jahr":2024,"ort":"Altes Pumpwerk","thema":"Stadtgeschichte"},
  {"id":"nachtlinien","titel":"Nachtlinien","jahr":2023,"ort":"Nordhalle","thema":"Fotografie"}
]
""").array ?? []

func send(_ message: JSON) {
    var frame = Data(message.text(pretty: false).utf8)
    frame.append(10)
    FileHandle.standardOutput.write(frame)
}

func textContent(_ text: String) -> JSON { .object(["type": .string("text"), "text": .string(text)]) }
func toolResult(_ data: JSON) -> JSON {
    .object(["content": .array([textContent(data.text())]), "structuredContent": data])
}
func toolError(_ text: String) -> JSON {
    .object(["content": .array([textContent(text)]), "isError": .bool(true)])
}

var searches = 0

while let line = readLine(), let message = try? JSON.parse(line) {
    guard let id = message["id"], let method = message["method"]?.string else { continue }
    let params = message["params"] ?? .object([:])
    let result: JSON?
    switch method {
    case "server/discover" where modern:
        result = .object([
            "resultType": .string("complete"), "supportedVersions": .array([.string(version)]),
            "capabilities": capabilities, "instructions": instructions,
            "ttlMs": .integer(0), "cacheScope": .string("private"),
            "_meta": .object(["io.modelcontextprotocol/serverInfo": identity])
        ])
    case "initialize" where !modern:
        result = .object(["protocolVersion": .string(version), "serverInfo": identity, "capabilities": capabilities, "instructions": instructions])
    case "ping":
        result = .object([:])
    case "tools/list":
        if params["cursor"]?.string == "next" { result = .object(["tools": .array([echo, reset])]) }
        else { result = .object(["tools": .array([search]), "nextCursor": .string("next")]) }
    case "resources/list":
        result = json("""
        {"resources":[{"name":"Über das Archiv","uri":"archive://information","description":"Ein kurzer Überblick über das Stadtarchiv.","mimeType":"text/plain"}]}
        """)
    case "resources/templates/list":
        result = json("""
        {"resourceTemplates":[{"name":"Ausstellung öffnen","uriTemplate":"archive://exhibitions/{id}","description":"Lade einen Datensatz über eine ID aus der Suche, etwa lichtspuren.","mimeType":"application/json"}]}
        """)
    case "prompts/list":
        result = json("""
        {"prompts":[{"name":"describe_exhibition","title":"Ausstellung vorstellen","description":"Erstellt einen Beispiel-Prompt für einen kurzen Ausstellungstext.","arguments":[{"name":"title","description":"Titel der Ausstellung","required":true}]}]}
        """)
    case "prompts/get" where params["name"]?.string == "describe_exhibition":
        let title = params["arguments"]?["title"]?.string ?? t("Lichtspuren")
        result = .object(["messages": .array([.object(["role": .string("user"), "content": textContent(t("Schreibe einen kurzen Einführungstext für die Ausstellung „%@“.", title))])])])
    case "resources/read":
        let uri = params["uri"]?.string ?? ""
        if uri == "archive://information" {
            result = .object(["contents": .array([.object(["uri": .string(uri), "mimeType": .string("text/plain"), "text": instructions])])])
        } else if let exhibition = exhibitions.first(where: { "archive://exhibitions/" + ($0["id"]?.string ?? "") == uri }) {
            result = .object(["contents": .array([.object(["uri": .string(uri), "mimeType": .string("application/json"), "text": .string(exhibition.text())])])])
        } else { result = nil }
    case "tools/call":
        let args = params["arguments"] ?? .object([:])
        switch params["name"]?.string {
        case "search_exhibitions":
            if let query = args["query"]?.string {
                let limit = args["limit"]?.integer ?? 3
                guard (1...10).contains(limit) else {
                    send(.object(["jsonrpc": .string("2.0"), "id": id, "result": toolError(t("Die Trefferzahl muss zwischen 1 und 10 liegen."))]))
                    continue
                }
                searches += 1
                let ordered = ["älteste", "oldest"].contains(args["sort"]?.string ?? "") ? Array(exhibitions.reversed()) : exhibitions
                let rows = Array(ordered.filter { item in
                    query.isEmpty || item.object?.values.contains {
                        ($0.string ?? $0.text(pretty: false)).localizedCaseInsensitiveContains(query)
                    } == true
                }.prefix(Int(limit)))
                result = toolResult(.object(["exhibitions": .array(rows), "count": .integer(Int64(rows.count))]))
            } else { result = toolError(t("Der Suchbegriff muss Text sein.")) }
        case "echo": result = toolResult(args)
        case "reset_demo":
            let previous = searches
            searches = 0
            result = toolResult(.object(["previousSearches": .integer(Int64(previous)), "searches": .integer(0)]))
        default: result = nil
        }
    default: result = nil
    }
    var reply: [String: JSON] = ["jsonrpc": .string("2.0"), "id": id]
    if var fields = result?.object {
        if modern, fields["resultType"] == nil { fields["resultType"] = .string("complete") }
        reply["result"] = .object(fields)
    } else {
        reply["error"] = .object(["code": .integer(-32601), "message": .string(t("Methode oder Eintrag nicht gefunden"))])
    }
    send(.object(reply))
}
