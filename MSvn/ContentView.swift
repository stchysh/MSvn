import SwiftUI
#if os(macOS)
import AppKit
#endif

struct ContentView: View {
    #if os(macOS)
    @Binding var workingCopy: URL?
    let service: FinderCheckoutService
    private var finderIntegration: FinderIntegration { service.finderIntegration }
    @Environment(\.msvnLanguage) private var language
    #endif

    var body: some View {
        #if os(macOS)
        Group {
            if let workingCopy {
                WorkingCopyWorkspace(folder: workingCopy, service: service)
                    .id(workingCopy)
            } else {
                ContentUnavailableView {
                    Label("Open a Working Copy", systemImage: "folder")
                } description: {
                    Text("Choose the root folder of an existing SVN working copy.")
                } actions: {
                    Button("Open Working Copy…") {
                        if let url = service.workingCopies.chooseFolder() {
                            workingCopy = url
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if finderIntegration.needsAttention {
                HStack(spacing: 10) {
                    Label("Check the Finder context menu integration.", systemImage: "folder.badge.gearshape")
                    Spacer()
                    Button("Open Guide…", action: finderIntegration.showGuide)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .toolbar {
            if let workingCopy {
                ToolbarItemGroup(placement: .primaryAction) {
                    workspaceToolbar(for: workingCopy)
                }
            }
            if !finderIntegration.needsAttention {
                ToolbarItem(placement: .primaryAction) {
                    Button("Finder Integration", systemImage: "folder.badge.gearshape", action: finderIntegration.showGuide)
                }
            }
        }
        .navigationTitle(MSvnWindowTitle.make(workingCopy?.lastPathComponent ?? language.text("Working Copy")))
        .focusedSceneValue(\.workingCopy, $workingCopy)
        .background(WindowFrameAnchor(role: "workspace"))
        #else
        Text("Hello, world!")
            .padding()
        #endif
    }

    #if os(macOS)
    @ViewBuilder private func workspaceToolbar(for folder: URL) -> some View {
        Button("Update", systemImage: "arrow.down") { service.openWorkspaceTool(.update, at: folder, in: folder) }
        Button("Commit", systemImage: "arrow.up") { service.openWorkspaceTool(.commit, at: folder, in: folder) }
        Button("SVN Log", systemImage: "clock") { service.openWorkspaceTool(.log, at: folder, in: folder) }
        Button("SVN Repository Browser", systemImage: "externaldrive") { service.openWorkspaceTool(.browse, at: folder, in: folder) }
        Menu("SVN Tools", systemImage: "ellipsis.circle") {
            Button("Add to Version Control…") { service.openWorkspaceTool(.add, at: folder, in: folder) }
            Button("Revert Local Changes…") { service.openWorkspaceTool(.revert, at: folder, in: folder) }
            Button("Directory Properties…") { service.openWorkspaceTool(.properties, at: folder, in: folder) }
            Button("Manage Ignore Rules for This Directory…") { service.openWorkspaceTool(.ignoreRules, at: folder, in: folder) }
            Button("View Available SVN Tools…") { service.openWorkspaceTool(.availableTools, at: folder, in: folder) }
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder.path(percentEncoded: false), forType: .string)
            }
        }
    }
    #endif
}

#if os(macOS)
struct WorkingCopyWorkspace: View {
    let folder: URL
    let service: FinderCheckoutService
    @State private var anchor = NSView()
    @State private var access: URL?
    @State private var model: SVNWorkingToolsModel?

    var body: some View {
        Group {
            if let model {
                SVNWorkingToolsView(model: model, openTool: { action, target in
                    service.openWorkspaceTool(action, at: target, in: folder)
                })
            } else {
                ProgressView("Reading status…")
            }
        }
        .background(WindowAnchor(view: anchor))
        .onAppear {
            access = service.workingCopies.startReadAccess(to: folder)
            model = service.workspaceModel(for: folder, window: { [weak anchor = anchor] in anchor?.window })
        }
        .onDisappear {
            access?.stopAccessingSecurityScopedResource()
            access = nil
            model = nil
        }
    }

    private struct WindowAnchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
#endif

#Preview {
    #if os(macOS)
    ContentView(workingCopy: .constant(nil), service: FinderCheckoutService())
    #else
    ContentView()
    #endif
}
