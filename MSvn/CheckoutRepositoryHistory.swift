#if os(macOS)
import Foundation
import Observation

@Observable final class CheckoutRepositoryHistory {
    private static let key = "recentCheckoutRepositoryURLs"
    private static let limit = 20
    private let defaults: UserDefaults
    private(set) var addresses: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        addresses = defaults.stringArray(forKey: Self.key) ?? []
    }

    func record(_ url: URL) {
        let address = url.absoluteString
        var recent = addresses.filter { $0 != address }
        recent.insert(address, at: 0)
        addresses = Array(recent.prefix(Self.limit))
        defaults.set(addresses, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
        addresses.removeAll()
    }
}
#endif
