import AppKit
import Foundation
import MCPCore
import Observation
import SwiftUI

@MainActor @Observable
final class RecordingModel {
    var profileID: UUID?
    var profileName = ""
    var path: URL?
    var command = ""
    var arguments: [String] = []
    var proxyURL: URL?
    var proxyRunning = false
    var starting = false
    var pendingRecording: Profile?
    var messages: [RecordingParser.Message] = []
    var selected: UUID?
    var issue: String?
    private var offset: UInt64 = 0
    private var parser = RecordingParser()
    private var proxy: RecordingHTTPProxy?

    func prepare(_ profile: Profile, language: StudioLanguage, using supplied: Credentials? = nil) async {
        guard !starting else { return }
        starting = true
        defer { starting = false }
        do {
            let credentials = profile.transport == .http
                ? try await ProfileStorage.connectionCredentials(for: profile, supplied: supplied) : Credentials()
            stopProxy()
            guard let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent() else {
                throw CocoaError(.fileNoSuchFile)
            }
            let relay = executableDirectory.appendingPathComponent("MCPRecorder")
            guard FileManager.default.isExecutableFile(atPath: relay.path) else { throw CocoaError(.fileNoSuchFile) }
            // Sandboxed clients commonly have access to their temporary directory,
            // but not to the app's Application Support directory.
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("MCP Studio Recordings", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let capture = base.appendingPathComponent(UUID().uuidString + ".jsonl")
            var newCommand = ""
            var newArguments: [String] = []
            var newProxyURL: URL?
            if profile.transport == .http {
                guard let target = URL(string: profile.endpoint) else { throw CocoaError(.fileReadInvalidFileName) }
                var headers = credentials.headers
                if !credentials.token.isEmpty {
                    guard !headers.keys.contains(where: { $0.caseInsensitiveCompare("Authorization") == .orderedSame }) else {
                        throw MCPFailure.configuration("Verwende entweder einen Bearer-Token oder einen eigenen Authorization-Header.")
                    }
                    headers["Authorization"] = "Bearer " + credentials.token
                }
                let instance = try RecordingHTTPProxy(endpoint: target, headers: headers, capture: capture)
                do { newProxyURL = try await instance.start() }
                catch { instance.stop(); throw error }
                proxy = instance
                proxyRunning = true
            } else {
                let server = profile.isDemo ? executableDirectory.appendingPathComponent("MCPDemo").path
                    : (profile.executable as NSString).expandingTildeInPath
                guard server.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: server) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                newCommand = relay.path
                newArguments = ["--log", capture.path, "--", server] + (profile.isDemo ? ["--language=" + language.rawValue] : profile.arguments)
            }
            path = capture
            command = newCommand
            arguments = newArguments
            proxyURL = newProxyURL
            profileID = profile.id
            profileName = profile.displayName(in: language)
            resetReader()
        } catch is ProfileStorage.AuthorizationRequired {
            pendingRecording = profile
        } catch { issue = error.localizedDescription }
    }

    func open(_ url: URL) {
        stopProxy()
        path = url
        profileID = nil
        profileName = url.lastPathComponent
        command = ""
        arguments = []
        proxyURL = nil
        resetReader()
    }

    func stopProxy() {
        proxy?.stop()
        proxy = nil
        proxyRunning = false
    }

    private func resetReader() {
        offset = 0
        parser = RecordingParser()
        messages = []
        selected = nil
        issue = nil
    }

