import Darwin
import Foundation

nonisolated enum SVNWorkingCopyDirectory {
    enum Status {
        case insideWorkingCopy(root: URL)
        case outsideWorkingCopy
        case unavailable
    }

    static func isRoot(_ folder: URL) -> Bool {
        let database = folder.appending(path: ".svn/wc.db", directoryHint: .notDirectory)
        return fileKind(at: database) == .regularFile
    }

    static func writeLockPath(in root: URL) -> String {
        // SQLite must be free to acquire its own locks on wc.db.
        root.appending(path: ".svn/msvn-write.lock", directoryHint: .notDirectory).path(percentEncoded: false)
    }

    // Resolve directory aliases along the path, preserving the selected SVN link itself.
    static func target(_ item: URL) -> (url: URL, isDirectory: Bool)? {
        guard item.isFileURL else { return nil }
        let item = item.standardizedFileURL
        if item.pathComponents == ["/"] { return (item, true) }
        let parent = item.deletingLastPathComponent().resolvingSymlinksInPath()
        let url = parent.appending(component: item.lastPathComponent, directoryHint: .notDirectory)
        guard let kind = url.withUnsafeFileSystemRepresentation({ path -> mode_t? in
            guard let path else { return nil }
            var info = stat()
            return lstat(path, &info) == 0 ? info.st_mode & mode_t(S_IFMT) : nil
        }) else { return nil }
        switch kind {
        case mode_t(S_IFDIR): return (url, true)
        case mode_t(S_IFREG), mode_t(S_IFLNK): return (url, false)
        default: return nil
        }
    }

    static func isEditableItem(_ item: URL, in root: URL) -> Bool {
        let parts = item.pathComponents
        let base = root.pathComponents
        return parts.starts(with: base)
            && !parts.dropFirst(base.count).contains { $0.lowercased() == ".svn" }
    }

    static func status(of folder: URL) -> Status {
        guard folder.isFileURL else { return .unavailable }
        var directory = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard fileKind(at: directory) == .directory else { return .unavailable }

        while true {
            let metadata = directory.appending(path: ".svn", directoryHint: .isDirectory)
            switch fileKind(at: metadata) {
            case .directory:
                for marker in ["wc.db", "entries"] {
                    let file = metadata.appending(path: marker, directoryHint: .notDirectory)
                    switch fileKind(at: file) {
                    case .regularFile: return .insideWorkingCopy(root: directory)
                    case .unavailable: return .unavailable
                    default: break
                    }
                }
            case .unavailable:
                return .unavailable
            default:
                break
            }

            if directory.pathComponents.count <= 1 { return .outsideWorkingCopy }
            directory.deleteLastPathComponent()
        }
    }

    private enum FileKind {
        case directory
        case regularFile
        case other
        case missing
        case unavailable
    }

    private static func fileKind(at url: URL) -> FileKind {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return .unavailable }
            var fileInfo = stat()
            guard stat(path, &fileInfo) == 0 else {
                return errno == ENOENT || errno == ENOTDIR ? .missing : .unavailable
            }
            switch fileInfo.st_mode & mode_t(S_IFMT) {
            case mode_t(S_IFDIR): return .directory
            case mode_t(S_IFREG): return .regularFile
            default: return .other
            }
        }
    }
}
