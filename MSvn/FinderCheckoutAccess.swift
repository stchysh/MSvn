#if os(macOS)
import AppKit

struct FinderCheckoutAccess {
    private static let defaultsKey = "finderCheckoutFolderBookmarks"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func canWrite(to folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            && FileManager.default.isWritableFile(atPath: folder.path(percentEncoded: false))
    }

    static func canRead(from folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            && FileManager.default.isReadableFile(atPath: folder.path(percentEncoded: false))
            && FileManager.default.isExecutableFile(atPath: folder.path(percentEncoded: false))
    }

    static func contains(_ destination: URL, in folder: URL) -> Bool {
        let rootPath = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let destinationPath = destination.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        return !rootPath.isEmpty && destinationPath.starts(with: rootPath)
    }

    func remember(_ folder: URL) throws {
        let bookmark = try folder.bookmarkData(options: .withSecurityScope)
        var bookmarks = storedBookmarks
        bookmarks[folder.standardizedFileURL.path(percentEncoded: false)] = bookmark
        defaults.set(bookmarks, forKey: Self.defaultsKey)
    }

    // The caller balances the access on the returned root after finishing the checkout.
    func startAccess(to destination: URL, writable: Bool = true) -> URL? {
        for (path, bookmark) in storedBookmarks {
            var stale = false
            guard let root = try? URL(resolvingBookmarkData: bookmark,
                                      options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                      relativeTo: nil, bookmarkDataIsStale: &stale),
                  root.startAccessingSecurityScopedResource() else { continue }

            if Self.contains(destination, in: root),
               writable ? Self.canWrite(to: destination) : Self.canRead(from: destination) {
                if stale || path != root.standardizedFileURL.path(percentEncoded: false) {
                    refreshBookmark(for: root, previousPath: path)
                }
                return root
            }
            root.stopAccessingSecurityScopedResource()
        }
        return nil
    }

    private var storedBookmarks: [String: Data] {
        defaults.dictionary(forKey: Self.defaultsKey) as? [String: Data] ?? [:]
    }

    private func refreshBookmark(for root: URL, previousPath: String) {
        guard let updated = try? root.bookmarkData(options: .withSecurityScope) else { return }
        var bookmarks = storedBookmarks
        bookmarks.removeValue(forKey: previousPath)
        bookmarks[root.standardizedFileURL.path(percentEncoded: false)] = updated
        defaults.set(bookmarks, forKey: Self.defaultsKey)
    }
}

final class FinderCheckoutFolderPickerDelegate: NSObject, NSOpenSavePanelDelegate {
    let destination: URL

    init(destination: URL) {
        self.destination = destination
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard FinderCheckoutAccess.contains(destination, in: url) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: MSvnLocalization.text("Allow access to the checkout folder or one of its parent folders.")
            ])
        }
    }
}
#endif
