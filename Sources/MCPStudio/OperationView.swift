import MCPCore
import SwiftUI

struct OperationView: View {
    @Environment(\.studioLanguage) private var t
    private enum RequestTab: String, CaseIterable, Identifiable {
        case form = "Formular", json = "JSON", definition = "Definition"
        var id: String { rawValue }
    }

    let item: CatalogItem
    let model: StudioModel
    @StudioState private var draft = "{}"
    @StudioState private var tab = RequestTab.form
    @StudioState private var validation: StudioMessage?
    @StudioState private var uriValues: [String: String] = [:]
    @StudioState private var manualURI = ""
    @StudioState private var useManualURI = false

    private var isRunning: Bool { model.runningItem?.id == item.id }
    private var latestRun: Run? { model.runs.last { $0.item.id == item.id } }
    private var schema: JSON? {
        if item.kind == .prompts {
            let arguments = item.raw["arguments"]?.array ?? []
            var fields: [String: JSON] = [:]
            var required: [JSON] = []
            for argument in arguments {
                guard let name = argument["name"]?.string else { continue }
                fields[name] = .object(["type": .string("string"), "description": argument["description"] ?? .null])
                if argument["required"]?.bool == true { required.append(.string(name)) }
            }
            return .object(["type": .string("object"), "properties": .object(fields), "required": .array(required)])
        }
        return item.inputSchema
    }
    private var parsed: [String: JSON]? { (try? JSON.parse(draft))?.object }
    private var fields: [String: JSON] { schema?["properties"]?.object ?? [:] }
    private var required: Set<String> { Set(schema?["required"]?.array?.compactMap(\.string) ?? []) }

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider()
            VSplitView {
                requestPanel.frame(minHeight: 226, idealHeight: 330, maxHeight: .infinity)
                results.frame(minHeight: 180, maxHeight: .infinity).layoutPriority(1)
            }
        }
        .onChange(of: draft) { _, _ in validation = nil }
        .onChange(of: manualURI) { _, _ in validation = nil }
        .onChange(of: uriValues) { _, _ in validation = nil }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: item.kind.icon)
                    .foregroundStyle(Color.studioTint)
                    .accessibilityHidden(true)
                Text(item.title).font(.system(size: 24, weight: .semibold)).textSelection(.enabled)
                Spacer(minLength: 0)
                if let effect = item.effect {
                    Label(t(effect.rawValue), systemImage: effectIcon(effect))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(effectColor(effect))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(effectColor(effect).opacity(0.1), in: Capsule())
                        .help(t("Einstufung laut Tool-Metadaten des Servers"))
                }
            }
            if item.title != item.key {
                Text(item.key).font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let description = item.description {
                Text(description)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .help(description)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 15)
    }

    private var requestPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(t("Request")).font(.headline)
                Spacer()
                Picker(t("Request-Ansicht"), selection: $tab) {
                    Text(t(RequestTab.form.rawValue)).tag(RequestTab.form)
                    if schema != nil { Text(t(RequestTab.json.rawValue)).tag(RequestTab.json) }
                    Text(t(RequestTab.definition.rawValue)).tag(RequestTab.definition)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                if isRunning {
                    ProgressView().controlSize(.small)
                    Button(t("Abbrechen"), action: model.cancelRun)
                } else {
                    Button(action: submit) { Label(t(actionTitle), systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: [.command])
                        .disabled(!model.connected || model.runningItem != nil)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if let validation {
                Label(validation.resolved(in: t), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange).font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            switch tab {
            case .form:
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch item.kind {
                        case .tools, .prompts: argumentForm
                        case .resources: uriLine(item.key)
                        case .resourceTemplates: templateForm
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            case .json:
                TextEditor(text: $draft)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .padding(8)
                    .accessibilityLabel(t("JSON-Argumente"))
            case .definition:
                Inspector(payload: item.raw, raw: item.raw, minimum: 110)
                    .padding(8)
            }
        }
    }

    private var argumentForm: some View {
        Group {
            if let values = parsed {
                if fields.isEmpty {
                    if item.kind == .tools, schema?["properties"] == nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(t("Dieses Tool definiert keine einzelnen Formularfelder.")).foregroundStyle(.secondary)
                            Button(t("JSON-Argumente bearbeiten")) { tab = .json }
                        }
                    } else {
                        Label(t("Keine Formularparameter"), systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    }
                }
                ForEach(fields.keys.sorted { left, right in
                    if required.contains(left) != required.contains(right) { return required.contains(left) }
                    return left.localizedStandardCompare(right) == .orderedAscending
                }, id: \.self) { key in
                    if let definition = fields[key] {
                        SchemaField(name: key, definition: definition, required: required.contains(key),
                                    value: Binding(get: { parsed?[key] }, set: { update(key, value: $0) }))
                        Divider()
                    }
                }
                let extra = values.keys.filter { fields[$0] == nil }.sorted()
                if !extra.isEmpty {
                    HStack {
                        Text(t("Weitere JSON-Argumente")).font(.callout.weight(.medium))
                        Text(extra.joined(separator: ", ")).lineLimit(1).foregroundStyle(.secondary)
                        Spacer()
                        Button(t("In JSON bearbeiten")) { tab = .json }
                    }
                }
            } else {
                Label(t("Korrigiere das Argumentobjekt im JSON-Editor."), systemImage: "exclamationmark.circle")
                Button(t("JSON-Editor öffnen")) { tab = .json }
            }
        }
    }

    private func uriLine(_ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("Ressourcen-URI")).font(.headline)
            Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
        }
    }

    private var templateForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            uriLine(item.key)
            Toggle(t("URI manuell eingeben"), isOn: $useManualURI)
            if useManualURI {
                TextField(t("Vollständige URI"), text: $manualURI).font(.system(.body, design: .monospaced))
            } else {
                ForEach(URITemplate.variables(in: item.key), id: \.self) { name in
                    TextField(name, text: Binding(get: { uriValues[name, default: ""] }, set: { uriValues[name] = $0 }))
                }
                if let uri = URITemplate.expand(item.key, values: uriValues) {
                    Text(uri).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            if let run = latestRun {
                RunDetails(run: run, heading: t("Antwort"), outputSchema: item.outputSchema)
            } else {
                HStack {
                    Text(t("Antwort")).font(.headline)
                    Spacer()
                    if let schema = item.outputSchema {
                        PopoverInspector(title: t("Ausgabeschema"), systemImage: "list.bullet.indent", json: schema)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 10)
                Divider()
                ContentUnavailableView(
                    t(isRunning ? "Request läuft …" : "Noch keine Antwort"),
                    systemImage: "arrow.down.doc",
                    description: Text(t(isRunning ? "Die Antwort erscheint hier, sobald der Server sie sendet." : "Sende einen Request, um das Ergebnis zu untersuchen."))
                )
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var actionTitle: String {
        switch item.kind {
        case .tools: "Ausführen"
        case .resources, .resourceTemplates: "Ressource lesen"
        case .prompts: "Prompt abrufen"
        }
    }

    private func submit() {
        let args: [String: JSON]
        if schema != nil {
            guard let parsed else { validation = "Die Argumente müssen ein gültiges JSON-Objekt sein."; tab = .json; return }
            let missing = required.subtracting(parsed.keys).sorted()
            guard missing.isEmpty else { validation = StudioMessage("Pflichtfelder fehlen: %@", missing.joined(separator: ", ")); return }
            for (name, value) in parsed {
                if let definition = fields[name], let issue = SchemaField.problem(value, definition: definition) {
                    validation = StudioMessage.field(name, issue)
                    return
                }
            }
            args = parsed
        } else { args = [:] }
        let uri = useManualURI ? manualURI : URITemplate.expand(item.key, values: uriValues)
        if item.kind == .resourceTemplates, uri?.isEmpty != false {
            validation = "Fülle die URI-Parameter aus oder gib die URI manuell ein."
            return
        }
        validation = nil
        model.run(item, arguments: args, uri: uri)
    }

    private func update(_ key: String, value: JSON?) {
        guard var values = parsed else { return }
        values[key] = value
        draft = JSON.object(values).text()
    }

    private func effectIcon(_ effect: CatalogItem.Effect) -> String {
        switch effect {
        case .readOnly: "eye"
        case .write: "pencil"
        case .destructive: "exclamationmark.triangle"
        case .unspecified: "questionmark.circle"
        }
    }

    private func effectColor(_ effect: CatalogItem.Effect) -> Color {
        switch effect {
        case .readOnly: .studioTint
        case .write, .destructive: .orange
        case .unspecified: .secondary
        }
    }
}

private struct SchemaField: View {
    @Environment(\.studioLanguage) private var t
    let name: String
    let definition: JSON
    let required: Bool
    @Binding var value: JSON?
    @StudioState private var input = ""
    @StudioState private var editingNumber = false
    @StudioState private var invalidInput = false

    private var type: String? { definition["type"]?.string }
    private var choices: [JSON]? { definition["enum"]?.array }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(definition["title"]?.string ?? name).font(.callout.weight(.semibold))
                if definition["title"] != nil {
                    Text(name).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
                if required { Text(t("Pflichtfeld")).font(.caption).foregroundStyle(Color.studioTint) }
                if let type { Text(type).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary) }
                Spacer()
                if value != nil {
                    Button { value = nil; input = ""; invalidInput = false } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.plain).accessibilityLabel(t("%@ leeren", name)).help(t("Wert weglassen"))
                }
            }
            if let description = definition["description"]?.string { Text(description).font(.caption).foregroundStyle(.secondary) }
            editor
            if let suggested = definition["default"], value == nil {
                Button(t("Standardwert übernehmen · %@", suggested.string ?? suggested.text(pretty: false))) { value = suggested }
                    .buttonStyle(.link).font(.caption)
            }
        }
    }

    @ViewBuilder private var editor: some View {
        if let choices {
            Picker(name, selection: $value) {
                Text(t("Wert auswählen …")).tag(JSON?.none)
                ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                    Text(choice.string ?? choice.text(pretty: false)).tag(Optional(choice))
                }
            }
            .labelsHidden()
        } else {
            switch type {
            case "string":
                TextField(name, text: Binding(get: { value?.string ?? "" }, set: { value = .string($0) }),
                          prompt: Text(value == nil ? t("Wert eingeben") : ""))
                    .accessibilityLabel(name)
                if required, value == nil {
                    Button(t("Leeren Text verwenden")) { value = .string("") }.buttonStyle(.link).font(.caption)
                }
            case "boolean":
                Picker(name, selection: $value) {
                    Text(t("Wert auswählen …")).tag(JSON?.none)
                    Text("true").tag(Optional(JSON.bool(true)))
                    Text("false").tag(Optional(JSON.bool(false)))
                }.labelsHidden().fixedSize()
            case "integer", "number":
                TextField(name, text: Binding(get: {
                    invalidInput ? input : value?.text(pretty: false) ?? ""
                }, set: { text in
                    input = text
                    let candidate = try? JSON.parse(text)
                    if text.isEmpty {
                        invalidInput = false
                        value = nil
                    } else if let candidate, candidate.integer != nil || candidate.type == "Zahl" || candidate.type == "Ganzzahl" {
                        invalidInput = false
                        value = candidate
                    } else {
                        invalidInput = true
                        value = .string(text)
                    }
                }), onEditingChanged: { editingNumber = $0 })
                .font(.system(.body, design: .monospaced))
                if invalidInput || (editingNumber && value.map { Self.problem($0, definition: definition) != nil } == true) {
                    Text(t("Gib eine gültige Zahl ein.")).font(.caption).foregroundStyle(.orange)
                }
            default:
                Text(value?.text(pretty: false) ?? t("Diesen Parameter im JSON-Editor eingeben."))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .textSelection(.enabled).lineLimit(3)
            }
        }
    }

    static func problem(_ value: JSON, definition: JSON) -> StudioMessage? {
        if let choices = definition["enum"]?.array, !choices.contains(value) {
            return "Wähle einen der angegebenen Werte."
        }
        switch definition["type"]?.string {
        case "string" where value.string == nil: return "Erwartet Text."
        case "boolean" where value.bool == nil: return "Erwartet true oder false."
        case "integer" where value.type != "Ganzzahl": return "Erwartet eine Ganzzahl."
        case "number" where value.type != "Ganzzahl" && value.type != "Zahl": return "Erwartet eine Zahl."
        case "array" where value.array == nil: return "Erwartet eine Liste."
        case "object" where value.object == nil: return "Erwartet ein Objekt."
        case "null" where value != .null: return "Erwartet null."
        default: return nil
        }
    }
}
