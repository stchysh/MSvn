#if os(macOS)
import AppKit
import Observation
import SwiftUI

@Observable final class SVNCommitDraft {
    let operation: WorkingCopyOperation
    let root: URL
    let rowAction: (SVNCommitRowAction, SVNChangedPath) async throws -> String
    private let language = MSvnLocalization.language
    private let prepare: (SVNChangedPath) async -> CheckoutRequest.Failure?
    private(set) var rows: [SVNChangedPath] = []
    private(set) var isBusy = false
    private(set) var error: String?
    private(set) var hasPreparedChanges = false
    private var loaded = false
    private var preparedStates: [String: MSvnPathState]?
    var isMergeOpen = false
    var checked: Set<String> = []
    var showUnversioned: Bool
    var message = ""
    var updateNotice: String?

    init(operation: WorkingCopyOperation, root: URL, showUnversioned: Bool = true,
         rowAction: @escaping (SVNCommitRowAction, SVNChangedPath) async throws -> String,
         prepare: @escaping (SVNChangedPath) async -> CheckoutRequest.Failure?) {
        self.operation = operation
        self.root = root
        self.rowAction = rowAction
        self.prepare = prepare
        self.showUnversioned = showUnversioned
    }

    var selection: WorkingCopyOperation.Selection? {
        let log = message.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let changes = rows.filter { $0.canSelect && checked.contains($0.id) }
        guard !isBusy, !log.isEmpty, !log.utf8.contains(0), !changes.isEmpty else { return nil }
        return .init(message: log, changes: changes)
    }

    func refresh() async {
        guard !isMergeOpen else { return }
        await refreshAfterPreview()
    }

    func refreshAfterPreview() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await load()
    }

    func perform(_ action: SVNCommitRowAction, on row: SVNChangedPath) async {
        guard !isBusy, !isMergeOpen else { return }
        isBusy = true
        defer { isBusy = false }
        var failure: String?
        updateNotice = nil
        do {
            updateNotice = try await rowAction(action, row)
        } catch is CancellationError {
        } catch {
            failure = (error as? CheckoutRequest.Failure)?.displayMessage ?? error.localizedDescription
        }
        await load()
        if let failure { error = failure }
    }

    func rememberPreparedSelection(_ selection: WorkingCopyOperation.Selection) {
        if rows.contains(where: { checked.contains($0.id) && $0.canPrepare }) { hasPreparedChanges = true }
        // The next refresh can now match selected additions/deletions in their scheduled state.
        preparedStates = Dictionary(selection.changes.map { ($0.id, $0.state) }, uniquingKeysWith: { _, latest in latest })
        rows = []
        checked = Set(selection.changes.map(\.id))
    }

    func openFile(_ url: URL) {
        if !NSWorkspace.shared.open(url) {
            error = MSvnLocalization.text("Could not open \(url.lastPathComponent).")
        }
    }

    func prepareChange(_ change: SVNChangedPath) async {
        guard !isBusy, !isMergeOpen, change.canPrepare else { return }
        isBusy = true
        defer { isBusy = false }
        let failure = await prepare(change)
        if failure == nil { hasPreparedChanges = true }
        await load()
        if let failure { error = failure.displayMessage }
        if failure == nil && rows.contains(where: { $0.id == change.id && $0.canCommit }) {
            checked.insert(change.id)
        }
    }

    private func load() async {
        let operation = operation
        let result = await SVNWorker.run(language: language) { operation.changes() }
        switch result {
        case .success(let changes):
            let eligible = Set(changes.lazy.filter(\.canCommit).map(\.id))
            let previousStates = preparedStates ?? Dictionary(rows.map { ($0.id, $0.state) }, uniquingKeysWith: { _, latest in latest })
            let previousSelection = checked
            checked = loaded ? Set(changes.lazy.filter {
                $0.canSelect && previousSelection.contains($0.id) && previousStates[$0.id] == $0.state
            }.map(\.id)) : eligible
            rows = changes
            preparedStates = nil
            loaded = true
            error = nil
        case .failure(let failure):
            if preparedStates == nil, !rows.isEmpty {
                preparedStates = Dictionary(rows.map { ($0.id, $0.state) }, uniquingKeysWith: { _, latest in latest })
            }
            rows = []
            error = failure.message
        }
    }
}

