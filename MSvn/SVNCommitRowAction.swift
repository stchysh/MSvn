#if os(macOS)
import AppKit

enum SVNCommitRowAction {
    case revert, restoreDirectory, delete, update(Int), export(URL)
}

extension SVNChangedPath {
    nonisolated var url: URL { URL(filePath: path, directoryHint: isDirectory ? .isDirectory : .notDirectory) }

    nonisolated func currentStatus(in root: URL) throws -> SVNWorkingStatus {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let resolved = parent.appending(component: url.lastPathComponent)
        var containingFolder = isDirectory && SVNWorkingCopyDirectory.target(url)?.isDirectory == true ? resolved : parent
        while SVNWorkingCopyDirectory.target(containingFolder) == nil && containingFolder.pathComponents.count > 1 {
            containingFolder.deleteLastPathComponent()
        }
        guard SVNWorkingCopyDirectory.isEditableItem(resolved, in: resolvedRoot),
              case .insideWorkingCopy(let actualRoot) = SVNWorkingCopyDirectory.status(of: containingFolder),
              actualRoot.pathComponents == resolvedRoot.pathComponents,
              let row = try SVNWorkingStatus.read(url, recursive: false, expandingUnversioned: true).first(where: { $0.id == path }),
              !row.external, row.change.state == state, row.change.isDirectory == isDirectory else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("The selected items have changed. Refresh and try again."))
        }
        return row
    }

    nonisolated var canUpdateFromCommit: Bool {
        [MSvnPathModified, MSvnPathReplaced, MSvnPathMissing, MSvnPathDeleted, MSvnPathConflicted].contains(state)
    }

    nonisolated var canRestoreDirectory: Bool {
        isDirectory && (state == MSvnPathDeleted || state == MSvnPathMissing)
    }

    nonisolated func export(to destination: URL) throws {
        let files = FileManager.default
        let target = destination.standardizedFileURL
        let sourcePath = url.deletingLastPathComponent().resolvingSymlinksInPath().appending(component: url.lastPathComponent).pathComponents
        let targetPath = target.deletingLastPathComponent().resolvingSymlinksInPath().appending(component: target.lastPathComponent).pathComponents
        guard !targetPath.contains(where: { $0.lowercased() == ".svn" }),
              !targetPath.starts(with: sourcePath), !sourcePath.starts(with: targetPath) else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("Choose an export destination outside the selected item."))
        }
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? files.removeItem(at: staging) }
        let output = staging.appending(component: "export")
        let useBase = [MSvnPathMissing, MSvnPathDeleted].contains(state) && SVNWorkingCopyDirectory.target(url) == nil
        if !isDirectory && useBase {
            var message = [CChar](repeating: 0, count: 2048)
            guard MSvnDownloadBaseFile(path, output.path(percentEncoded: false), &message, message.count) == 0 else {
                throw SVNLocalMetadata.failure(message)
            }
        } else if isDirectory && useBase {
            var message = [CChar](repeating: 0, count: 2048)
            guard MSvnExportBaseDirectory(path, output.path(percentEncoded: false), &message, message.count) == 0 else {
                throw SVNLocalMetadata.failure(message)
            }
        } else if isDirectory {
            var excluded: Set<String> = []
            if state != MSvnPathUnversioned && state != MSvnPathDeleted {
                let rows = try SVNWorkingStatus.read(url, recursive: true)
                excluded = Set(rows.filter { !$0.versioned || $0.external || $0.change.state == MSvnPathDeleted }.map(\.id))
            }
            try Self.copyDirectory(url, to: output, excluding: excluded)
        } else {
            try files.copyItem(at: url, to: output)
        }
        if !isDirectory, let existing = SVNWorkingCopyDirectory.target(target) {
            guard !existing.isDirectory else { throw CocoaError(.fileWriteFileExists) }
            _ = try files.replaceItemAt(target, withItemAt: output)
        } else {
            try files.moveItem(at: output, to: target)
        }
    }

    private nonisolated static func copyDirectory(_ directory: URL, to output: URL, excluding excluded: Set<String>) throws {
        let files = FileManager.default
        try files.createDirectory(at: output, withIntermediateDirectories: false)
        for child in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            guard child.lastPathComponent.lowercased() != ".svn", !excluded.contains(child.standardizedFileURL.path) else { continue }
            let destination = output.appending(component: child.lastPathComponent)
            let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isDirectory == true && values.isSymbolicLink != true {
                try copyDirectory(child, to: destination, excluding: excluded)
            } else {
                try files.copyItem(at: child, to: destination)
            }
        }
    }

    @MainActor func deleteFromCommit(in root: URL) async throws -> String {
        guard url.pathComponents != root.pathComponents else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("The working copy root cannot be deleted."))
        }
        let status = try await SVNWorker.runThrowing {
            let current = try currentStatus(in: root)
            if isDirectory, let identity = SVNTrashItem.Identity(url),
               SVNTrash.contentsOfDirectory(url, device: identity.device) == nil {
                throw CheckoutRequest.Failure(message: MSvnLocalization.text("This folder contains a working copy or items that cannot be moved to the Trash."))
            }
            return current
        }
        if SVNTrashItem.Identity(url) != nil {
            let moved = try await NSWorkspace.shared.recycle([url])
            guard moved.keys.contains(where: { $0.standardizedFileURL.pathComponents == url.standardizedFileURL.pathComponents }) else {
                throw CheckoutRequest.Failure(message: MSvnLocalization.text("The item could not be moved to the Trash."))
            }
        }
        if status.versioned && state != MSvnPathDeleted {
            try await SVNWorker.runThrowing {
                var message = [CChar](repeating: 0, count: 2048)
                let result = MSvnPreparePath(path, MSvnPathMissing, &message, message.count)
                guard result == MSvnFailureNone else { throw SVNLocalMetadata.failure(message) }
            }
        }
        return MSvnLocalization.text("Deleted \(url.lastPathComponent).")
    }
}
#endif
