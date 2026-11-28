#if os(macOS)
import AppKit
import SwiftUI

struct SVNMergeView: View {
    @Environment(\.msvnLanguage) private var language

    @Bindable var session: SVNMergeSession
    let folder: URL
    let close: () -> Void
    let reload: () -> Void
    let resolve: () -> Void

    @State private var editing = false
    @State private var editLocation: NSRange?
    @State private var wrap = true
    @State private var whitespace = false
    @State private var inline = true
    @State private var search = ""
    @State private var currentMatch: Int?
    @State private var jump: Int?
    @State private var horizontalOffset = 0.0
    @State private var showPatch = false
    @FocusState private var searching: Bool

    private var hasConflict: Bool { session.document?.conflict != nil }

    var body: some View {
        let filePreview = session.error != nil && session.document == nil
            ? SVNFilePreview(change: session.change, in: folder) : nil
        VStack(spacing: 0) {
            commands
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            Divider()
            if let document = session.document {
                if hasConflict {
                    VSplitView {
                        comparison
                            .frame(minHeight: 150, idealHeight: 320)
                        conflictEditor
                            .frame(minHeight: 130)
                    }
                } else if editing {
                    HSplitView {
                        editorPane("SVN Base", text: .constant(document.base), editable: false)
                            .frame(minWidth: 260)
                        editorPane("Working Copy · Editing", text: $session.text, editable: true)
                            .frame(minWidth: 260)
                    }
                } else {
                    comparison
                }
            } else if session.error == nil {
                ProgressView("Reading working copy…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let filePreview {
                SVNFilePreviewContent(preview: filePreview)
            } else {
                ContentUnavailableView("Could Not Open Text Merge", systemImage: "doc.text.magnifyingglass",
                                       description: Text("Open the SVN diff to review the changes."))
            }
            Divider()
            statusBar(showingFile: filePreview != nil)
        }
        .frame(minWidth: 780, minHeight: 460)
        .task { await session.load(session.change) }
        .task(id: session.input) {
            await session.compare(session.input)
            if let rows = session.comparison?.blockRows, rows.indices.contains(session.selectedBlock) {
                jump = rows[session.selectedBlock]
            }
        }
        .onChange(of: search) { currentMatch = nil }
    }

    private var commands: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button("Save", systemImage: "square.and.arrow.down") { Task { await session.save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!session.isDirty || session.isBusy)
                Button("Reload", systemImage: "arrow.clockwise", action: reload)
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(session.isBusy)
                if !hasConflict {
                    Button(editing ? "Return to Comparison" : "Edit Right Pane", systemImage: editing ? "rectangle.split.2x1" : "pencil") {
                        if editing {
                            editing = false
                        } else {
                            let comparison = session.comparison
                            let index = session.selectedBlock
                            let line = comparison?.blocks.indices.contains(index) == true
                                ? comparison?.blocks[index].right.lowerBound : nil
                            beginEditing(at: line)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!session.canEdit || session.isBusy)
                }
                Button("Undo", systemImage: "arrow.uturn.backward") { session.undo.undo() }
                    .labelStyle(.iconOnly)
                    .help("Undo ⌘Z")
                    .disabled(session.isBusy || !session.undo.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { session.undo.redo() }
                    .labelStyle(.iconOnly)
                    .help("Redo ⇧⌘Z")
                    .disabled(session.isBusy || !session.undo.canRedo)
                Divider().frame(height: 18)
                Button("Previous Difference", systemImage: "chevron.up") { navigateDifference(-1) }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(KeyEquivalent("\u{F70A}"), modifiers: .shift)
                    .help("Previous Difference ⇧F7")
                    .disabled(editing || session.comparison?.blocks.isEmpty != false)
                Button("Next Difference", systemImage: "chevron.down") { navigateDifference(1) }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(KeyEquivalent("\u{F70A}"), modifiers: [])
                    .help("Next Difference F7")
                    .disabled(editing || session.comparison?.blocks.isEmpty != false)
                if !hasConflict {
                    Button("Use Left", systemImage: "arrow.right.to.line") { session.apply(.left) }
                        .keyboardShortcut(KeyEquivalent("\u{F70F}"), modifiers: [])
                        .disabled(editing || !session.hasCurrentBlock || session.isBusy)
                    Menu("Merge") {
                        Button("Left First") { session.apply(.leftThenRight) }
                        Button("Right First") { session.apply(.rightThenLeft) }
                    }
                    .fixedSize()
                    .disabled(editing || !session.hasCurrentBlock || session.isBusy)
                }
                Spacer(minLength: 4)
                Button("SVN Diff Text") { showPatch = true }
                    .disabled(session.change.state == MSvnPathUnversioned)
                    .popover(isPresented: $showPatch) {
                        SVNDiffView(operation: WorkingCopyOperation(folder: folder, selection: nil),
                                    change: session.change, title: MSvnWindowTitle.make(language.text("SVN Diff")),
                                    close: { showPatch = false })
                            .frame(width: 700, height: 440)
                    }
            }

            HStack(spacing: 12) {
                Toggle("Inline diff", isOn: $inline).disabled(editing)
                Toggle("Show whitespace", isOn: $whitespace).disabled(editing)
                Toggle("Ignore whitespace", isOn: $session.ignoreWhitespace).disabled(editing)
                Toggle("Wrap lines", isOn: $wrap)
                Spacer(minLength: 8)
                Button("Find", systemImage: "magnifyingglass") { searching = true }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut("f", modifiers: .command)
                    .help("Find in Comparison ⌘F")
                    .disabled(editing)
                TextField("Find in both panes", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .focused($searching)
                    .onSubmit { find(1) }
                    .disabled(editing)
                Button("Previous Match", systemImage: "chevron.up") { find(-1) }
                    .labelStyle(.iconOnly)
                    .disabled(editing || search.isEmpty)
                Button("Next Match", systemImage: "chevron.down") { find(1) }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut("g", modifiers: .command)
                    .disabled(editing || search.isEmpty)
            }
        }
        .controlSize(.small)
    }

    private var comparison: some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                columnTitle(hasConflict ? "Mine" : "SVN Base")
                columnTitle(hasConflict ? "Incoming" : "Working Copy")
            }
            if let comparison = session.comparison {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(comparison.rows) { row in
                                let left = row.left.map { comparison.left[$0] }
                                let right = row.right.map { comparison.right[$0] }
                                HStack(alignment: .top, spacing: 1) {
                                    line(left, index: row.left, other: right, changed: row.block != nil,
                                         base: true, active: row.block == session.selectedBlock, found: currentMatch == row.id)
                                    line(right, index: row.right, other: left, changed: row.block != nil,
                                         base: false, active: row.block == session.selectedBlock, found: currentMatch == row.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture(count: 2) {
                                            guard let index = row.right else { return }
                                            beginEditing(at: index)
                                        }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { if let block = row.block { session.selectedBlock = block } }
                                .contextMenu {
                                    if let block = row.block, !hasConflict, session.canEdit {
                                        Button("Use Left") { apply(.left, block: block) }
                                        Button("Use Both, Left First") { apply(.leftThenRight, block: block) }
                                        Button("Use Both, Right First") { apply(.rightThenLeft, block: block) }
                                    }
                                }
                            }
                        }
                    }
                    .onChange(of: jump) {
                        if let jump { proxy.scrollTo(jump, anchor: .center) }
                    }
                    .onAppear {
                        if let jump { proxy.scrollTo(jump, anchor: .center) }
                    }
                }
                if !wrap {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.left.and.right").foregroundStyle(.secondary)
                        Slider(value: $horizontalOffset, in: 0...1)
                            .accessibilityLabel("Scroll Both Panes Horizontally")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .controlSize(.small)
                }
            } else if session.error != nil {
                Spacer()
            } else {
                ProgressView("Comparing…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func columnTitle(_ label: LocalizedStringKey) -> some View {
        Text(label)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor))
    }

    private func line(_ line: SVNTextComparison.Line?, index: Int?, other: SVNTextComparison.Line?,
                      changed: Bool, base: Bool, active: Bool, found: Bool) -> some View {
        let color: Color = base ? .blue : .green
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        return HStack(alignment: .top, spacing: 8) {
            Text(index.map { String($0 + 1) } ?? "")
                .foregroundStyle(.secondary)
                .frame(width: 37, alignment: .trailing)
                .padding(.trailing, 3)
            if let line {
                let contents = rendered(line, other: other, changed: changed && inline, color: color)
                if wrap {
                    Text(contents)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    GeometryReader { geometry in
                        let width = (String(contents.characters) as NSString).size(withAttributes: [.font: font]).width
                        Text(contents)
                            .fixedSize(horizontal: true, vertical: false)
                            .offset(x: -CGFloat(horizontalOffset) * max(0, width - geometry.size.width))
                    }
                    .frame(height: 16)
                    .clipped()
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 2)
        .padding(.trailing, 5)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .topLeading)
        .background(found ? Color.yellow.opacity(0.24)
                    : changed ? (line == nil ? Color.secondary.opacity(0.09) : color.opacity(active ? 0.28 : 0.13))
                    : Color.clear)
    }

    private func rendered(_ line: SVNTextComparison.Line, other: SVNTextComparison.Line?,
                          changed: Bool, color: Color) -> AttributedString {
        func show(_ string: String) -> String {
            if !whitespace { return string }
            return string.replacingOccurrences(of: " ", with: "·").replacingOccurrences(of: "\t", with: "→   ")
        }
        let text = line.text
        var output: AttributedString
        if changed, let other, text != other.text {
            let middle = SVNTextComparison.middleChange(text, comparedTo: other.text)
            var marked = AttributedString(show(String(text[middle])))
            marked.backgroundColor = color.opacity(0.28)
            output = AttributedString(show(String(text[..<middle.lowerBound]))) + marked +
                AttributedString(show(String(text[middle.upperBound...])))
        } else {
            output = AttributedString(show(text))
        }
        if whitespace && !line.ending.isEmpty {
            var ending = AttributedString("↵")
            ending.foregroundColor = .secondary
            output += ending
        }
        return output
    }

    private var conflictEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Merge Result").font(.headline)
                Spacer()
                Button("Previous Conflict") { navigateConflict(-1) }
                    .keyboardShortcut(KeyEquivalent("\u{F70B}"), modifiers: .shift)
                    .disabled(session.conflicts.isEmpty)
                Button("Next Conflict") { navigateConflict(1) }
                    .keyboardShortcut(KeyEquivalent("\u{F70B}"), modifiers: [])
                    .disabled(session.conflicts.isEmpty)
                Menu("Use Conflict Block") {
                    Button("Mine") { session.resolveBlock(.left) }
                    Button("Incoming") { session.resolveBlock(.right) }
                    Button("Mine First") { session.resolveBlock(.leftThenRight) }
                    Button("Incoming First") { session.resolveBlock(.rightThenLeft) }
                }
                .fixedSize()
                .disabled(session.conflicts.isEmpty)
                Button("Mark Resolved", action: resolve)
                    .disabled(session.isBusy || SVNTextComparison.containsConflictMarkers(session.text))
            }
            .padding(8)
            .controlSize(.small)
            SVNMergeTextEditor(text: $session.text, editable: !session.isBusy, wrap: wrap, highlight: conflictRange)
        }
    }

    private var conflictRange: NSRange? {
        let conflicts = session.conflicts
        guard conflicts.indices.contains(session.selectedConflict) else { return nil }
        let conflict = conflicts[session.selectedConflict].range
        let lines = SVNTextComparison.lines(in: session.text)
        let start = lines[..<conflict.lowerBound].reduce(0) { $0 + $1.full.utf16.count }
        let length = lines[conflict].reduce(0) { $0 + $1.full.utf16.count }
        return NSRange(location: start, length: length)
    }

    private func editorPane(_ title: LocalizedStringKey, text: Binding<String>, editable: Bool) -> some View {
        VStack(spacing: 0) {
            columnTitle(title)
            SVNMergeTextEditor(text: text, editable: editable && !session.isBusy, wrap: wrap,
                               highlight: editable ? editLocation : nil, focusOnOpen: editable)
        }
    }

    private func statusBar(showingFile: Bool) -> some View {
        HStack(spacing: 10) {
            if showingFile {
                Text("File Contents Preview").foregroundStyle(.secondary).help(session.error ?? "")
            } else if let error = session.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            } else {
                if let comparison = session.comparison {
                    Text("\(comparison.blocks.count) differences")
                }
                if hasConflict { Text("\(session.conflicts.count) unresolved conflicts") }
                if session.isDirty { Text("Unsaved edits") }
            }
            Spacer()
            Button("Close", action: close)
                .disabled(session.isBusy)
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func apply(_ choice: SVNTextComparison.BlockChoice, block: Int) {
        session.selectedBlock = block
        session.apply(choice)
    }

    private func beginEditing(at line: Int?) {
        guard !hasConflict, session.canEdit, !session.isBusy else { return }
        let lines = SVNTextComparison.lines(in: session.text)
        let offset = lines.prefix(line ?? 0).reduce(0) { $0 + $1.full.utf16.count }
        editLocation = NSRange(location: offset, length: 0)
        searching = false
        editing = true
    }

    private func navigateDifference(_ direction: Int) {
        guard let comparison = session.comparison, !comparison.blockRows.isEmpty else { return }
        session.selectedBlock = (session.selectedBlock + direction + comparison.blockRows.count) % comparison.blockRows.count
        jump = comparison.blockRows[session.selectedBlock]
    }

    private func navigateConflict(_ direction: Int) {
        let count = session.conflicts.count
        if count > 0 { session.selectedConflict = (session.selectedConflict + direction + count) % count }
    }

    private func find(_ direction: Int) {
        guard let comparison = session.comparison, !search.isEmpty else { return }
        let matches = comparison.rows.filter {
            ($0.left.map { comparison.left[$0].text.localizedCaseInsensitiveContains(search) } ?? false) ||
            ($0.right.map { comparison.right[$0].text.localizedCaseInsensitiveContains(search) } ?? false)
        }
        guard !matches.isEmpty else { NSSound.beep(); return }
        let previous = matches.firstIndex { $0.id == currentMatch }
        let next = previous.map { ($0 + direction + matches.count) % matches.count } ??
            (direction >= 0 ? 0 : matches.count - 1)
        let row = matches[next]
        currentMatch = row.id
        jump = row.id
        if let block = row.block { session.selectedBlock = block }
    }
}

