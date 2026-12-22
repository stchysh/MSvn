#if os(macOS)
import AppKit
import SwiftUI

nonisolated struct SVNHistoryFile: Sendable {
    let path: SVNRepositoryPath
    let revision: Int
    let peg: Int

    var label: String {
        let version = revision < 0 ? "HEAD" : "r\(revision)"
        return "\(path.value) · \(version)"
    }

    @MainActor func preview(using loader: SVNRepositoryLoader) async throws -> SVNFilePreview {
        let file = try await loader.request { try $0.previewFile(path, revision: revision, peg: peg) }
        return SVNFilePreview(file: file, detail: label)
    }
}

struct SVNHistoryComparison: Identifiable {
    let id = UUID()
    let left: SVNHistoryFile?
    let right: SVNHistoryFile?
    let comparison: SVNTextComparison

    static func load(_ left: SVNHistoryFile?, _ right: SVNHistoryFile?, using loader: SVNRepositoryLoader) async throws -> Self {
        let first = try await contents(left, using: loader)
        let second = try await contents(right, using: loader)
        let comparison = try await SVNWorker.runThrowing { try SVNTextComparison(left: first, right: second, ignoreWhitespace: false) }
        return Self(left: left, right: right, comparison: comparison)
    }

    private static func contents(_ file: SVNHistoryFile?, using loader: SVNRepositoryLoader) async throws -> String {
        guard let file else { return "" }
        return try await loader.request { try $0.preview(file.path, at: file.revision, peg: file.peg) }
    }
}

struct SVNHistoryComparisonView: View {
    @Environment(\.msvnLanguage) private var language

    @Environment(\.dismiss) private var dismiss
    let result: SVNHistoryComparison

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(MSvnWindowTitle.make(language.text("Compare Historical Revisions"))).font(.headline)
            HStack {
                Text(result.left?.label ?? "—").frame(maxWidth: .infinity, alignment: .leading)
                Text(result.right?.label ?? "—").frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(result.comparison.rows) { row in
                        HStack(alignment: .top, spacing: 0) {
                            line(row.left, in: result.comparison.left)
                                .background(row.block == nil ? Color.clear : Color.red.opacity(0.12))
                            line(row.right, in: result.comparison.right)
                                .background(row.block == nil ? Color.clear : Color.green.opacity(0.14))
                        }
                    }
                }
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(minWidth: 790, minHeight: 460)
        .background(WindowFrameAnchor(role: "historyComparison"))
    }

    private func line(_ index: Int?, in lines: [SVNTextComparison.Line]) -> some View {
        HStack(alignment: .top) {
            Text(index.map { String($0 + 1) } ?? "").foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
            Text(index.map { lines[$0].text } ?? "").frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, 8)
    }
}

@MainActor func saveSVNHistory(_ file: SVNHistoryFile, using loader: SVNRepositoryLoader) {
    loader.run {
        let panel = NSSavePanel()
        panel.title = MSvnWindowTitle.make(MSvnLocalization.text("Save Historical File"))
        panel.nameFieldStringValue = file.path.components.last ?? "SVN"
        let response = await withCheckedContinuation { next in panel.begin { next.resume(returning: $0) } }
        guard response == .OK, let destination = panel.url else { return }
        _ = try await loader.request { try $0.download(file.path, revision: file.revision, peg: file.peg, to: destination) }
    }
}

struct SVNFileHistoryView: View {
    @Environment(\.msvnLanguage) private var language

