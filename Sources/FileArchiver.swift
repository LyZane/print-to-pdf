import AppKit
import Darwin
import Foundation
import PDFKit

struct ArchiveSummary {
    let saved: [URL]
    let errors: [String]
    let limitReached: Bool

    init(saved: [URL], errors: [String], limitReached: Bool = false) {
        self.saved = saved
        self.errors = errors
        self.limitReached = limitReached
    }
}

enum FileArchiver {
    static func archivePDFs(spool: URL, destination: URL, quota: UsageQuota? = nil) -> ArchiveSummary {
        let manager = FileManager.default
        var saved: [URL] = []
        var errors: [String] = []
        var limitReached = false

        do {
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return ArchiveSummary(saved: [], errors: [L10n.format("error.create_output_folder", error.localizedDescription)])
        }

        let files: [URL]
        do {
            files = try manager.contentsOfDirectory(
                at: spool,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            return ArchiveSummary(saved: [], errors: [L10n.format("error.read_print_jobs", error.localizedDescription)])
        }

        for source in files where source.pathExtension.lowercased() == "pdf" {
            let reservation: UsageReservation?
            if let quota {
                guard let allowed = quota.reserve() else {
                    limitReached = true
                    break
                }
                reservation = allowed
            } else {
                reservation = nil
            }
            let target = uniqueDestination(for: source, in: destination)
            do {
                do {
                    try manager.moveItem(at: source, to: target)
                } catch {
                    try manager.copyItem(at: source, to: target)
                    try manager.removeItem(at: source)
                }
                saved.append(target)
                if let reservation { quota?.commit(reservation) }
            } catch {
                if let reservation { quota?.cancel(reservation) }
                errors.append("\(source.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        return ArchiveSummary(saved: saved, errors: errors, limitReached: limitReached)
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
    @MainActor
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

            let quotaSuite = "ProductSelfTest.Quota.\(UUID().uuidString)"
            let quotaDefaults = try unwrap(UserDefaults(suiteName: quotaSuite))
            quotaDefaults.removePersistentDomain(forName: quotaSuite)
            defer { quotaDefaults.removePersistentDomain(forName: quotaSuite) }
            var quotaNow = Date()
            let quota = UsageQuota(defaults: quotaDefaults, now: { quotaNow })
            let cancelled = try unwrap(quota.reserve())
            quota.cancel(cancelled)
            let first = try unwrap(quota.reserve())
            let second = try unwrap(quota.reserve())
            guard quota.currentRemaining == 0, quota.reserve() == nil else {
                throw NSError(domain: "ProductSelfTest", code: 17)
            }
            quota.cancel(first)
            let replacement = try unwrap(quota.reserve())
            quota.commit(second)
            quota.commit(replacement)
            guard quota.currentRemaining == 0 else {
                throw NSError(domain: "ProductSelfTest", code: 18)
            }
            quota.setEntitlement(lifetime: true, subscriptionExpiration: nil)
            quota.commit(try unwrap(quota.reserve()))
            quota.setEntitlement(lifetime: false, subscriptionExpiration: nil)
            quota.setEntitlement(lifetime: false, subscriptionExpiration: quotaNow.addingTimeInterval(60))
            guard quota.currentIsUnlimited else {
                throw NSError(domain: "ProductSelfTest", code: 23)
            }
            quotaNow = quotaNow.addingTimeInterval(120)
            guard !quota.currentIsUnlimited else {
                throw NSError(domain: "ProductSelfTest", code: 24)
            }
            quotaNow = try unwrap(Calendar.current.date(byAdding: .day, value: 1, to: quotaNow))
            guard quota.currentRemaining == 2 else {
                throw NSError(domain: "ProductSelfTest", code: 19)
            }

            let limitedSpool = root.appendingPathComponent("limited-spool")
            let limitedOutput = root.appendingPathComponent("limited-output")
            try FileManager.default.createDirectory(at: limitedSpool, withIntermediateDirectories: true)
            for index in 1...3 {
                try bytes.write(to: limitedSpool.appendingPathComponent("job-\(index).pdf"))
            }
            let limited = FileArchiver.archivePDFs(spool: limitedSpool, destination: limitedOutput, quota: quota)
            guard limited.saved.count == 2, limited.limitReached,
                  try FileManager.default.contentsOfDirectory(atPath: limitedSpool.path).count == 1 else {
                throw NSError(domain: "ProductSelfTest", code: 20)
            }
            quota.setEntitlement(lifetime: true, subscriptionExpiration: nil)
            let unlocked = FileArchiver.archivePDFs(spool: limitedSpool, destination: limitedOutput, quota: quota)
            guard unlocked.saved.count == 1, !unlocked.limitReached,
                  try FileManager.default.contentsOfDirectory(atPath: limitedSpool.path).isEmpty else {
                throw NSError(domain: "ProductSelfTest", code: 21)
            }

            let description = "No file after printing"
            let feedback = FeedbackEmail.body(description: description, diagnosticsAttached: true)
            guard feedback.contains(L10n.string("feedback.mail.user_section")),
                  feedback.contains(L10n.format("feedback.mail.description", description)),
                  feedback.contains(L10n.string("feedback.mail.analysis_section")),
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
            guard AppInfo.shortVersion != L10n.string("app.unknown_version"), AppInfo.releaseDate != L10n.string("app.unknown") else {
                throw NSError(domain: "ProductSelfTest", code: 14)
            }
            let localizedSettingsTitles = [
                "en": "Settings", "zh-Hans": "设置", "zh-Hant": "設定", "ja": "設定", "ko": "설정",
                "fr": "Réglages", "de": "Einstellungen", "es": "Ajustes", "pt-BR": "Ajustes",
                "it": "Impostazioni", "ru": "Настройки", "ar": "الإعدادات", "nl": "Instellingen",
                "pl": "Ustawienia", "tr": "Ayarlar", "th": "การตั้งค่า", "vi": "Cài đặt",
                "id": "Pengaturan", "hi": "सेटिंग"
            ]
            for (locale, expectedTitle) in localizedSettingsTitles {
                guard let path = Bundle.main.path(forResource: locale, ofType: "lproj"),
                      let bundle = Bundle(path: path),
                      bundle.localizedString(forKey: "tab.settings", value: nil, table: nil) == expectedTitle,
                      bundle.localizedString(forKey: "status.conversion_progress", value: nil, table: nil).contains("%3$@") else {
                    throw NSError(domain: "ProductSelfTest", code: 15, userInfo: ["locale": locale])
                }
            }
            guard L10n.format("status.conversion_progress", 1, 2, "sample.txt").contains("sample.txt") else {
                throw NSError(domain: "ProductSelfTest", code: 16)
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

            let candidate = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.titled], backing: .buffered, defer: false)
            candidate.title = "Print To PDF"
            let statusBarCandidate = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.titled], backing: .buffered, defer: false)
            statusBarCandidate.title = "Item-0"
            guard AppDelegate.findMainWindow(in: [statusBarCandidate, candidate]) === candidate,
                  AppDelegate.findMainWindow(in: [statusBarCandidate]) == nil else {
                throw NSError(domain: "ProductSelfTest", code: 25)
            }

            try verifyPrinterRegistration()
            try verifyPrintServer(root: root)

            try FileManager.default.removeItem(at: root)
            print("PASS: app archive, daily quota, Pro unlock, byte preservation, collision handling, feedback template, privacy redaction, default output path, 19-language resource loading, multipage text, DOCX, rendered Markdown, paginated CSV tables, original-size image conversion, main window lookup, printer registration parsing, and the IPP print server")
        } catch {
            let failure = error as NSError
            let details = failure.userInfo.sorted { $0.key < $1.key }
                .map { $0.key + "=" + String(describing: $0.value) }
                .joined(separator: " ")
            FileHandle.standardError.write(Data(("SELF TEST FAILED: " + failure.description + " " + details + String(Character(UnicodeScalar(UInt8(10))))).utf8))
            Darwin.exit(1)
        }
    }

    private static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else {
            throw NSError(domain: "ProductSelfTest", code: 22)
        }
        return value
    }
}
