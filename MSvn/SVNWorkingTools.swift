#if os(macOS)
import AppKit
import Observation
import SwiftUI

nonisolated enum SVNWorkingTools {
    static func revert(_ selection: [SVNWorkingStatus], root: URL, backupDirectory: URL? = nil) throws -> String {
        let ancestors = selection.filter { recursive($0) }.map { URL(filePath: $0.id).pathComponents }
        let targets = selection.filter { row in
            let path = URL(filePath: row.id).pathComponents
            return !ancestors.contains { $0.count < path.count && path.starts(with: $0) }
        }
        for row in targets {
            let item = URL(filePath: row.id)
            let directory = item.deletingLastPathComponent().resolvingSymlinksInPath()
            let resolved = directory.appending(component: item.lastPathComponent)
            guard SVNWorkingCopyDirectory.isEditableItem(resolved, in: root),
                  let current = try SVNWorkingStatus.read(resolved, recursive: false).first,
                  current.change == row.change, current.canRevert else {
                throw CheckoutRequest.Failure(message: MSvnLocalization.text("The selected items have changed. Refresh and try again."))
            }
        }

        let files = FileManager.default
        var backup: URL?
        for row in targets {
            let item = URL(filePath: row.id)
            guard !row.change.isDirectory || recursive(row),
                  (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
                    || files.fileExists(atPath: row.id) else { continue }
            if backup == nil {
                let location = try backupDirectory ?? files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: true).appending(path: "MSvn/Revert Backups", directoryHint: .isDirectory)
                backup = location.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            }
            if let backup {
                let relative = item.pathComponents.dropFirst(root.pathComponents.count)
                let destination = relative.reduce(backup) { $0.appending(component: $1) }
                try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.copyItem(at: item, to: destination)
            }
        }

        for row in targets {
            do {
                try revertPath(row)
            } catch let failure as CheckoutRequest.Failure {
                throw CheckoutRequest.Failure(message: [failure.message, backup?.path].compactMap { $0 }.joined(separator: "\n"))
            }
        }
        if let backup {
            return MSvnLocalization.text("Revert complete. Backup location: \(backup.path(percentEncoded: false))")
        }
        return MSvnLocalization.text("Selected changes reverted.")
    }

    static func restoreDirectory(_ change: SVNChangedPath, root: URL) throws -> String {
        guard change.canRestoreDirectory else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("The selected items have changed. Refresh and try again."))
        }
        let status = try change.currentStatus(in: root)
        if SVNTrashItem.Identity(change.url) != nil {
            guard SVNWorkingCopyDirectory.target(change.url)?.isDirectory == true else {
                throw CheckoutRequest.Failure(message: MSvnLocalization.text("A file or symbolic link occupies the directory path. Move it before restoring the directory."))
            }
            // Undo a keep-local deletion without replacing modified files with their base contents.
            try revertPath(status, metadataOnly: true)
            let missing = try SVNWorkingStatus.read(change.url, recursive: true).filter {
                !$0.external && $0.change.state == MSvnPathMissing
            }
            if !missing.isEmpty { _ = try revert(missing, root: root) }
        } else {
            _ = try revert([status], root: root)
        }
        return MSvnLocalization.text("Restored directory \(change.url.lastPathComponent).")
    }

    private static func revertPath(_ row: SVNWorkingStatus, metadataOnly: Bool = false) throws {
        var message = [CChar](repeating: 0, count: 2048)
        let result = MSvnWorkingRevert(row.id, row.change.state, recursive(row) ? 1 : 0, metadataOnly ? 1 : 0,
                                      &message, message.count)
        guard result == 0 else { throw SVNLocalMetadata.failure(message) }
    }

    static func recursive(_ row: SVNWorkingStatus) -> Bool {
        row.change.isDirectory && [MSvnPathAdded, MSvnPathDeleted, MSvnPathMissing, MSvnPathReplaced].contains(row.change.state)
    }

}

