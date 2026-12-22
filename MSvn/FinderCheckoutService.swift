#if os(macOS)
import AppKit
import SwiftUI

final class FinderCheckoutService: NSObject, NSApplicationDelegate {
    private enum OperationOutcome {
        case success
        case cancelled
        case failure
    }

    static let workspaceWindowID = "workspace"
    let settings = MSvnSettings()
    let workingCopies = WorkingCopies()
    let finderIntegration = FinderIntegration()
    let repositoryHistory = CheckoutRepositoryHistory()
    let commitHistory = CommitMessageHistory()
    var openWorkspaceWindow: OpenWindowAction?
    private let finderAccess = FinderCheckoutAccess()
    private var activeOperations = 0
    private var writesInProgress = 0
    private var writeWindows: [[String]: NSWindow] = [:]
    private var quitWhenIdle = false
    private var finishedLaunching = false
    private var initialFinderRequests: [FinderSVNRequest] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Drop the legacy Finder service from the system menu when upgrading.
        NSUpdateDynamicServices()
        settings.applyAppearance()
        settings.saveFinderLanguage()
        finishedLaunching = true

        if !initialFinderRequests.isEmpty {
            quitWhenIdle = true
            let requests = initialFinderRequests
            initialFinderRequests.removeAll()
            requests.forEach { handleFinderRequest($0) }
        } else {
            finderIntegration.refresh()
            Task { @MainActor in
                guard activeOperations == 0, !NSApp.windows.contains(where: \.isVisible) else { return }
                openWorkspace(restoringLastWorkingCopy: true)
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        finderIntegration.refresh()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let requests = urls.compactMap(FinderSVNRequest.init(link:))
        if finishedLaunching {
            requests.forEach { handleFinderRequest($0) }
        } else {
            initialFinderRequests.append(contentsOf: requests)
        }
    }

    func application(_ application: NSApplication, shouldRestoreSecureApplicationState coder: NSCoder) -> Bool {
        initialFinderRequests.isEmpty && !quitWhenIdle
    }

    func applicationShouldHandleReopen(_ application: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard finishedLaunching, !hasVisibleWindows, activeOperations == 0 else { return true }
        openWorkspace()
        return false
    }

    func startupWorkingCopy() -> URL? {
        settings.restoreWorkingCopy ? workingCopies.reopenLastAtStartup() : nil
    }

    private func openWorkspace(restoringLastWorkingCopy: Bool = false) {
        quitWhenIdle = false
        if restoringLastWorkingCopy, let workspace = startupWorkingCopy() {
            openWorkspaceWindow?(id: Self.workspaceWindowID, value: workspace)
        } else {
            openWorkspaceWindow?(id: Self.workspaceWindowID)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if writesInProgress > 0 { return .terminateCancel }
        if let merge = sender.windows.compactMap({ $0 as? SVNMergePanel })
            .first(where: { $0.session.isDirty || $0.session.isBusy }) {
            merge.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        return .terminateNow
    }

    func beginCheckout() {
        quitWhenIdle = false
        perform { await self.checkOut(to: nil) }
    }

    func openWorkspaceTool(_ action: FinderSVNRequest.Action, at target: URL, in folder: URL) {
        let root = folder.resolvingSymlinksInPath()
        handleFinderRequest(.init(action: action, folder: target == folder ? root : target, workingCopyRoot: root), workspace: folder)
    }

    func workspaceModel(for folder: URL, window: @escaping () -> NSWindow?) -> SVNWorkingToolsModel {
        let root = folder.resolvingSymlinksInPath()
        return workingToolsModel(target: root, root: root, recursive: true, action: .changes,
                                 showsSummary: true, window: window)
    }

    private func handleFinderRequest(_ request: FinderSVNRequest, workspace: URL? = nil) {
        perform { [self] in
            let access = workspace.flatMap(workingCopies.startReadAccess)
            defer { access?.stopAccessingSecurityScopedResource() }
            return switch request.action {
            case .checkout:
                await checkOut(to: request.folder, fromFinder: true)
            case .update, .commit:
                await operateOnWorkingCopy(request)
            case .log, .browse, .fileLog, .historyDiff, .historySave, .blame:
                await inspectRepository(request)
            case .properties, .ignore, .ignoreRules:
                await editWorkingCopyMetadata(request)
            case .availableTools:
                await openAvailableTools(request)
            case .changes, .add, .revert, .cleanup, .trashUnversioned:
                await openWorkingTools(request)
            case .updateRevision, .branch, .switchCopy, .merge, .lock, .changelist, .createPatch, .applyPatch:
                await openAdvancedTools(request)
            }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async -> OperationOutcome) {
        NSApp.activate()
        activeOperations += 1
        let language = settings.language
        Task {
            let outcome = await MSvnLocalization.$operationLanguage.withValue(language) { await operation() }
            activeOperations -= 1
            if quitWhenIdle, activeOperations == 0, outcome != .failure,
               !NSApp.windows.contains(where: { $0.isVisible || $0.isMiniaturized }) {
                NSApp.terminate(nil)
            }
        }
    }

    private func reserveWrites(at folder: URL, in panel: NSWindow) -> [String]? {
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        if let existing = writeWindows.first(where: { path.starts(with: $0.key) || $0.key.starts(with: path) })?.value {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            if existing.isVisible {
                existing.makeKeyAndOrderFront(nil)
            } else {
                showAlert("An Operation Is Open for This Working Copy", detail: MSvnLocalization.text("Finish the current working-copy operation and try again."))
            }
            return nil
        }
        writeWindows[path] = panel
        return path
    }

    private func releaseWrites(_ path: [String], in panel: NSWindow) {
        if writeWindows[path] === panel { writeWindows[path] = nil }
    }

    private func whileWriting<Value>(_ work: @MainActor () async throws -> Value) async rethrows -> Value {
        writesInProgress += 1
        defer { writesInProgress -= 1 }
        return try await work()
    }

    private func whileWriting<Value>(root: URL, requireLock: Bool = false,
                                     _ work: @MainActor () async throws -> Value) async throws -> Value {
        let descriptor = MSvnClaimWorkingWrite(SVNWorkingCopyDirectory.writeLockPath(in: root))
        guard descriptor != -2 else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("This working copy is being written to. Try again after the operation finishes."))
        }
        guard !requireLock || descriptor >= 0 else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("Could not acquire the working-copy write lock."))
        }
        defer {
            if descriptor >= 0 { close(descriptor) }
            NotificationCenter.default.post(name: .svnWorkingCopyChanged, object: root)
        }
        return try await whileWriting(work)
    }

