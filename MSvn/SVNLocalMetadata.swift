#if os(macOS)
import Foundation

nonisolated struct SVNLocalProperty: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let name: String
        let source: String?
    }

    let name: String
    let source: String?
    let value: Data
    var id: ID { ID(name: name, source: source) }
    var text: String? {
        guard let text = String(data: value, encoding: .utf8), !text.utf8.contains(0) else { return nil }
        return text
    }
}

nonisolated struct SVNMetadataChange: Sendable {
    let folder: URL
    let name: String
    let expected: Data?
    let value: Data?
    var keepLocal: URL? = nil

    func apply() throws {
        var message = [CChar](repeating: 0, count: 2048)
        let status = Self.withPropertyValue(expected) { old in
            Self.withPropertyValue(value) { new in
                let path = folder.path(percentEncoded: false)
                if let keepLocal {
                    return MSvnChangeProperty(path, name, old, new, keepLocal.path(percentEncoded: false),
                                             &message, message.count)
                }
                return MSvnChangeProperty(path, name, old, new, nil, &message, message.count)
            }
        }
        if status != 0 { throw SVNLocalMetadata.failure(message) }
    }

    private static func withPropertyValue<Value>(_ value: Data?, _ body: (MSvnPropertyValue) -> Value) -> Value {
        guard let value else { return body(.init(bytes: nil, size: 0, present: 0)) }
        return value.withUnsafeBytes { bytes in
            body(.init(bytes: bytes.baseAddress?.assumingMemoryBound(to: CChar.self), size: bytes.count, present: 1))
        }
    }
}

nonisolated enum SVNLocalMetadata {
    private final class Properties {
        var values: [SVNLocalProperty] = []
    }

    static func state(of url: URL) throws -> MSvnItemState {
        var message = [CChar](repeating: 0, count: 2048)
        var state = MSvnItemUnavailable
        guard MSvnReadItemState(url.path(percentEncoded: false), &state, &message, message.count) == 0 else {
            throw failure(message)
        }
        return state
    }

    static func properties(of url: URL) throws -> [SVNLocalProperty] {
        let properties = Properties()
        var message = [CChar](repeating: 0, count: 2048)
        let result = MSvnReadProperties(url.path(percentEncoded: false), { baton, source, name, value in
            guard let baton, let name, let bytes = value.bytes else { return }
            let properties = Unmanaged<Properties>.fromOpaque(baton).takeUnretainedValue()
            properties.values.append(SVNLocalProperty(name: String(cString: name),
                source: source.map { String(cString: $0) }, value: Data(bytes: bytes, count: value.size)))
        }, Unmanaged.passUnretained(properties).toOpaque(), &message, message.count)
        guard result == 0 else { throw failure(message) }
        return properties.values.sorted { left, right in
            if left.name != right.name { return left.name.localizedStandardCompare(right.name) == .orderedAscending }
            return (left.source ?? "") < (right.source ?? "")
        }
    }

    static func failure(_ message: [CChar]) -> CheckoutRequest.Failure {
        .init(message: MSvnLocalization.diagnostic(message))
    }
}

nonisolated extension MSvnItemState {
    var canSetProperties: Bool { self == MSvnItemVersioned || self == MSvnItemAdded }
    var isUnversioned: Bool { self == MSvnItemUnversioned || self == MSvnItemIgnored }
}

nonisolated enum SVNIgnoreScope: String, CaseIterable, Sendable {
    case direct = "svn:ignore"
    case recursive = "svn:global-ignores"

    var label: LocalizedStringResource {
        switch self {
        case .direct: "This directory only"
        case .recursive: "This directory and all subdirectories"
        }
    }
}

