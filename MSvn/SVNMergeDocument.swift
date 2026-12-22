#if os(macOS)
import Foundation

nonisolated struct SVNMergeDocument: Sendable {
    struct TextFile: Sendable {
        let bytes: Data
        let text: String
        let encoding: String.Encoding
        let prefix: Data

        init(_ bytes: Data) throws {
            self.bytes = bytes
            if bytes.starts(with: [0xef, 0xbb, 0xbf]) {
                encoding = .utf8
                prefix = Data([0xef, 0xbb, 0xbf])
            } else if bytes.starts(with: [0xff, 0xfe]) {
                encoding = .utf16LittleEndian
                prefix = Data([0xff, 0xfe])
            } else if bytes.starts(with: [0xfe, 0xff]) {
                encoding = .utf16BigEndian
                prefix = Data([0xfe, 0xff])
            } else {
                encoding = .utf8
                prefix = Data()
            }
            guard let text = String(data: bytes.dropFirst(prefix.count), encoding: encoding),
                  !text.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\t" && $0 != "\r" && $0 != "\n" }) else {
                throw Failure(MSvnLocalization.text("This file could not be read as UTF-8 or UTF-16 with a BOM."))
            }
            self.text = text
        }

        func encode(_ text: String) throws -> Data {
            guard let bytes = text.data(using: encoding) else {
                throw Failure(MSvnLocalization.text("Could not save using the original file encoding."))
            }
            return prefix + bytes
        }
    }

    struct Conflict: Sendable {
        let mine: String
        let incoming: String
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }

        init(_ message: String) { self.message = message }
    }

    static let sizeLimit = 2 * 1024 * 1024
    let url: URL
    let base: String
    let working: TextFile?
    let conflict: Conflict?

    static func open(_ change: SVNChangedPath) throws -> Self {
        let url = URL(filePath: change.path)
        let base = if change.state == MSvnPathUnversioned || change.state == MSvnPathAdded {
            ""
        } else {
            try TextFile(readBase(change.path)).text
        }
        let absent = change.state == MSvnPathMissing || change.state == MSvnPathDeleted
        let working = absent ? nil : try TextFile(readFile(url))
        let conflict = change.state == MSvnPathConflicted ? try readConflict(change.path) : nil
        return Self(url: url, base: base, working: working, conflict: conflict)
    }

    func save(_ text: String) throws -> Self {
        guard let working else { throw Failure(MSvnLocalization.text("The working copy has no editable file at this path.")) }
        let data = try working.encode(text)
        guard data.count <= Self.sizeLimit else { throw Failure(MSvnLocalization.text("The contents exceed the 2 MB save limit.")) }
        let saved = try TextFile(data)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { item in
            do {
                guard try Self.readFile(item) == working.bytes else {
                    throw Failure(MSvnLocalization.text("Another app changed the file. Reload it before editing."))
                }
                if data != working.bytes { try data.write(to: item, options: [.atomic]) }
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError { throw error }
        return Self(url: url, base: base, working: saved, conflict: conflict)
    }

    func resolve() throws {
        try validateResolution()
        var message = [CChar](repeating: 0, count: 2048)
        if MSvnResolveTextConflict(url.path(percentEncoded: false), &message, message.count) != 0 {
            throw Failure(Self.decode(message))
        }
    }

    func validateResolution() throws {
        guard conflict != nil, let working else { throw Failure(MSvnLocalization.text("This file has no text conflicts to resolve.")) }
        guard !SVNTextComparison.containsConflictMarkers(working.text) else {
            throw Failure(MSvnLocalization.text("Clear the conflict markers before resolving the file."))
        }
        guard try Self.readFile(url) == working.bytes else {
            throw Failure(MSvnLocalization.text("Another app changed the file. Reload it and review the contents."))
        }
    }

    private static func readFile(_ url: URL) throws -> Data {
        var item = url
        item.removeAllCachedResourceValues()
        let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw Failure(MSvnLocalization.text("The merge editor supports regular text files in the working copy."))
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: sizeLimit + 1) ?? Data()
        guard data.count <= sizeLimit else {
            throw Failure(MSvnLocalization.text("The file exceeds the 2 MB merge limit."))
        }
        return data
    }

    private static func readBase(_ path: String) throws -> Data {
        var message = [CChar](repeating: 0, count: 2048)
        var size = 0
        guard let bytes = MSvnReadBase(path, &size, &message, message.count) else { throw Failure(decode(message)) }
        defer { free(bytes) }
        return Data(bytes: bytes, count: size)
    }

    private static func readConflict(_ path: String) throws -> Conflict {
        var mine: UnsafeMutablePointer<CChar>?
        var incoming: UnsafeMutablePointer<CChar>?
        var message = [CChar](repeating: 0, count: 2048)
        defer {
            free(mine)
            free(incoming)
        }
        guard MSvnTextConflictPaths(path, &mine, &incoming, &message, message.count) == 0 else {
            throw Failure(decode(message))
        }
        guard let mine, let incoming else {
            throw Failure(MSvnLocalization.text("SVN did not provide both complete text versions for this conflict."))
        }
        return Conflict(mine: try TextFile(readFile(URL(filePath: String(cString: mine)))).text,
                        incoming: try TextFile(readFile(URL(filePath: String(cString: incoming)))).text)
    }

    private static func decode(_ message: [CChar]) -> String {
        MSvnLocalization.diagnostic(message)
    }
}
#endif
