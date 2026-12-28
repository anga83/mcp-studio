import Foundation
import Network
import Darwin

/// Loopback-only, one-endpoint reverse proxy for Streamable HTTP recordings.
public final class RecordingHTTPProxy: @unchecked Sendable {
    private let listener: NWListener
    private let endpoint: URL
    private let token = UUID().uuidString + UUID().uuidString
    private let headers: [String: String]
    private let sink: HTTPRecordingSink
    private let queue = DispatchQueue(label: "MCPStudio.recording.http")
    private let lock = NSLock()
    private var connections: [UUID: HTTPProxyConnection] = [:]
    public var recordingError: String? { sink.error }

    public init(endpoint: URL, headers: [String: String], capture: URL) throws {
        guard let scheme = endpoint.scheme?.lowercased(), ["http", "https"].contains(scheme),
              endpoint.host != nil, endpoint.user == nil, endpoint.password == nil, endpoint.fragment == nil else {
            throw MCPFailure.configuration("Gib eine vollständige HTTP- oder HTTPS-Endpunkt-URL ohne eingebettete Zugangsdaten oder Fragment ein.")
        }
        let reserved = Set(["host", "connection", "content-length", "transfer-encoding", "accept-encoding", "proxy-authorization"])
        guard headers.allSatisfy({ HTTPWire.isHeaderName($0.key) && !reserved.contains($0.key.lowercased()) &&
            $0.value.utf8.allSatisfy { $0 == 9 || (32...126).contains($0) } }) else {
            throw MCPFailure.configuration("Ein HTTP-Header ist ungültig oder für den Proxy reserviert.")
        }
        self.endpoint = endpoint
        self.headers = headers
        self.sink = try HTTPRecordingSink(url: capture)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: parameters)
    }

    public func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let state = StartOnce(continuation)
            listener.stateUpdateHandler = { [weak self] value in
                guard let self else { return }
                switch value {
                case .ready:
                    guard let port = self.listener.port else { state.fail(MCPFailure.network("Der Proxy-Port konnte nicht ermittelt werden.")); return }
                    state.ready(URL(string: "http://127.0.0.1:\(port.rawValue)/\(self.token)")!)
                case .failed(let error): state.fail(error)
                case .cancelled: state.fail(CancellationError())
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        let client = HTTPProxyConnection(connection: connection, endpoint: endpoint, token: token,
                                         headers: headers, sink: sink, queue: queue) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.connections.removeValue(forKey: id); self.lock.unlock()
        }
        lock.lock(); connections[id] = client; lock.unlock()
        client.start()
    }

    public func stop() {
        listener.cancel()
        lock.lock(); let clients = Array(connections.values); connections.removeAll(); lock.unlock()
        clients.forEach { $0.stop() }
    }
    deinit { stop() }
}

private final class StartOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, any Error>?
    init(_ continuation: CheckedContinuation<URL, any Error>) { self.continuation = continuation }
    func ready(_ value: URL) { lock.lock(); let c = continuation; continuation = nil; lock.unlock(); c?.resume(returning: value) }
    func fail(_ error: any Error) { lock.lock(); let c = continuation; continuation = nil; lock.unlock(); c?.resume(throwing: error) }
}

private final class HTTPRecordingSink: @unchecked Sendable {
    private let file: FileHandle
    private let lock = NSLock()
    private var failure: String?
    var error: String? { lock.lock(); defer { lock.unlock() }; return failure }
    func fail(_ message: String) { lock.lock(); if failure == nil { failure = message }; lock.unlock() }
    init(url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    func message(_ data: Data, direction: String) {
        guard !data.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        guard failure == nil else { return }
        let normalized = ((try? JSON.parse(data)).flatMap { try? $0.data() } ?? data) + Data([10])
        for start in stride(from: 0, to: normalized.count, by: 16 * 1024) {
            let chunk = normalized.subdata(in: start..<min(start + 16 * 1024, normalized.count))
            let event = ["time": ISO8601DateFormatter().string(from: Date()), "direction": direction,
                         "dataBase64": chunk.base64EncodedString()]
            guard var line = try? JSONSerialization.data(withJSONObject: event) else { continue }
            line.append(10)
            do { try file.write(contentsOf: line) }
            catch { failure = error.localizedDescription; break }
        }
    }
}

private final class HTTPProxyConnection: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let connection: NWConnection
    private let endpoint: URL
    private let token: String
    private let injected: [String: String]
    private let sink: HTTPRecordingSink
    private let queue: DispatchQueue
    private let done: @Sendable () -> Void
    private var input = Data()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var responseStarted = false
    private var responseType = ""
    private var responseHasNoBody = false
    private var responseData = Data()
    private var sse = SSEParser()
    private var finished = false
    private let forbidden = Set(["host", "connection", "content-length", "transfer-encoding", "accept-encoding", "proxy-authorization", "proxy-connection", "keep-alive", "te", "trailer", "upgrade"])
    private let maxBody = 32 * 1024 * 1024

