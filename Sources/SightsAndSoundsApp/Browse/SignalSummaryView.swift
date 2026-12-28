import SwiftUI
import SightsAndSoundsKit

/// What the Media Signal sweep concluded about an item. It was shown on
/// the duplicate compare screen, which is gone; no window shows it now.
/// It is kept, with the service call behind it, until it has a new place.
///
/// Origins are opinions and are worded as such; hovering a line lists the
/// readings behind it.
struct SignalSummaryView: View {
    @Environment(BrowseModel.self) private var model
    let item: MediaItem

    @State private var summary: SignalSummary?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let summary, !summary.isEmpty {
                ForEach(summary.origins) { line(for: $0, emphasized: true) }
                ForEach(summary.history) { line(for: $0, emphasized: false) }
            } else if loaded {
                Text("Not examined yet. Run Media Signal in Background Tasks.")
                    .font(Theme.ui(10))
                    .foregroundStyle(Theme.Text.quaternary)
            }
        }
        .task(id: item.id) { await load() }
    }

    private func line(for line: SignalSummary.Line, emphasized: Bool) -> some View {
        HStack {
            Text(line.phrase)
                .font(Theme.ui(10.5, emphasized ? .semibold : .regular))
                .foregroundStyle(emphasized ? Theme.Text.secondary : Theme.Text.meta)
                .lineLimit(1)
            Spacer()
            if !line.isFact, line.category != "Unknown" {
                Text(String(format: "%.0f%%", line.confidence * 100))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.Text.quaternary)
            }
        }
        .help(line.evidence.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
        .accessibilityHint(line.evidence.joined(separator: ". "))
    }

    private func load() async {
        summary = try? await model.service.signalSummary(itemID: item.id)
        loaded = true
    }
}
