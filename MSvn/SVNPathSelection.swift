#if os(macOS)
import SwiftUI

extension Binding<Set<String>> {
    func checkbox(for path: String, isDirectory: Bool) -> Binding<Bool> {
        Binding<Bool> {
            wrappedValue.contains(path)
        } set: { included in
            if included {
                wrappedValue.insert(path)
            } else if isDirectory {
                let prefix = path.hasSuffix("/") ? path : path + "/"
                wrappedValue = wrappedValue.filter { $0 != path && !$0.hasPrefix(prefix) }
            } else {
                wrappedValue.remove(path)
            }
        }
    }
}
#endif
