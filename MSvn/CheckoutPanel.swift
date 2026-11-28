#if os(macOS)
import AppKit
import Observation
import SwiftUI

final class CheckoutPanel: NSPanel, NSWindowDelegate, NSComboBoxDataSource {
    private let language: MSvnLanguage
    private let recentAddresses: () -> [String]
    private let destinationPath = NSTextField(string: "")
    private var selectedFolder: URL?
    private let repository = NSComboBox(frame: .zero)
    private let username = NSTextField(string: "")
    private let password = NSSecureTextField(string: "")
    private let remember: NSButton
    private let validationError = NSTextField(wrappingLabelWithString: "")
    private let formStack = NSStackView()
    private var confirmation: CheckedContinuation<CheckoutRequest?, Never>?

    init(destination: URL?, recentAddresses: @escaping () -> [String], clipboardText: String?) {
        let language = MSvnLocalization.language
        self.language = language
        self.recentAddresses = recentAddresses
        remember = NSButton(checkboxWithTitle: language.text("Save credentials in Keychain"), target: nil, action: nil)
        super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)

        title = MSvnWindowTitle.make(language.text("SVN Checkout"))
        delegate = self
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = false

        repository.placeholderString = "https://svn.example.com/project/trunk"
        repository.setAccessibilityLabel(language.text("Repository URL"))
        repository.usesDataSource = true
        repository.dataSource = self
        repository.numberOfVisibleItems = 8
        repository.hasVerticalScroller = true
        observeRecentAddresses()

        if let address = clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !address.contains(where: \.isWhitespace),
           let url = CheckoutRequest.repositoryURL(from: address) {
            repository.stringValue = url.absoluteString
        }

        username.setAccessibilityLabel(language.text("Username (optional)"))
        password.setAccessibilityLabel(language.text("Password (optional)"))
        destinationPath.stringValue = destination?.path(percentEncoded: false) ?? ""
        destinationPath.placeholderString = language.text("/path/to/checkout")
        destinationPath.setAccessibilityLabel(language.text("Destination"))
        destinationPath.setContentHuggingPriority(.defaultLow, for: .horizontal)
        destinationPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let chooseFolder = NSButton(title: language.text("Choose…"), target: self, action: #selector(chooseDestination))
        chooseFolder.setAccessibilityLabel(language.text("Choose Checkout Folder"))
        chooseFolder.setContentHuggingPriority(.required, for: .horizontal)
        let destinationRow = NSStackView(views: [destinationPath, chooseFolder])
        destinationRow.alignment = .centerY
        destinationRow.spacing = 8
        let form = NSGridView(views: [
            [NSTextField(labelWithString: language.text("Destination")), destinationRow],
            [NSTextField(labelWithString: language.text("Repository URL")), repository],
            [NSTextField(labelWithString: language.text("Username (optional)")), username],
            [NSTextField(labelWithString: language.text("Password (optional)")), password]
        ])
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).width = 330
        form.column(at: 1).xPlacement = .fill
        form.rowSpacing = 8

        validationError.textColor = .systemRed
        validationError.isHidden = true

        let cancelButton = NSButton(title: language.text("Cancel"), target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1B}"
        let checkoutButton = NSButton(title: language.text("Check Out"), target: self, action: #selector(submit))
        checkoutButton.keyEquivalent = "\r"
        defaultButtonCell = checkoutButton.cell as? NSButtonCell

        let buttons = NSStackView(views: [cancelButton, checkoutButton])
        buttons.alignment = .centerY
        buttons.spacing = 8

        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 10
        formStack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        for view in [form, remember, validationError, buttons] {
            formStack.addArrangedSubview(view)
        }
        NSLayoutConstraint.activate([
            form.widthAnchor.constraint(equalToConstant: form.fittingSize.width),
            validationError.widthAnchor.constraint(equalTo: form.widthAnchor),
            buttons.trailingAnchor.constraint(equalTo: form.trailingAnchor)
        ])

        contentView = formStack
        setContentSize(formStack.fittingSize)
        formStack.layoutSubtreeIfNeeded()
        recalculateKeyViewLoop()
        initialFirstResponder = repository
    }

    func numberOfItems(in comboBox: NSComboBox) -> Int {
        recentAddresses().count
    }

