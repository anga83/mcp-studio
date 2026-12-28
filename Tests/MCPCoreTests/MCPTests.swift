import Foundation
import Testing
@testable import MCPCore

struct MCPTests {
    @Test(arguments: [MCPVersion.modern] + MCPVersion.legacy)
    func stdio(version: String) async throws {
        var directory = Bundle.module.bundleURL
        while directory.path != "/", !FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("MCPDemo").path) {
            directory = directory.deletingLastPathComponent()
        }
        let demo = directory.appendingPathComponent("MCPDemo")
        try #require(FileManager.default.isExecutableFile(atPath: demo.path), "SwiftPM did not build the MCPDemo fixture")
        let session = try MCPSession(executable: demo, arguments: ["--language=de"] + (version == MCPVersion.modern ? [] : [version]))
        do {
            try await exerciseDemo(session, version: version)
        } catch {
            await session.close()
            throw error
        }
        await session.close()
    }

    private func exerciseDemo(_ session: MCPSession, version: String) async throws {
        let info = try await session.connect()
        #expect(info.version == version)
        #expect(info.identity?["name"] == .string("Stadtarchiv"))
        let catalog = try await session.catalog()
        #expect(catalog.failures.isEmpty)
        let tools = try #require(catalog.items[.tools])
        #expect(tools.count == 3)
        let search = try #require(tools.first { $0.key == "search_exhibitions" })
        #expect(search.effect == .readOnly)
        let request = try await session.operation(for: search, arguments: ["query": .string("Fotografie")])
        let reply = try await session.perform(request, for: search)
        #expect(reply.payload["count"] == .integer(2))
        #expect(reply.payload["exhibitions"]?.csv?.contains("Lichtspuren") == true)

        let badRequest = try await session.operation(for: search, arguments: ["query": .string(""), "limit": .integer(0)])
        let badReply = try await session.perform(badRequest, for: search)
        #expect(badReply.result?["isError"]?.bool == true)

        let echo = try #require(tools.first { $0.key == "echo" })
        #expect(echo.effect == .unspecified)
        let echoRequest = try await session.operation(for: echo, arguments: ["visible": .bool(true)])
        let echoResult = try await session.perform(echoRequest, for: echo)
        #expect(echoResult.payload["visible"] == .bool(true))

        let reset = try #require(tools.first { $0.key == "reset_demo" })
        #expect(reset.effect == .destructive)
        let resetRequest = try await session.operation(for: reset, arguments: [:])
        let resetResult = try await session.perform(resetRequest, for: reset)
        #expect(resetResult.payload["previousSearches"] == .integer(1))

        let template = try #require(catalog.items[.resourceTemplates]?.first)
        let resource = try await session.operation(for: template, arguments: [:], uri: "archive://exhibitions/lichtspuren")
        let resourceResult = try await session.perform(resource, for: template)
        #expect(resourceResult.payload.array?.first?["text"]?.string?.contains("Lichtspuren") == true)

        let prompt = try #require(catalog.items[.prompts]?.first)
        let promptRequest = try await session.operation(for: prompt, arguments: ["title": .string("Lichtspuren")])
        let promptResult = try await session.perform(promptRequest, for: prompt)
        #expect(promptResult.payload.array?.first?["content"]?["text"]?.string?.contains("Lichtspuren") == true)
    }

    @Test(arguments: ["modern", "legacy", "legacy-json-rpc-error"])
    func http(era: String) async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let endpoint = try #require(URL(string: "http://127.0.0.1:\(fixture.port)/\(era)"))
        let session = try MCPSession(endpoint: endpoint, headers: ["Authorization": "Bearer fixture", "X-Key": "fixture-key"])
        do {
            try await exerciseHTTP(session, era: era)
        } catch {
            await session.close()
            throw error
        }
        await session.close()
    }

    @Test(arguments: ["modern", "legacy"])
    func recordingHTTPProxy(era: String) async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let target = try #require(URL(string: "http://127.0.0.1:\(fixture.port)/\(era)"))
        let capture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: capture) }
        let proxy = try RecordingHTTPProxy(endpoint: target,
            headers: ["Authorization": "Bearer fixture", "X-Key": "fixture-key"], capture: capture)
        defer { proxy.stop() }
        let address = try await proxy.start()
        let session = try MCPSession(endpoint: address)
        do { try await exerciseHTTP(session, era: era) }
        catch { await session.close(); throw error }
        await session.close()
        var parser = RecordingParser()
        let messages = try parser.append(Data(contentsOf: capture))
        #expect(messages.contains { $0.direction == "client_to_server" && $0.json?["method"] == .string("tools/call") })
        #expect(messages.contains { $0.direction == "server_to_client" && $0.json?["method"] == .string("notifications/progress") })
        #expect(messages.contains { $0.direction == "server_to_client" && $0.json?["result"] != nil })
        let raw = try String(contentsOf: capture, encoding: .utf8)
        #expect(!raw.contains("Bearer fixture"))
        var malicious = URLRequest(url: address)
        malicious.setValue("https://example.com", forHTTPHeaderField: "Origin")
        let (_, blocked) = try await URLSession.shared.data(for: malicious)
        #expect((blocked as? HTTPURLResponse)?.statusCode == 400)
        var unauthorized = URLRequest(url: address)
        unauthorized.setValue("Bearer wrong", forHTTPHeaderField: "Authorization")
        let (_, authResponse) = try await URLSession.shared.data(for: unauthorized)
        #expect((authResponse as? HTTPURLResponse)?.statusCode == 401)
        let wrong = address.deletingLastPathComponent().appendingPathComponent("wrong")
        let (_, rejected) = try await URLSession.shared.data(from: wrong)
        #expect((rejected as? HTTPURLResponse)?.statusCode == 400)
    }

    @Test func recordingHTTPStreamsWithoutBuffering() async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let target = try #require(URL(string: "http://127.0.0.1:\(fixture.port)/stream"))
        let capture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: capture) }
        let proxy = try RecordingHTTPProxy(endpoint: target,
            headers: ["Authorization": "Bearer fixture", "X-Key": "fixture-key"], capture: capture)
        defer { proxy.stop() }
        let address = try await proxy.start()
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\"}".utf8)
        let start = Date()
        let (bytes, _) = try await URLSession.shared.bytes(for: request)
        var firstEvent = Data()
        for try await byte in bytes {
            firstEvent.append(byte)
            if firstEvent.suffix(2) == Data([10, 10]) { break }
        }
        #expect(Date().timeIntervalSince(start) < 1.2)
        #expect(String(decoding: firstEvent, as: UTF8.self).contains("notifications/progress"))
        bytes.task.cancel()
    }

    @Test func recordingHTTPAcceptsChunkedRequests() async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let target = try #require(URL(string: "http://127.0.0.1:\(fixture.port)/stream"))
        let capture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: capture) }
        let proxy = try RecordingHTTPProxy(endpoint: target,
            headers: ["Authorization": "Bearer fixture", "X-Key": "fixture-key"], capture: capture)
        defer { proxy.stop() }
        let address = try await proxy.start()
        let script = """
        import socket, sys
        port, path = int(sys.argv[1]), sys.argv[2]
        s = socket.create_connection(('127.0.0.1', port), timeout=5)
        s.sendall((f'POST {path} HTTP/1.1\\r\\nHost: 127.0.0.1:{port}\\r\\nTransfer-Encoding: chunked\\r\\nContent-Type: application/json\\r\\n\\r\\n').encode())
        for part in (b'{"jsonrpc":', b'"2.0","id":1}',):
            s.sendall(f'{len(part):x}\\r\\n'.encode() + part + b'\\r\\n')
        s.sendall(b'0\\r\\n\\r\\n')
        out = b''
        while True:
            data = s.recv(4096)
            if not data: break
            out += data
        sys.stdout.buffer.write(out)
        """
        let child = Process()
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", script, String(try #require(address.port)), address.path]
        child.standardOutput = output
        try child.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        #expect(child.terminationStatus == 0)
        #expect(String(decoding: data, as: UTF8.self).contains("HTTP/1.1 200"))
        var parser = RecordingParser()
        let recorded = try parser.append(Data(contentsOf: capture))
        #expect(recorded.contains { $0.direction == "client_to_server" && $0.json?["id"] == .integer(1) })
    }

    private func exerciseHTTP(_ session: MCPSession, era: String) async throws {
        let information = try await session.connect()
        #expect(information.version == (era == "modern" ? MCPVersion.modern : MCPVersion.legacy[0]))
        let catalog = try await session.catalog()
        #expect(catalog.failures[.resources]?.resolved(in: .english).contains("Fixture resource catalog failure") == true)
        let item = try #require(catalog.items[.tools]?.first)
        let request = try await session.operation(for: item, arguments: ["nested": .object(["label": .string("Köln")])])
        let answer = try await session.perform(request, for: item)
        #expect(answer.payload["label"] == .string("Köln"))
        let slow = try #require(catalog.items[.tools]?.last)
        let slowRequest = try await session.operation(for: slow, arguments: [:])
        let task = Task { try await session.perform(slowRequest, for: slow) }
        try await Task.sleep(for: .milliseconds(80))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let after = try await session.perform(request, for: item)
        #expect(after.payload["label"] == .string("Köln"))
    }

    @Test
    func authenticationError() async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let endpoint = try #require(URL(string: "http://localhost:\(fixture.port)/modern"))
        let session = try MCPSession(endpoint: endpoint)
        do {
            _ = try await session.connect()
            Issue.record("Missing authentication was accepted")
        } catch let MCPFailure.http(code, _) {
            #expect(code == 401)
        }
        await session.close()
    }

    @Test
    func eventParsingAndCSV() throws {
        var parser = SSEParser()
        let events = try "\u{FEFF}: hello\rid: start\rdata: first\rdata: second\r\r".utf8.compactMap { try parser.push($0) }
        #expect(events.count == 1)
        #expect(events.first?.id == "start")
        #expect(events.first?.data == Data("first\nsecond".utf8))
        let rows = try JSON.parse("""
        [{"b":"a,b","x":"=1+1"},{"b":null,"x":-3}]
        """)
        #expect(rows.csv == "\"b\",\"x\"\r\n\"a,b\",\"'=1+1\"\r\n\"\",\"-3\"\r\n")
    }

    @Test(arguments: [
        "http://archive.example.test:8080/mcp",
        "http://100.64.0.10:8080/mcp",
        "http://[fd7a:115c:a1e0::10]:8080/mcp",
        "https://archive.example.test/mcp"
    ])
    func acceptsRemoteHTTPEndpoints(address: String) throws {
        let url = try #require(URL(string: address))
        _ = try MCPSession(endpoint: url)
    }

    @Test(arguments: ["ftp://host/mcp", "/mcp", "http://user:pass@host/mcp", "http://host/mcp#fragment"])
    func rejectsInvalidHTTPEndpoints(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(throws: MCPFailure.self) { try MCPSession(endpoint: url) }
    }

    @Test
    func localizationAndSystemFallback() {
        #expect(StudioLanguage.system(preferredLanguages: ["fr-CA", "de-CH", "en-US"]) == .german)
        #expect(StudioLanguage.system(preferredLanguages: ["en-GB", "de-DE"]) == .english)
        #expect(StudioLanguage.system(preferredLanguages: ["fr-FR"]) == .english)
        #expect(StudioLanguage.english("Sitzungsverlauf") == "Session history")
        #expect(StudioLanguage.german("Sitzungsverlauf") == "Sitzungsverlauf")
        #expect(MCPFailure.http(401, nil).message.resolved(in: .english) == "HTTP 401 – Authentication failed. Check the token and headers.")
        #expect(StudioLanguage.english("%lld Einträge", 3) == "3 entries")
    }
}

private struct Fixture {
    let process: Process
    let port: Int

    init() throws {
        let script = try #require(Bundle.module.url(forResource: "http_server", withExtension: "py", subdirectory: "Fixtures"))
        let child = Process()
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = [script.path]
        child.standardOutput = output
        try child.run()
        let data = output.fileHandleForReading.availableData
        guard let port = Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            if child.isRunning { child.terminate() }
            throw MCPFailure.network("Test-HTTP-Server konnte nicht starten.")
        }
        self.port = port
        process = child
    }

    func stop() {
        if process.isRunning { process.terminate(); process.waitUntilExit() }
    }
}