    init(connection: NWConnection, endpoint: URL, token: String, headers: [String: String], sink: HTTPRecordingSink,
         queue: DispatchQueue, done: @escaping @Sendable () -> Void) {
        self.connection = connection; self.endpoint = endpoint; self.token = token; self.injected = headers
        self.sink = sink; self.queue = queue; self.done = done
    }
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state { case .failed, .cancelled: self?.stop(); default: break }
        }
        connection.start(queue: queue)
        receive()
    }
    func stop() {
        queue.async { [self] in
            guard !finished else { return }; finished = true
            task?.cancel(); session?.invalidateAndCancel(); connection.cancel(); done()
        }
    }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self, !self.finished else { return }
            if let data { self.input.append(data) }
            if self.input.count > self.maxBody + 65536 { self.reject(413); return }
            do {
                if let request = try self.parse() { self.forward(request); return }
            } catch { self.reject(400); return }
            if complete || error != nil { self.stop() } else { self.receive() }
        }
    }
    private struct Request { let method: String; let headers: [String: String]; let body: Data }
    private func parse() throws -> Request? {
        guard let end = input.range(of: Data("\r\n\r\n".utf8)) else {
            if input.count > 65536 { throw MCPFailure.protocolError("HTTP headers too large") }; return nil
        }
        guard end.lowerBound <= 65536,
              let head = String(data: input[..<end.lowerBound], encoding: .utf8) else { throw MCPFailure.protocolError("Invalid HTTP header") }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ", omittingEmptySubsequences: true)
        guard first.count == 3, ["GET", "POST", "DELETE"].contains(String(first[0])), first[1] == "/\(token)", first[2] == "HTTP/1.1" else {
            throw MCPFailure.protocolError("Invalid HTTP request")
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw MCPFailure.protocolError("Invalid HTTP header") }
            let name = String(line[..<colon]).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard HTTPWire.isHeaderName(name), headers[name] == nil, !value.contains("\r"), !value.contains("\n") else {
                throw MCPFailure.protocolError("Invalid or repeated HTTP header")
            }
            headers[name] = value
        }
        // Browsers cannot use this endpoint: it has no CORS use case, and
        // rejecting Origin prevents cross-site requests to loopback services.
        guard headers["origin"] == nil,
              let host = headers["host"], let port = connection.currentPath?.localEndpoint?.portValue,
              host == "127.0.0.1:\(port)" else { throw MCPFailure.protocolError("Invalid HTTP origin or host") }
        if let encoding = headers["transfer-encoding"] {
            guard encoding.lowercased() == "chunked", headers["content-length"] == nil else {
                throw MCPFailure.protocolError("Invalid HTTP transfer encoding")
            }
            guard let body = try decodeChunks(start: end.upperBound) else { return nil }
            return Request(method: String(first[0]), headers: headers, body: body)
        }
        let length: Int
        if let value = headers["content-length"] {
            guard let number = Int(value), number >= 0, number <= maxBody else { throw MCPFailure.protocolError("Invalid HTTP length") }
            length = number
        } else { length = 0 }
        let start = end.upperBound
        guard input.count - start >= length else { return nil }
        return Request(method: String(first[0]), headers: headers, body: Data(input[start..<(start + length)]))
    }
    private func decodeChunks(start: Int) throws -> Data? {
        var index = start
        var decoded = Data()
        let delimiter = Data("\r\n".utf8)
        while true {
            guard index < input.count, let lineEnd = input.range(of: delimiter, in: index..<input.count) else { return nil }
            guard lineEnd.lowerBound - index <= 128,
                  let line = String(data: input[index..<lineEnd.lowerBound], encoding: .ascii),
                  let sizeText = line.split(separator: ";", maxSplits: 1).first,
                  let size = Int(sizeText, radix: 16), size >= 0,
                  size <= maxBody - decoded.count else { throw MCPFailure.protocolError("Invalid HTTP chunk") }
            index = lineEnd.upperBound
            if size == 0 {
                // Trailers are ignored, but their complete framing is required.
                if input.count >= index + 2, input[index..<(index + 2)] == delimiter { return decoded }
                guard input.range(of: Data("\r\n\r\n".utf8), in: index..<input.count) != nil else { return nil }
                return decoded
            }
            guard input.count - index >= size + 2 else { return nil }
            decoded.append(input[index..<(index + size)])
            index += size
            guard input[index..<(index + 2)] == delimiter else { throw MCPFailure.protocolError("Invalid HTTP chunk") }
            index += 2
        }
    }
    private func forward(_ request: Request) {
        if !request.body.isEmpty { sink.message(request.body, direction: "client_to_server") }
        var upstream = URLRequest(url: endpoint)
        upstream.httpMethod = request.method
        if !request.body.isEmpty { upstream.httpBody = request.body }
        for (name, value) in request.headers where !forbidden.contains(name) { upstream.setValue(value, forHTTPHeaderField: name) }
        for (name, value) in injected where request.headers[name.lowercased()] == nil { upstream.setValue(value, forHTTPHeaderField: name) }
        upstream.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 86400
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        self.session = session
        let task = session.dataTask(with: upstream)
        self.task = task
        task.resume()
    }
    private func reject(_ status: Int) {
        let response = "HTTP/1.1 \(status) Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in self?.stop() })
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
        responseHasNoBody = (100..<200).contains(http.statusCode) || http.statusCode == 204 || http.statusCode == 304
        responseType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        var head = "HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))\r\n"
        let excluded = forbidden.union(["content-encoding"])
        for (key, value) in http.allHeaderFields {
            let name = String(describing: key), val = String(describing: value)
            if !excluded.contains(name.lowercased()), !name.contains("\r"), !name.contains("\n"), !val.contains("\r"), !val.contains("\n") {
                head += "\(name): \(val)\r\n"
            }
        }
        head += responseHasNoBody ? "Connection: close\r\n\r\n" : "Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
        responseStarted = true
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in if error != nil { self?.stop() } })
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if responseType.hasPrefix("text/event-stream") {
            do { for byte in data { if let event = try sse.push(byte), let body = event.data { sink.message(body, direction: "server_to_client") } } }
            catch { sink.fail(error.localizedDescription) }
        } else if responseType.hasPrefix("application/json"), responseData.count + data.count <= maxBody {
            responseData.append(data)
        } else if responseType.hasPrefix("application/json") {
            sink.fail("Die HTTP-Antwort überschreitet 32 MB; die Aufzeichnung ist unvollständig.")
        }
        var chunk = Data(String(data.count, radix: 16).utf8); chunk.append(Data("\r\n".utf8)); chunk.append(data); chunk.append(Data("\r\n".utf8))
        dataTask.suspend()
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.stop() } else { dataTask.resume() }
        })
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if !responseData.isEmpty { sink.message(responseData, direction: "server_to_client") }
        if error != nil && !responseStarted { reject(502); return }
        if error != nil { stop(); return }
        if responseHasNoBody {
            connection.send(content: Data(), completion: .contentProcessed { [weak self] _ in self?.stop() })
            return
        }
        connection.send(content: Data("0\r\n\r\n".utf8), completion: .contentProcessed { [weak self] _ in self?.stop() })
    }
}

private extension NWEndpoint {
    var portValue: UInt16? { if case let .hostPort(_, port) = self { return port.rawValue }; return nil }
}
