import AppKit
import Darwin
import Foundation
import PDFKit

struct ArchiveSummary {
    let saved: [URL]
    let errors: [String]
}

enum FileArchiver {
    static func archivePDFs(spool: URL, destination: URL) -> ArchiveSummary {
        let manager = FileManager.default
        var saved: [URL] = []
        var errors: [String] = []

        do {
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return ArchiveSummary(saved: [], errors: ["无法创建保存文件夹：\(error.localizedDescription)"])
        }

        let files: [URL]
        do {
            files = try manager.contentsOfDirectory(
                at: spool,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            return ArchiveSummary(saved: [], errors: ["无法读取打印任务：\(error.localizedDescription)"])
        }

        for source in files where source.pathExtension.lowercased() == "pdf" {
            let target = uniqueDestination(for: source, in: destination)
            do {
                try manager.moveItem(at: source, to: target)
                saved.append(target)
            } catch {
                do {
                    try manager.copyItem(at: source, to: target)
                    try manager.removeItem(at: source)
                    saved.append(target)
                } catch {
                    errors.append("\(source.lastPathComponent)：\(error.localizedDescription)")
                }
            }
        }
        return ArchiveSummary(saved: saved, errors: errors)
    }

    static func uniqueDestination(for source: URL, in destination: URL) -> URL {
        let manager = FileManager.default
        let name = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var candidate = destination.appendingPathComponent(name).appendingPathExtension(ext)
        var index = 2
        while manager.fileExists(atPath: candidate.path) {
            candidate = destination.appendingPathComponent("\(name) \(index)").appendingPathExtension(ext)
            index += 1
        }
        return candidate
    }
}

enum ProductSelfTest {
    static func run() {
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let spool = root.appendingPathComponent("spool")
            let output = root.appendingPathComponent("output")
            try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
            let bytes = Data("%PDF-1.4\n1 0 obj<</Type/Catalog>>endobj\n%%EOF\n".utf8)

            for _ in 1...2 {
                let source = spool.appendingPathComponent("drawing.pdf")
                try bytes.write(to: source)
                let result = FileArchiver.archivePDFs(spool: spool, destination: output)
                guard result.errors.isEmpty, result.saved.count == 1 else {
                    throw NSError(domain: "ProductSelfTest", code: 1)
                }
                let data = try Data(contentsOf: result.saved[0])
                guard data == bytes, !FileManager.default.fileExists(atPath: source.path) else {
                    throw NSError(domain: "ProductSelfTest", code: 2)
                }
            }

            let names = try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
            guard names == ["drawing 2.pdf", "drawing.pdf"] else {
                throw NSError(domain: "ProductSelfTest", code: 3)
            }

            let suggestion = FeedbackEmail.body(
                kind: .suggestion,
                description: "增加批量处理",
                steps: "",
                expectation: "",
                diagnosticsAttached: true
            )
            let issue = FeedbackEmail.body(
                kind: .issue,
                description: "打印后没有文件",
                steps: "选择打印机并打印",
                expectation: "保存 PDF",
                diagnosticsAttached: true
            )
            guard suggestion.contains("【用户说明】"), suggestion.contains("【协助分析的信息】"),
                  issue.contains("选择打印机并打印"), issue.contains("保存 PDF"),
                  FeedbackEmail.recipient == "lyzane.it@gmail.com" else {
                throw NSError(domain: "ProductSelfTest", code: 4)
            }
            let privatePath = FileManager.default.homeDirectoryForCurrentUser.path + "/private/document.pdf"
            guard !DiagnosticLogger.redact(privatePath).contains(FileManager.default.homeDirectoryForCurrentUser.path) else {
                throw NSError(domain: "ProductSelfTest", code: 5)
            }
            let expectedDefaultOutput = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop/PrintToPDF", isDirectory: true)
            guard AppModel.defaultOutputFolder.standardizedFileURL == expectedDefaultOutput.standardizedFileURL else {
                throw NSError(domain: "ProductSelfTest", code: 6)
            }
            guard AppInfo.shortVersion != "未知版本", AppInfo.releaseDate != "未知" else {
                throw NSError(domain: "ProductSelfTest", code: 14)
            }

            _ = NSApplication.shared
            let textSource = root.appendingPathComponent("notes.txt")
            let text = (1...250).map { "Line \($0): Print To PDF document conversion." }.joined(separator: "\n")
            let textBytes = Data(text.utf8)
            try textBytes.write(to: textSource)
            let textPDF = output.appendingPathComponent("notes.pdf")
            try DocumentConverter.convert(source: textSource, destination: textPDF)
            guard let textDocument = PDFDocument(url: textPDF), textDocument.pageCount > 1,
                  textDocument.string?.contains("Print To PDF") == true,
                  try Data(contentsOf: textSource) == textBytes else {
                throw NSError(domain: "ProductSelfTest", code: 7)
            }

            let richText = NSAttributedString(string: "Word document: Print To PDF", attributes: [
                .font: NSFont.boldSystemFont(ofSize: 18)
            ])
            let wordBytes = try richText.data(
                from: NSRange(location: 0, length: richText.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]
            )
            let wordSource = root.appendingPathComponent("document.docx")
            try wordBytes.write(to: wordSource)
            let wordPDF = output.appendingPathComponent("document.pdf")
            try DocumentConverter.convert(source: wordSource, destination: wordPDF)
            guard let wordDocument = PDFDocument(url: wordPDF),
                  wordDocument.string?.contains("Word document: Print To PDF") == true,
                  try Data(contentsOf: wordSource) == wordBytes else {
                throw NSError(domain: "ProductSelfTest", code: 10)
            }

            let markdown = """
            # Rendered Title

            **Bold text**, *italic text*, ~~removed text~~, and `inline code`.

            - Item one
            - Item two

            1. First
            2. Second

            > Quoted text

            ```swift
            let answer = 42
            ```

            | Name | Amount |
            | --- | ---: |
            | Apple | 3 |
            """
            let markdownBytes = Data(markdown.utf8)
            let markdownSource = root.appendingPathComponent("rendered.md")
            try markdownBytes.write(to: markdownSource)
            let renderedMarkdown = try MarkdownDocumentConverter.attributedString(from: markdownSource)
            let renderedText = renderedMarkdown.string as NSString
            let titleRange = renderedText.range(of: "Rendered Title")
            let boldRange = renderedText.range(of: "Bold text")
            let titleFont = renderedMarkdown.attribute(.font, at: titleRange.location, effectiveRange: nil) as? NSFont
            let boldFont = renderedMarkdown.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
            var hasMarkdownTable = false
            renderedMarkdown.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: renderedMarkdown.length)) { value, _, _ in
                if let style = value as? NSParagraphStyle,
                   style.textBlocks.contains(where: { $0 is NSTextTableBlock }) {
                    hasMarkdownTable = true
                }
            }
            guard titleRange.location != NSNotFound, boldRange.location != NSNotFound,
                  titleFont?.pointSize == 24, boldFont?.fontDescriptor.symbolicTraits.contains(.bold) == true,
                  renderedText.contains("• Item one"), renderedText.contains("1. First"),
                  renderedText.contains("let answer = 42"), hasMarkdownTable,
                  !renderedText.contains("**"), !renderedText.contains("```"),
                  !renderedText.contains("| ---") else {
                throw NSError(domain: "ProductSelfTest", code: 12)
            }
            let markdownPDF = output.appendingPathComponent("rendered.pdf")
            try DocumentConverter.convert(source: markdownSource, destination: markdownPDF)
            guard let markdownDocument = PDFDocument(url: markdownPDF),
                  markdownDocument.string?.contains("Rendered Title") == true,
                  markdownDocument.string?.contains("Apple") == true,
                  try Data(contentsOf: markdownSource) == markdownBytes else {
                throw NSError(domain: "ProductSelfTest", code: 13)
            }

