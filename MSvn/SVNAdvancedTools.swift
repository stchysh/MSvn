#if os(macOS)
import AppKit
import Observation
import SwiftUI

extension SVNChangedPath {
    nonisolated var canApplyPatch: Bool { state != MSvnPathSkipped && state != MSvnPathConflicted }
}

nonisolated struct SVNAdvancedJob: Sendable, Equatable {
    let kind: MSvnToolKind
    var source = ""
    var destination = ""
    var comment = ""
    var first = -1
    var last = -1
    var preview = false
    var selected: [String] = []

    var changesWorkingCopy: Bool {
        !preview && ![MSvnToolCreatePatch, MSvnToolCopy].contains(kind)
    }
    var needsRepository: Bool {
        [MSvnToolUpdateRevision, MSvnToolCopy, MSvnToolSwitch, MSvnToolMerge, MSvnToolLock, MSvnToolUnlock].contains(kind)
    }

    private final class Events {
        var changes: [String: SVNChangedPath] = [:]
    }

    func run(target: URL, auth: SVNAuthentication?) throws -> SVNAdvancedResult {
        let events = Events()
        let temporary = kind == MSvnToolCreatePatch
            ? FileManager.default.temporaryDirectory.appending(component: UUID().uuidString) : nil
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        let outputPath = temporary?.path(percentEncoded: false) ?? destination
        let strings = selected.map { strdup($0) }
        defer { strings.forEach { free($0) } }
        guard strings.allSatisfy({ $0 != nil }), let count = Int32(exactly: strings.count) else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("Could not read the selected paths."))
        }
        let pointers = strings.map { $0.map { UnsafePointer($0) } }
        var message = [CChar](repeating: 0, count: 2048)
        let result = target.path(percentEncoded: false).withCString { target in
            source.withCString { source in
                outputPath.withCString { destination in
                    comment.withCString { comment in
                        pointers.withUnsafeBufferPointer { paths in
                            let options = MSvnToolCommand(kind: kind, workingPath: target, source: source,
                                destination: destination, comment: comment, firstRevision: first, lastRevision: last,
                                preview: preview ? 1 : 0, selected: paths.baseAddress, selectedCount: count)
                            return MSvnExecuteTool(options, auth?.native ?? MSvnAuthentication(), { baton, rawPath, state in
                                guard let baton, let rawPath else { return }
                                let output = Unmanaged<Events>.fromOpaque(baton).takeUnretainedValue()
                                let path = String(cString: rawPath)
                                if let prior = output.changes[path], prior.state == MSvnPathSkipped || prior.state == MSvnPathConflicted { return }
                                output.changes[path] = .init(path: path, state: state, isDirectory: false)
                            }, Unmanaged.passUnretained(events).toOpaque(), &message, message.count)
                        }
                    }
                }
            }
        }
        guard result.status != MSvnOperationFailed else {
            if auth?.wasCancelled == true { throw CancellationError() }
            throw CheckoutRequest.Failure(message: SVNLocalMetadata.failure(message).message, workingCopyKind: result.failure)
        }
        if let temporary {
            let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
            guard !data.isEmpty else { throw CheckoutRequest.Failure(message: MSvnLocalization.text("The target has no changes to export.")) }
            try data.write(to: URL(filePath: destination), options: .atomic)
        }
        let warning = auth?.finishSuccessfulOperation() ?? ""
        let detail = [SVNLocalMetadata.failure(message).message, warning].filter { !$0.isEmpty }.joined(separator: "\n")
        let output = events.changes.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return .init(revision: result.revision, conflicts: result.status == MSvnOperationConflicts, detail: detail, rows: output)
    }
}

nonisolated struct SVNAdvancedResult: Sendable {
    let revision: Int
    let conflicts: Bool
    let detail: String
    let rows: [SVNChangedPath]
}

nonisolated struct SVNRepositoryLockState: Sendable {
    let owner: String
    let own: Bool

    static func read(target: URL, location: SVNRepositoryLocation, auth: SVNAuthentication) throws -> Self {
        var owner = [CChar](repeating: 0, count: 1024)
        var message = [CChar](repeating: 0, count: 2048)
        var own: Int32 = 0
        let status = MSvnReadRepositoryLock(target.path(percentEncoded: false), location.address.absoluteString,
            auth.native, &owner, owner.count, &own, &message, message.count)
        if auth.wasCancelled { throw CancellationError() }
        guard status == 0 else { throw SVNLocalMetadata.failure(message) }
        _ = auth.finishSuccessfulOperation()
        return Self(owner: String(decoding: owner.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), own: own != 0)
    }
}

