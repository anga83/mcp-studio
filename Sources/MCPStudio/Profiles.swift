import Foundation
import MCPCore
import Security

enum Transport: String, Codable, CaseIterable, Identifiable {
    case http, stdio
    var id: String { rawValue }
    var title: String { self == .http ? "Streamable HTTP" : "Lokaler Prozess" }
    var icon: String { self == .http ? "network" : "terminal" }
}

struct Profile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var transport: Transport = .http
    var endpoint = ""
    var executable = ""
    var arguments: [String] = []
    var directory = ""

    static let demo = Profile(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)),
                              name: "Stadtarchiv", transport: .stdio)
    var isDemo: Bool { id == Self.demo.id }

    func displayName(in language: StudioLanguage) -> String {
        isDemo ? language(name) : name
    }

    var usesCleartextHTTP: Bool {
        transport == .http && URLComponents(string: endpoint)?.scheme?.lowercased() == "http"
    }

    var httpsEndpoint: String? {
        guard usesCleartextHTTP, var url = URLComponents(string: endpoint),
              let host = url.host, !host.isEmpty else { return nil }
        url.scheme = "https"
        if url.port == 80 { url.port = nil }
        return url.string
    }

    func connectionIssue(_ error: any Error) -> StudioMessage {
        guard case .timeout? = error as? MCPFailure, transport == .http,
              let url = URLComponents(string: endpoint), let host = url.host else { return .error(error) }
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        return StudioMessage("Zeitüberschreitung beim Verbinden mit %@ auf Port %@. Prüfe die URL und ob der Server auf diesem Port erreichbar ist.",
                             host, String(port))
    }

    func session(secrets: Credentials, language: StudioLanguage) throws -> MCPSession {
        if isDemo {
            guard let executable = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("MCPDemo"),
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw MCPFailure.configuration("Der Demo-Server fehlt. Starte die App aus dem gebauten App-Bundle.")
            }
            return try MCPSession(executable: executable, arguments: ["--language=" + language.rawValue])
        }
        switch transport {
        case .http:
            guard let url = URL(string: endpoint) else { throw MCPFailure.configuration("Die Endpunkt-URL ist ungültig.") }
            var headers = secrets.headers
            if !secrets.token.isEmpty {
                guard !headers.keys.contains(where: { $0.caseInsensitiveCompare("Authorization") == .orderedSame }) else {
                    throw MCPFailure.configuration("Verwende entweder einen Bearer-Token oder einen eigenen Authorization-Header.")
                }
                headers["Authorization"] = "Bearer " + secrets.token
            }
            return try MCPSession(endpoint: url, headers: headers)
        case .stdio:
            let path = (executable as NSString).expandingTildeInPath
            let work = (directory as NSString).expandingTildeInPath
            guard path.hasPrefix("/"), work.isEmpty || work.hasPrefix("/") else {
                throw MCPFailure.configuration("Programm und Arbeitsverzeichnis erfordern absolute Pfade.")
            }
            return try MCPSession(executable: URL(fileURLWithPath: path), arguments: arguments,
                                  directory: work.isEmpty ? nil : URL(fileURLWithPath: work), environment: secrets.environment)
        }
    }
}

struct Credentials: Codable, Equatable, Sendable {
    var token = ""
    var headers: [String: String] = [:]
    var environment: [String: String] = [:]
}

enum ProfileStorage {
    struct AuthorizationRequired: Error {}

    private static let key = "serverProfiles.v1"
    private static let service = "de.mcpstudio.app.credentials"
    private static let keychainLock = NSLock()

    static func load() throws -> [Profile] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return try JSONDecoder().decode([Profile].self, from: data)
    }

    static func save(_ profiles: [Profile]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(profiles), forKey: key)
    }

    private static func query(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString
        ]
    }

    // The file-based login keychain ignores LAContext's interaction setting.
    // Its UI flag is process-wide, so serialize our reads and writes and
    // restore the previous value before releasing the lock.
    private static func withKeychainUI<T>(allowed: Bool, _ action: () throws -> T) throws -> T {
        try keychainLock.withLock {
            if allowed { return try action() }
            var previous: DarwinBoolean = false
            try check(SecKeychainGetUserInteractionAllowed(&previous))
            try check(SecKeychainSetUserInteractionAllowed(false))
            defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
            return try action()
        }
    }

    static func connectionCredentials(for profile: Profile, supplied: Credentials?) async throws -> Credentials {
        if let supplied { return supplied }
        if profile.isDemo { return Credentials() }
        return try await Task.detached {
            try credentials(profile.id, allowInteraction: false)
        }.value
    }

    static func credentials(_ id: UUID, allowInteraction: Bool) throws -> Credentials {
        var parameters = query(id)
        parameters[kSecReturnData as String] = true
        parameters[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = try withKeychainUI(allowed: allowInteraction) {
            SecItemCopyMatching(parameters as CFDictionary, &item)
        }
        if !allowInteraction {
            switch status {
            case errSecAuthFailed, errSecInteractionNotAllowed, errSecInteractionRequired, errSecUserCanceled:
                throw AuthorizationRequired()
            default: break
            }
        }
        if status == errSecItemNotFound { return Credentials() }
        try check(status)
        guard let item = item as? Data else { throw MCPFailure.configuration("Die Zugangsdaten im Schlüsselbund haben ein ungültiges Format.") }
        return try JSONDecoder().decode(Credentials.self, from: item)
    }

    static func saveCredentials(_ credentials: Credentials, for id: UUID) throws {
        if credentials == Credentials() { try deleteCredentials(id); return }
        let data = try JSONEncoder().encode(credentials)
        var parameters = query(id)
        let updates = [kSecValueData as String: data]
        try keychainLock.withLock {
            let status = SecItemUpdate(parameters as CFDictionary, updates as CFDictionary)
            if status != errSecItemNotFound { try check(status); return }
            parameters[kSecValueData as String] = data
            try check(SecItemAdd(parameters as CFDictionary, nil))
        }
    }

    static func deleteCredentials(_ id: UUID) throws {
        let status = keychainLock.withLock { SecItemDelete(query(id) as CFDictionary) }
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            let message = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
            throw MCPFailure.configuration(StudioMessage("Schlüsselbund: %@", message))
        }
    }
}
