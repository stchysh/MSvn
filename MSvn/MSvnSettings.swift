#if os(macOS)
import AppKit
import Observation
import SwiftUI

@Observable final class MSvnSettings {
    enum LogPageSize: Int, CaseIterable, Sendable {
        case twentyFive = 25
        case fifty = 50
        case hundred = 100
        case twoHundred = 200
        case fiveHundred = 500
    }

    enum Appearance: String, CaseIterable {
        case system, light, dark

        var label: LocalizedStringResource {
            switch self {
            case .system: "System"
            case .light: "Light"
            case .dark: "Dark"
            }
        }

        var appAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    private enum Key {
        static let appearance = "appAppearance"
        static let restoreWorkingCopy = "restoreWorkingCopyAtLaunch"
        static let fillCheckoutFromClipboard = "fillCheckoutFromClipboard"
        static let showUnversionedAtCommit = "showUnversionedAtCommit"
        static let logPageSize = "logPageSize"
    }

    private let defaults: UserDefaults
    private let sharedLanguage: MSvnSharedLanguage?
    private(set) var finderLanguageSaved = true

    var language: MSvnLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: MSvnLanguage.preferenceKey)
            saveFinderLanguage()
            WorkingCopyCommands.refreshTitles(for: language)
        }
    }

    var appearance: Appearance {
        didSet {
            defaults.set(appearance.rawValue, forKey: Key.appearance)
            applyAppearance()
        }
    }

    var restoreWorkingCopy: Bool {
        didSet { defaults.set(restoreWorkingCopy, forKey: Key.restoreWorkingCopy) }
    }

    var fillCheckoutFromClipboard: Bool {
        didSet { defaults.set(fillCheckoutFromClipboard, forKey: Key.fillCheckoutFromClipboard) }
    }

    var showUnversionedAtCommit: Bool {
        didSet { defaults.set(showUnversionedAtCommit, forKey: Key.showUnversionedAtCommit) }
    }

    var logPageSize: LogPageSize {
        didSet { defaults.set(logPageSize.rawValue, forKey: Key.logPageSize) }
    }

    init(defaults: UserDefaults = .standard, sharedLanguage: MSvnSharedLanguage? = MSvnSharedLanguage.installed) {
        self.defaults = defaults
        self.sharedLanguage = sharedLanguage
        defaults.register(defaults: [Key.fillCheckoutFromClipboard: true, Key.showUnversionedAtCommit: true])
        language = MSvnLanguage(preference: defaults.string(forKey: MSvnLanguage.preferenceKey))
        appearance = defaults.string(forKey: Key.appearance).flatMap(Appearance.init(rawValue:)) ?? .system
        restoreWorkingCopy = defaults.bool(forKey: Key.restoreWorkingCopy)
        fillCheckoutFromClipboard = defaults.bool(forKey: Key.fillCheckoutFromClipboard)
        showUnversionedAtCommit = defaults.bool(forKey: Key.showUnversionedAtCommit)
        logPageSize = LogPageSize(rawValue: defaults.integer(forKey: Key.logPageSize)) ?? .hundred
    }

    func applyAppearance() {
        NSApp.appearance = appearance.appAppearance
    }

    func saveFinderLanguage() {
        finderLanguageSaved = sharedLanguage?.write(language) == true
    }
}

struct MSvnSettingsView: View {
    let checkoutService: FinderCheckoutService