struct SVNCommitView: View {
    @Environment(\.msvnLanguage) private var language
    @Bindable var draft: SVNCommitDraft
    let repositoryAddress: URL
    let recentMessages: () -> [String]
    let showDiff: (SVNChangedPath) -> Void
    let finish: @MainActor (WorkingCopyOperation.Selection?) -> Void
    @FocusState private var editingMessage: Bool
    @State private var focusedPath: String?
    @State private var selectedChangelist: String?
    @State private var filePreview: SVNFilePreview?
    private enum Prompt {
        case revert, restoreDirectory, delete, revision
        var title: LocalizedStringResource {
            switch self {
            case .revert: "Revert Local Changes"
            case .restoreDirectory: "Restore Directory"
            case .delete: "Delete"
            case .revision: "Update to Revision"
            }
        }
    }
    @State private var prompt = Prompt.revert
    @State private var promptRow: SVNChangedPath?
    @State private var showingPrompt = false
    @State private var revision = "HEAD"

    private var changelists: [String] { Set(draft.rows.compactMap(\.changelist)).sorted() }

    private var visibleRows: [SVNChangedPath] {
        draft.rows.filter {
            (draft.showUnversioned || $0.state != MSvnPathUnversioned)
                && (selectedChangelist == nil || $0.changelist == selectedChangelist)
        }
    }

    private var selectedNewPaths: Bool {
        draft.rows.contains { $0.state == MSvnPathUnversioned && draft.checked.contains($0.id) }
    }

    private var selectedMissingPaths: [SVNChangedPath] {
        draft.rows.filter { $0.state == MSvnPathMissing && draft.checked.contains($0.id) }
    }

    var body: some View {
        let messages = recentMessages()
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(draft.operation.folder.path(percentEncoded: false))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(repositoryAddress.absoluteString)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(repositoryAddress.absoluteString)
            }
            .textSelection(.enabled)

            HStack {
                Text("Commit Message").font(.headline)
                Spacer()
                Menu("Recent Commit Messages") {
                    ForEach(messages, id: \.self) { message in
                        Button {
                            draft.message = message
                            editingMessage = true
                        } label: {
                            Text(message.prefix(100).replacingOccurrences(of: "\n", with: " "))
                        }
                    }
                }
                .fixedSize()
                .disabled(messages.isEmpty)
            }
            TextEditor(text: $draft.message)
                .font(.body)
                .focused($editingMessage)
                .accessibilityLabel("Commit Message")
                .frame(height: 88)
                .padding(4)
                .background(.quaternary, in: .rect(cornerRadius: 6))

            HStack(spacing: 12) {
                Text("Select").foregroundStyle(.secondary)
                Group {
                    Button("Select All") { check(visibleRows.filter(\.canSelect)) }
                    Button("Deselect All") { draft.checked.removeAll() }
                    Button("New Files and Folders") { check(visibleRows.filter { $0.state == MSvnPathUnversioned }) }
                        .disabled(!draft.showUnversioned)
                    Button("Versioned") {
                        check(visibleRows.filter { $0.canSelect && $0.state != MSvnPathUnversioned })
                    }
                    Button("Modified") { check(visibleRows.filter { $0.state == MSvnPathModified }) }
                }
                .buttonStyle(.borderless)
                Spacer(minLength: 12)
                if !changelists.isEmpty {
                    Picker("Changelist", selection: $selectedChangelist) {
                        Text("All").tag(String?.none)
                        ForEach(changelists, id: \.self) { list in Text(list).tag(Optional(list)) }
                    }
                    .fixedSize()
                    .onChange(of: selectedChangelist) { _, _ in check(visibleRows.filter(\.canCommit)) }
                }
                Button("Refresh") { Task { await draft.refresh() } }
                    .help("F5")
            }
            .disabled(draft.isBusy)