            var csv = "Name,Note,Amount\r\nAlpha,\"hello, world\",12.50\r\nBeta,\"first line\nsecond line\",8.00\r\n"
            for index in 1...80 {
                csv += "Row \(index),\"value, \(index)\",\(index).00\r\n"
            }
            let csvBytes = Data(csv.utf8)
            let csvSource = root.appendingPathComponent("table.csv")
            try csvBytes.write(to: csvSource)
            let csvPDF = output.appendingPathComponent("table.pdf")
            try DocumentConverter.convert(source: csvSource, destination: csvPDF)
            guard let csvDocument = PDFDocument(url: csvPDF), csvDocument.pageCount > 1,
                  let csvText = csvDocument.string,
                  csvText.contains("hello, world"), csvText.contains("first line"),
                  csvText.contains("second line"),
                  (0..<csvDocument.pageCount).allSatisfy({
                      csvDocument.page(at: $0)?.string?.contains("Name") == true
                  }),
                  try Data(contentsOf: csvSource) == csvBytes else {
                throw NSError(domain: "ProductSelfTest", code: 11)
            }

            let image = NSImage(size: NSSize(width: 320, height: 180))
            image.lockFocus()
            NSColor.blue.setFill()
            NSRect(x: 0, y: 0, width: 320, height: 180).fill()
            image.unlockFocus()
            guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "ProductSelfTest", code: 8)
            }
            let imageSource = root.appendingPathComponent("sample.png")
            try png.write(to: imageSource)
            let imagePDF = output.appendingPathComponent("sample.pdf")
            try DocumentConverter.convert(source: imageSource, destination: imagePDF)
            guard let imageDocument = PDFDocument(url: imagePDF), imageDocument.pageCount == 1,
                  let imageBounds = imageDocument.page(at: 0)?.bounds(for: .mediaBox),
                  abs(imageBounds.width - CGFloat(bitmap.pixelsWide)) < 0.5,
                  abs(imageBounds.height - CGFloat(bitmap.pixelsHigh)) < 0.5,
                  try Data(contentsOf: imageSource) == png else {
                throw NSError(domain: "ProductSelfTest", code: 9)
            }

            try FileManager.default.removeItem(at: root)
            print("PASS: app archive, byte preservation, collision handling, feedback template, privacy redaction, default output path, multipage text, DOCX, rendered Markdown, paginated CSV tables, and original-size image conversion")
        } catch {
            FileHandle.standardError.write(Data("SELF TEST FAILED: \(error)\n".utf8))
            Darwin.exit(1)
        }
    }
}