nonisolated struct SVNIgnoreRuleGroup: Identifiable, Sendable {
    let property: SVNLocalProperty
    let scope: SVNIgnoreScope
    let source: String
    let patterns: [String]
    let editableFolder: URL?
    var id: SVNLocalProperty.ID { property.id }

    static func patterns(in text: String) -> [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }).map(String.init)
    }

    static func value(for patterns: [String]) -> Data? {
        patterns.isEmpty ? nil : Data((patterns.joined(separator: "\n") + "\n").utf8)
    }

    static func literal(_ filename: String) -> String {
        filename.map { "*?[]\\".contains($0) ? "\\" + String($0) : String($0) }.joined()
    }

    static func validate(_ pattern: String) throws {
        guard !pattern.isEmpty, !pattern.utf8.contains(0), !pattern.contains("/"),
              !pattern.utf8.contains(10), !pattern.utf8.contains(13), pattern != ".", pattern != ".." else {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("Enter one name or pattern per rule. Rules match item names."))
        }
    }

    func replacement(with text: String) throws -> SVNMetadataChange? {
        guard let editableFolder else { return nil }
        let replacement = Self.patterns(in: text)
        let originalPatterns = Set(patterns.map { Data($0.utf8) })
        for pattern in replacement where !originalPatterns.contains(Data(pattern.utf8)) {
            try Self.validate(pattern)
        }
        return .init(folder: editableFolder, name: property.name, expected: property.value,
                     value: Self.value(for: replacement))
    }
}

nonisolated struct SVNMetadataTarget: Sendable {
    let folder: URL
    let root: URL
    let mode: FinderSVNRequest.Action
    var suggestedName: String? = nil

    var ignoreDirectory: URL { mode == .ignore ? folder.deletingLastPathComponent() : folder }

    func read() throws -> SVNMetadataSnapshot {
        let state = try SVNLocalMetadata.state(of: folder)
        if mode == .properties {
            return .init(state: state, directory: folder,
                         properties: state.canSetProperties ? try SVNLocalMetadata.properties(of: folder) : [])
        }

        var directory = ignoreDirectory
        while SVNWorkingCopyDirectory.isEditableItem(directory, in: root) {
            if try SVNLocalMetadata.state(of: directory).canSetProperties {
                return .init(state: state, directory: directory, properties: try SVNLocalMetadata.properties(of: directory))
            }
            if directory.pathComponents == root.pathComponents { break }
            directory.deleteLastPathComponent()
        }
        throw CheckoutRequest.Failure(message: MSvnLocalization.text("No versioned directory is available for the ignore rule."))
    }
}

nonisolated struct SVNMetadataSnapshot: Sendable {
    let state: MSvnItemState
    let directory: URL
    let properties: [SVNLocalProperty]

    func directProperty(named name: String) -> SVNLocalProperty? {
        properties.first { $0.name == name && $0.source == nil }
    }

    func ruleGroups(for target: SVNMetadataTarget) -> [SVNIgnoreRuleGroup] {
        let sameDirectory = directory.pathComponents == target.ignoreDirectory.pathComponents
        return properties.compactMap { property in
            guard let scope = SVNIgnoreScope(rawValue: property.name),
                  scope == .recursive || (sameDirectory && property.source == nil) else { return nil }
            return SVNIgnoreRuleGroup(property: property, scope: scope,
                source: property.source ?? directory.path(percentEncoded: false),
                patterns: property.text.map(SVNIgnoreRuleGroup.patterns(in:)) ?? [],
                editableFolder: sameDirectory && property.source == nil && property.text != nil ? directory : nil)
        }
    }

    func addition(pattern: String, scope: SVNIgnoreScope, keepLocal: URL?) throws -> SVNMetadataChange {
        try SVNIgnoreRuleGroup.validate(pattern)
        let property = directProperty(named: scope.rawValue)
        if let property, property.text == nil {
            throw CheckoutRequest.Failure(message: MSvnLocalization.text("The existing ignore property is not readable as text. Review it in Directory Properties."))
        }
        var patterns = property?.text.map(SVNIgnoreRuleGroup.patterns(in:)) ?? []
        let exists = patterns.contains { $0.utf8.elementsEqual(pattern.utf8) }
        if !exists { patterns.append(pattern) }
        return .init(folder: directory, name: scope.rawValue, expected: property?.value,
                     value: exists ? property?.value : SVNIgnoreRuleGroup.value(for: patterns), keepLocal: keepLocal)
    }
}
#endif
