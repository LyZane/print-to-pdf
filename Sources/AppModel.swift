import AppKit
import Foundation
import UniformTypeIdentifiers
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    nonisolated static let printerName = "Print_To_PDF"
    nonisolated static let spoolRoot = URL(fileURLWithPath: "/Users/Shared/Print To PDF", isDirectory: true)
    nonisolated static var userSpoolURL: URL { spoolRoot.appendingPathComponent(NSUserName(), isDirectory: true) }
    nonisolated static var defaultOutputFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
            .appendingPathComponent("PrintToPDF", isDirectory: true)
    }

    @Published var outputFolder: URL?
    @Published var statusMessage = L10n.string("status.preparing")
    @Published var printerInstalled = false
    @Published var isBusy = false
    @Published var launchAtLogin = false
    @Published var isConvertingDocuments = false
    @Published var documentConversionMessage = L10n.string("conversion.original_preserved")
    @Published var documentConversionHasError = false
    @Published var documentConversionSucceeded = false
    @Published var documentConversionLimitReached = false
    @Published var showingMembership = false

    private let defaults = UserDefaults.standard
    nonisolated private let monitorQueue = DispatchQueue(label: "com.printtopdf.archiver")
    private var monitorSource: DispatchSourceFileSystemObject?
    private var monitorTimer: DispatchSourceTimer?
    private var directoryDescriptor: Int32 = -1
    private var membershipPromptDay: TimeInterval?

    private init() {
        let purchases = PurchaseManager.shared
        purchases.onEntitlementChanged = { [weak self] in
            guard let self, purchases.isUnlimited else { return }
            self.membershipPromptDay = nil
            self.showingMembership = false
            self.statusMessage = L10n.string("membership.purchase_success")
            self.scheduleProcessing()
        }
        purchases.start()
        var defaultFolderError: String?
        if let path = defaults.string(forKey: "OutputFolder"), !path.isEmpty {
            outputFolder = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            do {
                try FileManager.default.createDirectory(at: Self.defaultOutputFolder, withIntermediateDirectories: true)
                outputFolder = Self.defaultOutputFolder
                defaults.set(Self.defaultOutputFolder.path, forKey: "OutputFolder")
                DiagnosticLogger.record("output_folder.defaulted")
            } catch {
                defaultFolderError = L10n.format("error.default_folder", error.localizedDescription)
                DiagnosticLogger.record("output_folder.default_failed", details: ["error": error.localizedDescription])
            }
        }
        launchAtLogin = defaults.bool(forKey: "LaunchAtLogin")
        DiagnosticLogger.record("app.started", details: [
            "output_configured": outputFolder == nil ? "no" : "yes",
            "launch_at_login": launchAtLogin ? "yes" : "no"
        ])
        if launchAtLogin {
            try? LoginItemManager.setEnabled(true, bundleURL: Bundle.main.bundleURL)
        }
        prepareSpool()
        startMonitoring()
        refreshPrinterStatus()
        scheduleProcessing()
        if outputFolder == nil {
            statusMessage = defaultFolderError ?? L10n.string("status.select_output")
        } else if statusMessage == L10n.string("status.preparing") {
            statusMessage = L10n.string(printerInstalled ? "status.printer_ready" : "status.printer_missing")
        }
    }

    func chooseDocuments() {
        let panel = NSOpenPanel()
        panel.title = L10n.string("panel.documents.title")
        panel.message = L10n.string("panel.documents.message")
        panel.prompt = L10n.string("panel.documents.prompt")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = outputFolder ?? FileManager.default.homeDirectoryForCurrentUser
        panel.allowedContentTypes = DocumentConverter.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        convertDocuments(panel.urls)
    }

    func convertDroppedFiles(_ providers: [NSItemProvider]) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                defer { group.leave() }
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            self.convertDocuments(urls.sorted { $0.path < $1.path })
        }
    }

    private func convertDocuments(_ urls: [URL]) {
        guard !isConvertingDocuments else {
            documentConversionMessage = L10n.string("status.conversion_in_progress")
            documentConversionHasError = false
            documentConversionSucceeded = false
            documentConversionLimitReached = false
            return
        }
        guard let destination = outputFolder else {
            documentConversionMessage = L10n.string("status.select_output")
            documentConversionHasError = true
            return
        }
        let sources = urls.filter { $0.isFileURL }
        guard !sources.isEmpty else {
            documentConversionMessage = L10n.string("status.no_files")
            documentConversionHasError = true
            return
        }

        isConvertingDocuments = true
        documentConversionMessage = L10n.string("status.preparing_conversion")
        documentConversionHasError = false
        documentConversionSucceeded = false
        documentConversionLimitReached = false
        DiagnosticLogger.record("document.conversion.started", details: ["count": String(sources.count)])
        DispatchQueue.global(qos: .userInitiated).async {
            let manager = FileManager.default
            let quota = UsageQuota.shared
            var saved: [URL] = []
            var errors: [String] = []
            var limitReached = false
            do {
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                for (index, source) in sources.enumerated() {
                    guard let reservation = quota.reserve() else {
                        limitReached = true
                        break
                    }
                    DispatchQueue.main.async {
                        self.documentConversionMessage = L10n.format(
                            "status.conversion_progress", index + 1, sources.count, source.lastPathComponent
                        )
                    }
                    let accessing = source.startAccessingSecurityScopedResource()
                    let temporary = destination.appendingPathComponent(".\(UUID().uuidString).pdf")
                    do {
                        try DocumentConverter.convert(source: source, destination: temporary)
                        let target = FileArchiver.uniqueDestination(
                            for: source.deletingPathExtension().appendingPathExtension("pdf"),
                            in: destination
                        )
                        try manager.moveItem(at: temporary, to: target)
                        saved.append(target)
                        quota.commit(reservation)
                    } catch {
                        quota.cancel(reservation)
                        try? manager.removeItem(at: temporary)
                        errors.append("\(source.lastPathComponent): \(error.localizedDescription)")
                    }
                    if accessing { source.stopAccessingSecurityScopedResource() }
                }
            } catch {
                errors.append(L10n.format("error.create_output_folder", error.localizedDescription))
            }
            DiagnosticLogger.record("document.conversion.completed", details: [
                "saved_count": String(saved.count),
                "error_count": String(errors.count),
                "limit_reached": limitReached ? "yes" : "no",
                "errors": errors.joined(separator: " | ")
            ])
            DispatchQueue.main.async {
                self.isConvertingDocuments = false
                self.documentConversionHasError = !errors.isEmpty
                self.documentConversionLimitReached = limitReached
                self.documentConversionSucceeded = errors.isEmpty && !limitReached && !saved.isEmpty
                var messages: [String] = []
                if saved.count == 1 {
                    messages.append(L10n.format("status.converted_one", saved[0].lastPathComponent))
                } else if saved.count > 1 {
                    messages.append(L10n.format("status.converted_many", saved.count))
                }
                if let firstError = errors.first {
                    messages.append(errors.count == 1
                        ? L10n.format("status.conversion_failed_one", firstError)
                        : L10n.format("status.conversion_failed_many", errors.count, firstError))
                }
                if limitReached {
                    messages.append(L10n.string("status.daily_limit"))
                    self.presentMembershipIfNeeded()
                }
                self.documentConversionMessage = messages.joined(separator: " ")
                if let latest = saved.last {
                    self.sendNotification(for: latest)
                    self.revealInFinder(file: latest)
                }
            }
        }
    }

    func showMembership() {
        showingMembership = true
        (NSApp.delegate as? AppDelegate)?.showMainWindow()
    }

    private func presentMembershipIfNeeded() {
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        guard membershipPromptDay != today else { return }
        membershipPromptDay = today
        showMembership()
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.title = L10n.string("panel.output.title")
        panel.message = L10n.string("panel.output.message")
        panel.prompt = L10n.string("panel.output.prompt")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = outputFolder ?? FileManager.default.homeDirectoryForCurrentUser
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let selected = panel.url else { return }

        let path = selected.standardizedFileURL.path
        let spoolPath = Self.spoolRoot.standardizedFileURL.path
        if path == spoolPath || path.hasPrefix(spoolPath + "/") {
            statusMessage = L10n.string("status.output_inside_spool")
            DiagnosticLogger.record("output_folder.rejected", details: ["reason": "inside_spool"])
            return
        }
        outputFolder = selected
        defaults.set(selected.path, forKey: "OutputFolder")
        statusMessage = L10n.string("status.output_configured")
        DiagnosticLogger.record("output_folder.configured")
        scheduleProcessing()
    }

    func openOutputFolder() {
        guard let outputFolder else {
            chooseOutputFolder()
            return
        }
        do {
            try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(outputFolder)
        } catch {
            statusMessage = L10n.format("error.open_output_folder", error.localizedDescription)
        }
    }

    func installPrinter() {
        guard outputFolder != nil else {
            statusMessage = L10n.string("status.select_before_install")
            return
        }
        guard let script = Bundle.main.url(forResource: "install", withExtension: "sh"),
              let backend = Bundle.main.url(forResource: "printtopdf", withExtension: nil),
              let ppd = Bundle.main.url(forResource: "printtopdf", withExtension: "ppd"),
              let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") else {
            statusMessage = L10n.string("error.install_components")
            DiagnosticLogger.record("printer.install.failed", details: ["reason": "missing_components"])
            return
        }

        isBusy = true
        statusMessage = L10n.string("status.installing")
        DiagnosticLogger.record("printer.install.started")
        DispatchQueue.global().async {
            let result = Self.runAdministratorScript(
                script: script,
                arguments: [backend.path, ppd.path, icon.path, L10n.string("printer.location")]
            )
            DispatchQueue.main.async {
                self.isBusy = false
                if result.success {
                    self.prepareSpool()
                    self.printerInstalled = true
                    self.statusMessage = L10n.string("status.printer_ready")
                    DiagnosticLogger.record("printer.install.succeeded")
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                        DiagnosticLogger.record("notification.authorization", details: [
                            "granted": granted ? "yes" : "no",
                            "error": error?.localizedDescription ?? "none"
                        ])
                    }
                } else {
                    self.statusMessage = L10n.format("status.install_failed", result.message)
                    DiagnosticLogger.record("printer.install.failed", details: ["message": result.message])
                }
                self.refreshPrinterStatus()
                (NSApp.delegate as? AppDelegate)?.showMainWindow()
            }
        }
    }

    func uninstallPrinter() {
        guard let script = Bundle.main.url(forResource: "uninstall", withExtension: "sh") else {
            statusMessage = L10n.string("error.uninstall_components")
            DiagnosticLogger.record("printer.uninstall.failed", details: ["reason": "missing_component"])
            return
        }
        isBusy = true
        statusMessage = L10n.string("status.uninstalling")
        DiagnosticLogger.record("printer.uninstall.started")
        DispatchQueue.global().async {
            let result = Self.runAdministratorScript(script: script, arguments: [])
            DispatchQueue.main.async {
                self.isBusy = false
                self.printerInstalled = false
                self.statusMessage = result.success
                    ? L10n.string("status.uninstalled")
                    : L10n.format("status.uninstall_failed", result.message)
                DiagnosticLogger.record(result.success ? "printer.uninstall.succeeded" : "printer.uninstall.failed", details: ["message": result.message])
                self.refreshPrinterStatus()
                (NSApp.delegate as? AppDelegate)?.showMainWindow()
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItemManager.setEnabled(enabled, bundleURL: Bundle.main.bundleURL)
            launchAtLogin = enabled
            defaults.set(enabled, forKey: "LaunchAtLogin")
            statusMessage = L10n.string(enabled ? "status.login_enabled" : "status.login_disabled")
            DiagnosticLogger.record("login_item.changed", details: ["enabled": enabled ? "yes" : "no"])
        } catch {
            statusMessage = error.localizedDescription
            DiagnosticLogger.record("login_item.failed", details: ["enabled": enabled ? "yes" : "no", "error": error.localizedDescription])
        }
    }

    func refreshPrinterStatus() {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lpstat")
        process.arguments = ["-v", Self.printerName]
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            let installed = process.terminationStatus == 0 && text.contains("printtopdf:")
            if installed != printerInstalled {
                DiagnosticLogger.record("printer.status.changed", details: ["installed": installed ? "yes" : "no"])
            }
            printerInstalled = installed
        } catch {
            printerInstalled = false
            DiagnosticLogger.record("printer.status.failed", details: ["error": error.localizedDescription])
        }
    }

    private func prepareSpool() {
        do {
            try Self.prepareSpoolDirectory()
            DiagnosticLogger.record("spool.ready")
        } catch {
            statusMessage = L10n.format("error.prepare_spool", error.localizedDescription)
            DiagnosticLogger.record("spool.failed", details: ["error": error.localizedDescription])
        }
    }

    private nonisolated static func prepareSpoolDirectory() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: userSpoolURL, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0o777], ofItemAtPath: userSpoolURL.path)
    }

    private func startMonitoring() {
        directoryDescriptor = Darwin.open(Self.userSpoolURL.path, O_EVTONLY)
        guard directoryDescriptor >= 0 else {
            DiagnosticLogger.record("spool.monitor.failed", details: ["errno": String(errno)])
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: directoryDescriptor,
            eventMask: [.write, .extend, .rename, .attrib],
            queue: monitorQueue
        )
        source.setEventHandler { [weak self] in self?.scheduleProcessing() }
        source.setCancelHandler { [directoryDescriptor] in Darwin.close(directoryDescriptor) }
        monitorSource = source
        source.resume()

        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(2))
        timer.setEventHandler { [weak self] in self?.scheduleProcessing() }
        monitorTimer = timer
        timer.resume()
        DiagnosticLogger.record("spool.monitor.started")
    }

    nonisolated func scheduleProcessing() {
        monitorQueue.async { self.processSpool() }
    }

    nonisolated func processSpool() {
        guard let path = UserDefaults.standard.string(forKey: "OutputFolder"), !path.isEmpty else { return }
        let result = FileArchiver.archivePDFs(
            spool: Self.userSpoolURL,
            destination: URL(fileURLWithPath: path, isDirectory: true),
            quota: .shared
        )
        guard !result.saved.isEmpty || !result.errors.isEmpty || result.limitReached else { return }
        let hasArchiveEvents = !result.saved.isEmpty || !result.errors.isEmpty
        if hasArchiveEvents {
            DiagnosticLogger.record("archive.completed", details: [
                "saved_count": String(result.saved.count),
                "error_count": String(result.errors.count),
                "limit_reached": result.limitReached ? "yes" : "no",
                "errors": result.errors.joined(separator: " | ")
            ])
        }

        DispatchQueue.main.async {
            if let latest = result.saved.last {
                self.statusMessage = result.saved.count == 1
                    ? L10n.format("status.saved_one", latest.lastPathComponent)
                    : L10n.format("status.saved_many", result.saved.count)
                self.sendNotification(for: latest)
                self.revealInFinder(file: latest)
            }
            if let error = result.errors.first {
                self.statusMessage = error
            }
            if result.limitReached {
                let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
                if hasArchiveEvents || self.membershipPromptDay != today {
                    self.statusMessage = L10n.string("status.daily_limit")
                }
                self.presentMembershipIfNeeded()
            }
        }
    }

    private nonisolated func revealInFinder(file: URL) {
        monitorQueue.async {
            let script = """
            on run argv
                set targetFile to POSIX file (item 1 of argv)
                tell application "Finder"
                    reveal targetFile
                    activate
                end tell
            end run
            """
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script, file.path]
            process.standardOutput = output
            process.standardError = output

            let failure: String?
            do {
                try process.run()
                process.waitUntilExit()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                failure = process.terminationStatus == 0 ? nil : (message.isEmpty ? L10n.string("status.operation_incomplete") : message)
            } catch {
                failure = error.localizedDescription
            }
            if let failure {
                DiagnosticLogger.record("finder.reveal.failed", details: ["error": failure])
                DispatchQueue.main.async {
                    self.statusMessage = L10n.format("error.finder_reveal", failure)
                }
            }
        }
    }

    private nonisolated func sendNotification(for file: URL) {
        let content = UNMutableNotificationContent()
        content.title = L10n.string("notification.pdf_saved")
        content.body = file.lastPathComponent
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                DiagnosticLogger.record("notification.failed", details: ["error": error.localizedDescription])
            }
        }
    }

    private nonisolated static func runAdministratorScript(script: URL, arguments: [String]) -> (success: Bool, message: String) {
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var command = "\"/bin/sh \" & quoted form of \(quoted(script.path))"
        for argument in arguments {
            command += " & \" \" & quoted form of \(quoted(argument))"
        }
        let appleScript = "do shell script " + command + " with administrator privileges"

        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            process.waitUntilExit()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus == 0, message.isEmpty ? L10n.string("status.operation_cancelled") : message)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
