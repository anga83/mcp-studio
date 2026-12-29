import AppKit
import ImageIO
import MCPCore
import SwiftUI
import UniformTypeIdentifiers

struct Inspector: View {
    @Environment(\.studioLanguage) private var t
    private enum Mode: String, CaseIterable, Identifiable {
        case schema = "Schema", json = "JSON"
        var id: String { rawValue }
    }

    let payload: JSON
    let raw: JSON
    var minimum: CGFloat = 110
    var previews: [ContentPreview] = []
    var scrollContext: UUID?
    @StudioState private var mode = Mode.schema
    @StudioState private var enlargedImage: EnlargedImage?
    @StudioState private var exportError: String?
    @StudioState private var feedback = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker(t("Datenansicht"), selection: $mode) {
                    ForEach(Mode.allCases) { Text(t($0.rawValue)).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
                if !feedback.isEmpty {
                    Text(t(feedback)).font(.caption).foregroundStyle(.secondary)
                }
                Menu {
                    Button(t("Ansicht kopieren")) { copy(mode == .json ? raw.text() : payload.text()) }
                    Button(t("JSON exportieren …")) { export(raw.text(), type: .json, name: t("mcp-antwort.json")) }
                    ForEach(csvOptions, id: \.name) { option in
                        Button(option.name.isEmpty ? t("CSV exportieren …") : t("%@ als CSV exportieren …", option.name)) {
                            export(option.data, type: .commaSeparatedText, name: t("mcp-daten.csv"))
                        }
                    }
                } label: { Label(t("Datenaktionen"), systemImage: "ellipsis.circle") }
                .labelStyle(.iconOnly)
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(t("Kopieren oder exportieren"))
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            Divider()
            if mode == .json {
                ScrollView([.vertical, .horizontal]) {
                    Text(raw.text())
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.topLeading)
                .id(ScrollIdentity(value: raw, context: scrollContext))
                .frame(minHeight: minimum, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(previews) { preview in
                            previewCard(preview)
                        }
                        JSONTree(name: t("Ergebnis"), value: payload, expanded: true)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.topLeading)
                .id(ScrollIdentity(value: payload, context: scrollContext))
                .frame(minHeight: minimum, maxHeight: .infinity)
            }
        }
        .background(Color.studioSurface)
        .sheet(item: $enlargedImage) { preview in
            imageSheet(preview)
        }
        .alert(t("Export fehlgeschlagen"), isPresented: exportFailure(inImageSheet: false)) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .onChange(of: raw) { _, _ in feedback = "" }
    }

    private var csvOptions: [CSVOption] {
        if let csv = payload.csv { return [CSVOption(name: "", data: csv)] }
        return (payload.object ?? [:]).keys.sorted().compactMap { key in
            payload[key]?.csv.map { CSVOption(name: key, data: $0) }
        }
    }

    private struct CSVOption {
        let name: String
        let data: String
    }

    private struct ScrollIdentity: Hashable {
        let value: JSON
        let context: UUID?
    }

    private struct EnlargedImage: Identifiable {
        let id: String
        let label: String
        let image: NSImage
        let data: Data
        let mimeType: String
    }

