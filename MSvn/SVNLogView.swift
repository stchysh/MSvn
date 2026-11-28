#if os(macOS)
import AppKit
import SwiftUI

struct SVNLogView: View {
    @Environment(\.msvnLanguage) private var language

    let location: SVNRepositoryLocation
    let loader: SVNRepositoryLoader
    let settings: MSvnSettings
    let registerRefresh: (@escaping () -> Void) -> Void

    @State private var revisions: [SVNLogRevision] = []
    var singleFile = false
    var chooseRevision: ((Int) -> Void)?
    @State private var selection: Set<SVNLogRevision.ID> = []
    @State private var pathSelection: String?
    @State private var comparison: SVNHistoryComparison?
    @State private var filePreview: SVNFilePreview?
    @State private var nextRevision: Int?
    @State private var hasLoaded = false
    @State private var query = ""
    @State private var dateFilter = false
    @State private var useStart = false
    @State private var useEnd = false
    @State private var startDate = Date()
    @State private var endDate = Date()
    @State private var onlyCurrentFolder = false
    @State private var stopAtCopy = false

    private var visibleRevisions: [SVNLogRevision] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let calendar = Calendar.current
        let firstDay = calendar.startOfDay(for: startDate)
        let lastDay = calendar.startOfDay(for: endDate)
        return revisions.filter { entry in
            if useStart || useEnd {
                guard let date = entry.date else { return false }
                let day = calendar.startOfDay(for: date)
                if useStart && day < firstDay || useEnd && day > lastDay { return false }
            }
            let metadata = ["r\(entry.revision)", entry.author, entry.message]
            return terms.allSatisfy { term in
                metadata.contains { $0.localizedStandardContains(term) }
                    || entry.changes.contains { $0.path.localizedStandardContains(term) }
            }
        }
    }

    var body: some View {
        let visible = visibleRevisions
        let selected = visible.first { selection.contains($0.id) }
        let paths = changes(in: selected)
        VStack(alignment: .leading, spacing: 12) {
            Text(location.address.absoluteString)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(location.address.absoluteString)
            HStack {
                TextField("Search revisions, authors, messages, or paths", text: $query)
                    .accessibilityLabel("Search Loaded Log")
                    .textFieldStyle(.roundedBorder)
                Button {
                    dateFilter.toggle()
                } label: {
                    Label(useStart || useEnd ? "Dates Filtered" : "Filter by Date", systemImage: "calendar")
                }
                .popover(isPresented: $dateFilter, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Start Date", isOn: $useStart)
                        DatePicker("Start Date", selection: $startDate, displayedComponents: .date)
                            .labelsHidden()
                            .disabled(!useStart)
                        Toggle("End Date", isOn: $useEnd)
                        DatePicker("End Date", selection: $endDate, displayedComponents: .date)
                            .labelsHidden()
                            .disabled(!useEnd)
                    }
                    .padding(16)
                }
            }

            VSplitView {
                Table(visible, selection: $selection) {
                    TableColumn("Revision") { entry in Text("r\(entry.revision)").monospacedDigit() }
                        .width(76)
                    TableColumn("Action") { entry in
                        Text(revisionActions(entry)).foregroundStyle(.secondary)
                    }
                    .width(72)
                    TableColumn("Author", value: \.author).width(min: 82, ideal: 115)
                    TableColumn("Date") { entry in SVNRepositoryDate(date: entry.date) }
                        .width(min: 132, ideal: 166)
                    TableColumn("Commit Message") { entry in
                        Text(entry.message.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
                            .lineLimit(1)
                    }
                }
                .contextMenu(forSelectionType: Int.self) { ids in
                    if singleFile && ids.count == 2 {
                        Button("Compare Selected Revisions") { compare(ids) }
                    }
                    if singleFile && ids.count == 1, let revision = ids.first {
                        let file = SVNHistoryFile(path: location.path, revision: revision, peg: location.pegRevision)
                        Button("View File Contents") { preview(file) }
                        Button("Save Historical File…") {
                            saveSVNHistory(file, using: loader)
                        }
                    }
                } primaryAction: { ids in
                    if singleFile, ids.count == 1, let revision = ids.first {
                        preview(.init(path: location.path, revision: revision, peg: location.pegRevision))
                    }
                }
                .overlay {
                    if visible.isEmpty && loader.error == nil {
                        if loader.isBusy {
                            ProgressView("Reading log…")
                        } else if hasLoaded {
                            Text(revisions.isEmpty ? "This Directory Has No Commits" : "No Matching Log Entries")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(minHeight: 130, idealHeight: 250)

                ScrollView {
                    Text(selected.map { $0.message.isEmpty ? language.text("This revision has no commit message") : $0.message }
                         ?? language.text("Select a revision to see its commit message"))
                        .foregroundStyle(selected == nil ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(.quaternary.opacity(0.35))
                .frame(minHeight: 62, idealHeight: 96)
                .accessibilityLabel("Full Commit Message")

                Table(paths, selection: $pathSelection) {
                    TableColumn("Changed Path") { change in
                        Text(change.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(change.path)
                    }
                    TableColumn("Action") { change in Text(change.label(in: language)) }.width(76)
                    TableColumn("Copied From") { change in
                        Text(change.copyFromPath ?? "—")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(change.copyFromPath ?? "")
                    }
                    .width(min: 125, ideal: 240)
                    TableColumn("Source Revision") { change in
                        Text(change.copyFromRevision.map { "r\($0)" } ?? "—").monospacedDigit()
                    }
                    .width(83)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let path = paths.first(where: { ids.contains($0.id) }) {
                        if let selected, !path.isDirectory, let file = visibleFile(for: path, revision: selected.revision) {
                            Button("View File Contents") { preview(file) }
                            Button("View Diff for This Revision") { compare(path, revision: selected.revision) }
                            Button("Save Historical File…") { saveSVNHistory(file, using: loader) }
                        }
                        Button("Copy Path") {
                            let clipboard = NSPasteboard.general
                            clipboard.clearContents()
                            clipboard.setString(path.path, forType: .string)
                        }
                    }
                } primaryAction: { ids in
                    if let selected, let path = paths.first(where: { ids.contains($0.id) && !$0.isDirectory }),
                       let file = visibleFile(for: path, revision: selected.revision) {
                        preview(file)
                    }
                }
                .overlay {
                    if let selected, paths.isEmpty, !selected.changes.isEmpty {
                        Text("This revision has no changes under the current directory").foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 115, idealHeight: 200)
            }

            SVNRepositoryReadStatus(loader: loader)

            HStack {
                if !singleFile { Toggle("Show only changed paths in this directory", isOn: $onlyCurrentFolder) }
                Toggle("Stop on copy or rename", isOn: $stopAtCopy)
                    .disabled(loader.isBusy)
                    .onChange(of: stopAtCopy) { _, _ in load(reset: true) }
                Spacer()
                Text("Showing \(visible.count) of \(revisions.count) revisions · \(paths.count) paths")
                    .foregroundStyle(.secondary)
            }
            HStack {
                if loader.isBusy { ProgressView().controlSize(.small) }
                if singleFile {
                    Button("Compare Selected Revisions") { compare(selection) }.disabled(selection.count != 2 || loader.isBusy)
                }
                if let chooseRevision {
                    Button("Choose Selected Revision") { if let id = selection.first { chooseRevision(id) } }
                        .disabled(selection.count != 1 || loader.isBusy)
                }
                Spacer()
                Button("Refresh") { load(reset: true) }
                    .disabled(loader.isBusy)
                    .help("F5")
                Button("Load Earlier Revisions") { load(reset: false) }
                    .disabled(nextRevision == nil || loader.isBusy)
            }
        }
        .padding(16)
        .frame(minWidth: 710, minHeight: 490)
        .task {
            registerRefresh { load(reset: true) }
            load(reset: true)
        }
        .onChange(of: visible.map(\.id)) { _, latest in
            selection.formIntersection(latest)
            if selection.isEmpty, let first = latest.first { selection = [first] }
        }
        .sheet(item: $comparison) { SVNHistoryComparisonView(result: $0) }
        .svnFilePreview($filePreview)
    }

    private func compare(_ ids: Set<Int>) {
        let versions = ids.sorted()
        guard versions.count == 2 else { return }
        let left = SVNHistoryFile(path: location.path, revision: versions[0], peg: location.pegRevision)
        let right = SVNHistoryFile(path: location.path, revision: versions[1], peg: location.pegRevision)
        loader.run { comparison = try await SVNHistoryComparison.load(left, right, using: loader) }
    }

    private func sides(for change: SVNLogRevision.Change, revision: Int) -> (left: SVNHistoryFile?, right: SVNHistoryFile?)? {
        guard let path = SVNRepositoryPath(change.path) else { return nil }
        let previous = max(0, revision - 1)
        let left: SVNHistoryFile?
        if let source = change.copyFromPath.flatMap(SVNRepositoryPath.init), let sourceRevision = change.copyFromRevision {
            left = SVNHistoryFile(path: source, revision: sourceRevision, peg: sourceRevision)
        } else {
            left = change.action == "A" ? nil : SVNHistoryFile(path: path, revision: previous, peg: previous)
        }
        let right = change.action == "D" ? nil : SVNHistoryFile(path: path, revision: revision, peg: revision)
        return (left, right)
    }

    private func compare(_ change: SVNLogRevision.Change, revision: Int) {
        guard let sides = sides(for: change, revision: revision) else { return }
        loader.run { comparison = try await SVNHistoryComparison.load(sides.left, sides.right, using: loader) }
    }

    private func visibleFile(for change: SVNLogRevision.Change, revision: Int) -> SVNHistoryFile? {
        guard let sides = sides(for: change, revision: revision) else { return nil }
        return sides.right ?? sides.left
    }

    private func preview(_ file: SVNHistoryFile) {
        loader.run { filePreview = try await file.preview(using: loader) }
    }

    private func load(reset: Bool) {
        guard let start = reset ? -1 : nextRevision else { return }
        let strict = stopAtCopy
        let pageSize = settings.logPageSize
        loader.run {
            let page = try await loader.request { try $0.logPage(start: start, size: pageSize, stopAtCopy: strict) }
            if reset { revisions = [] }
            revisions.append(contentsOf: page.revisions)
            hasLoaded = true
            nextRevision = page.nextRevision
        }
    }

    private func changes(in selected: SVNLogRevision?) -> [SVNLogRevision.Change] {
        guard let selected else { return [] }
        guard onlyCurrentFolder else { return selected.changes }
        return selected.changes.filter { change in
            guard let path = SVNRepositoryPath(change.path) else { return false }
            return location.path.contains(path) || path.contains(location.path)
        }
    }

    private func revisionActions(_ entry: SVNLogRevision) -> String {
        let actions = Set(entry.changes.map(\.action))
        return ["A", "M", "D", "R"].filter(actions.contains).joined(separator: " ")
    }
}
#endif
