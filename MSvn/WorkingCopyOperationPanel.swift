#if os(macOS)
import AppKit
import SwiftUI

final class WorkingCopyOperationPanel: NSPanel, NSWindowDelegate {
    private let language = MSvnLocalization.language
    private let pathLabel: NSTextField
    private var confirmHandler: (() -> Void)?
    private var hasBeenPlaced = false

    init(title: String, folder: URL) {
        let path = folder.path(percentEncoded: false)
        pathLabel = NSTextField(labelWithString: path)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.toolTip = path
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.widthAnchor.constraint(equalToConstant: 400).isActive = true

        super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.title = MSvnWindowTitle.make(title)
        delegate = self
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = false
    }

    private var closeHandler: (@MainActor () -> Void)?
    private var refreshHandler: (@MainActor () -> Void)?
    private var mergePanel: SVNMergePanel?
    private var conflictPanel: SVNToolsPanel?

    func chooseCommitAction(operation: WorkingCopyOperation, repository: URL, detail: String? = nil) async -> SVNCommitUpdateView.Choice {
        await withCheckedContinuation { continuation in
            var check: Task<Void, Never>?
            var finished = false
            @MainActor func finish(_ choice: SVNCommitUpdateView.Choice) {
                guard !finished else { return }
                finished = true
                check?.cancel()
                closeHandler = nil
                finishRememberingFrame()
                orderOut(nil)
                continuation.resume(returning: choice)
            }
            @MainActor func showChoice(_ reason: String?) {
                present(SVNCommitUpdateView(folder: operation.folder, detail: reason, finish: finish),
                        role: "commitCheck", size: NSSize(width: 560, height: reason == nil ? 135 : 230), closable: true)
            }
            closeHandler = { finish(.cancel) }
            showChoice(detail)
            if detail == nil {
                check = Task {
                    let stale = await operation.outOfDatePath(repository: repository)
                    guard !finished else { return }
                    if let stale { showChoice(stale) } else { finish(.review) }
                }
            }
        }
    }

    func confirmCommit(repositoryAddress: URL, draft: SVNCommitDraft,
                       conflictAccess: SVNConflictAccess,
                       recentMessages: @escaping () -> [String]) async -> WorkingCopyOperation.Selection? {
        return await withCheckedContinuation { continuation in
            var finished = false
            @MainActor func finish(_ selection: WorkingCopyOperation.Selection?) {
                guard !finished, mergePanel == nil, conflictPanel == nil else { return }
                finished = true
                closeHandler = nil
                refreshHandler = nil
                finishRememberingFrame()
                orderOut(nil)
                continuation.resume(returning: selection)
            }
            closeHandler = {
                if !draft.isBusy { finish(nil) }
            }
            refreshHandler = { Task { await draft.refresh() } }
            present(SVNCommitView(draft: draft, repositoryAddress: repositoryAddress, recentMessages: recentMessages,
                                  showDiff: { [weak self] change in
                                      self?.showDiff(change, draft: draft, access: conflictAccess)
                                  },
                                  finish: finish),
                    role: "commit", size: NSSize(width: 800, height: 570), closable: true)
        }
    }

    func requestCredentials(for repository: URL, suggestedUsername: String, retrying: Bool) async -> SVNLogin? {
        let operationTitle = title
        title = MSvnWindowTitle.make(language.text("SVN Repository Sign-In"))
        defer { title = operationTitle }
        let host = repository.host() ?? repository.absoluteString
        let label = NSTextField(wrappingLabelWithString: retrying
            ? language.text("\(host) rejected the previous login. Enter your username and password again.")
            : language.text("Sign in to \(host) to continue."))
        label.widthAnchor.constraint(equalToConstant: 400).isActive = true
        let username = NSTextField(string: suggestedUsername)
        let password = NSSecureTextField(string: "")
        defer { password.stringValue = "" }
        let remember = NSButton(checkboxWithTitle: language.text("Save credentials in Keychain"), target: nil, action: nil)
        let error = NSTextField(labelWithString: language.text("Enter a username."))
        error.textColor = .systemRed
        error.isHidden = true
        username.placeholderString = language.text("Username")
        password.placeholderString = language.text("Password")
        username.setAccessibilityLabel(language.text("Username"))
        password.setAccessibilityLabel(language.text("Password"))
        for field in [username, password] {
            field.widthAnchor.constraint(equalToConstant: 400).isActive = true
        }
        guard await prompt(views: [label, username, password, remember, error],
                     focus: suggestedUsername.isEmpty ? username : password,
                     button: language.text("Continue"), validate: {
            let valid = SVNCredentials(username: username.stringValue, password: password.stringValue).canSubmit
            error.isHidden = valid
            if let contentView = self.contentView { self.setContentSize(contentView.fittingSize) }
            return valid
        }) else { return nil }
        return SVNLogin(credentials: .init(username: username.stringValue, password: password.stringValue),
                        remember: remember.state == .on)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           event.charactersIgnoringModifiers?.utf16.first == UInt16(NSF5FunctionKey),
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           let refreshHandler {
            if !event.isARepeat { refreshHandler() }
            return
        }
        super.sendEvent(event)
    }

