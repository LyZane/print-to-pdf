import Darwin
import Foundation

private final class SelfTestReference<T> {
    private let lock = NSLock()
    private var stored: T

    init(_ value: T) {
        stored = value
    }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

extension ProductSelfTest {
    static func verifyPrinterRegistration() throws {
        let uri = PrinterRegistration.deviceURI(port: 18631)
        let quote = String(Character(UnicodeScalar(UInt8(34))))
        let model = PrinterRegistration.displayName
        guard uri == "ipp://127.0.0.1:18631/ipp/print", PrinterRegistration.port(of: uri) == 18631,
              PrinterRegistration.port(of: "ipp://localhost:18631/ipp/print") == 18631,
              PrinterRegistration.port(of: "ipp://127.0.0.1:18631/other") == nil,
              PrinterRegistration.port(of: "ipp://192.168.1.2:18631/ipp/print") == nil,
              PrinterRegistration.deviceURI(fromLpstat: "device for Print_To_PDF: " + uri) == uri,
              PrinterRegistration.deviceURI(fromLpstat: "用于Print_To_PDF的设备：" + uri) == uri,
              PrinterRegistration.deviceURI(fromLpstat: "device for Print_To_PDF: printtopdf:") == "printtopdf:",
              PrinterRegistration.deviceURI(fromLpstat: "lpstat: Invalid destination") == nil else {
            throw NSError(domain: "ProductSelfTest", code: 40)
        }

        let options = PrinterRegistration.options(
            fromLpoptions: "copies=1 device-uri=" + uri + " printer-info='" + model + " App' printer-is-shared=false printer-make-and-model='" + model + "' printer-state=3"
        )
        guard options["device-uri"] == uri, options["printer-info"] == model + " App",
              options["printer-make-and-model"] == model, options["printer-state"] == "3" else {
            throw NSError(domain: "ProductSelfTest", code: 40)
        }
        func ownership(_ device: String, _ make: String) -> PrinterQueue.Ownership {
            PrinterRegistration.queue(deviceURI: device, options: ["printer-make-and-model": make, "printer-state": "5"]).ownership
        }
        guard ownership(uri, model) == .current, ownership("printtopdf:", model) == .legacy,
              ownership(uri, "Flyingbee Print to PDF") == .foreign, ownership("printtopdf:", "Other") == .foreign,
              ownership("usb://HP/Printer", model) == .foreign,
              PrinterRegistration.queue(deviceURI: uri, options: ["printer-make-and-model": model, "printer-state": "5"]).isPaused,
              !PrinterRegistration.queue(deviceURI: uri, options: ["printer-make-and-model": model, "printer-state": "3"]).isPaused else {
            throw NSError(domain: "ProductSelfTest", code: 40)
        }

        let arguments = PrinterRegistration.installArguments(port: 18631, ppdPath: "/tmp/sample.ppd", location: "Location")
        guard arguments == ["-p", "Print_To_PDF", "-E", "-v", uri, "-P", "/tmp/sample.ppd", "-D", "Print To PDF",
                            "-L", "Location", "-o", "printer-is-shared=false"],
              PrinterRegistration.resumeArguments == ["-p", "Print_To_PDF", "-E"],
              PrinterRegistration.uninstallArguments == ["-x", "Print_To_PDF"] else {
            throw NSError(domain: "ProductSelfTest", code: 40)
        }

        guard let bundledURL = Bundle.main.url(forResource: "printtopdf", withExtension: "ppd") else {
            throw NSError(domain: "ProductSelfTest", code: 41)
        }
        let bundled = try String(contentsOf: bundledURL, encoding: .utf8)
        let rendered = PrinterRegistration.renderPPD(template: bundled, iconPath: "/tmp/Printer Icon.icns")
        guard bundled.contains(PrinterRegistration.iconPlaceholder), !rendered.contains(PrinterRegistration.iconPlaceholder),
              rendered.contains("/tmp/Printer Icon.icns"), bundled.contains("application/vnd.cups-pdf 0 -"),
              bundled.contains("application/pdf 0 gziptoany"),
              PrintJobFile.sanitizedTitle("图纸:A/B " + quote + "北楼" + quote) == "图纸_A_B _北楼_",
              PrintJobFile.sanitizedTitle("   ") == "",
              PrintJobFile.sanitizedTitle(String(repeating: "字", count: 100)).count == 80,
              PrintJobFile.sanitizedTitle("a" + String(Character(UnicodeScalar(UInt8(9)))) + "b") == "ab",
              PrintJobFile.sanitizedTitle("x" + String(Character(UnicodeScalar(UInt8(127)))) + "y") == "xy",
              PrintJobFile.fileName(title: "", jobID: 7, date: Date(timeIntervalSince1970: 0)).hasSuffix(" Document (7).pdf"),
              PrintJobFile.submittedTitle("185 - 图纸:A/B") == (Int32(185), "图纸:A/B"),
              PrintJobFile.submittedTitle("185 - 2024 - 报表") == (Int32(185), "2024 - 报表"),
              PrintJobFile.submittedTitle("185 - ") == (Int32(185), ""),
              PrintJobFile.submittedTitle("图纸") == (nil, "图纸"),
              PrintJobFile.submittedTitle(" - 图纸") == (nil, " - 图纸"),
              PrintJobFile.submittedTitle("18x - 图纸") == (nil, "18x - 图纸"),
              PrintJobFile.submittedTitle("2147483648 - 图纸") == (nil, "2147483648 - 图纸") else {
            throw NSError(domain: "ProductSelfTest", code: 41)
        }
    }

