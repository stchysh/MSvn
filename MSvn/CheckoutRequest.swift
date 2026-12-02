#if os(macOS)
import Foundation

nonisolated struct CheckoutDestination: Sendable {
    let target: URL
    let existingDirectory: URL

    static func folderURL(from text: String) -> URL? {
        guard text.hasPrefix("/"), !text.utf8.contains(0), !text.contains(where: \.isNewline) else { return nil }
        return URL(filePath: text, directoryHint: .isDirectory).standardizedFileURL
    }

    init(resolving url: URL) throws {
        let files = FileManager.default
        var components = url.standardizedFileURL.pathComponents
        var missing: [String] = []
        while !components.isEmpty {
            let path = NSString.path(withComponents: components)
            var isDirectory: ObjCBool = false
            if files.fileExists(atPath: path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else {
                    throw CheckoutRequest.Failure(message: MSvnLocalization.text("A file already exists at the destination. Enter a folder path."))
                }
                let directory = URL(filePath: path, directoryHint: .isDirectory).resolvingSymlinksInPath()
                existingDirectory = directory
                target = missing.reversed().reduce(directory) { parent, name in
                    parent.appending(component: name, directoryHint: .isDirectory)
                }
                return
            }
            if (try? files.destinationOfSymbolicLink(atPath: path)) != nil {
                throw CheckoutRequest.Failure(message: MSvnLocalization.text("The destination includes a symbolic link to a missing location."))
            }
            missing.append(components.removeLast())
        }
        throw CheckoutRequest.Failure(message: MSvnLocalization.text("Could not find an accessible parent folder for checkout."))
    }
}

nonisolated struct CheckoutRequest: Sendable {
    struct Failure: Error {
        let message: String
        let workingCopyKind: MSvnFailureKind

        init(message: String, workingCopyKind: MSvnFailureKind = MSvnFailureOther) {
            self.message = message
            self.workingCopyKind = workingCopyKind
        }

        var workingCopyGuidance: String? {
            switch workingCopyKind {
            case MSvnFailureWorkingCopyLocked:
                MSvnLocalization.text("The working copy has an SVN write lock. After other SVN operations finish, use SVN Tools → Clean Up Working Copy… to release a stale lock.")
            case MSvnFailureDatabaseBusy:
                MSvnLocalization.text("The local SVN database (wc.db) is busy. Wait for the current operation to finish, or quit the app using the database, and try again.")
            case MSvnFailureOutOfDate:
                MSvnLocalization.text("The working copy is out of date. Run SVN Update on the affected folder, resolve any conflicts, and try again.")
            default:
                nil
            }
        }

        var displayMessage: String { [workingCopyGuidance, message].compactMap { $0 }.joined(separator: "\n\n") }
    }

    enum Outcome: Sendable {
        case finished(revision: Int, warning: String)
        case cancelled
        case failed(String)
    }

    let source: URL
    let destination: CheckoutDestination
    let login: SVNLogin?

    init?(source: String, destination: CheckoutDestination, login: SVNLogin?) {
        guard let url = Self.repositoryURL(from: source) else { return nil }
        self.source = url
        self.destination = destination
        self.login = login
    }

    static func repositoryURL(from source: String) -> URL? {
        let address = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }

        switch scheme {
        case "http", "https", "svn":
            return url.host?.isEmpty == false ? url : nil
        case "file":
            let local = url.host?.isEmpty != false || url.host == "localhost"
            return local && url.path.hasPrefix("/") ? url : nil
        default:
            return nil
        }
    }

    func run(prompt: @escaping SVNAuthentication.Prompt) -> Outcome {
        var message = [CChar](repeating: 0, count: 2048)
        do {
            let current = try CheckoutDestination(resolving: destination.target)
            guard current.target.pathComponents == destination.target.pathComponents else {
                return .failed(MSvnLocalization.text("The checkout destination has moved. Select it again before checking out."))
            }
        } catch let failure as Failure {
            return .failed(failure.message)
        } catch {
            return .failed(error.localizedDescription)
        }
        let path = destination.target.path(percentEncoded: false)
        let authentication = SVNAuthentication(repository: source, initialLogin: login, prompt: prompt)
        let result = MSvnCheckout(source.absoluteString, path, authentication.native, &message, message.count)
        if authentication.wasCancelled { return .cancelled }
        guard result.revision >= 0 else {
            let reason = MSvnLocalization.diagnostic(message)
            return .failed(reason)
        }
        return .finished(revision: result.revision, warning: authentication.finishSuccessfulOperation())
    }
}
#endif
