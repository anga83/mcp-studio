import MCPCore
import SwiftUI

enum LanguagePreference: String, CaseIterable, Identifiable {
    case system, german, english

    var id: String { rawValue }

    var language: StudioLanguage {
        switch self {
        case .system: .system()
        case .german: .german
        case .english: .english
        }
    }

    func title(in language: StudioLanguage) -> String {
        switch self {
        case .system: language("Systemsprache")
        case .german: "Deutsch"
        case .english: "English"
        }
    }
}

private enum StudioLanguageKey: EnvironmentKey {
    static var defaultValue: StudioLanguage { .system() }
}

extension EnvironmentValues {
    var studioLanguage: StudioLanguage {
        get { self[StudioLanguageKey.self] }
        set { self[StudioLanguageKey.self] = newValue }
    }
}

struct StudioSettings: View {
    @Binding var preference: LanguagePreference
    @Binding var showDemo: Bool
    @Environment(\.studioLanguage) private var t

    var body: some View {
        Form {
            Picker(t("Sprache"), selection: $preference) {
                ForEach(LanguagePreference.allCases) { option in
                    Text(option.title(in: t)).tag(option)
                }
            }
            Toggle(t("Demo-Server anzeigen"), isOn: $showDemo)
        }
        .padding(22)
        .frame(width: 350)
    }
}
