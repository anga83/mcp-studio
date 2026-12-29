import AppKit
import MCPCore
import SwiftUI

// Select the property wrapper explicitly on SDKs that also declare a State macro.
typealias StudioState<Value> = SwiftUI.State<Value>

@main
struct StudioApp: App {
    @NSApplicationDelegateAdaptor(StudioAppDelegate.self) private var appDelegate
    @StudioState private var model = StudioModel()
    @AppStorage("languagePreference") private var languagePreference: LanguagePreference = .system

    private var language: StudioLanguage { languagePreference.language }

    var body: some Scene {
        Window("MCP Studio", id: "studio") {
            StudioWindow(model: model)
                .environment(\.studioLanguage, language)
                .environment(\.locale, language.locale)
                .onChange(of: language, initial: true) { _, value in model.setLanguage(value) }
                .frame(minWidth: 1050, minHeight: 690)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
        Settings {
            StudioSettings(preference: $languagePreference, showDemo: Binding(
                get: { model.showsDemo }, set: model.setDemoVisible
            ))
                .environment(\.studioLanguage, language)
                .environment(\.locale, language.locale)
        }
    }
}

private final class StudioAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

extension Color {
    static let studioTint = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(srgbRed: 0.39, green: 0.83, blue: 0.81, alpha: 1)
            : NSColor(srgbRed: 0.03, green: 0.38, blue: 0.40, alpha: 1)
    })
    static let studioCanvas = Color(nsColor: .windowBackgroundColor)
    static let studioSurface = Color(nsColor: .controlBackgroundColor)
}

