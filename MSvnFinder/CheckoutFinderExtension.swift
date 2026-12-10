import FinderSync
import OSLog

final class CheckoutFinderExtension: FIFinderSync {
    private enum ToolGroup: CaseIterable {
        case history, workingCopy, maintenance, versions, collaboration, patches, available

        init?(_ action: FinderSVNRequest.Action) {
            switch action {
            case .log, .browse, .fileLog, .historyDiff, .historySave, .blame: self = .history
            case .properties, .ignore, .ignoreRules, .changes, .add, .revert: self = .workingCopy
            case .cleanup, .trashUnversioned: self = .maintenance
            case .updateRevision, .branch, .switchCopy, .merge: self = .versions
            case .lock, .changelist: self = .collaboration
            case .createPatch, .applyPatch: self = .patches
            case .availableTools: self = .available
            case .checkout, .update, .commit: return nil
            }
        }
    }

    private let logger = Logger(subsystem: "MSvn", category: "FinderCheckout")
    private var volumeObservers: [NSObjectProtocol] = []

    override init() {
        super.init()
        updateMountedFolders()

        let notifications = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            let observer = notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.updateMountedFolders()
            }
            volumeObservers.append(observer)
        }
    }

    deinit {
        let notifications = NSWorkspace.shared.notificationCenter
        for observer in volumeObservers {
            notifications.removeObserver(observer)
        }
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let controller = FIFinderSyncController.default()
        return svnMenu(for: menuKind, target: controller.targetedURL(),
                       selection: controller.selectedItemURLs() ?? [])
    }

    func svnMenu(for menuKind: FIMenuKind, target: URL?, selection: [URL]) -> NSMenu? {
        let targetURL: URL?
        switch menuKind {
        case .contextualMenuForContainer:
            targetURL = target
        case .contextualMenuForItems:
            guard selection.count <= 1 else { return nil }
            targetURL = target ?? selection.first
        default:
            return nil
        }

        guard let targetURL, let item = SVNWorkingCopyDirectory.target(targetURL) else { return nil }
        let language = MSvnSharedLanguage.installed?.read() ?? .english
        let menu = NSMenu()
        if !item.isDirectory,
           case .insideWorkingCopy(let root) = SVNWorkingCopyDirectory.status(of: item.url.deletingLastPathComponent()) {
            guard SVNWorkingCopyDirectory.isEditableItem(item.url, in: root) else { return nil }
            addTools(for: item.url, root: root, directory: false, isContainer: false, selection: [], language: language, to: menu)
            return menu
        }
        let targetFolder = directoryForCheckout(item)
        switch SVNWorkingCopyDirectory.status(of: targetFolder) {
        case .outsideWorkingCopy:
            add(language.text("SVN Checkout Here"), request: .init(action: .checkout, folder: targetFolder), to: menu)
        case .insideWorkingCopy(let root):
            guard SVNWorkingCopyDirectory.isEditableItem(targetFolder, in: root) else { return nil }
            add(language.text("SVN Update"), request: .init(action: .update, folder: targetFolder, workingCopyRoot: root), to: menu)
            add(language.text("SVN Commit"), request: .init(action: .commit, folder: targetFolder, workingCopyRoot: root), to: menu)
            addTools(for: targetFolder, root: root, directory: true, isContainer: menuKind == .contextualMenuForContainer,
                     selection: selection, language: language, to: menu)
        case .unavailable:
            return nil
        }
        return menu
    }

    private func directoryForCheckout(_ item: (url: URL, isDirectory: Bool)) -> URL {
        if item.isDirectory { return item.url }
        let resolved = item.url.resolvingSymlinksInPath()
        // Keep directory actions for links that point to a folder.
        if (try? resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return resolved }
        return item.url.deletingLastPathComponent()
    }

    private func addTools(for target: URL, root: URL, directory: Bool, isContainer: Bool,
                          selection: [URL], language: MSvnLanguage, to menu: NSMenu) {
        var groups: [ToolGroup: [NSMenuItem]] = [:]
        func addTool(_ title: LocalizedStringResource, _ action: FinderSVNRequest.Action,
                     at item: URL? = nil, suggestedName: String? = nil) {
            let request = FinderSVNRequest(action: action, folder: item ?? target, workingCopyRoot: root, suggestedName: suggestedName)
            guard let group = ToolGroup(action), let item = menuItem(language.text(title), request: request) else { return }
            groups[group, default: []].append(item)
        }

        if directory {
            addTool("View Log (Current Directory)", .log)
            addTool("Browse Repository (Current Directory)", .browse)
            addTool("Directory Properties…", .properties)
        }
        let ignoreTarget = isContainer ? target : ignoreItemTarget(target, selection: selection) ?? target
        if isContainer || ignoreTarget.pathComponents == root.pathComponents {
            addTool("Manage Ignore Rules for This Directory…", .ignoreRules, suggestedName: selectedName(in: target, selection: selection))
        } else {
            addTool("Add or Remove Ignore Rules…", .ignore, at: ignoreTarget)
        }

        let status: SVNWorkingStatus?
        do {
            status = try SVNWorkingStatus.read(target, recursive: false).first
        } catch {
            logger.error("Could not determine local SVN status for a Finder menu: \(error.localizedDescription, privacy: .private)")
            status = nil
        }
        for tool in SVNContextTool.available(at: target, root: root, isDirectory: directory, status: status) {
            addTool(tool.title, tool.action)
        }
        if status == nil {
            addTool("View Available SVN Tools…", .availableTools)
        }

        let submenu = NSMenu()
        for group in ToolGroup.allCases {
            guard let items = groups[group], !items.isEmpty else { continue }
            if submenu.numberOfItems > 0 { submenu.addItem(.separator()) }
            items.forEach(submenu.addItem)
        }
        guard submenu.numberOfItems > 0 else { return }
        let item = NSMenuItem(title: language.text("SVN Tools"), action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }

    private func selector(for action: FinderSVNRequest.Action) -> Selector {
        switch action {
        case .checkout: #selector(checkoutHere(_:))
        case .update: #selector(updateHere(_:))
        case .commit: #selector(commitHere(_:))
        case .log: #selector(logHere(_:))
        case .browse: #selector(browseHere(_:))
        case .properties: #selector(propertiesHere(_:))
        case .ignoreRules: #selector(ignoreRulesHere(_:))
        case .ignore: #selector(ignoreItemHere(_:))
        case .availableTools: #selector(availableToolsHere(_:))
        case .changes: #selector(changesHere(_:))
        case .add: #selector(addHere(_:))
        case .revert: #selector(revertHere(_:))
        case .cleanup: #selector(cleanupHere(_:))
        case .trashUnversioned: #selector(trashUnversionedHere(_:))
        case .fileLog: #selector(fileLogHere(_:))
        case .historyDiff: #selector(historyDiffHere(_:))
        case .historySave: #selector(historySaveHere(_:))
        case .blame: #selector(blameHere(_:))
        case .updateRevision: #selector(updateRevisionHere(_:))
        case .branch: #selector(branchHere(_:))
        case .switchCopy: #selector(switchHere(_:))
        case .merge: #selector(mergeHere(_:))
        case .lock: #selector(lockHere(_:))
        case .changelist: #selector(changelistHere(_:))
        case .createPatch: #selector(createPatchHere(_:))
        case .applyPatch: #selector(applyPatchHere(_:))
        }
    }

    private func selectedName(in directory: URL, selection: [URL]) -> String? {
        guard selection.count == 1, let selected = selection.first, selected.isFileURL else { return nil }
        let folderPath = directory.pathComponents
        let item = selected.standardizedFileURL
        let parent = item.deletingLastPathComponent().resolvingSymlinksInPath()
        guard parent.pathComponents == folderPath || item.resolvingSymlinksInPath().pathComponents == folderPath else { return nil }
        return item.lastPathComponent
    }

    private func ignoreItemTarget(_ target: URL?, selection: [URL]) -> URL? {
        guard selection.count == 1, let selected = selection.first else { return target }
        guard let target else { return selected }
        // Finder can supply the containing folder as the target for a file menu.
        guard let folder = SVNWorkingCopyDirectory.target(target), folder.isDirectory,
              let file = SVNWorkingCopyDirectory.target(selected), !file.isDirectory,
              file.url.deletingLastPathComponent().pathComponents == folder.url.pathComponents else { return target }
        return file.url
    }

    private func add(_ title: String, request: FinderSVNRequest, to menu: NSMenu) {
        if let item = menuItem(title, request: request) { menu.addItem(item) }
    }

    private func menuItem(_ title: String, request: FinderSVNRequest) -> NSMenuItem? {
        guard let link = request.link else { return nil }
        let item = NSMenuItem(title: title, action: selector(for: request.action), keyEquivalent: "")
        item.target = self
        item.representedObject = link.absoluteString
        return item
    }

    private func updateMountedFolders() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                            options: .skipHiddenVolumes) ?? []
        let startupVolume = URL(filePath: "/", directoryHint: .isDirectory)
        FIFinderSyncController.default().directoryURLs = Set(volumes + [startupVolume])
    }

    @objc private func checkoutHere(_ sender: NSMenuItem?) {
        openMSvn(for: .checkout, sender: sender)
    }

    @objc private func updateHere(_ sender: NSMenuItem) {
        openMSvn(for: .update, sender: sender)
    }

    @objc private func commitHere(_ sender: NSMenuItem) {
        openMSvn(for: .commit, sender: sender)
    }

    @objc private func logHere(_ sender: NSMenuItem) {
        openMSvn(for: .log, sender: sender)
    }

    @objc private func browseHere(_ sender: NSMenuItem) {
        openMSvn(for: .browse, sender: sender)
    }

    @objc private func propertiesHere(_ sender: NSMenuItem?) {
        openMSvn(for: .properties, sender: sender)
    }

    @objc private func ignoreRulesHere(_ sender: NSMenuItem?) {
        openMSvn(for: .ignoreRules, sender: sender)
    }

    @objc private func ignoreItemHere(_ sender: NSMenuItem?) {
        openMSvn(for: .ignore, sender: sender)
    }

    @objc private func availableToolsHere(_ sender: NSMenuItem?) { openMSvn(for: .availableTools, sender: sender) }

    @objc private func changesHere(_ sender: NSMenuItem?) {
        openMSvn(for: .changes, sender: sender)
    }

    @objc private func addHere(_ sender: NSMenuItem?) {
        openMSvn(for: .add, sender: sender)
    }

    @objc private func revertHere(_ sender: NSMenuItem?) {
        openMSvn(for: .revert, sender: sender)
    }

    @objc private func cleanupHere(_ sender: NSMenuItem?) {
        openMSvn(for: .cleanup, sender: sender)
    }

    @objc private func trashUnversionedHere(_ sender: NSMenuItem?) {
        openMSvn(for: .trashUnversioned, sender: sender)
    }

    @objc private func fileLogHere(_ sender: NSMenuItem?) { openMSvn(for: .fileLog, sender: sender) }
    @objc private func historySaveHere(_ sender: NSMenuItem?) { openMSvn(for: .historySave, sender: sender) }
    @objc private func historyDiffHere(_ sender: NSMenuItem?) { openMSvn(for: .historyDiff, sender: sender) }
    @objc private func blameHere(_ sender: NSMenuItem?) { openMSvn(for: .blame, sender: sender) }
    @objc private func updateRevisionHere(_ sender: NSMenuItem?) { openMSvn(for: .updateRevision, sender: sender) }
    @objc private func branchHere(_ sender: NSMenuItem?) { openMSvn(for: .branch, sender: sender) }
    @objc private func switchHere(_ sender: NSMenuItem?) { openMSvn(for: .switchCopy, sender: sender) }
    @objc private func mergeHere(_ sender: NSMenuItem?) { openMSvn(for: .merge, sender: sender) }
    @objc private func lockHere(_ sender: NSMenuItem?) { openMSvn(for: .lock, sender: sender) }
    @objc private func changelistHere(_ sender: NSMenuItem?) { openMSvn(for: .changelist, sender: sender) }
    @objc private func createPatchHere(_ sender: NSMenuItem?) { openMSvn(for: .createPatch, sender: sender) }
    @objc private func applyPatchHere(_ sender: NSMenuItem?) { openMSvn(for: .applyPatch, sender: sender) }

    func actionLink(for action: FinderSVNRequest.Action, target: URL?, selection: [URL] = [],
                    menuItem: NSMenuItem?) -> URL? {
        let saved = (menuItem?.representedObject as? String)
            .flatMap { URL(string: $0) }
            .flatMap(FinderSVNRequest.init(link:))
        let fallback = saved?.action == action ? saved?.folder : nil
        let singleSelection = selection.count == 1 ? selection.first : nil
        switch action {
        case .checkout:
            let folder: URL
            if let fallback {
                folder = fallback
            } else {
                guard let url = target ?? singleSelection, let item = SVNWorkingCopyDirectory.target(url) else { return nil }
                folder = directoryForCheckout(item)
            }
            guard case .outsideWorkingCopy = SVNWorkingCopyDirectory.status(of: folder) else { return nil }
            return FinderSVNRequest(action: .checkout, folder: folder).link
        case .properties, .ignore, .ignoreRules, .availableTools, .changes, .add, .revert, .cleanup, .trashUnversioned,
             .fileLog, .historyDiff, .historySave, .blame,
             .updateRevision, .branch, .switchCopy, .merge, .lock, .changelist, .createPatch, .applyPatch:
            if let saved, saved.action == action, saved.workingCopyRoot != nil {
                return saved.link
            }
            // Finder can dispatch an action without preserving the original menu item.
            let candidate = action == .ignore ? ignoreItemTarget(target, selection: selection) : target ?? singleSelection
            guard let url = candidate, let item = SVNWorkingCopyDirectory.target(url),
                  action.fileHistory ? !item.isDirectory
                    : (item.isDirectory || [.ignore, .availableTools, .add, .revert, .lock, .changelist, .createPatch].contains(action)),
                  case .insideWorkingCopy(let root) = SVNWorkingCopyDirectory.status(
                    of: item.isDirectory ? item.url : item.url.deletingLastPathComponent()),
                  SVNWorkingCopyDirectory.isEditableItem(item.url, in: root) else { return nil }
            let name = action == .ignoreRules ? selectedName(in: item.url, selection: selection) : nil
            return FinderSVNRequest(action: action, folder: item.url, workingCopyRoot: root, suggestedName: name).link
        case .update, .commit, .log, .browse:
            guard let folder = (target ?? fallback)?.standardizedFileURL.resolvingSymlinksInPath(),
                  case .insideWorkingCopy(let root) = SVNWorkingCopyDirectory.status(of: folder) else { return nil }
            return FinderSVNRequest(action: action, folder: folder, workingCopyRoot: root).link
        }
    }

    private func openMSvn(for action: FinderSVNRequest.Action, sender: NSMenuItem?) {
        let controller = FIFinderSyncController.default()
        guard let link = actionLink(for: action, target: controller.targetedURL(),
                                    selection: controller.selectedItemURLs() ?? [], menuItem: sender) else {
            logger.error("Finder did not provide an eligible folder for \(action.rawValue, privacy: .public)")
            return
        }
        let application = Bundle.main.bundleURL.deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard application.pathExtension == "app" else {
            logger.error("The Finder extension could not locate its containing MSvn app")
            return
        }

        logger.notice("Opening MSvn for Finder action \(action.rawValue, privacy: .public)")
        NSWorkspace.shared.open([link], withApplicationAt: application, configuration: .init()) { [logger] _, error in
            if let error {
                logger.error("Could not open MSvn for a Finder action: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}
