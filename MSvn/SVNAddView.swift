#if os(macOS)
import AppKit
import Observation
import SwiftUI

@Observable final class SVNAddModel {
    typealias Write = (@escaping @Sendable () -> SVNAddOperation.Outcome) async throws -> SVNAddOperation.Outcome

    let target: URL
    let root: URL
    private let recursive: Bool
    var directory: URL { recursive ? target : target.deletingLastPathComponent() }
    private let write: Write
    private var loaded = false
    private var reloadPending = false
    private(set) var rows: [SVNChangedPath] = []
    private(set) var busy = false
    private(set) var error: String?
    private(set) var message: String?
    var checked: Set<String> = []
    var autoProperties = true

    init(target: URL, root: URL, recursive: Bool, write: @escaping Write) {
        self.target = target
        self.root = root
        self.recursive = recursive
        self.write = write
    }

    func workingCopyChanged() {
        if busy {
            reloadPending = true
        } else {
            Task { await refresh() }
        }
    }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        message = nil
        await load()
    }

    func add() async {
        let selection = rows.filter { checked.contains($0.id) }
        guard !busy, !selection.isEmpty else { return }
        busy = true
        defer { busy = false }
        error = nil
        message = nil
        let root = root
        let autoProperties = autoProperties
        do {
            let outcome = try await write {
                SVNAddOperation.schedule(selection, in: root, autoProperties: autoProperties)
            }
            await load()
            if outcome.count > 0 {
                NotificationCenter.default.post(name: .svnWorkingCopyChanged, object: root)
                message = MSvnLocalization.text("Scheduled \(outcome.count) items for addition. Commit to save them to the repository.")
            }
            if let failure = outcome.failure { error = failure.displayMessage }
        } catch is CancellationError {
            return
        } catch {
            self.error = (error as? CheckoutRequest.Failure)?.displayMessage ?? error.localizedDescription
        }
    }

    private func load() async {
        repeat {
            reloadPending = false
            await readCandidates()
        } while reloadPending
    }

    private func readCandidates() async {
        let target = target
        let recursive = recursive
        do {
            rows = try await SVNWorker.runThrowing { try SVNAddOperation.candidates(at: target, recursive: recursive) }
            let ids = Set(rows.map(\.id))
            checked = loaded ? checked.intersection(ids) : ids
            loaded = true
        } catch {
            rows = []
            checked = []
            self.error = error.localizedDescription
        }
    }
}

struct SVNAddView: View {
    @Environment(\.msvnLanguage) private var language

    @Bindable var model: SVNAddModel
    let openIgnore: (FinderSVNRequest.Action, URL) -> Void
    let close: () -> Void
    @State private var filePreview: SVNFilePreview?
    @State private var selectedPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.target.path(percentEncoded: false))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button { openFolder(model.directory) } label: {
                    Label("Open Folder", systemImage: "folder")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Open Folder")
            }
            HStack {
                Button("Select All") { model.checked = Set(model.rows.map(\.id)) }
                    .disabled(model.rows.isEmpty)
                Button("Deselect All") { model.checked.removeAll() }
                    .disabled(model.checked.isEmpty)
                Spacer()
                Button("Manage Ignore Rules…") {
                    if let row = row(for: selectedPath) {
                        openIgnore(.ignore, row.url)
                    } else {
                        openIgnore(.ignoreRules, model.directory)
                    }
                }
                Button { Task { await model.refresh() } } label: {
                    HStack {
                        Text("Refresh")
                        Text(verbatim: "F5").foregroundStyle(.secondary)
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!)), modifiers: [])
            }
            .disabled(model.busy)
            Table(model.rows, selection: $selectedPath) {
                TableColumn("Add") { row in
                    Toggle("", isOn: $model.checked.checkbox(for: row.id, isDirectory: row.isDirectory))
                        .labelsHidden()
                        .accessibilityLabel(row.relative(to: model.root))
                        .disabled(model.busy)
                }
                .width(48)
                TableColumn("Path") { row in
                    Label(row.relative(to: model.root), systemImage: row.isDirectory ? "folder" : "doc")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(row.path)
                }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if !model.busy, let item = row(for: ids.first) {
                    if item.isDirectory {
                        Button("Open Folder") { openFolder(item.url) }
                    } else if let preview = SVNFilePreview(change: item, in: model.root) {
                        Button("View File Contents") { filePreview = preview }
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    Divider()
                    Button("Manage Ignore Rules…") { openIgnore(.ignore, item.url) }
                    Divider()
                    Button("Copy Path") { copy(item.path) }
                    Button("Copy Relative Path") { copy(item.relative(to: model.root)) }
                }
            } primaryAction: { ids in
                guard !model.busy, let item = row(for: ids.first) else { return }
                if item.isDirectory {
                    openFolder(item.url)
                } else {
                    filePreview = SVNFilePreview(change: item, in: model.root)
                }
            }
            .svnFilePreview($filePreview)
            .overlay {
                if model.rows.isEmpty && !model.busy && model.error == nil {
                    Text("No Items to Add").foregroundStyle(.secondary)
                }
            }
            if let message = model.message { Text(message).foregroundStyle(.secondary) }
            if let error = model.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            Text("Addition includes any required parent directories.")
                .foregroundStyle(.secondary)
            HStack {
                Toggle("Enable auto-properties", isOn: $model.autoProperties)
                    .disabled(model.busy)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Text("Selected \(model.checked.count) of \(model.rows.count)")
                    .foregroundStyle(.secondary)
                Button(model.message == nil ? language.text("Cancel") : language.text("Close"), action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.busy)
                Button("Add") { Task { await model.add() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy || model.checked.isEmpty)
            }
        }
        .padding(18)
        .frame(minWidth: 540, minHeight: 340)
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .svnWorkingCopyChanged)) { change in
            guard let root = change.object as? URL, root.pathComponents == model.root.pathComponents else { return }
            model.workingCopyChanged()
        }
    }

    private func row(for path: String?) -> SVNChangedPath? {
        guard let path else { return nil }
        return model.rows.first { $0.id == path }
    }

    private func openFolder(_ url: URL) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path(percentEncoded: false))
    }

    private func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
}
#endif