@Observable final class SVNAdvancedToolModel {
    let target: URL
    let action: FinderSVNRequest.Action
    private(set) var location: SVNRepositoryLocation?
    let makeRepositoryLoader: (SVNRepositoryLocation) -> SVNRepositoryLoader
    private let runJob: (SVNAdvancedJob) async throws -> SVNAdvancedResult
    private let readLock: () async throws -> SVNRepositoryLockState
    private(set) var busy = false
    private(set) var result: SVNAdvancedResult?
    private(set) var lock: SVNRepositoryLockState?
    private(set) var local: [SVNWorkingStatus] = []
    private(set) var message: String?
    var error: String?

    init(target: URL, action: FinderSVNRequest.Action, location: SVNRepositoryLocation?,
         makeRepositoryLoader: @escaping (SVNRepositoryLocation) -> SVNRepositoryLoader,
         run: @escaping (SVNAdvancedJob) async throws -> SVNAdvancedResult,
         readLock: @escaping () async throws -> SVNRepositoryLockState) {
        self.target = target
        self.action = action
        self.location = location
        self.makeRepositoryLoader = makeRepositoryLoader
        runJob = run
        self.readLock = readLock
    }

    func refresh() async {
        _ = await perform { try await loadLocal() }
    }

    func checkLock() async {
        _ = await perform {
            lock = nil
            lock = try await readLock()
        }
    }

    @discardableResult func run(_ job: SVNAdvancedJob) async -> Bool {
        await perform {
            let response = try await runJob(job)
            result = response
            if response.conflicts {
                message = MSvnLocalization.text("Conflicts remain. Open Working Copy Changes to review them.")
            } else if response.revision >= 0 {
                message = MSvnLocalization.text("Operation complete · r\(response.revision)")
            } else {
                message = job.preview ? MSvnLocalization.text("Preview Complete") : MSvnLocalization.text("Operation Complete")
            }
            if action == .lock { lock = nil; lock = try await readLock() }
            if job.kind == MSvnToolSwitch {
                location = try await SVNWorker.runThrowing { [target] in try SVNRepositoryLocation.read(from: target) }
            }
            if job.changesWorkingCopy { try await loadLocal() }
        }
    }

    private func loadLocal() async throws {
        let directory = (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        local = try await SVNWorker.runThrowing { [target] in try SVNWorkingStatus.read(target, recursive: directory) }
    }

    private func perform(_ body: () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        error = nil
        message = nil
        busy = true
        defer { busy = false }
        do { try await body(); return true }
        catch is CancellationError {}
        catch let failure as CheckoutRequest.Failure { error = failure.displayMessage }
        catch { self.error = error.localizedDescription }
        return false
    }
}

struct SVNAdvancedToolsView: View {
    @Environment(\.msvnLanguage) private var language

    private struct RepositoryChoice: Identifiable {
        let id = UUID()
        let location: SVNRepositoryLocation
        let loader: SVNRepositoryLoader
        let chooseRevision: Bool
    }

