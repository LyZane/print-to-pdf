import Darwin
import Foundation

struct SystemCommandResult {
    let status: Int32
    let output: String
}

/// Runs a system tool to completion with stdin closed, so no tool can wait for a terminal prompt.
enum SystemCommand {
    private final class CollectedOutput {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        func take() -> Data {
            lock.lock()
            defer { lock.unlock() }
            let value = data
            data = Data()
            return value
        }
    }

    @discardableResult
    static func run(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval = PrinterRegistration.maximumCommandSeconds
    ) -> SystemCommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe

        let collected = CollectedOutput()
        let reader = DispatchQueue(label: "com.printtopdf.command-output")
        reader.async { collected.append(pipe.fileHandleForReading.readDataToEndOfFile()) }
        do {
            try process.run()
        } catch {
            return SystemCommandResult(status: -1, output: error.localizedDescription)
        }
        let exited = DispatchGroup()
        exited.enter()
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            exited.leave()
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        reader.sync {}
        return SystemCommandResult(
            status: process.terminationStatus,
            output: String(decoding: collected.take(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

/// The CUPS queue named Print_To_PDF as it is currently registered on this Mac.
struct PrinterQueue: Equatable {
    enum Ownership { case current, legacy, foreign }
    static let stoppedState: Int32 = 5

    let deviceURI: String
    let makeAndModel: String
    let state: Int32?
    let ownership: Ownership

    var port: UInt16? { PrinterRegistration.port(of: deviceURI) }
    var isPaused: Bool { state == Self.stoppedState }
}

enum PrinterRegistration {
    static let printerName = "Print_To_PDF"
    static let displayName = "Print To PDF"
    static let website = "https://print-to-pdf.app"
    static let legacyDeviceURI = "printtopdf:"
    static let resourcePath = "/ipp/print"
    static let iconPlaceholder = "@PRINT_TO_PDF_PRINTER_ICON@"
    static let iconFileName = "Printer Icon.icns"
    static let maximumCommandSeconds: TimeInterval = 30
    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    // MARK: Reading the current queue

    /// Asks CUPS for the queue: `lpstat` decides whether it exists and `lpoptions` describes it.
    static func detectQueue() -> PrinterQueue? {
        let status = SystemCommand.run("/usr/bin/lpstat", ["-v", printerName])
        guard status.status == 0, let uri = deviceURI(fromLpstat: status.output) else { return nil }
        var options = options(fromLpoptions: SystemCommand.run("/usr/bin/lpoptions", ["-p", printerName]).output)
        if options["printer-make-and-model"] == nil, let model = modelFromPPD() {
            options["printer-make-and-model"] = model
        }
        return queue(deviceURI: uri, options: options)
    }

    static func queue(deviceURI: String, options: [String: String]) -> PrinterQueue {
        let model = options["printer-make-and-model"] ?? ""
        return PrinterQueue(
            deviceURI: deviceURI,
            makeAndModel: model,
            state: options["printer-state"].flatMap(Int32.init),
            ownership: ownership(deviceURI: deviceURI, makeAndModel: model)
        )
    }

    /// `lpstat -v` prefixes the device URI with localized text, so the URI is located by its scheme.
    static func deviceURI(fromLpstat text: String) -> String? {
        guard let separator = text.range(of: "://") else {
            guard let legacy = text.range(of: legacyDeviceURI) else { return nil }
            return String(text[legacy.lowerBound...].prefix { !$0.isWhitespace })
        }
        var start = separator.lowerBound
        while start > text.startIndex {
            let previous = text.index(before: start)
            guard text[previous].isLetter || text[previous].isNumber || "+-.".contains(text[previous]) else { break }
            start = previous
        }
        return String(text[start...].prefix { !$0.isWhitespace })
    }

    static func options(fromLpoptions text: String) -> [String: String] {
        var tokens: [String] = []
        var token = ""
        var started = false
        var quoted = false
        func flush() {
            guard started else { return }
            tokens.append(token)
            token = ""
            started = false
        }
        for character in text {
            if quoted {
                if character == "'" {
                    quoted = false
                } else {
                    token.append(character)
                }
            } else if character == "'" {
                quoted = true
                started = true
            } else if character.isWhitespace {
                flush()
            } else {
                token.append(character)
                started = true
            }
        }
        flush()

        var options: [String: String] = [:]
        for item in tokens {
            guard let equals = item.firstIndex(of: "=") else { continue }
            options[String(item[..<equals])] = String(item[item.index(after: equals)...])
        }
        return options
    }

    static func ownership(deviceURI: String, makeAndModel: String) -> PrinterQueue.Ownership {
        let isOurs = makeAndModel == displayName || makeAndModel == displayName + " " + displayName
        if isCurrentDeviceURI(deviceURI) {
            return isOurs ? .current : .foreign
        }
        if deviceURI == legacyDeviceURI, isOurs {
            return .legacy
        }
        return .foreign
    }

    static func isCurrentDeviceURI(_ uri: String) -> Bool {
        guard let components = URLComponents(string: uri), components.scheme == "ipp",
              let host = components.host, loopbackHosts.contains(host),
              let port = components.port, port > 0, port <= Int(UInt16.max),
              components.percentEncodedPath == resourcePath else { return false }
        return true
    }

    static func port(of deviceURI: String) -> UInt16? {
        guard isCurrentDeviceURI(deviceURI), let port = URLComponents(string: deviceURI)?.port else { return nil }
        return UInt16(port)
    }

    static func deviceURI(port: UInt16) -> String {
        "ipp://127.0.0.1:" + String(port) + resourcePath
    }

    private static func modelFromPPD() -> String? {
        guard let text = try? String(contentsOfFile: "/etc/cups/ppd/" + printerName + ".ppd", encoding: .utf8) else {
            return nil
        }
        for line in text.split(whereSeparator: { $0.isNewline }) where line.hasPrefix("*NickName:") {
            let value = line.dropFirst("*NickName:".count).trimmingCharacters(in: .whitespaces)
            return value.trimmingCharacters(in: CharacterSet(charactersIn: String(Character(UnicodeScalar(UInt8(34))))))
        }
        return nil
    }

    // MARK: Changing the queue

    static func installArguments(port: UInt16, ppdPath: String, location: String) -> [String] {
        [
            "-p", printerName,
            "-E",
            "-v", deviceURI(port: port),
            "-P", ppdPath,
            "-D", displayName,
            "-L", location,
            "-o", "printer-is-shared=false"
        ]
    }

    static let resumeArguments = ["-p", printerName, "-E"]
    static let uninstallArguments = ["-x", printerName]

    static func renderPPD(template: String, iconPath: String) -> String {
        template.replacingOccurrences(of: iconPlaceholder, with: iconPath)
    }

    /// Keeps the printer icon outside the app bundle so System Settings can show it after the app moves.
    static func installPrinterIcon(bundle: Bundle, directory: URL) throws -> String {
        guard let source = bundle.url(forResource: "AppIcon", withExtension: "icns") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(iconFileName)
        if manager.fileExists(atPath: destination.path) {
            try manager.removeItem(at: destination)
        }
        try manager.copyItem(at: source, to: destination)
        return destination.path
    }

    static func writePPD(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("printtopdf-" + UUID().uuidString + ".ppd")
        try Data(contents.utf8).write(to: url, options: .atomic)
        return url
    }

    static func currentUserIsAdmin() -> Bool {
        guard let adminGroup = getgrnam("admin") else { return false }
        let adminGID = adminGroup.pointee.gr_gid
        var capacity: Int32 = 16
        for _ in 0...3 {
            var groups = [gid_t](repeating: 0, count: Int(capacity))
            if getgrouplist(NSUserName(), Int32(bitPattern: getgid()), &groups, &capacity) >= 0 {
                return groups.prefix(Int(capacity)).contains(adminGID)
            }
            if capacity <= Int32(groups.count) {
                return false
            }
        }
        return false
    }
}

/// File names for received print jobs, kept identical to the ones the former CUPS backend produced.
enum PrintJobFile {
    static let fallbackTitle = "Document"
    static let maximumTitleLength = 80
    private static let forbidden: Set<Character> = [
        "/", ":", "*", "?", "<", ">", "|", Character(UnicodeScalar(UInt8(34)))
    ]

    static func sanitizedTitle(_ title: String) -> String {
        let printable = String(title.unicodeScalars.filter { $0.value > 0x1F && $0.value != 0x7F })
        let replaced = String(printable.map { forbidden.contains($0) ? "_" : $0 })
        let trimmed = replaced.replacingOccurrences(of: "^ +| +$", with: "", options: .regularExpression)
        return String(trimmed.prefix(maximumTitleLength))
    }

    /// CUPS' IPP backend forwards each job as "<job id> - <title>"; other clients send only a title.
    static func submittedTitle(_ jobName: String) -> (jobID: Int32?, title: String) {
        guard let separator = jobName.range(of: " - ") else { return (nil, jobName) }
        let number = jobName[jobName.startIndex..<separator.lowerBound]
        guard !number.isEmpty, number.count <= 9, number.allSatisfy({ $0.isASCII && $0.isNumber }),
              let jobID = Int32(number) else {
            return (nil, jobName)
        }
        return (jobID, String(jobName[separator.upperBound...]))
    }

    static func fileName(title: String, jobID: Int32, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let safe = sanitizedTitle(title)
        return formatter.string(from: date) + " " + (safe.isEmpty ? fallbackTitle : safe) + " (" + String(jobID) + ").pdf"
    }
}
