#if os(macOS)
import SwiftUI

struct SVNIgnoreView: View {
    @Environment(\.msvnLanguage) private var language

    private struct Removal {
        let detail: String
        let change: SVNMetadataChange
    }

    let editor: SVNMetadataEditor
    let close: () -> Void
    @State private var selection: SVNIgnoreRuleGroup.ID?
    @State private var details: SVNIgnoreRuleGroup?
    @State private var scope: SVNIgnoreScope = .direct
    @State private var input: String
    @State private var removal: Removal?
    @State private var confirmRemoval = false

    init(editor: SVNMetadataEditor, close: @escaping () -> Void) {
        self.editor = editor
        self.close = close
        let name = editor.target.mode == .ignore ? editor.target.folder.lastPathComponent : editor.target.suggestedName
        _input = State(initialValue: name.map(SVNIgnoreRuleGroup.literal) ?? "")
    }

    private var isItem: Bool { editor.target.mode == .ignore }
    private var selectedGroup: SVNIgnoreRuleGroup? { editor.ruleGroups.first { $0.id == selection } }
    private var hasDirectFolder: Bool {
        editor.snapshot?.directory.pathComponents == editor.target.ignoreDirectory.pathComponents
    }
    private var effectiveScope: SVNIgnoreScope { hasDirectFolder ? scope : .recursive }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SVNMetadataPath(url: editor.target.folder)
            if let snapshot = editor.snapshot {
                if isItem {
                    Text(stateLabel(snapshot.state)).font(.headline)
                }
                if !hasDirectFolder {
                    Text("The containing directory is unversioned. Recursive rules are saved in the nearest versioned parent.")
                        .foregroundStyle(.secondary)
                    SVNMetadataPath(url: snapshot.directory)
                }
            }

            Table(editor.ruleGroups, selection: $selection) {
                TableColumn("Rule") { group in
                    Text(group.patterns.isEmpty ? emptySummary(group) : group.patterns.joined(separator: "  ·  "))
                        .lineLimit(1)
                }
                TableColumn("Scope") { group in Text(language.text(group.scope.label)) }.width(min: 126, ideal: 155)
                TableColumn("Source") { group in
                    Text(group.source)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(group.source)
                        .foregroundStyle(.secondary)
                }
                .width(min: 145, ideal: 230)
            }
            .contextMenu(forSelectionType: SVNIgnoreRuleGroup.ID.self) { ids in
                if let group = group(for: ids) {
                    Button(detailsLabel(group)) { details = group }
                        .disabled(editor.busy)
                }
            } primaryAction: { ids in
                if !editor.busy { details = group(for: ids) }
            }
            .overlay {
                if editor.snapshot != nil && editor.ruleGroups.isEmpty {
                    Text("No Ignore Rules to Display")
                        .foregroundStyle(.secondary)
                }
            }

            Button(detailsLabel(selectedGroup)) {
                details = selectedGroup
            }
            .disabled(editor.busy || selectedGroup == nil)
            Divider()

            if let snapshot = editor.snapshot {
                if !isItem || snapshot.state.canSetProperties || snapshot.state.isUnversioned {
                    HStack {
                        if !isItem || snapshot.state.isUnversioned {
                            TextField("Name or pattern, such as *.log", text: $input)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel("Name or Pattern")
                        }
                        Picker("Scope", selection: Binding(get: { effectiveScope }, set: { scope = $0 })) {
                            if hasDirectFolder { Text(language.text(SVNIgnoreScope.direct.label)).tag(SVNIgnoreScope.direct) }
                            Text(language.text(SVNIgnoreScope.recursive.label)).tag(SVNIgnoreScope.recursive)
                        }
                        .fixedSize()
                        if isItem && snapshot.state.canSetProperties {
                            Button("Unversion and Ignore…") { add(to: snapshot, keepLocal: true) }
                        } else {
                            Button("Add Ignore Rule") { add(to: snapshot, keepLocal: false) }
                                .disabled(input.isEmpty)
                        }
                    }
                    .disabled(editor.busy)
                }
                if isItem && snapshot.state == MSvnItemIgnored && !editor.matchesSelectedItem {
                    Text("This item is covered by SVN client defaults or by an ignored ancestor.")
                        .foregroundStyle(.secondary)
                }
            }

