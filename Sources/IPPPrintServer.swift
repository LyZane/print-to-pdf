import Foundation
import Network

/// Receives print jobs from CUPS over IPP on the loopback interface and stores them as PDF files.
final class IPPPrintServer {
    static let preferredPort: UInt16 = 18631
    static let maximumDocumentBytes = 1_073_741_824
    static let historyLimit = 30
    private static let portAttempts = 8
    private static let rememberedJobs = 128
    private static let mediaSizes = [
        "na_letter_8.5x11in", "na_legal_8.5x14in", "na_tabloid_11x17in", "iso_a0_841x1189mm",
        "iso_a1_594x841mm", "iso_a2_420x594mm", "iso_a3_297x420mm", "iso_a4_210x297mm", "iso_a5_148x210mm"
    ]

    private struct JobRecord {
        let name: String
        let originator: String
        let byteCount: Int
        let created: Date
    }

    let pendingDirectory: URL
    let modelName: String
    let serverName: String
    var printerInfo: String
    var printerLocation: String
    var printerMoreInfo: String

    private let queue = DispatchQueue(label: "com.printtopdf.ippserver")
    private let lock = NSLock()
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: IPPClientConnection] = [:]
    private var storedPort: UInt16 = 0
    private var nextJobID: Int32 = 1
    private var jobs: [Int32: JobRecord] = [:]
    private var jobOrder: [Int32] = []
    private var history: [IPPPrintJobEvent] = []

    // All callbacks run on the server queue.
    var onReady: ((UInt16) -> Void)?
    var onFailure: ((String) -> Void)?
    var onPrintJob: ((IPPPrintJob) -> Void)?

    init(pendingDirectory: URL, modelName: String, serverName: String, printerInfo: String? = nil, printerLocation: String? = nil, printerMoreInfo: String? = nil) {
        self.pendingDirectory = pendingDirectory
        self.modelName = modelName
        self.serverName = serverName
        self.printerInfo = printerInfo ?? modelName
        self.printerLocation = printerLocation ?? ""
        self.printerMoreInfo = printerMoreInfo ?? PrinterRegistration.website
    }

    var port: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return storedPort
    }

    var isRunning: Bool { port != 0 }

    /// Binds the loopback address. A preferred port that is already taken steps forward, then falls back to any free port.
    func start(preferredPort: UInt16) {
        queue.async { self.listen(on: preferredPort, attemptsLeft: Self.portAttempts) }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for client in self.clients.values { client.close() }
            self.clients.removeAll()
            self.lock.lock()
            self.storedPort = 0
            self.lock.unlock()
        }
    }

    func jobEvents() -> [IPPPrintJobEvent] {
        queue.sync { history }
    }

    private func listen(on port: UInt16, attemptsLeft: Int) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )
        let created: NWListener
        do {
            created = try NWListener(using: parameters)
        } catch {
            fail(error.localizedDescription)
            return
        }
        listener = created
        var ready = false
        created.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard !ready else { return }
                ready = true
                let bound = created.port?.rawValue ?? port
                self.lock.lock()
                self.storedPort = bound
                self.lock.unlock()
                self.onReady?(bound)
            case .failed(let error):
                created.cancel()
                if ready {
                    self.fail(error.localizedDescription)
                } else if port != 0, attemptsLeft > 0, port < UInt16.max {
                    self.listen(on: port + 1, attemptsLeft: attemptsLeft - 1)
                } else if port != 0 {
                    self.listen(on: 0, attemptsLeft: 0)
                } else {
                    self.fail(error.localizedDescription)
                }
            default:
                break
            }
        }
        created.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        created.start(queue: queue)
    }

    private func fail(_ message: String) {
        listener = nil
        lock.lock()
        storedPort = 0
        lock.unlock()
        onFailure?(message)
    }

    private func accept(_ connection: NWConnection) {
        let client = IPPClientConnection(
            connection: connection,
            queue: queue,
            pendingDirectory: pendingDirectory,
            maximumDocumentBytes: Self.maximumDocumentBytes,
            serverName: serverName
        ) { [weak self] request, document in
            self?.dispatch(request, document: document)
        }
        clients[ObjectIdentifier(client)] = client
        client.onClose = { [weak self, weak client] in
            guard let client else { return }
            self?.clients.removeValue(forKey: ObjectIdentifier(client))
        }
        client.start()
    }

    private func dispatch(_ request: IPPRequest, document: URL?) -> Data? {
        // IPP/2.x uses the same encoding as 1.1; the reply echoes the client's version.
        if request.versionMajor != 1 && request.versionMajor != 2 {
            return request.response(status: IPP.Status.serverErrorVersionNotSupported)
        }
        switch request.operation {
        case IPP.Operation.getPrinterAttributes:
            return printerAttributes(request)
        case IPP.Operation.validateJob:
            return request.response(status: IPP.Status.successfulOK)
        case IPP.Operation.printJob:
            return printJob(request, document: document)
        case IPP.Operation.getJobAttributes:
            return jobAttributes(request)
        case IPP.Operation.getJobs:
            return request.response(status: IPP.Status.successfulOK)
        case IPP.Operation.cancelJob:
            guard let jobID = request.integer("job-id"), jobs[jobID] != nil else {
                return request.response(status: IPP.Status.clientErrorNotFound)
            }
            return request.response(status: IPP.Status.successfulOK)
        default:
            return request.response(status: IPP.Status.serverErrorOperationNotSupported)
        }
    }

    private func printerAttributes(_ request: IPPRequest) -> Data {
        request.response(status: IPP.Status.successfulOK) { builder in
            builder.beginGroup(IPP.GroupTag.printer)
            builder.uri("printer-uri-supported", self.printerURI())
            builder.keyword("uri-security-supported", ["none"])
            builder.keyword("uri-authentication-supported", ["none"])
            builder.keyword("ipp-versions-supported", ["1.0", "1.1", "2.0"])
            builder.enumeration("operations-supported", [
                Int32(IPP.Operation.printJob), Int32(IPP.Operation.validateJob), Int32(IPP.Operation.cancelJob),
                Int32(IPP.Operation.getJobAttributes), Int32(IPP.Operation.getJobs), Int32(IPP.Operation.getPrinterAttributes)
            ])
            builder.charset("charset-configured", "utf-8")
            builder.charset("charset-supported", "utf-8")
            builder.naturalLanguage("natural-language-configured", "en")
            builder.naturalLanguage("generated-natural-language-supported", "en")
            builder.nameValue("printer-name", self.modelName)
            builder.text("printer-info", self.printerInfo)
            builder.text("printer-location", self.printerLocation)
            builder.uri("printer-more-info", self.printerMoreInfo)
            builder.enumeration("printer-state", [3])
            builder.keyword("printer-state-reasons", ["none"])
            builder.text("printer-state-message", "")
            builder.boolean("printer-is-accepting-jobs", true)
            builder.integer("queued-job-count", 0)
            builder.integer("printer-up-time", Int32(Date().timeIntervalSince1970))
            builder.text("printer-make-and-model", self.modelName)
            builder.text("printer-device-id", "MFG:Print To PDF;MDL:Print To PDF;CMD:PDF;")
            builder.mimeType("document-format-default", ["application/pdf"])
            builder.mimeType("document-format-supported", ["application/pdf", "application/octet-stream"])
            builder.integer("copies-default", 1)
            builder.range("copies-supported", 1, 99)
            builder.keyword("media-default", ["iso_a4_210x297mm"])
            builder.keyword("media-supported", Self.mediaSizes)
            builder.keyword("media-col-supported", ["media-size", "media-source", "media-type"])
            // A4 from the automatic source is the only setting; the PDF keeps whatever page size it was created with.
            for name in ["media-col-default", "media-col-ready"] {
                builder.beginCollection(name)
                builder.memberName("media-size")
                builder.beginCollection("")
                builder.memberName("x-dimension")
                builder.integer("", 21000)
                builder.memberName("y-dimension")
                builder.integer("", 29700)
                builder.endCollection()
                builder.memberName("media-source")
                builder.keyword("", ["auto"])
                builder.memberName("media-type")
                builder.keyword("", ["stationery"])
                builder.endCollection()
            }
            builder.keyword("sides-default", ["one-sided"])
            builder.keyword("sides-supported", ["one-sided"])
            builder.keyword("print-color-mode-default", ["auto"])
            builder.keyword("print-color-mode-supported", ["auto", "color", "monochrome"])
            builder.keyword("compression-supported", ["none"])
            builder.keyword("pdl-override-supported", ["attempted"])
            builder.boolean("multiple-document-jobs-supported", false)
            builder.integer("multiple-operation-time-out", 60)
        }
    }

    private func printJob(_ request: IPPRequest, document: URL?) -> Data {
        guard let document else {
            return request.response(status: IPP.Status.clientErrorBadRequest)
        }
        let manager = FileManager.default
        // CUPS forwards each job as "<its job id> - <title>". Keeping that number gives the file names of earlier versions.
        let jobName = request.text("job-name") ?? ""
        let submitted = PrintJobFile.submittedTitle(jobName)
        let title = submitted.title
        let jobID = submitted.jobID ?? nextJobID
        nextJobID = max(nextJobID, jobID + 1)
        let originator = request.text("job-originating-user-name") ?? request.text("requesting-user-name") ?? ""
        let byteCount = (try? manager.attributesOfItem(atPath: document.path)[.size] as? NSNumber)?.intValue ?? 0
        defer { try? manager.removeItem(at: document) }

        guard byteCount <= Self.maximumDocumentBytes else {
            record(jobID, result: "rejected_too_large", bytes: byteCount)
            return request.response(status: IPP.Status.clientErrorRequestEntityTooLarge)
        }
        guard Self.hasPDFHeader(document) else {
            record(jobID, result: "rejected_not_pdf", bytes: byteCount)
            return request.response(status: IPP.Status.clientErrorDocumentFormatNotSupported)
        }
        do {
            try manager.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
            let proposed = pendingDirectory.appendingPathComponent(PrintJobFile.fileName(title: title, jobID: jobID))
            let target = FileArchiver.uniqueDestination(for: proposed, in: pendingDirectory)
            try manager.moveItem(at: document, to: target)
            let created = Date()
            let entry = JobRecord(name: jobName, originator: originator, byteCount: byteCount, created: created)
            jobs[jobID] = entry
            jobOrder.append(jobID)
            if jobOrder.count > Self.rememberedJobs {
                jobs.removeValue(forKey: jobOrder.removeFirst())
            }
            record(jobID, result: "saved", bytes: byteCount)
            onPrintJob?(IPPPrintJob(
                jobID: jobID, title: title, originator: originator, fileURL: target, byteCount: byteCount
            ))
            return request.response(status: IPP.Status.successfulOK) { builder in
                Self.addJobAttributes(builder, jobID: jobID, record: entry, printerURI: self.printerURI())
            }
        } catch {
            record(jobID, result: "failed", bytes: byteCount)
            return request.response(status: IPP.Status.serverErrorInternalError)
        }
    }

    private func jobAttributes(_ request: IPPRequest) -> Data {
        guard let jobID = request.integer("job-id"), let record = jobs[jobID] else {
            return request.response(status: IPP.Status.clientErrorNotFound)
        }
        return request.response(status: IPP.Status.successfulOK) { builder in
            Self.addJobAttributes(builder, jobID: jobID, record: record, printerURI: self.printerURI())
        }
    }

    private static func addJobAttributes(_ builder: IPPResponseBuilder, jobID: Int32, record: JobRecord, printerURI: String) {
        let created = Int32(record.created.timeIntervalSince1970)
        builder.beginGroup(IPP.GroupTag.job)
        builder.uri("job-uri", printerURI + "/job/" + String(jobID))
        builder.integer("job-id", jobID)
        builder.uri("job-printer-uri", printerURI)
        builder.enumeration("job-state", [9])
        builder.keyword("job-state-reasons", ["none"])
        builder.nameValue("job-name", record.name.isEmpty ? PrintJobFile.fallbackTitle : record.name)
        builder.nameValue("job-originating-user-name", record.originator)
        builder.integer("job-k-octets", Int32((record.byteCount + 1023) / 1024))
        builder.integer("time-at-creation", created)
        builder.integer("time-at-processing", created)
        builder.integer("time-at-completed", created)
        builder.dateTime("date-time-at-creation", record.created)
        builder.dateTime("date-time-at-completed", record.created)
    }

    private func printerURI() -> String {
        "ipp://127.0.0.1:" + String(port) + PrinterRegistration.resourcePath
    }

    private static func hasPDFHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return Array(handle.readData(ofLength: 5)) == Array("%PDF-".utf8)
    }

    private func record(_ jobID: Int32, result: String, bytes: Int) {
        history.append(IPPPrintJobEvent(timestamp: Date(), jobID: jobID, result: result, byteCount: bytes))
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }
    }
}
