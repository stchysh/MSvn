#if os(macOS)
import AppKit
import Observation
import SwiftUI

@Observable final class SVNRepositoryLoader {
    private let reader: SVNRepositoryReader
    private let repositoryAccess: (() async throws -> URL?)?
    private var pending: Task<Void, Never>?
    var isBusy: Bool { pending != nil }
    var error: String?
    private(set) var warning: String?

    init(reader: SVNRepositoryReader, repositoryAccess: (() async throws -> URL?)? = nil) {
        self.reader = reader
        self.repositoryAccess = repositoryAccess
    }

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        error = nil
        warning = nil
        pending = Task {
            defer { pending = nil }
            do {
                try await operation()
            } catch is CancellationError {
                // Closing the window cancels its outstanding repository read.
            } catch let failure as CheckoutRequest.Failure {
                error = failure.message
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func request<Value: Sendable>(_ work: @escaping @Sendable (SVNRepositoryReader) throws -> SVNRepositoryReader.Response<Value>)
        async throws -> Value {
        let access = try await repositoryAccess?()
        defer { access?.stopAccessingSecurityScopedResource() }
        let response = try await SVNWorker.runThrowing { [reader] in try work(reader) }
        if !response.warning.isEmpty { warning = response.warning }
        return response.value
    }

    func cancel() { reader.cancel() }
    func waitForRead() async { await pending?.value }
}

final class SVNRepositoryPanel: NSPanel, NSWindowDelegate {
    private var closed: CheckedContinuation<Void, Never>?
    private var loader: SVNRepositoryLoader?
    private var refresh: (() -> Void)?
    private let role: String
    private var loginPanel: WorkingCopyOperationPanel?

    init(folder: URL, location: SVNRepositoryLocation, settings: MSvnSettings, showLog: Bool,
         fileAction: FinderSVNRequest.Action? = nil) {
        role = showLog ? "log" : (fileAction ?? .browse).rawValue
        super.init(contentRect: NSRect(x: 0, y: 0, width: 980, height: 650),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        switch fileAction {
        case .historyDiff: title = MSvnWindowTitle.make(MSvnLocalization.text("Compare Historical Revisions"))
        case .historySave: title = MSvnWindowTitle.make(MSvnLocalization.text("Save Historical File"))
        case .blame: title = MSvnWindowTitle.make(MSvnLocalization.text("Blame"))
        default: title = MSvnWindowTitle.make(showLog ? MSvnLocalization.text("SVN Log") : MSvnLocalization.text("SVN Repository Browser"))
        }
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = false
        delegate = self
        let reader = SVNRepositoryReader(location: location) { [weak self] username, retrying in
            guard let self, isVisible else { return nil }
            let panel = WorkingCopyOperationPanel(title: self.title, folder: folder)
            loginPanel = panel
            defer {
                panel.close()
                loginPanel = nil
            }
            return await panel.requestCredentials(for: location.root, suggestedUsername: username, retrying: retrying)
        }
        let loader = SVNRepositoryLoader(reader: reader)
        self.loader = loader
        let registerRefresh: (@escaping () -> Void) -> Void = { [weak self] in self?.refresh = $0 }
        if showLog {
            contentView = msvnHostingView(SVNLogView(location: location, loader: loader, settings: settings,
                registerRefresh: registerRefresh, singleFile: fileAction == .fileLog))
        } else if let fileAction {
            contentView = msvnHostingView(SVNFileHistoryView(location: location, action: fileAction, loader: loader,
                close: { [weak self] in self?.performClose(nil) }))
        } else {
            contentView = msvnHostingView(SVNRepositoryBrowserView(location: location, loader: loader, registerRefresh: registerRefresh))
        }
    }

    func present() async {
        await withCheckedContinuation { continuation in
            closed = continuation
            placeOperationWindow()
            rememberFrame(as: role)
            makeKeyAndOrderFront(nil)
        }
        await loader?.waitForRead()
        loader = nil
    }

    func windowWillClose(_ notification: Notification) {
        loader?.cancel()
        loginPanel?.performClose(nil)
        refresh = nil
        closed?.resume()
        closed = nil
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !event.isARepeat,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if event.charactersIgnoringModifiers?.utf16.first == UInt16(NSF5FunctionKey) {
                refresh?()
                return
            }
            if event.keyCode == 53, (firstResponder as? NSTextView)?.isFieldEditor != true {
                performClose(nil)
                return
            }
        }
        super.sendEvent(event)
    }
}

struct SVNRepositoryReadStatus: View {
    let loader: SVNRepositoryLoader

    var body: some View {
        if let error = loader.error {
            Label(error, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
        if let warning = loader.warning {
            Label(warning, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}

struct SVNRepositoryDate: View {
    @Environment(\.locale) private var locale
    let date: Date?

    var body: some View {
        if let date {
            Text(date, format: .dateTime.year().month().day().hour().minute().locale(locale))
                .lineLimit(1)
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }
}
#endif
