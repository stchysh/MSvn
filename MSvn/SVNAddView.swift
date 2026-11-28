#if os(macOS)
import AppKit
import Observation
import SwiftUI

@Observable final class SVNAddModel {
    typealias Write = (@escaping @Sendable () -> SVNAddOperation.Outcome) async throws -> SVNAddOperation.Outcome

    let target: URL
    let root: URL
    private let recursive: Bool
    private let write: Write
    private var loaded = false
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
    let close: () -> Void
    @State private var selectedPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.target.path(percentEncoded: false))
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            HStack {
                Button("Select All") { model.checked = Set(model.rows.map(\.id)) }
                    .disabled(model.rows.isEmpty)
                Button("Deselect All") { model.checked.removeAll() }
                    .disabled(model.checked.isEmpty)
                Spacer()
                Button("Refresh") { Task { await model.refresh() } }.help("F5")
            }
            .disabled(model.busy)
            Table(model.rows, selection: $selectedPath) {
                TableColumn("Add") { row in
                    Toggle("", isOn: Binding(get: { model.checked.contains(row.id) }, set: { enabled in
                        if enabled { model.checked.insert(row.id) } else { model.checked.remove(row.id) }
                    }))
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
            .svnPreviewFiles(String.self) { id in
                guard !model.busy, let row = model.rows.first(where: { $0.id == id }) else { return nil }
                return SVNFilePreview(change: row, in: model.root)
            }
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
    }
}
#endif
