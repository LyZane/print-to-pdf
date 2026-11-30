import AppKit
import Foundation

enum CSVDocumentConverter {
    static func convert(source: URL, destination: URL) throws {
        let text = try DocumentConverter.loadTextString(from: source)
        let parsed = try CSVParser.parse(text)
        let columnCount = parsed.map(\.count).max() ?? 0
        guard columnCount > 0 else { throw DocumentConversionError.emptyCSV }
        let rows = parsed.map { row in
            row + Array(repeating: "", count: columnCount - row.count)
        }

        let succeeded = onMainThread {
            let pageSize = NSSize(width: 841.89, height: 595.28)
            let margin: CGFloat = 28
            let layout = CSVTableLayout(
                rows: rows,
                width: pageSize.width - margin * 2,
                pageHeight: pageSize.height - margin * 2
            )
            var mediaBox = CGRect(origin: .zero, size: pageSize)
            guard let context = CGContext(destination as CFURL, mediaBox: &mediaBox, nil) else {
                return false
            }
            for pageIndex in layout.pages.indices {
                context.beginPDFPage(nil)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                NSColor.white.setFill()
                NSRect(origin: .zero, size: pageSize).fill()
                CSVTableRenderer.draw(
                    layout: layout,
                    pageIndex: pageIndex,
                    origin: NSPoint(x: margin, y: pageSize.height - margin)
                )
                NSGraphicsContext.restoreGraphicsState()
                context.endPDFPage()
            }
            context.closePDF()
            return true
        }
        guard succeeded, let handle = try? FileHandle(forReadingFrom: destination) else {
            throw DocumentConversionError.renderingFailed
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 5), header == Data("%PDF-".utf8) else {
            throw DocumentConversionError.renderingFailed
        }
    }

    private static func onMainThread(_ work: @escaping () -> Bool) -> Bool {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }
}

private enum CSVParser {
    static func parse(_ text: String) throws -> [[String]] {
        let characters = Array(text.unicodeScalars)
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var insideQuotes = false
        var index = 0

        func finishRow() {
            row.append(field)
            if row.count > 1 || row.contains(where: { !$0.isEmpty }) {
                rows.append(row)
            }
            row = []
            field = ""
        }

        while index < characters.count {
            let character = characters[index]
            if insideQuotes {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 2
                        continue
                    }
                    insideQuotes = false
                } else if character == "\r" || character == "\n" {
                    field.append("\n")
                    if character == "\r", index + 1 < characters.count, characters[index + 1] == "\n" {
                        index += 2
                    } else {
                        index += 1
                    }
                    continue
                } else {
                    field.unicodeScalars.append(character)
                }
            } else if character == "\"", field.isEmpty {
                insideQuotes = true
            } else if character == "," {
                row.append(field)
                field = ""
            } else if character == "\r" || character == "\n" {
                finishRow()
                if character == "\r", index + 1 < characters.count, characters[index + 1] == "\n" {
                    index += 2
                } else {
                    index += 1
                }
                continue
            } else {
                field.unicodeScalars.append(character)
            }
            index += 1
        }
        guard !insideQuotes else { throw DocumentConversionError.invalidCSV }
        if !field.isEmpty || !row.isEmpty || characters.last == "," || characters.last == "\"" {
            finishRow()
        }
        guard !rows.isEmpty else { throw DocumentConversionError.emptyCSV }
        return rows
    }
}

private struct CSVTableRow {
    let cells: [String]
    let height: CGFloat
}

private struct CSVTableLayout {
    static let bodyFont = NSFont.systemFont(ofSize: 9)
    static let headerFont = NSFont.boldSystemFont(ofSize: 9)

    let header: CSVTableRow
    let pages: [[CSVTableRow]]
    let columnWidths: [CGFloat]
    let width: CGFloat

