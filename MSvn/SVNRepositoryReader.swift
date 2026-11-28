#if os(macOS)
import Foundation

nonisolated struct SVNRepositoryPath: Hashable, Sendable {
    static let root = Self(components: [])
    let components: [String]

    init(components: [String]) {
        self.components = components
    }

    init?(_ path: String) {
        let parts = path.split(separator: "/").map(String.init)
        guard path.hasPrefix("/"), parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.utf8.contains(0) }) else {
            return nil
        }
        self.init(components: parts)
    }

    var value: String { "/" + components.joined(separator: "/") }
    var parent: Self? { components.isEmpty ? nil : Self(components: Array(components.dropLast())) }
    var ancestors: [Self] { components.indices.map { Self(components: Array(components.prefix($0))) } }

    func appending(_ name: String) -> Self { Self(components: components + [name]) }

    func contains(_ path: Self) -> Bool { path.components.starts(with: components) }
}

nonisolated struct SVNRepositoryLocation: Sendable {
    let root: URL
    let address: URL
    let path: SVNRepositoryPath
    var pegRevision = -1

    static func read(from folder: URL, followingHistory: Bool = false) throws -> Self {
        let urls = try readURLs(from: folder)
        guard let address = CheckoutRequest.repositoryURL(from: urls.address.absoluteString),
              let root = CheckoutRequest.repositoryURL(from: urls.root.absoluteString),
              let path = path(for: address, in: root) else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("Could not determine the selected directory’s repository location."))
        }
        return Self(root: root, address: address, path: path, pegRevision: followingHistory ? MSvnWorkingBaseRevision(folder.path(percentEncoded: false)) : -1)
    }

    static func readURLs(from folder: URL) throws -> (address: URL, root: URL) {
        var message = [CChar](repeating: 0, count: 2048)
        var addressBytes: UnsafeMutablePointer<CChar>?
        var rootBytes: UnsafeMutablePointer<CChar>?
        defer {
            free(addressBytes)
            free(rootBytes)
        }
        let result = MSvnWorkingCopyLocation(folder.path(percentEncoded: false), &addressBytes, &rootBytes,
                                             &message, message.count)
        guard result == 0 else { throw CheckoutRequest.Failure(message: decode(message)) }
        guard let addressBytes, let rootBytes,
              let address = URL(string: String(cString: addressBytes)),
              let root = URL(string: String(cString: rootBytes)) else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("The working copy has an invalid repository URL."))
        }
        return (address: address, root: root)
    }

    func url(for path: SVNRepositoryPath) -> URL {
        path.components.reduce(root) { $0.appending(component: $1, directoryHint: .notDirectory) }
    }

    func path(for address: URL) -> SVNRepositoryPath? { Self.path(for: address, in: root) }

    private static func path(for address: URL, in root: URL) -> SVNRepositoryPath? {
        guard address.scheme?.lowercased() == root.scheme?.lowercased(),
              address.host()?.lowercased() == root.host()?.lowercased(), address.port == root.port,
              let parts = components(of: address), let base = components(of: root),
              parts.starts(with: base) else { return nil }
        return .init(components: Array(parts.dropFirst(base.count)))
    }

    private static func components(of url: URL) -> [String]? {
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath else { return nil }
        var parts: [String] = []
        for item in path.split(separator: "/") {
            guard let decoded = item.removingPercentEncoding,
                  decoded != ".", decoded != "..", !decoded.contains("/"), !decoded.utf8.contains(0) else { return nil }
            parts.append(decoded)
        }
        return parts
    }

    fileprivate static func decode(_ message: [CChar]) -> String {
        MSvnLocalization.diagnostic(message)
    }
}

nonisolated struct SVNLogRevision: Identifiable, Sendable {
    struct Change: Identifiable, Sendable {
        let path: String
        let action: String
        let copyFromPath: String?
        let copyFromRevision: Int?
        var isDirectory = false
        var id: String { path }

        func label(in language: MSvnLanguage) -> String {
            switch action {
            case "A": language.text("Add")
            case "D": language.text("Delete")
            case "M": language.text("Modify")
            case "R": language.text("Replace")
            default: action
            }
        }
    }

    let revision: Int
    let author: String
    let date: Date?
    let message: String
    var changes: [Change] = []
    var id: Int { revision }
}

nonisolated struct SVNRepositoryItem: Identifiable, Sendable {
    let name: String
    let isDirectory: Bool
    let revision: Int?
    let author: String
    let date: Date?
    let size: Int64?
    var id: String { name }
}