    func comboBox(_ comboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? {
        let addresses = recentAddresses()
        return addresses.indices.contains(index) ? addresses[index] : nil
    }

    private func observeRecentAddresses() {
        withObservationTracking {
            _ = recentAddresses()
            repository.reloadData()
        } onChange: { [weak self] in
            guard let self else { return }
            Task { @MainActor in self.observeRecentAddresses() }
        }
    }

    func run() async -> CheckoutRequest? {
        await withCheckedContinuation { continuation in
            confirmation = continuation
            placeOperationWindow()
            makeKeyAndOrderFront(nil)
        }
    }

    func showProgress() {
        styleMask.remove(.closable)
        defaultButtonCell = nil
        initialFirstResponder = nil
        contentView = msvnHostingView(ProgressView("Checking out…").padding(24), language: language)
        setContentSize(NSSize(width: 350, height: 105))
        makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }

    override func close() {
        selectedFolder?.stopAccessingSecurityScopedResource()
        selectedFolder = nil
        super.close()
    }

    @objc private func chooseDestination() {
        makeFirstResponder(nil)
        let picker = NSOpenPanel()
        picker.title = MSvnWindowTitle.make(language.text("Choose Checkout Folder"))
        picker.prompt = language.text("Choose")
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        if let path = CheckoutDestination.folderURL(from: destinationPath.stringValue),
           let target = try? CheckoutDestination(resolving: path) {
            picker.directoryURL = target.existingDirectory
        }
        picker.beginSheetModal(for: self) { [weak self] response in
            guard response == .OK, let folder = picker.url else { return }
            guard let self else {
                folder.stopAccessingSecurityScopedResource()
                return
            }
            selectedFolder?.stopAccessingSecurityScopedResource()
            selectedFolder = folder
            destinationPath.stringValue = folder.path(percentEncoded: false)
            validationError.isHidden = true
            setContentSize(formStack.fittingSize)
            makeFirstResponder(destinationPath)
            destinationPath.currentEditor()?.selectedRange = NSRange(location: destinationPath.stringValue.utf16.count, length: 0)
        }
    }

    @objc private func cancel() {
        finish(nil)
    }

    @objc private func submit() {
        makeFirstResponder(nil)
        guard let path = CheckoutDestination.folderURL(from: destinationPath.stringValue) else {
            showValidationError(language.text("Enter an absolute local path beginning with /, or choose a folder."), focus: destinationPath)
            return
        }
        let destination: CheckoutDestination
        do {
            destination = try MSvnLocalization.$operationLanguage.withValue(language) {
                try CheckoutDestination(resolving: path)
            }
        } catch let failure as CheckoutRequest.Failure {
            showValidationError(failure.message, focus: destinationPath)
            return
        } catch {
            showValidationError(error.localizedDescription, focus: destinationPath)
            return
        }
        if case .insideWorkingCopy = SVNWorkingCopyDirectory.status(of: destination.existingDirectory) {
            showValidationError(language.text("Choose a directory outside an existing SVN working copy."), focus: destinationPath)
            return
        }
        let credentials = SVNCredentials(username: username.stringValue, password: password.stringValue)
        let login = credentials.username.isEmpty && credentials.password.isEmpty ? nil
            : SVNLogin(credentials: credentials, remember: remember.state == .on)
        let request = CheckoutRequest(source: repository.stringValue, destination: destination, login: login)
        guard let request, login?.credentials.canSubmit != false else {
            if request == nil {
                showValidationError(language.text("Enter a valid SVN repository URL."), focus: repository)
            } else {
                showValidationError(language.text("Enter a username, or leave both the username and password blank."), focus: username)
            }
            return
        }
        finish(request)
    }

    private func showValidationError(_ message: String, focus: NSView) {
        validationError.stringValue = message
        validationError.isHidden = false
        setContentSize(formStack.fittingSize)
        makeFirstResponder(focus)
    }

    private func finish(_ request: CheckoutRequest?) {
        guard let confirmation else { return }
        self.confirmation = nil
        makeFirstResponder(nil)
        password.stringValue = ""
        orderOut(nil)
        confirmation.resume(returning: request)
    }
}
#endif
