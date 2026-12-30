import Foundation

/// What the command palette remembers between launches: the commands
/// last chosen, and the words added to them.
public struct PaletteMemory: Codable, Equatable, Sendable {
    /// More than the palette shows. A command that belongs to one
    /// library, a tag of it say, is passed over in the others, and there
    /// are still enough left to fill the list there.
    public static let recentsKept = 40

    /// The commands chosen, latest first. Each is the ids of the steps
    /// that led to it: a tag, then what to do with it.
    public private(set) var recents: [[String]]

    /// Words added to a command, by its id.
    public private(set) var keywords: [String: [String]]

    public init(recents: [[String]] = [], keywords: [String: [String]] = [:]) {
        self.recents = recents
        self.keywords = keywords
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recents = container.lenient([[String]].self, forKey: .recents) ?? []
        keywords = container.lenient([String: [String]].self, forKey: .keywords) ?? [:]
    }

    public mutating func remember(_ path: [String]) {
        guard !path.isEmpty else { return }
        recents.removeAll { $0 == path }
        recents.insert(path, at: 0)
        recents = Array(recents.prefix(Self.recentsKept))
    }

    /// The words as typed, commas between them. None takes the entry away.
    public mutating func setKeywords(_ typed: String, for id: String) {
        var words: [String] = []
        for word in typed.split(separator: ",") {
            let word = word.trimmingCharacters(in: .whitespaces)
            if !word.isEmpty, !words.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                words.append(word)
            }
        }
        keywords[id] = words.isEmpty ? nil : words
    }
}