struct StudioWindow: View {
    @Environment(\.studioLanguage) private var t
    @Bindable var model: StudioModel
    @StudioState private var editor: Profile?
    @StudioState private var credentials = Credentials()
    @StudioState private var started = false
    @StudioState private var delete: Profile?
    @StudioState private var recording = RecordingModel()

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                servers
                    .frame(minWidth: 190, idealWidth: 208, maxWidth: 270)
                catalog
                    .frame(minWidth: 240, idealWidth: 275, maxWidth: 360)
                workspace
                    .frame(minWidth: 550, maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.studioCanvas)
                    .layoutPriority(1)
            }
            Divider()
            status
        }
        .tint(.studioTint)
        .background(Color.studioCanvas)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: connectionAction) {
                    if model.connecting { Label(t("Abbrechen"), systemImage: "xmark") }
                    else if model.connected { Label(t("Trennen"), systemImage: "stop.circle") }
                    else { Label(t("Verbinden"), systemImage: "play.circle") }
                }
                .help(t(model.connecting ? "Verbindungsaufbau abbrechen" : model.connected ? "Verbindung trennen" : "Server verbinden"))
                .disabled(model.profile == nil)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(action: model.refresh) { Label(t("Katalog aktualisieren"), systemImage: "arrow.clockwise") }
                    .disabled(!model.connected || model.refreshing)
            }
        }
        .task {
            guard !started else { return }
            started = true
            if model.profile?.isDemo == true { model.connect() }
        }
        .onDisappear { model.disconnect() }
        .sheet(item: $editor, onDismiss: { credentials = Credentials() }) { profile in
            ProfileEditor(profile: profile, credentials: credentials) { saved, updated in
                try model.save(saved, credentials: updated, originalCredentials: credentials)
            }
        }
        .sheet(item: $model.pendingConnection) { profile in
            ConnectionCredentials(profile: profile) { secrets in
                guard model.profile == profile else { return }
                model.connect(using: secrets)
            }
        }
        .confirmationDialog(t("Serverprofil entfernen?"), isPresented: Binding(
            get: { delete != nil }, set: { if !$0 { delete = nil } }
        ), titleVisibility: .visible, presenting: delete) { profile in
            Button(t("Profil entfernen"), role: .destructive) { model.remove(profile); delete = nil }
        } message: { profile in
            Text(t("„%@“ und seine lokal gespeicherten Zugangsdaten werden entfernt.", profile.name))
        }
    }

    private var servers: some View {
        VStack(spacing: 0) {
            HStack {
                Text(t("Server")).font(.title3.weight(.semibold))
                Spacer()
                Button { openEditor(Profile()) } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                    .buttonStyle(.borderless)
                    .keyboardShortcut("n")
                    .accessibilityLabel(t("Server hinzufügen"))
                    .help(t("Server hinzufügen"))
            }
            .padding(.horizontal, 15).padding(.vertical, 16)

            List(selection: Binding(get: { model.profile?.id }, set: { id in
                if let profile = model.serverProfiles.first(where: { $0.id == id }) { model.select(profile) }
            })) {
                if model.showsDemo { Section(t("Demo")) { serverRow(.demo) } }
                if !model.profiles.isEmpty {
                    Section(t("Meine Server")) {
                        ForEach(model.profiles) { serverRow($0) }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .background(.regularMaterial)
        .frame(maxHeight: .infinity)
    }

    private func serverRow(_ profile: Profile) -> some View {
        HStack(spacing: 8) {
            Image(systemName: profile.isDemo ? "building.columns" : profile.transport.icon)
                .foregroundStyle(Color.studioTint)
                .frame(width: 18)
            Text(profile.displayName(in: t)).lineLimit(1)
            Spacer(minLength: 0)
            if profile.id == model.profile?.id && model.connected {
                Circle().fill(.green).frame(width: 6, height: 6)
                    .accessibilityLabel(t("Verbunden"))
            }
        }
        .tag(profile.id)
        .contextMenu {
            if profile.isDemo {
                Button(t("Demo-Server ausblenden")) { model.setDemoVisible(false) }
            } else {
                Button(t("Profil bearbeiten …")) { openEditor(profile) }
                Button(t("Profil entfernen …"), role: .destructive) { delete = profile }
            }
        }
    }

    private var catalog: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(t("Katalog")).font(.title3.weight(.semibold))
                    Spacer()
                    if model.refreshing { ProgressView().controlSize(.mini) }
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(t("Katalog durchsuchen"), text: $model.query)
                        .textFieldStyle(.plain)
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel(t("Suche leeren"))
                    }
                }
                .padding(7)
                .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 6))
            }
            .padding(.horizontal, 14).padding(.vertical, 14)
            Divider()
            List(selection: $model.selection) {
                Label(t("Serverübersicht"), systemImage: "info.circle").tag("overview")
                Label(t("Sitzungsverlauf"), systemImage: "clock.arrow.circlepath")
                    .badge(model.runs.count)
                    .tag("history")
                Label(t("MCP-Aufzeichnung"), systemImage: "record.circle")
                    .tag("recording")
                ForEach(CatalogKind.allCases) { kind in
                    if model.catalog.items[kind] != nil || model.catalog.failures[kind] != nil {
                        let items = filtered(kind)
                        Section {
                            if let failure = model.catalog.failures[kind] {
                                Label(failure.resolved(in: t), systemImage: "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                            if items.isEmpty, model.catalog.failures[kind] == nil {
                                Text(t(model.query.isEmpty ? "Keine Einträge" : "Keine Treffer"))
                                    .foregroundStyle(.secondary).font(.caption)
                            }
                            ForEach(items) { item in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).lineLimit(1)
                                    if item.title != item.key {
                                        Text(item.key).font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                                .padding(.vertical, 3)
                                .tag(item.id)
                                .help(item.description ?? item.key)
                            }
                        } header: {
                            Label(t(kind.title), systemImage: kind.icon)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .frame(maxHeight: .infinity)
        .background(Color.studioSurface.opacity(0.65))
    }

    @ViewBuilder private var workspace: some View {
        VStack(spacing: 0) {
            if let issue = model.issue {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text(issue.resolved(in: t)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.issue = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel(t("Hinweis schließen"))
                }
                .padding(12)
                .background(.orange.opacity(0.08))
                Divider()
            }
            if let profile = model.profile, model.selection == "recording" {
                RecordingView(recording: recording, profile: profile)
            } else if let profile = model.profile, model.selection == "history" {
                HistoryView(runs: model.runs).id(profile.id)
            } else if let item = model.selectedItem {
                OperationView(item: item, model: model).id(item.id)
            } else if let profile = model.profile {
                overview(profile)
            } else {
                ContentUnavailableView {
                    Label(t("Keine Server"), systemImage: "network")
                } actions: {
                    Button(t("Server hinzufügen")) { openEditor(Profile()) }
                        .buttonStyle(.borderedProminent)
                    SettingsLink { Text(t("Einstellungen öffnen")) }
                }
            }
        }
    }

    private func overview(_ profile: Profile) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .top, spacing: 16) {
                    Image(systemName: profile.isDemo ? "building.columns" : profile.transport.icon)
                        .font(.system(size: 26, weight: .medium))
                        .frame(width: 62, height: 62)
                        .foregroundStyle(Color.studioTint)
                        .background(Color.studioTint.opacity(0.11), in: .rect(cornerRadius: 13))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(profile.displayName(in: t)).font(.system(size: 31, weight: .semibold))
                        Text(t(profile.isDemo ? "Lokale Demo · stdio" : profile.transport.title))
                            .foregroundStyle(.secondary)
                        if profile.usesCleartextHTTP {
                            Label(t("HTTP ohne TLS"), systemImage: "lock.open")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !profile.isDemo {
                            Text(profile.transport == .http ? profile.endpoint : profile.executable)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if !profile.isDemo {
                        Button(t("Profil bearbeiten …")) { openEditor(profile) }
                    }
                }
                Divider()
                if let information = model.information {
                    serverFacts(information)
                } else if model.connecting {
                    HStack { ProgressView().controlSize(.small); Text(t("Server wird verbunden …")) }
                } else {
                    Button { model.connect() } label: { Label(t("Server verbinden"), systemImage: "play.circle") }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(26)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func serverFacts(_ information: ServerInformation) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                fact(t("Servername"), information.identity?["name"]?.string)
                fact(t("Serverversion"), information.identity?["version"]?.string)
                fact(t("MCP-Protokoll"), information.version)
            }
            if let instructions = information.result["instructions"]?.string, !instructions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("Serveranweisungen")).font(.headline)
                    Text(instructions).textSelection(.enabled)
                }
            }
            HStack(spacing: 10) {
                ForEach(CatalogKind.allCases.filter { information.capabilities[$0.capability] != nil }) { kind in
                    VStack(alignment: .leading, spacing: 5) {
                        Label(t(kind.title), systemImage: kind.icon).font(.caption).foregroundStyle(.secondary)
                        Text(model.catalog.failures[kind] == nil ? String(model.catalog.items[kind, default: []].count) : "–")
                            .font(.title2.monospacedDigit().weight(.medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.studioSurface, in: .rect(cornerRadius: 7))
                }
            }
            GroupBox(t("Fähigkeiten und Metadaten")) {
                Inspector(payload: information.capabilities, raw: information.raw, minimum: 175)
            }
        }
    }

    @ViewBuilder private func fact(_ key: String, _ value: String?) -> some View {
        if let value {
            GridRow {
                Text(key).foregroundStyle(.secondary)
                Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            }
        }
    }

    private var status: some View {
        HStack(spacing: 7) {
            Circle().fill(model.connected ? Color.green : model.connecting ? Color.orange : Color.secondary)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(t(model.connected ? "Verbunden" : model.connecting ? "Verbindet …" : "Getrennt"))
            if let profile = model.profile {
                Text(profile.displayName(in: t)).foregroundStyle(.secondary)
            }
            Spacer()
            if let version = model.information?.version {
                Text("MCP \(version)").fontDesign(.monospaced).foregroundStyle(.secondary)
            }
            if model.runningItem != nil {
                Text(t("Request läuft …")).foregroundStyle(Color.studioTint)
            }
        }
        .font(.caption)
        .padding(.horizontal, 14).frame(height: 27)
    }

    private func filtered(_ kind: CatalogKind) -> [CatalogItem] {
        let items = model.catalog.items[kind, default: []]
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter { item in
            [item.title, item.key, item.description ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func connectionAction() {
        if model.connecting || model.connected { model.disconnect() }
        else { model.connect() }
    }

    private func openEditor(_ profile: Profile) {
        do {
            credentials = model.profiles.contains(where: { $0.id == profile.id })
                ? try ProfileStorage.credentials(profile.id, allowInteraction: true) : Credentials()
            editor = profile
        } catch { model.issue = .error(error) }
    }
}
