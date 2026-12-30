import SightsAndSoundsKit
import SwiftUI

extension BrowseModel {
    func sidebarHits(for search: SidebarTagSearch) -> [SidebarTagSearch.Hit] {
        SidebarTagSearch.hits(
            search.text, index: tagSearchIndex, offeredFlags: counts.offeredFlags,
            categories: vocabulary.map(\.category))
    }

    /// Return, or a click on a row, in whichever list is up.
    func choose(row: Int, in search: inout SidebarTagSearch) {
        if let picked = search.picked {
            let choices = SidebarTagSearch.choices(search.text, slot: filter.slot(of: picked.term))
            guard choices.indices.contains(row) else { return }
            switch choices[row] {
            case .slot(let slot): filter.setSlot(slot, for: picked.term)
            case .clear: filter.setSlot(nil, for: picked.term)
            }
            search.clear()
        } else {
            let hits = sidebarHits(for: search)
            guard hits.indices.contains(row) else { return }
            search.pick(hits[row], slot: filter.slot(of: hits[row].term))
        }
    }

    func rowCount(in search: SidebarTagSearch) -> Int {
        guard let picked = search.picked else { return sidebarHits(for: search).count }
        return SidebarTagSearch.choices(search.text, slot: filter.slot(of: picked.term)).count
    }
}

/// "Search all tags", at the top of the sidebar. The keyboard stays in
/// the field: the arrows walk the list under it, Return takes the lit
/// row, Esc goes back a step.
struct SidebarTagField: View {
    @Environment(BrowseModel.self) private var model
    @Binding var search: SidebarTagSearch
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(Theme.ui(10))
                .foregroundStyle(Theme.Text.disabled)
            if let picked = search.picked {
                Text(picked.name)
                    .font(Theme.ui(11.5, .medium))
                    .foregroundStyle(Theme.Accent.amber)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            TextField(search.picked == nil ? "Search all tags" : "is…", text: typed)
                .textFieldStyle(.plain)
                .font(Theme.ui(11.5))
                .foregroundStyle(Theme.Text.secondary)
                .focused($focused)
                .onSubmit { choose() }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.escape) { search.back() ? .handled : .ignored }
                // Beside the submit, not instead of it: after an arrow the
                // field editor can be out of editing, and the first Return
                // then only woke it.
                .onKeyPress(.return) {
                    guard search.isActive else { return .ignored }
                    choose()
                    return .handled
                }
            if search.isActive {
                Button {
                    search.clear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Theme.ui(10))
                        .foregroundStyle(Theme.Text.meta)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .help("Clear")
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(Theme.Surface.well)
                .stroke(
                    focused ? Theme.Border.activeControl : Theme.Border.standard,
                    lineWidth: focused ? 2 : 1))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        // A click on a hit takes the keyboard with it to the second list.
        .onChange(of: search.picked) { _, picked in if picked != nil { focused = true } }
    }

    private var typed: Binding<String> {
        Binding(get: { search.text }, set: { search.type($0) })
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard search.isActive else { return .ignored }
        search.move(delta, count: model.rowCount(in: search))
        return .handled
    }

    private func choose() {
        guard search.isActive else { return }
        model.choose(row: search.highlighted, in: &search)
    }
}

/// The list under the field: the hits, or what to do with the one picked.
struct SidebarTagResults: View {
    @Environment(BrowseModel.self) private var model
    @Binding var search: SidebarTagSearch

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if let picked = search.picked {
                        choices(for: picked)
                    } else {
                        hits
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 9)
                .padding(.bottom, 16)
            }
            .onChange(of: search.highlighted) { _, row in proxy.scrollTo(row) }
        }
    }

    @ViewBuilder private var hits: some View {
        let hits = model.sidebarHits(for: search)
        if hits.isEmpty {
            SidebarSectionLabel("Nothing matches")
        }
        ForEach(Array(hits.enumerated()), id: \.element.id) { row, hit in
            line(row) { hitLabel(hit) }
                .help("Choose whether \(hit.name) is optional, required or excluded")
        }
    }

    @ViewBuilder private func choices(for picked: SidebarTagSearch.Hit) -> some View {
        let slot = model.filter.slot(of: picked.term)
        let choices = SidebarTagSearch.choices(search.text, slot: slot)
        SidebarSectionLabel(choices.isEmpty ? "Optional, Required or Excluded" : "Filter by \(picked.name)")
        ForEach(Array(choices.enumerated()), id: \.element) { row, choice in
            line(row) { choiceLabel(choice, current: slot) }
        }
    }

    private func line(_ row: Int, @ViewBuilder label: () -> some View) -> some View {
        Button {
            model.choose(row: row, in: &search)
        } label: {
            HStack(spacing: 6) { label() }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .highlightedSuggestion(row == search.highlighted)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(row == search.highlighted ? .isSelected : [])
        .id(row)
    }

    @ViewBuilder private func hitLabel(_ hit: SidebarTagSearch.Hit) -> some View {
        if let slot = model.filter.slot(of: hit.term) {
            FilterSlotChip(slot: slot, size: 12)
        } else {
            Circle()
                .fill(hit.colorIndex.map(Theme.categoryHue) ?? Theme.Text.disabled)
                .frame(width: 6, height: 6)
                .frame(width: 12)
        }
        Text(hit.name)
            .font(Theme.ui(12))
            .foregroundStyle(Theme.Text.primary)
            .lineLimit(1)
            .truncationMode(.middle)
        if let alias = hit.alias {
            Text("(\(alias))")
                .font(Theme.ui(11))
                .foregroundStyle(Theme.Text.quaternary)
                .lineLimit(1)
        }
        Spacer(minLength: 6)
        Text(hit.group)
            .font(Theme.ui(10))
            .foregroundStyle(Theme.Text.tertiary)
            .lineLimit(1)
    }

    @ViewBuilder private func choiceLabel(
        _ choice: SidebarTagSearch.Choice, current: MediaFilter.TagSlot?
    ) -> some View {
        if case .slot(let slot) = choice {
            FilterSlotChip(slot: slot, size: 12)
            Text(slot.legend).font(Theme.ui(12)).foregroundStyle(Theme.Text.primary)
            Spacer(minLength: 6)
            if slot == current {
                Image(systemName: "checkmark").font(Theme.ui(9, .bold)).foregroundStyle(Theme.Accent.amber)
            }
        } else {
            Image(systemName: "xmark").font(Theme.ui(9)).foregroundStyle(Theme.Text.meta).frame(width: 12)
            Text(choice.title).font(Theme.ui(12)).foregroundStyle(Theme.Text.primary)
            Spacer(minLength: 6)
        }
    }
}
