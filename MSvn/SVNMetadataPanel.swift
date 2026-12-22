#if os(macOS)
import AppKit
import Observation
import SwiftUI

@Observable final class SVNMetadataEditor {
    let target: SVNMetadataTarget
    private let write: (SVNMetadataChange) async throws -> Void
    private(set) var snapshot: SVNMetadataSnapshot?
    private(set) var ruleGroups: [SVNIgnoreRuleGroup] = []
    private(set) var matchesSelectedItem = false
    private(set) var busy = false
    private(set) var notice: String?
    var error: String?

    init(target: SVNMetadataTarget, write: @escaping (SVNMetadataChange) async throws -> Void) {
        self.target = target
        self.write = write
    }

    func reload() async {
        await run { try await self.load() }
    }

    @discardableResult
    func apply(_ change: SVNMetadataChange, notice: String = MSvnLocalization.text("Working copy updated. Commit to save the changes to the repository.")) async -> Bool {
        var wrote = false
        await run {
            try await self.write(change)
            wrote = true
            self.notice = notice
            try await self.load()
        }
        return wrote
    }

    private func run(_ action: () async throws -> Void) async {
        guard !busy else { return }
        error = nil
        notice = nil
        busy = true
        defer { busy = false }
        do {
            try await action()
        } catch is CancellationError {
            return
        } catch let failure as CheckoutRequest.Failure {
            error = failure.message
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load() async throws {
        let (snapshot, groups, matchesSelectedItem) = try await SVNWorker.runThrowing { [target] in
            let snapshot = try target.read()
            let groups = target.mode == .properties ? [] : snapshot.ruleGroups(for: target)
            let name = target.folder.lastPathComponent
            let matches = target.mode == .ignore && snapshot.state == MSvnItemIgnored && groups.contains { group in
                group.patterns.contains { MSvnIgnorePatternMatches($0, name) != 0 }
            }
            return (snapshot, groups, matches)
        }
        self.snapshot = snapshot
        ruleGroups = groups
        self.matchesSelectedItem = matchesSelectedItem
    }
}

final class SVNMetadataPanel: NSPanel, NSWindowDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var editor: SVNMetadataEditor?

    init(mode: FinderSVNRequest.Action) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 800, height: 490),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = MSvnWindowTitle.make(mode == .properties ? MSvnLocalization.text("SVN Directory Properties") : MSvnLocalization.text("SVN Ignore Rules"))
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = false
        delegate = self
    }

    func present(target: SVNMetadataTarget, write: @escaping (SVNMetadataChange) async throws -> Void) async {
        let editor = SVNMetadataEditor(target: target, write: write)
        self.editor = editor
        let close: () -> Void = { [weak self] in self?.performClose(nil) }
        if target.mode == .properties {
            contentView = msvnHostingView(SVNDirectoryPropertiesView(editor: editor, close: close))
        } else {
            contentView = msvnHostingView(SVNIgnoreView(editor: editor, close: close))
        }

        await withCheckedContinuation { next in
            continuation = next
            placeOperationWindow()
            rememberFrame(as: target.mode == .properties ? "properties" : "ignore")
            makeKeyAndOrderFront(nil)
        }
        self.editor = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { editor?.busy != true }

    func windowWillClose(_ notification: Notification) {
        continuation?.resume()
        continuation = nil
    }
}

struct SVNMetadataFooter: View {
    let editor: SVNMetadataEditor
    let close: () -> Void

    var body: some View {
        if let error = editor.error {
            Label(error, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
        if let notice = editor.notice {
            Label(notice, systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
        HStack {
            if editor.busy { ProgressView().controlSize(.small) }
            Spacer()
            Button("Refresh") { Task { await editor.reload() } }.disabled(editor.busy)
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .disabled(editor.busy)
        }
    }
}

struct SVNMetadataPath: View {
    let url: URL

    var body: some View {
        let path = url.path(percentEncoded: false)
        Text(path)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.secondary)
            .help(path)
            .textSelection(.enabled)
    }
}
#endif
