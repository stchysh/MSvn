import Foundation

nonisolated struct FinderSVNRequest {
    enum Action: String, Sendable {
        case checkout, update, commit, log, browse, properties, ignore
        case ignoreRules = "ignore-rules"
        case changes, add, revert, cleanup
        case trashUnversioned = "trash-unversioned"
        case availableTools = "available-tools"
        case fileLog = "file-log"
        case historyDiff = "history-diff"
        case historySave = "history-save"
        case blame
        case updateRevision = "update-revision"
        case branch, switchCopy = "switch-copy", merge, lock, changelist
        case createPatch = "create-patch", applyPatch = "apply-patch"

        var fileHistory: Bool { [.fileLog, .historyDiff, .historySave, .blame].contains(self) }
    }

    let action: Action
    let folder: URL
    let workingCopyRoot: URL?
    let suggestedName: String?

    private static let scheme = "msvn-finder-checkout"

    var link: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = action.rawValue
        components.queryItems = [URLQueryItem(name: "folder", value: folder.path(percentEncoded: false))]
        if let workingCopyRoot {
            components.queryItems?.append(URLQueryItem(name: "root", value: workingCopyRoot.path(percentEncoded: false)))
        }
        if let suggestedName {
            components.queryItems?.append(URLQueryItem(name: "name", value: suggestedName))
        }
        return components.url
    }

    init(action: Action, folder: URL, workingCopyRoot: URL? = nil, suggestedName: String? = nil) {
        self.action = action
        self.folder = folder
        self.workingCopyRoot = workingCopyRoot
        self.suggestedName = action == .ignoreRules ? suggestedName.flatMap(Self.validName) : nil
    }

    init?(link: URL) {
        guard let components = URLComponents(url: link, resolvingAgainstBaseURL: false),
              components.scheme == Self.scheme, let host = components.host, let action = Action(rawValue: host),
              components.path.isEmpty, components.fragment == nil, components.user == nil,
              components.password == nil, components.port == nil,
              let items = components.queryItems,
              items.count == (action == .checkout ? 1 : 2) || (action == .ignoreRules && items.count == 3),
              items[0].name == "folder",
              let folder = Self.fileURL(at: items[0].value, hint: .inferFromPath)
        else { return nil }
        if action == .checkout {
            self.init(action: action, folder: folder)
        } else {
            guard items[1].name == "root", let root = Self.fileURL(at: items[1].value, hint: .isDirectory),
                  folder.pathComponents.starts(with: root.pathComponents) else { return nil }
            var suggestedName: String?
            if items.count == 3 {
                guard items[2].name == "name", let name = items[2].value.flatMap(Self.validName) else { return nil }
                suggestedName = name
            }
            self.init(action: action, folder: folder, workingCopyRoot: root, suggestedName: suggestedName)
        }
    }

    private static func validName(_ name: String) -> String? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.utf8.contains(0), !name.utf8.contains(10), !name.utf8.contains(13) else { return nil }
        return name
    }

    private static func fileURL(at path: String?, hint: URL.DirectoryHint) -> URL? {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return URL(filePath: path, directoryHint: hint).standardizedFileURL
    }
}
