#if os(macOS)
import AppKit
import Observation
import SwiftUI

nonisolated struct SVNCleanupOptions: Equatable, Sendable {
    var recoverStatus = true
    var fixTimestamps = true
    var includeExternals = false
    var vacuumPristines = false

    var hasAction: Bool { recoverStatus || fixTimestamps || vacuumPristines }
}

nonisolated struct SVNCleanupResult: Identifiable, Sendable {
    let target: URL
    let failure: CheckoutRequest.Failure?

    var id: URL { target }
}

nonisolated enum SVNCleanup {
    private final class ExternalPaths {
        var values: [String] = []
    }

    static func externals(in root: URL) throws -> [URL] {
        let paths = ExternalPaths()
        var message = [CChar](repeating: 0, count: 2048)
        let result = MSvnListWorkingExternals(root.path(percentEncoded: false), { baton, path in
            guard let baton, let path else { return }
            Unmanaged<ExternalPaths>.fromOpaque(baton).takeUnretainedValue().values.append(String(cString: path))
        }, Unmanaged.passUnretained(paths).toOpaque(), &message, message.count)
        guard result == 0 else { throw SVNLocalMetadata.failure(message) }
        let urls = Set(paths.values.map { URL(filePath: $0, directoryHint: .isDirectory).standardizedFileURL })
        for url in urls {
            guard url.pathComponents != root.pathComponents, SVNWorkingCopyDirectory.isEditableItem(url, in: root),
                  url.resolvingSymlinksInPath().pathComponents == url.pathComponents, SVNWorkingCopyDirectory.isRoot(url) else {
                throw CheckoutRequest.Failure(message: MSvnLocalization.text("The location of an external working copy has changed. Preview again."))
            }
        }
        return urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func run(root: URL, externals: [URL], options: SVNCleanupOptions, retryAt: URL? = nil) throws -> [SVNCleanupResult] {
        guard options.hasAction else { return [] }
        if options.includeExternals {
            guard try self.externals(in: root) == externals else {
                throw CheckoutRequest.Failure(message: MSvnLocalization.text("The list of external working copies has changed. Preview again."))
            }
        }
        let targets = [root] + (options.includeExternals ? externals : [])
        return targets.filter { retryAt == nil || $0 == retryAt }.map { target in
            let descriptor = target == root ? -1 : MSvnClaimWorkingWrite(SVNWorkingCopyDirectory.writeLockPath(in: target))
            defer { if descriptor >= 0 { close(descriptor) } }
            if descriptor == -2 {
                return .init(target: target, failure: .init(message: MSvnLocalization.text("An external working copy is being written to. Try again after the operation finishes.")))
            }
            let native = MSvnCleanupOptions(recoverStatus: options.recoverStatus || retryAt != nil ? 1 : 0,
                fixTimestamps: options.fixTimestamps ? 1 : 0, vacuumPristines: options.vacuumPristines ? 1 : 0,
                breakLocks: retryAt != nil ? 1 : 0)
            var message = [CChar](repeating: 0, count: 2048)
            let result = MSvnWorkingCleanup(target.path(percentEncoded: false), native, &message, message.count)
            let failure = result == MSvnFailureNone ? nil : CheckoutRequest.Failure(
                message: SVNLocalMetadata.failure(message).message, workingCopyKind: result)
            return .init(target: target, failure: failure)
        }
    }
}

@Observable final class SVNCleanupModel {
    let root: URL
    private let execute: (SVNCleanupOptions, [URL], URL?) async throws -> [SVNCleanupResult]
    var options = SVNCleanupOptions() {
        didSet {
            if oldValue != options { results = []; error = nil }
            if oldValue.includeExternals != options.includeExternals { externals = nil }
        }
    }
    private(set) var externals: [URL]?
    private(set) var results: [SVNCleanupResult] = []
    private(set) var error: String?
    private(set) var busy = false

    init(root: URL, execute: @escaping (SVNCleanupOptions, [URL], URL?) async throws -> [SVNCleanupResult]) {
        self.root = root
        self.execute = execute
    }

    var canRun: Bool { !busy && options.hasAction && (!options.includeExternals || externals != nil) }

    func previewExternals() async {
        guard options.includeExternals, !busy else { return }
        busy = true
        defer { busy = false }
        externals = nil
        results = []
        error = nil
        do {
            externals = try await SVNWorker.runThrowing { [root] in try SVNCleanup.externals(in: root) }
        } catch {
            show(error)
        }
    }

    func run(retryAt: URL? = nil) async {
        guard canRun else { return }
        if let retryAt {
            guard results.contains(where: { $0.target == retryAt && $0.failure?.workingCopyKind == MSvnFailureWorkingCopyLocked }) else { return }
        } else {
            results = []
        }
        error = nil
        busy = true
        defer { busy = false }
        do {
            let completed = try await execute(options, externals ?? [], retryAt)
            if let retryAt { results.removeAll { $0.target == retryAt } }
            results.append(contentsOf: completed)
            for result in completed where result.failure == nil {
                NotificationCenter.default.post(name: .svnWorkingCopyChanged, object: result.target)
            }
        } catch {
            show(error)
        }
    }

    private func show(_ error: Error) {
        if error is CancellationError { return }
        self.error = (error as? CheckoutRequest.Failure)?.displayMessage ?? error.localizedDescription
    }
}

struct SVNCleanupView: View {
    @Environment(\.msvnLanguage) private var language

    @Bindable var model: SVNCleanupModel
    let close: () -> Void
    @State private var unlockTarget: URL?
    @State private var confirmUnlock = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SVNMetadataPath(url: model.root)
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Clean up working-copy status", isOn: $model.options.recoverStatus)
                Toggle("Fix timestamps", isOn: $model.options.fixTimestamps)
                Toggle("Include externals", isOn: $model.options.includeExternals)
                Toggle("Vacuum pristine copies", isOn: $model.options.vacuumPristines)
                    .help("Remove unreferenced pristine files in .svn")
            }
            .disabled(model.busy)
            if model.options.includeExternals { externalScope }
            if !model.results.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.results) { result in resultRow(result) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Spacer(minLength: 0)
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction).disabled(model.busy)
                Button("Clean Up") { Task { await model.run() } }.keyboardShortcut(.defaultAction).disabled(!model.canRun)
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 285)
        .task(id: model.options.includeExternals) { await model.previewExternals() }
        .alert(MSvnWindowTitle.make(language.text("Break Stale Write Locks")), isPresented: $confirmUnlock, presenting: unlockTarget) { target in
            Button("Break Write Locks and Retry") { Task { await model.run(retryAt: target) } }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Make sure all SVN clients have finished operating on this working copy.\n\(target.path(percentEncoded: false))")
        }
    }

    private var externalScope: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("External Working Copies").font(.headline)
                Spacer()
                Button("Preview Again") { Task { await model.previewExternals() } }.disabled(model.busy)
            }
            if let paths = model.externals {
                if paths.isEmpty {
                    Text("No Checked-Out Externals").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(paths, id: \.self) { Text($0.path(percentEncoded: false)).textSelection(.enabled) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 96)
                }
            } else if model.busy {
                Text("Reading externals…").foregroundStyle(.secondary)
            }
        }
    }

    private func resultRow(_ result: SVNCleanupResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(result.target.path(percentEncoded: false),
                  systemImage: result.failure == nil ? "checkmark.circle" : "exclamationmark.circle")
                .textSelection(.enabled)
            if let failure = result.failure {
                Text(failure.displayMessage).foregroundStyle(.red).textSelection(.enabled)
                if failure.workingCopyKind == MSvnFailureWorkingCopyLocked {
                    Button("Break Stale Write Locks and Retry…") {
                        unlockTarget = result.target
                        confirmUnlock = true
                    }
                    .disabled(model.busy)
                }
            } else {
                Text("Cleanup Complete").foregroundStyle(.secondary)
            }
        }
    }
}

extension Notification.Name {
    static let svnWorkingCopyChanged = Notification.Name("MSvnWorkingCopyChanged")
}
#endif
