import Foundation

public enum StudioLanguage: String, CaseIterable, Sendable {
    case german = "de"
    case english = "en"

    public static func system(preferredLanguages: [String] = Locale.preferredLanguages) -> Self {
        preferredLanguages.lazy.compactMap {
            Locale(identifier: $0).language.languageCode?.identifier
        }.compactMap(Self.init(rawValue:)).first ?? .english
    }

    public var locale: Locale { Locale(identifier: rawValue) }

    public func callAsFunction(_ key: String, _ arguments: CVarArg...) -> String {
        format(key, arguments: arguments)
    }

    fileprivate func format(_ key: String, arguments: [CVarArg]) -> String {
        let bundle = switch self {
        case .german: Self.germanBundle
        case .english: Self.englishBundle
        }
        let format = bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }

    private static let germanBundle = translations(for: "de")
    private static let englishBundle = translations(for: "en")

    private static func translations(for code: String) -> Bundle? {
        resourceBundle.url(forResource: code, withExtension: "lproj").flatMap(Bundle.init(url:))
    }

    private static let resourceBundle: Bundle = {
        let name = "MCPStudio_MCPCore"
        if let url = Bundle.main.url(forResource: name, withExtension: "bundle"), let bundle = Bundle(url: url) {
            return bundle
        }
        // The bundled demo is an auxiliary executable alongside the app executable.
        if let executable = Bundle.main.executableURL {
            let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
            let url = contents.appendingPathComponent("Resources/\(name).bundle")
            if let bundle = Bundle(url: url) { return bundle }
        }
        return Bundle.module
    }()
}

public enum StudioMessage: ExpressibleByStringLiteral, Sendable {
    case key(String, [Self])
    case verbatim(String)

    public init(stringLiteral key: String) {
        self.init(key)
    }

    public init(_ key: String, _ arguments: String...) {
        self = .key(key, arguments.map(Self.verbatim))
    }

    public static func field(_ name: String, _ issue: Self) -> Self {
        .key("%@: %@", [.verbatim(name), issue])
    }

    public static func error(_ error: any Error) -> Self {
        (error as? MCPFailure)?.message ?? .verbatim(error.localizedDescription)
    }

    public func resolved(in language: StudioLanguage) -> String {
        switch self {
        case .verbatim(let value): value
        case .key(let key, let arguments):
            language.format(key, arguments: arguments.map { $0.resolved(in: language) })
        }
    }
}