    func poll() {
        if let failure = proxy?.recordingError, issue == nil {
            issue = "\(failure) – \(StudioLanguage.system()("Die Aufzeichnung ist unvollständig."))"
        }
        guard let path, issue == nil, FileManager.default.fileExists(atPath: path.path) else { return }
        do {
            let handle = try FileHandle(forReadingFrom: path)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            guard size >= offset else { throw CocoaError(.fileReadCorruptFile) }
            try handle.seek(toOffset: offset)
            // Bound work per UI update; a later poll continues from the same offset.
            let data = try handle.read(upToCount: 256 * 1024) ?? Data()
            guard !data.isEmpty else { return }
            let entries = try parser.append(data)
            offset += UInt64(data.count)
            messages.append(contentsOf: entries)
            if messages.count > 2_000 { messages.removeFirst(messages.count - 2_000) }
            if selected == nil || !messages.contains(where: { $0.id == selected }) { selected = messages.last?.id }
        } catch { issue = error.localizedDescription }
    }

    var exists: Bool { path.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    var selectedMessage: RecordingParser.Message? { messages.first { $0.id == selected } }

    // JSON string escaping is also valid for the TOML basic strings used here.
    private func quoted(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(value)) ?? Data("\"\"".utf8), as: UTF8.self)
    }
    var codexSnippet: String {
        if let proxyURL { return "url = \(quoted(proxyURL.absoluteString))" }
        return "command = \(quoted(command))\nargs = [\(arguments.map(quoted).joined(separator: ", "))]"
    }
    var jsonSnippet: String {
        let values: [String: Any] = proxyURL.map { ["url": $0.absoluteString] } ?? ["command": command, "args": arguments]
        let data = (try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

struct RecordingView: View {
    @Environment(\.studioLanguage) private var t
    @Bindable var recording: RecordingModel
    let profile: Profile
    @StudioState private var format = 0
    @StudioState private var confirmNew = false
    @StudioState private var confirmDelete = false
    @StudioState private var confirmOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t("MCP-Aufzeichnung")).font(.title2.weight(.semibold))
                    Text(t("MCP-Verkehr eines externen Clients untersuchen"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(t("Datei öffnen …")) {
                    if recording.proxyRunning { confirmOpen = true } else { openFile() }
                }
                Button(t("Neue Aufzeichnung")) {
                    if recording.path != nil { confirmNew = true } else { prepare() }
                }
                .disabled(recording.starting)
            }.padding(20)
            Divider()
            if let issue = recording.issue, recording.path == nil {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).textSelection(.enabled).padding(12)
            }
            if recording.path == nil {
                ContentUnavailableView(t("Noch keine Aufzeichnung"), systemImage: "record.circle",
                                       description: Text(t("Bereite eine Aufzeichnung vor und verbinde deinen Client über die angezeigte Konfiguration.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $recording.pendingRecording) { requested in
            ConnectionCredentials(profile: requested) { secrets in
                Task { await recording.prepare(requested, language: t, using: secrets) }
            }
        }
        .confirmationDialog(t("Neue Aufzeichnung vorbereiten?"), isPresented: $confirmNew, titleVisibility: .visible) {
            Button(t("Neue Aufzeichnung")) { prepare() }
        } message: {
            Text(t("Die bisherige Datei bleibt erhalten. Ein laufender HTTP-Proxy wird beendet; stdio-Clients können weiter in ihre bisherige Datei schreiben."))
        }
        .confirmationDialog(t("HTTP-Proxy beenden?"), isPresented: $confirmOpen, titleVisibility: .visible) {
            Button(t("Proxy beenden und Datei öffnen")) { openFile() }
        } message: { Text(t("Aktive Verbindungen über den Proxy werden getrennt.")) }
        .confirmationDialog(t("Aufzeichnung löschen?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(t("Datei in den Papierkorb legen"), role: .destructive) {
                guard let url = recording.path else { return }
                do {
                    _ = try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    recording.path = nil
                } catch { recording.issue = error.localizedDescription }
            }
        } message: {
            Text(t("Trenne zuerst den Client. Eine laufende Aufzeichnung könnte sonst weiterhin in die verschobene Datei schreiben."))
        }
        .task {
            while !Task.isCancelled {
                recording.poll()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !recording.command.isEmpty || recording.proxyURL != nil {
                GroupBox(t("Client konfigurieren")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(t(recording.proxyURL == nil
                               ? "Ersetze im MCP-Client die Felder command und args des Servers durch diese Werte und verbinde ihn neu. Vorhandene Umgebungsvariablen und das Arbeitsverzeichnis bleiben im Client konfiguriert."
                               : "Ersetze die Server-URL im Client durch die lokale Proxy-URL und verbinde ihn neu. Zugangsdaten des Clients werden weitergereicht; gespeicherte Profil-Header ergänzen fehlende Header."))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Picker(t("Format"), selection: $format) {
                                Text("Codex (TOML)").tag(0)
                                Text("JSON").tag(1)
                            }.pickerStyle(.segmented).frame(width: 220)
                            Spacer()
                            Button(t("Konfiguration kopieren")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(format == 0 ? recording.codexSnippet : recording.jsonSnippet, forType: .string)
                            }
                        }
                        ScrollView([.horizontal, .vertical]) {
                            Text(format == 0 ? recording.codexSnippet : recording.jsonSnippet)
                                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .defaultScrollAnchor(.topLeading)
                        .id(format == 0 ? recording.codexSnippet : recording.jsonSnippet)
                        .frame(height: 74).padding(6).background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 5))
                        Text(t(recording.proxyURL == nil
                               ? "Jeder Client-Neustart benötigt eine neue Aufzeichnung. Argumente und Mitschnitte können vertrauliche Daten enthalten."
                               : "Die lokale URL gewährt Zugriff auf diesen Proxy. Mitschnitte können vertrauliche Daten enthalten. OAuth wird noch nicht unterstützt."))
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(4)
                }
            }
            HStack {
                Label(recording.exists ? t("Datei vorhanden") : t("Wartet auf Client"), systemImage: recording.exists ? "doc.text" : "clock")
                Text(recording.profileName).foregroundStyle(.secondary)
                Spacer()
                if recording.proxyURL != nil {
                    Text(t(recording.proxyRunning ? "Proxy läuft" : "Proxy beendet"))
                    if recording.proxyRunning { Button(t("Proxy beenden")) { recording.stopProxy() } }
                }
                if let path = recording.path {
                    Button(t("Im Finder zeigen")) { NSWorkspace.shared.activateFileViewerSelecting([path]) }
                        .disabled(!recording.exists)
                    Button(t("Löschen …")) { confirmDelete = true }.disabled(!recording.exists || recording.proxyRunning)
                }
                Text(t("%@ Nachrichten", String(recording.messages.count))).foregroundStyle(.secondary)
            }.font(.caption)
            if let issue = recording.issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
            }
            HSplitView {
                List(selection: $recording.selected) {
                    ForEach(recording.messages) { message in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(message.direction == "client_to_server" ? t("Client → Server") : t("Server → Client"),
                                  systemImage: message.direction == "client_to_server" ? "arrow.up.right" : "arrow.down.left")
                                .font(.caption.weight(.medium))
                            Text(message.json?["method"]?.string ?? (message.json?["error"] != nil ? t("Fehler") : t("Antwort")))
                                .lineLimit(1)
                            Text(message.time).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }.tag(message.id)
                    }
                }.frame(minWidth: 180, idealWidth: 220)
                if let message = recording.selectedMessage {
                    ScrollView([.vertical, .horizontal]) {
                        Text(message.text).font(.system(.body, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    .defaultScrollAnchor(.topLeading)
                    .id(message.id)
                    .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ContentUnavailableView(t("Keine Nachricht ausgewählt"), systemImage: "text.alignleft")
                        .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
                }
            }.background(Color.studioSurface, in: .rect(cornerRadius: 6))
            Text(t("Die Anzeige zeigt bis zu 2.000 Nachrichten. Die Datei liegt im temporären Ordner und kann vom System entfernt werden."))
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { recording.open(url) }
    }

    private func prepare() { Task { await recording.prepare(profile, language: t) } }
}
