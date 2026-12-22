#if os(macOS)
import Foundation

nonisolated struct SVNConflict: Equatable, Sendable {
    struct Property: Equatable, Identifiable, Sendable {
        let id: String
        let base: Data?
        let working: Data?
        let previous: Data?
        let incoming: Data?
    }

    struct Version: Equatable, Sendable {
        let path: String?
        let revision: Int
        let kind: Int32

        init(_ raw: MSvnConflictVersion) {
            path = raw.path.map { String(cString: $0) }
            revision = raw.revision
            kind = raw.kind
        }
    }

    struct Tree: Equatable, Sendable {
        let operation: Int32
        let localReason: Int32
        let incomingAction: Int32
        let localDescription: String
        let incomingDescription: String
        let old: Version
        let new: Version
        let repository: String?
        let overlapPath: String?
        let incomingChildren: [String]
    }

    struct Artifact: Equatable, Sendable {
        let url: URL
        let identity: SVNTrashItem.Identity?
    }

    let url: URL
    let text: Bool
    let binary: Bool
    let mime: String?
    let tree: Tree?
    let properties: [Property]
    let diskKind: Int32
    let nodeKind: Int32
    let nodeStatus: Int32
    let revision: Int
    let actions: UInt32
    private(set) var item: SVNTrashItem.Identity?
    let artifacts: [Artifact]
    let directoryContents: SVNTrashItem.Contents?
    let details: Bool

    var hasConflict: Bool { text || tree != nil || !properties.isEmpty }

    func matchesAfterSavingFile(_ current: Self) -> Bool {
        var expected = self
        expected.item = current.item
        return current == expected
    }

    func offers(_ action: MSvnConflictAction) -> Bool {
        guard actions & (1 << action.rawValue) != 0 else { return false }
        switch action {
        case MSvnKeepDirectory, MSvnMergeDirectories: return directoryContents != nil
        default: return true
        }
    }

    private init(url: URL, raw: MSvnConflictInfo, details: Bool, captureIdentities: Bool) {
        self.url = url
        self.details = details
        text = raw.text != 0
        binary = raw.binary != 0
        mime = raw.mime.map { String(cString: $0) }
        actions = raw.actions
        diskKind = raw.diskKind
        nodeKind = raw.nodeKind
        nodeStatus = raw.nodeStatus
        revision = raw.revision
        let identity = captureIdentities ? SVNTrashItem.Identity(url) : nil
        item = identity
        artifacts = Set([raw.baseFile, raw.mineFile, raw.oldFile, raw.incomingFile, raw.rejectFile]
            .compactMap { $0.map { String(cString: $0) } }).sorted().map {
                let artifact = URL(filePath: $0)
                return Artifact(url: artifact, identity: captureIdentities ? SVNTrashItem.Identity(artifact) : nil)
            }
        properties = UnsafeBufferPointer(start: raw.properties, count: raw.propertyCount).map {
            Property(id: String(cString: $0.name), base: Self.value($0.base), working: Self.value($0.working),
                     previous: Self.value($0.previous), incoming: Self.value($0.incoming))
        }.sorted { $0.id < $1.id }
        tree = raw.tree == 0 ? nil : Tree(operation: raw.operation, localReason: raw.localChange,
            incomingAction: raw.incomingChange, localDescription: raw.localDescription.map { String(cString: $0) } ?? "",
            incomingDescription: raw.incomingDescription.map { String(cString: $0) } ?? "",
            old: Version(raw.oldVersion), new: Version(raw.newVersion), repository: raw.repository.map { String(cString: $0) },
            overlapPath: raw.overlapPath.map { String(cString: $0) },
            incomingChildren: UnsafeBufferPointer(start: raw.incomingChildren, count: raw.incomingChildCount)
                .compactMap { $0.map { String(cString: $0) } }.sorted())
        let directoryActions: UInt32 = (1 << MSvnKeepDirectory.rawValue) | (1 << MSvnMergeDirectories.rawValue)
        directoryContents = raw.actions & directoryActions == 0 ? nil
            : identity.flatMap { SVNTrash.contentsOfDirectory(url, device: $0.device) }
    }

    private static func value(_ property: MSvnPropertyValue) -> Data? {
        guard property.present != 0 else { return nil }
        guard property.size > 0, let bytes = property.bytes else { return Data() }
        return Data(bytes: bytes, count: property.size)
    }

    static func read(_ url: URL, root: URL, details: Bool = false, auth: SVNAuthentication? = nil,
                     captureIdentities: Bool = true) throws -> Self {
        try visit(url, root: root, details: details, auth: auth, captureIdentities: captureIdentities)
    }

    func resolve(_ action: MSvnConflictAction, property: String? = nil, root: URL,
                 auth: SVNAuthentication? = nil, backupDirectory: URL? = nil) throws -> URL? {
        var backup: URL?
        do {
            _ = try Self.visit(url, root: root, details: details, auth: auth, action: action, property: property) { current in
                guard current == self, current.offers(action) else { throw Self.changed }
                if action == MSvnTakeFile || action == MSvnTakeBaseFile {
                    backup = try backupFile(in: backupDirectory)
                    guard try Self.read(url, root: root) == current else { throw Self.changed }
                }
            }
            return backup
        } catch {
            if let backup {
                throw SVNMergeDocument.Failure(error.localizedDescription + "\n" +
                    MSvnLocalization.text("Working file backup: \(backup.path(percentEncoded: false))"))
            }
            throw error
        }
    }

    private func backupFile(in directory: URL?) throws -> URL {
        let files = FileManager.default
        let base = try directory ?? files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "MSvn/Conflict Backups", directoryHint: .isDirectory)
        let folder = base.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let backup = folder.appending(component: url.lastPathComponent)
        try files.copyItem(at: url, to: backup)
        return backup
    }

    static var changed: SVNMergeDocument.Failure {
        .init(MSvnLocalization.text("The conflict has changed. Review the current status and try again."))
    }

    private final class Reader {
        let receive: (MSvnConflictInfo) throws -> Void
        init(_ receive: @escaping (MSvnConflictInfo) throws -> Void) { self.receive = receive }
        var failure: Error?
    }

    private static func visit(_ url: URL, root: URL, details: Bool, auth: SVNAuthentication?,
                              captureIdentities: Bool = true, action: MSvnConflictAction = MSvnInspectConflict,
                              property: String? = nil, check: ((Self) throws -> Void)? = nil) throws -> Self {
        var snapshot: Self?
        var message = [CChar](repeating: 0, count: 4096)
        let reader = Reader { raw in
            let current = Self(url: url, raw: raw, details: details, captureIdentities: captureIdentities)
            try check?(current)
            snapshot = current
        }
        let result = withExtendedLifetime(auth) {
            MSvnVisitConflict(root.path(percentEncoded: false), url.path(percentEncoded: false), details ? 1 : 0, action,
                property, auth?.native ?? MSvnAuthentication(), .init(isCancelled: { _ in Task.isCancelled ? 1 : 0 }, baton: nil),
                { baton, raw in
                    guard let baton, let raw else { return 1 }
                    let reader = Unmanaged<Reader>.fromOpaque(baton).takeUnretainedValue()
                    do {
                        try reader.receive(raw.pointee)
                        return 0
                    } catch {
                        reader.failure = error
                        return 1
                    }
                }, Unmanaged.passUnretained(reader).toOpaque(), &message, message.count)
        }
        if let failure = reader.failure { throw failure }
        if auth?.wasCancelled == true || Task.isCancelled { throw CancellationError() }
        guard result == 0, let snapshot else { throw SVNLocalMetadata.failure(message) }
        _ = auth?.finishSuccessfulOperation()
        return snapshot
    }
}

@MainActor struct SVNConflictAccess {
    typealias Write = (@MainActor () async throws -> Void) async throws -> Void

    let root: URL
    let repository: URL
    let session: SVNAuthentication.Session
    let prompt: SVNAuthentication.Prompt
    let authorizeRepository: () async throws -> URL?
    let write: Write

    func read<Value: Sendable>(details: Bool,
                               _ work: @escaping @Sendable (SVNAuthentication?) throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let authorization = details ? try await authorizeRepository() : nil
        defer { authorization?.stopAccessingSecurityScopedResource() }
        try Task.checkCancellation()
        let language = MSvnLocalization.language
        let task = Task.detached(priority: .userInitiated) { [repository, session, prompt] in
            try MSvnLocalization.$operationLanguage.withValue(language) {
                let auth = details ? SVNAuthentication(repository: repository, session: session, prompt: prompt) : nil
                return try work(auth)
            }
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
#endif
