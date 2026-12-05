import AppKit
import Foundation
import UniformTypeIdentifiers
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    nonisolated static let printerName = PrinterRegistration.printerName
    nonisolated static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Print To PDF", isDirectory: true)
    }
    nonisolated static var pendingURL: URL {
        supportDirectory.appendingPathComponent("Pending", isDirectory: true)
    }
    nonisolated static var legacySpoolURL: URL {
        URL(fileURLWithPath: "/Users/Shared/Print To PDF", isDirectory: true)
            .appendingPathComponent(NSUserName(), isDirectory: true)
    }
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
    @Published private(set) var printServerPort: UInt16?

    private let defaults = UserDefaults.standard
    private let printServer = IPPPrintServer(
        pendingDirectory: AppModel.pendingURL,
        modelName: PrinterRegistration.displayName,
        serverName: PrinterRegistration.displayName + "/" + AppInfo.shortVersion
    )
    private var printerQueue: PrinterQueue?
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
        preparePending()
        startPrintServer()
        importLegacySpool()
        startMonitoring()
        scheduleProcessing()
        refreshPrinterStatus()
        if outputFolder == nil {
            statusMessage = defaultFolderError ?? L10n.string("status.select_output")
        } else if statusMessage == L10n.string("status.preparing") {
            statusMessage = Self.idleStatus(for: printerQueue)
        }
    }

    private static func idleStatus(for queue: PrinterQueue?) -> String {
        switch queue?.ownership {
        case .current:
            return L10n.string("status.printer_ready")
        case .legacy:
            return L10n.string("status.legacy_printer_detected")
        case .foreign:
            return L10n.string("status.printer_name_in_use")
        case nil:
            return L10n.string("status.printer_missing")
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

    func printJobEvents() -> [IPPPrintJobEvent] {
        printServer.jobEvents()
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
        let supportPath = Self.supportDirectory.standardizedFileURL.path
        if path == supportPath || path.hasPrefix(supportPath + "/") {
            statusMessage = L10n.string("status.output_inside_app_data")
            DiagnosticLogger.record("output_folder.rejected", details: ["reason": "inside_app_data"])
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
        guard let port = printServerPort else {
            statusMessage = L10n.string("status.preparing")
            return
        }
        guard printerQueue?.ownership != .foreign else {
            statusMessage = L10n.string("status.printer_name_in_use")
            DiagnosticLogger.record("printer.install.failed", details: ["reason": "printer_name_in_use"])
            return
        }
        if printerQueue?.ownership == .legacy {
            importLegacySpool()
        }

        isBusy = true
        statusMessage = L10n.string("status.installing")
        DiagnosticLogger.record("printer.install.started")
        DispatchQueue.global().async {
            let result = Self.registerQueue(port: port)
            DispatchQueue.main.async {
                self.isBusy = false
                self.refreshPrinterStatus()
                if result.success {
                    self.statusMessage = L10n.string("status.printer_ready")
                    DiagnosticLogger.record("printer.install.succeeded")
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                        DiagnosticLogger.record("notification.authorization", details: [
                            "granted": granted ? "yes" : "no",
                            "error": error?.localizedDescription ?? "none"
                        ])
                    }
                } else {
                    self.statusMessage = Self.installFailureMessage(result.message)
                    DiagnosticLogger.record("printer.install.failed", details: ["message": result.message])
                }
                (NSApp.delegate as? AppDelegate)?.showMainWindow()
            }
        }
    }

    /// Registers the queue with CUPS as the current user; no administrator password is needed.
    private nonisolated static func registerQueue(port: UInt16) -> (success: Bool, message: String) {
        do {
            guard let template = Bundle.main.url(forResource: "printtopdf", withExtension: "ppd") else {
                return (false, L10n.string("error.install_components"))
            }
            let iconPath = try PrinterRegistration.installPrinterIcon(bundle: .main, directory: AppModel.supportDirectory)
            let ppd = try PrinterRegistration.writePPD(PrinterRegistration.renderPPD(
                template: try String(contentsOf: template, encoding: .utf8),
                iconPath: iconPath
            ))
            defer { try? FileManager.default.removeItem(at: ppd) }
            let result = SystemCommand.run(
                "/usr/sbin/lpadmin",
                PrinterRegistration.installArguments(
                    port: port, ppdPath: ppd.path, location: L10n.string("printer.location")
                )
            )
            return (result.status == 0, result.output)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private static func installFailureMessage(_ message: String) -> String {
        var text = L10n.format("status.install_failed", message.isEmpty ? L10n.string("status.operation_incomplete") : message)
        if !PrinterRegistration.currentUserIsAdmin() {
            text += " " + L10n.string("status.install_needs_admin")
        }
        return text
    }

    func uninstallPrinter() {
        guard let ownership = printerQueue?.ownership else {
            refreshPrinterStatus()
            return
        }
        guard ownership != .foreign else {
            statusMessage = L10n.string("status.printer_name_in_use")
            return
        }
        isBusy = true
        statusMessage = L10n.string("status.uninstalling")
        DiagnosticLogger.record("printer.uninstall.started")
        DispatchQueue.global().async {
            let result = SystemCommand.run("/usr/sbin/lpadmin", PrinterRegistration.uninstallArguments)
            let message = result.output.isEmpty ? L10n.string("status.operation_cancelled") : result.output
            DispatchQueue.main.async {
                self.isBusy = false
                self.refreshPrinterStatus()
                self.statusMessage = result.status == 0
                    ? L10n.string("status.uninstalled")
                    : L10n.format("status.uninstall_failed", message)
                DiagnosticLogger.record(result.status == 0 ? "printer.uninstall.succeeded" : "printer.uninstall.failed", details: ["message": message])
                (NSApp.delegate as? AppDelegate)?.showMainWindow()
            }
        }
    }

    private func startPrintServer() {
        printServer.printerLocation = L10n.string("printer.location")
        printServer.onPrintJob = { [weak self] job in
            DiagnosticLogger.record("ipp.job.received", details: [
                "job_id": String(job.jobID), "pdf_bytes": String(job.byteCount)
            ])
            self?.scheduleProcessing()
        }
        printServer.onReady = { [weak self] port in
            DispatchQueue.main.async { self?.printServerDidStart(port: port) }
        }
        printServer.onFailure = { [weak self] message in
            DispatchQueue.main.async {
                DiagnosticLogger.record("ipp.server.failed", details: ["error": message])
                self?.statusMessage = L10n.format("error.print_server", message)
            }
        }
        let savedPort = defaults.integer(forKey: "PrintServerPort")
        let preferredPort = savedPort > 0 && savedPort <= Int(UInt16.max) ? UInt16(savedPort) : IPPPrintServer.preferredPort
        DiagnosticLogger.record("ipp.server.starting", details: ["preferred_port": String(preferredPort)])
        printServer.start(preferredPort: preferredPort)
    }

    private func printServerDidStart(port: UInt16) {
        printServerPort = port
        defaults.set(Int(port), forKey: "PrintServerPort")
        DiagnosticLogger.record("ipp.server.ready", details: ["port": String(port)])
        refreshPrinterStatus()
        reconcilePrinterQueue()
    }

    /// Keeps our queue pointed at the running server and resumes it after the app was closed.
    private func reconcilePrinterQueue() {
        guard let port = printServerPort, let queue = printerQueue, queue.ownership == .current else { return }
        if queue.port == port {
            guard queue.isPaused else { return }
            DispatchQueue.global().async {
                let result = SystemCommand.run("/usr/sbin/lpadmin", PrinterRegistration.resumeArguments)
                DispatchQueue.main.async {
                    self.refreshPrinterStatus()
                    DiagnosticLogger.record(result.status == 0 ? "printer.resumed" : "printer.resume_failed", details: ["message": result.output])
                }
            }
            return
        }
        DispatchQueue.global().async {
            let result = Self.registerQueue(port: port)
            DispatchQueue.main.async {
                self.refreshPrinterStatus()
                DiagnosticLogger.record(result.success ? "printer.repaired" : "printer.repair_failed", details: ["message": result.message])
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
        let detected = PrinterRegistration.detectQueue()
        let installed = detected != nil && detected?.ownership != .foreign
        if installed != printerInstalled {
            DiagnosticLogger.record("printer.status.changed", details: ["installed": installed ? "yes" : "no"])
        }
        printerQueue = detected
        printerInstalled = installed
        if detected?.ownership == .legacy {
            importLegacySpool()
        }
    }

    private func preparePending() {
        do {
            try FileManager.default.createDirectory(at: Self.pendingURL, withIntermediateDirectories: true)
            DiagnosticLogger.record("pending.ready")
        } catch {
            statusMessage = L10n.format("error.prepare_pending", error.localizedDescription)
            DiagnosticLogger.record("pending.failed", details: ["error": error.localizedDescription])
        }
    }

    /// Versions before 1.3 handed PDFs over through a shared directory that the root backend wrote to.
    private func importLegacySpool() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: Self.legacySpoolURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var moved = 0
        for source in files where source.pathExtension.lowercased() == "pdf" {
            let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            do {
                try manager.createDirectory(at: Self.pendingURL, withIntermediateDirectories: true)
                try manager.moveItem(at: source, to: FileArchiver.uniqueDestination(for: source, in: Self.pendingURL))
                moved += 1
            } catch {
                DiagnosticLogger.record("legacy_spool.move_failed", details: ["error": error.localizedDescription])
            }
        }
        if moved > 0 {
            DiagnosticLogger.record("legacy_spool.imported", details: ["moved": String(moved)])
            scheduleProcessing()
        }
    }

    private func startMonitoring() {
        directoryDescriptor = Darwin.open(Self.pendingURL.path, O_EVTONLY)
        guard directoryDescriptor >= 0 else {
            DiagnosticLogger.record("pending.monitor.failed", details: ["errno": String(errno)])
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
        DiagnosticLogger.record("pending.monitor.started")
    }

    nonisolated func scheduleProcessing() {
        monitorQueue.async { self.processPending() }
    }

    nonisolated func processPending() {
        guard let path = UserDefaults.standard.string(forKey: "OutputFolder"), !path.isEmpty else { return }
        let result = FileArchiver.archivePDFs(
            spool: Self.pendingURL,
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
}