private struct SVNMergeTextEditor: NSViewRepresentable {
    @Binding var text: String
    let editable: Bool
    let wrap: Bool
    let highlight: NSRange?
    var focusOnOpen = false

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.delegate = context.coordinator
            view.isRichText = false
            view.allowsUndo = true
            view.isAutomaticQuoteSubstitutionEnabled = false
            view.isAutomaticDashSubstitutionEnabled = false
            view.isAutomaticSpellingCorrectionEnabled = false
            view.textContainerInset = NSSize(width: 10, height: 7)
            view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            view.usesFindBar = true
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.text = $text
        view.isEditable = editable
        if !view.string.utf8.elementsEqual(text.utf8) {
            view.string = text
        }
        scroll.hasHorizontalScroller = !wrap
        view.isHorizontallyResizable = !wrap
        view.textContainer?.widthTracksTextView = wrap
        if wrap {
            view.setFrameSize(NSSize(width: scroll.contentSize.width, height: view.frame.height))
        }
        view.textContainer?.size = NSSize(width: wrap ? scroll.contentSize.width : .greatestFiniteMagnitude,
                                         height: .greatestFiniteMagnitude)
        if context.coordinator.lastHighlight != highlight, let highlight {
            view.setSelectedRange(highlight)
            view.scrollRangeToVisible(highlight)
        }
        context.coordinator.lastHighlight = highlight
        if focusOnOpen, editable, !context.coordinator.hasFocused {
            let coordinator = context.coordinator
            DispatchQueue.main.async { [weak view] in
                guard let view, view.isEditable, let window = view.window else { return }
                coordinator.hasFocused = window.makeFirstResponder(view)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var lastHighlight: NSRange?
        var hasFocused = false

        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView {
                text.wrappedValue = view.string
            }
        }
    }
}
#endif
