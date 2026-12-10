#if os(macOS)
import AppKit
import Observation

@Observable
final class WorkingCopies: NSObject {
    struct RecentEntry: Codable, Identifiable {
        let path: String
        let bookmark: Data

        var id: String { path }

        var name: String {
            URL(filePath: path, directoryHint: .isDirectory).lastPathComponent
        }
    }

    private static let recentKey = "recentWorkingCopies"
    private let defaults: UserDefaults
    private(set) var recent: [RecentEntry]
    @ObservationIgnored var recentDidChange: (() -> Void)?
    @ObservationIgnored var openRecentWorkingCopy: ((URL) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        recent = defaults.data(forKey: Self.recentKey)
            .flatMap { try? PropertyListDecoder().decode([RecentEntry].self, from: $0) } ?? []
        super.init()
    }

    func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = MSvnWindowTitle.make(MSvnLocalization.text("Open Working Copy"))
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.message = MSvnLocalization.text("Choose the root folder of an existing SVN working copy.")

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        defer { url.stopAccessingSecurityScopedResource() }

        guard SVNWorkingCopyDirectory.isRoot(url) else {
            showAlert(
                title: MSvnLocalization.text("Couldn’t Open Working Copy"),
                message: MSvnLocalization.text("Choose the SVN working copy’s root folder, which contains its .svn directory.")
            )
            return nil
        }

        if !record(url) {
            showAlert(
                title: MSvnLocalization.text("Couldn’t Save Recent Working Copy"),
                message: MSvnLocalization.text("The folder will open for this session. Select it again with Open Working Copy to grant access later.")
            )
        }
        return url
    }

    func record(_ url: URL) -> Bool {
        do {
            try remember(url)
            return true
        } catch {
            return false
        }
    }

    func reopen(_ entry: RecentEntry) -> URL? {
        guard let current = recent.first(where: { $0.id == entry.id }) else { return nil }
        if let url = reopenBookmark(current) {
            return url
        }

        showAlert(
            title: MSvnLocalization.text("Couldn’t Reopen Working Copy"),
            message: MSvnLocalization.text("If the folder moved or is on a disconnected drive, use Open Working Copy to select it again.")
        )
        return nil
    }

    func reopenLastAtStartup() -> URL? {
        recent.first.flatMap { reopenBookmark($0, options: [.withSecurityScope, .withoutUI, .withoutMounting]) }
    }

    // Scene restoration can provide the path without its original security scope.
    func startReadAccess(to folder: URL) -> URL? {
        if folder.startAccessingSecurityScopedResource() { return folder }
        let path = folder.standardizedFileURL.pathComponents
        guard let entry = recent.first(where: { URL(filePath: $0.path).standardizedFileURL.pathComponents == path }),
              let url = resolve(entry, options: [.withSecurityScope, .withoutUI, .withoutMounting])?.url,
              url.standardizedFileURL.pathComponents == path,
              url.startAccessingSecurityScopedResource() else { return nil }
        return url
    }

    private func reopenBookmark(_ entry: RecentEntry, options: URL.BookmarkResolutionOptions = .withSecurityScope) -> URL? {
        guard let (url, isStale) = resolve(entry, options: options), url.startAccessingSecurityScopedResource() else { return nil }
        defer { url.stopAccessingSecurityScopedResource() }

        guard SVNWorkingCopyDirectory.isRoot(url) else { return nil }
        if isStale || url.path(percentEncoded: false) != entry.path {
            try? remember(url, replacing: entry.path)
        } else {
            addRecent(entry)
        }
        return url
    }

    private func resolve(_ entry: RecentEntry, options: URL.BookmarkResolutionOptions) -> (url: URL, isStale: Bool)? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: entry.bookmark,
            options: options,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        return (url, isStale)
    }

    @objc func clearRecent() {
        recent.removeAll()
        defaults.removeObject(forKey: Self.recentKey)
        recentDidChange?()
    }

    @objc func selectRecent(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String,
              let entry = recent.first(where: { $0.id == path }),
              let url = reopen(entry) else { return }
        openRecentWorkingCopy?(url)
    }

    func menuTitle(for entry: RecentEntry) -> String {
        recent.contains { $0.path != entry.path && $0.name == entry.name } ? entry.path : entry.name
    }

    private func remember(_ url: URL, replacing oldPath: String? = nil) throws {
        let bookmark = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
        addRecent(RecentEntry(path: url.path(percentEncoded: false), bookmark: bookmark), replacing: oldPath)
    }

    private func addRecent(_ entry: RecentEntry, replacing oldPath: String? = nil) {
        var entries = recent.filter { $0.path != entry.path && $0.path != oldPath }
        entries.insert(entry, at: 0)
        recent = Array(entries.prefix(10))
        if let data = try? PropertyListEncoder().encode(recent) {
            defaults.set(data, forKey: Self.recentKey)
        }
        recentDidChange?()
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = MSvnWindowTitle.make(title)
        alert.informativeText = message
        alert.runModal()
    }
}
#endif