            Table(visibleRows, selection: $focusedPath) {
                TableColumn("Include") { row in
                    Toggle("", isOn: $draft.checked.checkbox(for: row.id, isDirectory: row.isDirectory))
                        .labelsHidden()
                        .accessibilityLabel(row.relative(to: draft.operation.folder))
                        .disabled(!row.canSelect || draft.isBusy)
                }
                .width(48)
                TableColumn("Path") { row in
                    Text(row.relative(to: draft.operation.folder))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .help(row.path)
                        .onTapGesture(count: 2) {
                            openPreview(for: [row.id])
                        }
                }
                TableColumn("Status") { row in
                    Text(row.label(in: language))
                        .foregroundStyle(row.state == MSvnPathConflicted ? Color.red : Color.primary)
                }
                .width(min: 105, ideal: 125, max: 170)
                TableColumn("Operation") { row in
                    if row.canRestoreDirectory {
                        Button("Restore Directory…") { ask(.restoreDirectory, for: row) }
                            .disabled(draft.isBusy)
                    } else if row.canPrepare {
                        if row.state == MSvnPathUnversioned {
                            Button(row.isDirectory ? "Add This Directory Now" : "Add File Now") {
                                Task { await draft.prepareChange(row) }
                            }
                            .disabled(draft.isBusy)
                            .help(row.isDirectory ? "Directories and their children can be selected separately." : "Commit will add the file and any required parent directories.")
                        } else {
                            Button("Mark for Deletion") { Task { await draft.prepareChange(row) } }
                                .disabled(draft.isBusy)
                                .help(row.isDirectory ? "Selecting this item marks the entire directory for deletion when you commit." : "Selecting this item marks it for deletion when you commit.")
                        }
                    } else if row.state == MSvnPathConflicted {
                        Button("Handle Conflict…") { showDiff(row) }
                            .disabled(draft.isBusy)
                    } else if row.canOpenMergePreview {
                        Button("View Diff") { showDiff(row) }
                            .disabled(draft.isBusy)
                    }
                }
                .width(115)
            }
            .contextMenu(forSelectionType: String.self) { paths in
                if !draft.isBusy, paths.count == 1, let path = paths.first, let row = visibleRows.first(where: { $0.id == path }) {
                    rowMenu(row)
                }
            } primaryAction: { paths in
                openPreview(for: paths)
            }
            .overlay {
                if visibleRows.isEmpty {
                    if draft.isBusy {
                        ProgressView("Reading status…")
                    } else if draft.error == nil {
                        Text("No Changes to Commit").foregroundStyle(.secondary)
                    }
                }
            }

