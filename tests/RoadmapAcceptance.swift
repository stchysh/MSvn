import FinderSync
import QuickLookUI
import SwiftUI

private nonisolated func localized(_ resource: LocalizedStringResource) -> String {
    MSvnLocalization.text(resource)
}

private func windowTitle(_ resource: LocalizedStringResource) -> String {
    MSvnWindowTitle.make(localized(resource))
}

@main @MainActor final class RoadmapAcceptance: NSObject, NSApplicationDelegate {
    private let service = FinderCheckoutService()

    static func main() {
        let app = NSApplication.shared
        let delegate = RoadmapAcceptance()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let sandboxedMenus = args[1] == "--sandbox-menus"
        if !sandboxedMenus { service.applicationDidFinishLaunching(notification) }
        NSApp.activate()
        Task {
            do {
                try Self.require(NSApp.activationPolicy() == .accessory, "Acceptance runs without a Dock icon")
                if sandboxedMenus {
                    let language = MSvnSharedLanguage.installed?.read()
                    try Self.require(language == .simplifiedChinese, "Signed sandbox reader sees saved Simplified Chinese after the writer exits")
                    UserDefaults.standard.set(language?.rawValue, forKey: MSvnLanguage.preferenceKey)
                    let root = URL(filePath: args[2], directoryHint: .isDirectory).resolvingSymlinksInPath()
                    try testRestrictedMenus(root)
                    print("PASS P0 Finder preferences read from a separate signed sandbox process")
                    print("SANDBOX MENUS PASSED")
                    try await testSandboxTrash()
                    exit(0)
                }
                if args[1] == "--settings-restart" {
                    try Self.require(service.settings.logPageSize == .fifty, "Kept the chosen page size across app launches")
                    try Self.require(service.workingCopies.recent.isEmpty && service.repositoryHistory.addresses.isEmpty
                                     && service.commitHistory.count == 0, "Cleared lists are still empty after relaunch")
                    try testWindowFrames(restarted: true)
                    print("P1 SETTINGS RESTART PASSED")
                    exit(0)
                }
                let fixture = URL(filePath: args[1], directoryHint: .isDirectory).resolvingSymlinksInPath()
                let repository = URL(string: args[2])!
                let remote = URL(string: args[3])!
                try await testConflictHandling(fixture)
                try testSettings(fixture)
                try await testHistory(fixture)
                try await testLogPages(fixture)
                try testFinderLanguage(fixture)
                try await testMenus(fixture)
                try await testIgnoreFinderTarget(fixture)
                try await testWorkspace(fixture, repository: repository)
                try await testCommitAddress(fixture, remote: remote)
                try await testCommitRowActions(fixture, repository: repository)
                try await testRestoreDeletedDirectories(fixture)
                try await testFilePreviews(fixture)
                try await testAdd(fixture)
                try await SVNWorker.runThrowing { try Self.testIgnoreTrackedDirectory(fixture.appending(path: "ignore-copy")) }
                try await SVNWorker.runThrowing { try Self.testOutOfDateCommit(fixture.appending(path: "stale-copy")) }
                try await testUpdateBeforeCommit(fixture)
                try await testCheckoutFromFinder(fixture)
                try await testCheckoutDestination(fixture, repository: repository)
                try await SVNWorker.runThrowing { try Self.testNative(fixture, repository: repository, remote: remote) }
                try await testTrash(fixture.appending(path: "maintenance", directoryHint: .isDirectory))
                try await testWindows(fixture)
                try testWindowFrames(restarted: false)
                service.settings.logPageSize = .fifty
                service.settings.language = .simplifiedChinese
                try Self.require(service.settings.finderLanguageSaved, "Publish Simplified Chinese for the isolated sandbox reader")
                print("ROADMAP SMOKE PASSED")
                exit(0)
            } catch let failure as CheckoutRequest.Failure {
                print("FAIL: \(failure.message)")
                exit(1)
            } catch {
                print("FAIL: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    private func testConflictHandling(_ fixture: URL) async throws {
        let root = fixture.appending(path: "conflict-copy", directoryHint: .isDirectory)
        let repository = fixture.appending(path: "conflict-repo", directoryHint: .isDirectory)
        func item(_ path: String) -> URL { root.appending(path: path) }
        @discardableResult func svn(_ words: [String]) throws -> String {
            try Self.runSystem("/usr/bin/env", ["svn", "--config-dir", fixture.appending(path: "config").path] + words)
        }
        func bytes(_ path: String, _ expected: String) throws {
            try Self.require(try Data(contentsOf: item(path)) == Data(expected.utf8), "Preserved bytes at \(path)")
        }
        let request = FinderSVNRequest(action: .commit, folder: root, workingCopyRoot: root)
        guard let link = request.link else { throw Self.problem("Missing conflict fixture link") }
        service.application(NSApp, open: [link])
        let commit = try await waitForOperationView(SVNCommitView.self, title: windowTitle("SVN Commit")) {
            !$0.draft.isBusy && $0.draft.rows.contains { $0.state == MSvnPathConflicted }
        }
        let draft = commit.draft
        let checked: Set<String> = [item("draft.txt").path]
        let log = "  Keep this draft\nLocal review  "
        draft.message = log
        draft.checked = checked
        func openConflict(_ path: String) async throws -> SVNConflictView {
            guard let row = draft.rows.first(where: { $0.path == item(path).path }) else {
                throw Self.problem("Missing conflict row \(path)")
            }
            try Self.require(row.state == MSvnPathConflicted && row.canOpenCommitPreview && !row.canSelect,
                             "The Commit row offers conflict handling for \(path)")
            commit.showDiff(row)
            return try await waitForOperationView(SVNConflictView.self, title: windowTitle("SVN Conflict")) {
                !$0.model.busy && ($0.model.current != nil || $0.model.error != nil)
            }
        }
        func waitForConflict(_ path: String, when predicate: (SVNConflictView) -> Bool) async throws -> SVNConflictView {
            try await waitForOperationView(SVNConflictView.self, title: windowTitle("SVN Conflict")) {
                $0.model.change.path == item(path).path && !$0.model.busy && predicate($0)
            }
        }
        func readDetails(_ view: SVNConflictView, path: String) async throws -> SVNConflict {
            view.model.loadDetails()
            let loaded = try await waitForConflict(path) { $0.model.detailed != nil || $0.model.error != nil }
            guard let detail = loaded.model.detailed else { throw Self.problem(loaded.model.error ?? "Missing details") }
            return detail
        }
        func openEditor(_ view: SVNConflictView) async throws -> SVNMergePanel {
            guard let current = view.model.current, view.model.canEditText else { throw Self.problem("Missing text editor action") }
            view.editText(current)
            for _ in 0..<160 {
                if let panel = NSApp.windows.compactMap({ $0 as? SVNMergePanel }).first(where: \.isVisible),
                   !panel.session.isBusy, panel.session.document != nil { return panel }
                try await Task.sleep(for: .milliseconds(35))
            }
            throw Self.problem("Timed out waiting for the text editor")
        }
        func closeConflict(_ view: SVNConflictView) async throws {
            view.close()
            for _ in 0..<160 {
                if !draft.isMergeOpen && !draft.isBusy { return }
                try await Task.sleep(for: .milliseconds(35))
            }
            throw Self.problem("Timed out returning to Commit")
        }

        let visibleArtifacts = draft.rows.filter { [".prej", ".mine", ".r1", ".r2"].contains(where: $0.path.hasSuffix) }
        try Self.require(visibleArtifacts.isEmpty, "SVN conflict artifacts stay out of Commit candidates: \(visibleArtifacts.map(\.path))")
        let initialStatus = try svn(["status", root.path])
        let postponed = try await openConflict("gone")
        try Self.require(postponed.model.current?.tree != nil && postponed.model.current?.offers(MSvnKeepDirectory) == false,
                         "Directory actions require repository details")
        postponed.model.loadDetails()
        postponed.model.cancelDetails()
        let cancelled = try await waitForConflict("gone") { !$0.model.loadingDetails }
        try Self.require(cancelled.model.detailed == nil && cancelled.model.current?.tree != nil,
                         "Cancelling the detail read leaves the local conflict and no write option")
        try await closeConflict(postponed)
        try Self.require(try svn(["status", root.path]) == initialStatus, "Handling later leaves the working copy intact")

        let props = try await openConflict("props")
        guard let snapshot = props.model.current else { throw Self.problem(props.model.error ?? "Missing directory property data") }
        try Self.require(!snapshot.text && snapshot.tree == nil && !props.model.canEditText &&
                         snapshot.properties.first(where: { $0.id == "test:color" })?.incoming == Data() &&
                         snapshot.properties.first(where: { $0.id == "test:remove" })?.incoming == nil,
                         "Directory attributes distinguish empty values from deletion")
        try svn(["propset", "test:color", "edited after preview", item("props").path])
        await props.model.resolve(MSvnTakeProperty, property: "test:color")
        try Self.require(props.model.error != nil && props.model.current?.properties.count == 2 &&
                         (try svn(["propget", "--strict", "test:color", item("props").path])) == "edited after preview",
                         "A stale property action refreshes and preserves the newer local value")
        await props.model.resolve(MSvnTakeProperty, property: "test:color")
        try Self.require(props.model.current?.properties.map(\.id) == ["test:remove"] &&
                         (try svn(["propget", "--strict", "test:color", item("props").path])) == "",
                         "Applying an empty property leaves the other conflict pending")
        await props.model.resolve(MSvnTakeProperty, property: "test:remove")
        try Self.require(props.model.current?.hasConflict == false &&
                         !(try svn(["proplist", item("props").path])).contains("test:remove"), "Incoming property deletion affects only the named property")
        try bytes("props/child", "original\n")
        try await closeConflict(props)

        try svn(["propset", "test:color", "edited property", item("pure-prop").path])
        let pure = try await openConflict("pure-prop")
        try Self.require(!pure.model.canEditText && pure.model.current?.properties.count == 1, "Property-only files stay out of the merge editor")
        await pure.model.resolve(MSvnKeepProperty, property: "test:color")
        try Self.require(try svn(["propget", "--strict", "test:color", item("pure-prop").path]) == "edited property",
                         "Retain the current working property after edits made since the conflict arose")
        try await closeConflict(pure)

        for (path, propertyFirst) in [("same-text", false), ("reverse-text", true)] {
            let conflict = try await openConflict(path)
            try Self.require(conflict.model.current?.text == true && conflict.model.current?.properties.count == 1,
                             "Text and property conflicts appear together")
            if propertyFirst {
                await conflict.model.resolve(MSvnKeepProperty, property: "test:color")
                try Self.require(conflict.model.current?.text == true && conflict.model.current?.properties.isEmpty == true,
                                 "Property resolution leaves text pending")
            }
            let editor = try await openEditor(conflict)
            try Self.require(!editor.session.conflicts.isEmpty, "Text resolution reuses the block editor")
            editor.session.text = "an edited merge result\n"
            let resolved = await editor.session.markResolved()
            try Self.require(resolved, editor.session.error ?? "Could not resolve text")
            editor.onClose?(true)
            let returned = try await waitForConflict(path) { $0.model.current?.text == false }
            try Self.require(returned.model.current?.hasConflict == !propertyFirst, "Resolving text leaves any pending property")
            if !propertyFirst { await returned.model.resolve(MSvnKeepProperty, property: "test:color") }
            try Self.require(returned.model.current?.hasConflict == false, "The row clears only after both types are processed")
            try bytes(path, "an edited merge result\n")
            try await closeConflict(returned)
        }

        let binary = try await openConflict("binary")
        guard let content = binary.model.current else { throw Self.problem("Missing binary conflict") }
        try Self.require(content.binary && !binary.model.canEditText && content.offers(MSvnTakeFile), "Binary shows only applicable whole-file actions")
        try await closeConflict(binary)
        try bytes("binary", "\0local")
        let backupFolder = fixture.appending(path: "conflict-backups")
        let backup = try await SVNWorker.runThrowing {
            let lock = MSvnClaimWorkingWrite(SVNWorkingCopyDirectory.writeLockPath(in: root))
            guard lock >= 0 else { throw Self.problem("Could not reserve fixture write lock") }
            defer { close(lock) }
            return try content.resolve(MSvnTakeFile, root: root, backupDirectory: backupFolder)
        }
        try Self.require(try backup.map { try Data(contentsOf: $0) } == Data("\0local".utf8),
                         "The exact working bytes are backed up before binary replacement")
        try bytes("binary", "\0incoming")
        await draft.refresh()

        let gone = try await openConflict("gone")
        let deletion = try await readDetails(gone, path: "gone")
        try Self.require(deletion.offers(MSvnKeepDirectory), "Confirmed tree deletion offers retention: \(String(describing: deletion.tree))")
        try Data("new untracked file\n".utf8).write(to: item("gone/new-untracked"))
        await gone.model.resolve(MSvnKeepDirectory)
        try Self.require(gone.model.current?.tree != nil && gone.model.error != nil, "A changed directory scope invalidates the confirmed action")
        _ = try await readDetails(gone, path: "gone")
        await gone.model.resolve(MSvnKeepDirectory)
        try Self.require(gone.model.current?.hasConflict == false, gone.model.error ?? "Retaining the directory should resolve the tree conflict")
        try bytes("gone/child", "local\n")
        try bytes("gone/untracked", "local\n")
        try bytes("gone/new-untracked", "new untracked file\n")
        try await closeConflict(gone)

        for (path, incoming, local, expected) in [
            ("same-dir", "incoming", "local", "local addition\n"),
            ("obstruction", "incoming-nested/child", "local-nested/child", "untracked nested\n")
        ] {
            let merge = try await openConflict(path)
            let detail = try await readDetails(merge, path: path)
            try Self.require(detail.offers(MSvnMergeDirectories), "The non-overlapping directory merge is available for \(path): \(String(describing: detail.tree))")
            await merge.model.resolve(MSvnMergeDirectories)
            try Self.require(merge.model.current?.hasConflict == false, merge.model.error ?? "Directory merge should resolve the tree conflict")
            try bytes("\(path)/\(incoming)", path == "same-dir" ? "incoming\n" : "incoming nested\n")
            try bytes("\(path)/\(local)", expected)
            try await closeConflict(merge)
        }
        try bytes("same-dir/untracked", "untracked\n")
        for path in ["overlap", "moved"] {
            let pending = try await openConflict(path)
            let details = try await readDetails(pending, path: path)
            try Self.require(!details.offers(MSvnKeepDirectory) && !details.offers(MSvnMergeDirectories),
                             "Overlapping paths and repository moves remain pending")
            try await closeConflict(pending)
        }
        try bytes("overlap/common", "local collision\n")
        try bytes("moved/child", "local\n")
        try Self.require(draft.message == log && draft.checked == checked && draft.selection?.changes.map(\.path) == Array(checked),
                         "The original Commit draft and unrelated selection survive conflict handling")
        commit.finish(nil)
        try Self.require(try Self.runSystem("/usr/bin/env", ["svnlook", "youngest", repository.path]) == "2",
                         "Conflict handling never creates a repository revision")
        print("PASS Commit conflict handling, stale and cancelled actions, per-type resolution, byte preservation and draft retention at r2")
    }

    private func testHistory(_ fixture: URL) async throws {
        let checkout = service.repositoryHistory
        let commits = service.commitHistory
        let workingCopies = service.workingCopies
        let first = URL(string: "https://example.test/svn/first")!
        let second = URL(string: "https://example.test/svn/second")!
        checkout.record(first)
        checkout.record(second)
        checkout.record(first)
        commits.record("Saved first message", for: first)
        commits.record("Saved second message", for: second)
        let savedCopies = workingCopies.recent.map(\.path)
        try Self.require(!savedCopies.isEmpty && checkout.addresses == [first.absoluteString, second.absoluteString]
                         && commits.count == 2, "Each history exposes its saved items")

        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let panel = service.checkoutPanel(for: fixture, clipboard: clipboard)
        defer { panel.close() }
        guard let combo = allViews(in: panel.contentView).compactMap({ $0 as? NSComboBox }).first else {
            throw Self.problem("Could not find the Checkout address field")
        }
        try Self.require(combo.numberOfItems == 2, "The Checkout field displays the recorded addresses")
        let typedAddress = "https://example.test/svn/typed"
        combo.stringValue = typedAddress
        checkout.clear()
        for _ in 0..<20 where combo.numberOfItems != 0 { try await Task.sleep(for: .milliseconds(20)) }
        try Self.require(combo.numberOfItems == 0 && combo.stringValue == typedAddress
                         && CheckoutRepositoryHistory().addresses.isEmpty && commits.count == 2
                         && workingCopies.recent.map(\.path) == savedCopies,
                         "Checkout clearing updates the open field's suggestions and preserves its input and the other lists")
        checkout.record(first)
        for _ in 0..<20 where combo.numberOfItems != 1 { try await Task.sleep(for: .milliseconds(20)) }
        try Self.require(combo.numberOfItems == 1, "Checkout history can save new addresses after clearing")
        commits.clear()
        try Self.require(commits.messages(for: first).isEmpty && commits.messages(for: second).isEmpty
                         && CommitMessageHistory().count == 0 && checkout.addresses == [first.absoluteString]
                         && workingCopies.recent.map(\.path) == savedCopies, "Clear saved messages across repositories independently")
        workingCopies.clearRecent()
        try Self.require(WorkingCopies().recent.isEmpty && checkout.addresses == [first.absoluteString]
                         && SVNWorkingCopyDirectory.isRoot(fixture.appending(path: "peer")),
                         "Clear the recent working-copy list while preserving the checkout list and the actual working copy")
        checkout.clear()
        print("PASS P1 independent history clearing, persistence and live checkout suggestions")
    }

    private func testLogPages(_ fixture: URL) async throws {
        let settings = service.settings
        try Self.require(settings.logPageSize == .hundred, "Log page size defaults to 100 entries")
        UserDefaults.standard.set(999, forKey: "logPageSize")
        try Self.require(MSvnSettings().logPageSize == .hundred, "An unknown saved page size falls back to 100")
        let root = fixture.appending(path: "pagination-copy", directoryHint: .isDirectory)
        try await SVNWorker.runThrowing {
            for target in [root, root.appending(path: "history.txt")] {
                let location = try SVNRepositoryLocation.read(from: target)
                let reader = SVNRepositoryReader(location: location) { _, _ in nil }
                let all = try reader.log(start: -1, limit: 500, stopAtCopy: false).value.map(\.revision)
                try Self.require(all.count == 125 && zip(all, all.dropFirst()).contains { $0 - $1 > 1 },
                                 "Fixture log contains 125 entries separated by unrelated repository revisions")
                let head = try reader.logPage(start: -1, size: .hundred, stopAtCopy: false).value
                let tail = try reader.logPage(start: head.nextRevision ?? -1, size: .twentyFive, stopAtCopy: false).value
                try Self.require(head.revisions.count == 100 && head.nextRevision == all[100] && tail.nextRevision == nil
                                 && (head.revisions + tail.revisions).map(\.revision) == all,
                                 "The default and a smaller last page exactly cover the history")
                let first = try reader.logPage(start: -1, size: .twentyFive, stopAtCopy: false).value
                let second = try reader.logPage(start: first.nextRevision ?? -1, size: .fifty, stopAtCopy: false).value
                let third = try reader.logPage(start: second.nextRevision ?? -1, size: .fifty, stopAtCopy: false).value
                try Self.require(first.revisions.count == 25 && second.revisions.count == 50 && third.revisions.count == 50
                                 && third.nextRevision == nil && (first.revisions + second.revisions + third.revisions).map(\.revision) == all,
                                 "Changing page size mid-log preserves the revision cursor through the exact last page")
            }
        }

        settings.logPageSize = .twentyFive
        defer { settings.logPageSize = .hundred }
        try Self.require(MSvnSettings().logPageSize == .twentyFive, "The selected page size is stored")
        let (panel, table) = try await openFileTable(.log, at: root, title: windowTitle("SVN Log"), columns: 5, rows: 25)
        defer { panel.performClose(nil) }
        settings.logPageSize = .fifty
        try Self.require(table.numberOfRows == 25, "The open log keeps its loaded page when the preference changes")
        let f5 = String(UnicodeScalar(NSF5FunctionKey)!)
        guard let refresh = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: f5, charactersIgnoringModifiers: f5,
            isARepeat: false, keyCode: 96) else {
            throw Self.problem("Could not create a Log Refresh key event")
        }
        panel.sendEvent(refresh)
        for _ in 0..<100 {
            if table.numberOfRows == 50 {
                print("PASS P1 default and changed page sizes, folder and file revision cursors, and refreshing an open log")
                return
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Self.problem("An open log did not apply the changed page size on refresh")
    }

    private func testSettings(_ fixture: URL) throws {
        let settings = service.settings
        try Self.require(settings.language == .english && MSvnLanguage(preference: "other") == .english,
                         "English is the default and fallback interface language")
        try Self.require(settings.appearance == .system && !settings.restoreWorkingCopy
                         && settings.fillCheckoutFromClipboard && settings.showUnversionedAtCommit,
                         "P0 preferences have the specified defaults")
        try Self.require(NSApp.appearance == nil && service.startupWorkingCopy() == nil,
                         "The system determines the initial appearance and reopening is off")

        let address = "https://svn.example.com/checkout"
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        clipboard.setString(address, forType: .string)
        let prefilled = service.checkoutPanel(for: fixture, clipboard: clipboard)
        defer { prefilled.close() }
        let fields = allViews(in: prefilled.contentView)
        let input = fields.compactMap { $0 as? NSComboBox }.first
        try Self.require(input?.stringValue == address && prefilled.title == "SVN Checkout - MSvn",
                         "A new Checkout window fills an SVN URL from the clipboard by default")

        settings.fillCheckoutFromClipboard = false
        settings.showUnversionedAtCommit = false
        settings.restoreWorkingCopy = true
        settings.appearance = .dark
        try Self.require(NSApp.appearance?.name == .darkAqua, "Dark appearance applies immediately")
        let saved = MSvnSettings()
        try Self.require(saved.appearance == .dark && saved.restoreWorkingCopy
                         && !saved.fillCheckoutFromClipboard && !saved.showUnversionedAtCommit,
                         "Changes persist in user preferences")
        let root = fixture.appending(path: "peer", directoryHint: .isDirectory)
        try Self.require(service.workingCopies.record(root), "Save a real working-copy bookmark")
        try Self.require(service.startupWorkingCopy()?.resolvingSymlinksInPath().pathComponents == root.resolvingSymlinksInPath().pathComponents,
                         "Startup preference reopens the most recent valid working copy")
        settings.restoreWorkingCopy = false
        try Self.require(service.startupWorkingCopy() == nil, "Disabling reopening leaves the workspace empty")

        settings.appearance = .light
        try Self.require(NSApp.appearance?.name == .aqua, "Light appearance applies immediately")
        settings.appearance = .system
        try Self.require(NSApp.appearance == nil, "System appearance can be restored")
        settings.language = .simplifiedChinese
        let empty = service.checkoutPanel(for: fixture, clipboard: clipboard)
        defer { empty.close() }
        let emptyInput = allViews(in: empty.contentView).compactMap { $0 as? NSComboBox }.first
        try Self.require(emptyInput?.stringValue == "" && empty.title == "SVN 签出 - MSvn",
                         "Disabling clipboard prefill opens an empty Checkout in the selected language")
        try Self.require(MSvnSettings().language == .simplifiedChinese && prefilled.title == "SVN Checkout - MSvn",
                         "The language persists and leaves the open Checkout window intact")
        try Self.require((0...2).map { MSvnLanguage.english.text("\($0) items") } == ["0 items", "1 item", "2 items"],
                         "English singular and plural counts")
        try Self.require(MSvnLanguage.simplifiedChinese.text("\(2) items") == "2 项", "Simplified Chinese count")
        settings.fillCheckoutFromClipboard = true
        settings.showUnversionedAtCommit = true
        settings.language = .english
        print("PASS P0 settings defaults, persistence, appearance, working-copy restoration, checkout clipboard and plurals")
    }

    private func testFinderLanguage(_ fixture: URL) throws {
        let settings = service.settings
        let finder = CheckoutFinderExtension()
        let root = fixture.appending(path: "local 状态", directoryHint: .isDirectory)
        let file = root.appending(path: "untracked.txt")
        let plain = fixture.appending(path: "plain", directoryHint: .isDirectory)
        let cases: [(FIMenuKind, URL, [URL], [String], [String])] = [
            (.contextualMenuForItems, root, [root], ["SVN Update", "SVN Commit", "SVN Tools"], ["SVN 更新", "SVN 提交", "SVN 工具"]),
            (.contextualMenuForContainer, root, [file], ["SVN Update", "SVN Commit", "SVN Tools"], ["SVN 更新", "SVN 提交", "SVN 工具"]),
            (.contextualMenuForItems, plain, [plain], ["SVN Checkout Here"], ["SVN 签出到此处"]),
            (.contextualMenuForContainer, plain, [], ["SVN Checkout Here"], ["SVN 签出到此处"]),
            (.contextualMenuForItems, file, [file], ["SVN Tools"], ["SVN 工具"])
        ]
        func snapshot(_ language: MSvnLanguage) throws -> [NSMenu] {
            settings.language = language
            try Self.require(settings.finderLanguageSaved, "The Finder language preference was saved")
            return try cases.map { kind, target, selection, english, chinese in
                guard let menu = finder.svnMenu(for: kind, target: target, selection: selection) else {
                    throw Self.problem("Missing Finder menu at \(target.path)")
                }
                try Self.require(menu.items.map(\.title) == (language == .english ? english : chinese),
                                 "The Finder extension builds the expected menu in \(language.rawValue)")
                return menu
            }
        }
        let english = try snapshot(.english)
        let chinese = try snapshot(.simplifiedChinese)
        let switchedBack = try snapshot(.english)
        func requestLinks(in menu: NSMenu) -> [String] {
            menu.items.flatMap { item in
                if let children = item.submenu { return requestLinks(in: children) }
                return (item.representedObject as? String).map { [$0] } ?? []
            }
        }
        try Self.require(english.map(requestLinks) == chinese.map(requestLinks)
                         && english.map(requestLinks) == switchedBack.map(requestLinks),
                         "Both languages keep the same Finder action links and targets")
        let chineseTools = chinese[1].item(withTitle: "SVN 工具")?.submenu
        try Self.require(chineseTools?.item(withTitle: "查看日志（当前目录）") != nil,
                         "Finder submenu items use the current language")
        print("PASS P0 Finder folder, file and background menus switch both ways, preserving targets and submenus")
    }

    private func testRestrictedMenus(_ root: URL) throws {
        let database = root.appending(path: ".svn/wc.db").path(percentEncoded: false)
        try Self.require(!FileManager.default.isReadableFile(atPath: database), "Test extension lacks access to the working-copy database")
        let finder = CheckoutFinderExtension()
        let file = root.appending(path: "one.txt")
        let folderMenu = finder.svnMenu(for: .contextualMenuForContainer, target: root, selection: [file])?
            .item(withTitle: localized("SVN Tools"))?.submenu
        let titles = Set(folderMenu?.items.map(\.title) ?? [])
        try Self.require(titles.isSuperset(of: [localized("View Working Copy Changes…"), localized("Clean Up Working Copy…"), localized("Clean Up Untracked or Ignored Files…"), localized("Update to Revision…"), localized("View Available SVN Tools…")]),
            "Restricted Finder still offers the known root's tools")
        try Self.require(titles.isDisjoint(with: [localized("Switch Working Copy…"), localized("Revert Local Changes…")]),
            "Restricted Finder hides state-specific changes until reading the working copy")
        try Self.require(menuGroups(folderMenu) == [
            [localized("View Log (Current Directory)"), localized("Browse Repository (Current Directory)")],
            [localized("Directory Properties…"), localized("Manage Ignore Rules for This Directory…"), localized("View Working Copy Changes…"), localized("Add to Version Control…")],
            [localized("Clean Up Working Copy…"), localized("Clean Up Untracked or Ignored Files…")],
            [localized("Update to Revision…"), localized("Create Branch or Tag…"), localized("Merge Revisions…")],
            [localized("Apply Patch…")],
            [localized("View Available SVN Tools…")]
        ], "Restricted Finder groups the known root's menu with one separator between nonempty sections")
        let fileMenu = finder.svnMenu(for: .contextualMenuForItems, target: file, selection: [file])?
            .item(withTitle: localized("SVN Tools"))?.submenu
        try Self.require(fileMenu?.item(withTitle: localized("View File Log…")) == nil && fileMenu?.item(withTitle: localized("View Available SVN Tools…")) != nil,
            "Restricted Finder offers an in-app route for a file of unknown status")
        let routed = finder.actionLink(for: .availableTools, target: file, selection: [file], menuItem: nil)
            .flatMap(FinderSVNRequest.init(link:))
        try Self.require(routed?.folder.pathComponents == file.pathComponents, "The in-app route preserves the right-clicked file")
    }

    private func testMenus(_ fixture: URL) async throws {
        let root = fixture.appending(path: "local 状态")
        let changed = root.appending(path: "one.txt")
        let clean = root.appending(path: "old.txt")
        let added = root.appending(path: "added.txt")
        let ignored = root.appending(path: "ignored.tmp")
        let binary = root.appending(path: "binary.dat")
        let plain = fixture.appending(path: "plain")
        let finder = CheckoutFinderExtension()
        func tools(_ target: URL, kind: FIMenuKind = .contextualMenuForItems, selection: [URL]? = nil) -> NSMenu? {
            finder.svnMenu(for: kind, target: target, selection: selection ?? [target])?.item(withTitle: localized("SVN Tools"))?.submenu
        }
        func titles(_ target: URL) -> Set<String> { Set(tools(target)?.items.map(\.title) ?? []) }
        try Self.require(titles(changed).isSuperset(of: [localized("View File Log…"), localized("Blame…"), localized("Revert Local Changes…"), localized("Create Patch…")]), "Modified file tools")
        try Self.require(titles(clean).contains(localized("View File Log…")) && !titles(clean).contains(localized("Revert Local Changes…")), "Clean file tools")
        try Self.require(titles(added).contains(localized("Undo Add…")) && !titles(added).contains(localized("View File Log…")), "Added file tools")
        try Self.require(titles(ignored).contains(localized("Add or Remove Ignore Rules…")) && !titles(ignored).contains(localized("View File Log…")), "Ignored file tools")
        try Self.require(titles(binary).contains(localized("Save Historical File…")) && !titles(binary).contains(localized("Blame…")), "Binary file tools")
        try Self.require(menuGroups(tools(changed)) == [
            [localized("View File Log…"), localized("Save Historical File…"), localized("Compare Historical Revisions…"), localized("Blame…")],
            [localized("Add or Remove Ignore Rules…"), localized("Revert Local Changes…")],
            [localized("View Lock Status…"), localized("Manage Changelist…")],
            [localized("Create Patch…")]
        ], "File actions appear in their respective groups")
        try Self.require(menuGroups(tools(ignored)) == [[localized("Add or Remove Ignore Rules…")]],
                         "A single nonempty group has no separator")
        try Self.require(tools(plain) == nil && tools(root, selection: [changed, clean]) == nil, "Outside and unsupported multi-selection")
        let menu = tools(root, kind: .contextualMenuForContainer, selection: [changed])!
        let labels = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        try Self.require(labels.count == Set(labels).count, "Unique menu labels")
        let item = menu.item(withTitle: localized("View Working Copy Changes…"))!
        let bare = NSMenuItem(title: item.title, action: item.action, keyEquivalent: "")
        let link = finder.actionLink(for: .changes, target: root, selection: [changed], menuItem: bare)!
        try Self.require(FinderSVNRequest(link: link)?.folder.resolvingSymlinksInPath().pathComponents == root.pathComponents,
                         "Blank-area route retains container when payload is stripped")
        let saved = finder.actionLink(for: .changes, target: plain, menuItem: item).flatMap(FinderSVNRequest.init(link:))
        try Self.require(saved?.folder.pathComponents == root.pathComponents, "Saved target is revalidated by the app")
        let lockPath = SVNWorkingCopyDirectory.writeLockPath(in: root)
        try Self.require(!FileManager.default.fileExists(atPath: lockPath), "Checking a Finder menu does not create a write lock")
        let fd = MSvnClaimWorkingWrite(lockPath)
        try Self.require(fd >= 0, "Working-copy write claim")
        defer { close(fd) }
        try Self.require(!titles(root).contains(localized("Clean Up Working Copy…")), "Cleanup hidden during known write")
        try Self.require(menuGroups(tools(root)).allSatisfy { !$0.isEmpty }, "Hiding maintenance leaves no empty group separators")
        print("PASS SVN-01 grouped menus, native separators, scope, stale sender and write claim")
    }

    private func menuGroups(_ menu: NSMenu?) -> [[String]] {
        (menu?.items ?? []).split(omittingEmptySubsequences: false, whereSeparator: { $0.isSeparatorItem })
            .map { $0.map(\.title) }
    }

    private func testIgnoreFinderTarget(_ fixture: URL) async throws {
        let root = fixture.appending(path: "ignore-routing", directoryHint: .isDirectory)
        let repository = fixture.appending(path: "ignore-repo", directoryHint: .isDirectory)
        try Self.runSystem("/usr/bin/env", ["svn", "checkout", "-q", repository.absoluteString, root.path])
        let folder = root.appending(path: "generated", directoryHint: .isDirectory)
        let file = folder.appending(path: "Cargo.lock")
        try Self.runSystem("/usr/bin/env", ["svn", "delete", "-q", "--keep-local", folder.path])
        try Data("generated lockfile\n".utf8).write(to: file)
        let finder = CheckoutFinderExtension()
        func menuItem(_ title: LocalizedStringResource, kind: FIMenuKind) -> NSMenuItem? {
            finder.svnMenu(for: kind, target: folder, selection: [file])?
                .item(withTitle: localized("SVN Tools"))?.submenu?.item(withTitle: localized(title))
        }
        guard let item = menuItem("Add or Remove Ignore Rules…", kind: .contextualMenuForItems),
              let link = finder.actionLink(for: .ignore, target: folder, selection: [file], menuItem: item) else {
            throw Self.problem("Finder ignore action is missing")
        }
        let saved = FinderSVNRequest(link: link)
        let reconstructed = finder.actionLink(for: .ignore, target: folder, selection: [file], menuItem: nil)
            .flatMap(FinderSVNRequest.init(link:))
        try Self.require(saved?.folder.pathComponents == file.pathComponents
                         && reconstructed?.folder.pathComponents == file.pathComponents,
                         "Ignore targets the selected file, even when Finder reports its parent and drops the menu payload")
        let containerItem = menuItem("Manage Ignore Rules for This Directory…", kind: .contextualMenuForContainer)
        let container = finder.actionLink(for: .ignoreRules, target: folder, selection: [file], menuItem: containerItem)
            .flatMap(FinderSVNRequest.init(link:))
        try Self.require(containerItem != nil && container?.folder.pathComponents == folder.pathComponents,
                         "The blank-area ignore menu manages the current directory")

        service.application(NSApp, open: [link])
        let view = try await waitForOperationView(SVNIgnoreView.self, title: windowTitle("SVN Ignore Rules")) {
            !$0.editor.busy && ($0.editor.snapshot != nil || $0.editor.error != nil)
        }
        defer { view.close() }
        try Self.require(view.editor.target.folder.pathComponents == file.pathComponents
                         && view.editor.snapshot?.state == MSvnItemUnversioned
                         && view.editor.snapshot?.directory.pathComponents == root.pathComponents,
                         "Ignore displays the unversioned file separately from the versioned rule location")
        print("PASS Finder ignore preserves the selected file under a scheduled directory deletion")
    }

    private func testWorkspace(_ fixture: URL, repository: URL) async throws {
        let folder = fixture.appending(path: "workspace", directoryHint: .isDirectory)
        let trunk = repository.appending(path: "trunk", directoryHint: .notDirectory)
        try Self.runSystem("/usr/bin/env", ["svn", "checkout", "-q", "-r1", trunk.absoluteString, folder.path])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 500),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let model = service.workspaceModel(for: folder, window: { [weak window] in window })
        window.contentView = msvnHostingView(SVNWorkingToolsView(model: model, openTool: { _, _ in }))
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<150 {
            if model.directoryRevision != nil && !model.busy { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try Self.require(model.local.isEmpty && model.repositoryAddress?.standardizedFileURL.pathComponents == trunk.standardizedFileURL.pathComponents
                         && model.directoryRevision == 1 && !model.hasRemote, "Workspace starts with local status and repository details")
        await model.checkRepository()
        try Self.require(model.hasRemote && !model.remoteStale && !model.remote.isEmpty, "Workspace checks the repository on demand")
        let file = folder.appending(path: "one.txt")
        try Data("local workspace edit\n".utf8).write(to: file)
        await model.refresh()
        try Self.require(model.local.contains { $0.id == file.path && $0.change.state == MSvnPathModified }
                         && model.remoteStale, "Workspace refresh sees external edits and marks remote results stale")
        service.openWorkspaceTool(.update, at: folder, in: folder)
        let progress = try await waitForOperationView(SVNProgressView.self, title: windowTitle("SVN Update")) {
            $0.model.dismiss != nil
        }
        defer { progress.model.dismiss?() }
        for _ in 0..<150 {
            if model.directoryRevision != 1 && !model.busy { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try Self.require(model.directoryRevision == MSvnWorkingBaseRevision(folder.path) && (model.directoryRevision ?? 0) > 1
                         && model.local.contains { $0.id == file.path && $0.change.state == MSvnPathModified },
                         "Workspace refreshes after the shared Update operation and retains the local edit")
        print("PASS workspace status, repository check, and refresh after Update")
    }

    private func testCommitAddress(_ fixture: URL, remote: URL) async throws {
        let folder = fixture.appending(path: "commit-address", directoryHint: .isDirectory)
        let expected = remote.appending(path: "branches/feature", directoryHint: .notDirectory)
        let urls = try await SVNWorker.runThrowing { try SVNRepositoryLocation.readURLs(from: folder) }
        try Self.require(urls.root == remote && urls.address == expected,
                         "SVN returns both the repository root and the working copy's full URL")

        let request = FinderSVNRequest(action: .commit, folder: folder, workingCopyRoot: folder)
        guard let link = request.link else { throw Self.problem("Could not create a Commit test request") }
        service.settings.showUnversionedAtCommit = false
        service.commitHistory.record("Previously saved message", for: remote)
        defer {
            service.settings.showUnversionedAtCommit = true
            service.settings.language = .english
        }
        service.application(NSApp, open: [link])
        for _ in 0..<100 {
            if let panel = NSApp.windows.first(where: { $0.isVisible && $0.title == windowTitle("SVN Commit") }),
               let hosting = panel.contentView as? NSHostingView<MSvnLocalizedView<SVNCommitView>>,
               !hosting.rootView.content.draft.isBusy, !hosting.rootView.content.draft.rows.isEmpty {
                let view = hosting.rootView.content
                defer { panel.performClose(nil) }
                try Self.require(view.repositoryAddress.absoluteString == expected.absoluteString,
                                 "Finder's Commit window shows the full working-copy URL and branch")
                try Self.require(!view.draft.showUnversioned && !view.draft.checked.isEmpty,
                                 "New Commit windows honor the setting for unversioned items")
                view.draft.message = "Draft for the language switching test"
                let checked = view.draft.checked
                try Self.require(view.recentMessages() == ["Previously saved message"], "Commit sees the saved messages")
                service.commitHistory.clear()
                try Self.require(view.recentMessages().isEmpty && view.draft.message == "Draft for the language switching test"
                                 && view.draft.checked == checked, "Clearing message history updates an open Commit without losing the draft")
                guard let firstChange = view.draft.rows.first(where: \.canOpenMergePreview) else {
                    throw Self.problem("Expected an editable difference")
                }
                view.showDiff(firstChange)
                var merge: SVNMergePanel?
                for _ in 0..<100 {
                    merge = NSApp.windows.compactMap { $0 as? SVNMergePanel }.first(where: \.isVisible)
                    if merge?.session.canEdit == true { break }
                    try await Task.sleep(for: .milliseconds(35))
                }
                guard let merge, merge.session.canEdit else { throw Self.problem("Could not open a Merge preview") }
                defer { merge.onClose?(false) }
                let pending = merge.session.text + "\nunsaved merge edit"
                merge.session.text = pending
                service.settings.language = .simplifiedChinese
                try await Task.sleep(for: .milliseconds(50))
                try Self.require((panel.contentView as? NSHostingView<MSvnLocalizedView<SVNCommitView>>)?.rootView.content.draft === view.draft
                                 && panel.title == "SVN Commit - MSvn" && hosting.rootView.language == .english
                                 && view.draft.message == "Draft for the language switching test" && view.draft.checked == checked
                                 && merge.session.isDirty && merge.session.text == pending,
                                 "Switching languages preserves the existing Commit draft and unsaved Merge edit")
                print("PASS P0 Commit and Merge preserve draft text, file selection and unsaved edits")
                print("PASS Commit shows the working-copy URL with its complete branch path")
                return
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Self.problem("Could not open the Commit window for the address test")
    }

    private func testAdd(_ fixture: URL) async throws {
        let root = fixture.appending(path: "add-copy", directoryHint: .isDirectory)
        let selectedPath = "docs/新目录/子目录/选择 @.msvn-text"
        let selected = root.appending(path: selectedPath)
        let other = root.appending(path: "projs/gameProj/select.msvn-text")
        let finder = CheckoutFinderExtension()
        let addTitle = localized("Add to Version Control…")
        func addItem(_ target: URL, kind: FIMenuKind = .contextualMenuForItems) -> NSMenuItem? {
            finder.svnMenu(for: kind, target: target, selection: [target])?
                .item(withTitle: localized("SVN Tools"))?.submenu?.item(withTitle: addTitle)
        }
        try Self.require(addItem(root, kind: .contextualMenuForContainer) != nil && addItem(root.appending(path: "projs")) != nil,
                         "Add is available on a working-copy background and an unversioned directory")
        try Self.require(addItem(root.appending(path: "tracked.txt")) == nil && addItem(root.appending(path: "docs/direct-only")) == nil,
                         "Add is hidden for a known tracked file and ignored folder")
        guard let item = addItem(other), let link = finder.actionLink(for: .add, target: root, menuItem: item),
              let request = FinderSVNRequest(link: link) else { throw Self.problem("Add file menu is unavailable") }
        try Self.require(request.folder.pathComponents == other.pathComponents, "Add routes to the exact selected file")

        let directory = root.appending(path: "docs/新目录")
        let sibling = root.appending(path: "docs/新目录-backup", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)
        let operation = WorkingCopyOperation(folder: root, selection: nil)
        let rows = try await SVNWorker.runThrowing { try operation.changes().get() }
        let newPaths = Set(rows.filter { $0.state == MSvnPathUnversioned }.map { $0.relative(to: root) })
        try Self.require(newPaths.isSuperset(of: [selectedPath, "docs/新目录/子目录/sibling.txt", "docs/新目录/子目录/direct-only",
                                                  "docs/新目录/link", "projs/gameProj/leave.txt"]),
                         "Commit expands untracked descendants and respects the scope of a nonrecursive ignore")
        try Self.require(!newPaths.contains { $0.hasSuffix(".DS_Store") || $0.hasSuffix(".msvn-cache")
            || $0.contains("/cache-dir") || $0.hasPrefix("docs/direct-only") || $0.contains("/another-copy") },
            "Expansion excludes default and inherited ignores and nested working copies")

        @Bindable var tree = SVNAddModel(target: root, root: root, recursive: true) { _ in
            throw Self.problem("Toggling Add selection should never write the working copy")
        }
        await tree.refresh()
        let remaining = tree.checked.filter { $0 != directory.path && !$0.hasPrefix(directory.path + "/") }
        try Self.require(tree.checked.contains(directory.path) && tree.checked.contains(selected.path)
                         && remaining.contains(sibling.path), "Add initially checks directories and their children")
        $tree.checked.checkbox(for: directory.path, isDirectory: true).wrappedValue = false
        try Self.require(tree.checked == remaining, "Unchecking Add clears descendants while preserving a similarly named sibling")
        $tree.checked.checkbox(for: selected.path, isDirectory: false).wrappedValue = true
        try Self.require(tree.checked == remaining.union([selected.path]), "An individual Add file can be checked again")

        guard let chosen = rows.first(where: { $0.path == selected.path }) else { throw Self.problem("Deep file missing") }
        try await SVNWorker.runThrowing {
            let repository = try SVNRepositoryLocation.readURLs(from: root).root
            let commit = WorkingCopyOperation(folder: root, selection: .init(message: "Commit one nested file", changes: [chosen]))
            let prepared = try commit.prepareSelectedChanges().get()
            guard case .finished(let revision, _, _) = prepared.run(repository: repository, prompt: { _, _ in nil },
                                                                      onEvent: { _ in }), revision == 2 else {
                throw Self.problem("Selecting a single deep file must commit its required parent directories")
            }
            let props = try SVNLocalMetadata.properties(of: selected)
            try Self.require(props.contains { $0.name == "svn:eol-style" && $0.source == nil && $0.text == "native" },
                             "Commit applies inherited automatic properties")
            let sibling = root.appending(path: "docs/新目录/子目录/sibling.txt")
            try Self.require(try SVNWorkingStatus.read(sibling, recursive: false).first?.change.state == MSvnPathUnversioned,
                             "Unselected siblings remain untracked")
        }

        service.application(NSApp, open: [link])
        let panelTitle = windowTitle("Add to Version Control")
        var panel: NSWindow?
        var model: SVNAddModel?
        for _ in 0..<100 {
            panel = NSApp.windows.first { $0.isVisible && $0.title == panelTitle }
            model = (panel?.contentView as? NSHostingView<MSvnLocalizedView<SVNAddView>>)?.rootView.content.model
            if let model, model.rows.count == 1, !model.busy, rowCount(in: panel?.contentView) == 1 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        guard let panel, let model else { throw Self.problem("Add window did not open from Finder link") }
        defer { panel.performClose(nil) }
        try Self.require(rowCount(in: panel.contentView) == 1 && model.rows.map(\.path) == [other.path]
            && model.checked == [other.path] && model.autoProperties,
                         "Add previews only the selected file, checked by default with auto-properties enabled")
        guard let table = table(in: panel.contentView, columns: 2) else { throw Self.problem("Add file table missing") }
        let preview = try await doubleClickFile(in: panel, table: table, row: 0, column: 1)
        try Self.require(model.checked == [other.path], "Adding checkboxes stay unchanged while previewing files")
        try await closePreview(preview, in: panel)
        let ignore = try await SVNWorker.runThrowing {
            let snapshot = try SVNMetadataTarget(folder: other, root: root, mode: .ignore).read()
            let change = try snapshot.addition(pattern: other.lastPathComponent, scope: .recursive, keepLocal: nil)
            try change.apply()
            return change
        }
        NotificationCenter.default.post(name: .svnWorkingCopyChanged, object: root)
        for _ in 0..<100 {
            if !model.busy && model.rows.isEmpty && table.numberOfRows == 0 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try Self.require(model.error == nil && model.rows.isEmpty && model.checked.isEmpty && table.numberOfRows == 0,
                         "Saving a recursive ignore removes the nested file from Add and its checked paths")
        try await SVNWorker.runThrowing {
            try SVNMetadataChange(folder: ignore.folder, name: ignore.name, expected: ignore.value, value: ignore.expected).apply()
        }
        let f5 = String(UnicodeScalar(NSF5FunctionKey)!)
        guard let refresh = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: f5, charactersIgnoringModifiers: f5,
            isARepeat: false, keyCode: 96) else { throw Self.problem("Could not create an Add refresh event") }
        panel.sendEvent(refresh)
        for _ in 0..<100 {
            if !model.busy && model.rows.count == 1 && table.numberOfRows == 1 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try Self.require(model.rows.map(\.path) == [other.path] && model.checked.isEmpty && table.numberOfRows == 1,
                         "F5 brings back the unignored file without silently checking it")
        model.checked = [other.path]
        let pending = model.rows[0]
        model.autoProperties = false
        await model.add()
        try Self.require(model.error == nil && model.rows.isEmpty && model.message != nil,
                         model.error ?? "Add view reports success and refreshes its candidates")
        try await SVNWorker.runThrowing {
            let repository = try SVNRepositoryLocation.readURLs(from: root).root
            let status = try SVNWorkingStatus.read(other, recursive: false).first
            try Self.require(status?.change.state == MSvnPathAdded, "Standalone Add schedules the file locally")
            try Self.require(try !SVNLocalMetadata.properties(of: other).contains { $0.name == "svn:eol-style" },
                             "Disabling automatic properties omits inherited rules")
            let leave = root.appending(path: "projs/gameProj/leave.txt")
            try Self.require(try SVNWorkingStatus.read(leave, recursive: false).first?.change.state == MSvnPathUnversioned,
                             "Adding a file from Finder leaves its unselected sibling untracked")
            let scheduled = SVNChangedPath(path: pending.path, state: MSvnPathAdded, isDirectory: false)
            let commit = WorkingCopyOperation(folder: root, selection: .init(message: "Commit previously added file", changes: [scheduled]))
            guard case .finished(let revision, _, _) = commit.run(repository: repository, prompt: { _, _ in nil }, onEvent: { _ in }),
                  revision == 3 else { throw Self.problem("Add must leave the repository revision unchanged until Commit") }

            let paths = try SVNAddOperation.candidates(at: root, recursive: true)
                .filter { ["a-first.txt", "z-stale.txt"].contains($0.relative(to: root)) }
            try SVNMetadataChange(folder: root, name: "svn:ignore", expected: nil, value: Data("z-stale.txt\n".utf8)).apply()
            let partial = SVNAddOperation.schedule(paths, in: root, autoProperties: true)
            try Self.require(partial.count == 1 && partial.failure != nil,
                             "Add rechecks current ignore rules and reports additions retained after a partial failure")
        }
        print("PASS expanded Commit, selective parent dependencies, Finder Add panel, ignores and auto-properties")
    }

    nonisolated private static func testIgnoreTrackedDirectory(_ root: URL) throws {
        let generated = root.appending(path: "generated", directoryHint: .isDirectory)
        let localFile = generated.appending(path: "tracked/local.txt")
        let localDirectory = generated.appending(path: "tracked/local-output", directoryHint: .isDirectory)
        let localContent = Data("keep local\n".utf8)
        try localContent.write(to: localFile)
        try FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: false)
        try SVNMetadataChange(folder: root, name: "svn:ignore", expected: nil,
                              value: Data("generated\n".utf8), keepLocal: generated).apply()

        let changes = try WorkingCopyOperation(folder: root, selection: nil).changes().get()
        try require(changes.contains { $0.path == root.path && $0.state == MSvnPathModified }
            && changes.contains { $0.path == generated.path && $0.state == MSvnPathDeleted && $0.isDirectory }
            && !changes.contains { $0.state == MSvnPathUnversioned },
            "Commit lists the ignore property and directory deletion without offering local descendants for addition")
        try require(changes.allSatisfy { !$0.canOpenMergePreview },
                    "Commit omits diff previews for modified and deleted directories")
        try require(try SVNAddOperation.candidates(at: localFile, recursive: false).isEmpty,
                    "A direct Add scan skips unversioned files under a scheduled deletion")
        let repository = try SVNRepositoryLocation.readURLs(from: root).root
        let operation = WorkingCopyOperation(folder: root,
            selection: .init(message: "Unversion and ignore generated", changes: changes.filter(\.canCommit)))
        let prepared = try operation.prepareSelectedChanges().get()
        guard case .finished = prepared.run(repository: repository, prompt: { _, _ in nil }, onEvent: { _ in }) else {
            throw problem("Could not commit the ignore rule and directory deletion")
        }
        try require(try SVNLocalMetadata.state(of: generated) == MSvnItemIgnored
                    && Data(contentsOf: localFile) == localContent,
                    "Committing the deletion keeps the local directory ignored and preserves its files")
        print("PASS Commit after unversioning and ignoring a directory with local descendants")
    }

    nonisolated private static func testOutOfDateCommit(_ folder: URL) throws {
        let repository = try SVNRepositoryLocation.readURLs(from: folder).root
        let update = WorkingCopyOperation(folder: folder, selection: nil)
        let changes = try update.changes().get().filter(\.canCommit)
        try require(Set(changes.map { $0.relative(to: folder) }) == [".", "new.txt"], "Directory property and new file are pending")
        let commit = WorkingCopyOperation(folder: folder, selection: .init(message: "Add new.txt and ignore bin", changes: changes))
        let prompt: SVNAuthentication.Prompt = { _, _ in nil }
        guard case .failed(let failure) = commit.run(repository: repository, prompt: prompt, onEvent: { _ in }) else {
            throw problem("An out-of-date directory property commit must fail")
        }
        let guidance = localized("The working copy is out of date. Run SVN Update on the affected folder, resolve any conflicts, and try again.")
        let chinese = MSvnLocalization.$operationLanguage.withValue(.simplifiedChinese) { failure.displayMessage }
        try require(failure.workingCopyKind == MSvnFailureOutOfDate && failure.displayMessage.hasPrefix(guidance)
                    && chinese.contains("SVN 更新") && failure.message.contains(folder.path) && failure.message.contains("E160028"),
                    "A stale commit shows the affected path, repository error and localized update guidance")
        guard case .finished(2, false, _) = update.run(repository: repository, prompt: prompt, onEvent: { _ in }),
              case .finished(3, false, _) = commit.run(repository: repository, prompt: prompt, onEvent: { _ in }) else {
            throw problem("Updating must allow the same selected changes to be committed")
        }
        print("PASS out-of-date commit details, update guidance and retry with pending changes")
    }

    private func waitForOperationView<Content: View>(_ type: Content.Type, title: String,
            matching: (Content) -> Bool) async throws -> Content {
        for _ in 0..<160 {
            for panel in NSApp.windows where panel.isVisible && panel.title == title {
                if let view = (panel.contentView as? NSHostingView<MSvnLocalizedView<Content>>)?.rootView.content,
                   matching(view) { return view }
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Self.problem("Timed out waiting for \(Content.self) in \(title)")
    }

    private func testCommitRowActions(_ fixture: URL, repository: URL) async throws {
        let folder = fixture.appending(path: "commit-row-actions", directoryHint: .isDirectory)
        try Self.runSystem("/usr/bin/env", ["svn", "checkout", "-q", repository.appending(path: "trunk").absoluteString, folder.path])
        let file = folder.appending(path: "one.txt")
        let missing = folder.appending(path: "clean.txt")
        let untracked = folder.appending(path: "untracked-file")
        let original = try Data(contentsOf: file)
        let missingBase = try Data(contentsOf: missing)
        let edited = Data("local content from the commit form\n".utf8)
        try edited.write(to: file)
        try edited.write(to: untracked)
        try FileManager.default.removeItem(at: missing)
        try Self.runSystem("/usr/bin/env", ["svn", "propset", "fixture:row-actions", "yes", folder.path])
        let request = FinderSVNRequest(action: .commit, folder: folder, workingCopyRoot: folder)
        service.application(NSApp, open: [request.link!])
        let view = try await waitForOperationView(SVNCommitView.self, title: windowTitle("SVN Commit")) {
            !$0.draft.isBusy && $0.draft.rows.contains(where: { $0.path == file.path })
        }
        defer { view.finish(nil) }
        let draft = view.draft
        draft.message = "Preserve this commit message"
        func act(_ action: SVNCommitRowAction, _ url: URL) async throws {
            guard let row = draft.rows.first(where: { $0.path == url.path }) else { throw Self.problem("Missing row: \(url.path)") }
            await draft.perform(action, on: row)
            if let error = draft.error { throw Self.problem(error) }
        }
        let export = fixture.appending(path: "exported-file")
        try original.write(to: export)
        try await act(.export(export), file)
        try Self.require(try Data(contentsOf: export) == edited, "Export replaces a chosen file with the local bytes")
        try await act(.export(export), missing)
        try Self.require(try Data(contentsOf: export) == missingBase, "Missing file exports its SVN base")
        let tree = fixture.appending(path: "exported-directory")
        try await act(.export(tree), folder)
        try Self.require(try Data(contentsOf: tree.appending(path: file.lastPathComponent)) == edited
                         && !FileManager.default.fileExists(atPath: tree.appending(path: ".svn").path)
                         && !FileManager.default.fileExists(atPath: tree.appending(path: "untracked-file").path),
                         "Directory export includes local edits and omits SVN metadata and unversioned files")
        let head = MSvnWorkingBaseRevision(folder.path)
        try await act(.update(1), file)
        try Self.require(MSvnWorkingBaseRevision(file.path) == 1 && MSvnWorkingBaseRevision(folder.path) == head,
                         "Updating a single file to a revision preserves its parent revision")
        try await act(.update(-1), file)
        try Self.require(MSvnWorkingBaseRevision(file.path) == head, "The file updates to HEAD")
        try await act(.revert, file)
        try Self.require(try Data(contentsOf: file) == original && !draft.rows.contains(where: { $0.path == file.path }),
                         "Reverting one file refreshes the commit list")
        try await act(.delete, missing)
        try Self.require(draft.rows.contains { $0.path == missing.path && $0.state == MSvnPathDeleted }
                         && draft.message == "Preserve this commit message", "Delete schedules the missing file and preserves the draft")
        print("PASS Commit row actions: file and directory export, selected revisions, revert, delete and draft preservation")
    }

    private func testRestoreDeletedDirectories(_ fixture: URL) async throws {
        let files = FileManager.default
        let repository = fixture.appending(path: "restore-repo", directoryHint: .isDirectory)
        let seed = fixture.appending(path: "restore-seed", directoryHint: .isDirectory)
        let root = fixture.appending(path: "restore-copy", directoryHint: .isDirectory)
        let base = Data("from SVN\n".utf8)
        for path in ["kept/sub", "missing/sub"] {
            let subfolder = seed.appending(path: path, directoryHint: .isDirectory)
            try files.createDirectory(at: subfolder, withIntermediateDirectories: true)
            try base.write(to: subfolder.appending(path: "base.txt"))
        }
        try base.write(to: seed.appending(path: "kept/modified.txt"))
        try base.write(to: seed.appending(path: "other.txt"))
        try Self.runSystem("/usr/bin/env", ["svnadmin", "create", repository.path])
        try Self.runSystem("/usr/bin/env", ["svn", "import", "-q", seed.path, repository.absoluteString, "-m", "Restore fixture"])
        try Self.runSystem("/usr/bin/env", ["svn", "checkout", "-q", repository.absoluteString, root.path])

        let kept = root.appending(path: "kept", directoryHint: .isDirectory)
        let missing = root.appending(path: "missing", directoryHint: .isDirectory)
        let modified = kept.appending(path: "modified.txt")
        let untracked = kept.appending(path: "local.txt")
        let other = root.appending(path: "other.txt")
        let local = Data("local changes\n".utf8)
        try local.write(to: modified)
        try local.write(to: untracked)
        try local.write(to: other)
        try files.removeItem(at: kept.appending(path: "sub", directoryHint: .isDirectory))
        try Self.runSystem("/usr/bin/env", ["svn", "delete", "-q", "--keep-local", kept.path])
        try files.removeItem(at: missing)
        let request = FinderSVNRequest(action: .commit, folder: root, workingCopyRoot: root)
        service.application(NSApp, open: [request.link!])
        let view = try await waitForOperationView(SVNCommitView.self, title: windowTitle("SVN Commit")) {
            !$0.draft.isBusy && $0.draft.rows.contains(where: \.canRestoreDirectory)
        }
        defer { view.finish(nil) }
        let draft = view.draft
        draft.message = "Keep the draft while restoring"
        for (folder, state) in [(kept, MSvnPathDeleted), (missing, MSvnPathMissing)] {
            guard let row = draft.rows.first(where: { $0.path == folder.path && $0.state == state && $0.canRestoreDirectory }) else {
                throw Self.problem("Missing restorable directory with the expected SVN status")
            }
            await draft.perform(.restoreDirectory, on: row)
            try Self.require(draft.error == nil, draft.error ?? "Directory restore completed")
            try Self.require(try Data(contentsOf: folder.appending(path: "sub/base.txt")) == base
                             && !draft.rows.contains(where: { $0.id == row.id })
                             && !draft.checked.contains(row.id), "Restore recovers the missing tree and clears the deletion from Commit")
        }
        try Self.require(try Data(contentsOf: modified) == local && Data(contentsOf: untracked) == local
                         && Data(contentsOf: other) == local && draft.checked.contains(other.path)
                         && draft.message == "Keep the draft while restoring",
                         "Restore preserves tracked edits, untracked files, and the existing commit draft")
        print("PASS Commit restores deleted and missing directories without overwriting local files")
    }

    private func testUpdateBeforeCommit(_ fixture: URL) async throws {
        let folder = fixture.appending(path: "stale-copy", directoryHint: .isDirectory)
        let urls = try SVNRepositoryLocation.readURLs(from: folder)
        let history = service.commitHistory
        try Self.require(history.count == 0, "Recovery fixture starts with an empty commit history")
        defer { history.clear() }
        let request = FinderSVNRequest(action: .commit, folder: folder, workingCopyRoot: folder)
        guard let link = request.link else { throw Self.problem("Missing Finder commit request") }
        let commitTitle = windowTitle("SVN Commit")
        let updateTitle = windowTitle("SVN Update")
        let config = fixture.appending(path: "config").path
        func command(_ name: String, _ arguments: [String]) throws {
            try Self.runSystem("/usr/bin/env", [name, "--config-dir", config] + arguments)
        }
        func head() throws -> String {
            try Self.runSystem("/usr/bin/env", ["svnlook", "youngest", fixture.appending(path: "stale-repo").path])
        }
        func prompt() async throws -> SVNCommitUpdateView {
            try await waitForOperationView(SVNCommitUpdateView.self, title: commitTitle) { $0.detail != nil }
        }
        func form() async throws -> SVNCommitView {
            try await waitForOperationView(SVNCommitView.self, title: commitTitle) { !$0.draft.isBusy && !$0.draft.rows.isEmpty }
        }
        let tracked = folder.appending(path: "one.txt")
        let selected = folder.appending(path: "draft.txt")
        let unchecked = folder.appending(path: "unchecked.txt")
        try Data("child changed at r4\n".utf8).write(to: tracked)
        try command("svn", ["commit", tracked.path, "-m", "Child-only commit"])
        try command("svn", ["propset", "fixture:review", "yes", folder.path])
        try Data("keep selected\n".utf8).write(to: selected)
        try Data("leave out\n".utf8).write(to: unchecked)
        try command("svn", ["add", unchecked.path])

        service.application(NSApp, open: [link])
        let first = try await prompt()
        try Self.require(first.detail == folder.path && MSvnWorkingBaseRevision(folder.path) == 3,
                         "Mixed-revision directory is identified before either the form or an update")
        first.finish(.cancel)
        await Task.yield()
        service.application(NSApp, open: [link])
        try await prompt().finish(.review)
        let skipped = try await form()
        try Self.require(MSvnWorkingBaseRevision(folder.path) == 3 && (try head()) == "4", "Review and Cancel keep the original base")
        guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.title == commitTitle }),
              let screen = panel.screen else { throw Self.problem("Cannot locate the commit window") }
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.minX + 25, y: visible.minY + 25, width: min(880, visible.width - 50),
                              height: min(640, visible.height - 50)), display: true)
        let commitFrame = panel.frame
        skipped.finish(nil)
        await Task.yield()
        service.application(NSApp, open: [link])
        try await prompt().finish(.update)
        let view = try await form()
        try Self.require(NSApp.windows.contains { $0.isVisible && $0.title == commitTitle && $0.frame == commitFrame },
                         "Commit restores its own position and size after the update prompt and progress window")
        try Self.require(view.draft.updateNotice?.contains("r4") == true && MSvnWorkingBaseRevision(folder.path) == 4
                         && (try head()) == "4", "Update reopens a refreshed form before writing to the repository")

        @Bindable var draft = view.draft
        try Self.require(draft.checked.isSuperset(of: [folder.path, unchecked.path]),
                         "Commit initially checks a modified directory and a versioned descendant")
        $draft.checked.checkbox(for: folder.path, isDirectory: true).wrappedValue = false
        try Self.require(draft.checked.isEmpty, "Unchecking the root directory clears its Commit descendants")

        try command("svnmucc", ["-m", "Unrelated change", "mkdir", urls.root.appending(path: "unrelated").absoluteString])
        let stale = await view.draft.operation.outOfDatePath(repository: urls.root)
        try Self.require(stale == nil, "An unrelated HEAD revision does not require an update")
        try command("svnmucc", ["-m", "Change while editing", "put", fixture.appending(path: "third").path,
                                 urls.address.appending(path: "other.txt").absoluteString])
        let message = "  Keep my draft\nsecond line  "
        view.draft.message = message
        let checked = Set([folder.path, selected.path])
        view.draft.checked = checked
        guard let selection = view.draft.selection else { throw Self.problem("Missing draft selection") }
        view.finish(selection)
        let rejected = try await prompt()
        try Self.require(rejected.detail?.contains("E160028") == true, "A stale commit detected after opening offers the same recovery")
        rejected.finish(.update)
        let reopened = try await form()
        try Self.require(reopened.draft.message == message && reopened.draft.checked == checked
                         && reopened.draft.rows.contains { $0.path == selected.path && $0.state == MSvnPathAdded }
                         && reopened.draft.updateNotice?.contains("r6") == true && (try head()) == "6" && history.count == 0,
                         "Review restores the message and the prepared selection and waits for explicit confirmation")
        reopened.finish(reopened.draft.selection)
        let committed = try await waitForOperationView(SVNProgressView.self, title: commitTitle) { $0.model.dismiss != nil }
        try Self.require(try head() == "7" && history.messages(for: urls.root) == [selection.message]
                         && SVNWorkingStatus.read(unchecked, recursive: false).first?.change.state == MSvnPathAdded,
                         "Explicit confirmation commits once and leaves the unchecked file pending")
        committed.model.dismiss?()

        try Data("overlapping local edit\n".utf8).write(to: tracked)
        try command("svnmucc", ["-m", "Overlapping remote edit", "put", fixture.appending(path: "second").path,
                                 urls.address.appending(path: "one.txt").absoluteString])
        service.application(NSApp, open: [link])
        let conflict = try await prompt()
        try Self.require(conflict.detail == tracked.path, "Concurrent edits to a file are detected before the form")
        conflict.finish(.update)
        let result = try await waitForOperationView(SVNProgressView.self, title: updateTitle) { $0.model.dismiss != nil }
        try Self.require(result.model.summary == localized("Update Finished with Conflicts") && (try head()) == "8",
                         "A conflicting update stays on its result and never submits")
        result.model.dismiss?()
        print("PASS commit preflight, opt-in update, draft recovery, explicit confirmation and conflict results")
    }

    private func testFilePreviews(_ fixture: URL) async throws {
        let root = fixture.appending(path: "add-copy", directoryHint: .isDirectory)
        let file = root.appending(path: "projs/gameProj/leave.txt")
        let preview = SVNFilePreview(url: file, in: root)
        let text = try await SVNWorker.runThrowing { try preview.load() }
        guard case .text("leave untracked\n") = text else { throw Self.problem("Preview must show the local file text") }

        let source = "export const name: string = \"地图\";\n"
        let localSource = SVNFilePreview(url: root.appending(path: "MapActor.ts"), in: root)
        guard case .text(source) = try await SVNWorker.runThrowing({ try localSource.load() }) else {
            throw Self.problem("TypeScript in the working copy must preview as text")
        }

        let stream = try SVNPreviewFile(temporaryName: "video.TS")
        let packet = Data([0x47, 0x1f, 0xff, 0x10] + Array(repeating: 0xff, count: 184))
        try (packet + packet).write(to: stream.url)
        let video = SVNFilePreview(file: stream, detail: "video.TS")
        guard case .quickLook = try await SVNWorker.runThrowing({ try video.load() }) else {
            throw Self.problem("Binary transport streams must still use Quick Look")
        }

        let tracked = root.appending(path: "tracked.txt")
        let backup = fixture.appending(path: "tracked-before-preview.txt")
        try FileManager.default.moveItem(at: tracked, to: backup)
        defer { try? FileManager.default.moveItem(at: backup, to: tracked) }
        let baseline = SVNFilePreview(url: tracked, in: root, base: true)
        let previous = try await SVNWorker.runThrowing { try baseline.load() }
        guard case .text("second\nkeep\n") = previous else { throw Self.problem("A missing file previews its SVN BASE") }

        let changes = try SVNWorkingStatus.read(root, recursive: true)
            .filter { !$0.external && $0.change.state != MSvnPathClean && $0.change.state != MSvnPathIgnored }
        guard let changedRow = changes.firstIndex(where: { $0.id == tracked.path }) else {
            throw Self.problem("Missing tracked file is absent from the change list")
        }
        let (working, statusTable) = try await openFileTable(.changes, at: root, title: windowTitle("View Working Copy Changes"),
                                                            columns: 3, rows: changes.count)
        let changePreview = try await doubleClickFile(in: working, table: statusTable, row: changedRow, column: 0)
        try await closePreview(changePreview, in: working)
        working.performClose(nil)

        let location = try SVNRepositoryLocation.read(from: root)
        let reader = SVNRepositoryReader(location: location) { _, _ in nil }
        let listing = try reader.list(location.path, at: -1).value
        guard let row = listing.firstIndex(where: { $0.name == "preview.png" }) else {
            throw Self.problem("Repository image missing")
        }
        let (browser, browserTable) = try await openFileTable(.browse, at: root, title: windowTitle("SVN Repository Browser"),
                                                             columns: 5, rows: listing.count)
        let imagePreview = try await doubleClickFile(in: browser, table: browserTable, row: row, column: 0)
        var image: URL?
        for _ in 0..<80 {
            if let url = quickLook(in: imagePreview.contentView)?.previewItem?.previewItemURL {
                image = url
                break
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        guard let image else { throw Self.problem("Double-clicking a repository image must load Quick Look") }
        try Self.require(try Data(contentsOf: image) == Data(contentsOf: fixture.appending(path: "preview.png")),
                         "Quick Look receives the exact repository image")
        try await testPreviewGeometry(imagePreview)
        try await closePreview(imagePreview, in: browser)
        browser.performClose(nil)

        guard let recent = try reader.log(start: -1, limit: 1, stopAtCopy: false).value.first,
              let historyRow = recent.changes.firstIndex(where: { $0.path.hasSuffix("/MapActor.ts") }),
              let path = SVNRepositoryPath(recent.changes[historyRow].path) else {
            throw Self.problem("History fixture does not have the TypeScript file")
        }
        let historicalSource = try await SVNHistoryFile(path: path, revision: recent.revision, peg: recent.revision)
            .preview(using: SVNRepositoryLoader(reader: reader))
        guard case .text(source) = try await SVNWorker.runThrowing({ try historicalSource.load() }) else {
            throw Self.problem("TypeScript from the repository log must preview as text")
        }
        let (log, historyTable) = try await openFileTable(.log, at: root, title: windowTitle("SVN Log"),
                                                         columns: 4, rows: recent.changes.count)
        let historyPreview = try await doubleClickFile(in: log, table: historyTable, row: historyRow, column: 0)
        log.performClose(nil)
        try Self.require(!historyPreview.isVisible && !historyPreview.isMiniaturized,
                         "The preview closes with its source window")
        print("PASS independent preview windows, geometry, Quick Look, Esc, SVN BASE and TypeScript contents")
    }

    private func openFileTable(_ action: FinderSVNRequest.Action, at root: URL, title: String, columns: Int,
                               rows: Int) async throws -> (NSWindow, NSTableView) {
        guard let link = FinderSVNRequest(action: action, folder: root, workingCopyRoot: root).link else {
            throw Self.problem("Could not create Finder test link")
        }
        service.application(NSApp, open: [link])
        for _ in 0..<100 {
            if let panel = NSApp.windows.first(where: { $0.isVisible && $0.title == title }),
               let table = table(in: panel.contentView, columns: columns), table.numberOfRows == rows {
                return (panel, table)
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Self.problem("File table missing in \(title)")
    }

    private func table(in view: NSView?, columns: Int) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView, table.tableColumns.count == columns { return table }
        return view.subviews.lazy.compactMap { self.table(in: $0, columns: columns) }.first
    }

    private func quickLook(in view: NSView?) -> QLPreviewView? {
        guard let view else { return nil }
        if let preview = view as? QLPreviewView { return preview }
        return view.subviews.lazy.compactMap { self.quickLook(in: $0) }.first
    }

    private func doubleClickFile(in window: NSWindow, table: NSTableView, row: Int, column: Int) async throws -> NSWindow {
        try Self.require(row < table.numberOfRows, "File row is present")
        let previous = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        window.makeKeyAndOrderFront(nil)
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        let cell = table.frameOfCell(atColumn: column, row: row)
        let location = table.convert(NSPoint(x: cell.midX, y: cell.midY), to: nil)
        for clicks in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        for _ in 0..<100 {
            if let preview = NSApp.windows.first(where: {
                $0.isVisible && $0.title == windowTitle("File Preview") && !previous.contains($0.windowNumber)
            }) {
                try Self.require(window.attachedSheet == nil && preview.parent == nil && preview.isMovable
                    && preview.styleMask.contains([.titled, .miniaturizable, .resizable]),
                    "A preview is a movable, resizable window with its own title bar")
                return preview
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Self.problem("Double-clicking a file row did not open a preview in \(window.title)")
    }

    private func closePreview(_ preview: NSWindow, in window: NSWindow) async throws {
        if let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: preview.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
            NSApp.postEvent(escape, atStart: false)
        }
        for _ in 0..<80 {
            if !preview.isVisible {
                try Self.require(window.isVisible, "Esc leaves the file list open")
                return
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Self.problem("Esc did not close the file preview")
    }

    private func testPreviewGeometry(_ preview: NSWindow) async throws {
        let destination = CGPoint(x: preview.frame.minX + 30, y: preview.frame.minY + 25)
        preview.setFrameOrigin(destination)
        try Self.require(preview.frame.origin == destination, "The preview can move away from the file list")
        preview.setContentSize(NSSize(width: 440, height: 315))
        try await Task.sleep(for: .milliseconds(100))
        let small = quickLook(in: preview.contentView)?.bounds.size ?? .zero
        try Self.require(preview.contentView?.bounds.width == 440 && small.width > 0,
                         "The image preview can shrink")
        preview.setContentSize(NSSize(width: 730, height: 515))
        try await Task.sleep(for: .milliseconds(100))
        let large = quickLook(in: preview.contentView)?.bounds.size ?? .zero
        try Self.require(preview.contentView?.bounds.width == 730 && large.width > small.width && large.height > small.height,
                         "Quick Look grows with the preview window")
    }

    private func testCheckoutFromFinder(_ fixture: URL) async throws {
        let container = fixture.appending(path: "plain", directoryHint: .isDirectory)
        let folder = container.appending(path: "目标 100% & 子目录", directoryHint: .isDirectory)
        let file = folder.appending(path: "选中的文件.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: file)

        let finder = CheckoutFinderExtension()
        let scenarios: [(kind: FIMenuKind, target: URL?, selection: [URL], expected: URL)] = [
            (.contextualMenuForItems, folder, [folder], folder),
            (.contextualMenuForItems, file, [file], folder),
            (.contextualMenuForItems, nil, [file], folder),
            (.contextualMenuForContainer, container, [file], container),
        ]
        for (kind, target, selection, expected) in scenarios {
            guard let item = finder.svnMenu(for: kind, target: target, selection: selection)?.item(withTitle: localized("SVN Checkout Here")),
                  let link = finder.actionLink(for: .checkout, target: target, selection: selection, menuItem: item),
                  let request = FinderSVNRequest(link: link) else {
                throw Self.problem("Could not open checkout from Finder")
            }
            try Self.require(request.folder.pathComponents == expected.pathComponents, "Finder checkout uses the correct directory")
            let withoutMenuItem = finder.actionLink(for: .checkout, target: target, selection: selection, menuItem: nil)
                .flatMap(FinderSVNRequest.init(link:))
            try Self.require(withoutMenuItem?.folder.pathComponents == expected.pathComponents,
                             "The checkout directory is preserved when Finder omits the original menu item")

            service.application(NSApp, open: [link])
            let deadline = Date().addingTimeInterval(3)
            var visiblePanel: CheckoutPanel?
            repeat {
                visiblePanel = NSApp.windows.compactMap { $0 as? CheckoutPanel }.first(where: \.isVisible)
                if visiblePanel == nil { try await Task.sleep(for: .milliseconds(30)) }
            } while visiblePanel == nil && Date() < deadline
            guard let panel = visiblePanel else { throw Self.problem("Finder checkout form is missing") }
            defer { panel.performClose(nil) }
            panel.contentView?.layoutSubtreeIfNeeded()
            let views = allViews(in: panel.contentView)
            guard let path = views.compactMap({ $0 as? NSTextField }).first(where: { $0.accessibilityLabel() == localized("Destination") }),
                  let repository = views.compactMap({ $0 as? NSComboBox }).first,
                  let choose = views.compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityLabel() == localized("Choose Checkout Folder") }) else {
                throw Self.problem("Checkout form controls are missing")
            }
            let input = path.convert(path.bounds, to: nil)
            let chooseButton = choose.convert(choose.bounds, to: nil)
            let address = repository.convert(repository.bounds, to: nil)
            try Self.require(path.isEditable && URL(filePath: path.stringValue).pathComponents == expected.pathComponents,
                             "Finder's directory is prefilled in the editable path field")
            try Self.require(input.width >= 220 && input.maxX < chooseButton.minX && abs(chooseButton.maxX - address.maxX) < 8,
                             "The path field and Choose button fill the same column as the repository URL")
        }
        let tracked = fixture.appending(path: "local 状态/one.txt")
        try Self.require(finder.svnMenu(for: .contextualMenuForItems, target: tracked, selection: [tracked])?
                            .item(withTitle: localized("SVN Checkout Here")) == nil,
                         "File checkout is offered outside working copies")
        print("PASS Finder checkout defaults for folders, files and blank areas, with a full-width editable path row")
    }

    private func testCheckoutDestination(_ fixture: URL, repository: URL) async throws {
        let files = FileManager.default
        let original = fixture.appending(path: "plain", directoryHint: .isDirectory)
        let picked = fixture.appending(path: "picked checkout folder", directoryHint: .isDirectory)
        try files.createDirectory(at: picked, withIntermediateDirectories: false)
        let nested = picked.appending(path: "项目 100%/子目录/副本", directoryHint: .isDirectory)
        let source = repository.appending(path: "trunk").absoluteString
        let panel = CheckoutPanel(destination: original, recentAddresses: { [source] }, clipboardText: source)
        defer { panel.close() }
        let views = allViews(in: panel.contentView)
        guard let path = views.compactMap({ $0 as? NSTextField }).first(where: { $0.accessibilityLabel() == localized("Destination") }),
              let choose = views.compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityLabel() == localized("Choose Checkout Folder") }),
              let submit = panel.defaultButtonCell?.controlView as? NSButton else {
            throw Self.problem("Checkout controls were not installed")
        }
        try Self.require(path.isEditable && path.stringValue == original.path(percentEncoded: false),
                         "Finder destination is prefilled and editable")
        try Self.require(choose.target === panel && choose.action != nil, "The folder picker is connected")
        try Self.require(panel.initialFirstResponder is NSComboBox, "Repository URL still has initial focus")

        let confirmation = Task { await panel.run() }
        let deadline = Date().addingTimeInterval(3)
        while !panel.isVisible && Date() < deadline { try await Task.sleep(for: .milliseconds(30)) }
        try Self.require(panel.isVisible, "Checkout form is presented")

        path.stringValue = "relative/path"
        submit.performClick(nil)
        try Self.require(panel.isVisible, "An invalid path is kept in the form for correction")
        let editedPath = nested.path(percentEncoded: false)
        path.stringValue = editedPath
        path.currentEditor()?.string = editedPath
        submit.performClick(nil)
        try Self.require(!panel.isVisible, "The edited path is accepted by the form")
        guard let request = await confirmation.value else { throw Self.problem("Checkout form returned no request") }
        try Self.require(request.destination.target.pathComponents == nested.pathComponents
                         && request.destination.existingDirectory.pathComponents == picked.pathComponents,
                         "The edited target is retained and the existing parent is available for authorization")
        try Self.require(!files.fileExists(atPath: nested.path), "Confirming the form alone has not created a directory")
        let outcome = await SVNWorker.run { request.run { _, _ in nil } }
        guard case .finished = outcome else { throw Self.problem("Checkout failed to create nested folders: \(outcome)") }
        try Self.require(SVNWorkingCopyDirectory.isRoot(nested) && (try Self.read(nested, "one.txt")) == "first\nkeep\n",
                         "Checkout creates all parent directories and the working copy at the edited destination")
        try Self.require(!SVNWorkingCopyDirectory.isRoot(original), "The originally suggested folder is untouched")

        let obstructed = picked.appending(path: "file-blocker")
        try Data("keep me\n".utf8).write(to: obstructed)
        let invalid = obstructed.appending(path: "child", directoryHint: .isDirectory)
        try Self.require((try? CheckoutDestination(resolving: invalid)) == nil, "A file cannot be used as a destination ancestor")
        let inside = nested.appending(path: "unexpected", directoryHint: .isDirectory)
        let nestedRequest = try CheckoutRequest(source: source, destination: CheckoutDestination(resolving: inside), login: nil)!
        let insideOutcome = await SVNWorker.run { nestedRequest.run { _, _ in nil } }
        guard case .failed = insideOutcome else { throw Self.problem("Nested working copy was accepted") }
        try Self.require(!files.fileExists(atPath: inside.path), "Nested working-copy validation leaves the destination untouched")
        print("PASS checkout destination editing, ancestor selection and nested directory creation")
    }

    private func allViews(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { allViews(in: $0) }
    }

    nonisolated private static func testNative(_ fixture: URL, repository: URL, remote: URL) throws {
        let local = fixture.appending(path: "local 状态")
        let peer = fixture.appending(path: "peer")
        let patchTarget = fixture.appending(path: "patch")
        let original = try read(local, "one.txt")
        let statuses = try SVNWorkingStatus.read(local, recursive: true, authentication: MSvnAuthentication())
        func row(_ name: String) -> SVNWorkingStatus { statuses.first { $0.id.hasSuffix("/" + name) }! }
        try require(row("one.txt").change.state == MSvnPathModified && row("other.txt").remote == MSvnPathModified,
                    "Local and remote modification")
        try require(row("renamed.txt").remote == MSvnPathAdded && row("old.txt").remote == MSvnPathDeleted, "Remote rename status")
        try require(row("added.txt").change.state == MSvnPathAdded && row("ignored.tmp").change.state == MSvnPathIgnored
                    && row("untracked.txt").change.state == MSvnPathUnversioned, "Added, ignored and unversioned")
        try require(row("delete.txt").change.state == MSvnPathDeleted && row("clean.txt").change.state == MSvnPathMissing,
                    "Scheduled deletion and missing")
        try require(try read(local, "one.txt") == original, "Check repository is read-only")
        let remoteAuthentication = authentication(remote, account: "a")
        let external = fixture.appending(path: "lock-a")
        let remoteRows = try SVNWorkingStatus.read(external, recursive: true, authentication: remoteAuthentication.native)
        try require(remoteRows.isEmpty, "Authenticated status of a clean copy")
        let cancelled = SVNAuthentication(repository: remote) { _, _ in nil }
        do {
            _ = try SVNWorkingStatus.read(external, recursive: true, authentication: cancelled.native)
            throw problem("Expected cancelled status request")
        } catch is SVNWorkingStatus.Failure {
            try require(cancelled.wasCancelled, "Status authentication cancellation")
        }
        print("PASS SVN-02 native local/remote status, clean and ignored rows, authentication cancellation")

        let property = statuses.first { $0.propertyChanged && $0.change.isDirectory }!
        let unwritableBackup = fixture.appending(path: "backup-is-a-file")
        try Data("block directory".utf8).write(to: unwritableBackup)
        let backupFailed: Bool
        do {
            _ = try SVNWorkingTools.revert([row("one.txt")], root: local, backupDirectory: unwritableBackup)
            backupFailed = false
        } catch {
            backupFailed = true
        }
        try require(backupFailed && (try read(local, "one.txt")) == original, "Backup failure prevents revert")
        let folderForBackups = fixture.appending(path: "backups")
        _ = try SVNWorkingTools.revert([row("one.txt"), property], root: local, backupDirectory: folderForBackups)
        try require(try read(local, "one.txt") == "first\nkeep\n", "Selected content reverted")
        try require(try read(local, "other.txt") == "local other\n", "Other file unaffected")
        let backups = try FileManager.default.contentsOfDirectory(at: folderForBackups, includingPropertiesForKeys: nil)
        try require(try read(backups[0], "one.txt") == original, "Recoverable backup retained")
        let localProperties = try SVNLocalMetadata.properties(of: local)
        try require(!localProperties.contains { $0.name == "svn:ignore" && $0.source == nil }, "Selected property reverted")
        _ = try SVNWorkingTools.revert([row("added.txt"), row("delete.txt")], root: local, backupDirectory: folderForBackups)
        let addedStatus = try SVNWorkingStatus.read(local.appending(path: "added.txt"), recursive: false).first
        try require(addedStatus?.change.state == MSvnPathUnversioned, "Undo add keeps local file")
        try require(try read(local, "delete.txt") == "removed later\n", "Deleted file restored")
        print("PASS SVN-03 selected revert, backup, backup failure, undo-add and undo-delete")

        try testCleanup(fixture.appending(path: "maintenance", directoryHint: .isDirectory))

        let history = try SVNRepositoryLocation.read(from: peer.appending(path: "renamed.txt"), followingHistory: true)
        let reader = SVNRepositoryReader(location: history) { _, _ in nil }
        let log = try reader.log(start: -1, limit: 12, stopAtCopy: false).value
        try require([1, 3, 4, 5].allSatisfy { version in log.contains { $0.revision == version } }, "Log follows rename")
        let before = try reader.preview(history.path, at: 1, peg: history.pegRevision).value
        let after = try reader.preview(history.path, at: 5, peg: history.pegRevision).value
        let diff = try SVNTextComparison(left: before, right: after, ignoreWhitespace: false)
        try require(before == "original\nkeep\n" && after == "second\nfinal\n" && !diff.blocks.isEmpty, "Nonconsecutive revision diff")
        let saved = fixture.appending(path: "saved.txt")
        _ = try reader.download(history.path, revision: 1, peg: history.pegRevision, to: saved)
        try require(try Data(contentsOf: saved) == Data(before.utf8), "Download exact text bytes across rename")
        let bytes = fixture.appending(path: "saved.dat")
        _ = try reader.download(SVNRepositoryPath("/trunk/binary.dat")!, revision: 1, peg: 1, to: bytes)
        try require(try Data(contentsOf: bytes) == Data(contentsOf: peer.appending(path: "binary.dat")), "Binary download exact bytes")
        do {
            _ = try reader.download(history.path, revision: 99_999, peg: history.pegRevision, to: saved)
            throw problem("Should fail for a nonexistent revision")
        } catch is CheckoutRequest.Failure {
            try require(try String(contentsOf: saved, encoding: .utf8) == before, "Failed download preserves existing file")
        }
        let blame = try reader.blame(at: 5).value
        try require(blame.count == 2 && blame[0].revision == 3 && blame[1].revision == 5, "Correct blame revisions")
        print("PASS SVN-05/06/07 rename history, historical text and binary downloads, failure safety and blame")

        _ = try SVNAdvancedJob(kind: MSvnToolUpdateRevision, last: 4).run(target: peer, auth: nil)
        try require(MSvnWorkingBaseRevision(peer.path) == 4 && (try read(peer, "renamed.txt")) == "second\nkeep\n", "Update to revision")
        _ = try SVNAdvancedJob(kind: MSvnToolUpdateRevision).run(target: peer, auth: nil)
        try require(MSvnWorkingBaseRevision(peer.path) == 7 && (try read(peer, "renamed.txt")) == after, "Update back to HEAD")
        do {
            _ = try SVNAdvancedJob(kind: MSvnToolUpdateRevision, last: 0).run(target: peer, auth: nil)
            throw problem("Should fail when the requested directory does not exist")
        } catch is CheckoutRequest.Failure {
            try require(try read(peer, "renamed.txt") == after, "Failed update retains working copy")
        }
        print("PASS SVN-08 historical update, HEAD and missing directory")

        let trunk = repository.appending(path: "trunk").absoluteString
        let tag = repository.appending(path: "tags/snapshot").absoluteString
        let branch = repository.appending(path: "branches/feature").absoluteString
        let copy = try SVNAdvancedJob(kind: MSvnToolCopy, source: trunk, destination: tag, comment: "Acceptance tag", last: 3)
            .run(target: peer, auth: nil)
        try require(copy.revision == 8, "Tag commit receipt")
        let oldInTag = try reader.preview(SVNRepositoryPath("/tags/snapshot/old.txt")!, at: copy.revision).value
        try require(oldInTag == "second\nkeep\n", "Tag contains selected historical source")
        _ = try SVNAdvancedJob(kind: MSvnToolSwitch, source: branch).run(target: peer, auth: nil)
        try require(try read(peer, "one.txt") == "feature\nkeep\n", "Switch changes content")
        try require(try SVNRepositoryLocation.read(from: peer).path.value == "/branches/feature", "Switch changes address")
        _ = try SVNAdvancedJob(kind: MSvnToolSwitch, source: trunk).run(target: peer, auth: nil)
        print("PASS SVN-09 tag from a selected revision and switching")

        var merge = SVNAdvancedJob(kind: MSvnToolMerge, source: branch, first: 5, last: 6, preview: true)
        let preview = try merge.run(target: peer, auth: nil)
        try require(preview.rows.contains { $0.path.hasSuffix("/one.txt") }, "Dry run reports selected path")
        guard let mergeRow = preview.rows.first(where: { $0.path == peer.appending(path: "one.txt").path }),
              let mergeFile = SVNFilePreview(change: mergeRow, in: peer),
              case .text("first\nkeep\n") = try mergeFile.load() else {
            throw problem("A merge result row previews the actual local file")
        }
        try require(try read(peer, "one.txt") == "first\nkeep\n", "Dry run keeps working copy")
        merge.preview = false
        let mergeResult = try merge.run(target: peer, auth: nil)
        try require(!mergeResult.conflicts && (try read(peer, "one.txt")) == "feature\nkeep\n", "Range merges selected change")
        try require(!FileManager.default.fileExists(atPath: peer.appending(path: "later.txt").path), "Later revision remains excluded")
        let reversed = try SVNAdvancedJob(kind: MSvnToolMerge, source: trunk, first: 5, last: 4).run(target: peer, auth: nil)
        try require(!reversed.conflicts && (try read(peer, "other.txt")) == "other\n", "Reverse merge reverts committed content locally")
        try require(try read(peer, "one.txt") == "feature\nkeep\n", "Unrelated local merge retained")
        let conflict = fixture.appending(path: "conflict", directoryHint: .isDirectory)
        let conflictFile = conflict.appending(path: "one.txt")
        try Data("our change\nkeep\n".utf8).write(to: conflictFile)
        let collision = try merge.run(target: conflict, auth: nil)
        try require(collision.conflicts, "Conflicts are reported")
        let state = try SVNWorkingStatus.read(conflictFile, recursive: false).first
        try require(state?.change.state == MSvnPathConflicted, "Conflict appears in working status")
        let document = try SVNMergeDocument.open(.init(path: conflictFile.path, state: MSvnPathConflicted, isDirectory: false))
        try require(document.conflict != nil, "Existing conflict editor can open the merge result")
        print("PASS SVN-10 dry run, selected revision and reverse merge")

        let firstLock = fixture.appending(path: "lock-a/one.txt")
        let secondLock = fixture.appending(path: "lock-b/one.txt")
        let lockLocation = try SVNRepositoryLocation.read(from: firstLock)
        let startLock = try SVNRepositoryLockState.read(target: firstLock, location: lockLocation, auth: authentication(remote, account: "a"))
        try require(startLock.owner.isEmpty, "Initially unlocked")
        _ = try SVNAdvancedJob(kind: MSvnToolLock, comment: "Fixture lock").run(target: firstLock, auth: authentication(remote, account: "a"))
        let owned = try SVNRepositoryLockState.read(target: firstLock, location: lockLocation, auth: authentication(remote, account: "a"))
        let other = try SVNRepositoryLockState.read(target: secondLock, location: lockLocation, auth: authentication(remote, account: "b"))
        try require(owned.owner == "acceptance-a" && owned.own && other.owner == owned.owner && !other.own, "Two-account ownership")
        do {
            _ = try SVNAdvancedJob(kind: MSvnToolLock).run(target: secondLock, auth: authentication(remote, account: "b"))
            throw problem("Should reject taking another account's lock")
        } catch is CheckoutRequest.Failure {}
        _ = try SVNAdvancedJob(kind: MSvnToolUnlock).run(target: firstLock, auth: authentication(remote, account: "a"))
        print("PASS SVN-11 lock ownership, server rejection, unlock")

        let one = peer.appending(path: "one.txt")
        let otherFile = peer.appending(path: "other.txt")
        _ = try SVNAdvancedJob(kind: MSvnToolChangelist, comment: "alpha").run(target: one, auth: nil)
        _ = try SVNAdvancedJob(kind: MSvnToolChangelist, comment: "beta").run(target: otherFile, auth: nil)
        let listed = try WorkingCopyOperation(folder: peer, selection: nil).changes().get()
        try require(listed.contains { $0.path == one.path && $0.changelist == "alpha" }
                    && listed.contains { $0.path == otherFile.path && $0.changelist == "beta" }, "Changelists surface in the commit model")

        let patchFile = fixture.appending(path: "changes.patch")
        _ = try SVNAdvancedJob(kind: MSvnToolCreatePatch, destination: patchFile.path).run(target: peer, auth: nil)
        let patchPreview = try SVNAdvancedJob(kind: MSvnToolApplyPatch, source: patchFile.path, preview: true)
            .run(target: patchTarget, auth: nil)
        let select = patchPreview.rows.filter { $0.path.hasSuffix("/one.txt") && $0.state != MSvnPathSkipped }.map(\.id)
        try require(!select.isEmpty && (try read(patchTarget, "one.txt")) == "first\nkeep\n", "Patch preview lists working entries without writing")
        guard let patchRow = patchPreview.rows.first(where: { $0.id == select.first }),
              let patchedFile = SVNFilePreview(change: patchRow, in: patchTarget),
              case .text("first\nkeep\n") = try patchedFile.load() else {
            throw problem("A patch result row previews the actual local file")
        }
        _ = try SVNAdvancedJob(kind: MSvnToolApplyPatch, source: patchFile.path, selected: select).run(target: patchTarget, auth: nil)
        try require(try read(patchTarget, "one.txt") == "feature\nkeep\n", "Selected patch file applied")
        try require(try read(patchTarget, "other.txt") == "remote other\n", "Unselected patch file untouched")
        let invalidPatch = fixture.appending(path: "invalid.patch")
        let outside = fixture.appending(path: "outside.txt")
        try Data("original outside content\n".utf8).write(to: outside)
        try Data("""
            Index: ../outside.txt
            ===================================================================
            --- ../outside.txt\t(revision 1)
            +++ ../outside.txt\t(working copy)
            @@ -1 +1 @@
            -original outside content
            +outside content changed
            Index: one.txt
            ===================================================================
            --- one.txt\t(revision 1)
            +++ one.txt\t(working copy)
            @@ -1 +1 @@
            -missing original content
            +new content

            """.utf8).write(to: invalidPatch)
        let invalid = try SVNAdvancedJob(kind: MSvnToolApplyPatch, source: invalidPatch.path, preview: true)
            .run(target: patchTarget, auth: nil)
        try require(invalid.rows.contains { $0.path.hasSuffix("/one.txt") && !$0.canApplyPatch },
            "Rejected patch hunk is reported")
        try require(invalid.rows.contains { $0.path.hasSuffix("outside.txt") && $0.state == MSvnPathSkipped },
            "Out-of-scope patch path is reported")
        try require(try read(fixture, "outside.txt") == "original outside content\n", "Patch cannot affect outside file")
        try require(try read(patchTarget, "one.txt") == "feature\nkeep\n", "Invalid preview stays read-only")
        print("PASS SVN-13 multi-file patch creation, preview, selected-file application")

        let alpha = listed.filter { $0.changelist == "alpha" && $0.canCommit }
        let commit = WorkingCopyOperation(folder: peer, selection: .init(message: "Selected group", changes: alpha))
            .run(repository: repository, prompt: { _, _ in nil }, onEvent: { _ in })
        if case .finished = commit {} else { throw problem("Selected-group commit failed") }
        let remaining = try WorkingCopyOperation(folder: peer, selection: nil).changes().get()
        try require(remaining.contains { $0.changelist == "beta" && $0.path == otherFile.path }, "Unselected changelist remains")
        print("PASS SVN-12 persistent groups and a group-only commit")

        let lockPath = SVNWorkingCopyDirectory.writeLockPath(in: external)
        let descriptor = MSvnClaimWorkingWrite(lockPath)
        try require(descriptor >= 0, "Acquire the MSvn write lock")
        defer { close(descriptor) }
        try require(MSvnWorkingWriteIsActive(lockPath) != 0 && MSvnClaimWorkingWrite(lockPath) == -2,
                    "Competing MSvn writes are detected")
        _ = try SVNAdvancedJob(kind: MSvnToolUpdateRevision).run(target: external, auth: authentication(remote, account: "a"))
        let newFile = external.appending(path: "new selection.txt")
        try Data("new content\n".utf8).write(to: newFile)
        let pending = try WorkingCopyOperation(folder: external, selection: nil).changes().get()
            .filter { $0.path == newFile.path && $0.state == MSvnPathUnversioned }
        try require(pending.count == 1, "New file is available for commit")
        let addition = try WorkingCopyOperation(folder: external, selection: .init(message: "Add a new file", changes: pending))
            .prepareSelectedChanges().get()
        let receipt = addition.run(repository: remote, prompt: { _, _ in
            SVNLogin(credentials: .init(username: "acceptance-a", password: "temporary-a"), remember: false)
        }, onEvent: { _ in })
        guard case .finished(let revision?, false, _) = receipt else { throw problem("Committing a new file while holding the write lock failed: \(receipt)") }
        let committed = try reader.preview(SVNRepositoryPath("/trunk/new selection.txt")!, at: revision).value
        try require(committed == "new content\n", "Repository contains the newly committed file")
        print("PASS update and authenticated new-file commit while holding the MSvn write lock")
    }

    nonisolated private static func testCleanup(_ root: URL) throws {
        func addLeftoverLock(_ target: URL) throws {
            try runSystem("/usr/bin/sqlite3", [target.appending(path: ".svn/wc.db").path,
                "INSERT INTO WC_LOCK (wc_id, local_dir_relpath, locked_levels) VALUES(1, '', -1);"])
        }
        let defaults = SVNCleanupOptions()
        try require(defaults.recoverStatus && defaults.fixTimestamps && !defaults.includeExternals && !defaults.vacuumPristines,
                    "Cleanup defaults")
        let external = root.appending(path: "container/library", directoryHint: .isDirectory)
        let nested = external.appending(path: "nested", directoryHint: .isDirectory)
        let scope = try SVNCleanup.externals(in: root)
        try require(Set(scope.map(\.pathComponents)) == Set([external.pathComponents, nested.pathComponents]),
                    "External preview lists the registered nested working copies")
        try addLeftoverLock(root)
        try addLeftoverLock(nested)
        let normal = try SVNCleanup.run(root: root, externals: [], options: defaults)
        let lockFailure = normal.first?.failure
        try require(lockFailure?.workingCopyKind == MSvnFailureWorkingCopyLocked, "Ordinary cleanup leaves an existing working-copy lock")
        let lockGuidance = localized("The working copy has an SVN write lock. After other SVN operations finish, use SVN Tools → Clean Up Working Copy… to release a stale lock.")
        try require(lockFailure?.displayMessage.contains(lockGuidance) == true, "Working-copy lock offers a targeted retry")
        let retry = try SVNCleanup.run(root: root, externals: [], options: defaults, retryAt: root)
        try require(retry.count == 1 && retry[0].failure == nil, "Explicit retry releases the root's leftover lock")
        try require(try read(root, "keep.txt") == "keep local\n" && read(root, "fixture-ignored.tmp") == "throwaway ignored file\n",
                    "Cleanup preserves untracked and ignored files")
        let tracked = root.appending(path: "tracked.txt")
        let fileTime = Date(timeIntervalSince1970: 946_684_800)
        try FileManager.default.setAttributes([.modificationDate: fileTime], ofItemAtPath: tracked.path)
        let timestampFix = try SVNCleanup.run(root: root, externals: [], options: .init(recoverStatus: false))
        let recorded = try runSystem("/usr/bin/sqlite3", ["-readonly", root.appending(path: ".svn/wc.db").path,
            "SELECT last_mod_time FROM NODES WHERE local_relpath = 'tracked.txt' AND op_depth = 0;"])
        try require(timestampFix.first?.failure == nil && recorded == "946684800000000"
                    && (try tracked.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) == fileTime,
                    "Timestamp-only cleanup updates the SVN record and preserves the file's modification time")
        let included = SVNCleanupOptions(includeExternals: true)
        let externalResults = try SVNCleanup.run(root: root, externals: scope, options: included)
        try require(externalResults.count == 3 && externalResults.filter { $0.failure != nil }.map(\.target.pathComponents) == [nested.pathComponents],
                    "External opt-in sees the nested lock that root-only cleanup preserved")
        let nestedRetry = try SVNCleanup.run(root: root, externals: scope, options: included, retryAt: nested)
        try require(nestedRetry.count == 1 && nestedRetry[0].failure == nil, "Unlock retry only operates on the selected external")

        let pristine = root.appending(path: ".svn/pristine")
        func countPristines() -> Int {
            (FileManager.default.enumerator(atPath: pristine.path)?.allObjects as? [String] ?? [])
                .filter { $0.hasSuffix(".svn-base") }.count
        }
        try require(countPristines() == 2, "Default cleanup retains unreferenced pristines")
        let vacuum = try SVNCleanup.run(root: root, externals: [],
            options: .init(recoverStatus: false, fixTimestamps: false, vacuumPristines: true))
        try require(vacuum.first?.failure == nil && countPristines() == 1, "Vacuum alone removes only the unreferenced baseline")
        try require(try read(root, "tracked.txt") == "updated baseline\n", "Vacuum preserves the tracked working file")

        let database = root.appending(path: ".svn/wc.db")
        let fd = open(database.path, O_RDONLY | O_CLOEXEC)
        try require(fd >= 0, "Open fixture SQLite database")
        defer { close(fd) }
        try require(flock(fd, LOCK_EX | LOCK_NB) == 0, "Emulate a busy SQLite database")
        let operation = WorkingCopyOperation(folder: root, selection: nil)
        let staged = SVNChangedPath(path: root.appending(path: "keep.txt").path, state: MSvnPathUnversioned, isDirectory: false)
        let busy = operation.prepare(staged)
        let busyGuidance = localized("The local SVN database (wc.db) is busy. Wait for the current operation to finish, or quit the app using the database, and try again.")
        try require(busy?.workingCopyKind == MSvnFailureDatabaseBusy && busy?.displayMessage.contains(busyGuidance) == true
            && busy?.displayMessage.contains(lockGuidance) == false, "SQLite busy has its own guidance during commit preparation")
        print("PASS SVN-04 cleanup options, previews, scoped unlock, pristine vacuum, and separate SQLite busy guidance")
    }

    private func testTrash(_ root: URL) async throws {
        let items = try await SVNWorker.runThrowing { try SVNTrash.preview(in: root, root: root) }
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.url.lastPathComponent, $0) })
        try Self.require(byName["fixture-untracked.txt"]?.state == MSvnPathUnversioned
            && byName["fixture-ignored.tmp"]?.state == MSvnPathIgnored && byName["untracked-directory"]?.directory == true,
            "Trash preview distinguishes untracked, ignored and directory targets")
        try Self.require(byName["tracked.txt"] == nil && byName["protected-copy"] == nil && byName["container"] == nil,
                         "Trash preview excludes tracked and nested working copies")
        let model = SVNTrashModel(folder: root, root: root) { items in try await SVNTrash.recycle(items, in: root, root: root) }
        await model.refresh()
        try Self.require(!model.items.isEmpty && model.selection.isEmpty, "Trash preview starts with no selected files")
        let before = try Data(contentsOf: root.appending(path: "stale.txt"))
        try Data("changed after snapshot\n".utf8).write(to: root.appending(path: "stale.txt"), options: .atomic)
        let result = try await SVNTrash.recycle([byName["fixture-untracked.txt"]!, byName["fixture-ignored.tmp"]!,
            byName["stale.txt"]!, byName["untracked-directory"]!], in: root, root: root)
        defer {
            for (source, destination) in result.moved { try? FileManager.default.moveItem(at: destination, to: source) }
        }
        try Self.require(result.moved.count == 3 && result.error == nil && result.skipped.map(\.url.lastPathComponent) == ["stale.txt"],
                         "Recycle moves selected eligible items and skips an item replaced after preview")
        try Self.require(result.moved.allSatisfy { !FileManager.default.fileExists(atPath: $0.key.path)
                         && FileManager.default.fileExists(atPath: $0.value.path) }, "Selected items are present in the actual Trash")
        try Self.require(try Self.read(root, "keep.txt") == "keep local\n" && Self.read(root, "tracked.txt") == "updated baseline\n"
            && Data(contentsOf: root.appending(path: "stale.txt")) != before, "Unselected, tracked and changed items remain")
        let originalDirectory = root.appending(path: "changing-directory", directoryHint: .isDirectory)
        let child = originalDirectory.appending(path: "child.txt")
        try FileManager.default.createDirectory(at: originalDirectory, withIntermediateDirectories: false)
        try Data("before\n".utf8).write(to: child)
        let directory = try SVNTrash.preview(in: root, root: root).first { $0.url.pathComponents == originalDirectory.pathComponents }!
        try Data("after\n".utf8).write(to: child)
        let changedDirectory = try await SVNTrash.recycle([directory], in: root, root: root)
        try Self.require(changedDirectory.moved.isEmpty && changedDirectory.skipped == [directory],
                         "Changes inside a selected directory require a new preview")
        print("PASS untracked and ignored preview, protected nested working copies, selection, stale rows and recoverable Trash")
    }

    private func testSandboxTrash() async throws {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let root = support.appending(path: "MSvnRecycle-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        let bundleFixture = Bundle.main.resourceURL!.appending(path: "recycle-fixture", directoryHint: .isDirectory)
        try files.copyItem(at: bundleFixture, to: root)
        defer { try? files.removeItem(at: root) }
        let item = root.appending(path: "msvn-sandbox-trash-\(UUID().uuidString).txt")
        try Data("MSvn sandbox Trash fixture\n".utf8).write(to: item)
        let preview = try SVNTrash.preview(in: root, root: root)
        guard let row = preview.first(where: { $0.url.pathComponents == item.pathComponents }) else {
            throw Self.problem("Sandbox could not preview a file in an accessible working copy")
        }
        let result = try await SVNTrash.recycle([row], in: root, root: root)
        guard let destination = result.moved.values.first else {
            throw Self.problem("Sandbox could not move fixture to Trash: \(result.error ?? "no destination")")
        }
        if (try? files.moveItem(at: destination, to: item)) == nil {
            print("SANDBOX TRASH FIXTURE \(destination.path(percentEncoded: false))")
        }
        print("SANDBOX TRASH PASSED")

        let folder = root.appending(path: "new-for-add/nested", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "include.txt")
        try Data("Sandbox Add fixture\n".utf8).write(to: file)
        let rows = try SVNAddOperation.candidates(at: folder, recursive: true)
        guard let row = rows.first(where: { $0.path == file.path }) else {
            throw Self.problem("Sandboxed Add could not scan a deep untracked directory")
        }
        let added = SVNAddOperation.schedule([row], in: root, autoProperties: true)
        try Self.require(added.count == 3 && added.failure == nil, added.failure?.message ?? "Sandboxed Add schedules parent directories")
        print("SANDBOX ADD PASSED")
    }

    private func testWindowFrames(restarted: Bool) throws {
        guard let visible = NSScreen.screens.first?.visibleFrame else { throw Self.problem("No screen") }
        let expected = NSRect(x: visible.minX + 40, y: visible.minY + 50, width: 482, height: 325)
        func openPanel() -> NSWindow {
            let panel = SVNToolsPanel(title: localized("Available SVN Tools"), role: "geometryTest")
            panel.rememberFrame(as: "geometryTest")
            panel.makeKeyAndOrderFront(nil)
            return panel
        }
        if !restarted {
            let first = openPanel()
            first.setFrame(expected, display: true)
            let second = openPanel()
            try Self.require(second.frame == expected, "A parallel window uses the latest valid frame")
            second.setFrame(expected.offsetBy(dx: 40, dy: 25), display: true)
            second.close()
            first.close()
            let last = openPanel()
            try Self.require(last.frame == expected, "The last window closed takes precedence")
            last.setFrameOrigin(NSPoint(x: visible.minX - 150, y: visible.minY + 30))
            last.close()
        }
        let restored = openPanel()
        defer { restored.close() }
        try Self.require(restored.frame == expected, "Offscreen frames do not replace the last valid frame, including across restart")
        print("PASS window placement, last close, display bounds and persistence (restart = \(restarted))")
    }

    private func testWindows(_ fixture: URL) async throws {
        let root = fixture.appending(path: "local 状态", directoryHint: .isDirectory)
        let peer = fixture.appending(path: "peer", directoryHint: .isDirectory)
        let requests = [
            FinderSVNRequest(action: .changes, folder: root, workingCopyRoot: root),
            FinderSVNRequest(action: .cleanup, folder: root, workingCopyRoot: root),
            FinderSVNRequest(action: .trashUnversioned, folder: root, workingCopyRoot: root),
            FinderSVNRequest(action: .fileLog, folder: peer.appending(path: "renamed.txt"), workingCopyRoot: peer),
            FinderSVNRequest(action: .availableTools, folder: peer.appending(path: "renamed.txt"), workingCopyRoot: peer),
            FinderSVNRequest(action: .updateRevision, folder: root, workingCopyRoot: root)
        ]
        service.application(NSApp, open: requests.compactMap(\.link))
        let titles = Set([windowTitle("View Working Copy Changes"), windowTitle("Clean Up Working Copy"), windowTitle("Clean Up Untracked or Ignored Files"),
            windowTitle("SVN Log"), windowTitle("Available SVN Tools"), windowTitle("Update to Revision")])
        let deadline = Date().addingTimeInterval(7)
        while Date() < deadline {
            let visible = NSApp.windows.filter(\.isVisible)
            if titles.isSubset(of: Set(visible.map(\.title))),
               let log = visible.first(where: { $0.title == windowTitle("SVN Log") }),
               let trash = visible.first(where: { $0.title == windowTitle("Clean Up Untracked or Ignored Files") }),
               rowCount(in: log.contentView) > 0, rowCount(in: trash.contentView) > 0 {
                print("PASS parallel windows opened through Finder request dispatcher")
                visible.filter { titles.contains($0.title) }.forEach { $0.performClose(nil) }
                try await Task.sleep(for: .milliseconds(350))
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Self.problem("Windows missing: \(NSApp.windows.filter(\.isVisible).map(\.title))")
    }

    private func rowCount(in view: NSView?) -> Int {
        guard let view else { return 0 }
        if let table = view as? NSTableView { return table.numberOfRows }
        return view.subviews.map { rowCount(in: $0) }.max() ?? 0
    }

    nonisolated private static func read(_ folder: URL, _ file: String) throws -> String {
        try String(contentsOf: folder.appending(path: file), encoding: .utf8)
    }

    nonisolated private static func authentication(_ root: URL, account: String) -> SVNAuthentication {
        SVNAuthentication(repository: root) { _, retrying in
            retrying ? nil : SVNLogin(credentials: .init(username: "acceptance-\(account)", password: "temporary-\(account)"), remember: false)
        }
    }

    @discardableResult nonisolated private static func runSystem(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        let stdout = Pipe()
        process.standardOutput = stdout
        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try require(process.terminationStatus == 0, "Fixture command failed")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func require(_ condition: @autoclosure () throws -> Bool, _ text: String) throws {
        if try !condition() { throw problem(text) }
    }

    nonisolated private static func problem(_ text: String) -> CheckoutRequest.Failure { .init(message: text) }
}
