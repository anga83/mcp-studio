import Darwin
import Foundation

// This process is launched by the MCP client. Its stdout is reserved for the
// server's protocol bytes; diagnostic messages are written only to stderr.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private let file: FileHandle
    private var failed = false

    init(path: String) throws {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func record(_ bytes: Data, direction: String) {
        lock.lock()
        defer { lock.unlock() }
        guard !failed else { return }
        do {
            let event: [String: String] = [
                "time": ISO8601DateFormatter().string(from: Date()),
                "direction": direction,
                "dataBase64": bytes.base64EncodedString()
            ]
            var encoded = try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
            encoded.append(0x0a)
            try file.write(contentsOf: encoded)
        } catch {
            failed = true
            fputs("MCPRecorder: recording failed; the capture is incomplete: \(error)\n", stderr)
        }
    }
}

func pump(from source: FileHandle, to destination: FileHandle, direction: String, recorder: Recorder) {
    // Avoid killing the proxy if the other side closes its pipe.
    _ = fcntl(destination.fileDescriptor, F_SETNOSIGPIPE, 1)
    while true {
        do {
            guard let data = try source.read(upToCount: 16 * 1024), !data.isEmpty else { break }
            try destination.write(contentsOf: data)
            recorder.record(data, direction: direction)
        } catch {
            break
        }
    }
    try? destination.close()
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 4, args[0] == "--log", args[2] == "--", args[3].hasPrefix("/") else {
    fputs("Usage: MCPRecorder --log /path/to/new-capture.jsonl -- /absolute/path/to/server [arguments...]\n", stderr)
    exit(2)
}

do {
    let recorder = try Recorder(path: args[1])
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: args[3])
    process.arguments = Array(args.dropFirst(4))
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.standardError
    try process.run()
    // Parent must not retain the child's pipe ends, or EOF cannot propagate.
    try input.fileHandleForReading.close()
    try output.fileHandleForWriting.close()
    let outputDone = DispatchGroup()
    outputDone.enter()
    DispatchQueue.global().async {
        pump(from: output.fileHandleForReading, to: .standardOutput, direction: "server_to_client", recorder: recorder)
        outputDone.leave()
    }
    DispatchQueue.global().async {
        pump(from: .standardInput, to: input.fileHandleForWriting, direction: "client_to_server", recorder: recorder)
    }
    process.waitUntilExit()
    outputDone.wait()
    exit(process.terminationReason == .exit ? process.terminationStatus : 128 + process.terminationStatus)
} catch {
    fputs("MCPRecorder: \(error.localizedDescription)\n", stderr)
    exit(1)
}