            if let notice = draft.updateNotice {
                Text(notice).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let error = draft.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            if draft.hasPreparedChanges {
                Text("Additions and deletions are scheduled locally and will remain if you cancel.")
                    .foregroundStyle(.secondary)
            }
            if selectedNewPaths {
                Text("Committing adds the selected items and any required parent directories.")
                    .foregroundStyle(.secondary)
            }
            if !selectedMissingPaths.isEmpty {
                Text(selectedMissingPaths.contains(where: \.isDirectory)
                    ? "Committing marks selected missing items as deleted. Selecting a missing directory commits its entire deletion."
                    : "Committing marks the selected missing files as deleted.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Toggle("Show unversioned items", isOn: $draft.showUnversioned)
                    .disabled(draft.isBusy)
                    .onChange(of: draft.showUnversioned) {
                        if !draft.showUnversioned {
                            draft.checked.subtract(draft.rows.lazy.filter { $0.state == MSvnPathUnversioned }.map(\.id))
                        }
                    }
                Text("Selected \(draft.checked.count) of \(visibleRows.count)")
                    .foregroundStyle(.secondary)
                if draft.isBusy && !draft.rows.isEmpty { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                    .disabled(draft.isBusy)
                Button("Commit") {
                    if let selection = draft.selection { finish(selection) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.selection == nil)
            }
        }
        .padding(18)
        .frame(minWidth: 650, minHeight: 455)
        .disabled(draft.isMergeOpen)
        .task {
            editingMessage = true
            await draft.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .svnWorkingCopyChanged)) { change in
            guard let root = change.object as? URL, FinderCheckoutAccess.contains(draft.operation.folder, in: root) else { return }
            Task { await draft.refresh() }
        }
        .onChange(of: changelists) { _, current in
            if let selectedChangelist, !current.contains(selectedChangelist) { self.selectedChangelist = nil }
        }
        .svnFilePreview($filePreview)
        .alert(MSvnWindowTitle.make(language.text(prompt.title)), isPresented: $showingPrompt, presenting: promptRow) { row in
            switch prompt {
            case .revert:
                Button("Revert", role: .destructive) { perform(.revert, on: row) }
            case .restoreDirectory:
                Button("Restore Directory") { perform(.restoreDirectory, on: row) }
            case .delete:
                Button("Delete", role: .destructive) { perform(.delete, on: row) }
            case .revision:
                TextField("Revision Number or HEAD", text: $revision)
                Button("Update") {
                    if let number = svnHistoryRevision(revision) { perform(.update(number), on: row) }
                }
                .disabled(svnHistoryRevision(revision) == nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            switch prompt {
            case .revert: Text("Revert local changes to \(row.relative(to: draft.operation.folder))? Existing file contents will be backed up.")
            case .restoreDirectory:
                Text("Restore \(row.relative(to: draft.operation.folder)) and its missing files from the working copy’s base revision? Files still on disk will be kept.")
            case .delete: Text("Delete \(row.relative(to: draft.operation.folder))? Existing items go to the Trash, including folder contents. Versioned items are scheduled for deletion.")
            case .revision: Text(verbatim: row.path)
            }
        }
    }

    @ViewBuilder private func rowMenu(_ row: SVNChangedPath) -> some View {
        let exists = SVNWorkingCopyDirectory.target(row.url) != nil
        if row.state == MSvnPathConflicted {
            Button("Handle Conflict…") { showDiff(row) }
        } else if !row.affectedByTreeConflict {
            if !row.isDirectory {
                if let preview = SVNFilePreview(change: row, in: draft.operation.folder) {
                    Button("View File Contents") { filePreview = preview }
                }
                if row.canOpenMergePreview {
                    Button("View Diff") { showDiff(row) }
                }
                Divider()
                Button("Revert") { ask(.revert, for: row) }
                    .disabled(!row.canUpdateFromCommit && row.state != MSvnPathAdded)
            }
            if row.canRestoreDirectory {
                Button("Restore Directory…") { ask(.restoreDirectory, for: row) }
            }
            Button("Export…") { chooseExport(for: row) }
                .disabled(!exists && ![MSvnPathDeleted, MSvnPathMissing].contains(row.state))
            Button("Update") { perform(.update(-1), on: row) }.disabled(!row.canUpdateFromCommit)
            if !row.isDirectory {
                Button("Update to Revision…") { ask(.revision, for: row) }.disabled(!row.canUpdateFromCommit)
            }
        }
        Divider()
        if !row.isDirectory {
            Button("Open File") { draft.openFile(row.url) }.disabled(!exists)
        }
        Button("Show in Finder") {
            if exists {
                NSWorkspace.shared.activateFileViewerSelecting([row.url])
            } else {
                var parent = row.url.deletingLastPathComponent()
                while SVNWorkingCopyDirectory.target(parent) == nil && parent.pathComponents.count > 1 {
                    parent.deleteLastPathComponent()
                }
                NSWorkspace.shared.open(parent)
            }
        }
        if row.state != MSvnPathConflicted && !row.affectedByTreeConflict {
            Button("Delete") { ask(.delete, for: row) }
                .disabled(row.url.pathComponents == draft.root.pathComponents || (!exists && row.state != MSvnPathMissing))
        }
        if !row.isDirectory {
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.path, forType: .string)
            }
        }
    }

    private func perform(_ action: SVNCommitRowAction, on row: SVNChangedPath) {
        Task { await draft.perform(action, on: row) }
    }

    private func ask(_ action: Prompt, for row: SVNChangedPath) {
        prompt = action
        promptRow = row
        revision = "HEAD"
        showingPrompt = true
    }

    private func chooseExport(for row: SVNChangedPath) {
        let picker: NSSavePanel
        if row.isDirectory {
            let directory = NSOpenPanel()
            directory.canChooseDirectories = true
            directory.canChooseFiles = false
            directory.message = language.text("Choose the folder in which to export \(row.url.lastPathComponent).")
            picker = directory
        } else {
            picker = NSSavePanel()
            picker.nameFieldStringValue = row.url.lastPathComponent
        }
        picker.title = MSvnWindowTitle.make(language.text("Export"))
        picker.prompt = language.text("Export")
        picker.canCreateDirectories = true
        guard picker.runModal() == .OK, let url = picker.url else { return }
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let destination = row.isDirectory ? url.appending(component: row.url.lastPathComponent) : url
            await draft.perform(.export(destination), on: row)
        }
    }

    private func check(_ rows: [SVNChangedPath]) {
        draft.checked = Set(rows.map(\.id))
    }

    private func previewRow(from paths: Set<String>) -> SVNChangedPath? {
        guard !draft.isBusy, paths.count == 1, let path = paths.first else { return nil }
        return visibleRows.first { $0.id == path && $0.canOpenCommitPreview }
    }

