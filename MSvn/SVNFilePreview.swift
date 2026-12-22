#if os(macOS)
import AppKit
import Foundation
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

nonisolated final class SVNPreviewFile: Sendable {
    let url: URL
    private let temporaryDirectory: URL?

    init(url: URL) {
        self.url = url
        temporaryDirectory = nil
    }

    init(temporaryName name: String) throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let filename = name.isEmpty || name == "." || name == ".." || name.contains("/") ? "SVN" : name
        url = directory.appending(component: filename, directoryHint: .notDirectory)
        temporaryDirectory = directory
    }

    deinit {
        if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
    }
}

nonisolated struct SVNFilePreview: Identifiable, Sendable {
    enum Content: Sendable {
        case text(String)
        case quickLook(SVNPreviewFile)
    }

    private enum Source: Sendable {
        case workingFile(URL, root: URL, base: Bool)
        case repositoryFile(SVNPreviewFile)
    }

    let detail: String
    private let source: Source
    var id: String { detail }

    init?(change: SVNChangedPath, in root: URL) {
        guard !change.isDirectory, change.path.hasPrefix("/") else { return nil }
        let url = URL(filePath: change.path)
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
           values.isDirectory == true, values.isSymbolicLink != true { return nil }
        self.init(url: url, in: root, base: change.state == MSvnPathMissing || change.state == MSvnPathDeleted)
    }

    init(url: URL, in root: URL, base: Bool = false) {
        detail = base ? MSvnLocalization.text("\(url.path(percentEncoded: false)) · SVN base revision")
            : url.path(percentEncoded: false)
        source = .workingFile(url, root: root, base: base)
    }

    init(file: SVNPreviewFile, detail: String) {
        self.detail = detail
        source = .repositoryFile(file)
    }

    func load() throws -> Content {
        switch source {
        case .repositoryFile(let file):
            return try Self.read(file)
        case .workingFile(let url, let root, let base):
            let path = url.standardizedFileURL
            let parent = path.deletingLastPathComponent().resolvingSymlinksInPath()
            guard SVNWorkingCopyDirectory.isEditableItem(path, in: root.standardizedFileURL),
                  SVNWorkingCopyDirectory.isEditableItem(parent, in: root.resolvingSymlinksInPath()) else {
                throw Self.failure(MSvnLocalization.text("The file is outside the current working copy."))
            }
            if base {
                let file = try SVNPreviewFile(temporaryName: path.lastPathComponent)
                var message = [CChar](repeating: 0, count: 2048)
                let result = MSvnDownloadBaseFile(path.path(percentEncoded: false), file.url.path(percentEncoded: false),
                                                  &message, message.count)
                guard result == 0 else { throw Self.failure(SVNLocalMetadata.failure(message).message) }
                return try Self.read(file)
            }
            let values = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                let destination = try FileManager.default.destinationOfSymbolicLink(atPath: path.path(percentEncoded: false))
                return .text(MSvnLocalization.text("Symbolic link → \(destination)"))
            }
            guard values.isRegularFile == true else {
                throw Self.failure(MSvnLocalization.text("Could not preview this item. Check whether the file is still in place."))
            }
            return try Self.read(SVNPreviewFile(url: parent.appending(component: path.lastPathComponent)))
        }
    }

    private static func read(_ file: SVNPreviewFile) throws -> Content {
        // macOS assigns MPEG transport stream types to these TypeScript extensions.
        let tryTextFirst = ["ts", "mts"].contains(file.url.pathExtension.lowercased())
        if let type = try? file.url.resourceValues(forKeys: [.contentTypeKey]).contentType,
           type.conforms(to: .image) || type.conforms(to: .pdf)
            || (type.conforms(to: .audiovisualContent) && !tryTextFirst) {
            return .quickLook(file)
        }
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        let limit = SVNMergeDocument.sizeLimit
        let bytes = try handle.read(upToCount: limit + 1) ?? Data()
        if bytes.count <= limit, let text = try? SVNMergeDocument.TextFile(bytes) {
            return .text(text.text)
        }
        return .quickLook(file)
    }

    private static func failure(_ message: String) -> SVNWorkingStatus.Failure {
        .init(detail: message)
    }
}

private struct SVNFilePreviewView: View {
    let preview: SVNFilePreview
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(preview.detail).lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary)
                .textSelection(.enabled)
            SVNFilePreviewContent(preview: preview)
            HStack {
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(minWidth: 360, minHeight: 250)
    }
}