            SVNMetadataFooter(editor: editor, close: close)
        }
        .padding(16)
        .frame(minWidth: 630, minHeight: 415)
        .task { await editor.reload() }
        .sheet(item: $details) { group in
            SVNIgnoreRuleGroupDetails(group: group, editor: editor)
        }
        .alert(MSvnWindowTitle.make(language.text("Unversion and Ignore")),
               isPresented: $confirmRemoval, presenting: removal) { action in
            Button("Unversion and Ignore", role: .destructive) {
                Task {
                    await editor.apply(action.change, notice: language.text("Local contents were kept. Version status and ignore rules were updated."))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(action.detail)
        }
    }

    private func group(for ids: Set<SVNIgnoreRuleGroup.ID>) -> SVNIgnoreRuleGroup? {
        guard ids.count == 1, let id = ids.first else { return nil }
        return editor.ruleGroups.first { $0.id == id }
    }

    private func detailsLabel(_ group: SVNIgnoreRuleGroup?) -> String {
        group?.editableFolder == nil ? language.text("View Rules…") : language.text("Edit Rules…")
    }

    private func emptySummary(_ group: SVNIgnoreRuleGroup) -> String {
        group.property.text == nil ? language.text("Cannot be read as text") : language.text("Empty rule")
    }

    private func stateLabel(_ state: MSvnItemState) -> String {
        switch state {
        case MSvnItemVersioned: language.text("Versioned")
        case MSvnItemAdded: language.text("Scheduled for addition")
        case MSvnItemIgnored: language.text("Ignored")
        case MSvnItemUnversioned: language.text("Unversioned")
        case MSvnItemScheduledDeletion: language.text("Scheduled for deletion")
        default: language.text("SVN status currently prevents changes to this item.")
        }
    }

    private func add(to snapshot: SVNMetadataSnapshot, keepLocal: Bool) {
        let item = editor.target.folder
        let name = item.lastPathComponent
        let pattern = keepLocal ? SVNIgnoreRuleGroup.literal(name) : input
        do {
            let change = try snapshot.addition(pattern: pattern, scope: effectiveScope, keepLocal: keepLocal ? item : nil)
            if keepLocal {
                let scopePath = snapshot.directory.path(percentEncoded: false)
                let scopeLabel = language.text(effectiveScope.label)
                let consequence = snapshot.state == MSvnItemAdded
                    ? language.text("This cancels the scheduled addition and keeps the local file or folder.")
                    : language.text("This keeps the local file or folder. The repository copy is removed when you commit the deletion.")
                removal = .init(
                    detail: language.text("\(name)\nIgnore scope: \(scopeLabel)\nRule location: \(scopePath)\n\n\(consequence)"),
                    change: change)
                confirmRemoval = true
            } else {
                Task {
                    if await editor.apply(change), !isItem { input = "" }
                }
            }
        } catch let failure as CheckoutRequest.Failure {
            editor.error = failure.message
        } catch {
            editor.error = error.localizedDescription
        }
    }

}

private struct SVNIgnoreRuleGroupDetails: View {
    @Environment(\.msvnLanguage) private var language

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var error: String?
    let group: SVNIgnoreRuleGroup
    let editor: SVNMetadataEditor

    init(group: SVNIgnoreRuleGroup, editor: SVNMetadataEditor) {
        self.group = group
        self.editor = editor
        _text = State(initialValue: group.property.text ?? "")
    }

    private var isEditable: Bool { group.editableFolder != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(MSvnWindowTitle.make(isEditable ? language.text("Edit Ignore Rules") : language.text("View Ignore Rules")))
                .font(.headline)
            Text(group.source)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
            Text(language.text(group.scope.label))
                .foregroundStyle(.secondary)

            if isEditable {
                Text("Enter one rule per line. Delete a line to remove its rule.").foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("Ignore Rules")
                    .disabled(editor.busy)
            } else {
                ScrollView {
                    Text(group.property.text ?? language.text("This property cannot be read as text."))
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                if editor.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(isEditable ? "Cancel" : "Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(editor.busy)
                if isEditable {
                    Button("Save", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(editor.busy || text.utf8.elementsEqual((group.property.text ?? "").utf8))
                }
            }
        }
        .padding(16)
        .frame(width: 550, height: 360)
        .interactiveDismissDisabled(editor.busy)
    }

    private func save() {
        do {
            guard let change = try group.replacement(with: text) else { return }
            error = nil
            Task {
                if await editor.apply(change) {
                    dismiss()
                } else {
                    error = editor.error
                }
            }
        } catch let failure as CheckoutRequest.Failure {
            error = failure.message
        } catch {
            self.error = error.localizedDescription
        }
    }
}
#endif