    private func contentPreview(from paths: Set<String>) -> SVNFilePreview? {
        guard !draft.isBusy, !draft.isMergeOpen, paths.count == 1, let path = paths.first,
              let row = visibleRows.first(where: { $0.id == path }) else { return nil }
        return SVNFilePreview(change: row, in: draft.operation.folder)
    }

    private func openPreview(for paths: Set<String>) {
        if let row = previewRow(from: paths) { showDiff(row) }
        else if let file = contentPreview(from: paths) { filePreview = file }
    }
}

struct SVNDiffView: View {
    @Environment(\.msvnLanguage) private var language

    let operation: WorkingCopyOperation
    let change: SVNChangedPath
    let title: String
    let close: () -> Void
    @State private var result: Result<WorkingCopyOperation.Diff, CheckoutRequest.Failure>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(change.relative(to: operation.folder)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                switch result {
                case .success(let diff):
                    ScrollView([.horizontal, .vertical]) {
                        Text(diff.text.isEmpty ? language.text("No Diff to Display") : diff.text)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    if diff.truncated { Text("Diff preview shows the first 512 KB.").foregroundStyle(.secondary) }
                case .failure(let error):
                    Text(error.message).foregroundStyle(.red).textSelection(.enabled)
                case nil:
                    ProgressView("Reading diff…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack {
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(minWidth: 570, minHeight: 340)
        .background(WindowFrameAnchor(role: "diff"))
        .task {
            result = await SVNWorker.run(language: language) { operation.diff(change) }
        }
    }
}

struct SVNCommitUpdateView: View {
    enum Choice { case cancel, review, update }
    let folder: URL
    let detail: String?
    let finish: @MainActor (Choice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let detail {
                Label("Update Before Committing?", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Text("A pending item is out of date. Update this folder, then review your changes in the commit window.")
                ScrollView {
                    Text(detail).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking for out-of-date items…")
                }
            }
            if detail != folder.path {
                Text(folder.path(percentEncoded: false))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { finish(.cancel) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open Commit Window") { finish(.review) }
                if detail != nil {
                    Button("Update and Review Changes") { finish(.update) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
        .frame(minWidth: 460, minHeight: detail == nil ? 130 : 205)
    }
}

@Observable final class SVNProgress {
    struct Row: Identifiable {
        let id: Int
        let change: SVNChangedPath
    }

    let folder: URL
    let root: URL
    var summary: String
    var detail = ""
    var icon: String?
    var rows: [Row] = []
    var dismiss: (() -> Void)?
    var reviewConflicts: (() -> Void)?
    var hasSkippedItems: Bool { rows.contains { $0.change.state == MSvnPathSkipped } }

    init(folder: URL, root: URL, summary: String) {
        self.folder = folder
        self.root = root
        self.summary = summary
    }

    func append(_ change: SVNChangedPath) {
        rows.append(Row(id: rows.count, change: change))
    }
}

struct SVNProgressView: View {
    @Environment(\.msvnLanguage) private var language
    let model: SVNProgress
    @State private var selectedRow: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                if let icon = model.icon {
                    Image(systemName: icon)
                        .font(.title2)
                        .foregroundStyle(icon == "checkmark.circle.fill" ? Color.green :
                            icon == "xmark.circle.fill" ? Color.red : Color.orange)
                } else {
                    ProgressView().controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.summary).font(.headline)
                    Text(model.folder.path(percentEncoded: false))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
                Spacer()
            }
            Table(model.rows, selection: $selectedRow) {
                TableColumn("Operation") { row in Text(row.change.label(in: language)) }
                    .width(min: 80, ideal: 110, max: 160)
                TableColumn("Path") { row in
                    Text(row.change.relative(to: model.folder))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(row.change.path)
                }
            }
            .svnPreviewFiles(Int.self) { id in
                guard model.dismiss != nil, let row = model.rows.first(where: { $0.id == id }) else { return nil }
                return SVNFilePreview(change: row.change, in: model.root)
            }
            if !model.detail.isEmpty {
                ScrollView {
                    Text(model.detail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 68)
            }
            HStack {
                Text("\(model.rows.count) operation entries").foregroundStyle(.secondary)
                Spacer()
                if let review = model.reviewConflicts {
                    Button("Review Conflicts…", action: review)
                }
                Button("Done") { model.dismiss?() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.dismiss == nil)
            }
        }
        .padding(18)
        .frame(minWidth: 540, minHeight: 310)
    }
}
#endif