    init(rows: [[String]], width: CGFloat, pageHeight: CGFloat) {
        let widths = Self.makeColumnWidths(rows: rows, width: width)
        let headerRow = Self.makeRow(cells: rows[0], widths: widths, font: Self.headerFont)
        let bodyRows = rows.dropFirst().map {
            Self.makeRow(cells: $0, widths: widths, font: Self.bodyFont)
        }
        let availableHeight = max(1, pageHeight - headerRow.height)
        var pages: [[CSVTableRow]] = [[]]
        var usedHeight: CGFloat = 0
        for row in bodyRows {
            let fittedRow = CSVTableRow(cells: row.cells, height: min(row.height, availableHeight))
            if usedHeight + fittedRow.height > availableHeight, !pages[pages.count - 1].isEmpty {
                pages.append([])
                usedHeight = 0
            }
            pages[pages.count - 1].append(fittedRow)
            usedHeight += fittedRow.height
        }
        self.width = width
        columnWidths = widths
        header = headerRow
        self.pages = pages
    }

    private static func makeColumnWidths(rows: [[String]], width: CGFloat) -> [CGFloat] {
        let columnCount = rows[0].count
        let desired = (0..<columnCount).map { column -> CGFloat in
            let contentWidth = rows.reduce(CGFloat(0)) { result, row in
                let lines = row[column].split(separator: "\n", omittingEmptySubsequences: false)
                let lineWidth = lines.reduce(CGFloat(0)) { lineResult, line in
                    let size = NSString(string: String(line)).size(withAttributes: [.font: bodyFont])
                    return max(lineResult, size.width)
                }
                return max(result, lineWidth)
            }
            return min(220, max(52, contentWidth + 12))
        }
        let total = desired.reduce(0, +)
        let scale = width / max(1, total)
        var widths = desired.map { max(32, $0 * scale) }
        let correction = width / max(1, widths.reduce(0, +))
        widths = widths.map { $0 * correction }
        return widths
    }

    private static func makeRow(cells: [String], widths: [CGFloat], font: NSFont) -> CSVTableRow {
        let textHeight = cells.enumerated().reduce(CGFloat(0)) { result, item in
            let rect = NSString(string: item.element).boundingRect(
                with: NSSize(width: max(1, widths[item.offset] - 8), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]
            )
            return max(result, ceil(rect.height))
        }
        return CSVTableRow(cells: cells, height: max(20, textHeight + 6))
    }
}

private enum CSVTableRenderer {
    static func draw(layout: CSVTableLayout, pageIndex: Int, origin: NSPoint) {
        draw(row: layout.header, layout: layout, at: origin, isHeader: true, shaded: false)
        var rowY = origin.y - layout.header.height
        for (rowIndex, row) in layout.pages[pageIndex].enumerated() {
            draw(
                row: row,
                layout: layout,
                at: NSPoint(x: origin.x, y: rowY),
                isHeader: false,
                shaded: rowIndex.isMultiple(of: 2)
            )
            rowY -= row.height
        }
    }

    private static func draw(
        row: CSVTableRow,
        layout: CSVTableLayout,
        at origin: NSPoint,
        isHeader: Bool,
        shaded: Bool
    ) {
        var x = origin.x
        NSColor(calibratedWhite: isHeader ? 0.88 : 0.96, alpha: 1).setFill()
        if isHeader || shaded {
            NSRect(x: origin.x, y: origin.y - row.height, width: layout.width, height: row.height).fill()
        }
        NSColor(calibratedWhite: 0.65, alpha: 1).setStroke()
        for (column, cell) in row.cells.enumerated() {
            let cellRect = NSRect(
                x: x,
                y: origin.y - row.height,
                width: layout.columnWidths[column],
                height: row.height
            )
            let border = NSBezierPath(rect: cellRect)
            border.lineWidth = 0.5
            border.stroke()
            let textRect = cellRect.insetBy(dx: 4, dy: 3)
            NSString(string: cell).draw(
                with: textRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: isHeader ? CSVTableLayout.headerFont : CSVTableLayout.bodyFont,
                    .foregroundColor: NSColor.black
                ]
            )
            x += layout.columnWidths[column]
        }
    }
}
