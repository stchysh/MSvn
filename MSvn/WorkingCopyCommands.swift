#if os(macOS)
import AppKit
import SwiftUI

extension FocusedValues {
    @Entry var workingCopy: Binding<URL?>?
}

struct WorkingCopyCommands: Commands {
    private enum Title {
        static let newWindow: LocalizedStringResource = "New Window"
        static let openWorkingCopy: LocalizedStringResource = "Open Working Copy…"
        static let checkout: LocalizedStringResource = "SVN Checkout…"
        static let finder: LocalizedStringResource = "Finder Integration"
        static let finderGuide: LocalizedStringResource = "Finder Menu Guide…"
        static let authorize: LocalizedStringResource = "Authorize a Folder…"
        static let recent: LocalizedStringResource = "Open Recent"
        static let clearRecent: LocalizedStringResource = "Clear Menu"
    }

    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.workingCopy) private var workingCopy

    let checkoutService: FinderCheckoutService
    private var workingCopies: WorkingCopies { checkoutService.workingCopies }

    var body: some Commands {
        let language = checkoutService.settings.language
        let _ = connectRecentMenu()
        CommandGroup(replacing: .newItem) {
            Button(language.text(Title.newWindow)) {
                openWindow(id: FinderCheckoutService.workspaceWindowID)
            }
            .keyboardShortcut("n", modifiers: .command)

            Button(language.text(Title.openWorkingCopy)) {
                open { workingCopies.chooseFolder() }
            }
            .keyboardShortcut("o", modifiers: .command)

            Button(language.text(Title.checkout)) {
                checkoutService.beginCheckout()
            }

            Menu(language.text(Title.finder)) {
                Button(language.text(Title.finderGuide)) {
                    checkoutService.finderIntegration.showGuide()
                }
                Button(language.text(Title.authorize)) {
                    checkoutService.authorizeFinderCheckoutFolder()
                }
            }

            Menu(language.text(Title.recent)) {
                ForEach(workingCopies.recent) { entry in
                    Button {
                        open { workingCopies.reopen(entry) }
                    } label: {
                        Text(verbatim: workingCopies.menuTitle(for: entry))
                    }
                }

                Divider()

                Button(language.text(Title.clearRecent)) {
                    workingCopies.clearRecent()
                }
            }
            .disabled(workingCopies.recent.isEmpty)
        }
    }

    private static func item(_ title: LocalizedStringResource, in menu: NSMenu) -> NSMenuItem? {
        MSvnLanguage.allCases.lazy.compactMap { menu.item(withTitle: $0.text(title)) }.first
    }

    private static var fileMenu: NSMenu? {
        NSApp?.mainMenu?.items.compactMap(\.submenu)
            .first { item(Title.checkout, in: $0) != nil }
    }

    static func refreshTitles(for language: MSvnLanguage) {
        // SwiftUI can keep the existing AppKit menu items after a Settings update.
        guard let fileMenu else { return }

        for title in [Title.newWindow, Title.openWorkingCopy, Title.checkout] {
            item(title, in: fileMenu)?.title = language.text(title)
        }
        if let finder = item(Title.finder, in: fileMenu) {
            finder.title = language.text(Title.finder)
            if let submenu = finder.submenu {
                item(Title.finderGuide, in: submenu)?.title = language.text(Title.finderGuide)
                item(Title.authorize, in: submenu)?.title = language.text(Title.authorize)
            }
        }
        if let recent = item(Title.recent, in: fileMenu) {
            recent.title = language.text(Title.recent)
            if let clear = recent.submenu?.items.last,
               MSvnLanguage.allCases.contains(where: { clear.title == $0.text(Title.clearRecent) }) {
                clear.title = language.text(Title.clearRecent)
            }
        }
    }

    private func connectRecentMenu() {
        let workingCopies = workingCopies
        let settings = checkoutService.settings
        let destination = workingCopy
        let openWindow = openWindow
        workingCopies.openRecentWorkingCopy = { url in Self.show(url, in: destination, using: openWindow) }
        workingCopies.recentDidChange = { [weak workingCopies] in
            guard let workingCopies else { return }
            Self.refreshRecentMenu(workingCopies, language: settings.language)
        }
    }

    private static func refreshRecentMenu(_ workingCopies: WorkingCopies, language: MSvnLanguage) {
        guard let fileMenu, let recent = item(Title.recent, in: fileMenu), let menu = recent.submenu else { return }
        // Keep visible AppKit items in sync when the history changes from another scene.
        menu.removeAllItems()
        for entry in workingCopies.recent {
            let item = NSMenuItem(title: workingCopies.menuTitle(for: entry),
                                  action: #selector(WorkingCopies.selectRecent(_:)), keyEquivalent: "")
            item.target = workingCopies
            item.representedObject = entry.id
            menu.addItem(item)
        }
        recent.isEnabled = !workingCopies.recent.isEmpty
        if recent.isEnabled {
            menu.addItem(.separator())
            let clear = NSMenuItem(title: language.text(Title.clearRecent),
                                   action: #selector(WorkingCopies.clearRecent), keyEquivalent: "")
            clear.target = workingCopies
            menu.addItem(clear)
        }
    }

    private func open(_ selectURL: () -> URL?) {
        let destination = workingCopy
        guard let url = selectURL() else { return }
        Self.show(url, in: destination, using: openWindow)
    }

    private static func show(_ url: URL, in destination: Binding<URL?>?, using openWindow: OpenWindowAction) {
        if let destination {
            destination.wrappedValue = url
        } else {
            openWindow(value: url)
        }
    }
}

#endif