    let location: SVNRepositoryLocation
    let action: FinderSVNRequest.Action
    let loader: SVNRepositoryLoader
    let close: () -> Void
    @State private var revision = "HEAD"
    @State private var fromRevision = ""
    @State private var result: SVNHistoryComparison?
    @State private var lines: [SVNBlameLine] = []
    @State private var selected: Int64?
    @State private var annotations: [SVNLogRevision] = []
    @State private var showAnnotation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(location.address.absoluteString).textSelection(.enabled).foregroundStyle(.secondary)
            HStack {
                if action == .historyDiff {
                    TextField("Start Revision", text: $fromRevision).frame(width: 125)
                }
                TextField("Revision Number or HEAD", text: $revision).frame(width: 145)
                Button(action == .historyDiff ? "Compare" : action == .historySave ? "Save As…" : "Annotate", action: load)
                    .disabled(loader.isBusy)
            }
            if action == .blame {
                Table(lines, selection: $selected) {
                    TableColumn("Line") { line in Text(String(line.id)) }.width(62)
                    TableColumn("Revision") { line in Text(line.revision > 0 ? "r\(line.revision)" : "—") }.width(75)
                    TableColumn("Author", value: \.author).width(min: 100, ideal: 125)
                    TableColumn("Content") { line in Text(line.text).font(.system(.body, design: .monospaced)).lineLimit(1) }
                }
                .contextMenu(forSelectionType: Int64.self) { ids in
                    Button("View Commit Message") { if let id = ids.first { showLog(id) } }
                } primaryAction: { ids in
                    if let id = ids.first { showLog(id) }
                }
                Button("View Commit Message") { if let selected { showLog(selected) } }.disabled(selected == nil || loader.isBusy)
            } else {
                Spacer()
            }
            SVNRepositoryReadStatus(loader: loader)
            HStack {
                if loader.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(minWidth: 660, minHeight: action == .blame ? 425 : 180)
        .task {
            if action == .blame { load() }
        }
        .sheet(item: $result) { SVNHistoryComparisonView(result: $0) }
        .sheet(isPresented: $showAnnotation) {
            VStack(alignment: .leading, spacing: 12) {
                Text(MSvnWindowTitle.make(language.text("Commit Message"))).font(.headline)
                ForEach(annotations) { entry in
                    Text("r\(entry.revision) · \(entry.author)")
                    Text(entry.message).textSelection(.enabled)
                    Button("View Changes in This Revision") {
                        showAnnotation = false
                        let right = SVNHistoryFile(path: location.path, revision: entry.revision, peg: location.pegRevision)
                        let previous = entry.revision - 1
                        let left = previous > 0
                            ? SVNHistoryFile(path: location.path, revision: previous, peg: location.pegRevision) : nil
                        loader.run { result = try await SVNHistoryComparison.load(left, right, using: loader) }
                    }
                }
                Button("Close") { showAnnotation = false }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            .frame(minWidth: 480, minHeight: 160)
            .background(WindowFrameAnchor(role: "annotation"))
        }
    }

    private func load() {
        guard let targetRevision = svnHistoryRevision(revision) else {
            loader.error = language.text("Enter a valid revision number or HEAD.")
            return
        }
        let file = SVNHistoryFile(path: location.path, revision: targetRevision, peg: location.pegRevision)
        switch action {
        case .historyDiff:
            guard let start = svnHistoryRevision(fromRevision) else {
                loader.error = language.text("Enter a start revision.")
                return
            }
            let left = SVNHistoryFile(path: location.path, revision: start, peg: location.pegRevision)
            loader.run { result = try await SVNHistoryComparison.load(left, file, using: loader) }
        case .historySave:
            saveSVNHistory(file, using: loader)
        default:
            loader.run { lines = try await loader.request { try $0.blame(at: targetRevision) } }
        }
    }

    private func showLog(_ id: Int64) {
        guard let row = lines.first(where: { $0.id == id }), row.revision > 0 else { return }
        loader.run {
            let entries = try await loader.request { try $0.log(start: row.revision, limit: 1, stopAtCopy: false) }
            annotations = entries.filter { $0.revision == row.revision }
            if annotations.isEmpty { loader.error = language.text("Could not read the commit message for this revision.") }
            else { showAnnotation = true }
        }
    }
}

nonisolated func svnHistoryRevision(_ input: String) -> Int? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if text == "head" { return -1 }
    guard let revision = Int(text.hasPrefix("r") ? String(text.dropFirst()) : text), revision >= 0 else { return nil }
    return revision
}
#endif
