#if os(macOS)
import AppKit
import SwiftUI

final class SVNToolsPanel: NSPanel, NSWindowDelegate {
    private var closed: CheckedContinuation<Void, Never>?
    var refresh: (() -> Void)?
    var isBusy: (() -> Bool)?

    private let role: String

    init(title: String, role: String) {
        self.role = role
        super.init(contentRect: NSRect(x: 0, y: 0, width: 820, height: 540),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        self.title = MSvnWindowTitle.make(title)
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = false
        delegate = self
    }

    func present(_ view: some View) async {
        contentView = msvnHostingView(view)
        await withCheckedContinuation { continuation in
            closed = continuation
            placeOperationWindow()
            rememberFrame(as: role)
            makeKeyAndOrderFront(nil)
        }
        refresh = nil
        isBusy = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { isBusy?() != true }

    func windowWillClose(_ notification: Notification) {
        closed?.resume()
        closed = nil
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !event.isARepeat,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           event.charactersIgnoringModifiers?.utf16.first == UInt16(NSF5FunctionKey),
           let refresh {
            refresh()
            return
        }
        super.sendEvent(event)
    }

    func credentials(for folder: URL, repository: URL, username: String, retrying: Bool) async -> SVNLogin? {
        let panel = WorkingCopyOperationPanel(title: title, folder: folder)
        defer { panel.close() }
        return await panel.requestCredentials(for: repository, suggestedUsername: username, retrying: retrying)
    }
}

struct SVNAvailableToolsView: View {
    let target: URL
    let tools: [SVNContextTool]
    let open: (FinderSVNRequest.Action) -> Void
    let close: () -> Void
    @Environment(\.msvnLanguage) private var language

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(target.path(percentEncoded: false))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if tools.isEmpty {
                Text("No SVN actions are available for this status.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(tools) { tool in Button(language.text(tool.title)) { open(tool.action) } }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(minWidth: 360, minHeight: 220)
    }
}
#endif