nonisolated final class SVNRepositoryReader: @unchecked Sendable {
    struct Response<Value: Sendable>: Sendable {
        let value: Value
        let warning: String
    }

    struct LogPage: Sendable {
        let revisions: [SVNLogRevision]
        let nextRevision: Int?
    }

    let location: SVNRepositoryLocation
    private let prompt: SVNAuthentication.Prompt
    private let session = SVNAuthentication.Session()
    private let cancellationLock = NSLock()
    private var cancelled = false
    private var isCancelled: Bool { cancellationLock.withLock { cancelled } }

    init(location: SVNRepositoryLocation, prompt: @escaping SVNAuthentication.Prompt) {
        self.location = location
        self.prompt = prompt
    }

    func cancel() {
        cancellationLock.withLock { cancelled = true }
    }

    private final class LogRows {
        var rows: [SVNLogRevision] = []
    }

    private final class DirectoryRows {
        var rows: [SVNRepositoryItem] = []
    }

    func logPage(start: Int, size: MSvnSettings.LogPageSize, stopAtCopy: Bool) throws -> Response<LogPage> {
        let count = size.rawValue
        let response = try log(start: start, limit: Int32(count + 1), stopAtCopy: stopAtCopy)
        // Use the first undisplayed revision as the inclusive start of the next page.
        let rows = response.value
        let nextRevision = rows.dropFirst(count).first?.revision
        return Response(value: LogPage(revisions: Array(rows.prefix(count)), nextRevision: nextRevision), warning: response.warning)
    }

    func log(start: Int, limit: Int32, stopAtCopy: Bool) throws -> Response<[SVNLogRevision]> {
        try read { authentication, cancellation, message in
            let output = LogRows()
            let result = MSvnReadLog(location.address.absoluteString, location.pegRevision, start, limit, stopAtCopy ? 1 : 0,
                authentication, cancellation, { baton, entry in
                    guard let baton, let entry = entry?.pointee else { return }
                    let log = Unmanaged<LogRows>.fromOpaque(baton).takeUnretainedValue()
                    log.rows.append(.init(revision: entry.revision, author: SVNRepositoryReader.text(entry.author),
                                          date: SVNRepositoryReader.date(entry.dateMicroseconds), message: SVNRepositoryReader.text(entry.message)))
                }, { baton, change in
                    guard let baton, let change = change?.pointee, let path = change.path else { return }
                    let log = Unmanaged<LogRows>.fromOpaque(baton).takeUnretainedValue()
                    guard let last = log.rows.indices.last else { return }
                    log.rows[last].changes.append(.init(path: String(cString: path),
                        action: String(UnicodeScalar(UInt8(bitPattern: change.action))),
                        copyFromPath: change.copyFromPath.map { String(cString: $0) },
                        copyFromRevision: change.copyFromRevision >= 0 ? change.copyFromRevision : nil,
                        isDirectory: change.directory != 0))
                }, Unmanaged.passUnretained(output).toOpaque(), &message, message.count)
            guard result == 0 else { return nil }
            return output.rows.map { revision in
                var revision = revision
                revision.changes.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                return revision
            }
        }
    }

    func list(_ path: SVNRepositoryPath, at revision: Int) throws -> Response<[SVNRepositoryItem]> {
        try read { authentication, cancellation, message in
            let output = DirectoryRows()
            let result = MSvnListRepository(location.url(for: path).absoluteString, revision, authentication, cancellation,
                { baton, row in
                    guard let baton, let row = row?.pointee, let name = row.name else { return }
                    let list = Unmanaged<DirectoryRows>.fromOpaque(baton).takeUnretainedValue()
                    list.rows.append(.init(name: String(cString: name), isDirectory: row.isDirectory != 0,
                        revision: row.revision >= 0 ? row.revision : nil, author: SVNRepositoryReader.text(row.author),
                        date: SVNRepositoryReader.date(row.dateMicroseconds), size: row.size >= 0 ? row.size : nil))
                }, Unmanaged.passUnretained(output).toOpaque(), &message, message.count)
            guard result == 0 else { return nil }
            return output.rows.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    func preview(_ path: SVNRepositoryPath, at revision: Int, peg: Int? = nil) throws -> Response<String> {
        let result: Response<Data> = try read { authentication, cancellation, message in
            var size = 0
            guard let bytes = MSvnReadRepositoryFile(location.url(for: path).absoluteString, peg ?? revision, revision,
                                                    SVNMergeDocument.sizeLimit, &size, authentication, cancellation,
                                                    &message, message.count) else { return nil }
            defer { free(bytes) }
            return Data(bytes: bytes, count: size)
        }
        return try Response(value: SVNMergeDocument.TextFile(result.value).text, warning: result.warning)
    }

    func download(_ path: SVNRepositoryPath, revision: Int, peg: Int, to destination: URL) throws -> Response<Bool> {
        let temporary = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let result = try fetchFile(path, revision: revision, peg: peg, to: temporary)
        guard !isCancelled else { throw CancellationError() }
        try Data(contentsOf: temporary, options: .mappedIfSafe).write(to: destination, options: .atomic)
        return result
    }

    func previewFile(_ path: SVNRepositoryPath, revision: Int, peg: Int) throws -> Response<SVNPreviewFile> {
        let file = try SVNPreviewFile(temporaryName: path.components.last ?? "SVN")
        let response = try fetchFile(path, revision: revision, peg: peg, to: file.url)
        return Response(value: file, warning: response.warning)
    }

    private func fetchFile(_ path: SVNRepositoryPath, revision: Int, peg: Int, to file: URL) throws -> Response<Bool> {
        try read { authentication, cancellation, message in
            let code = MSvnDownloadRepositoryFile(location.url(for: path).absoluteString, peg, revision,
                file.path(percentEncoded: false), authentication, cancellation, &message, message.count)
            return code == 0 ? true : nil
        }
    }

    private final class BlameRows {
        var rows: [SVNBlameLine] = []
        var bytes = 0
    }

    func blame(at revision: Int) throws -> Response<[SVNBlameLine]> {
        try read { authentication, cancellation, message in
            let output = BlameRows()
            let result = MSvnReadBlame(location.address.absoluteString, location.pegRevision, revision,
                authentication, cancellation, { baton, row, revision, author, text, count in
                    guard let baton, let text else { return 1 }
                    let output = Unmanaged<BlameRows>.fromOpaque(baton).takeUnretainedValue()
                    output.bytes += count
                    guard output.rows.count < 40_000, output.bytes <= SVNMergeDocument.sizeLimit else { return 1 }
                    let line = String(decoding: UnsafeBufferPointer(start: UnsafeRawPointer(text)
                        .assumingMemoryBound(to: UInt8.self), count: count), as: UTF8.self)
                    output.rows.append(.init(id: row + 1, revision: revision, author: SVNRepositoryReader.text(author), text: line))
                    return 0
                }, Unmanaged.passUnretained(output).toOpaque(), &message, message.count)
            return result == 0 ? output.rows : nil
        }
    }

    private func read<Value: Sendable>(_ operation: (MSvnAuthentication, MSvnReadCancellation, inout [CChar]) -> Value?)
        throws -> Response<Value> {
        guard !isCancelled else { throw CancellationError() }
        let authentication = SVNAuthentication(repository: location.root, session: session) { [weak self] username, retrying in
            guard let self, !self.isCancelled else { return nil }
            return await self.prompt(username, retrying)
        }
        let cancellation = MSvnReadCancellation(isCancelled: { baton in
            guard let baton else { return 0 }
            return Unmanaged<SVNRepositoryReader>.fromOpaque(baton).takeUnretainedValue().isCancelled ? 1 : 0
        }, baton: Unmanaged.passUnretained(self).toOpaque())
        var message = [CChar](repeating: 0, count: 2048)
        let value = withExtendedLifetime((self, authentication)) {
            operation(authentication.native, cancellation, &message)
        }
        guard !isCancelled else { throw CancellationError() }
        if authentication.wasCancelled {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("Repository sign-in was canceled. Reload to try again."))
        }
        guard let value else { throw CheckoutRequest.Failure(message: SVNRepositoryLocation.decode(message)) }
        return Response(value: value, warning: authentication.finishSuccessfulOperation())
    }

    static func text(_ string: UnsafePointer<CChar>?) -> String {
        string.map { String(cString: $0) } ?? ""
    }

    static func date(_ microseconds: Int64) -> Date? {
        microseconds == .min ? nil : Date(timeIntervalSince1970: Double(microseconds) / 1_000_000)
    }
}

nonisolated struct SVNBlameLine: Identifiable, Sendable {
    let id: Int64
    let revision: Int
    let author: String
    let text: String
}
#endif