    static func verifyPrintServer(root: URL) throws {
        let pending = root.appendingPathComponent("pending", isDirectory: true)
        let received = SelfTestReference<IPPPrintJob?>(nil)
        let ready = DispatchSemaphore(value: 0)
        let server = IPPPrintServer(
            pendingDirectory: pending,
            modelName: PrinterRegistration.displayName,
            serverName: "Print To PDF Self Test"
        )
        server.onReady = { _ in ready.signal() }
        server.onPrintJob = { job in received.value = job }
        server.start(preferredPort: 0)
        guard ready.wait(timeout: .now() + .seconds(20)) == .success, server.port != 0 else {
            throw NSError(domain: "ProductSelfTest", code: 30)
        }
        defer { server.stop() }
        let port = server.port

        // The listener must not answer on any address other than the loopback interface.
        for address in lanAddresses() where answers(host: address, port: port) {
            throw NSError(domain: "ProductSelfTest", code: 38, userInfo: ["address": address])
        }

        let pdf = Data("%PDF-1.4".utf8) + Data([10]) + Data("1 0 obj<</Type/Catalog>>endobj".utf8)
            + Data([10]) + Data("%%EOF".utf8) + Data([10])
        let quote = String(Character(UnicodeScalar(UInt8(34))))
        let title = "图纸:A/B " + quote + "北楼" + quote
        let printJob = ippMessage(operation: IPP.Operation.printJob, requestID: 42, port: port) { builder in
            builder.nameValue("requesting-user-name", "selftest")
            builder.nameValue("job-originating-user-name", "selftest")
            builder.nameValue("job-name", title)
            builder.mimeType("document-format", ["application/pdf"])
            builder.enumeration("copies", [1])
        }

        // Print-Job with a 100-continue handshake.
        let first = openSocket(port: port)
        defer { Darwin.close(first) }
        var request = httpRequest(ipp: printJob, document: pdf, chunked: false, expectsContinue: true, close: true)
        sendAll(first, request.headers)
        guard let interim = readReply(first), interim.status == 100 else {
            throw NSError(domain: "ProductSelfTest", code: 32)
        }
        sendAll(first, request.body)
        let saved = readReply(first)
        guard let saved, saved.status == 200, ippStatus(saved.body) == 0 else {
            throw NSError(domain: "ProductSelfTest", code: 33, userInfo: ["reply": String(describing: saved?.body)])
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: pending.path).sorted()
        let job = received.value
        guard files.count == 1, files[0].contains(" 图纸_A_B _北楼_ (1).pdf"),
              try Data(contentsOf: pending.appendingPathComponent(files[0])) == pdf,
              job?.jobID == 1, job?.title == title, job?.byteCount == pdf.count,
              server.jobEvents().last?.result == "saved" else {
            throw NSError(domain: "ProductSelfTest", code: 33)
        }

        // CUPS names its jobs "<job id> - <title>"; the file keeps the title and that number, like versions before 1.3 did.
        let forwarded = ippMessage(operation: IPP.Operation.printJob, requestID: 44, port: port) { builder in
            builder.nameValue("requesting-user-name", "selftest")
            builder.nameValue("job-name", "185 - 第二份")
            builder.mimeType("document-format", ["application/pdf"])
        }
        let extra = openSocket(port: port)
        defer { Darwin.close(extra) }
        request = httpRequest(ipp: forwarded, document: pdf, chunked: false, expectsContinue: false, close: true)
        sendAll(extra, request.headers + request.body)
        guard let forwardedReply = readReply(extra) else {
            throw NSError(domain: "ProductSelfTest", code: 42)
        }
        let forwardedFiles = try FileManager.default.contentsOfDirectory(atPath: pending.path).sorted()
        let forwardedJob = received.value
        guard forwardedReply.status == 200, ippStatus(forwardedReply.body) == 0,
              forwardedJob?.jobID == 185, forwardedJob?.title == "第二份",
              forwardedFiles.count == 2, forwardedFiles.contains(where: { $0.hasSuffix(" 第二份 (185).pdf") }) else {
            throw NSError(domain: "ProductSelfTest", code: 42, userInfo: [
                "http": String(forwardedReply.status), "ipp": String(ippStatus(forwardedReply.body)),
                "job": String(describing: forwardedJob), "files": forwardedFiles.joined(separator: " | ")
            ])
        }

        // A chunked job that is not PDF is refused and leaves nothing behind.
        let second = openSocket(port: port)
        defer { Darwin.close(second) }
        request = httpRequest(ipp: printJob, document: Data("%!PS-Adobe-3.0".utf8), chunked: true, expectsContinue: false, close: true)
        sendAll(second, request.headers + request.body)
        guard let refused = readReply(second), refused.status == 200, ippStatus(refused.body) == 0x040B,
              try FileManager.default.contentsOfDirectory(atPath: pending.path).count == 2,
              server.jobEvents().last?.result == "rejected_not_pdf" else {
            throw NSError(domain: "ProductSelfTest", code: 34)
        }

        // Attribute queries share one keep-alive connection.
        let third = openSocket(port: port)
        defer { Darwin.close(third) }
        for (operation, attributes, expectedStatus, mustContain) in [
            (IPP.Operation.getPrinterAttributes, "", 0, "printer-uri-supported"),
            (IPP.Operation.getJobAttributes, "job-id", 0, "job-state"),
            (IPP.Operation.validateJob, "", 0, ""),
            (IPP.Operation.cancelJob, "", 0x0406, ""),
            (0x0033, "", 0x0501, "")
        ] {
            let query = ippMessage(operation: operation, requestID: 43, port: port) { builder in
                if attributes == "job-id" {
                    builder.integer("job-id", 1)
                }
            }
            sendAll(third, httpRequest(ipp: query, document: Data(), chunked: false, expectsContinue: false, close: false).headers
                + httpRequest(ipp: query, document: Data(), chunked: false, expectsContinue: false, close: false).body)
            guard let reply = readReply(third), reply.status == 200, ippStatus(reply.body) == expectedStatus,
                  mustContain.isEmpty || String(decoding: reply.body, as: UTF8.self).contains(mustContain) else {
                throw NSError(domain: "ProductSelfTest", code: 35)
            }
        }

        // Plain HTTP requests are answered without reaching IPP.
        let fourth = openSocket(port: port)
        defer { Darwin.close(fourth) }
        sendAll(fourth, Data(Array(("GET /ipp/print HTTP/1.1" + crlf + "Host: 127.0.0.1" + crlf + crlf).utf8)))
        guard let rejected = readReply(fourth), rejected.status == 405 else {
            throw NSError(domain: "ProductSelfTest", code: 37)
        }

        // CUPS' own client library prints the same file and queries the printer through the system test suite.
        let sample = root.appendingPathComponent("sample.pdf")
        try pdf.write(to: sample)
        let ipptool = "/usr/bin/ipptool"
        if FileManager.default.isExecutableFile(atPath: ipptool) {
            for name in ["print-job.test", "get-printer-attributes.test"] {
                let test = "/usr/share/cups/ipptool/" + name
                guard FileManager.default.fileExists(atPath: test) else { continue }
                let result = SystemCommand.run(
                    ipptool, ["-t", "-f", sample.path, "ipp://127.0.0.1:" + String(port) + "/ipp/print", test]
                )
                guard result.status == 0 else {
                    throw NSError(domain: "ProductSelfTest", code: 39, userInfo: ["output": result.output])
                }
            }
        }
        guard try FileManager.default.contentsOfDirectory(atPath: pending.path).count == 3 else {
            throw NSError(domain: "ProductSelfTest", code: 39)
        }
    }

