import Darwin
import Foundation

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

            try FileManager.default.removeItem(at: root)
            print("PASS: app archive, byte preservation, collision handling, feedback template, privacy redaction, and default output path")
        } catch {
            FileHandle.standardError.write(Data("SELF TEST FAILED: \(error)\n".utf8))
            Darwin.exit(1)
        }
    }
}
