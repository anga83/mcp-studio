import AppKit
import MCPCore
import SwiftUI

struct ProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    @StudioState private var profile: Profile
    @StudioState private var token: String
    @StudioState private var headers: [SecretField]
    @StudioState private var variables: [SecretField]
    @StudioState private var arguments: String
    @StudioState private var error: String?
    let onSave: (Profile, Credentials) throws -> Void

    init(profile: Profile, credentials: Credentials, onSave: @escaping (Profile, Credentials) throws -> Void) {
        _profile = StudioState(initialValue: profile)
        _token = StudioState(initialValue: credentials.token)
        _headers = StudioState(initialValue: Self.fields(credentials.headers))
        _variables = StudioState(initialValue: Self.fields(credentials.environment))
        _arguments = StudioState(initialValue: profile.arguments.joined(separator: "\n"))
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Serverprofil").font(.title2.weight(.semibold))
            Form {
                TextField("Name", text: $profile.name)
                Picker("Verbindung", selection: $profile.transport) {
                    ForEach(Transport.allCases) { Text($0.title).tag($0) }
                }
                if profile.transport == .http {
                    TextField("Endpunkt", text: $profile.endpoint, prompt: Text("https://server.example/mcp"))
                    SecureField("Bearer-Token", text: $token, prompt: Text("Optional"))
                    SecretFields(title: "HTTP-Header", placeholder: "X-API-Key", fields: $headers)
                } else {
                    HStack {
                        TextField("Programm", text: $profile.executable, prompt: Text("/absoluter/pfad/zum/server"))
                        Button("Auswählen …") { choose(directory: false) }
                    }
                    HStack {
                        TextField("Arbeitsverzeichnis", text: $profile.directory, prompt: Text("Optional"))
                        Button("Auswählen …") { choose(directory: true) }
                    }
                    LabeledContent("Argumente") {
                        VStack(alignment: .leading) {
                            TextEditor(text: $arguments).font(.system(.body, design: .monospaced))
                                .frame(height: 66).accessibilityLabel("Argumente")
                            Text("Ein Argument pro Zeile.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    SecretFields(title: "Umgebungsvariablen", placeholder: "API_KEY", fields: $variables)
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 275)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Speichern und verbinden", action: save)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 570, height: 480)
    }

    private func choose(directory: Bool) {
        let dialog = NSOpenPanel()
        dialog.canChooseFiles = !directory
        dialog.canChooseDirectories = directory
        dialog.allowsMultipleSelection = false
        if dialog.runModal() == .OK, let url = dialog.url {
            if directory { profile.directory = url.path }
            else { profile.executable = url.path }
        }
    }

    private func save() {
        do {
            var profile = self.profile
            profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            profile.endpoint = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            profile.arguments = arguments.isEmpty ? [] : arguments.components(separatedBy: "\n")
            var secrets = Credentials()
            switch profile.transport {
            case .http:
                guard !profile.endpoint.isEmpty else { throw MCPFailure.configuration("Gib die MCP-Endpunkt-URL ein.") }
                secrets.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
                secrets.headers = try dictionary(headers, caseInsensitive: true)
                profile.executable = ""
                profile.arguments = []
                profile.directory = ""
            case .stdio:
                guard !profile.executable.isEmpty else { throw MCPFailure.configuration("Wähle die ausführbare Datei.") }
                secrets.environment = try dictionary(variables, caseInsensitive: false)
                profile.endpoint = ""
            }
            try onSave(profile, secrets)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func dictionary(_ fields: [SecretField], caseInsensitive: Bool) throws -> [String: String] {
        var result: [String: String] = [:]
        var names = Set<String>()
        for field in fields {
            let key = field.key.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty && field.value.isEmpty { continue }
            guard !key.isEmpty, !key.contains("=") || caseInsensitive, !key.contains("\0"), !field.value.contains("\0"),
                  names.insert(caseInsensitive ? key.lowercased() : key).inserted else {
                throw MCPFailure.configuration("Jede Zeile benötigt einen gültigen, eindeutigen Namen.")
            }
            result[key] = field.value
        }
        return result
    }

    private static func fields(_ values: [String: String]) -> [SecretField] {
        values.sorted { $0.key < $1.key }.map { SecretField(key: $0.key, value: $0.value) }
    }
}

private struct SecretField: Identifiable {
    let id = UUID()
    var key = ""
    var value = ""
}

private struct SecretFields: View {
    let title: String
    let placeholder: String
    @Binding var fields: [SecretField]

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach($fields) { $field in
                    HStack {
                        TextField("Name", text: $field.key, prompt: Text(placeholder))
                        SecureField("Wert", text: $field.value)
                        Button { fields.removeAll { $0.id == field.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Zeile entfernen")
                    }
                }
                Button { fields.append(SecretField()) } label: { Label("Zeile hinzufügen", systemImage: "plus.circle") }
                    .buttonStyle(.borderless)
            }
        }
    }
}