    private static var crlf: String {
        String(decoding: [13, 10], as: UTF8.self)
    }

    private static func ippMessage(operation: UInt16, requestID: UInt32, port: UInt16, fill: (IPPResponseBuilder) -> Void) -> Data {
        let builder = IPPResponseBuilder(versionMajor: 1, versionMinor: 1, status: operation, requestID: requestID)
        builder.beginGroup(IPP.GroupTag.operation)
        builder.charset("attributes-charset", "utf-8")
        builder.naturalLanguage("attributes-natural-language", "en")
        builder.uri("printer-uri", "ipp://127.0.0.1:" + String(port) + "/ipp/print")
        fill(builder)
        return builder.end()
    }

    private static func ippStatus(_ body: Data) -> Int {
        guard body.count >= 8 else { return -1 }
        return Int(body[body.startIndex + 2]) << 8 | Int(body[body.startIndex + 3])
    }

    private static func httpRequest(
        ipp: Data, document: Data, chunked: Bool, expectsContinue: Bool, close: Bool
    ) -> (headers: Data, body: Data) {
        var lines = ["POST /ipp/print HTTP/1.1", "Host: 127.0.0.1", "Content-Type: application/ipp", "User-Agent: Print To PDF Self Test"]
        if expectsContinue {
            lines.append("Expect: 100-continue")
        }
        if chunked {
            lines.append("Transfer-Encoding: chunked")
        } else {
            lines.append("Content-Length: " + String(ipp.count + document.count))
        }
        if close {
            lines.append("Connection: close")
        }
        let headers = Data(Array(lines.joined(separator: crlf).utf8) + [13, 10, 13, 10])
        var body = ipp
        if chunked {
            let bytes = [UInt8](document)
            let half = bytes.count / 2
            body = Data()
            for piece in [ipp, Data(bytes[..<half]), Data(bytes[half...])] {
                body.append(Data(Array(String(piece.count, radix: 16).utf8) + [13, 10]))
                body.append(piece)
                body.append(Data([13, 10]))
            }
            body.append(Data(Array("0".utf8) + [13, 10, 13, 10]))
        } else {
            body.append(document)
        }
        return (headers, body)
    }

