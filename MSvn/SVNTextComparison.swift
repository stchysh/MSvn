#if os(macOS)
import Foundation

nonisolated struct SVNTextComparison: Sendable {
    struct Line: Sendable {
        let text: String
        let ending: String
        var full: String { text + ending }
    }

    struct Block: Sendable {
        let left: Range<Int>
        let right: Range<Int>
    }

    struct Row: Identifiable, Sendable {
        let id: Int
        let left: Int?
        let right: Int?
        let block: Int?
    }

    struct ConflictBlock: Sendable {
        let range: Range<Int>
        let mine: Range<Int>
        let incoming: Range<Int>
    }

    enum BlockChoice {
        case left, right, leftThenRight, rightThenLeft
    }

    private final class BlockList {
        var blocks: [Block] = []
    }

    let left: [Line]
    let right: [Line]
    let blocks: [Block]
    let rows: [Row]
    let blockRows: [Int]

    init(left original: String, right modified: String, ignoreWhitespace: Bool) throws {
        guard original.utf8.count <= SVNMergeDocument.sizeLimit, modified.utf8.count <= SVNMergeDocument.sizeLimit else {
            throw SVNMergeDocument.Failure(MSvnLocalization.text("The merge window can compare up to 2 MB of text per side."))
        }
        left = Self.lines(in: original)
        right = Self.lines(in: modified)
        guard left.count <= 40_000, right.count <= 40_000 else {
            throw SVNMergeDocument.Failure(MSvnLocalization.text("The merge window can display up to 40,000 lines per side."))
        }
        let list = BlockList()
        let result = original.withCString { originalBytes in
            modified.withCString { modifiedBytes in
                MSvnCompareText(originalBytes, original.utf8.count, modifiedBytes, modified.utf8.count,
                    ignoreWhitespace ? 1 : 0, { baton, left, leftCount, right, rightCount in
                        guard let baton else { return }
                        let list = Unmanaged<BlockList>.fromOpaque(baton).takeUnretainedValue()
                        list.blocks.append(Block(left: left..<(left + leftCount), right: right..<(right + rightCount)))
                    }, Unmanaged.passUnretained(list).toOpaque())
            }
        }
        guard result == 0 else { throw SVNMergeDocument.Failure(MSvnLocalization.text("Could not calculate the text diff.")) }
        blocks = list.blocks
        var rows: [Row] = []
        var anchors: [Int] = []
        var leftIndex = 0
        var rightIndex = 0
        func append(_ a: Range<Int>, _ b: Range<Int>, block: Int?) {
            for index in 0..<max(a.count, b.count) {
                rows.append(Row(id: rows.count, left: index < a.count ? a.lowerBound + index : nil,
                                right: index < b.count ? b.lowerBound + index : nil, block: block))
            }
        }
        for (index, block) in blocks.enumerated() {
            guard block.left.lowerBound >= leftIndex, block.left.upperBound <= left.count,
                  block.right.lowerBound >= rightIndex, block.right.upperBound <= right.count else {
                throw SVNMergeDocument.Failure(MSvnLocalization.text("Could not align the changed lines in this file."))
            }
            append(leftIndex..<block.left.lowerBound, rightIndex..<block.right.lowerBound, block: nil)
            anchors.append(rows.count)
            append(block.left, block.right, block: index)
            leftIndex = block.left.upperBound
            rightIndex = block.right.upperBound
        }
        append(leftIndex..<left.count, rightIndex..<right.count, block: nil)
        self.rows = rows
        blockRows = anchors
    }

    func usingBlock(at index: Int, choice: BlockChoice) -> String {
        let block = blocks[index]
        let replacement = Self.combined(Array(left[block.left]), Array(right[block.right]),
                                        choice: choice, newline: Self.preferredEnding(right))
        var result = right
        result.replaceSubrange(block.right, with: replacement)
        return result.map(\.full).joined()
    }

    static func resolve(_ conflict: ConflictBlock, in text: String, choice: BlockChoice) -> String {
        var lines = lines(in: text)
        let replacement = combined(Array(lines[conflict.mine]), Array(lines[conflict.incoming]),
                                   choice: choice, newline: preferredEnding(lines))
        lines.replaceSubrange(conflict.range, with: replacement)
        return lines.map(\.full).joined()
    }

    private static func combined(_ left: [Line], _ right: [Line], choice: BlockChoice, newline: String) -> [Line] {
        switch choice {
        case .left: left
        case .right: right
        case .leftThenRight: join(left, right, newline: newline)
        case .rightThenLeft: join(right, left, newline: newline)
        }
    }

    private static func join(_ first: [Line], _ last: [Line], newline: String) -> [Line] {
        guard var end = first.last, end.ending.isEmpty, !last.isEmpty else { return first + last }
        end = Line(text: end.text, ending: newline)
        return first.dropLast() + [end] + last
    }

    private static func preferredEnding(_ lines: [Line]) -> String {
        lines.first { !$0.ending.isEmpty }?.ending ?? "\n"
    }

    static func lines(in text: String) -> [Line] {
        var lines: [Line] = []
        var start = text.startIndex
        for index in text.indices {
            let char = text[index]
            guard char == "\n" || char == "\r" || char == "\r\n" else { continue }
            lines.append(Line(text: String(text[start..<index]), ending: String(char)))
            start = text.index(after: index)
        }
        if start != text.endIndex { lines.append(Line(text: String(text[start...]), ending: "")) }
        return lines
    }

    static func conflicts(in text: String) -> [ConflictBlock] {
        let lines = lines(in: text)
        var conflicts: [ConflictBlock] = []
        var start: Int?
        var ancestor: Int?
        var divider: Int?
        for (index, line) in lines.enumerated() {
            if line.text.hasPrefix("<<<<<<<") {
                start = index
                ancestor = nil
                divider = nil
            } else if start != nil, line.text.hasPrefix("|||||||") {
                ancestor = index
            } else if start != nil, line.text == "=======" {
                divider = index
            } else if let begin = start, let split = divider, line.text.hasPrefix(">>>>>>>"),
                      (ancestor ?? split) <= split {
                conflicts.append(ConflictBlock(range: begin..<(index + 1), mine: (begin + 1)..<(ancestor ?? split),
                                               incoming: (split + 1)..<index))
                start = nil
            }
        }
        return conflicts
    }

    static func containsConflictMarkers(_ text: String) -> Bool {
        lines(in: text).contains {
            $0.text.hasPrefix("<<<<<<<") || $0.text.hasPrefix(">>>>>>>") || $0.text.hasPrefix("|||||||")
        }
    }

    static func middleChange(_ text: String, comparedTo other: String) -> Range<String.Index> {
        let prefix = zip(text, other).prefix { $0 == $1 }.count
        let start = text.index(text.startIndex, offsetBy: prefix)
        let otherStart = other.index(other.startIndex, offsetBy: prefix)
        let suffix = zip(text[start...].reversed(), other[otherStart...].reversed()).prefix { $0 == $1 }.count
        return start..<text.index(text.endIndex, offsetBy: -suffix)
    }
}
#endif
