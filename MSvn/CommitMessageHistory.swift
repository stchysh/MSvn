#if os(macOS)
import Foundation
import Observation

@Observable final class CommitMessageHistory {
    private static let key = "recentCommitMessages"
    private let defaults: UserDefaults
    private var storage: [String: [String]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        storage = defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
    }

    var count: Int { storage.values.reduce(0) { $0 + $1.count } }

    func messages(for repository: URL) -> [String] {
        storage[repository.absoluteString] ?? []
    }

    func record(_ message: String, for repository: URL) {
        var messages = messages(for: repository).filter { $0 != message }
        messages.insert(message, at: 0)
        storage[repository.absoluteString] = Array(messages.prefix(20))
        defaults.set(storage, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
        storage.removeAll()
    }
}
#endif
