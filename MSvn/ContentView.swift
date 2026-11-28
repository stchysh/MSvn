import SwiftUI

struct ContentView: View {
    #if os(macOS)
    @Binding var workingCopy: URL?
    let workingCopies: WorkingCopies
    let finderIntegration: FinderIntegration
    @Environment(\.msvnLanguage) private var language
    #endif

    var body: some View {
        #if os(macOS)
        Group {
            if let workingCopy {
                ContentUnavailableView {
                    Label(workingCopy.lastPathComponent, systemImage: "folder")
                } description: {
                    Text(workingCopy.path(percentEncoded: false))
                        .textSelection(.enabled)
                }
            } else {
                ContentUnavailableView {
                    Label("Open a Working Copy", systemImage: "folder")
                } description: {
                    Text("Choose the root folder of an existing SVN working copy.")
                } actions: {
                    Button("Open Working Copy…") {
                        if let url = workingCopies.chooseFolder() {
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
            if !finderIntegration.needsAttention {
                Button("Finder Integration", systemImage: "folder.badge.gearshape", action: finderIntegration.showGuide)
            }
        }
        .navigationTitle(MSvnWindowTitle.make(workingCopy?.lastPathComponent ?? language.text("Working Copy")))
        .focusedSceneValue(\.workingCopy, $workingCopy)
        #else
        Text("Hello, world!")
            .padding()
        #endif
    }
}

#Preview {
    #if os(macOS)
    ContentView(workingCopy: .constant(nil), workingCopies: WorkingCopies(), finderIntegration: FinderIntegration())
    #else
    ContentView()
    #endif
}