    var body: some View {
        @Bindable var settings = checkoutService.settings
        let finder = checkoutService.finderIntegration
        TabView {
            Tab("General", systemImage: "gear") {
                Form {
                    Picker("Language", selection: $settings.language) {
                        Text(verbatim: "English").tag(MSvnLanguage.english)
                        Text(verbatim: "简体中文").tag(MSvnLanguage.simplifiedChinese)
                    }
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(MSvnSettings.Appearance.allCases, id: \.self) { option in
                            Text(settings.language.text(option.label)).tag(option)
                        }
                    }
                    Toggle("Reopen the last working copy at startup", isOn: $settings.restoreWorkingCopy)
                }
                .formStyle(.grouped)
            }
            Tab("SVN", systemImage: "arrow.triangle.branch") {
                Form {
                    Toggle("Fill checkout URL from the clipboard", isOn: $settings.fillCheckoutFromClipboard)
                    Toggle("Show unversioned items when opening Commit", isOn: $settings.showUnversionedAtCommit)
                    Picker("Log entries per page", selection: $settings.logPageSize) {
                        ForEach(MSvnSettings.LogPageSize.allCases, id: \.self) { size in
                            Text(size.rawValue, format: .number).tag(size)
                        }
                    }
                    .help("Applies the next time a log page is loaded.")
                }
                .formStyle(.grouped)
            }
            Tab("History", systemImage: "clock.arrow.circlepath") {
                MSvnHistorySettingsView(checkoutService: checkoutService, language: settings.language)
            }
            Tab("Finder Integration", systemImage: "folder.badge.gearshape") {
                Form {
                    LabeledContent("Extension Status") {
                        Text(settings.language.text(finder.status.label))
                    }
                    if !settings.finderLanguageSaved {
                        Text("Could not save the Finder menu language. Check again to retry.")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Check Again") {
                            settings.saveFinderLanguage()
                            finder.checkAgain()
                        }
                        Button("Open Guide…", action: finder.showGuide)
                    }
                    if let checked = finder.lastManualCheck {
                        LabeledContent("Last checked") {
                            Text(checked, format: .dateTime.hour().minute().second().locale(settings.language.locale))
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
            }
        }
        .frame(width: 510, height: 280)
        .background(SettingsWindowTitle(title: MSvnWindowTitle.make(settings.language.text("Settings"))))
        .environment(\.locale, settings.language.locale)
        .task { finder.refresh() }
    }
}

private struct MSvnHistorySettingsView: View {
    private enum HistoryKind: CaseIterable {
        case workingCopies, checkoutURLs, commitMessages

        var title: LocalizedStringResource {
            switch self {
            case .workingCopies: "Recent Working Copies"
            case .checkoutURLs: "Recent Checkout URLs"
            case .commitMessages: "Recent Commit Messages"
            }
        }

        var confirmation: LocalizedStringResource {
            switch self {
            case .workingCopies: "Clear the list of recently opened working copies?"
            case .checkoutURLs: "Clear the saved checkout URL list?"
            case .commitMessages: "Clear saved commit messages for all repositories?"
            }
        }
    }

    let checkoutService: FinderCheckoutService
    let language: MSvnLanguage
    @State private var pendingClear: HistoryKind?
    @State private var confirming = false

    var body: some View {
        Form {
            ForEach(HistoryKind.allCases, id: \.self) { kind in
                let count = count(for: kind)
                let title = language.text(kind.title)
                LabeledContent(title) {
                    HStack(spacing: 12) {
                        Text("\(count) items")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Clear…") {
                            pendingClear = kind
                            confirming = true
                        }
                        .accessibilityLabel(language.text("Clear \(title)"))
                        .disabled(count == 0)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .alert(MSvnWindowTitle.make(language.text("Clear History")), isPresented: $confirming, presenting: pendingClear) { kind in
            Button("Clear", role: .destructive) { clear(kind) }
            Button("Cancel", role: .cancel) {}
        } message: { kind in
            Text(language.text(kind.confirmation))
        }
    }

    private func count(for kind: HistoryKind) -> Int {
        switch kind {
        case .workingCopies: checkoutService.workingCopies.recent.count
        case .checkoutURLs: checkoutService.repositoryHistory.addresses.count
        case .commitMessages: checkoutService.commitHistory.count
        }
    }

    private func clear(_ kind: HistoryKind) {
        switch kind {
        case .workingCopies: checkoutService.workingCopies.clearRecent()
        case .checkoutURLs: checkoutService.repositoryHistory.clear()
        case .commitMessages: checkoutService.commitHistory.clear()
        }
    }
}

private struct SettingsWindowTitle: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.title = title }

    final class Anchor: NSView {
        private var titleObservation: NSKeyValueObservation?
        var title = "" {
            didSet { applyTitle() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The Settings scene uses the active tab's name when it updates the window.
            titleObservation = window?.observe(\.title, options: [.new]) { [weak self] _, _ in
                guard let self else { return }
                Task { @MainActor in self.applyTitle() }
            }
            applyTitle()
        }

        private func applyTitle() {
            guard let window, !title.isEmpty, window.title != title else { return }
            window.title = title
        }
    }
}
#endif