@Observable final class SVNWorkingToolsModel {
    typealias Write = (@escaping @Sendable () throws -> String) async throws -> String

    let target: URL
    let root: URL
    let recursive: Bool
    let action: FinderSVNRequest.Action
    let showsSummary: Bool
    private let checkRemote: () async throws -> [SVNWorkingStatus]
    private let write: Write
    private(set) var local: [SVNWorkingStatus] = []
    private(set) var remote: [String: MSvnPathState] = [:]
    private(set) var hasRemote = false
    private(set) var remoteStale = false
    private(set) var busy = false
    private(set) var error: String?
    private(set) var message: String?
    private(set) var repositoryAddress: URL?
    private(set) var directoryRevision: Int?
    private var needsRefresh = false

    init(target: URL, root: URL, recursive: Bool, action: FinderSVNRequest.Action, showsSummary: Bool = false,
         checkRemote: @escaping () async throws -> [SVNWorkingStatus], write: @escaping Write) {
        self.target = target
        self.root = root
        self.recursive = recursive
        self.action = action
        self.showsSummary = showsSummary
        self.checkRemote = checkRemote
        self.write = write
    }

    func refresh(keepingFeedback: Bool = false) async {
        guard !busy else {
            needsRefresh = true
            return
        }
        await perform(keepingFeedback: keepingFeedback) {
            remoteStale = hasRemote
            try await loadLocal()
        }
    }

    func checkRepository() async {
        await perform {
            remoteStale = hasRemote
            let rows = try await checkRemote()
            remote = Dictionary(rows.filter { $0.remote != MSvnPathClean }.map { ($0.id, $0.remote) },
                                uniquingKeysWith: { _, latest in latest })
            hasRemote = true
            remoteStale = false
            try await loadLocal()
            let known = Set(local.map(\.id))
            local += rows.filter { $0.remote != MSvnPathClean && !known.contains($0.id) }
        }
    }

    func revert(_ rows: [SVNWorkingStatus]) async {
        await perform {
            let root = root
            message = try await write { try SVNWorkingTools.revert(rows, root: root) }
            remoteStale = hasRemote
            try await loadLocal()
        }
    }

    private func loadLocal() async throws {
        let (rows, address, revision) = try await SVNWorker.runThrowing { [target, recursive, showsSummary] in
            let rows = try SVNWorkingStatus.read(target, recursive: recursive)
            guard showsSummary else { return (rows, nil as URL?, nil as Int?) }
            let address = try? SVNRepositoryLocation.readURLs(from: target).address
            let revision = MSvnWorkingBaseRevision(target.path(percentEncoded: false))
            return (rows, address, revision >= 0 ? revision : nil)
        }
        local = rows.filter { !$0.external && ($0.change.state != MSvnPathClean || remote[$0.id] != nil) }
        repositoryAddress = address
        directoryRevision = revision
    }

    private func perform(keepingFeedback: Bool = false, _ body: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        if !keepingFeedback {
            error = nil
            message = nil
        }
        defer {
            busy = false
            if needsRefresh {
                needsRefresh = false
                Task { await refresh(keepingFeedback: true) }
            }
        }
        do { try await body() }
        catch is CancellationError {}
        catch let failure as CheckoutRequest.Failure { error = failure.message }
        catch { self.error = error.localizedDescription }
    }
}

struct SVNWorkingToolsView: View {
    @Environment(\.msvnLanguage) private var language

    let model: SVNWorkingToolsModel
    let openTool: (FinderSVNRequest.Action, URL) -> Void
    var close: (() -> Void)? = nil
    @State private var selection: Set<String> = []
    @State private var checked: Set<String> = []
    @State private var query = ""
    @State private var status: MSvnPathState?
    @State private var unversioned = true
    @State private var ignored = false
    @State private var pendingRevert: [SVNWorkingStatus] = []
    @State private var confirm = false
    @State private var diff: SVNChangedPath?
    @State private var filePreview: SVNFilePreview?

