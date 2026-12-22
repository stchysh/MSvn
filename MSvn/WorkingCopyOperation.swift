#if os(macOS)
import Foundation

nonisolated struct SVNChangedPath: Identifiable, Sendable {
    let path: String
    let state: MSvnPathState
    let isDirectory: Bool
    var changelist: String? = nil
    var affectedByTreeConflict = false

    var id: String { path }
    var canCommit: Bool {
        !affectedByTreeConflict && [MSvnPathModified, MSvnPathAdded, MSvnPathDeleted, MSvnPathReplaced].contains(state)
    }
    var canSelect: Bool { canCommit || canPrepare }
    var canPrepare: Bool { !affectedByTreeConflict && (state == MSvnPathUnversioned || state == MSvnPathMissing) }
    var canPreview: Bool { canSelect || state == MSvnPathConflicted }
    var canOpenMergePreview: Bool { !isDirectory && canPreview }
    var canOpenCommitPreview: Bool { state == MSvnPathConflicted || canOpenMergePreview }
    func label(in language: MSvnLanguage) -> String {
        switch state {
        case MSvnPathModified: language.text("Modified")
        case MSvnPathAdded: language.text("Added")
        case MSvnPathDeleted: isDirectory ? language.text("Delete Entire Directory") : language.text("Scheduled for deletion")
        case MSvnPathReplaced: isDirectory ? language.text("Replace Entire Directory") : language.text("Replaced")
        case MSvnPathUnversioned: language.text("Unversioned")
        case MSvnPathMissing: isDirectory ? language.text("Missing Directory") : language.text("Missing File")
        case MSvnPathConflicted: language.text("Conflict")
        case MSvnPathMerged: language.text("Merged")
        case MSvnPathSkipped: language.text("Skipped")
        default: language.text("Needs Review")
        }
    }

    func relative(to folder: URL) -> String {
        let base = folder.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = "/" + base + "/"
        if path == "/" + base { return "." }
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}

nonisolated struct WorkingCopyOperation: Sendable {
    struct Selection: Sendable {
        let message: String
        let changes: [SVNChangedPath]
    }

    private final class EventSink {
        let send: @Sendable (SVNChangedPath) -> Void

        init(_ send: @escaping @Sendable (SVNChangedPath) -> Void) { self.send = send }
    }

    struct Diff: Sendable {
        let text: String
        let truncated: Bool
    }

    enum Outcome: Sendable {
        case finished(revision: Int?, hasConflicts: Bool, warning: String)
        case cancelled
        case failed(CheckoutRequest.Failure)
    }

    let folder: URL
    let selection: Selection?

    func outOfDatePath(repository: URL) async -> String? {
        let check = Task.detached(priority: .userInitiated) { [folder] () -> String? in
            let auth = SVNAuthentication(repository: repository) { _, _ in nil }
            let cancellation = MSvnReadCancellation(isCancelled: { _ in Task.isCancelled ? 1 : 0 }, baton: nil)
            guard let path = withExtendedLifetime(auth, {
                MSvnOutOfDateCommitPath(folder.path(percentEncoded: false), auth.native, cancellation)
            }) else { return nil }
            defer { free(path) }
            return String(cString: path)
        }
        return await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
    }

    func changes() -> Result<[SVNChangedPath], CheckoutRequest.Failure> {
        do {
            let statuses = try SVNWorkingStatus.read(folder, recursive: true, expandingUnversioned: true)
            var artifacts: Set<String> = []
            var trees: Set<String> = []
            let conflicts = statuses.filter { !$0.external && $0.change.state == MSvnPathConflicted }
            if !conflicts.isEmpty, case .insideWorkingCopy(let root) = SVNWorkingCopyDirectory.status(of: folder) {
                for row in conflicts {
                    if let info = try? SVNConflict.read(URL(filePath: row.id), root: root, captureIdentities: false) {
                        artifacts.formUnion(info.artifacts.map { $0.url.path(percentEncoded: false) })
                        if info.tree != nil { trees.insert(row.id) }
                    } else if row.change.isDirectory {
                        trees.insert(row.id)
                    }
                }
            }
            func beneathTree(_ path: String) -> Bool {
                var parent = path[...]
                while let slash = parent.lastIndex(of: "/"), slash != parent.startIndex {
                    parent = parent[..<slash]
                    if trees.contains(String(parent)) { return true }
                }
                return false
            }
            return .success(statuses.compactMap { status in
                let path = status.change
                guard !status.external, path.state != MSvnPathClean, path.state != MSvnPathIgnored,
                      !artifacts.contains(path.path) else { return nil }
                let recursive = path.isDirectory && [MSvnPathDeleted, MSvnPathMissing, MSvnPathReplaced].contains(path.state)
                let affected = beneathTree(path.path) || (recursive && conflicts.contains { $0.id.hasPrefix(path.path + "/") })
                return SVNChangedPath(path: path.path, state: path.state, isDirectory: path.isDirectory,
                                      changelist: status.changelist, affectedByTreeConflict: affected)
            })
        } catch {
            return .failure(.init(message: error.localizedDescription))
        }
    }

    func prepare(_ change: SVNChangedPath) -> CheckoutRequest.Failure? {
        if change.state == MSvnPathUnversioned {
            let added = add([change])
            return added.failure.map { Self.preparationFailure($0, count: added.count) }
        }
        var message = [CChar](repeating: 0, count: 2048)
        let result = MSvnPreparePath(change.path, change.state, &message, message.count)
        return result == MSvnFailureNone ? nil : .init(message: Self.decode(message), workingCopyKind: result)
    }

    func prepareSelectedChanges() -> Result<Self, CheckoutRequest.Failure> {
        guard let selection else { return .success(self) }
        let removedDirectories = Set(selection.changes.lazy.filter {
            $0.isDirectory && ($0.state == MSvnPathMissing || $0.state == MSvnPathDeleted)
        }.map(\.path))
        var changes = selection.changes.filter { change in
            guard !removedDirectories.isEmpty, change.state == MSvnPathMissing || change.state == MSvnPathDeleted else {
                return true
            }
            // A selected directory deletion already covers the paths below it.
            var parent = change.path[...]
            while let slash = parent.lastIndex(of: "/"), slash != parent.startIndex {
                parent = parent[..<slash]
                if removedDirectories.contains(String(parent)) { return false }
            }
            return true
        }
        let additions = changes.filter { $0.state == MSvnPathUnversioned }
        let added = add(additions)
        if let failure = added.failure { return .failure(Self.preparationFailure(failure, count: added.count)) }
        var prepared = added.count
        for index in changes.indices where changes[index].canPrepare {
            let change = changes[index]
            if change.state == MSvnPathMissing {
                if let failure = prepare(change) {
                    let detail = CheckoutRequest.Failure(message: "\(change.relative(to: folder))\n\(failure.message)",
                                                        workingCopyKind: failure.workingCopyKind)
                    return .failure(Self.preparationFailure(detail, count: prepared))
                }
                prepared += 1
            }
            let state = change.state == MSvnPathMissing ? MSvnPathDeleted : MSvnPathAdded
            changes[index] = .init(path: change.path, state: state, isDirectory: change.isDirectory, changelist: change.changelist)
        }
        return .success(Self(folder: folder, selection: .init(message: selection.message, changes: changes)))
    }

    private func add(_ changes: [SVNChangedPath]) -> SVNAddOperation.Outcome {
        guard !changes.isEmpty else { return .init(count: 0, failure: nil) }
        guard case .insideWorkingCopy(let root) = SVNWorkingCopyDirectory.status(of: folder) else {
            return .init(count: 0, failure: .init(message: MSvnLocalization.text("Working copy not found.")))
        }
        return SVNAddOperation.schedule(changes, in: root, autoProperties: true)
    }

    private static func preparationFailure(_ failure: CheckoutRequest.Failure, count: Int) -> CheckoutRequest.Failure {
        guard count > 0 else { return failure }
        let retained = MSvnLocalization.text("All \(count) prepared additions or deletions are still in the working copy.")
        return .init(message: "\(failure.message)\n\n\(retained)", workingCopyKind: failure.workingCopyKind)
    }

    func diff(_ change: SVNChangedPath) -> Result<Diff, CheckoutRequest.Failure> {
        var message = [CChar](repeating: 0, count: 2048)
        var truncated: Int32 = 0
        guard let text = MSvnDiffPath(change.path, &truncated, &message, message.count) else {
            return .failure(.init(message: Self.decode(message)))
        }
        defer { free(text) }
        return .success(.init(text: String(cString: text), truncated: truncated != 0))
    }

    func run(repository: URL, session: SVNAuthentication.Session? = nil, prompt: @escaping SVNAuthentication.Prompt,
             onEvent: @escaping @Sendable (SVNChangedPath) -> Void) -> Outcome {
        var message = [CChar](repeating: 0, count: 2048)
        let path = folder.path(percentEncoded: false)
        let authentication = SVNAuthentication(repository: repository, session: session, prompt: prompt)
        let sink = EventSink(onEvent)
        let baton = Unmanaged.passUnretained(sink).toOpaque()
        let notify: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, MSvnPathState) -> Void = { baton, path, state in
            guard let baton, let path else { return }
            let sink = Unmanaged<EventSink>.fromOpaque(baton).takeUnretainedValue()
            sink.send(.init(path: String(cString: path), state: state, isDirectory: false))
        }
        let result: MSvnOperationResult
        if let selection {
            let strings = selection.changes.map { strdup($0.path) }
            defer { strings.forEach { free($0) } }
            guard strings.allSatisfy({ $0 != nil }) else {
                return .failed(.init(message: MSvnLocalization.text("Could not read the selected paths.")))
            }
            let pointers: [UnsafePointer<CChar>?] = strings.map { $0.map { UnsafePointer($0) } }
            let states = selection.changes.map(\.state)
            result = MSvnCommit(pointers, states, Int32(pointers.count), selection.message, authentication.native,
                                notify, baton, &message, message.count)
        } else {
            result = MSvnUpdate(path, authentication.native, notify, baton, &message, message.count)
        }
        withExtendedLifetime(sink) {}
        var detail = Self.decode(message)
        if result.revision >= 0 {
            let warning = authentication.finishSuccessfulOperation()
            if !warning.isEmpty { detail = [detail, warning].filter { !$0.isEmpty }.joined(separator: "\n\n") }
        } else if authentication.wasCancelled {
            return .cancelled
        }

        // A post-commit error can occur after the repository accepted a revision.
        if selection != nil && result.revision >= 0 {
            return .finished(revision: result.revision, hasConflicts: false, warning: detail)
        }
        switch result.status {
        case MSvnOperationSucceeded, MSvnOperationConflicts:
            return .finished(revision: result.revision >= 0 ? result.revision : nil,
                             hasConflicts: result.status == MSvnOperationConflicts, warning: detail)
        default:
            return .failed(.init(message: detail, workingCopyKind: result.failure))
        }
    }

    private static func decode(_ message: [CChar]) -> String {
        MSvnLocalization.diagnostic(message)
    }
}
#endif
