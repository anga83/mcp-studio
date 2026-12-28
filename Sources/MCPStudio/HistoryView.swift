import MCPCore
import SwiftUI

struct RunDetails: View {
    @Environment(\.studioLanguage) private var t
    let run: Run
    let heading: String
    let outputSchema: JSON?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(heading).font(.headline).lineLimit(1)
                if let category = run.category {
                    Text(t(category)).font(.caption.weight(.medium)).foregroundStyle(.orange).lineLimit(1)
                } else {
                    Label(t("Erfolgreich"), systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.studioTint)
                }
                Text(run.elapsed.formatted(.number.precision(.fractionLength(2)).locale(t.locale)) + " s")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 3)
                PopoverInspector(title: t("Gesendeter Request"), systemImage: "arrow.up.doc", json: run.request)
                    .labelStyle(.iconOnly).help(t("Gesendeten Request anzeigen"))
                if let outputSchema {
                    PopoverInspector(title: t("Ausgabeschema"), systemImage: "list.bullet.indent", json: outputSchema)
                        .labelStyle(.iconOnly).help(t("Deklariertes Ausgabeschema ansehen"))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
            Divider()
            if let message = run.message {
                Text(message.resolved(in: t)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
            if let raw = run.response {
                Inspector(payload: run.payload ?? raw, raw: raw, minimum: 65,
                          previews: ContentPreview.parse(raw, language: t), scrollContext: run.id)
            } else {
                Spacer()
            }
        }
    }
}

struct HistoryView: View {
    @Environment(\.studioLanguage) private var t
    let runs: [Run]
    @StudioState private var selected: UUID?

    private var chosen: Run? { runs.first { $0.id == selected } ?? runs.last }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(t("Sitzungsverlauf"), systemImage: "clock.arrow.circlepath")
                    .font(.title2.weight(.semibold))
                Spacer()
                Text(t(runs.count == 1 ? "%lld Request" : "%lld Requests", runs.count))
                    .foregroundStyle(.secondary).font(.callout.monospacedDigit())
            }
            .padding(18)
            Divider()
            if let chosen {
                VSplitView {
                    List(selection: $selected) {
                        ForEach(runs.reversed()) { run in
                            HStack {
                                Image(systemName: run.category == nil ? "checkmark.circle" : run.cancelled ? "stop.circle" : "exclamationmark.circle")
                                    .foregroundStyle(run.category == nil ? Color.studioTint : .orange)
                                    .accessibilityHidden(true)
                                Text(run.item.title).lineLimit(1)
                                Spacer()
                                Text(run.time, format: .dateTime.hour().minute().second())
                                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                            .tag(run.id)
                        }
                    }
                    .frame(minHeight: 130, idealHeight: 185)
                    .listStyle(.inset)
                    RunDetails(run: chosen, heading: chosen.item.title, outputSchema: chosen.item.outputSchema)
                        .frame(minHeight: 180, maxHeight: .infinity)
                        .layoutPriority(1)
                }
                .onAppear { if selected == nil { selected = runs.last?.id } }
            } else {
                ContentUnavailableView(t("Noch keine Requests"), systemImage: "clock",
                                       description: Text(t("Aufrufe und Antworten dieses Servers erscheinen hier.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