    private var rows: [SVNWorkingStatus] {
        model.local.filter { row in
            if model.action == .revert && !row.canRevert { return false }
            if !unversioned && row.change.state == MSvnPathUnversioned { return false }
            if !ignored && row.change.state == MSvnPathIgnored { return false }
            if let status, row.change.state != status { return false }
            return query.isEmpty || relative(row).localizedStandardContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SVNMetadataPath(url: model.target)
            if model.showsSummary {
                HStack {
                    if let address = model.repositoryAddress {
                        Text(address.absoluteString)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer()
                    if let revision = model.directoryRevision {
                        Text("Directory revision r\(String(revision))")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            controls
            table
            actions
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
            }
            if let message = model.message {
                Label(message, systemImage: "checkmark.circle").textSelection(.enabled)
            }
            if let close {
                HStack {
                    if model.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Close", action: close).keyboardShortcut(.cancelAction).disabled(model.busy)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 650, minHeight: 430)
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .svnWorkingCopyChanged)) { change in
            guard let root = change.object as? URL, root.pathComponents == model.root.pathComponents else { return }
            Task { await model.refresh(keepingFeedback: true) }
        }
        .alert(MSvnWindowTitle.make(language.text("Revert Local Changes")), isPresented: $confirm) {
            Button("Revert Selected", role: .destructive) {
                Task { await model.revert(pendingRevert) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if pendingRevert.contains(where: SVNWorkingTools.recursive) {
                Text("Revert \(pendingRevert.count) items? Structural changes to selected directories include their descendants.")
            } else {
                Text("Revert \(pendingRevert.count) items? MSvn will back up local files before replacing them.")
            }
        }
        .sheet(item: $diff) { change in
            SVNDiffView(operation: .init(folder: model.target, selection: nil), change: change,
                        title: MSvnWindowTitle.make(language.text("SVN Diff")), close: { diff = nil })
        }
        .svnFilePreview($filePreview)
    }

    private var controls: some View {
        HStack {
            TextField("Filter by Path", text: $query).textFieldStyle(.roundedBorder)
            if model.action == .changes {
                Picker("Local Status", selection: $status) {
                    Text("All").tag(MSvnPathState?.none)
                    ForEach([MSvnPathModified, MSvnPathAdded, MSvnPathDeleted, MSvnPathMissing, MSvnPathConflicted],
                            id: \.rawValue) { state in Text(label(state)).tag(Optional(state)) }
                }
                .fixedSize()
                Toggle("Untracked", isOn: $unversioned)
                Toggle("Ignored Items", isOn: $ignored)
                Button("Check Repository") { Task { await model.checkRepository() } }.disabled(model.busy)
            }
            Button("Refresh") { Task { await model.refresh() } }
                .disabled(model.busy)
                .help("F5")
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!)), modifiers: [])
        }
    }

    private var table: some View {
        Table(rows, selection: $selection) {
            if model.action == .revert {
                TableColumn("Undo") { row in
                    Toggle("", isOn: $checked.checkbox(for: row.id, isDirectory: row.change.isDirectory))
                        .labelsHidden()
                        .accessibilityLabel(relative(row))
                        .disabled(model.busy)
                }
                .width(54)
            }
            TableColumn("Path") { row in
                HStack(spacing: 6) {
                    if model.showsSummary {
                        Image(systemName: row.change.isDirectory ? "folder" : "doc")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Text(relative(row)).lineLimit(1).truncationMode(.middle).help(row.id)
                }
            }
            TableColumn("Local Status") { row in
                Text(row.propertyChanged && !row.textChanged && row.change.state == MSvnPathModified
                     ? language.text("Properties Modified") : label(row.change.state))
                    .foregroundStyle(row.change.state == MSvnPathConflicted ? Color.red : Color.primary)
            }
            .width(min: 100, ideal: 125)
            TableColumn(model.remoteStale ? "Remote (Stale)" : "Remote") { row in
                Text(model.hasRemote ? label(model.remote[row.id] ?? MSvnPathClean) : "—")
                    .foregroundStyle(model.remoteStale ? .secondary : .primary)
            }
            .width(min: 105, ideal: 135)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let row = only(ids), !model.busy {
                let item = change(row)
                if let preview = SVNFilePreview(change: item, in: model.root) {
                    Button("View File Contents") { filePreview = preview }
                }
                if item.canOpenMergePreview { Button("View Diff") { diff = item } }
                if model.showsSummary { workspaceRowActions(row, item: item) }
            }
        } primaryAction: { ids in
            guard let row = only(ids), !model.busy else { return }
            let item = change(row)
            if let preview = SVNFilePreview(change: item, in: model.root) { filePreview = preview }
        }
        .overlay {
            if rows.isEmpty {
                if model.busy && model.showsSummary {
                    ProgressView("Reading status…")
                } else if !model.busy && model.error == nil {
                    if model.showsSummary && query.isEmpty && status == nil
                        && model.local.allSatisfy({ $0.change.state == MSvnPathIgnored }) {
                        ContentUnavailableView("No Working Copy Changes", systemImage: "checkmark.circle")
                            .allowsHitTesting(false)
                    } else {
                        Text("No Matching Changes").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func workspaceRowActions(_ row: SVNWorkingStatus, item: SVNChangedPath) -> some View {
        let exists = SVNWorkingCopyDirectory.target(item.url) != nil
        if exists {
            if !item.isDirectory && row.hasHistory {
                Button("View File Log…") { openTool(.fileLog, item.url) }
            }
            if item.state == MSvnPathUnversioned {
                Button("Add to Version Control…") { openTool(.add, item.url) }
            }
            if item.isDirectory && row.hasHistory {
                Button("SVN Log") { openTool(.log, item.url) }
            }
            Button("View Available SVN Tools…") { openTool(.availableTools, item.url) }
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.path, forType: .string)
        }
    }

    private var actions: some View {
        let selected = rows.filter { (model.action == .revert ? checked : selection).contains($0.id) }
        return HStack {
            if model.action == .revert {
                Button("Select All") { checked = Set(rows.map(\.id)) }
            }
            Button("Revert Selected…") {
                pendingRevert = selected.filter(\.canRevert)
                confirm = true
            }
            .disabled(!selected.contains(where: \.canRevert))
            if model.action == .changes {
                Button("Manage Ignore Rules…") {
                    if let row = selected.first { openTool(.ignore, URL(filePath: row.id)) }
                }
                .disabled(selected.count != 1 || ![MSvnPathUnversioned, MSvnPathIgnored].contains(selected.first?.change.state ?? MSvnPathClean))
                if !model.showsSummary { Button("Commit…") { openTool(.commit, model.target) } }
                if selected.count == 1, let row = selected.first, row.hasHistory, !row.change.isDirectory {
                    Button("Manage Changelist…") { openTool(.changelist, URL(filePath: row.id)) }
                }
            }
            Spacer()
            if model.showsSummary && model.busy { ProgressView().controlSize(.small) }
            Text("\(rows.count) items").foregroundStyle(.secondary)
        }
        .disabled(model.busy)
    }

    private func only(_ ids: Set<String>) -> SVNWorkingStatus? {
        guard ids.count == 1, let id = ids.first else { return nil }
        return rows.first { $0.id == id }
    }

    private func change(_ row: SVNWorkingStatus) -> SVNChangedPath {
        .init(path: row.id, state: row.change.state, isDirectory: row.change.isDirectory)
    }

    private func relative(_ row: SVNWorkingStatus) -> String { change(row).relative(to: model.target) }

    private func label(_ state: MSvnPathState) -> String {
        if state == MSvnPathClean { return language.text("No changes") }
        if state == MSvnPathIgnored { return language.text("Ignored") }
        return SVNChangedPath(path: "", state: state, isDirectory: false).label(in: language)
    }
}
#endif
