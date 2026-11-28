#if os(macOS)
import AppKit
import FinderSync
import Observation
import SwiftUI

@Observable final class FinderIntegration: NSObject, NSWindowDelegate {
    enum Status {
        case checking, missing, notDetected, detected

        var label: LocalizedStringResource {
            switch self {
            case .checking: "Checking Finder extension"
            case .missing: "Finder extension missing"
            case .notDetected: "Finder extension process not detected"
            case .detected: "Finder extension process detected"
            }
        }
    }

    private(set) var status: Status = .checking
    private(set) var systemReportsEnabled = false
    private(set) var lastManualCheck: Date?
    var needsAttention: Bool { status == .missing || status == .notDetected }

    @ObservationIgnored private let extensionIdentifier: String? = Bundle.main.builtInPlugInsURL
        .flatMap { Bundle(url: $0.appending(path: "MSvnFinder.appex", directoryHint: .isDirectory)) }?.bundleIdentifier
    @ObservationIgnored private var guidePanel: NSPanel?

    func refresh() {
        guard let extensionIdentifier else {
            status = .missing
            return
        }
        systemReportsEnabled = FIFinderSyncController.isExtensionEnabled
        let processes = NSRunningApplication.runningApplications(withBundleIdentifier: extensionIdentifier)
        status = processes.contains { !$0.isTerminated } ? .detected : .notDetected
    }

    func checkAgain() {
        refresh()
        lastManualCheck = .now
    }

    func openSettings() {
        FIFinderSyncController.showExtensionManagementInterface()
    }

    func showGuide() {
        refresh()
        let panel: NSPanel
        if let guidePanel {
            panel = guidePanel
        } else {
            panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable],
                            backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            guidePanel = panel
        }

        panel.title = MSvnWindowTitle.make(MSvnLocalization.text("Finder Integration"))
        let view = msvnHostingView(FinderIntegrationGuide(integration: self))
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guidePanel = nil
    }
}

private struct FinderIntegrationGuide: View {
    let integration: FinderIntegration
    @State private var isOpeningFinder = false
    @State private var couldNotOpenFinder = false
    @Environment(\.msvnLanguage) private var language

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(language.text(integration.status.label), systemImage: integration.status == .detected
                ? "checkmark.circle.fill" : "folder.badge.gearshape")
                .font(.title3.weight(.semibold))

            if integration.status == .missing {
                Text("Install a copy of MSvn that includes its Finder extension.")
            } else {
                Text(integration.systemReportsEnabled
                     ? "macOS reports that the extension is enabled."
                     : "If the extension has never been enabled, open Extension Settings and turn on MSvn Finder Checkout.")
                    .foregroundStyle(.secondary)
                Text("If the extension was quit in Activity Monitor or its menus are missing, press Option-Command-Esc, select Finder, and click Relaunch. Then check again here.")
                    .foregroundStyle(.secondary)
                Text("Open Finder and right-click an item or the background of a folder to see the SVN menu.")
                if couldNotOpenFinder {
                    Text("Could not open Finder. Open it from the Dock and check again.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Extension Settings…", action: integration.openSettings)
                    Spacer()
                    Button("Check Again", action: integration.checkAgain)
                    Button("Open Finder") {
                        Task { await openFinder() }
                    }
                    .disabled(isOpeningFinder)
                    .buttonStyle(.borderedProminent)
                }
            }

            if let checked = integration.lastManualCheck {
                HStack {
                    Text("Last checked")
                    Text(checked, format: .dateTime.hour().minute().second())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 448, alignment: .leading)
    }

    private func openFinder() async {
        isOpeningFinder = true
        couldNotOpenFinder = false
        defer { isOpeningFinder = false }
        let workspace = NSWorkspace.shared
        guard let finder = workspace.urlForApplication(withBundleIdentifier: "com.apple.finder") else {
            couldNotOpenFinder = true
            return
        }
        do {
            _ = try await workspace.openApplication(at: finder, configuration: .init())
        } catch {
            couldNotOpenFinder = true
        }
    }
}
#endif
