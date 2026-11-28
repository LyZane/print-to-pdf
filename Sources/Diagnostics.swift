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
            return text.isEmpty ? "暂无应用日志。" : text
        }
    }

    static func redact(_ text: String) -> String {
        var result = text
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let replacements = [
            AppModel.spoolRoot.path: "<打印中转目录>",
            home: "<用户目录>",
            NSUserName(): "<用户名>"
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
    static func generate(outputFolder: URL?, launchAtLogin: Bool, printerInstalled: Bool) -> String {
        let manager = FileManager.default
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        let bundleID = Bundle.main.bundleIdentifier ?? "未知"
        let spool = AppModel.userSpoolURL
        let pendingCount = (try? manager.contentsOfDirectory(at: spool, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "pdf" }.count) ?? 0
        let outputState = outputFolder.map {
            "已配置；存在=\(manager.fileExists(atPath: $0.path) ? "是" : "否")；可写=\(manager.isWritableFile(atPath: $0.path) ? "是" : "否")"
        } ?? "未配置"

        var sections: [String] = []
        sections.append("""
        Print To PDF 诊断报告
        生成时间：\(ISO8601DateFormatter().string(from: Date()))
        说明：本报告不包含 PDF 内容。用户目录、中转目录和用户名已隐去；错误信息仍可能含有文档名，请发送前检查。

        [应用与系统]
        应用版本：\(version) (\(build))
        Bundle ID：\(bundleID)
        系统版本：\(ProcessInfo.processInfo.operatingSystemVersionString)
        设备型号：\(hardwareModel())
        运行架构：\(architecture())
        处理器数量：\(ProcessInfo.processInfo.processorCount)
        内存字节数：\(ProcessInfo.processInfo.physicalMemory)
        登录启动：\(launchAtLogin ? "开启" : "关闭")
        """)
        sections.append("""
        [文件交接]
        输出目录：\(outputState)
        中转目录：存在=\(manager.fileExists(atPath: spool.path) ? "是" : "否")；可读=\(manager.isReadableFile(atPath: spool.path) ? "是" : "否")；可写=\(manager.isWritableFile(atPath: spool.path) ? "是" : "否")
        待归档 PDF 数：\(pendingCount)
        界面打印机状态：\(printerInstalled ? "已安装" : "未安装")
        系统后端：\(fileDescription("/usr/libexec/cups/backend/printtopdf"))
        """)

        let commands: [(String, String, [String])] = [
            ("CUPS 调度器", "/usr/bin/lpstat", ["-r"]),
            ("打印机 URI", "/usr/bin/lpstat", ["-v", AppModel.printerName]),
            ("打印机状态", "/usr/bin/lpstat", ["-p", AppModel.printerName, "-l"]),
            ("打印机选项", "/usr/bin/lpoptions", ["-p", AppModel.printerName, "-l"]),
            ("CUPS 版本", "/usr/bin/cups-config", ["--version"])
        ]
        for (title, executable, arguments) in commands {
            let result = command(executable: executable, arguments: arguments)
            let output = DiagnosticLogger.redact(result.output)
            sections.append("[\(title)]\n退出码：\(result.status)\n\(output.isEmpty ? "无输出" : output)")
        }

        sections.append("[最近打印后端事件]\n\(backendEvents())")
        sections.append("[最近应用日志]\n\(DiagnosticLogger.recentText())")
        return sections.joined(separator: "\n\n")
    }

    private static func backendEvents() -> String {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: AppModel.userSpoolURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: []
        ) else { return "无法读取后端事件目录。" }

        let events = files.filter {
            $0.lastPathComponent.hasPrefix(".printtopdf-diagnostic-") && $0.lastPathComponent.hasSuffix(".log")
        }.sorted {
            let left = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let right = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return left > right
        }

        if events.count > 30 {
            for url in events.dropFirst(30) { try? manager.removeItem(at: url) }
        }
        let retained = Array(events.prefix(30))
        let expiration = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        var texts: [String] = []
        for url in retained {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            if let modified = values?.contentModificationDate, modified < expiration {
                try? manager.removeItem(at: url)
                continue
            }
            let descriptor = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
                guard let pointer else { return -1 }
                return Darwin.open(pointer, O_RDONLY | O_NOFOLLOW)
            }
            guard descriptor >= 0 else { continue }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            let data = (try? handle.read(upToCount: 16 * 1024)) ?? Data()
            let text = String(decoding: data, as: UTF8.self)
            texts.append("--- \(url.lastPathComponent) ---\n\(DiagnosticLogger.redact(text))")
        }
        return texts.isEmpty ? "暂无后端事件。新安装的后端会在每次打印后记录结果。" : texts.joined(separator: "\n\n")
    }

    private static func fileDescription(_ path: String) -> String {
        let manager = FileManager.default
        guard manager.fileExists(atPath: path) else { return "不存在" }
        guard let attributes = try? manager.attributesOfItem(atPath: path) else { return "存在，但无法读取属性" }
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let owner = attributes[.ownerAccountName] as? String ?? "未知"
        let group = attributes[.groupOwnerAccountName] as? String ?? "未知"
        return "存在；权限=\(String(permissions, radix: 8))；所有者=\(owner):\(group)；可执行=\(manager.isExecutableFile(atPath: path) ? "是" : "否")"
    }

    private static func hardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "未知" }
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
        return "未知"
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
