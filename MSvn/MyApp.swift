import SwiftUI

@main struct MyApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(FinderCheckoutService.self) private var checkoutService
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some Scene {
        #if os(macOS)
        let _ = checkoutService.openWorkspaceWindow = openWindow
        let language = checkoutService.settings.language
        WindowGroup(MSvnWindowTitle.make(language.text("Working Copy")),
                    id: FinderCheckoutService.workspaceWindowID, for: URL.self) { $workingCopy in
            MSvnLocalizedView(content: ContentView(workingCopy: $workingCopy, workingCopies: checkoutService.workingCopies,
                                                   finderIntegration: checkoutService.finderIntegration), language: language)
        }
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        .commands {
            WorkingCopyCommands(checkoutService: checkoutService)
        }
        Settings {
            MSvnSettingsView(checkoutService: checkoutService)
        }
        #else
        WindowGroup(MSvnWindowTitle.make(MSvnLocalization.text("Working Copy"))) {
            ContentView()
        }
        #endif
    }
}