    let model: SVNAdvancedToolModel
    let root: URL
    let settings: MSvnSettings
    let openChanges: () -> Void
    let close: () -> Void
    @State private var source = ""
    @State private var destination = ""
    @State private var comment = ""
    @State private var revision = "HEAD"
    @State private var first = ""
    @State private var last = ""
    @State private var reverse = false
    @State private var pending: SVNAdvancedJob?
    @State private var confirm = false
    @State private var reviewed: SVNAdvancedJob?
    @State private var patch: URL?
    @State private var patchSelection: Set<String> = []
    @State private var selectedResultPath: String?
    @State private var selectedLocalPath: String?
    @State private var patchText: WorkingCopyOperation.Diff?
    @State private var showPatch = false
    @State private var repositoryChoice: RepositoryChoice?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SVNMetadataPath(url: model.target)
            if let location = model.location {
                Text(location.address.absoluteString).foregroundStyle(.secondary).textSelection(.enabled)
            }
            inputs
            if model.action == .updateRevision || model.action == .switchCopy {
                let changes = model.local.filter(\.canRevert)
                if !changes.isEmpty {
                    Text("Local Changes").font(.headline)
                    List(changes, selection: $selectedLocalPath) { row in
                        Text(row.id).lineLimit(1).truncationMode(.middle).help(row.id)
                    }
                    .listStyle(.plain)
                    .svnPreviewFiles(String.self) { id in
                        guard !model.busy, let row = changes.first(where: { $0.id == id }) else { return nil }
                        return SVNFilePreview(change: .init(path: row.id, state: row.change.state,
                                                           isDirectory: row.change.isDirectory), in: root)
                    }
                    .frame(height: min(CGFloat(changes.count) * 26, 120))
                }
            }
            if let result = model.result, !result.rows.isEmpty {
                Table(result.rows, selection: $selectedResultPath) {
                    if model.action == .applyPatch && patch != nil {
                        TableColumn("Apply") { row in
                            Toggle("", isOn: Binding(get: { patchSelection.contains(row.id) }, set: { selected in
                                if selected { patchSelection.insert(row.id) } else { patchSelection.remove(row.id) }
                            }))
                            .labelsHidden()
                            .accessibilityLabel(row.path)
                            .disabled(model.busy || !row.canApplyPatch)
                        }
                        .width(54)
                    }
                    TableColumn("Path") { row in Text(row.relative(to: model.target)).lineLimit(1).help(row.path) }
                    TableColumn("Status") { row in
                        Text(model.action == .applyPatch && !row.canApplyPatch
                            ? language.text("Contains hunks that cannot be applied") : row.label(in: language))
                    }
                    .width(min: 110, ideal: 155)
                }
                .svnPreviewFiles(String.self) { id in
                    guard !model.busy, let row = result.rows.first(where: { $0.id == id }) else { return nil }
                    return SVNFilePreview(change: row, in: root)
                }
            } else {
                Spacer(minLength: 20)
            }
            if let message = model.message { Text(message).foregroundStyle(.secondary) }
            if let detail = model.result?.detail, !detail.isEmpty { Text(detail).textSelection(.enabled) }
            if let error = model.error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                if model.result?.conflicts == true || model.action == .merge && model.result != nil {
                    Button("View Working Copy Changes", action: openChanges)
                }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction).disabled(model.busy)
            }
        }
        .padding(16)
        .frame(minWidth: 660, minHeight: 380)
        .task {
            source = model.location?.address.absoluteString ?? ""
            if model.action == .lock { await model.checkLock() } else { await model.refresh() }
        }
        .onDisappear { if let patch { try? FileManager.default.removeItem(at: patch) } }
        .sheet(isPresented: $showPatch) {
            if let patchText {
                VStack(alignment: .leading, spacing: 10) {
                    Text(MSvnWindowTitle.make(language.text("Patch Diff"))).font(.headline)
                    ScrollView([.vertical, .horizontal]) {
                        Text(patchText.text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    }
                    if patchText.truncated { Text("Preview shows the first 512 KB.").foregroundStyle(.secondary) }
                    Button("Close") { showPatch = false }.keyboardShortcut(.cancelAction)
                }
                .padding(16)
                .frame(width: 760, height: 490)
            }
        }
        .sheet(item: $repositoryChoice) { choice in
            VStack(spacing: 0) {
                Text(MSvnWindowTitle.make(choice.chooseRevision ? language.text("Choose Revision") : language.text("Choose Repository Folder")))
                    .font(.headline)
                    .padding(12)
                if choice.chooseRevision {
                    SVNLogView(location: choice.location, loader: choice.loader, settings: settings, registerRefresh: { _ in },
                               chooseRevision: { id in revision = String(id); repositoryChoice = nil })
                } else {
                    SVNRepositoryBrowserView(location: choice.location, loader: choice.loader, registerRefresh: { _ in },
                        chooseDirectory: { url, version in
                            source = url.absoluteString
                            if model.action != .merge { revision = version < 0 ? "HEAD" : String(version) }
                            repositoryChoice = nil
                        })
                }
                HStack {
                    Spacer()
                    Button("Cancel") { repositoryChoice = nil }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
            }
            .frame(minWidth: 855, minHeight: 570)
            .background(WindowFrameAnchor(role: choice.chooseRevision ? "chooseRevision" : "chooseFolder"))
            .onDisappear { choice.loader.cancel() }
        }
        .alert(MSvnWindowTitle.make(language.text("Confirm SVN Operation")), isPresented: $confirm, presenting: pending) { job in
            Button("Run") { Task { await model.run(job) } }
            Button("Cancel", role: .cancel) {}
        } message: { job in
            Text(confirmation(job))
        }
    }

    @ViewBuilder private var inputs: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.action {
            case .updateRevision:
                versionField
                Button("Update…") { queue() }
            case .branch:
                repositorySource("Source URL")
                TextField("Destination URL", text: $destination)
                HStack {
                    versionField
                    Button("Choose from Log…") { chooseRepository(revision: true) }
                }
                TextField("Commit Message", text: $comment)
                Button("Create…") { queue() }
            case .switchCopy:
                repositorySource("Target Branch URL")
                versionField
                Button("Switch…") { queue() }
            case .merge:
                Toggle("Reverse committed changes", isOn: $reverse)
                if !reverse { repositorySource("Merge Source URL") }
                HStack {
                    TextField("Start Revision (inclusive)", text: $first)
                    TextField("End Revision (inclusive)", text: $last)
                }
                HStack {
                    Button("Preview Merge") {
                        guard let job = makeJob() else { return }
                        var preview = job
                        preview.preview = true
                        reviewed = nil
                        Task { if await model.run(preview) { reviewed = job } }
                    }
                    Button("Run the Previewed Merge…") {
                        guard let job = makeJob(), job == reviewed else {
                            model.error = language.text("Parameters have changed. Preview the merge again.")
                            return
                        }
                        queue(job)
                    }
                    .disabled(reviewed == nil)
                }
            case .lock:
                lockControls
            case .changelist:
                Text(model.local.first(where: { $0.id == model.target.path(percentEncoded: false) })?.changelist
                    ?? language.text("No Changelist"))
                TextField("Changelist Name", text: $comment)
                HStack {
                    Button("Save Changelist") {
                        Task { await model.run(.init(kind: MSvnToolChangelist, comment: comment)) }
                    }
                    .disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || comment.utf8.contains(0))
                    Button("Remove from Changelist") { Task { await model.run(.init(kind: MSvnToolChangelist)) } }
                }
            case .createPatch:
                Button("Save Patch…") { Task { await exportPatch() } }
            case .applyPatch:
                HStack {
                    Button("Choose and Preview Patch…") { Task { await previewPatch() } }
                    if patchText != nil { Button("View Patch Diff…") { showPatch = true } }
                    Button("Apply Selected Files…") {
                        guard let patch else { return }
                        let paths = model.result?.rows.filter { patchSelection.contains($0.id) && $0.canApplyPatch }.map(\.id) ?? []
                        if !paths.isEmpty { queue(.init(kind: MSvnToolApplyPatch, source: patch.path, selected: paths)) }
                    }
                    .disabled(patch == nil || patchSelection.isEmpty)
                }
            default:
                EmptyView()
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(model.busy)
    }

    private func repositorySource(_ label: LocalizedStringKey) -> some View {
        HStack {
            TextField(label, text: $source)
            Button("Browse Repository…") { chooseRepository(revision: false) }
        }
    }

    private func chooseRepository(revision: Bool) {
        guard var location = model.location else { return }
        if let address = repositoryURL(source), let path = location.path(for: address) {
            location = .init(root: location.root, address: address, path: path)
        }
        repositoryChoice = .init(location: location, loader: model.makeRepositoryLoader(location), chooseRevision: revision)
    }

    private var versionField: some View {
        TextField("Revision Number or HEAD", text: $revision).frame(maxWidth: 150)
    }

    @ViewBuilder private var lockControls: some View {
        if let lock = model.lock {
            Text(lock.owner.isEmpty ? language.text("Currently Unlocked") : language.text("Lock owner: \(lock.owner)"))
            if lock.owner.isEmpty {
                TextField("Lock Comment (Optional)", text: $comment)
                Button("Lock…") { if !comment.utf8.contains(0) { queue(.init(kind: MSvnToolLock, comment: comment)) } }
            } else if lock.own {
                Button("Unlock…") { queue(.init(kind: MSvnToolUnlock)) }
            }
        }
        Button("Refresh Lock Status") { Task { await model.checkLock() } }
    }

    private func makeJob() -> SVNAdvancedJob? {
        if model.action == .merge {
            let endText = last.isEmpty ? first : last
            guard let start = svnHistoryRevision(first), let end = svnHistoryRevision(endText), start >= 1, end >= start,
                  let url = repositoryURL(reverse ? model.location?.address.absoluteString ?? "" : source) else {
                model.error = language.text("Enter a URL in the same repository and a valid revision range.")
                return nil
            }
            return .init(kind: MSvnToolMerge, source: url.absoluteString, first: reverse ? end : start - 1,
                         last: reverse ? start - 1 : end)
        }
        guard let version = svnHistoryRevision(revision) else {
            model.error = language.text("Enter a valid revision number or HEAD.")
            return nil
        }
        if model.action == .updateRevision { return .init(kind: MSvnToolUpdateRevision, last: version) }
        guard let url = repositoryURL(source) else {
            model.error = language.text("Choose a valid URL in the same repository.")
            return nil
        }
        if model.action == .switchCopy {
            return .init(kind: MSvnToolSwitch, source: url.absoluteString, last: version)
        }
        guard let target = repositoryURL(destination), target != url, !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !comment.utf8.contains(0) else {
            model.error = language.text("Enter a different destination URL and a commit message.")
            return nil
        }
        return .init(kind: MSvnToolCopy, source: url.absoluteString, destination: target.absoluteString,
                     comment: comment, last: version)
    }

    private func repositoryURL(_ text: String) -> URL? {
        guard let url = CheckoutRequest.repositoryURL(from: text), model.location?.path(for: url) != nil else { return nil }
        return url
    }

    private func queue(_ job: SVNAdvancedJob? = nil) {
        guard let job = job ?? makeJob() else { return }
        pending = job
        confirm = true
    }

    private func confirmation(_ job: SVNAdvancedJob) -> String {
        let target = model.target.path(percentEncoded: false)
        switch job.kind {
        case MSvnToolCopy:
            let revision = job.last < 0 ? "HEAD" : "r\(job.last)"
            return language.text("Source URL: \(job.source)\nSource revision: \(revision)\nDestination URL: \(job.destination)")
        case MSvnToolSwitch, MSvnToolMerge:
            return language.text("Source: \(job.source)\nWorking copy: \(target)")
        case MSvnToolUpdateRevision:
            let revision = job.last < 0 ? "HEAD" : "r\(job.last)"
            return language.text("Update \(target) to \(revision)")
        case MSvnToolApplyPatch:
            return language.text("Apply the patch to \(target) (\(job.selected.count) files)")
        default:
            return target
        }
    }

    private func exportPatch() async {
        let panel = NSSavePanel()
        panel.title = MSvnWindowTitle.make(language.text("Create Patch"))
        panel.nameFieldStringValue = model.target.lastPathComponent + ".patch"
        let response = await withCheckedContinuation { continuation in panel.begin { continuation.resume(returning: $0) } }
        guard response == .OK, let url = panel.url else { return }
        _ = await model.run(.init(kind: MSvnToolCreatePatch, destination: url.path(percentEncoded: false)))
    }

    private func previewPatch() async {
        let panel = NSOpenPanel()
        panel.title = MSvnWindowTitle.make(language.text("Choose Patch"))
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let response = await withCheckedContinuation { continuation in panel.begin { continuation.resume(returning: $0) } }
        guard response == .OK, let source = panel.url else { return }
        let temporary = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        do {
            let text = try await SVNWorker.runThrowing {
                try FileManager.default.copyItem(at: source, to: temporary)
                let handle = try FileHandle(forReadingFrom: temporary)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 512 * 1024 + 1) ?? Data()
                return WorkingCopyOperation.Diff(text: String(decoding: data.prefix(512 * 1024), as: UTF8.self),
                                                truncated: data.count > 512 * 1024)
            }
            if let patch { try? FileManager.default.removeItem(at: patch) }
            patch = nil
            patchText = nil
            if await model.run(.init(kind: MSvnToolApplyPatch, source: temporary.path, preview: true)) {
                patch = temporary
                patchText = text
                patchSelection = Set(model.result?.rows.filter(\.canApplyPatch).map(\.id) ?? [])
            } else {
                try? FileManager.default.removeItem(at: temporary)
            }
        } catch {
            model.error = error.localizedDescription
            try? FileManager.default.removeItem(at: temporary)
        }
    }
}
#endif
