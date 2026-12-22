#if os(macOS)
import AppKit
import Observation
import SwiftUI

@Observable final class SVNMergeSession {
    struct ComparisonInput: Equatable, Sendable {
        let left: String
        let right: String
        let ignoreWhitespace: Bool
    }

    let change: SVNChangedPath
    private let language: MSvnLanguage
    private let root: URL
    private let write: SVNConflictAccess.Write
    private var expectedConflict: SVNConflict?
    private var firstLoad = true
    let undo = UndoManager()
    private(set) var document: SVNMergeDocument?
    private(set) var comparison: SVNTextComparison?
    private(set) var isBusy = false
    private(set) var didWrite = false
    var onWriteAttempt: (() async -> Void)?
    var error: String?
    var text = ""
    var ignoreWhitespace = false
    var selectedBlock = 0
    var selectedConflict = 0

    private var compared: ComparisonInput?

    init(change: SVNChangedPath, language: MSvnLanguage, root: URL, write: @escaping SVNConflictAccess.Write,
         conflict: SVNConflict?) {
        self.change = change
        self.language = language
        self.root = root
        self.write = write
        expectedConflict = conflict
    }

    var canEdit: Bool { document?.working != nil }
    var isDirty: Bool {
        guard let original = document?.working?.text else { return false }
        return !text.utf8.elementsEqual(original.utf8)
    }
    var input: ComparisonInput? {
        guard let document else { return nil }
        return ComparisonInput(left: document.conflict?.mine ?? document.base,
                               right: document.conflict?.incoming ?? text,
                               ignoreWhitespace: ignoreWhitespace)
    }
    var hasCurrentBlock: Bool {
        canEdit && document?.conflict == nil && compared == input &&
            comparison?.blocks.indices.contains(selectedBlock) == true
    }
    var conflicts: [SVNTextComparison.ConflictBlock] {
        document?.conflict == nil ? [] : SVNTextComparison.conflicts(in: text)
    }

    func load(_ change: SVNChangedPath) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let root = root
            let initial = firstLoad ? expectedConflict : nil
            firstLoad = false
            let (loaded, conflict) = try await SVNWorker.runThrowing(language: language) {
                let conflict = change.state == MSvnPathConflicted ? try SVNConflict.read(change.url, root: root) : nil
                if let conflict {
                    guard conflict.offers(MSvnFinishText), initial == nil || initial == conflict else {
                        throw SVNConflict.changed
                    }
                }
                return (try SVNMergeDocument.open(change), conflict)
            }
            guard !Task.isCancelled else { return }
            document = loaded
            expectedConflict = conflict
            text = loaded.working?.text ?? ""
            undo.removeAllActions()
            selectedBlock = 0
            selectedConflict = 0
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func compare(_ input: ComparisonInput?) async {
        guard let input else { return }
        do {
            let diff = try await SVNWorker.runThrowing(language: language) {
                try SVNTextComparison(left: input.left, right: input.right, ignoreWhitespace: input.ignoreWhitespace)
            }
            guard !Task.isCancelled, self.input == input else { return }
            comparison = diff
            compared = input
            selectedBlock = min(selectedBlock, max(0, diff.blocks.count - 1))
        } catch {
            guard !Task.isCancelled, self.input == input else { return }
            comparison = nil
            compared = nil
            self.error = error.localizedDescription
        }
    }

    func apply(_ choice: SVNTextComparison.BlockChoice) {
        guard hasCurrentBlock, let comparison else { return }
        replaceText(comparison.usingBlock(at: selectedBlock, choice: choice))
    }

    func resolveBlock(_ choice: SVNTextComparison.BlockChoice) {
        let conflicts = conflicts
        guard conflicts.indices.contains(selectedConflict) else { return }
        replaceText(SVNTextComparison.resolve(conflicts[selectedConflict], in: text, choice: choice))
        selectedConflict = min(selectedConflict, max(0, self.conflicts.count - 1))
    }

