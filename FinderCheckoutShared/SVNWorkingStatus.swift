#if os(macOS)
import Foundation

nonisolated struct SVNWorkingStatus: Identifiable, Sendable {
    let change: SVNStatusPath
    let remote: MSvnPathState
    let versioned: Bool
    let propertyChanged: Bool
    let textChanged: Bool
    let external: Bool
    let changelist: String?

    var id: String { change.path }
    var canRevert: Bool {
        !external && [MSvnPathAdded, MSvnPathModified, MSvnPathDeleted, MSvnPathMissing, MSvnPathReplaced, MSvnPathConflicted]
            .contains(change.state)
    }
    var hasHistory: Bool {
        versioned && !external && ![MSvnPathAdded, MSvnPathDeleted, MSvnPathMissing, MSvnPathBlocked].contains(change.state)
    }

    private final class Rows {
        var values: [SVNWorkingStatus] = []
    }

    static func read(_ target: URL, recursive: Bool, authentication: MSvnAuthentication? = nil,
                     expandingUnversioned: Bool = false) throws -> [Self] {
        let rows = Rows()
        var message = [CChar](repeating: 0, count: 2048)
        let receive: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<MSvnWorkingStatus>?) -> Int32 = { baton, pointer in
            guard let baton, let status = pointer?.pointee, let path = status.path else { return 0 }
            let sink = Unmanaged<Rows>.fromOpaque(baton).takeUnretainedValue()
            sink.values.append(.init(change: .init(path: String(cString: path), state: status.local,
                                                   isDirectory: status.directory != 0),
                remote: status.remote, versioned: status.versioned != 0,
                propertyChanged: status.propertyChanged != 0, textChanged: status.textChanged != 0,
                external: status.external != 0, changelist: status.changelist.map { String(cString: $0) }))
            return 0
        }
        let baton = Unmanaged.passUnretained(rows).toOpaque()
        let path = target.path(percentEncoded: false)
        let result = expandingUnversioned
            ? MSvnExpandedWorkingStatusRead(path, recursive ? 1 : 0, receive, baton, &message, message.count)
            : MSvnWorkingStatusRead(path, recursive ? 1 : 0, authentication == nil ? 0 : 1,
                authentication ?? MSvnAuthentication(), receive, baton, &message, message.count)
        guard result == 0 else {
            throw Failure(detail: MSvnLocalization.diagnostic(message))
        }
        return rows.values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }
}

nonisolated struct SVNStatusPath: Sendable, Equatable {
    let path: String
    let state: MSvnPathState
    let isDirectory: Bool
}

nonisolated struct SVNContextTool: Identifiable, Sendable {
    let action: FinderSVNRequest.Action
    let title: LocalizedStringResource

    var id: FinderSVNRequest.Action { action }

    static func available(at target: URL, root: URL, isDirectory: Bool, status: SVNWorkingStatus?) -> [Self] {
        if status?.external == true { return [] }
        let confirmedRoot = isDirectory && status == nil && target.pathComponents == root.pathComponents
            && SVNWorkingCopyDirectory.isRoot(root)
        let hasHistory = status?.hasHistory ?? confirmedRoot
        let changedDescendants = isDirectory && status?.versioned == true
            ? MSvnHasRevertibleChanges(target.path(percentEncoded: false)) : -1
        var tools: [Self] = []
        func add(_ action: FinderSVNRequest.Action, _ title: LocalizedStringResource) {
            tools.append(.init(action: action, title: title))
        }

        if isDirectory && hasHistory {
            add(.changes, "View Working Copy Changes…")
            if MSvnWorkingWriteIsActive(SVNWorkingCopyDirectory.writeLockPath(in: root)) == 0 {
                add(.cleanup, "Clean Up Working Copy…")
                add(.trashUnversioned, "Clean Up Untracked or Ignored Files…")
            }
        }
        // Finder can still open the preview when its sandbox cannot read wc.db.
        let canPreviewAdd = status.map { status in
            status.change.state == MSvnPathUnversioned || (isDirectory && status.versioned
                && [MSvnPathClean, MSvnPathModified, MSvnPathAdded, MSvnPathReplaced].contains(status.change.state))
        } ?? true
        if canPreviewAdd {
            add(.add, "Add to Version Control…")
        }
        let canRevert = status?.canRevert == true || changedDescendants > 0
        if canRevert {
            add(.revert, status?.change.state == MSvnPathAdded ? "Undo Add…" : "Revert Local Changes…")
        }
        if !isDirectory && hasHistory {
            add(.fileLog, "View File Log…")
            add(.historySave, "Save Historical File…")
            if isText(target) {
                add(.historyDiff, "Compare Historical Revisions…")
                add(.blame, "Blame…")
            }
        }
        if isDirectory && hasHistory {
            add(.updateRevision, "Update to Revision…")
            add(.branch, "Create Branch or Tag…")
            if status?.canRevert == false && changedDescendants == 0 {
                add(.switchCopy, "Switch Working Copy…")
            }
            add(.merge, "Merge Revisions…")
            add(.applyPatch, "Apply Patch…")
        }
        if !isDirectory && hasHistory {
            add(.lock, "View Lock Status…")
            add(.changelist, "Manage Changelist…")
        }
        if canRevert { add(.createPatch, "Create Patch…") }
        return tools
    }

    private static func isText(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let sample = try? handle.read(upToCount: 8192) ?? Data(),
              !sample.contains(where: { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 }) else { return false }
        if String(data: sample, encoding: .utf8) != nil { return true }
        // A UTF-8 character can straddle the end of the sampled bytes.
        return sample.count == 8192 && (1...3).contains { String(data: sample.dropLast($0), encoding: .utf8) != nil }
    }
}
#endif
