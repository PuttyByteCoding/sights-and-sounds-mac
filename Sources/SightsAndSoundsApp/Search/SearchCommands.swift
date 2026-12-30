import AppKit
import SwiftUI
import SightsAndSoundsKit

/// The item the Search menu acts on, published by the focused window:
/// the playing item when a player is up, else the grid's single
/// selection (spec 17, decision 5).
struct SearchSubjectRef: Equatable {
    let libraryID: UUID
    let itemID: UUID
}

struct SearchSubjectFocusKey: FocusedValueKey {
    typealias Value = SearchSubjectRef
}

extension FocusedValues {
    var searchSubject: SearchSubjectRef? {
        get { self[SearchSubjectFocusKey.self] }
        set { self[SearchSubjectFocusKey.self] = newValue }
    }
}

/// The web search URL: the template's `{query}` takes the string,
/// percent-encoded so quotes, spaces and ampersands survive. A template
/// without the placeholder gets the query appended.
enum SearchWebURL {
    static let placeholder = "{query}"

    static func resolve(template: String, query: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let trimmed = template.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let text = trimmed.contains(placeholder)
            ? trimmed.replacingOccurrences(of: placeholder, with: encoded)
            : trimmed + encoded
        guard let url = URL(string: text), let scheme = url.scheme, !scheme.isEmpty, url.host != nil
        else { return nil }
        return url
    }
}

/// Opens a URL in Firefox when it is installed, else wherever the
/// system sends it. Returns whether Firefox took it.
enum FirefoxLauncher {
    static var appURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.mozilla.firefox")
    }

    @discardableResult
    static func open(_ url: URL) -> Bool {
        if let app = appURL {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        NSWorkspace.shared.open(url)
        return false
    }
}

/// The Search menu (spec 17, decision 5). Every command builds the
/// string from the library's recipe and the subject; none is enabled
/// without a subject.
struct SearchMenuCommands: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.searchSubject) private var subject
    @FocusedValue(\.browseModel) private var browse

    var body: some View {
        ForEach(SearchCommand.allCases, id: \.self) { command in
            Button(command.title) {
                SearchActions(app: model, browse: browse, subject: subject) { openWindow(id: "aux", value: $0) }
                    .run(command)
            }
            .keyboardShortcut(command.key, modifiers: [.command, .shift])
        }
        .disabled(subject == nil)
    }
}

/// What the Search menu holds, and the palette with it.
enum SearchCommand: CaseIterable {
    case copyString, bookmarks, web

    var title: String {
        switch self {
        case .copyString: "Copy Search String"
        case .bookmarks: "Search Firefox Bookmarks"
        case .web: "Search the Web in Firefox"
        }
    }

    var key: KeyEquivalent {
        switch self {
        case .copyString: "c"
        case .bookmarks: "b"
        case .web: "f"
        }
    }
}

/// A search command at work on one item.
@MainActor
struct SearchActions {
    let app: AppModel
    let browse: BrowseModel?
    let subject: SearchSubjectRef?
    let openWindow: (AuxWindowRequest) -> Void

    func run(_ command: SearchCommand) {
        switch command {
        case .copyString: copyString()
        case .bookmarks: searchBookmarks()
        case .web: searchWeb()
        }
    }

    /// The string for the subject, or the reason there is none — shown
    /// in the footer either way, so a silent shortcut never happens.
    private enum Built {
        case string(String)
        case problem(String)
    }

    private func buildString() async -> Built {
        guard let subject else { return .problem("Nothing to search for.") }
        // The focused window's own service when the subject is its
        // library's: that library may be one another Mac holds, which
        // the app has no database for.
        let service: (any LibraryService)? = browse.flatMap { $0.libraryID == subject.libraryID ? $0.service : nil }
            ?? (try? app.library(for: subject.libraryID)).map { LocalLibraryService(library: $0) }
        guard let service else { return .problem("Nothing to search for.") }
        do {
            let context = try await service.searchContext(itemID: subject.itemID)
            let recipe = context.formats.defaultFormat ?? .empty
            guard !recipe.parts.isEmpty else {
                return .problem("The default search format has no parts yet — set one up in Settings › Search String.")
            }
            guard let item = context.subject else {
                return .problem("The item is gone.")
            }
            let string = SearchStringBuilder.string(recipe: recipe, subject: item)
            return string.isEmpty ? .problem("The recipe yields nothing for this item.") : .string(string)
        } catch {
            return .problem("\(error)")
        }
    }

    private func copyString() {
        let browse = browse
        Task {
            switch await buildString() {
            case .string(let string):
                Clipboard.copy(string)
                browse?.showSearchNotice("Copied: \(string)")
            case .problem(let reason):
                browse?.showSearchNotice(reason)
            }
        }
    }

    private func searchWeb() {
        let browse = browse
        Task {
            switch await buildString() {
            case .string(let string):
                guard let url = SearchWebURL.resolve(
                    template: AppSettingsStore.shared.current.webSearchURL, query: string)
                else {
                    browse?.showSearchNotice("The web search URL in Settings › Search String is not a URL.")
                    return
                }
                let inFirefox = FirefoxLauncher.open(url)
                browse?.showSearchNotice(
                    inFirefox
                        ? "Searching: \(string)"
                        : "Firefox is not installed — opened in the default browser: \(string)")
            case .problem(let reason):
                browse?.showSearchNotice(reason)
            }
        }
    }

    private func searchBookmarks() {
        guard let subject else { return }
        openWindow(AuxWindowRequest(
            libraryID: subject.libraryID, kind: .bookmarkSearch, itemIDs: [subject.itemID]))
    }
}