    private func replaceText(_ replacement: String) {
        let previous = text
        guard !previous.utf8.elementsEqual(replacement.utf8) else { return }
        undo.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.replaceText(previous) }
        }
        text = replacement
    }

    @discardableResult
    func save() async -> Bool {
        guard let document, canEdit, !isBusy else { return false }
        if !isDirty { return true }
        let pending = text
        let expected = expectedConflict
        let root = root
        let language = language
        isBusy = true
        defer { isBusy = false }
        do {
            try await write {
                let saved = try await SVNWorker.runThrowing(language: language) {
                    if let expected {
                        guard try SVNConflict.read(document.url, root: root) == expected else { throw SVNConflict.changed }
                    }
                    return try document.save(pending)
                }
                self.document = saved
                self.didWrite = true
                if let expected {
                    self.expectedConflict = try await SVNWorker.runThrowing(language: language) {
                        let current = try SVNConflict.read(saved.url, root: root)
                        guard expected.matchesAfterSavingFile(current) else { throw SVNConflict.changed }
                        return current
                    }
                }
            }
            await onWriteAttempt?()
            error = nil
            return true
        } catch {
            await onWriteAttempt?()
            self.error = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func markResolved() async -> Bool {
        guard canEdit, !isBusy, !SVNTextComparison.containsConflictMarkers(text),
              await save(), let document, let expected = expectedConflict else { return false }
        let root = root
        let language = language
        isBusy = true
        defer { isBusy = false }
        do {
            try await write {
                try await SVNWorker.runThrowing(language: language) {
                    try document.validateResolution()
                    _ = try expected.resolve(MSvnFinishText, root: root)
                }
            }
            self.document = SVNMergeDocument(url: document.url, base: document.base, working: document.working, conflict: nil)
            expectedConflict = nil
            didWrite = true
            error = nil
            await onWriteAttempt?()
            return true
        } catch {
            await onWriteAttempt?()
            self.error = error.localizedDescription
            return false
        }
    }
}

final class SVNMergePanel: NSPanel, NSWindowDelegate {
    let session: SVNMergeSession
    private let language: MSvnLanguage
    var onClose: ((Bool) -> Void)?
    override var undoManager: UndoManager? { session.undo }

    init(change: SVNChangedPath, folder: URL, display: NSRect, root: URL, write: @escaping SVNConflictAccess.Write,
         conflict: SVNConflict? = nil) {
        let language = MSvnLocalization.language
        self.language = language
        session = SVNMergeSession(change: change, language: language, root: root, write: write, conflict: conflict)
        super.init(contentRect: NSRect(origin: .zero, size: NSSize(width: min(1120, display.width - 40),
                                                                  height: min(710, display.height - 45))),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = MSvnWindowTitle.make("\(URL(filePath: change.path).lastPathComponent) · \(language.text("SVN Merge"))")
        isMovable = true
        isReleasedWhenClosed = false
        delegate = self
        contentView = msvnHostingView(SVNMergeView(
            session: session, folder: folder, close: { [weak self] in self?.requestClose() },
            reload: { [weak self] in self?.requestReload() }, resolve: { [weak self] in self?.requestResolution() }
        ), language: language)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if !event.isARepeat { requestClose() }
            return
        }
        super.sendEvent(event)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose()
        return false
    }

    private func requestClose() {
        guard !session.isBusy else { return }
        if !session.isDirty {
            finish()
            return
        }
        let alert = NSAlert()
        alert.messageText = MSvnWindowTitle.make(language.text("Save Merge Changes?"))
        alert.informativeText = language.text("Save your edits to the working copy or discard them.")
        alert.addButton(withTitle: language.text("Save"))
        alert.addButton(withTitle: language.text("Discard Edits"))
        alert.addButton(withTitle: language.text("Cancel")).keyEquivalent = "\u{1B}"
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { if await session.save() { finish() } }
        case .alertSecondButtonReturn: finish()
        default: break
        }
    }

    private func requestReload() {
        guard !session.isBusy else { return }
        if session.isDirty {
            let alert = NSAlert()
            alert.messageText = MSvnWindowTitle.make(language.text("Reload File?"))
            alert.informativeText = language.text("Reloading discards unsaved edits in this window.")
            alert.addButton(withTitle: language.text("Cancel")).keyEquivalent = "\u{1B}"
            alert.addButton(withTitle: language.text("Reload"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        Task {
            let original = session.change
            // A resolved conflict reopens as a regular working-copy comparison.
            let change = session.didWrite && session.document?.conflict == nil && original.state == MSvnPathConflicted
                ? SVNChangedPath(path: original.path, state: MSvnPathModified, isDirectory: false) : original
            await session.load(change)
        }
    }

    private func requestResolution() {
        guard !session.isBusy else { return }
        let alert = NSAlert()
        alert.messageText = MSvnWindowTitle.make(language.text("Mark Text Conflict as Resolved?"))
        alert.informativeText = language.text("MSvn will save the merge result and mark the text conflict as resolved.")
        alert.addButton(withTitle: language.text("Mark Resolved"))
        alert.addButton(withTitle: language.text("Cancel")).keyEquivalent = "\u{1B}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { if await session.markResolved() { finish() } }
    }

    private func finish() {
        let didWrite = session.didWrite
        let finish = onClose
        onClose = nil
        finish?(didWrite)
    }
}
#endif
