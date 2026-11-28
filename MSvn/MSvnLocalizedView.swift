#if os(macOS)
import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var msvnLanguage: MSvnLanguage = .english
}

struct MSvnLocalizedView<Content: View>: View {
    let content: Content
    let language: MSvnLanguage

    var body: some View {
        content
            .environment(\.locale, language.locale)
            .environment(\.msvnLanguage, language)
    }
}

func msvnHostingView<Content: View>(_ content: Content, language: MSvnLanguage = MSvnLocalization.language)
    -> NSHostingView<MSvnLocalizedView<Content>> {
    NSHostingView(rootView: MSvnLocalizedView(content: content, language: language))
}
#endif
