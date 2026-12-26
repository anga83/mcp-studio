import Darwin
import Foundation

actor StdioWire: Wire {
    nonisolated let isStdio = true
    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private let stderr: FileHandle
    private let writeQueue = DispatchQueue(label: "MCPStudio.stdio.write")
    private let events: AsyncStream<Data>
    private var reader: Task<Void, Never>?
    private var pending: [JSON: Pending] = [:]
    private var buffer = Data()
    private var closed = false

    private struct Pending {
        let reply: CheckedContinuation<WireReply, any Error>
        let deadline: Task<Void, Never>
    }

    init(executable: URL, arguments: [String], directory: URL?, environment: [String: String]) throws {
        guard executable.isFileURL, executable.path.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: executable.path)
        else { throw MCPFailure.configuration("Wähle eine ausführbare Datei mit absolutem Pfad.") }
        if let directory {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { throw MCPFailure.configuration("Das Arbeitsverzeichnis existiert nicht.") }
        }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let stderr = Pipe()
        let stream = AsyncStream<Data>.makeStream()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, override in override }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = stderr
        let inputHandle = input.fileHandleForWriting
        guard fcntl(inputHandle.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw MCPFailure.network("Die Eingabe-Pipe des lokalen Servers konnte nicht eingerichtet werden.")
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                stream.continuation.finish()
            } else {
                stream.continuation.yield(data)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        do { try process.run() }
        catch {
            output.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            stream.continuation.finish()
            throw MCPFailure.network("Der lokale Server konnte nicht gestartet werden. Prüfe Programmpfad und Berechtigungen.")
        }
        self.process = process
        self.input = inputHandle
        self.output = output.fileHandleForReading
        self.stderr = stderr.fileHandleForReading
        self.events = stream.stream
    }

    func exchange(_ message: JSON, context: WireContext, timeout: Duration) async throws -> WireReply {
        guard !closed, let id = message["id"] else { throw MCPFailure.disconnected }
        let data = try frame(message)
        if reader == nil {
            let events = self.events
            reader = Task { [weak self] in
                for await chunk in events {
                    guard !Task.isCancelled else { return }
                    await self?.receive(chunk)
                }
                await self?.finish(MCPFailure.disconnected)
            }
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let deadline = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) }
                    catch { return }
                    await self?.complete(id, error: MCPFailure.timeout)
                }
                pending[id] = Pending(reply: continuation, deadline: deadline)
                Task {
                    guard pending[id] != nil else { return }
                    do { try await write(data) }
                    catch { complete(id, error: MCPFailure.disconnected) }
                }
            }
        } onCancel: {
            Task { await self.complete(id, error: CancellationError()) }
        }
    }

    private func frame(_ message: JSON) throws -> Data {
        var data = try message.data()
        guard data.count <= 4 * 1024 * 1024 else { throw MCPFailure.configuration("Die Anfrage überschreitet 4 MB.") }
        data.append(10)
        return data
    }

    private func write(_ data: Data) async throws {
        let input = self.input
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, any Error>) in
            writeQueue.async {
                do {
                    try input.write(contentsOf: data)
                    reply.resume()
                } catch { reply.resume(throwing: error) }
            }
        }
    }

    private func receive(_ chunk: Data) async {
        buffer.append(chunk)
        var messages: [JSON] = []
        var offset = buffer.startIndex
        while let end = buffer[offset...].firstIndex(of: 10) {
            let line = buffer[offset..<end]
            offset = buffer.index(after: end)
            if line.isEmpty { continue }
            guard line.count <= 32 * 1024 * 1024, let message = try? JSON.parse(Data(line)) else {
                finish(MCPFailure.protocolError("Die Standardausgabe enthält ungültiges oder zu großes MCP-JSON. Serverlogs gehören auf stderr."))
                return
            }
            messages.append(message)
        }
        buffer.removeSubrange(buffer.startIndex..<offset)
        if buffer.count > 32 * 1024 * 1024 {
            finish(MCPFailure.protocolError("Die stdio-Antwort überschreitet 32 MB."))
            return
        }
        for message in messages {
            if let reply = answerToServerRequest(message) {
                if let data = try? frame(reply) {
                    Task { try? await write(data) }
                }
            } else if let id = message["id"], let waiting = pending.removeValue(forKey: id) {
                waiting.deadline.cancel()
                waiting.reply.resume(returning: WireReply(json: message))
            }
        }
    }

    private func complete(_ id: JSON, error: any Error) {
        guard let waiting = pending.removeValue(forKey: id) else { return }
        waiting.deadline.cancel()
        waiting.reply.resume(throwing: error)
    }

    private func finish(_ error: any Error) {
        guard !closed else { return }
        closed = true
        for id in Array(pending.keys) { complete(id, error: error) }
        output.readabilityHandler = nil
        stderr.readabilityHandler = nil
        reader?.cancel()
        reader = nil
        let input = self.input
        let process = self.process
        writeQueue.async { try? input.close() }
        if process.isRunning { process.terminate() }
        Task.detached {
            try? await Task.sleep(for: .seconds(2))
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
        }
    }

    func notify(_ message: JSON, context: WireContext) async throws {
        guard !closed else { throw MCPFailure.disconnected }
        try await write(frame(message))
    }

    func close(_ context: WireContext) {
        finish(MCPFailure.disconnected)
    }
}
