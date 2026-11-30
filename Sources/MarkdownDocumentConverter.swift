import AppKit
import Foundation

enum MarkdownDocumentConverter {
    private static let bodyFont = NSFont.systemFont(ofSize: 11)
    private static let presentationIntentKey = NSAttributedString.Key("NSPresentationIntent")

    static func attributedString(from source: URL) throws -> NSAttributedString {
        let markdown = try DocumentConverter.loadTextString(from: source)
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        let parsed = try NSAttributedString(
            markdown: markdown,
            options: options,
            baseURL: source.deletingLastPathComponent()
        )
        let blocks = makeBlocks(from: parsed)
        let output = NSMutableAttributedString()
        var previousListItem: Int?
        for block in blocks {
            switch block {
            case .text(let block):
                render(block, into: output, previousListItem: &previousListItem)
            case .table(let table):
                previousListItem = nil
                render(table, into: output)
            case .thematicBreak:
                previousListItem = nil
                renderThematicBreak(into: output)
            }
        }
        return output
    }

    private static func makeBlocks(from parsed: NSAttributedString) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var currentText: MarkdownTextBlock?
        var currentTable: MarkdownTableBlock?
        var fallbackIdentity = Int.min

        parsed.enumerateAttributes(in: NSRange(location: 0, length: parsed.length)) { attributes, range, _ in
            let intent = attributes[presentationIntentKey] as? PresentationIntent
            let chain = intent?.components ?? []
            let inline = (attributes[.inlinePresentationIntent] as? NSNumber)?.uintValue ?? 0
            let source = parsed.attributedSubstring(from: range)

            if let cell = firstIntent(in: chain, type: .tableCell),
               let tableIntent = firstIntent(in: chain, type: .table),
               case .tableCell(let column) = cell.kind,
               case .table(let columns) = tableIntent.kind {
                let row: Int
                if let rowIntent = firstIntent(in: chain, type: .tableRow),
                   case .tableRow(let rowIndex) = rowIntent.kind {
                    row = rowIndex
                } else {
                    row = 0
                }
                let isHeader = chain.contains { matches($0.kind, type: .tableHeaderRow) }
                if currentTable?.identity != tableIntent.identity {
                    let table = MarkdownTableBlock(
                        identity: tableIntent.identity,
                        columns: columns
                    )
                    currentTable = table
                    blocks.append(.table(table))
                }
                currentText = nil
                let key = MarkdownCellKey(row: row, column: column)
                let segment = styledSegment(
                    source,
                    attributes: attributes,
                    inline: inline,
                    baseFont: isHeader ? NSFont.boldSystemFont(ofSize: bodyFont.pointSize) : bodyFont
                )
                if let existing = currentTable?.cells[key] {
                    existing.append(segment)
                } else {
                    currentTable?.cells[key] = segment
                }
                currentTable?.rows.insert(row)
                if isHeader { currentTable?.headerRows.insert(row) }
                return
            }

            currentTable = nil
            if chain.contains(where: { matches($0.kind, type: .thematicBreak) }) {
                let identity = intent?.components.first?.identity ?? fallbackIdentity
                if !blocks.contains(where: {
                    if case .thematicBreak(let existing) = $0, existing == identity { return true }
                    return false
                }) {
                    blocks.append(.thematicBreak(identity))
                    fallbackIdentity += 1
                }
                currentText = nil
                return
            }

            let leaf = chain.first {
                matches($0.kind, type: .header) || matches($0.kind, type: .codeBlock) ||
                    matches($0.kind, type: .paragraph)
            }
            let identity = leaf?.identity ?? fallbackIdentity
            if currentText?.identity != identity {
                let kind: MarkdownTextKind
                if let leaf {
                    switch leaf.kind {
                    case .header(let level): kind = .header(level)
                    case .codeBlock: kind = .code
                    default: kind = .paragraph
                    }
                } else {
                    kind = .paragraph
                }
                let block = MarkdownTextBlock(identity: identity, kind: kind, chain: chain)
                currentText = block
                blocks.append(.text(block))
                if leaf == nil { fallbackIdentity += 1 }
            }
            let font = currentText.map { baseFont(for: $0.kind) } ?? bodyFont
            currentText?.content.append(styledSegment(
                source,
                attributes: attributes,
                inline: inline,
                baseFont: font
            ))
        }
        return blocks
    }

    private static func styledSegment(
        _ source: NSAttributedString,
        attributes: [NSAttributedString.Key: Any],
        inline: UInt,
        baseFont: NSFont
    ) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(attributedString: source)
        let range = NSRange(location: 0, length: result.length)
        result.removeAttribute(presentationIntentKey, range: range)
        result.removeAttribute(.inlinePresentationIntent, range: range)
        result.removeAttribute(.markdownSourcePosition, range: range)

        var font = baseFont
        if inline & 2 != 0 { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if inline & 1 != 0 { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        if inline & 4 != 0 {
            font = NSFont.userFixedPitchFont(ofSize: baseFont.pointSize * 0.92) ?? font
        }
        result.addAttributes([.font: font, .foregroundColor: NSColor.black], range: range)
        if inline & 4 != 0 {
            result.addAttribute(.backgroundColor, value: NSColor(calibratedWhite: 0.94, alpha: 1), range: range)
        }
        if inline & 32 != 0 {
            result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        if attributes[.link] != nil {
            result.addAttributes([
                .foregroundColor: NSColor.systemBlue,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: range)
        }
        return result
    }

    private static func render(
        _ block: MarkdownTextBlock,
        into output: NSMutableAttributedString,
        previousListItem: inout Int?
    ) {
        let content = trimmed(block.content)
        let style = NSMutableParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
        style.lineSpacing = 2
        style.paragraphSpacing = 6

        switch block.kind {
        case .header(let level):
            style.paragraphSpacingBefore = level <= 2 ? 12 : 8
            style.paragraphSpacing = level <= 2 ? 7 : 5
        case .code:
            style.headIndent = 8
            style.tailIndent = -8
            style.paragraphSpacingBefore = 4
            style.paragraphSpacing = 9
            content.addAttribute(
                .backgroundColor,
                value: NSColor(calibratedWhite: 0.94, alpha: 1),
                range: NSRange(location: 0, length: content.length)
            )
        case .paragraph:
            if let item = firstIntent(in: block.chain, type: .listItem),
               case .listItem(let ordinal) = item.kind {
                let listDepth = block.chain.filter {
                    matches($0.kind, type: .orderedList) || matches($0.kind, type: .unorderedList)
                }.count
                let level = max(1, listDepth)
                let ordered = block.chain.contains { matches($0.kind, type: .orderedList) }
                if previousListItem != item.identity {
                    let prefix = ordered ? "\(ordinal). " : "• "
                    content.insert(NSAttributedString(string: prefix, attributes: [
                        .font: bodyFont,
                        .foregroundColor: NSColor.black
                    ]), at: 0)
                }
                style.firstLineHeadIndent = CGFloat(level - 1) * 22
                style.headIndent = CGFloat(level) * 22
                style.paragraphSpacing = 3
                previousListItem = item.identity
            } else {
                previousListItem = nil
            }
            if block.chain.contains(where: { matches($0.kind, type: .blockQuote) }) {
                content.insert(NSAttributedString(string: "▍ ", attributes: [
                    .font: bodyFont,
                    .foregroundColor: NSColor.systemBlue
                ]), at: 0)
                style.headIndent = max(style.headIndent, 16)
                content.addAttribute(
                    .foregroundColor,
                    value: NSColor(calibratedWhite: 0.28, alpha: 1),
                    range: NSRange(location: 0, length: content.length)
                )
            }
        }
        content.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: content.length))
        content.append(NSAttributedString(string: "\n", attributes: [
            .font: baseFont(for: block.kind),
            .paragraphStyle: style
        ]))
        output.append(content)
    }

    private static func render(_ table: MarkdownTableBlock, into output: NSMutableAttributedString) {
        let textTable = NSTextTable()
        textTable.numberOfColumns = table.columns.count
        textTable.collapsesBorders = true
        textTable.hidesEmptyCells = false
        textTable.setContentWidth(100, type: NSTextBlock.ValueType(rawValue: 1)!)
        textTable.setWidth(0.5, type: NSTextBlock.ValueType(rawValue: 0)!, for: .border)
        textTable.setBorderColor(NSColor(calibratedWhite: 0.65, alpha: 1))
        textTable.setWidth(4, type: NSTextBlock.ValueType(rawValue: 0)!, for: .padding)

        for row in table.rows.sorted() {
            for column in 0..<table.columns.count {
                let cellBlock = NSTextTableBlock(
                    table: textTable,
                    startingRow: row,
                    rowSpan: 1,
                    startingColumn: column,
                    columnSpan: 1
                )
                if table.headerRows.contains(row) {
                    cellBlock.backgroundColor = NSColor(calibratedWhite: 0.88, alpha: 1)
                } else if row.isMultiple(of: 2) {
                    cellBlock.backgroundColor = NSColor(calibratedWhite: 0.96, alpha: 1)
                }
                let style = NSMutableParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
                style.textBlocks = [cellBlock]
                style.paragraphSpacing = 0
                style.lineSpacing = 1
                style.alignment = alignment(for: table.columns, column: column)
                let key = MarkdownCellKey(row: row, column: column)
                let content = trimmed(table.cells[key] ?? NSMutableAttributedString())
                content.addAttribute(
                    .paragraphStyle,
                    value: style,
                    range: NSRange(location: 0, length: content.length)
                )
                content.append(NSAttributedString(string: "\n", attributes: [
                    .font: bodyFont,
                    .paragraphStyle: style
                ]))
                output.append(content)
            }
        }
        output.append(NSAttributedString(string: "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 5)
        ]))
    }

    private static func renderThematicBreak(into output: NSMutableAttributedString) {
        let style = NSMutableParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
        style.alignment = .center
        style.paragraphSpacingBefore = 5
        style.paragraphSpacing = 9
        output.append(NSAttributedString(string: "────────────────────────────\n", attributes: [
            .font: bodyFont,
            .foregroundColor: NSColor(calibratedWhite: 0.65, alpha: 1),
            .paragraphStyle: style
        ]))
    }

    private static func baseFont(for kind: MarkdownTextKind) -> NSFont {
        switch kind {
        case .header(let level):
            let sizes = [24, 20, 17, 14, 12, 11]
            return NSFont.boldSystemFont(ofSize: CGFloat(sizes[min(max(level, 1), 6) - 1]))
        case .code:
            return NSFont.userFixedPitchFont(ofSize: 10) ?? bodyFont
        case .paragraph:
            return bodyFont
        }
    }

    private static func alignment(
        for columns: [PresentationIntent.TableColumn],
        column: Int
    ) -> NSTextAlignment {
        guard column < columns.count else { return .left }
        switch columns[column].alignment {
        case .center: return .center
        case .right: return .right
        default: return .left
        }
    }

    private static func trimmed(_ source: NSAttributedString) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(attributedString: source)
        while result.string.hasSuffix("\n"), result.length > 0 {
            result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
        }
        return result
    }

    private static func firstIntent(
        in chain: [PresentationIntent.IntentType],
        type: MarkdownIntentType
    ) -> PresentationIntent.IntentType? {
        chain.first { matches($0.kind, type: type) }
    }

    private static func matches(_ kind: PresentationIntent.Kind, type: MarkdownIntentType) -> Bool {
        switch (kind, type) {
        case (.paragraph, .paragraph), (.header, .header), (.orderedList, .orderedList),
             (.unorderedList, .unorderedList), (.listItem, .listItem), (.codeBlock, .codeBlock),
             (.blockQuote, .blockQuote), (.thematicBreak, .thematicBreak), (.table, .table),
             (.tableHeaderRow, .tableHeaderRow), (.tableRow, .tableRow), (.tableCell, .tableCell):
            return true
        default:
            return false
        }
    }
}