private final class SVNFilePreviewWindow: NSWindow, NSWindowDelegate {
    private(set) var previewID: SVNFilePreview.ID?
    var onClose: (() -> Void)?

    init(owner: NSWindow) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        title = MSvnWindowTitle.make(MSvnLocalization.text("File Preview"))
        isReleasedWhenClosed = false
        isMovable = true
        contentMinSize = NSSize(width: 360, height: 250)
        delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(ownerWillClose),
                                               name: NSWindow.willCloseNotification, object: owner)
    }

    func show(_ file: SVNFilePreview) {
        let firstPresentation = previewID == nil
        previewID = file.id
        let view = msvnHostingView(SVNFilePreviewView(preview: file, close: { [weak self] in self?.performClose(nil) }))
        view.sizingOptions = [.minSize]
        contentView = view
        if firstPresentation {
            placeOperationWindow()
            rememberFrame(as: "filePreview")
        }
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if !event.isARepeat { performClose(nil) }
            return
        }
        super.sendEvent(event)
    }

    @objc private func ownerWillClose(_ notification: Notification) { close() }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        contentView = nil
        let finish = onClose
        onClose = nil
        finish?()
    }
}

private struct SVNFilePreviewPresenter: NSViewRepresentable {
    @Binding var preview: SVNFilePreview?

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.show($preview)
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) {
        anchor.previewWindow?.close()
    }

    final class Anchor: NSView {
        private(set) var previewWindow: SVNFilePreviewWindow?

        func show(_ selection: Binding<SVNFilePreview?>) {
            guard let file = selection.wrappedValue, let owner = window, owner.isVisible,
                  file.id != previewWindow?.previewID else { return }
            let previewWindow = previewWindow ?? SVNFilePreviewWindow(owner: owner)
            self.previewWindow = previewWindow
            let id = file.id
            previewWindow.onClose = { [weak self] in
                self?.previewWindow = nil
                // Dismantling the source view can also close its preview.
                Task { @MainActor in
                    if selection.wrappedValue?.id == id { selection.wrappedValue = nil }
                }
            }
            previewWindow.show(file)
        }
    }
}

struct SVNFilePreviewContent: View {
    let preview: SVNFilePreview
    @State private var content: SVNFilePreview.Content?
    @State private var error: String?

    var body: some View {
        Group {
            switch content {
            case .text(let text):
                if text.isEmpty {
                    ContentUnavailableView("Empty File", systemImage: "doc")
                } else {
                    ScrollView([.vertical, .horizontal]) {
                        Text(text).font(.system(.body, design: .monospaced))
                            .fixedSize(horizontal: true, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                }
            case .quickLook(let file):
                SVNQuickLookView(file: file)
            case nil:
                if let error {
                    ContentUnavailableView("Could Not Preview File", systemImage: "doc.text.magnifyingglass",
                                           description: Text(error))
                } else {
                    ProgressView("Reading file…")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: preview.id) {
            content = nil
            error = nil
            let preview = preview
            do {
                let loaded = try await SVNWorker.runThrowing { try preview.load() }
                if !Task.isCancelled { content = loaded }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct SVNQuickLookView: NSViewRepresentable {
    @Environment(\.msvnLanguage) private var language

    let file: SVNPreviewFile

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            return NSTextField(wrappingLabelWithString: language.text("Quick Look is temporarily unavailable."))
        }
        view.shouldCloseWithWindow = false
        view.previewItem = file.url as NSURL
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { }

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? QLPreviewView)?.close()
    }
}

extension View {
    func svnFilePreview(_ preview: Binding<SVNFilePreview?>) -> some View {
        background(SVNFilePreviewPresenter(preview: preview).allowsHitTesting(false))
    }

    func svnPreviewFiles<ID: Hashable>(_ idType: ID.Type, file: @escaping (ID) -> SVNFilePreview?) -> some View {
        modifier(SVNFileListPreview(file: file))
    }
}

private struct SVNFileListPreview<ID: Hashable>: ViewModifier {
    let file: (ID) -> SVNFilePreview?
    @State private var preview: SVNFilePreview?

    func body(content: Content) -> some View {
        content.contextMenu(forSelectionType: ID.self) { ids in
            if ids.count == 1, let id = ids.first, let item = file(id) {
                Button("View File Contents") { preview = item }
            }
        } primaryAction: { ids in
            if ids.count == 1, let id = ids.first, let item = file(id) { preview = item }
        }
        .svnFilePreview($preview)
    }
}
#endif
