#if os(macOS)
import AppKit
import SwiftUI

struct SVNRepositoryBrowserView: View {
    @Environment(\.msvnLanguage) private var language

    private struct Address: Equatable {
        let path: SVNRepositoryPath
        let revision: Int

        var revisionLabel: String { revision < 0 ? "HEAD" : String(revision) }
    }

    private struct TreeRow: Identifiable {
        let path: SVNRepositoryPath
        var id: SVNRepositoryPath { path }
    }

    let location: SVNRepositoryLocation
    let loader: SVNRepositoryLoader
    let registerRefresh: (@escaping () -> Void) -> Void
    let chooseDirectory: ((URL, Int) -> Void)?

    @State private var addressField: String
    @State private var revisionField = "HEAD"
    @State private var history: [Address] = []
    @State private var position = 0
    @State private var directories: [SVNRepositoryPath: [SVNRepositoryItem]] = [:]
    @State private var expanded: Set<SVNRepositoryPath> = [.root]
    @State private var selection: SVNRepositoryItem.ID?
    @State private var preview: SVNFilePreview?

    init(location: SVNRepositoryLocation, loader: SVNRepositoryLoader,
         registerRefresh: @escaping (@escaping () -> Void) -> Void,
         chooseDirectory: ((URL, Int) -> Void)? = nil) {
        self.location = location
        self.loader = loader
        self.registerRefresh = registerRefresh
        self.chooseDirectory = chooseDirectory
        _addressField = State(initialValue: location.address.absoluteString)
    }

    private var current: Address? { history.indices.contains(position) ? history[position] : nil }
    private var entries: [SVNRepositoryItem] { current.flatMap { directories[$0.path] } ?? [] }
    private var selectedItem: SVNRepositoryItem? { entries.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(position == 0)
                    .help("Back")
                    .accessibilityLabel("Back")
                Button { goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(position + 1 >= history.count)
                    .help("Forward")
                    .accessibilityLabel("Forward")
                Button {
                    if let path = current?.path.parent { openFolder(path) }
                } label: { Image(systemName: "arrow.up") }
                    .disabled(current?.path.parent == nil)
                    .help("Parent Folder")
                    .accessibilityLabel("Parent Folder")
                TextField("Repository URL or absolute repository path", text: $addressField)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Repository URL")
                    .onSubmit(loadAddress)
                TextField("HEAD", text: $revisionField)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 76)
                    .accessibilityLabel("Revision Number")
                    .help("Enter HEAD or a revision number")
                    .onSubmit(loadAddress)
                Button("Go", action: loadAddress)
            }
            .disabled(loader.isBusy)

