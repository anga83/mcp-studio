import AppKit
import MCPCore
import SwiftUI

struct ProfileEditor: View {
    @Environment(\.studioLanguage) private var t
    @Environment(\.dismiss) private var dismiss
    @StudioState private var profile: Profile
    @StudioState private var token: String
    @StudioState private var headers: [SecretField]
    @StudioState private var variables: [SecretField]
    @StudioState private var arguments: String
    @StudioState private var error: StudioMessage?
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
            Text(t("Serverprofil")).font(.title2.weight(.semibold))
            Form {
                TextField(t("Name"), text: $profile.name)
                Picker(t("Verbindung"), selection: $profile.transport) {
                    ForEach(Transport.allCases) { Text(t($0.title)).tag($0) }
                }
                if profile.transport == .http {
                    TextField(t("Endpunkt"), text: $profile.endpoint, prompt: Text("https://server.example/mcp"))
                    if profile.usesCleartextHTTP {
                        HStack {
                            Label(t("Diese URL verwendet HTTP ohne TLS."), systemImage: "lock.open")
                                .font(.caption).foregroundStyle(.secondary)
                            if let https = profile.httpsEndpoint {
                                Spacer()
                                Button(t("HTTPS verwenden")) { profile.endpoint = https }
                            }
                        }
                    } else {
                        Text(t("Vollständige URL mit http:// oder https:// eingeben."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    SecureField(t("Bearer-Token"), text: $token, prompt: Text(t("Optional")))
                    SecretFields(title: t("HTTP-Header"), placeholder: "X-API-Key", fields: $headers)
                } else {
                    HStack {
                        TextField(t("Programm"), text: $profile.executable, prompt: Text(t("/absoluter/pfad/zum/server")))
                        Button(t("Auswählen …")) { choose(directory: false) }
                    }
                    HStack {
                        TextField(t("Arbeitsverzeichnis"), text: $profile.directory, prompt: Text(t("Optional")))
                        Button(t("Auswählen …")) { choose(directory: true) }
                    }
                    LabeledContent(t("Argumente")) {
                        VStack(alignment: .leading) {
                            TextEditor(text: $arguments).font(.system(.body, design: .monospaced))
                                .frame(height: 66).accessibilityLabel(t("Argumente"))
                            Text(t("Ein Argument pro Zeile.")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    SecretFields(title: t("Umgebungsvariablen"), placeholder: "API_KEY", fields: $variables)
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 275)
            if let error {
                Label(error.resolved(in: t), systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(t("Abbrechen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("Speichern und verbinden"), action: save)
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
                secrets.headers = try SecretField.dictionary(headers, caseInsensitive: true)
                profile.executable = ""
                profile.arguments = []
                profile.directory = ""
            case .stdio:
                guard !profile.executable.isEmpty else { throw MCPFailure.configuration("Wähle die ausführbare Datei.") }
                secrets.environment = try SecretField.dictionary(variables, caseInsensitive: false)
                profile.endpoint = ""
            }
            try onSave(profile, secrets)
            dismiss()
        } catch { self.error = .error(error) }
    }

    private static func fields(_ values: [String: String]) -> [SecretField] {
        values.sorted { $0.key < $1.key }.map { SecretField(key: $0.key, value: $0.value) }
    }
}

struct ConnectionCredentials: View {
    @Environment(\.studioLanguage) private var t
    @Environment(\.dismiss) private var dismiss
    @StudioState private var token = ""
    @StudioState private var fields: [SecretField] = []
    @StudioState private var error: StudioMessage?
    @StudioState private var requestingAccess = false
    let profile: Profile
    let onConnect: (Credentials) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Zugangsdaten für „%@“", profile.name)).font(.title2.weight(.semibold))
            Text(profile.transport == .http ? profile.endpoint : profile.executable)
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if profile.usesCleartextHTTP {
                Label(t("Diese URL verwendet HTTP ohne TLS."), systemImage: "lock.open").foregroundStyle(.orange)
            }
            Text(t("macOS benötigt eine Freigabe für die gespeicherten Zugangsdaten. Alternativ kannst du hier die Zugangsdaten des Servers einmalig eingeben. Sie werden nicht gespeichert."))
                .fixedSize(horizontal: false, vertical: true)
            Form {
                if profile.transport == .http {
                    SecureField(t("Bearer-Token"), text: $token, prompt: Text(t("Optional")))
                    SecretFields(title: t("HTTP-Header"), placeholder: "X-API-Key", fields: $fields)
                } else {
                    SecretFields(title: t("Umgebungsvariablen"), placeholder: "API_KEY", fields: $fields)
                }
            }
            .formStyle(.grouped)
            .frame(height: 160)
            if let error {
                Label(error.resolved(in: t), systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(t("Wenn du den Schlüsselbund verwendest, kann macOS nach deinem Schlüsselbundpasswort fragen."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(t("Schlüsselbund verwenden …")) { requestAccess() }
                Spacer()
                Button(t("Abbrechen")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("Einmal verwenden")) { useOnce() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 570)
        .disabled(requestingAccess)
        .interactiveDismissDisabled(requestingAccess)
    }

    private func useOnce() {
        do {
            let http = profile.transport == .http
            let values = try SecretField.dictionary(fields, caseInsensitive: http)
            let secrets = http ? Credentials(token: token.trimmingCharacters(in: .whitespacesAndNewlines), headers: values)
                               : Credentials(environment: values)
            guard secrets != Credentials() else {
                error = "Gib die Zugangsdaten für den Server ein."
                return
            }
            onConnect(secrets)
            dismiss()
        } catch { self.error = .error(error) }
    }

    private func requestAccess() {
        requestingAccess = true
        let id = profile.id
        Task {
            defer { requestingAccess = false }
            do {
                let secrets = try await Task.detached {
                    try ProfileStorage.credentials(id, allowInteraction: true)
                }.value
                onConnect(secrets)
                dismiss()
            } catch { self.error = .error(error) }
        }
    }
}

private struct SecretField: Identifiable {
    let id = UUID()
    var key = ""
    var value = ""

    static func dictionary(_ fields: [SecretField], caseInsensitive: Bool) throws -> [String: String] {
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
}

private struct SecretFields: View {
    @Environment(\.studioLanguage) private var t
    let title: String
    let placeholder: String
    @Binding var fields: [SecretField]

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach($fields) { $field in
                    HStack {
                        TextField(t("Name"), text: $field.key, prompt: Text(placeholder))
                        SecureField(t("Wert"), text: $field.value)
                        Button { fields.removeAll { $0.id == field.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel(t("Zeile entfernen"))
                    }
                }
                Button { fields.append(SecretField()) } label: { Label(t("Zeile hinzufügen"), systemImage: "plus.circle") }
                    .buttonStyle(.borderless)
            }
        }
    }
}
