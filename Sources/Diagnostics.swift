import AppKit
import Darwin
import Foundation

enum DiagnosticLogger {
    private static let queue = DispatchQueue(label: "com.printtopdf.diagnostics")
    private static let maximumLogSize: UInt64 = 512 * 1024

    private static var directoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Print To PDF/Diagnostics", isDirectory: true)
    }

    private static var currentLogURL: URL { directoryURL.appendingPathComponent("PrintToPDF.log") }
    private static var previousLogURL: URL { directoryURL.appendingPathComponent("PrintToPDF.previous.log") }

    static func record(_ event: String, details: [String: String] = [:]) {
        queue.async {
            let timestamp = ISO8601DateFormatter().string(from: Date())
            let fields = details.keys.sorted().map { key in
                let value = redact(details[key] ?? "").replacingOccurrences(of: "\n", with: " ")
                return "\(key)=\(value)"
            }
            let line = ([timestamp, event] + fields).joined(separator: " | ") + "\n"
            append(Data(line.utf8))
        }
    }

    static func recentText() -> String {
        queue.sync {
            let previous = readTail(previousLogURL, maximumBytes: 64 * 1024)
            let current = readTail(currentLogURL, maximumBytes: 128 * 1024)
            let text = [previous, current].filter { !$0.isEmpty }.joined(separator: "\n")
            return text.isEmpty ? L10n.string("diagnostic.no_app_logs") : text
        }
    }

    static func redact(_ text: String) -> String {
        var result = text
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let replacements = [
            home: L10n.string("diagnostic.redacted_home"),
            NSUserName(): L10n.string("diagnostic.redacted_username")
        ]
        for (source, replacement) in replacements where !source.isEmpty {
            result = result.replacingOccurrences(of: source, with: replacement)
        }
        return result
    }

    private static func append(_ data: Data) {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let size = (try? manager.attributesOfItem(atPath: currentLogURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
            if size > maximumLogSize {
                try? manager.removeItem(at: previousLogURL)
                try? manager.moveItem(at: currentLogURL, to: previousLogURL)
            }
            if !manager.fileExists(atPath: currentLogURL.path) {
                manager.createFile(atPath: currentLogURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: currentLogURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            return
        }
    }

    private static func readTail(_ url: URL, maximumBytes: UInt64) -> String {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            try handle.seek(toOffset: size > maximumBytes ? size - maximumBytes : 0)
            let data = handle.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return ""
        }
    }
}

enum DiagnosticReporter {
    static func generate(
        outputFolder: URL?,
        launchAtLogin: Bool,
        printerInstalled: Bool,
        printServerPort: UInt16?,
        jobEvents: [IPPPrintJobEvent]
    ) -> String {
        let manager = FileManager.default
        let unknown = L10n.string("app.unknown")
        let yes = L10n.string("diagnostic.yes")
        let no = L10n.string("diagnostic.no")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? unknown
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? unknown
        let bundleID = Bundle.main.bundleIdentifier ?? unknown
        let pending = AppModel.pendingURL
        let pendingCount = (try? manager.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "pdf" }.count) ?? 0
        let printServerAddress = printServerPort.map { "127.0.0.1:" + String($0) } ?? L10n.string("diagnostic.off")
        let outputState = outputFolder.map {
            L10n.format(
                "diagnostic.output_state", manager.fileExists(atPath: $0.path) ? yes : no,
                manager.isWritableFile(atPath: $0.path) ? yes : no
            )
        } ?? L10n.string("diagnostic.not_configured")

        var sections: [String] = []
        sections.append("""
        \(L10n.string("diagnostic.report_title"))
        \(L10n.format("diagnostic.generated_at", ISO8601DateFormatter().string(from: Date())))
        \(L10n.string("diagnostic.privacy_explanation"))

        [\(L10n.string("diagnostic.app_and_system"))]
        \(L10n.format("diagnostic.app_version", "\(version) (\(build))"))
        Bundle ID: \(bundleID)
        \(L10n.format("diagnostic.system_version", ProcessInfo.processInfo.operatingSystemVersionString))
        \(L10n.format("diagnostic.device_model", hardwareModel()))
        \(L10n.format("diagnostic.architecture", architecture()))
        \(L10n.format("diagnostic.processor_count", ProcessInfo.processInfo.processorCount))
        \(L10n.format("diagnostic.memory_bytes", ProcessInfo.processInfo.physicalMemory))
        \(L10n.format("diagnostic.login_launch", L10n.string(launchAtLogin ? "diagnostic.on" : "diagnostic.off")))
        """)
        sections.append("""
        [\(L10n.string("diagnostic.file_handoff"))]
        \(L10n.format("diagnostic.output_folder", outputState))
        \(L10n.format(
            "diagnostic.pending_state", manager.fileExists(atPath: pending.path) ? yes : no,
            manager.isReadableFile(atPath: pending.path) ? yes : no,
            manager.isWritableFile(atPath: pending.path) ? yes : no
        ))
        \(L10n.format("diagnostic.pending_pdfs", pendingCount))
        \(L10n.format("diagnostic.ui_printer_status", L10n.string(printerInstalled ? "diagnostic.installed" : "diagnostic.not_installed")))
        \(L10n.format("diagnostic.print_server", printServerAddress))
        """)

        let commands: [(String, String, [String])] = [
            (L10n.string("diagnostic.cups_scheduler"), "/usr/bin/lpstat", ["-r"]),
            (L10n.string("diagnostic.printer_uri"), "/usr/bin/lpstat", ["-v", AppModel.printerName]),
            (L10n.string("diagnostic.printer_status"), "/usr/bin/lpstat", ["-p", AppModel.printerName, "-l"]),
            (L10n.string("diagnostic.printer_options"), "/usr/bin/lpoptions", ["-p", AppModel.printerName, "-l"]),
            (L10n.string("diagnostic.cups_version"), "/usr/bin/cups-config", ["--version"])
        ]
        for (title, executable, arguments) in commands {
            let result = command(executable: executable, arguments: arguments)
            let output = DiagnosticLogger.redact(result.output)
            sections.append("[\(title)]\n\(L10n.format("diagnostic.exit_code", result.status))\n\(output.isEmpty ? L10n.string("diagnostic.no_output") : output)")
        }

        sections.append("[\(L10n.string("diagnostic.recent_print_jobs"))]\n\(printJobText(jobEvents))")
        sections.append("[\(L10n.string("diagnostic.recent_app_logs"))]\n\(DiagnosticLogger.recentText())")
        return sections.joined(separator: "\n\n")
    }

    private static func printJobText(_ events: [IPPPrintJobEvent]) -> String {
        guard !events.isEmpty else { return L10n.string("diagnostic.no_print_jobs") }
        let formatter = ISO8601DateFormatter()
        return events.map { event in
            formatter.string(from: event.timestamp) + " | job_id=" + String(event.jobID)
                + " | result=" + event.result + " | pdf_bytes=" + String(event.byteCount)
        }.joined(separator: "\n")
    }

    private static func hardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return L10n.string("app.unknown") }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    private static func architecture() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return L10n.string("app.unknown")
        #endif
    }

    private static func command(executable: String, arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
