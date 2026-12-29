import Foundation
import MCPCore
import Observation

struct Run: Identifiable {
    let id = UUID()
    let item: CatalogItem
    let time: Date
    let elapsed: TimeInterval
    let request: JSON
    let response: JSON?
    let payload: JSON?
    let category: String?
    let message: StudioMessage?
    let cancelled: Bool
}

@MainActor
@Observable
final class StudioModel {
    private(set) var profiles: [Profile] = []
    private(set) var profile: Profile?
    private(set) var showsDemo: Bool
    private(set) var information: ServerInformation?
    private(set) var catalog = Catalog()
    private(set) var connecting = false
    private(set) var refreshing = false
    private(set) var runningItem: CatalogItem?
    private(set) var connected = false
    private(set) var history: [UUID: [Run]] = [:]
    var selection: String? = "overview"
    var query = ""
    var issue: StudioMessage?
    var pendingConnection: Profile?
    private var session: MCPSession?
    private var connectionTask: Task<Void, Never>?
    private var runTask: Task<Void, Never>?
    private var language: StudioLanguage = .system()
    private var demoConnectionLanguage: StudioLanguage?
    private var generation = UUID()

    init() {
        showsDemo = !UserDefaults.standard.bool(forKey: "demoServerHidden")
        do { profiles = try ProfileStorage.load() }
        catch { issue = StudioMessage("Die Serverprofile konnten nicht geladen werden. %@", error.localizedDescription) }
        profile = showsDemo ? .demo : profiles.first
    }

    var serverProfiles: [Profile] { showsDemo ? [.demo] + profiles : profiles }
    var selectedItem: CatalogItem? { catalog.items.values.lazy.flatMap { $0 }.first { $0.id == selection } }
    var runs: [Run] { profile.flatMap { history[$0.id] } ?? [] }

    func select(_ newProfile: Profile?) {
        guard profile?.id != newProfile?.id else { return }
        disconnect()
        issue = nil
        profile = newProfile
        clearCatalog()
        query = ""
        if newProfile?.isDemo == true { connect() }
    }

    func setDemoVisible(_ visible: Bool) {
        guard showsDemo != visible else { return }
        showsDemo = visible
        UserDefaults.standard.set(!visible, forKey: "demoServerHidden")
        if visible, profile == nil { select(.demo) }
        if !visible, profile?.isDemo == true { select(profiles.first) }
    }

    func save(_ saved: Profile, credentials: Credentials, originalCredentials: Credentials) throws {
        if credentials != originalCredentials {
            try ProfileStorage.saveCredentials(credentials, for: saved.id)
        }
        var updated = profiles
        if let index = profiles.firstIndex(where: { $0.id == saved.id }) { updated[index] = saved }
        else { updated.append(saved) }
        do { try ProfileStorage.save(updated) }
        catch {
            if credentials != originalCredentials {
                try? ProfileStorage.saveCredentials(originalCredentials, for: saved.id)
            }
            throw error
        }
        profiles = updated
        if profile?.id == saved.id {
            disconnect()
            profile = saved
            clearCatalog()
        } else { select(saved) }
        connect(using: credentials)
    }

    func remove(_ removed: Profile) {
        guard !removed.isDemo else { return }
        do {
            try ProfileStorage.deleteCredentials(removed.id)
            let remaining = profiles.filter { $0.id != removed.id }
            try ProfileStorage.save(remaining)
            profiles = remaining
            history.removeValue(forKey: removed.id)
            if profile?.id == removed.id { select(serverProfiles.first) }
        } catch { issue = .error(error) }
    }

    func connect(using credentials: Credentials? = nil) {
        guard let current = profile, !connected, !connecting else { return }
        connecting = true
        issue = nil
        clearCatalog()
        let language = self.language
        if current.isDemo { demoConnectionLanguage = language }
        let generation = self.generation
        connectionTask = Task { [weak self] in
            guard let self else { return }
            var candidate: MCPSession?
            do {
                let secrets = try await ProfileStorage.connectionCredentials(for: current, supplied: credentials)
                try Task.checkCancellation()
                let wire = try current.session(secrets: secrets, language: language)
                candidate = wire
                let information = try await wire.connect()
                let catalog = try await wire.catalog()
                try Task.checkCancellation()
                guard self.generation == generation else { await wire.close(); return }
                self.session = wire
                self.information = information
                self.catalog = catalog
                self.connected = true
                self.connecting = false
            } catch {
                await candidate?.close()
                guard self.generation == generation else { return }
                self.connecting = false
                if error is ProfileStorage.AuthorizationRequired {
                    self.pendingConnection = current
                } else if !(error is CancellationError) { self.issue = current.connectionIssue(error) }
            }
        }
    }

