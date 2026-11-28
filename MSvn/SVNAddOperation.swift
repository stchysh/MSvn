#if os(macOS)
import Foundation

nonisolated enum SVNAddOperation {
    struct Outcome: Sendable {
        let count: Int
        let failure: CheckoutRequest.Failure?
    }

    static func candidates(at target: URL, recursive: Bool) throws -> [SVNChangedPath] {
        try SVNWorkingStatus.read(target, recursive: recursive, expandingUnversioned: true).compactMap { status in
            guard status.change.state == MSvnPathUnversioned, !status.external else { return nil }
            return SVNChangedPath(path: status.id, state: MSvnPathUnversioned, isDirectory: status.change.isDirectory)
        }
    }

    static func schedule(_ changes: [SVNChangedPath], in root: URL, autoProperties: Bool) -> Outcome {
        guard !changes.isEmpty else { return .init(count: 0, failure: nil) }
        // Processing a selected parent first avoids a second add after SVN adds it as a dependency.
        let items = changes.sorted { $0.path < $1.path }
        let strings = items.map { strdup($0.path) }
        defer { strings.forEach { free($0) } }
        guard let inputCount = Int32(exactly: items.count), strings.allSatisfy({ $0 != nil }) else {
            return .init(count: 0, failure: .init(message: MSvnLocalization.text("Could not read the selected paths.")))
        }
        let paths = strings.map { $0.map { UnsafePointer($0) } }
        let directories = items.map { Int32($0.isDirectory ? 1 : 0) }
        var detail = [CChar](repeating: 0, count: 2048)
        var count: Int32 = 0
        var failedIndex: Int32 = 0
        let result = MSvnAddPaths(root.path(percentEncoded: false), paths, directories, inputCount,
                                  autoProperties ? 1 : 0, &count, &failedIndex, &detail, detail.count)
        guard result == MSvnFailureNone else {
            let item = items[Int(failedIndex)].relative(to: root)
            let message = SVNLocalMetadata.failure(detail).message
            return .init(count: Int(count), failure: .init(message: "\(item)\n\(message)", workingCopyKind: result))
        }
        return .init(count: Int(count), failure: nil)
    }
}
#endif