    private func previewCard(_ preview: ContentPreview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(preview.label, systemImage: preview.symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.studioTint)
            if let text = preview.text {
                Text(String(text.prefix(8_000)))
                    .font(.callout)
                    .lineLimit(12)
                    .textSelection(.enabled)
                    .contextMenu { Button(t("Text kopieren")) { copy(text) } }
            } else if let mime = preview.mimeType, mime.lowercased().hasPrefix("image/"),
                      let blob = preview.blob, let data = Data(base64Encoded: blob) {
                if let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: 420, maxHeight: 225)
                        .accessibilityLabel(preview.label)
                    HStack {
                        Button {
                            enlargedImage = EnlargedImage(id: preview.id, label: preview.label,
                                                          image: image, data: data, mimeType: mime)
                        } label: {
                            Label(t("Bild vergrößern"), systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        saveImageButton(data, mimeType: mime)
                    }
                } else {
                    Text(t("Das Bildformat kann in der Vorschau nicht angezeigt werden.")).font(.caption).foregroundStyle(.secondary)
                    saveImageButton(data, mimeType: mime)
                }
            }
        }
        .padding(10)
        .background(Color.studioTint.opacity(0.06), in: .rect(cornerRadius: 6))
    }

    private func imageSheet(_ preview: EnlargedImage) -> some View {
        VStack(spacing: 12) {
            Text(preview.label).font(.headline).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(nsImage: preview.image).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(preview.label)
            HStack {
                saveImageButton(preview.data, mimeType: preview.mimeType)
                Spacer()
                Button(t("Schließen")) { enlargedImage = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 800, height: 560)
        .alert(t("Export fehlgeschlagen"), isPresented: exportFailure(inImageSheet: true)) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    private func saveImageButton(_ data: Data, mimeType: String) -> some View {
        Button {
            let source = CGImageSourceCreateWithData(data as CFData, nil)
            let detectedType = source.flatMap { CGImageSourceGetType($0) }
                .flatMap { UTType($0 as String) }
            let mime = mimeType.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
            let type = detectedType ?? UTType(mimeType: mime.lowercased(), conformingTo: .image)
            let basename = t("mcp-bild")
            let name = type?.preferredFilenameExtension.map { "\(basename).\($0)" } ?? basename
            export(data, type: type, name: name)
        } label: {
            Label(t("Bild speichern …"), systemImage: "square.and.arrow.down")
        }
    }

    private func exportFailure(inImageSheet: Bool) -> Binding<Bool> {
        Binding(get: { exportError != nil && (enlargedImage != nil) == inImageSheet }, set: {
            if !$0 { exportError = nil }
        })
    }

    private func copy(_ text: String) {
        copyText(text)
        feedback = "Kopiert"
    }

    private func export(_ text: String, type: UTType, name: String) {
        export(Data(text.utf8), type: type, name: name)
    }

    private func export(_ data: Data, type: UTType?, name: String) {
        let save = NSSavePanel()
        if let type, type.preferredFilenameExtension != nil {
            save.allowedContentTypes = [type]
        }
        save.nameFieldStringValue = name
        guard save.runModal() == .OK, let url = save.url else { return }
        do { try data.write(to: url, options: .atomic); feedback = "Exportiert" }
        catch { exportError = error.localizedDescription }
    }
}

private struct JSONTree: View {
    @Environment(\.studioLanguage) private var t
    let name: String
    let value: JSON
    @StudioState var expanded = false
    @StudioState private var limit = 100

    var body: some View {
        if value.object != nil || value.array != nil {
            DisclosureGroup(isExpanded: $expanded) {
                if expanded {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if let object = value.object {
                            ForEach(object.keys.sorted().prefix(limit), id: \.self) { key in
                                JSONTree(name: key, value: object[key] ?? .null)
                            }
                        } else if let array = value.array {
                            ForEach(0..<min(array.count, limit), id: \.self) { index in
                                JSONTree(name: "[\(index)]", value: array[index])
                            }
                        }
                        if childCount > limit {
                            Button(t("Weitere %lld anzeigen", min(100, childCount - limit))) { limit += 100 }
                                .buttonStyle(.link)
                                .padding(.vertical, 4)
                        }
                    }
                    .padding(.leading, 7)
                }
            } label: {
                row(summary: t(childCount == 1 ? "%lld Eintrag" : "%lld Einträge", childCount))
            }
            .contextMenu { copyAction }
        } else {
            row(summary: value.string ?? value.text(pretty: false))
                .padding(.leading, 15)
                .contextMenu { copyAction }
        }
    }

    private var childCount: Int { value.object?.count ?? value.array?.count ?? 0 }

    private var copyAction: some View {
        Button(t("Wert kopieren")) { copyText(value.string ?? value.text()) }
    }

    private func row(summary: String) -> some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.system(.callout, design: .monospaced).weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Text(t(value.type))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(Color.studioTint)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color.studioTint.opacity(0.10), in: .rect(cornerRadius: 3))
                .fixedSize(horizontal: true, vertical: false)
            Text(summary)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .padding(.trailing, 10)
    }
}

func copyText(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
}

struct PopoverInspector: View {
    let title: String
    let systemImage: String
    let json: JSON
    @StudioState private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { Label(title, systemImage: systemImage) }
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.headline)
                    Inspector(payload: json, raw: json)
                }
                .padding(12)
                .frame(width: 540, height: 350)
            }
    }
}

struct ContentPreview: Identifiable {
    let id: String
    let label: String
    let text: String?
    let blob: String?
    let mimeType: String?
    var symbol: String { blob == nil ? "text.alignleft" : "photo" }

    static func parse(_ raw: JSON?, language t: StudioLanguage) -> [ContentPreview] {
        guard let result = raw?["result"] else { return [] }
        var previews: [ContentPreview] = []
        func add(_ value: JSON, label: String, path: String) {
            if value["type"]?.string == "resource", let resource = value["resource"] {
                add(resource, label: resource["uri"]?.string ?? t("Ressource"), path: path + ".resource")
                return
            }
            let text = value["text"]?.string
            let mime = value["mimeType"]?.string
            let image = mime?.lowercased().hasPrefix("image/") == true ? value["data"]?.string ?? value["blob"]?.string : nil
            guard text != nil || image != nil else { return }
            previews.append(ContentPreview(id: path, label: label, text: text, blob: image, mimeType: mime))
        }
        for (index, message) in (result["messages"]?.array ?? []).prefix(40).enumerated() {
            if let content = message["content"] { add(content, label: message["role"]?.string ?? t("Prompt"), path: "messages.\(index)") }
        }
        for (index, content) in (result["contents"]?.array ?? []).prefix(40).enumerated() {
            add(content, label: content["uri"]?.string ?? t("Ressource"), path: "contents.\(index)")
        }
        for (index, content) in (result["content"]?.array ?? []).prefix(40).enumerated() {
            if result["structuredContent"] != nil, let text = content["text"]?.string,
               (try? JSON.parse(text)) == result["structuredContent"] { continue }
            add(content, label: content["type"]?.string == "image" ? t("Bild") : t("Tool-Inhalt"), path: "content.\(index)")
        }
        return previews
    }
}
