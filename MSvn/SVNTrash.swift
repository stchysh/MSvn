#if os(macOS)
import AppKit
import Darwin
import Observation
import SwiftUI

nonisolated struct SVNTrashItem: Identifiable, Equatable, Sendable {
    struct Identity: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard url.withUnsafeFileSystemRepresentation({ path in
                path.map { lstat($0, &info) == 0 } ?? false
            }) else { return nil }
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    struct Contents: Equatable, Sendable {
        let count: Int
        let fingerprint: Int
    }

    let url: URL
    let state: MSvnPathState
    let identity: Identity
    let contents: Contents?

    var id: String { url.path(percentEncoded: false) }
    var directory: Bool { contents != nil }

    func relative(to folder: URL) -> String {
        SVNChangedPath(path: id, state: state, isDirectory: directory).relative(to: folder)
    }
}

nonisolated struct SVNTrashResult: Sendable {
    let moved: [URL: URL]
    let skipped: [SVNTrashItem]
    let error: String?
}

nonisolated enum SVNTrash {
    static func preview(in folder: URL, root: URL, matching selection: Set<String>? = nil) throws -> [SVNTrashItem] {
        guard let target = SVNWorkingCopyDirectory.target(folder), target.isDirectory,
              target.url.pathComponents == folder.pathComponents,
              case .insideWorkingCopy(let actualRoot) = SVNWorkingCopyDirectory.status(of: folder),
              actualRoot.pathComponents == root.pathComponents else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("The target directory has moved or the working copy is unavailable."))
        }
        let rows = try SVNWorkingStatus.read(folder, recursive: true)
        return rows.compactMap { row in
            guard selection?.contains(row.id) != false, !row.versioned, !row.external,
                  row.change.state == MSvnPathUnversioned || row.change.state == MSvnPathIgnored,
                  let item = SVNWorkingCopyDirectory.target(URL(filePath: row.id)),
                  item.url.pathComponents.count > folder.pathComponents.count,
                  SVNWorkingCopyDirectory.isEditableItem(item.url, in: folder),
                  let identity = SVNTrashItem.Identity(item.url) else { return nil }
            let contents = item.isDirectory ? contentsOfDirectory(item.url, device: identity.device) : nil
            guard !item.isDirectory || contents != nil else { return nil }
            return .init(url: item.url, state: row.change.state, identity: identity, contents: contents)
        }
    }

    @MainActor static func recycle(_ items: [SVNTrashItem], in folder: URL, root: URL) async throws -> SVNTrashResult {
        let current = try await SVNWorker.runThrowing {
            let approvedPaths = Set(items.map(\.id))
            let entries = try preview(in: folder, root: root, matching: approvedPaths)
            return Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let eligible = items.filter { current[$0.id] == $0 && SVNTrashItem.Identity($0.url) == $0.identity }
        let selectedDirectories = eligible.filter(\.directory).map { $0.url.pathComponents }
        let targets = eligible.filter { item in
            let components = item.url.pathComponents
            return !selectedDirectories.contains { components.count > $0.count && components.starts(with: $0) }
        }
        guard !targets.isEmpty else { return .init(moved: [:], skipped: items, error: nil) }

        let (moved, error): ([URL: URL], String?) = await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(targets.map(\.url)) { moved, error in
                continuation.resume(returning: (moved, error?.localizedDescription))
            }
        }
        let movedPaths = moved.keys.map(\.pathComponents)
        let skipped = items.filter { item in
            !movedPaths.contains { item.url.pathComponents.starts(with: $0) }
        }
        return .init(moved: moved, skipped: skipped, error: error)
    }

    private static func contentsOfDirectory(_ folder: URL, device: dev_t) -> SVNTrashItem.Contents? {
        var succeeded = true
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey],
            errorHandler: { _, _ in
                succeeded = false
                return false
            }) else { return nil }
        var count = 0
        var fingerprint = 0
        for case let child as URL in walker {
            guard child.lastPathComponent.lowercased() != ".svn", let identity = SVNTrashItem.Identity(child),
                  identity.device == device else { return nil }
            if (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { walker.skipDescendants() }
            // Combine entries without relying on the filesystem's enumeration order.
            var entry = Hasher()
            entry.combine(child.path(percentEncoded: false))
            entry.combine(identity)
            fingerprint ^= entry.finalize()
            count += 1
        }
        return succeeded ? .init(count: count, fingerprint: fingerprint) : nil
    }
}

@Observable final class SVNTrashModel {
    let folder: URL
    let root: URL
    private let recycle: ([SVNTrashItem]) async throws -> SVNTrashResult
    private(set) var items: [SVNTrashItem] = []
    private(set) var result: SVNTrashResult?
    private(set) var error: String?
    private(set) var busy = false
    var checked: Set<String> = []