private enum MarkdownIntentType {
    case paragraph
    case header
    case orderedList
    case unorderedList
    case listItem
    case codeBlock
    case blockQuote
    case thematicBreak
    case table
    case tableHeaderRow
    case tableRow
    case tableCell
}

private enum MarkdownTextKind {
    case paragraph
    case header(Int)
    case code
}

private final class MarkdownTextBlock {
    let identity: Int
    let kind: MarkdownTextKind
    let chain: [PresentationIntent.IntentType]
    let content = NSMutableAttributedString()

    init(identity: Int, kind: MarkdownTextKind, chain: [PresentationIntent.IntentType]) {
        self.identity = identity
        self.kind = kind
        self.chain = chain
    }
}

private struct MarkdownCellKey: Hashable {
    let row: Int
    let column: Int
}

private final class MarkdownTableBlock {
    let identity: Int
    let columns: [PresentationIntent.TableColumn]
    var cells: [MarkdownCellKey: NSMutableAttributedString] = [:]
    var rows: Set<Int> = []
    var headerRows: Set<Int> = []

    init(identity: Int, columns: [PresentationIntent.TableColumn]) {
        self.identity = identity
        self.columns = columns
    }
}

private enum MarkdownBlock {
    case text(MarkdownTextBlock)
    case table(MarkdownTableBlock)
    case thematicBreak(Int)
}