    func disconnect() {
        pendingConnection = nil
        generation = UUID()
        connectionTask?.cancel()
        connectionTask = nil
        runTask?.cancel()
        runTask = nil
        runningItem = nil
        let connection = session
        session = nil
        if let connection { Task { await connection.close() } }
        connecting = false
        connected = false
        refreshing = false
    }

    func refresh() {
        guard let session, !refreshing else { return }
        refreshing = true
        let generation = self.generation
        connectionTask = Task {
            defer { if self.generation == generation { refreshing = false } }
            do {
                let snapshot = try await session.catalog()
                guard self.generation == generation else { return }
                for kind in CatalogKind.allCases {
                    if snapshot.failures[kind] == nil { catalog.items[kind] = snapshot.items[kind] }
                    catalog.failures[kind] = snapshot.failures[kind]
                }
                if selectedItem == nil && selection != "history" && selection != "recording" { selection = "overview" }
            } catch is CancellationError {
            } catch {
                if self.generation == generation { issue = .error(error) }
            }
        }
    }

    func run(_ item: CatalogItem, arguments: [String: JSON], uri: String?) {
        guard let session, let profile, runningItem == nil else { return }
        let generation = self.generation
        let serverID = profile.id
        runningItem = item
        runTask = Task {
            let start = Date()
            var request: JSON?
            var response: JSON?
            var payload: JSON?
            var category: String?
            var message: StudioMessage?
            var cancelled = false
            do {
                let body = try await session.operation(for: item, arguments: arguments, uri: uri)
                request = body
                try Task.checkCancellation()
                let exchange = try await session.perform(body, for: item)
                response = exchange.response
                payload = exchange.payload
                if exchange.result?["isError"]?.bool == true {
                    category = "Tool-Fehler"
                    message = "Das Tool hat einen Fehler gemeldet."
                } else if exchange.result?["resultType"]?.string == "input_required" {
                    category = "Weitere Eingabe erforderlich"
                    message = "Der Server verlangt eine zusätzliche Client-Interaktion."
                }
            } catch is CancellationError {
                cancelled = true
                category = "Abgebrochen"
                message = "Das lokale Warten wurde beendet."
            } catch {
                let failure = error as? MCPFailure
                response = failure?.envelope
                payload = response?["error"] ?? response
                category = failure?.kind ?? "Anfrage"
                message = .error(error)
                if connectionEnded(failure), self.generation == generation {
                    issue = message
                    disconnect()
                }
            }
            if let request, serverID == Profile.demo.id || profiles.contains(where: { $0.id == serverID }) {
                let run = Run(item: item, time: start, elapsed: Date().timeIntervalSince(start), request: request,
                              response: response, payload: payload, category: category, message: message, cancelled: cancelled)
                history[serverID, default: []].append(run)
            } else if request == nil, !cancelled, self.generation == generation {
                issue = message
            }
            if self.generation == generation {
                runningItem = nil
                updateDemoLanguage()
            }
        }
    }

    func setLanguage(_ language: StudioLanguage) {
        self.language = language
        updateDemoLanguage()
    }

    private func updateDemoLanguage() {
        guard profile?.isDemo == true, (connected || connecting), runningItem == nil, demoConnectionLanguage != language else { return }
        let previousSelection = selection
        disconnect()
        connect()
        selection = previousSelection
    }

    func cancelRun() { runTask?.cancel() }

    private func connectionEnded(_ failure: MCPFailure?) -> Bool {
        switch failure {
        case .expired?, .disconnected?: true
        default: false
        }
    }

    private func clearCatalog() {
        information = nil
        catalog = Catalog()
        selection = "overview"
    }
}
