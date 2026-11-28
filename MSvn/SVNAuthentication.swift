#if os(macOS)
import Foundation

nonisolated struct SVNCredentials: Codable, Equatable, Sendable {
    let username: String
    let password: String

    var canSubmit: Bool {
        !username.isEmpty && !username.utf8.contains(0) && !password.utf8.contains(0)
    }
}

nonisolated struct SVNLogin: Sendable {
    let credentials: SVNCredentials
    let remember: Bool
}

// One session per native operation. Subversion drives the credential retries before the operation continues.
nonisolated final class SVNAuthentication {
    typealias Prompt = @MainActor @Sendable (_ suggestedUsername: String, _ retrying: Bool) async -> SVNLogin?

    private final class PromptReply: @unchecked Sendable {
        private let ready = DispatchSemaphore(value: 0)
        private var login: SVNLogin?

        func finish(_ login: SVNLogin?) {
            self.login = login
            ready.signal()
        }

        func wait() -> SVNLogin? {
            ready.wait()
            return login
        }
    }

    final class Session: @unchecked Sendable {
        private let lock = NSLock()
        private var verified: [String: (SVNCredentials, fromKeychain: Bool)] = [:]

        func login(for realm: String) -> (SVNCredentials, fromKeychain: Bool)? {
            lock.withLock { verified[realm] }
        }

        func record(_ credentials: SVNCredentials, fromKeychain: Bool, for realm: String) {
            lock.withLock { verified[realm] = (credentials, fromKeychain) }
        }

        func remove(_ realm: String) {
            lock.withLock { verified[realm] = nil }
        }
    }

    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int

        init?(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased(), !host.isEmpty,
                  url.user == nil, url.password == nil else { return nil }
            let defaultPort: Int
            switch scheme {
            case "https": defaultPort = 443
            case "http": defaultPort = 80
            case "svn": defaultPort = 3690
            default: return nil
            }
            self.scheme = scheme
            self.host = host
            port = url.port ?? defaultPort
        }
    }

    private struct Attempt {
        let login: SVNLogin
        let fromKeychain: Bool
    }

    private let origin: Origin?
    private let prompt: Prompt
    private let session: Session?
    private let store = SVNKeychain()
    private var initialLogin: SVNLogin?
    private var attempts: [String: Attempt] = [:]
    private var rejectedSavedLogins: [String: SVNCredentials] = [:]
    private(set) var wasCancelled = false

    init(repository: URL, initialLogin: SVNLogin? = nil, session: Session? = nil, prompt: @escaping Prompt) {
        origin = Origin(repository)
        self.initialLogin = initialLogin
        self.session = session
        self.prompt = prompt
    }

    var native: MSvnAuthentication {
        MSvnAuthentication(provide: { baton, rawRealm, username, password in
            guard let baton, let rawRealm, let username, let password,
                  let realm = String(validatingCString: rawRealm) else { return 0 }
            let session = Unmanaged<SVNAuthentication>.fromOpaque(baton).takeUnretainedValue()
            guard let credentials = session.credentials(for: realm) else { return session.wasCancelled ? -1 : 0 }
            username.pointee = strdup(credentials.username)
            password.pointee = strdup(credentials.password)
            return username.pointee != nil && password.pointee != nil ? 1 : 0
        }, baton: Unmanaged.passUnretained(self).toOpaque())
    }

    private func credentials(for realm: String) -> SVNCredentials? {
        guard let origin, realm.first == "<", let end = realm.firstIndex(of: ">"),
              let server = URL(string: String(realm[realm.index(after: realm.startIndex)..<end])),
              Origin(server) == origin else { return nil }

        let prior = attempts[realm]
        if let prior, prior.fromKeychain { rejectedSavedLogins[realm] = prior.login.credentials }
        if prior != nil { session?.remove(realm) }
        if prior == nil {
            if let login = initialLogin {
                initialLogin = nil
                attempts[realm] = .init(login: login, fromKeychain: false)
                return login.credentials
            }
            if let (credentials, fromKeychain) = session?.login(for: realm) {
                attempts[realm] = .init(login: .init(credentials: credentials, remember: false), fromKeychain: fromKeychain)
                return credentials
            }
            if let saved = store.load(for: realm), saved.canSubmit {
                attempts[realm] = .init(login: .init(credentials: saved, remember: false), fromKeychain: true)
                return saved
            }
        }

        let prompt = prompt
        let username = prior?.login.credentials.username ?? ""
        let retrying = prior != nil
        // Subversion waits for this callback on the worker queue. The login window can yield on the main actor.
        let reply = PromptReply()
        Task { reply.finish(await prompt(username, retrying)) }
        guard let login = reply.wait() else {
            wasCancelled = true
            return nil
        }
        attempts[realm] = .init(login: login, fromKeychain: false)
        return login.credentials
    }

    func finishSuccessfulOperation() -> String {
        var saved = true
        for (realm, attempt) in attempts {
            var persisted = attempt.fromKeychain
            if !attempt.fromKeychain {
                if attempt.login.remember {
                    persisted = store.save(attempt.login.credentials, for: realm)
                    if !persisted { saved = false }
                } else if let rejected = rejectedSavedLogins[realm] {
                    store.remove(realm, matching: rejected)
                }
            }
            session?.record(attempt.login.credentials, fromKeychain: persisted, for: realm)
        }
        return saved ? "" : MSvnLocalization.text("The operation completed, but Keychain could not save the credentials.")
    }
}

nonisolated enum SVNWorker {
    static func run<Value: Sendable>(language: MSvnLanguage = MSvnLocalization.language,
                                     _ work: @escaping @Sendable () -> Value) async -> Value {
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: MSvnLocalization.$operationLanguage.withValue(language, operation: work))
            }
        }
    }

    static func runThrowing<Value: Sendable>(language: MSvnLanguage = MSvnLocalization.language,
                                             _ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await run(language: language) { Result(catching: work) }.get()
    }
}
#endif