    private func toolWrite<Value: Sendable>(root: URL, panel: NSWindow,
                                           work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withToolWrite(root: root, panel: panel) { try await SVNWorker.runThrowing(work) }
    }

    private func withToolWrite<Value>(root: URL, panel: NSWindow,
                                      work: @MainActor () async throws -> Value) async throws -> Value {
        guard let claim = reserveWrites(at: root, in: panel) else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("Finish other operations on this working copy and try again."))
        }
        defer { releaseWrites(claim, in: panel) }
        var access = finderAccess.startAccess(to: root)
        defer { access?.stopAccessingSecurityScopedResource() }
        if !FinderCheckoutAccess.canWrite(to: root.appending(path: ".svn", directoryHint: .isDirectory)) {
            access?.stopAccessingSecurityScopedResource()
            access = await requestFinderFolderAccess(for: root)
            guard access != nil else { throw CancellationError() }
        }
        return try await whileWriting(root: root, work)
    }

    private func openAvailableTools(_ request: FinderSVNRequest) async -> OperationOutcome {
        guard let root = request.workingCopyRoot?.resolvingSymlinksInPath() else { return .failure }
        var access = finderAccess.startAccess(to: root, writable: false)
        defer { access?.stopAccessingSecurityScopedResource() }
        let database = root.appending(path: ".svn/wc.db").path(percentEncoded: false)
        if !FileManager.default.isReadableFile(atPath: database) {
            access?.stopAccessingSecurityScopedResource()
            access = await requestFinderFolderAccess(for: root, writable: false)
            guard access != nil else { return .cancelled }
        }
        guard let item = SVNWorkingCopyDirectory.target(request.folder),
              SVNWorkingCopyDirectory.isEditableItem(item.url, in: root),
              case .insideWorkingCopy(let actualRoot) = SVNWorkingCopyDirectory.status(
                of: item.isDirectory ? item.url : item.url.deletingLastPathComponent()),
              actualRoot.pathComponents == root.pathComponents else {
            showAlert("Could Not Open SVN Tools", detail: MSvnLocalization.text("The selected item has moved or the working copy is unavailable."))
            return .failure
        }

        let tools: [SVNContextTool]
        do {
            tools = try await SVNWorker.runThrowing {
                guard let status = try SVNWorkingStatus.read(item.url, recursive: false).first else { return [] }
                return SVNContextTool.available(at: item.url, root: root, isDirectory: item.isDirectory, status: status)
            }
        } catch {
            showAlert("Could Not Read SVN Status", detail: error.localizedDescription)
            return .failure
        }

        let panel = SVNToolsPanel(title: MSvnLocalization.text("Available SVN Tools"), role: request.action.rawValue)
        panel.setContentSize(NSSize(width: 470, height: 380))
        await panel.present(SVNAvailableToolsView(target: item.url, tools: tools, open: { action in
            self.handleFinderRequest(.init(action: action, folder: item.url, workingCopyRoot: root))
        }, close: { [weak panel] in panel?.performClose(nil) }))
        return .success
    }

    private func openWorkingTools(_ request: FinderSVNRequest) async -> OperationOutcome {
        guard let root = request.workingCopyRoot?.resolvingSymlinksInPath() else { return .failure }
        var access = finderAccess.startAccess(to: root, writable: false)
        defer { access?.stopAccessingSecurityScopedResource() }
        if !FinderCheckoutAccess.canRead(from: root.appending(path: ".svn", directoryHint: .isDirectory)) {
            access?.stopAccessingSecurityScopedResource()
            access = await requestFinderFolderAccess(for: root, writable: false)
            guard access != nil else { return .cancelled }
        }
        guard let item = SVNWorkingCopyDirectory.target(request.folder),
              item.isDirectory || request.action == .revert || request.action == .add,
              SVNWorkingCopyDirectory.isEditableItem(item.url, in: root),
              case .insideWorkingCopy(let actualRoot) = SVNWorkingCopyDirectory.status(
                of: item.isDirectory ? item.url : item.url.deletingLastPathComponent()),
              actualRoot.pathComponents == root.pathComponents else {
            showAlert("Could Not Open SVN Tools", detail: MSvnLocalization.text("The selected item has moved or the working copy is unavailable."))
            return .failure
        }

        let title: String
        switch request.action {
        case .add: title = MSvnLocalization.text("Add to Version Control")
        case .cleanup: title = MSvnLocalization.text("Clean Up Working Copy")
        case .trashUnversioned: title = MSvnLocalization.text("Clean Up Untracked or Ignored Files")
        case .revert: title = MSvnLocalization.text("Revert Local Changes")
        default: title = MSvnLocalization.text("View Working Copy Changes")
        }
        let panel = SVNToolsPanel(title: title, role: request.action.rawValue)
        let close: () -> Void = { [weak panel] in panel?.performClose(nil) }
        if request.action == .add {
            let model = SVNAddModel(target: item.url, root: root, recursive: item.isDirectory) { [weak panel] work in
                guard let panel else { throw CancellationError() }
                return try await self.toolWrite(root: root, panel: panel, work: work)
            }
            panel.isBusy = { model.busy }
            panel.refresh = { Task { await model.refresh() } }
            panel.setContentSize(NSSize(width: 700, height: 460))
            await panel.present(SVNAddView(model: model, openIgnore: { action, target in
                self.handleFinderRequest(.init(action: action, folder: target, workingCopyRoot: root))
            }, close: close))
            return .success
        }
        if request.action == .cleanup {
            let model = SVNCleanupModel(root: root) { [weak panel] options, externals, retry in
                guard let panel else { throw CancellationError() }
                return try await self.toolWrite(root: root, panel: panel) {
                    try SVNCleanup.run(root: root, externals: externals, options: options, retryAt: retry)
                }
            }
            panel.isBusy = { model.busy }
            panel.setContentSize(NSSize(width: 640, height: 380))
            await panel.present(SVNCleanupView(model: model, close: close))
            return .success
        }
        if request.action == .trashUnversioned {
            let model = SVNTrashModel(folder: item.url, root: root) { [weak panel] items in
                guard let panel else { throw CancellationError() }
                return try await self.withToolWrite(root: root, panel: panel) {
                    try await SVNTrash.recycle(items, in: item.url, root: root)
                }
            }
            panel.isBusy = { model.busy }
            panel.refresh = { Task { await model.refresh() } }
            await panel.present(SVNTrashView(model: model, close: close))
            return .success
        }
        let model = workingToolsModel(target: item.url, root: root, recursive: item.isDirectory, action: request.action,
                                      window: { [weak panel] in panel })
        panel.isBusy = { model.busy }
        panel.refresh = { Task { await model.refresh() } }
        await panel.present(SVNWorkingToolsView(model: model, openTool: { action, target in
            self.handleFinderRequest(.init(action: action, folder: target, workingCopyRoot: root))
        }, close: close))
        return .success
    }

    private func workingToolsModel(target: URL, root: URL, recursive: Bool, action: FinderSVNRequest.Action,
                                   showsSummary: Bool = false, window: @escaping () -> NSWindow?) -> SVNWorkingToolsModel {
        SVNWorkingToolsModel(target: target, root: root, recursive: recursive, action: action, showsSummary: showsSummary,
            checkRemote: {
                let location = try await SVNWorker.runThrowing { try SVNRepositoryLocation.read(from: target) }
                return try await self.withToolRepository(at: location.root) {
                    try await SVNWorker.runThrowing {
                        let auth = SVNAuthentication(repository: location.root) { username, retrying in
                            let panel = WorkingCopyOperationPanel(title: MSvnLocalization.text("SVN Repository Sign-In"), folder: target)
                            defer { panel.close() }
                            return await panel.requestCredentials(for: location.root, suggestedUsername: username, retrying: retrying)
                        }
                        do {
                            let rows = try SVNWorkingStatus.read(target, recursive: recursive, authentication: auth.native)
                            _ = auth.finishSuccessfulOperation()
                            return rows
                        } catch {
                            if auth.wasCancelled {
                                throw CheckoutRequest.Failure(message: MSvnLocalization.text("Repository sign-in was canceled. You can check the repository again."))
                            }
                            throw error
                        }
                    }
                }
            },
            write: { work in
                guard let window = window() else { throw CancellationError() }
                return try await self.toolWrite(root: root, panel: window, work: work)
            })
    }

    private func withToolRepository<Value>(at repository: URL, writable: Bool = false,
                                           operation: @MainActor () async throws -> Value) async throws -> Value {
        let access = try await toolRepositoryAccess(repository, writable: writable)
        defer { access?.stopAccessingSecurityScopedResource() }
        return try await operation()
    }

    private func toolRepositoryAccess(_ repository: URL, writable: Bool = false) async throws -> URL? {
        guard repository.isFileURL else { return nil }
        let access = finderAccess.startAccess(to: repository, writable: writable)
        let format = repository.appending(path: "format", directoryHint: .notDirectory)
        if FileManager.default.isReadableFile(atPath: format.path(percentEncoded: false)),
           !writable || FinderCheckoutAccess.canWrite(to: repository) { return access }
        access?.stopAccessingSecurityScopedResource()
        guard let granted = await requestFinderFolderAccess(for: repository, writable: writable) else { throw CancellationError() }
        return granted
    }

    private func openAdvancedTools(_ request: FinderSVNRequest) async -> OperationOutcome {
        guard let root = request.workingCopyRoot?.resolvingSymlinksInPath() else { return .failure }
        var access = finderAccess.startAccess(to: root, writable: false)
        defer { access?.stopAccessingSecurityScopedResource() }
        if !FinderCheckoutAccess.canRead(from: root.appending(path: ".svn", directoryHint: .isDirectory)) {
            access?.stopAccessingSecurityScopedResource()
            access = await requestFinderFolderAccess(for: root, writable: false)
            guard access != nil else { return .cancelled }
        }
        guard let item = SVNWorkingCopyDirectory.target(request.folder),
              SVNWorkingCopyDirectory.isEditableItem(item.url, in: root),
              case .insideWorkingCopy(let actualRoot) = SVNWorkingCopyDirectory.status(
                of: item.isDirectory ? item.url : item.url.deletingLastPathComponent()),
              actualRoot.pathComponents == root.pathComponents else {
            showAlert("Could Not Open SVN Tools", detail: MSvnLocalization.text("The selected item has moved or the working copy is unavailable."))
            return .failure
        }

        let title: String
        switch request.action {
        case .updateRevision: title = MSvnLocalization.text("Update to Revision")
        case .branch: title = MSvnLocalization.text("Create Branch or Tag")
        case .switchCopy: title = MSvnLocalization.text("Switch Working Copy")
        case .merge: title = MSvnLocalization.text("Merge Revisions")
        case .lock: title = MSvnLocalization.text("File Lock")
        case .changelist: title = MSvnLocalization.text("Manage Changelist")
        case .createPatch: title = MSvnLocalization.text("Create Patch")
        default: title = MSvnLocalization.text("Apply Patch")
        }
        let repositoryTool = [.updateRevision, .branch, .switchCopy, .merge, .lock].contains(request.action)
        let location: SVNRepositoryLocation?
        do {
            location = repositoryTool ? try await SVNWorker.runThrowing {
                guard let status = try SVNWorkingStatus.read(item.url, recursive: false).first, status.hasHistory,
                      item.isDirectory != (request.action == .lock) else {
                    throw CheckoutRequest.Failure(message: MSvnLocalization.text("The SVN status of the selected item does not allow this operation."))
                }
                return try SVNRepositoryLocation.read(from: item.url)
            } : nil
        } catch let failure as CheckoutRequest.Failure {
            showAlert("Could Not Open SVN Tools", detail: failure.message)
            return .failure
        } catch {
            showAlert("Could Not Open SVN Tools", detail: error.localizedDescription)
            return .failure
        }

        let panel = SVNToolsPanel(title: title, role: request.action.rawValue)
        let model = SVNAdvancedToolModel(target: item.url, action: request.action, location: location, makeRepositoryLoader: { [weak panel] location in
            let reader = SVNRepositoryReader(location: location) { [weak panel] username, retrying in
                guard let panel else { return nil }
                return await panel.credentials(for: item.url, repository: location.root, username: username, retrying: retrying)
            }
            return SVNRepositoryLoader(reader: reader, repositoryAccess: { try await self.toolRepositoryAccess(location.root) })
        },
            run: { [weak panel] job in
                guard let panel else { throw CancellationError() }
                let operation: @Sendable () throws -> SVNAdvancedResult = {
                    if job.kind == MSvnToolSwitch {
                        let rows = try SVNWorkingStatus.read(item.url, recursive: true)
                        guard !rows.contains(where: { $0.canRevert || $0.change.state == MSvnPathBlocked }) else {
                            throw CheckoutRequest.Failure(message: MSvnLocalization.text("Commit or revert local working-copy changes first."))
                        }
                    }
                    let auth = location.map { location in
                        SVNAuthentication(repository: location.root) { username, retrying in
                            await panel.credentials(for: item.url, repository: location.root, username: username, retrying: retrying)
                        }
                    }
                    return try job.run(target: item.url, auth: auth)
                }
                let execute: @MainActor () async throws -> SVNAdvancedResult = {
                    if job.changesWorkingCopy {
                        return try await self.toolWrite(root: root, panel: panel, work: operation)
                    }
                    if job.kind == MSvnToolCopy {
                        return try await self.whileWriting { try await SVNWorker.runThrowing(operation) }
                    }
                    return try await SVNWorker.runThrowing(operation)
                }
                if let location, job.needsRepository {
                    let editsRepository = [MSvnToolCopy, MSvnToolLock, MSvnToolUnlock].contains(job.kind)
                    return try await self.withToolRepository(at: location.root, writable: editsRepository, operation: execute)
                }
                return try await execute()
            }, readLock: { [weak panel] in
                guard let panel, let location else { throw CancellationError() }
                return try await self.withToolRepository(at: location.root) {
                    try await SVNWorker.runThrowing {
                        let auth = SVNAuthentication(repository: location.root) { username, retrying in
                            await panel.credentials(for: item.url, repository: location.root, username: username, retrying: retrying)
                        }
                        return try SVNRepositoryLockState.read(target: item.url, location: location, auth: auth)
                    }
                }
            })
        panel.isBusy = { model.busy }
        panel.refresh = {
            Task {
                if request.action == .lock { await model.checkLock() } else { await model.refresh() }
            }
        }
        await panel.present(SVNAdvancedToolsView(model: model, root: root, settings: settings, openChanges: {
            self.handleFinderRequest(.init(action: .changes, folder: item.url, workingCopyRoot: root))
        }, close: { [weak panel] in panel?.performClose(nil) }))
        return .success
    }

    func authorizeFinderCheckoutFolder() {
        let panel = folderPicker(startingAt: nil)
        panel.title = MSvnWindowTitle.make(MSvnLocalization.text("Authorize Finder Folder"))
        panel.prompt = MSvnLocalization.text("Allow Access")
        panel.message = MSvnLocalization.text("Allow Finder checkout in this folder and its subfolders.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        defer { folder.stopAccessingSecurityScopedResource() }
        rememberFinderFolder(folder)
    }

    private func checkOut(to suggestedDestination: URL?, fromFinder: Bool = false) async -> OperationOutcome {
        let panel = checkoutPanel(for: suggestedDestination)
        defer { panel.close() }
        guard let request = await panel.run() else { return .cancelled }
        let destination = request.destination.target
        guard let selectedPath = reserveWrites(at: destination, in: panel) else { return .cancelled }
        defer { releaseWrites(selectedPath, in: panel) }

        let existingDirectory = request.destination.existingDirectory
        var access = finderAccess.startAccess(to: existingDirectory)
        defer { access?.stopAccessingSecurityScopedResource() }
        if !FinderCheckoutAccess.canWrite(to: existingDirectory) {
            access?.stopAccessingSecurityScopedResource()
            let message = existingDirectory.pathComponents == destination.pathComponents ? nil
                : MSvnLocalization.text("Choose a writable parent folder. Checkout will create \(destination.path(percentEncoded: false)).")
            access = await requestFinderFolderAccess(for: existingDirectory, message: message)
            guard access != nil else { return .cancelled }
        }

        var localRepository: URL?
        if request.source.isFileURL {
            guard let repository = await chooseLocalRepository(for: request.source) else { return .cancelled }
            localRepository = repository
        }
        defer { localRepository?.stopAccessingSecurityScopedResource() }

        repositoryHistory.record(request.source)

        panel.showProgress()
        let result = await whileWriting {
            await SVNWorker.run {
                request.run { username, retrying in
                    let loginPanel = WorkingCopyOperationPanel(title: MSvnLocalization.text("SVN Checkout"), folder: destination)
                    defer { loginPanel.close() }
                    return await loginPanel.requestCredentials(for: request.source,
                        suggestedUsername: username, retrying: retrying)
                }
            }
        }
        panel.orderOut(nil)

        switch result {
        case .finished(let revision, let warning):
            let saved = workingCopies.record(destination)
            if !warning.isEmpty { showAlert("SVN Credentials", detail: warning) }
            guard !fromFinder else { return .success }
            let path = destination.path(percentEncoded: false)
            let detail = saved
                ? MSvnLocalization.text("Revision \(revision) was checked out to \(path). You can open it from File → Open Recent.")
                : MSvnLocalization.text("Revision \(revision) was checked out to \(path). Open it using File → Open Working Copy.")
            showAlert("Checkout Complete", detail: detail)
            return .success
        case .cancelled:
            return .cancelled
        case .failed(let detail):
            showAlert("Couldn’t Check Out", detail: detail)
            return .failure
        }
    }

    private func inspectRepository(_ request: FinderSVNRequest) async -> OperationOutcome {
        guard let root = request.workingCopyRoot?.resolvingSymlinksInPath(),
              request.folder.pathComponents.starts(with: request.workingCopyRoot?.pathComponents ?? []) else { return .failure }
        let errorTitle: LocalizedStringResource = "Could Not Open SVN Repository"
        var access = finderAccess.startAccess(to: root, writable: false)
        defer { access?.stopAccessingSecurityScopedResource() }
        let metadata = root.appending(path: ".svn", directoryHint: .isDirectory)
        if !FinderCheckoutAccess.canRead(from: metadata) {
            access?.stopAccessingSecurityScopedResource()
            access = await requestFinderFolderAccess(for: root, writable: false)
            guard access != nil else { return .cancelled }
        }
        guard let item = SVNWorkingCopyDirectory.target(request.folder), item.isDirectory != request.action.fileHistory,
              SVNWorkingCopyDirectory.isEditableItem(item.url, in: root),
              case .insideWorkingCopy(let actualRoot) = SVNWorkingCopyDirectory.status(
                of: item.isDirectory ? item.url : item.url.deletingLastPathComponent()),
              actualRoot.pathComponents == root.pathComponents else {
            showAlert(errorTitle, detail: MSvnLocalization.text("This folder is no longer in the selected SVN working copy."))
            return .failure
        }
        let folder = item.url

        let location: SVNRepositoryLocation
        do {
            location = try await Task.detached(priority: .userInitiated) {
                if request.action.fileHistory {
                    guard let row = try SVNWorkingStatus.read(folder, recursive: false).first, row.hasHistory else {
                        throw CheckoutRequest.Failure(message: MSvnLocalization.text("Repository history is unavailable for this file."))
                    }
                }
                return try SVNRepositoryLocation.read(from: folder, followingHistory: request.action.fileHistory)
            }.value
        } catch let failure as CheckoutRequest.Failure {
            showAlert(errorTitle, detail: failure.message)
            return .failure
        } catch {
            showAlert(errorTitle, detail: error.localizedDescription)
            return .failure
        }

        var localAccess: URL?
        defer { localAccess?.stopAccessingSecurityScopedResource() }
        if location.root.isFileURL {
            localAccess = finderAccess.startAccess(to: location.root, writable: false)
            let format = location.root.appending(path: "format", directoryHint: .notDirectory)
            if !FileManager.default.isReadableFile(atPath: format.path(percentEncoded: false)) {
                localAccess?.stopAccessingSecurityScopedResource()
                localAccess = await chooseLocalRepository(for: location.root)
                guard let localAccess else { return .cancelled }
                rememberFinderFolder(localAccess)
            }
        }

        let panel = SVNRepositoryPanel(folder: folder, location: location, settings: settings,
            showLog: request.action == .log || request.action == .fileLog, fileAction: request.action.fileHistory ? request.action : nil)
        await panel.present()
        return .success
    }

    private func editWorkingCopyMetadata(_ request: FinderSVNRequest) async -> OperationOutcome {
        guard let root = request.workingCopyRoot?.resolvingSymlinksInPath() else { return .failure }
        var access = finderAccess.startAccess(to: root, writable: false)
        defer { access?.stopAccessingSecurityScopedResource() }

        let metadata = root.appending(path: ".svn", directoryHint: .isDirectory)
        if !FinderCheckoutAccess.canRead(from: metadata) {
            access?.stopAccessingSecurityScopedResource()
            access = await requestFinderFolderAccess(for: root, writable: false)
            guard access != nil else { return .cancelled }
        }
        guard let item = SVNWorkingCopyDirectory.target(request.folder),
              item.isDirectory || request.action == .ignore,
              SVNWorkingCopyDirectory.isEditableItem(item.url, in: root),
              case .insideWorkingCopy(let actualRoot) = SVNWorkingCopyDirectory.status(
                of: item.isDirectory ? item.url : item.url.deletingLastPathComponent()),
              actualRoot.pathComponents == root.pathComponents else {
            showAlert("Could Not Open SVN Tools", detail: MSvnLocalization.text("The selected item is no longer in this SVN working copy."))
            return .failure
        }

        let mode = request.action == .ignore && item.url.pathComponents == root.pathComponents ? .ignoreRules : request.action
        let target = SVNMetadataTarget(folder: item.url, root: root, mode: mode, suggestedName: request.suggestedName)
        let panel = SVNMetadataPanel(mode: mode)
        await panel.present(target: target) { [weak panel] change in
            guard let panel else { throw CancellationError() }
            guard let claim = self.reserveWrites(at: root, in: panel) else {
                throw CheckoutRequest.Failure(message: MSvnLocalization.text("Finish other operations on this working copy and try again."))
            }
            defer { self.releaseWrites(claim, in: panel) }
            var writableAccess = self.finderAccess.startAccess(to: root)
            defer { writableAccess?.stopAccessingSecurityScopedResource() }
            if !FinderCheckoutAccess.canWrite(to: metadata) || !FinderCheckoutAccess.canWrite(to: change.folder) {
                writableAccess?.stopAccessingSecurityScopedResource()
                writableAccess = await self.requestFinderFolderAccess(for: root)
                guard writableAccess != nil else { throw CancellationError() }
            }
            try await self.whileWriting(root: root) {
                try await SVNWorker.runThrowing { try change.apply() }
            }
        }
        return .success
    }

    private func performCommitRowAction(_ action: SVNCommitRowAction, row: SVNChangedPath, root: URL,
                                        repository: URL, session: SVNAuthentication.Session) async throws -> String {
        switch action {
        case .export(let destination):
            return try await SVNWorker.runThrowing {
                _ = try row.currentStatus(in: root)
                try row.export(to: destination)
                return MSvnLocalization.text("Exported to \(destination.path(percentEncoded: false))")
            }
        case .revert:
            return try await whileWriting(root: root) {
                try await SVNWorker.runThrowing {
                    let status = try row.currentStatus(in: root)
                    return try SVNWorkingTools.revert([status], root: root)
                }
            }
        case .restoreDirectory:
            return try await whileWriting(root: root) {
                try await SVNWorker.runThrowing { try SVNWorkingTools.restoreDirectory(row, root: root) }
            }
        case .delete:
            return try await whileWriting(root: root) { try await row.deleteFromCommit(in: root) }
        case .update(let revision):
            return try await withToolRepository(at: repository) {
                try await whileWriting(root: root) {
                    try await SVNWorker.runThrowing {
                        _ = try row.currentStatus(in: root)
                        let auth = SVNAuthentication(repository: repository, session: session) { username, retrying in
                            let panel = WorkingCopyOperationPanel(title: MSvnLocalization.text("SVN Repository Sign-In"), folder: row.url)
                            defer { panel.close() }
                            return await panel.requestCredentials(for: repository, suggestedUsername: username, retrying: retrying)
                        }
                        let result = try SVNAdvancedJob(kind: MSvnToolUpdateRevision, last: revision).run(target: row.url, auth: auth)
                        var notices = [String]()
                        if result.revision >= 0 { notices.append(MSvnLocalization.text("Updated to r\(result.revision)")) }
                        if result.conflicts { notices.append(MSvnLocalization.text("Update Finished with Conflicts")) }
                        if result.rows.contains(where: { $0.state == MSvnPathSkipped }) {
                            notices.append(MSvnLocalization.text("Update Finished with Skipped Items"))
                        }
                        if !result.detail.isEmpty { notices.append(result.detail) }
                        return notices.joined(separator: "\n")
                    }
                }
            }
        }
    }

    private func operateOnWorkingCopy(_ request: FinderSVNRequest) async -> OperationOutcome {
        let isCommit = request.action == .commit
        let errorTitle: LocalizedStringResource = isCommit ? "Couldn’t Commit" : "Couldn’t Update"
        let title = isCommit ? MSvnLocalization.text("SVN Commit") : MSvnLocalization.text("SVN Update")
        let folder = request.folder.resolvingSymlinksInPath()
        guard let root = request.workingCopyRoot?.resolvingSymlinksInPath(),
              folder.pathComponents.starts(with: root.pathComponents) else { return .failure }

        let panel = WorkingCopyOperationPanel(title: title, folder: folder)
        guard let selectedPath = reserveWrites(at: root, in: panel) else { return .cancelled }
        defer {
            releaseWrites(selectedPath, in: panel)
            panel.close()
        }

        var access = finderAccess.startAccess(to: root)
        if !FinderCheckoutAccess.canWrite(to: root) {
            access?.stopAccessingSecurityScopedResource()
            guard let granted = await requestFinderFolderAccess(for: root) else { return .cancelled }
            access = granted
        }
        defer { access?.stopAccessingSecurityScopedResource() }

        guard case .insideWorkingCopy(let actualRoot) = SVNWorkingCopyDirectory.status(of: folder),
              actualRoot.pathComponents == root.pathComponents else {
            showAlert(errorTitle, detail: MSvnLocalization.text("This folder is no longer in the selected SVN working copy."))
            return .failure
        }

        let lookup = WorkingCopyOperation(folder: folder, selection: nil)
        let location: (address: URL, root: URL)
        do {
            location = try await SVNWorker.runThrowing { try SVNRepositoryLocation.readURLs(from: folder) }
        } catch {
            showAlert(errorTitle, detail: (error as? CheckoutRequest.Failure)?.message ?? error.localizedDescription)
            return .failure
        }
        let repository = location.root

        let session = SVNAuthentication.Session()
        let conflictAccess = SVNConflictAccess(root: root, repository: repository, session: session,
            prompt: { username, retrying in
                let login = WorkingCopyOperationPanel(title: MSvnLocalization.text("SVN Conflict"), folder: folder)
                defer { login.close() }
                return await login.requestCredentials(for: repository, suggestedUsername: username, retrying: retrying)
            }, authorizeRepository: { try await self.toolRepositoryAccess(repository) },
            write: { operation in
                try await self.whileWriting(root: root, requireLock: true, operation)
            })
        let draft = isCommit ? SVNCommitDraft(operation: lookup, root: root, showUnversioned: settings.showUnversionedAtCommit,
            rowAction: { action, row in
                try await self.performCommitRowAction(action, row: row, root: root, repository: repository, session: session)
            }) { change in
            do {
                return try await self.whileWriting(root: root) {
                    await SVNWorker.run { lookup.prepare(change) }
                }
            } catch {
                return .init(message: (error as? CheckoutRequest.Failure)?.message ?? error.localizedDescription)
            }
        } : nil
        var action = SVNCommitUpdateView.Choice.update
        if isCommit {
            let readAccess = repository.isFileURL ? finderAccess.startAccess(to: repository, writable: false) : nil
            defer { readAccess?.stopAccessingSecurityScopedResource() }
            action = await panel.chooseCommitAction(operation: lookup, repository: repository)
        }

        while action != .cancel {
            let committing = action == .review
            panel.title = MSvnWindowTitle.make(MSvnLocalization.text(committing ? "SVN Commit" : "SVN Update"))
            var selection: WorkingCopyOperation.Selection?
            if committing {
                guard let draft, let confirmed = await panel.confirmCommit(repositoryAddress: location.address, draft: draft,
                    conflictAccess: conflictAccess,
                    recentMessages: { [commitHistory] in commitHistory.messages(for: repository) }) else { return .cancelled }
                selection = confirmed
            }
            let operation = WorkingCopyOperation(folder: folder, selection: selection)
            let progress = SVNProgress(folder: folder, root: root,
                summary: MSvnLocalization.text(committing ? "Committing…" : "Updating…"))
            let prepared: WorkingCopyOperation
            let outcome: WorkingCopyOperation.Outcome
            do {
                (prepared, outcome) = try await withToolRepository(at: repository, writable: committing) {
                    try await self.whileWriting(root: root) {
                        await self.run(operation, repository: repository, session: session, in: panel, progress: progress)
                    }
                }
            } catch is CancellationError {
                return .cancelled
            } catch {
                showAlert(committing ? "Couldn’t Commit" : "Couldn’t Update",
                          detail: (error as? CheckoutRequest.Failure)?.message ?? error.localizedDescription)
                return .failure
            }

            if let draft {
                switch outcome {
                case .failed(let failure) where committing && failure.workingCopyKind == MSvnFailureOutOfDate:
                    if let selected = prepared.selection { draft.rememberPreparedSelection(selected) }
                    action = await panel.chooseCommitAction(operation: lookup, repository: repository, detail: failure.message)
                    continue
                case .finished(let revision?, false, let warning) where !committing && !progress.hasSkippedItems:
                    draft.updateNotice = [MSvnLocalization.text("Updated to r\(revision)"), warning]
                        .filter { !$0.isEmpty }.joined(separator: "\n")
                    action = .review
                    continue
                case .finished(_, true, let warning) where !committing:
                    var review = false
                    progress.reviewConflicts = {
                        review = true
                        progress.dismiss?()
                    }
                    let completion = await finishWorkingCopyOperation(outcome, selection: nil, prepared: prepared,
                        repository: repository, panel: panel, progress: progress)
                    progress.reviewConflicts = nil
                    if review {
                        draft.updateNotice = [progress.summary, warning].filter { !$0.isEmpty }.joined(separator: "\n")
                        action = .review
                        continue
                    }
                    return completion
                default: break
                }
            }
            releaseWrites(selectedPath, in: panel)
            return await finishWorkingCopyOperation(outcome, selection: selection, prepared: prepared, repository: repository,
                                                    panel: panel, progress: progress)
        }
        return .cancelled
    }

    private func finishWorkingCopyOperation(_ outcome: WorkingCopyOperation.Outcome, selection: WorkingCopyOperation.Selection?,
                                            prepared: WorkingCopyOperation, repository: URL, panel: WorkingCopyOperationPanel,
                                            progress: SVNProgress) async -> OperationOutcome {
        let isCommit = selection != nil
        let completion: OperationOutcome
        switch outcome {
        case .finished(let revision, let hasConflicts, let warning):
            completion = revision != nil || isCommit || hasConflicts ? .success : .failure
            progress.icon = (hasConflicts || progress.hasSkippedItems || completion == .failure || !warning.isEmpty)
                ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
            progress.detail = warning
            if hasConflicts {
                progress.summary = MSvnLocalization.text("Update Finished with Conflicts")
                progress.detail = [MSvnLocalization.text("Resolve the listed conflicts before committing."), warning]
                    .filter { !$0.isEmpty }.joined(separator: "\n\n")
            } else if !isCommit && progress.hasSkippedItems {
                progress.summary = MSvnLocalization.text("Update Finished with Skipped Items")
            } else if let revision {
                if let selection { commitHistory.record(selection.message, for: repository) }
                progress.summary = isCommit
                    ? MSvnLocalization.text("Committed as r\(revision)")
                    : MSvnLocalization.text("Updated to r\(revision)")
            } else if isCommit {
                progress.summary = MSvnLocalization.text("No Changes to Commit")
            } else {
                progress.summary = MSvnLocalization.text("Could Not Update the Selected Folder")
            }
        case .cancelled:
            return .cancelled
        case .failed(let failure):
            progress.icon = "xmark.circle.fill"
            progress.summary = isCommit ? MSvnLocalization.text("Commit Failed") : MSvnLocalization.text("Update Failed")
            progress.detail = failure.displayMessage
            if selection?.changes.contains(where: \.canPrepare) == true,
               prepared.selection?.changes.allSatisfy(\.canCommit) == true {
                progress.detail += "\n\n" + MSvnLocalization.text("Items scheduled for addition or deletion are still in the local working copy.")
            }
            completion = .failure
        }
        await panel.awaitAcknowledgement(in: progress)
        return completion
    }

    private func run(_ operation: WorkingCopyOperation, repository: URL, session: SVNAuthentication.Session, in panel: WorkingCopyOperationPanel,
                     progress: SVNProgress) async -> (WorkingCopyOperation, WorkingCopyOperation.Outcome) {
        panel.showProgress(progress)
        let (events, continuation) = AsyncStream<SVNChangedPath>.makeStream()
        let receiveEvents = Task { for await event in events { progress.append(event) } }
        let result = await SVNWorker.run { () -> (WorkingCopyOperation, WorkingCopyOperation.Outcome) in
            defer { continuation.finish() }
            switch operation.prepareSelectedChanges() {
            case .success(let prepared):
                let outcome = prepared.run(repository: repository, session: session, prompt: { username, retrying in
                    let login = await panel.requestCredentials(for: repository, suggestedUsername: username, retrying: retrying)
                    if login != nil { panel.showProgress(progress) }
                    return login
                }, onEvent: { continuation.yield($0) })
                return (prepared, outcome)
            case .failure(let error):
                return (operation, .failed(error))
            }
        }
        await receiveEvents.value
        return result
    }

    private func folderPicker(startingAt folder: URL?) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = folder
        panel.prompt = MSvnLocalization.text("Choose Folder")
        return panel
    }

    private func pickFolder(with panel: NSOpenPanel) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
    }

    private func requestFinderFolderAccess(for destination: URL, writable: Bool = true, message: String? = nil) async -> URL? {
        let panel = folderPicker(startingAt: destination)
        panel.title = MSvnWindowTitle.make(MSvnLocalization.text("Allow Folder Access"))
        let validator = FinderCheckoutFolderPickerDelegate(destination: destination)
        panel.delegate = validator
        panel.prompt = MSvnLocalization.text("Allow Access")
        panel.message = message ?? (writable
            ? MSvnLocalization.text("Allow write access to this folder or a parent folder. The SVN operation will still use the original target.")
            : MSvnLocalization.text("Choose this working copy or a parent folder to allow MSvn to read its SVN information."))
        let response = await pickFolder(with: panel)
        withExtendedLifetime(validator) {}
        guard response == .OK, let folder = panel.url else { return nil }

        guard writable ? FinderCheckoutAccess.canWrite(to: destination) : FinderCheckoutAccess.canRead(from: destination) else {
            folder.stopAccessingSecurityScopedResource()
            showAlert("Couldn’t Access Folder", detail: writable
                ? MSvnLocalization.text("Check that you have write access to the folder.")
                : MSvnLocalization.text("Check whether you have permission to read this folder."))
            return nil
        }
        rememberFinderFolder(folder)
        return folder
    }

    private func rememberFinderFolder(_ folder: URL) {
        do {
            try finderAccess.remember(folder)
        } catch {
            showAlert("Couldn’t Remember Folder Access", detail: error.localizedDescription)
        }
    }

    private func chooseLocalRepository(for source: URL) async -> URL? {
        let panel = folderPicker(startingAt: source.deletingLastPathComponent())
        panel.title = MSvnWindowTitle.make(MSvnLocalization.text("Choose Local Repository"))
        panel.message = MSvnLocalization.text("Choose the local repository’s root folder to grant read access.")
        guard await pickFolder(with: panel) == .OK, let repository = panel.url else { return nil }

        let sourcePath = source.resolvingSymlinksInPath().pathComponents
        let repositoryPath = repository.resolvingSymlinksInPath().pathComponents
        let format = repository.appending(path: "format", directoryHint: .notDirectory)
        guard sourcePath.starts(with: repositoryPath),
              FileManager.default.isReadableFile(atPath: format.path(percentEncoded: false)) else {
            repository.stopAccessingSecurityScopedResource()
            showAlert("Invalid Repository Folder", detail: MSvnLocalization.text("Choose the repository root containing the format file for the entered URL."))
            return nil
        }
        return repository
    }

    func checkoutPanel(for destination: URL?, clipboard: NSPasteboard = .general) -> CheckoutPanel {
        let clipboardText: String?
        if settings.fillCheckoutFromClipboard, let items = clipboard.pasteboardItems,
           items.count == 1, let item = items.first {
            clipboardText = item.string(forType: .URL) ?? item.string(forType: .string)
        } else {
            clipboardText = nil
        }
        return CheckoutPanel(destination: destination,
                             recentAddresses: { [repositoryHistory] in repositoryHistory.addresses },
                             clipboardText: clipboardText)
    }

    private func showAlert(_ title: LocalizedStringResource, detail: String) {
        let alert = NSAlert()
        alert.messageText = MSvnWindowTitle.make(MSvnLocalization.text(title))
        alert.informativeText = detail
        alert.runModal()
    }
}
#endif
