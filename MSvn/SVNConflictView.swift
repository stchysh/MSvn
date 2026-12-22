#if os(macOS)
import AppKit
import Observation
import SwiftUI

@Observable final class SVNConflictModel {
    let change: SVNChangedPath
    let access: SVNConflictAccess
    private let refreshCommit: () async -> Void
    private(set) var current: SVNConflict?
    private(set) var detailed: SVNConflict?
    private(set) var editorProblem: String?
    private(set) var error: String?
    private(set) var backup: URL?
    private(set) var busy = false
    private var detailsTask: Task<Void, Never>?

    init(change: SVNChangedPath, access: SVNConflictAccess, refreshCommit: @escaping () async -> Void) {
        self.change = change
        self.access = access
        self.refreshCommit = refreshCommit
    }

    var loadingDetails: Bool { detailsTask != nil }
    var canEditText: Bool { current?.offers(MSvnFinishText) == true && editorProblem == nil }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        await loadLocal()
        await refreshCommit()
    }

    private func loadLocal() async {
        detailed = nil
        let change = change, root = access.root
        do {
            (current, editorProblem) = try await access.read(details: false) { _ in
                let conflict = try SVNConflict.read(change.url, root: root)
                var problem: String?
                if conflict.offers(MSvnFinishText) {
                    do { _ = try SVNMergeDocument.open(change) }
                    catch { problem = error.localizedDescription }
                }
                return (conflict, problem)
            }
        } catch {
            current = nil
            self.error = error.localizedDescription
        }
    }

    func loadDetails() {
        guard !busy else { return }
        busy = true
        error = nil
        let url = change.url, root = access.root
        detailsTask = Task {
            defer { busy = false; detailsTask = nil }
            do {
                let details = try await access.read(details: true) { auth in
                    try SVNConflict.read(url, root: root, details: true, auth: auth)
                }
                try Task.checkCancellation()
                if details.tree != nil { detailed = details }
                else { await loadLocal(); await refreshCommit() }
            } catch is CancellationError {
                // The locally available description remains visible.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func cancelDetails() { detailsTask?.cancel() }

    func resolve(_ action: MSvnConflictAction, property: String? = nil, preview: SVNConflict? = nil) async {
        let expected = preview ?? (action == MSvnKeepDirectory || action == MSvnMergeDirectories ? detailed : current)
        guard !busy, let expected, expected.offers(action) else { return }
        busy = true
        defer { busy = false }
        let root = access.root
        var failure: String?
        do {
            try await access.write {
                let backup = try await access.read(details: expected.details) { auth in
                    try expected.resolve(action, property: property, root: root, auth: auth)
                }
                if let backup { self.backup = backup }
            }
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
        error = nil
        await loadLocal()
        await refreshCommit()
        if let failure { error = failure }
    }

    func reveal() {
        var item = change.url
        while SVNTrashItem.Identity(item) == nil && item.pathComponents.count > 1 { item.deleteLastPathComponent() }
        NSWorkspace.shared.activateFileViewerSelecting([item])
    }
}

struct SVNConflictView: View {
    @Environment(\.msvnLanguage) private var language
    let model: SVNConflictModel
    let editText: (SVNConflict) -> Void
    let close: () -> Void
    private struct Confirmation {
        let action: MSvnConflictAction
        let preview: SVNConflict
    }
    @State private var confirmation: Confirmation?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: model.change.path)
                .font(.headline)
                .textSelection(.enabled)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let conflict = model.current {
                        if !conflict.hasConflict { Text("SVN reports no remaining conflicts on this path.") }
                        if conflict.text { content(conflict) }
                        ForEach(conflict.properties) { property in propertySection(property, conflict: conflict) }
                        if let tree = model.detailed ?? model.current, let details = tree.tree { treeSection(tree, details: details) }
                    }
                    if let backup = model.backup {
                        Text("Working file backup: \(backup.path(percentEncoded: false))").textSelection(.enabled)
                        Button("Show Backup in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                    }
                    if let error = model.error { Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Show in Finder") { model.reveal() }
                Button("Refresh") { Task { await model.refresh() } }.disabled(model.busy)
                if model.busy { ProgressView().controlSize(.small) }
                if model.loadingDetails { Button("Cancel Loading") { model.cancelDetails() } }
                Spacer()
                Button(model.current?.hasConflict == false ? "Close" : "Handle Later", action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.busy)
            }
        }
        .padding(16)
        .frame(minWidth: 540, minHeight: 360)
        .task { await model.refresh() }
        .alert(MSvnWindowTitle.make(language.text("Confirm Conflict Resolution")),
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { choice in
            Button("Continue") { Task { await model.resolve(choice.action, preview: choice.preview) } }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            switch choice.action {
            case MSvnTakeFile: Text("MSvn will back up the current working file and replace its entire contents with the incoming file.")
            case MSvnTakeBaseFile: Text("MSvn will back up the current working file and replace its entire contents with the SVN conflict base.")
            case MSvnKeepDirectory: Text("Keep this directory and its contents. SVN may leave the directory scheduled for addition with history.")
            case MSvnMergeDirectories: Text("Combine the two directories. SVN will retain the paths on disk and bring in the verified incoming paths. Review the resulting working-copy status.")
            default: Text("Keep the current file and resolve its content conflict?")
            }
        }
    }

    @ViewBuilder private func content(_ conflict: SVNConflict) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(conflict.binary ? "Binary File Conflict" : "Text Conflict").font(.headline)
            if let mime = conflict.mime { Text(verbatim: mime).foregroundStyle(.secondary) }
            if conflict.binary {
                VStack(alignment: .leading) {
                    if conflict.offers(MSvnKeepFile) {
                        Button("Keep Current File…") { confirmation = .init(action: MSvnKeepFile, preview: conflict) }
                    }
                    if conflict.offers(MSvnTakeFile) {
                        Button("Back Up and Take Incoming File…") { confirmation = .init(action: MSvnTakeFile, preview: conflict) }
                    }
                    if conflict.offers(MSvnTakeBaseFile) {
                        Button("Back Up and Take Conflict Base…") { confirmation = .init(action: MSvnTakeBaseFile, preview: conflict) }
                    }
                }
            } else if model.canEditText {
                Button("Open Merge Editor…") { editText(conflict) }
            }
            if let problem = model.editorProblem {
                Text(verbatim: problem).foregroundStyle(.secondary)
            } else if !model.canEditText && !conflict.offers(MSvnKeepFile) && !conflict.offers(MSvnTakeFile) &&
                        !conflict.offers(MSvnTakeBaseFile) {
                Text("SVN has no applicable content action for this item. Inspect the working file and refresh the status.")
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(model.busy)
    }

    private func propertySection(_ property: SVNConflict.Property, conflict: SVNConflict) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                propertyValue("Local Value", property.working, absent: "Property Absent")
                propertyValue("Incoming Value", property.incoming, absent: "Delete Property")
                propertyValue("Working-Copy Base", property.base, absent: "No Baseline Value")
                propertyValue("Previous Repository Value", property.previous, absent: "No Baseline Value")
                HStack {
                    if conflict.offers(MSvnKeepProperty) {
                        Button("Keep Local Value") { Task { await model.resolve(MSvnKeepProperty, property: property.id, preview: conflict) } }
                    }
                    if conflict.offers(MSvnTakeProperty) {
                        Button(property.incoming == nil ? "Apply Incoming Deletion" : "Use Incoming Value") {
                            Task { await model.resolve(MSvnTakeProperty, property: property.id, preview: conflict) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Property Conflict · \(property.id)").font(.headline)
        }
        .disabled(model.busy)
    }

    private func propertyValue(_ title: LocalizedStringResource, _ data: Data?, absent: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            if let data {
                if data.isEmpty { Text("Empty Value").italic() }
                else if let string = String(data: data, encoding: .utf8),
                        !string.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" && $0 != "\t" && $0 != "\r" }) {
                    Text(verbatim: string).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                } else {
                    Text("Base64 · \(data.base64EncodedString())").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
            } else { Text(absent).italic() }
        }
    }

    private func treeSection(_ conflict: SVNConflict, details tree: SVNConflict.Tree) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Tree Conflict").font(.headline)
            Text("Operation · \(language.text(operation(tree.operation)))")
            Text("SVN node · \(language.text(kind(conflict.nodeKind)))   On disk · \(language.text(kind(conflict.diskKind)))")
            Text("Local reason · \(language.text(localReason(tree.localReason)))")
            Text("Incoming change · \(language.text(incomingAction(tree.incomingAction)))")
            if let path = tree.old.path, tree.old.revision >= 0 { Text("Previous · ^/\(path)@\(tree.old.revision)") }
            if let path = tree.new.path, tree.new.revision >= 0 { Text("Incoming · ^/\(path)@\(tree.new.revision)") }
            if model.detailed != nil {
                Text(verbatim: tree.incomingDescription).foregroundStyle(.secondary)
                Text(verbatim: tree.localDescription).foregroundStyle(.secondary)
            }
            if let contents = conflict.directoryContents { Text("Local items in this directory · \(contents.count)") }
            if let path = tree.overlapPath {
                Text("Incoming path requires manual review · \(path)").foregroundStyle(.secondary)
            }
            if !tree.incomingChildren.isEmpty {
                DisclosureGroup("Incoming Paths") {
                    Text(verbatim: tree.incomingChildren.joined(separator: "\n")).font(.system(.caption, design: .monospaced))
                }
            }
            if conflict.offers(MSvnKeepDirectory) {
                Button("Keep Local Directory…") { confirmation = .init(action: MSvnKeepDirectory, preview: conflict) }
            } else if conflict.offers(MSvnMergeDirectories) {
                Button("Merge Directories…") { confirmation = .init(action: MSvnMergeDirectories, preview: conflict) }
            } else if conflict.text {
                Text("Process the content conflict first to check repository details for this tree conflict.").foregroundStyle(.secondary)
            } else if model.detailed == nil {
                Text("Load repository details to check for a supported directory action.").foregroundStyle(.secondary)
            } else {
                Text("Review the paths and changes above in Finder or in SVN, then refresh. SVN has no verified directory action for this state.")
                    .foregroundStyle(.secondary)
            }
            if !conflict.text { Button("Load Repository Details") { model.loadDetails() } }
        }
        .textSelection(.enabled)
        .disabled(model.busy)
    }

    private func operation(_ operation: Int32) -> LocalizedStringResource {
        switch operation {
        case 1: "Update"
        case 2: "Switch"
        case 3: "Merge"
        default: "Unknown"
        }
    }

    private func kind(_ kind: Int32) -> LocalizedStringResource {
        switch kind {
        case 0: "Absent"
        case 1: "File"
        case 2: "Directory"
        case 4: "Symbolic Link"
        default: "Unknown"
        }
    }

    private func localReason(_ reason: Int32) -> LocalizedStringResource {
        switch reason {
        case 0: "Edited"
        case 1: "Obstructed"
        case 2: "Scheduled for deletion"
        case 3: "Missing"
        case 4: "Unversioned"
        case 5: "Added"
        case 6: "Replaced"
        case 7: "Moved Away"
        case 8: "Moved Here"
        default: "Unknown"
        }
    }

    private func incomingAction(_ action: Int32) -> LocalizedStringResource {
        switch action {
        case 0: "Edit"
        case 1: "Add"
        case 2: "Delete or Move"
        case 3: "Replace"
        default: "Unknown"
        }
    }
}
#endif
