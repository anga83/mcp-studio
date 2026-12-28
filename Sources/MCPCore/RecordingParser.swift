import Foundation

/// Incrementally reconstructs newline-delimited stdio messages from recorder chunks.
public struct RecordingParser {
    public struct Message: Identifiable, Sendable {
        public let id = UUID()
        public let direction: String
        public let time: String
        public let text: String
        public let json: JSON?
    }

    private struct Event: Decodable {
        let time: String
        let direction: String
        let dataBase64: String
    }

    private var input = Data()
    private var streams: [String: Data] = [:]
    private let limit = 32 * 1024 * 1024
    public init() {}

    public mutating func append(_ bytes: Data) throws -> [Message] {
        input.append(bytes)
        var result: [Message] = []
        while let end = input.firstIndex(of: 10) {
            let line = Data(input[..<end])
            input.removeSubrange(...end)
            if line.isEmpty { continue }
            let event = try JSONDecoder().decode(Event.self, from: line)
            guard ["client_to_server", "server_to_client"].contains(event.direction),
                  let bytes = Data(base64Encoded: event.dataBase64) else {
                throw MCPFailure.protocolError("Die Aufzeichnung enthält einen ungültigen Datenblock.")
            }
            streams[event.direction, default: Data()].append(bytes)
            while let boundary = streams[event.direction]?.firstIndex(of: 10) {
                guard var stream = streams[event.direction] else { break }
                var message = Data(stream[..<boundary])
                stream.removeSubrange(...boundary)
                streams[event.direction] = stream
                if message.last == 13 { message.removeLast() }
                guard !message.isEmpty else { continue }
                guard message.count <= limit else {
                    throw MCPFailure.protocolError("Eine aufgezeichnete Nachricht überschreitet 32 MB.")
                }
                let json = try? JSON.parse(message)
                result.append(Message(direction: event.direction, time: event.time,
                                      text: json?.text() ?? String(decoding: message, as: UTF8.self), json: json))
            }
            guard (streams[event.direction]?.count ?? 0) <= limit else {
                throw MCPFailure.protocolError("Eine aufgezeichnete Nachricht überschreitet 32 MB.")
            }
        }
        guard input.count <= limit else { throw MCPFailure.protocolError("Ein Aufzeichnungsblock überschreitet 32 MB.") }
        return result
    }
}
