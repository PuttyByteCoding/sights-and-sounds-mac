import SwiftUI
import SightsAndSoundsKit

/// What the player knows of where the shown item's file came from.
struct ItemOrigin: Equatable {
    /// Nil when the file has not been examined, or not read yet.
    var summary: SignalSummary?
    /// The library has answered for this item.
    var isRead = false
    /// Why the last request to examine this file came to nothing.
    var problem: String?
}

/// Where the file on screen came from and what has been done to it, as a
/// panel in the player's right rail. An origin is an opinion and is
/// worded as one, with its confidence beside it; a click on a line opens
/// the readings that say so.
struct OriginPanel: View {
    @Environment(PlayerModel.self) private var model
    /// The lines whose reasons are open, by category.
    @State private var open: Set<String> = []
    @State private var contentHeight: CGFloat = 0

    /// Past this the lines scroll: with several open, the reasons would
    /// otherwise take the tags' share of the rail.
    static let tallest: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Origin").modifier(Theme.sectionLabel())
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            if let summary = model.origin.summary {
                if summary.isEmpty {
                    note("Examined. Nothing in it says where it came from.")
                } else {
                    lines(of: summary)
                }
                if model.isExaminingOrigin { note("Still examining this file…") }
            } else if model.isExaminingOrigin {
                note("Examining this file… Its progress is in Background Tasks.")
            } else if model.origin.isRead {
                note(model.origin.problem ?? "This file has not been examined yet.")
                Button("Examine This File") { model.examineOrigin() }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .help("Work out where this file came from, from its picture, sound and frame timing")
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.item?.id) { open = [] }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Theme.ui(12))
            .foregroundStyle(Theme.Text.meta)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
    }

    /// As tall as its lines, up to `tallest`. A scroll view has no height
    /// of its own, so it is given the one its content measures.
    private func lines(of summary: SignalSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(summary.origins) { row($0, isOrigin: true) }
                ForEach(summary.history) { row($0, isOrigin: false) }
            }
            .padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        }
        .frame(height: min(contentHeight, Self.tallest))
    }

    private func row(_ line: SignalSummary.Line, isOrigin: Bool) -> some View {
        let isOpen = open.contains(line.id)
        return VStack(alignment: .leading, spacing: 3) {
            Button {
                if isOpen { open.remove(line.id) } else { open.insert(line.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(Theme.ui(9))
                        .foregroundStyle(Theme.Text.quaternary)
                        .frame(width: 10)
                        .opacity(line.evidence.isEmpty ? 0 : 1)
                    Text(line.phrase)
                        .font(Theme.ui(12, isOrigin ? .semibold : .regular))
                        .foregroundStyle(isOrigin ? Theme.Text.primary : Theme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if line.showsConfidence {
                        Text(String(format: "%.0f%%", line.confidence * 100))
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.Text.meta)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(line.evidence.isEmpty)
            .help(line.evidence.isEmpty ? "" : isOpen ? "Hide the reasons" : "Show the reasons")
            .accessibilityValue(line.evidence.isEmpty ? "" : isOpen ? "Reasons shown" : "Reasons hidden")
            if isOpen {
                ForEach(line.evidence, id: \.self) { reason in
                    Text(reason)
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.Text.meta)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 16)
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 12)
    }
}

extension SignalSummary.Line {
    /// A fact needs none, and "unknown" has nothing to be sure of.
    var showsConfidence: Bool { !isFact && category != "Unknown" }
}