            HSplitView {
                List(treeRows(from: .root)) { row in
                    treeItem(row.path)
                }
                .listStyle(.sidebar)
                .frame(minWidth: 175, idealWidth: 240, maxWidth: 420)

                Table(entries, selection: $selection) {
                    TableColumn("Name") { entry in
                        Label(entry.name, systemImage: entry.isDirectory ? "folder.fill" : "doc")
                            .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(entry.name)
                    }
                    TableColumn("Revision") { entry in
                        Text(entry.revision.map { "r\($0)" } ?? "—").monospacedDigit()
                    }
                    .width(72)
                    TableColumn("Author", value: \.author)
                        .width(min: 78, ideal: 110)
                    TableColumn("Size") { entry in
                        Text(entry.size.map { $0.formatted(.byteCount(style: .file)) } ?? "—")
                            .monospacedDigit()
                    }
                    .width(82)
                    TableColumn("Last Modified") { entry in SVNRepositoryDate(date: entry.date) }
                        .width(min: 124, ideal: 158)
                }
                .contextMenu(forSelectionType: String.self) { names in
                    if let entry = entry(for: names), let current {
                        Button(entry.isDirectory ? "Open Folder" : "Preview File") { open(entry) }
                        if !entry.isDirectory {
                            Button("Save Historical File…") {
                                saveSVNHistory(.init(path: current.path.appending(entry.name), revision: current.revision,
                                    peg: current.revision), using: loader)
                            }
                        }
                        Button("Copy Repository URL") { copyURL(current.path.appending(entry.name)) }
                    }
                } primaryAction: { names in
                    if let entry = entry(for: names) { open(entry) }
                }
                .overlay {
                    if entries.isEmpty && loader.error == nil {
                        if loader.isBusy {
                            ProgressView("Reading repository…")
                        } else if current != nil {
                            Text("This Directory Is Empty at the Selected Revision").foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(minWidth: 520)
            }
            .disabled(loader.isBusy)

            SVNRepositoryReadStatus(loader: loader)

            HStack {
                if loader.isBusy { ProgressView().controlSize(.small) }
                if let current {
                    let folderCount = entries.filter(\.isDirectory).count
                    Text("\(folderCount) folders, \(entries.count - folderCount) files · \(current.revisionLabel)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") { refresh() }
                    .disabled(loader.isBusy)
                    .help("F5")
                Button(selectedItem?.isDirectory == true ? "Open Folder" : "Preview File") {
                    if let selectedItem { open(selectedItem) }
                }
                .disabled(selectedItem == nil || loader.isBusy)
                if let chooseDirectory, let current {
                    Button("Choose Current Folder") { chooseDirectory(location.url(for: current.path), current.revision) }
                        .disabled(loader.isBusy)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 745, minHeight: 430)
        .task {
            registerRefresh(refresh)
            navigate(.init(path: location.path, revision: -1))
        }
        .svnFilePreview($preview)
    }

    private func treeItem(_ path: SVNRepositoryPath) -> some View {
        let isCurrent = current?.path == path
        return HStack(spacing: 4) {
            Button {
                toggle(path)
            } label: {
                Image(systemName: expanded.contains(path) ? "chevron.down" : "chevron.right")
                    .font(.caption)
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(expanded.contains(path) ? "Collapse Folder" : "Expand Folder")
            Button {
                openFolder(path)
            } label: {
                Label(path.components.last ?? language.text("Repository Root"),
                      systemImage: isCurrent ? "folder.fill" : "folder")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
            .help(location.url(for: path).absoluteString)
        }
        .padding(.leading, CGFloat(path.components.count) * 12)
    }

    private func treeRows(from path: SVNRepositoryPath) -> [TreeRow] {
        var rows = [TreeRow(path: path)]
        guard expanded.contains(path) else { return rows }
        var folders = Set((directories[path] ?? []).lazy.filter(\.isDirectory).map { path.appending($0.name) })
        // A server may grant access to the selected directory without letting us list its parents.
        if let current, path.contains(current.path), current.path.components.count > path.components.count {
            folders.insert(path.appending(current.path.components[path.components.count]))
        }
        for folder in folders.sorted(by: { $0.value.localizedStandardCompare($1.value) == .orderedAscending }) {
            rows.append(contentsOf: treeRows(from: folder))
        }
        return rows
    }

    private func toggle(_ path: SVNRepositoryPath) {
        if expanded.remove(path) != nil { return }
        guard directories[path] == nil else {
            expanded.insert(path)
            return
        }
        let revision = current?.revision ?? -1
        loader.run {
            directories[path] = try await loader.request { try $0.list(path, at: revision) }
            expanded.insert(path)
        }
    }

    private func loadAddress() {
        guard !loader.isBusy else { return }
        let revisionText = revisionField.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let revision = revisionText == "head" ? -1 : Int(revisionText.hasPrefix("r") ? String(revisionText.dropFirst()) : revisionText)
        guard let revision, revision >= (revisionText == "head" ? -1 : 0) else {
            loader.error = language.text("Enter HEAD or a valid SVN revision number.")
            return
        }

        let path = addressField.hasPrefix("/") ? SVNRepositoryPath(addressField)
            : CheckoutRequest.repositoryURL(from: addressField).flatMap { location.path(for: $0) }
        guard let path else {
            loader.error = language.text("Enter a URL in this repository or an absolute path starting with /.")
            return
        }
        navigate(.init(path: path, revision: revision))
    }

    private func refresh() {
        navigate(current ?? .init(path: location.path, revision: -1), reload: true)
    }

    private func goBack() {
        guard history.indices.contains(position - 1) else { return }
        navigate(history[position - 1], position: position - 1)
    }

    private func goForward() {
        guard history.indices.contains(position + 1) else { return }
        navigate(history[position + 1], position: position + 1)
    }

    private func openFolder(_ path: SVNRepositoryPath) {
        navigate(.init(path: path, revision: current?.revision ?? -1))
    }

    private func navigate(_ target: Address, position nextPosition: Int? = nil, reload: Bool = false) {
        loader.run {
            let listing = try await loader.request { try $0.list(target.path, at: target.revision) }
            if current?.revision != target.revision || reload { directories = [:] }
            directories[target.path] = listing
            expanded.formUnion(target.path.ancestors)
            expanded.insert(target.path)
            if let nextPosition {
                position = nextPosition
            } else if current != target {
                history = Array(history.prefix(position + 1)) + [target]
                position = history.count - 1
            }
            addressField = location.url(for: target.path).absoluteString
            revisionField = target.revisionLabel
            selection = nil
            for ancestor in target.path.ancestors where directories[ancestor] == nil {
                do {
                    directories[ancestor] = try await loader.request { try $0.list(ancestor, at: target.revision) }
                } catch {
                    // Browsing the selected folder can still work with restricted access higher up.
                    break
                }
            }
        }
    }

    private func entry(for names: Set<String>) -> SVNRepositoryItem? {
        guard names.count == 1, let name = names.first else { return nil }
        return entries.first { $0.name == name }
    }

    private func open(_ item: SVNRepositoryItem) {
        guard let current, !loader.isBusy else { return }
        let path = current.path.appending(item.name)
        if item.isDirectory {
            openFolder(path)
        } else {
            let file = SVNHistoryFile(path: path, revision: current.revision, peg: current.revision)
            loader.run { preview = try await file.preview(using: loader) }
        }
    }

    private func copyURL(_ path: SVNRepositoryPath) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.setString(location.url(for: path).absoluteString, forType: .string)
    }
}
#endif
