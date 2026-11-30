import AppKit
import CoreFoundation
import Foundation

enum DocumentConversionError: LocalizedError {
    case unsupportedFormat(String)
    case unreadableText
    case invalidImage
    case invalidCSV
    case emptyCSV
    case renderingFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return L10n.format("error.unsupported_format", ext)
        case .unreadableText:
            return L10n.string("error.unreadable_text")
        case .invalidImage:
            return L10n.string("error.invalid_image")
        case .invalidCSV:
            return L10n.string("error.invalid_csv")
        case .emptyCSV:
            return L10n.string("error.empty_csv")
        case .renderingFailed:
            return L10n.string("error.rendering_failed")
        }
    }
}

enum DocumentConverter {
    static let supportedExtensions = [
        "bmp", "csv", "doc", "docx", "gif", "heic", "heif", "jpeg", "jpg",
        "log", "md", "markdown", "odt", "png", "rtf", "rtfd", "text",
        "tif", "tiff", "txt", "webp"
    ]

    private static let imageExtensions: Set<String> = [
        "bmp", "gif", "heic", "heif", "jpeg", "jpg", "png", "tif", "tiff", "webp"
    ]
    private static let textExtensions: Set<String> = ["log", "text", "txt"]

    static func convert(source: URL, destination: URL) throws {
        let ext = source.pathExtension.lowercased()
        if Self.imageExtensions.contains(ext) {
            guard let image = NSImage(contentsOf: source), !image.representations.isEmpty,
                  image.size.width > 0, image.size.height > 0 else {
                throw DocumentConversionError.invalidImage
            }
            try render(image: image, to: destination)
            return
        }
        if ext == "csv" {
            try CSVDocumentConverter.convert(source: source, destination: destination)
            return
        }

        let content: NSAttributedString
        if ext == "md" || ext == "markdown" {
            content = try MarkdownDocumentConverter.attributedString(from: source)
        } else if Self.textExtensions.contains(ext) {
            content = try loadPlainText(from: source)
        } else {
            let documentType: NSAttributedString.DocumentType
            switch ext {
            case "doc": documentType = .docFormat
            case "docx": documentType = .officeOpenXML
            case "odt": documentType = .openDocument
            case "rtf": documentType = .rtf
            case "rtfd": documentType = .rtfd
            default: throw DocumentConversionError.unsupportedFormat(ext.isEmpty ? L10n.string("error.no_extension") : ext)
            }
            var attributes: NSDictionary?
            content = try NSAttributedString(
                url: source,
                options: [.documentType: documentType],
                documentAttributes: &attributes
            )
        }
        try render(text: content, to: destination)
    }

    private static func loadPlainText(from source: URL) throws -> NSAttributedString {
        NSAttributedString(string: try loadTextString(from: source), attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.black
        ])
    }

    static func loadTextString(from source: URL) throws -> String {
        let data = try Data(contentsOf: source)
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(1586)
        ))
        let encodings: [String.Encoding] = [.utf8, .utf16, gb18030]
        for encoding in encodings {
            if let text = String(data: data, encoding: encoding) {
                return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
            }
        }
        throw DocumentConversionError.unreadableText
    }

    private static func makePrintInfo(destination: URL) -> NSPrintInfo {
        let printInfo = NSPrintInfo()
        printInfo.paperSize = NSSize(width: 595.28, height: 841.89)
        printInfo.topMargin = 40
        printInfo.bottomMargin = 40
        printInfo.leftMargin = 40
        printInfo.rightMargin = 40
        printInfo.horizontalPagination = .fit
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = destination
        return printInfo
    }

    private static func render(text: NSAttributedString, to destination: URL) throws {
        let succeeded = onMainThread {
            let printInfo = makePrintInfo(destination: destination)
            let width = printInfo.paperSize.width - printInfo.leftMargin - printInfo.rightMargin
            let pageHeight = printInfo.paperSize.height - printInfo.topMargin - printInfo.bottomMargin
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: pageHeight))
            textView.isEditable = false
            textView.isSelectable = false
            textView.drawsBackground = false
            textView.textContainerInset = .zero
            textView.isHorizontallyResizable = false
            textView.isVerticallyResizable = true
            textView.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            textView.textContainer?.widthTracksTextView = true
            textView.textContainer?.lineFragmentPadding = 0
            textView.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            textView.textStorage?.setAttributedString(text)
            if let layoutManager = textView.layoutManager, let container = textView.textContainer {
                layoutManager.ensureLayout(for: container)
                let contentHeight = ceil(layoutManager.usedRect(for: container).height)
                textView.setFrameSize(NSSize(width: width, height: max(pageHeight, contentHeight)))
            }
            printInfo.verticalPagination = .automatic
            return runPrintOperation(view: textView, printInfo: printInfo)
        }
        try validateOutput(destination, succeeded: succeeded)
    }

    private static func render(image: NSImage, to destination: URL) throws {
        let succeeded = onMainThread {
            let pixelWidth = image.representations.map(\.pixelsWide).max() ?? 0
            let pixelHeight = image.representations.map(\.pixelsHigh).max() ?? 0
            let pageSize = pixelWidth > 0 && pixelHeight > 0
                ? NSSize(width: pixelWidth, height: pixelHeight)
                : image.size
            var mediaBox = CGRect(origin: .zero, size: pageSize)
            guard let context = CGContext(destination as CFURL, mediaBox: &mediaBox, nil) else {
                return false
            }
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(
                in: NSRect(origin: .zero, size: pageSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
            return true
        }
        try validateOutput(destination, succeeded: succeeded)
    }

    private static func runPrintOperation(view: NSView, printInfo: NSPrintInfo) -> Bool {
        let operation = NSPrintOperation(view: view, printInfo: printInfo)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        return operation.run()
    }

    private static func onMainThread(_ work: @escaping () -> Bool) -> Bool {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }

    private static func validateOutput(_ destination: URL, succeeded: Bool) throws {
        guard succeeded, let handle = try? FileHandle(forReadingFrom: destination) else {
            throw DocumentConversionError.renderingFailed
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 5), header == Data("%PDF-".utf8) else {
            throw DocumentConversionError.renderingFailed
        }
    }
}