    private func showDiff(_ change: SVNChangedPath, draft: SVNCommitDraft, access: SVNConflictAccess) {
        guard change.canOpenCommitPreview, attachedSheet == nil else { return }
        if let mergePanel {
            mergePanel.makeKeyAndOrderFront(nil)
            return
        }
        if let conflictPanel {
            conflictPanel.makeKeyAndOrderFront(nil)
            return
        }
        guard !draft.isBusy else { return }
        if change.state == MSvnPathConflicted {
            let panel = SVNToolsPanel(title: language.text("SVN Conflict"), role: "conflict")
            let model = SVNConflictModel(change: change, access: access, refreshCommit: { await draft.refreshAfterPreview() })
            panel.isBusy = { [weak self] in model.busy || self?.mergePanel != nil }
            panel.refresh = { Task { await model.refresh() } }
            conflictPanel = panel
            setPreviewOpen(true, draft: draft)
            Task { [self, panel] in
                await panel.present(SVNConflictView(model: model, editText: { [weak self, weak panel] conflict in
                    guard let self, let panel else { return }
                    showMerge(change, draft: draft, access: access, conflict: conflict) {
                        panel.makeKeyAndOrderFront(nil)
                        Task { await model.refresh() }
                    }
                    panel.orderOut(nil)
                }, close: { [weak panel] in panel?.performClose(nil) }))
                conflictPanel = nil
                setPreviewOpen(false, draft: draft)
                makeKeyAndOrderFront(nil)
            }
        } else {
            showMerge(change, draft: draft, access: access) { [weak self] in
                self?.setPreviewOpen(false, draft: draft)
                self?.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func setPreviewOpen(_ open: Bool, draft: SVNCommitDraft) {
        draft.isMergeOpen = open
        standardWindowButton(.closeButton)?.isEnabled = !open
    }

    private func showMerge(_ change: SVNChangedPath, draft: SVNCommitDraft, access: SVNConflictAccess,
                           conflict: SVNConflict? = nil, onClose: @escaping () -> Void) {
        let display = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1100, height: 720)
        let panel = SVNMergePanel(change: change, folder: draft.operation.folder, display: display,
                                  root: access.root, write: access.write, conflict: conflict)
        panel.session.onWriteAttempt = { await draft.refreshAfterPreview() }
        panel.onClose = { [weak self, weak panel] _ in
            guard let self, let panel else { return }
            panel.close()
            mergePanel = nil
            onClose()
        }
        mergePanel = panel
        setPreviewOpen(true, draft: draft)
        panel.setFrameOrigin(NSPoint(x: display.midX - panel.frame.width / 2,
                                     y: display.midY - panel.frame.height / 2))
        panel.rememberFrame(as: "mergeEditor")
        panel.makeKeyAndOrderFront(nil)
    }

    func showProgress(_ progress: SVNProgress) {
        present(SVNProgressView(model: progress), role: "progress", size: NSSize(width: 730, height: 410), closable: false)
    }

    func awaitAcknowledgement(in progress: SVNProgress) async {
        await withCheckedContinuation { continuation in
            closeHandler = {
                self.closeHandler = nil
                progress.dismiss = nil
                self.orderOut(nil)
                continuation.resume()
            }
            progress.dismiss = { [weak self] in self?.closeHandler?() }
            styleMask.insert(.closable)
            if !isVisible { makeKeyAndOrderFront(nil) }
        }
    }

    private func present(_ view: some View, role: String, size: NSSize, closable: Bool) {
        finishRememberingFrame()
        if closable { styleMask.insert(.closable) } else { styleMask.remove(.closable) }
        styleMask.insert(.resizable)
        defaultButtonCell = nil
        initialFirstResponder = nil
        contentView = msvnHostingView(view, language: language)
        setContentSize(size)
        show(role: role)
    }

    private func prompt(views: [NSView], focus: NSView, button: String, validate: @escaping () -> Bool) async -> Bool {
        styleMask.insert(.closable)
        finishRememberingFrame()
        styleMask.remove(.resizable)
        let cancelButton = NSButton(title: language.text("Cancel"), target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1B}"
        let confirmButton = NSButton(title: button, target: self, action: #selector(confirm))
        confirmButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancelButton, confirmButton])
        buttons.spacing = 8
        let stack = NSStackView(views: [pathLabel] + views + [buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        contentView = stack
        setContentSize(stack.fittingSize)
        defaultButtonCell = confirmButton.cell as? NSButtonCell
        initialFirstResponder = focus
        return await withCheckedContinuation { continuation in
            @MainActor func finish(_ confirmed: Bool) {
                guard closeHandler != nil else { return }
                closeHandler = nil
                confirmHandler = nil
                makeFirstResponder(nil)
                orderOut(nil)
                continuation.resume(returning: confirmed)
            }
            closeHandler = { finish(false) }
            confirmHandler = {
                self.makeFirstResponder(nil)
                if validate() {
                    finish(true)
                } else {
                    self.makeFirstResponder(focus)
                }
            }
            show()
        }
    }

    private func show(role: String? = nil) {
        if !hasBeenPlaced {
            placeOperationWindow()
            hasBeenPlaced = true
        } else if let screen, !screen.visibleFrame.contains(frame) {
            center()
        }
        if let role { rememberFrame(as: role) }
        makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let mergePanel {
            mergePanel.makeKeyAndOrderFront(nil)
            return false
        }
        if let conflictPanel {
            conflictPanel.makeKeyAndOrderFront(nil)
            return false
        }
        closeHandler?()
        return false
    }

    @objc private func cancel() {
        closeHandler?()
    }

    @objc private func confirm() {
        confirmHandler?()
    }
}
#endif