    init(folder: URL, root: URL, recycle: @escaping ([SVNTrashItem]) async throws -> SVNTrashResult) {
        self.folder = folder
        self.root = root
        self.recycle = recycle
    }

    var selection: [SVNTrashItem] { items.filter { checked.contains($0.id) } }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        result = nil
        await load()
    }

    func move(_ selection: [SVNTrashItem]) async {
        guard !busy, !selection.isEmpty else { return }
        busy = true
        error = nil
        result = nil
        defer { busy = false }
        do {
            result = try await recycle(selection)
            if result?.moved.isEmpty == false {
                NotificationCenter.default.post(name: .svnWorkingCopyChanged, object: root)
            }
            await load()
        } catch is CancellationError {
        } catch {
            show(error)
        }
    }

    private func load() async {
        checked.removeAll()
        error = nil
        do {
            items = try await SVNWorker.runThrowing { [folder, root] in try SVNTrash.preview(in: folder, root: root) }
        } catch {
            items = []
            show(error)
        }
    }

    private func show(_ error: Error) {
        self.error = (error as? CheckoutRequest.Failure)?.displayMessage ?? error.localizedDescription
    }
}

struct SVNTrashView: View {
    @Environment(\.msvnLanguage) private var language

    @Bindable var model: SVNTrashModel
    let close: () -> Void
    @State private var pending: [SVNTrashItem] = []
    @State private var confirm = false
    @State private var selectedPath: String?
    @State private var skippedPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SVNMetadataPath(url: model.folder)
            HStack {
                Text("Select items to move to the Trash. Selecting a folder includes its contents.")
                Spacer()
                Button("Refresh Preview") { Task { await model.refresh() } }.disabled(model.busy)
            }
            Table(model.items, selection: $selectedPath) {
                TableColumn("Remove") { item in
                    Toggle("", isOn: Binding(get: { model.checked.contains(item.id) }, set: { include in
                        if include { model.checked.insert(item.id) } else { model.checked.remove(item.id) }
                    }))
                    .labelsHidden()
                    .accessibilityLabel(item.relative(to: model.folder))
                    .disabled(model.busy)
                }
                .width(54)
                TableColumn("Path") { item in Text(item.relative(to: model.folder)).lineLimit(1).truncationMode(.middle).help(item.id) }
                TableColumn("Status") { item in
                    Text(item.state == MSvnPathIgnored ? "Ignored" : "Untracked")
                }
                .width(85)
                TableColumn("Scope") { item in
                    if let contents = item.contents { Text("Folder with \(contents.count) items") }
                    else { Text("File") }
                }
                .width(min: 115, ideal: 135)
            }
            .svnPreviewFiles(String.self) { preview(in: model.items, id: $0) }
            .overlay {
                if model.items.isEmpty && !model.busy { Text("No Items to Move to Trash").foregroundStyle(.secondary) }
            }
            if let result = model.result { report(result) }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Text("Selected \(model.selection.count) of \(model.items.count)").foregroundStyle(.secondary)
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction).disabled(model.busy)
                Button("Move to Trash…") {
                    pending = model.selection
                    confirm = true
                }
                .disabled(model.busy || model.selection.isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 650, minHeight: 410)
        .task { await model.refresh() }
        .alert(MSvnWindowTitle.make(language.text("Move to Trash")), isPresented: $confirm) {
            Button("Move to Trash", role: .destructive) { Task { await model.move(pending) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Move \(pending.count) selected items to the Trash? Selected folders include their contents.")
        }
    }

    private func report(_ result: SVNTrashResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Moved \(result.moved.count) to the Trash · Skipped \(result.skipped.count).")
            if !result.skipped.isEmpty {
                Text("These items changed or could not be moved to the Trash")
                List(result.skipped, selection: $skippedPath) { item in
                    Text(item.relative(to: model.folder)).lineLimit(1).truncationMode(.middle).help(item.id)
                }
                .listStyle(.plain)
                .svnPreviewFiles(String.self) { preview(in: result.skipped, id: $0) }
                .frame(height: 86)
            }
            if let error = result.error { Text(error).textSelection(.enabled) }
        }
        .foregroundStyle(.secondary)
    }

    private func preview(in items: [SVNTrashItem], id: String) -> SVNFilePreview? {
        guard !model.busy, let item = items.first(where: { $0.id == id }), !item.directory else { return nil }
        return SVNFilePreview(url: item.url, in: model.root)
    }
}
#endif
