import Foundation
import Testing
@testable import MCPCore

struct RecordingParserTests {
    private func event(_ direction: String, _ text: String) throws -> Data {
        let object = ["time": "2026-01-01T00:00:00Z", "direction": direction,
                      "dataBase64": Data(text.utf8).base64EncodedString()]
        return try JSONSerialization.data(withJSONObject: object) + Data([10])
    }

    @Test func reconstructsSplitAndInterleavedMessages() throws {
        var parser = RecordingParser()
        let first = try event("client_to_server", "{\"method\":\"tools/")
        let second = try event("server_to_client", "{\"id\":1,\"result\":{}}\n")
        let third = try event("client_to_server", "list\"}\n{\"id\":2}\n")
        let all = first + second + third
        let middle = all.count / 2
        let messages = try parser.append(Data(all.prefix(middle))) + parser.append(Data(all.dropFirst(middle)))
        #expect(messages.count == 3)
        #expect(messages[0].direction == "server_to_client")
        #expect(messages[1].json?["method"] == .string("tools/list"))
        #expect(messages[2].json?["id"] == .integer(2))
    }

    @Test func rejectsInvalidCapture() throws {
        var parser = RecordingParser()
        let bad = try event("other", "hello")
        #expect(throws: MCPFailure.self) { try parser.append(bad) }
    }
}
