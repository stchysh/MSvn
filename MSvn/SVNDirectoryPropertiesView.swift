#if os(macOS)
import SwiftUI

struct SVNDirectoryPropertiesView: View {
    @Environment(\.msvnLanguage) private var language

    private struct Draft: Identifiable {
        let initial: SVNLocalProperty?
        var id: String { initial?.name ?? "" }
    }

    let editor: SVNMetadataEditor
    let close: () -> Void
    @State private var selection: SVNLocalProperty.ID?
    @State private var draft: Draft?
    @State private var deletion: SVNLocalProperty?
    @State private var confirmDeletion = false

    private var selected: SVNLocalProperty? { editor.snapshot?.properties.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SVNMetadataPath(url: editor.target.folder)
            Table(editor.snapshot?.properties ?? [], selection: $selection) {
                TableColumn("Property", value: \.name).width(min: 130, ideal: 185)
                TableColumn("Value") { property in
                    Text(property.text?.replacingOccurrences(of: "\n", with: "  ") ?? binaryLabel(property))
                        .lineLimit(1)
                }
                TableColumn("Source") { property in
                    Text(property.source ?? language.text("Current directory"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .help(property.source ?? "")
                }
                .width(min: 120, ideal: 225)
            }
            .overlay {
                if let snapshot = editor.snapshot, snapshot.properties.isEmpty {
                    Text(snapshot.state.canSetProperties ? "This Directory Has No SVN Properties" : "Add this directory to version control to set properties.")
                        .foregroundStyle(.secondary)
                }
            }

            if let selected {
                ScrollView {
                    Text(selected.text ?? binaryLabel(selected))
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 72)
                .padding(8)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
            }

            HStack {
                Button("New…") { draft = Draft(initial: nil) }
                    .disabled(editor.snapshot?.state.canSetProperties != true)
                Button("Edit…") { draft = Draft(initial: selected) }
                    .disabled(selected == nil || selected?.source != nil || selected?.text == nil)
                Button("Delete…") {
                    deletion = selected
                    confirmDeletion = true
                }
                .disabled(selected == nil || selected?.source != nil)
                if selected?.source != nil {
                    Text("Edit inherited properties at their source.").foregroundStyle(.secondary)
                }
            }
            .disabled(editor.busy)
            SVNMetadataFooter(editor: editor, close: close)
        }
        .padding(16)
        .frame(minWidth: 630, minHeight: 420)
        .task { await editor.reload() }
        .sheet(item: $draft) { draft in
            SVNPropertyValueEditor(initial: draft.initial) { name, text in
                let value = name.hasPrefix("svn:")
                    ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    : text
                let change = SVNMetadataChange(folder: editor.target.folder, name: name, expected: draft.initial?.value,
                                               value: Data(value.utf8))
                Task { await editor.apply(change) }
            }
        }
        .alert(MSvnWindowTitle.make(language.text("Delete Property")), isPresented: $confirmDeletion, presenting: deletion) { property in
            Button("Delete", role: .destructive) {
                let change = SVNMetadataChange(folder: editor.target.folder, name: property.name, expected: property.value, value: nil)
                Task { await editor.apply(change) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { property in
            Text("Remove the \(property.name) property from this directory?")
        }
    }

    private func binaryLabel(_ property: SVNLocalProperty) -> String {
        language.text("Binary property (\(property.value.count) bytes)")
    }
}

private struct SVNPropertyValueEditor: View {
    @Environment(\.msvnLanguage) private var language

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var text: String
    let initial: SVNLocalProperty?
    let save: (String, String) -> Void

    init(initial: SVNLocalProperty?, save: @escaping (String, String) -> Void) {
        self.initial = initial
        self.save = save
        _name = State(initialValue: initial?.name ?? "")
        _text = State(initialValue: initial?.text ?? "")
    }

    var body: some View {
        let propertyName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 12) {
            Text(MSvnWindowTitle.make(initial == nil ? language.text("New Property") : language.text("Edit Property")))
                .font(.headline)
            HStack {
                TextField("Property Name", text: $name).textFieldStyle(.roundedBorder).disabled(initial != nil)
                if initial == nil {
                    Menu("Common Properties") {
                        Button("svn:ignore") { name = "svn:ignore" }
                        Button("svn:global-ignores") { name = "svn:global-ignores" }
                        Button("svn:externals") { name = "svn:externals" }
                    }
                }
            }
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .accessibilityLabel("Property Value")
                .frame(minHeight: 175)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    save(propertyName, text)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(propertyName.isEmpty || propertyName.utf8.contains(0) || propertyName.contains(where: \.isWhitespace))
            }
        }
        .padding(16)
        .frame(width: 550)
        .background(WindowFrameAnchor(role: "propertyEditor"))
    }
}
#endif