    private static func openSocket(port: UInt16) -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return -1 }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard connected == 0 else {
            Darwin.close(descriptor)
            return -1
        }
        return descriptor
    }

    private static func sendAll(_ descriptor: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < data.count {
                let sent = send(descriptor, raw.baseAddress!.advanced(by: offset), data.count - offset, 0)
                if sent <= 0 {
                    return
                }
                offset += sent
            }
        }
    }

    /// Reads one final HTTP reply, skipping a 100 Continue interim reply.
    private static func readReply(_ descriptor: Int32) -> (status: Int, body: Data)? {
        var buffer: [UInt8] = []
        let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536)
        defer { chunk.deallocate() }
        while buffer.count < 8 * 1024 * 1024 {
            let count = recv(descriptor, chunk, 65536, 0)
            if count < 0, errno == EINTR {
                continue
            }
            if count <= 0 {
                return nil
            }
            buffer.append(contentsOf: UnsafeBufferPointer(start: chunk, count: count))
            if let reply = completeReply(in: buffer) {
                return reply
            }
        }
        return nil
    }

    private static func completeReply(in buffer: [UInt8]) -> (status: Int, body: Data)? {
        guard let headerEnd = indexOf(buffer, [13, 10, 13, 10], from: 0) else { return nil }
        // Swift treats CRLF as a single character, so the head must be split on the pair.
        let lines = String(decoding: buffer[0 ..< headerEnd], as: UTF8.self).components(separatedBy: crlf)
        let statusLine = lines.first.map { $0.split(separator: " ") } ?? []
        guard statusLine.count >= 2, let status = Int(statusLine[1]) else { return nil }
        let bodyStart = headerEnd + 4
        // The interim reply ends the header block; the caller sends the document afterwards.
        if status == 100 {
            return (status, Data(buffer[bodyStart ..< buffer.count]))
        }
        var length = 0
        for line in lines where line.lowercased().hasPrefix("content-length:") {
            length = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        guard buffer.count >= bodyStart + length else { return nil }
        return (status, Data(buffer[bodyStart ..< bodyStart + length]))
    }

    private static func indexOf(_ bytes: [UInt8], _ pattern: [UInt8], from start: Int) -> Int? {
        guard bytes.count >= pattern.count, start <= bytes.count - pattern.count else { return nil }
        for index in start ... bytes.count - pattern.count where Array(bytes[index ..< index + pattern.count]) == pattern {
            return index
        }
        return nil
    }

    /// IPv4 addresses of active interfaces other than loopback.
    private static func lanAddresses() -> [String] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var item: UnsafeMutablePointer<ifaddrs>? = first
        while let current = item {
            defer { item = current.pointee.ifa_next }
            guard let address = current.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let flags = Int32(current.pointee.ifa_flags)
            if flags & IFF_UP == 0 || flags & IFF_LOOPBACK != 0 {
                continue
            }
            let converted = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { specific in
                text.withUnsafeMutableBufferPointer { inet_ntop(AF_INET, &specific.pointee.sin_addr, $0.baseAddress, socklen_t(INET_ADDRSTRLEN)) }
            }
            if converted != nil {
                result.append(String(cString: text))
            }
        }
        return result
    }

    /// True when something replies to an HTTP request on that address. A completed TCP handshake is not
    /// enough: VPN and proxy tunnels complete handshakes even for ports that nobody listens on.
    private static func answers(host: String, port: UInt16) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return false }
        defer { freeaddrinfo(first) }
        let probe = Data(Array(("POST /ipp/print HTTP/1.1" + crlf + "Host: " + host + crlf + "Content-Length: 0"
            + crlf + "Connection: close" + crlf + crlf).utf8))
        var replied = false
        var item: UnsafeMutablePointer<addrinfo>? = first
        while let current = item, !replied {
            defer { item = current.pointee.ai_next }
            let descriptor = socket(current.pointee.ai_family, current.pointee.ai_socktype, current.pointee.ai_protocol)
            guard descriptor >= 0 else { continue }
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            UnsafeMutablePointer<sockaddr_in>(OpaquePointer(current.pointee.ai_addr)).pointee.sin_port = port.bigEndian
            if connect(descriptor, current.pointee.ai_addr, current.pointee.ai_addrlen) == 0 {
                sendAll(descriptor, probe)
                var buffer = [UInt8](repeating: 0, count: 16)
                replied = recv(descriptor, &buffer, buffer.count, 0) > 0
            }
            Darwin.close(descriptor)
        }
        return replied
    }
}
