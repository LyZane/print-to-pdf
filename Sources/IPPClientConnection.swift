import Foundation
import Network

/// One HTTP/1.1 client connection carrying IPP requests. Everything runs on the server queue.
final class IPPClientConnection {
    private struct Head {
        let method: String
        let headers: [String: String]

        var contentLength: Int? { headers["content-length"].flatMap { Int($0) } }
        var isChunked: Bool { (headers["transfer-encoding"] ?? "").lowercased().contains("chunked") }
        var expectsContinue: Bool { (headers["expect"] ?? "").lowercased().contains("100-continue") }
        var keepAlive: Bool { (headers["connection"] ?? "").lowercased() != "close" }
    }

    private enum Framing {
        case length(Int)
        case chunked
    }

    private enum ChunkPhase {
        case size, data, crlf, trailers
    }

    private static let crlfBytes: [UInt8] = [13, 10]
    private static let headerTerminator: [UInt8] = [13, 10, 13, 10]
    private static let crlf = String(decoding: crlfBytes, as: UTF8.self)
    private static let continueResponse = Data(Array("HTTP/1.1 100 Continue".utf8) + crlfBytes + crlfBytes)
    private static let maximumHeaderBytes = 32 * 1024
    private static let maximumAttributeBytes = 256 * 1024
    private static let idleTimeout: TimeInterval = 300

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let pendingDirectory: URL
    private let maximumDocumentBytes: Int
    private let serverName: String
    private let handler: (IPPRequest, URL?) -> Data?
    var onClose: (() -> Void)?

    private var headerBytes: [UInt8] = []
    private var headerScan = 0
    private var head: Head?
    private var framing: Framing?
    private var chunkPhase = ChunkPhase.size
    private var chunkRemaining = 0
    private var rawBytes: [UInt8] = []
    private var prefix = Data()
    private var request: IPPRequest?
    private var bodyBytes = 0
    private var document: FileHandle?
    private var documentURL: URL?
    private var closed = false
    private var generation = 0

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        pendingDirectory: URL,
        maximumDocumentBytes: Int,
        serverName: String,
        handler: @escaping (IPPRequest, URL?) -> Data?
    ) {
        self.connection = connection
        self.queue = queue
        self.pendingDirectory = pendingDirectory
        self.maximumDocumentBytes = maximumDocumentBytes
        self.serverName = serverName
        self.handler = handler
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receive()
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func close() {
        guard !closed else { return }
        closed = true
        if let document {
            try? document.close()
        }
        document = nil
        if let documentURL {
            try? FileManager.default.removeItem(at: documentURL)
            self.documentURL = nil
        }
        connection.cancel()
        onClose?()
    }

    private func receive() {
        guard !closed else { return }
        generation += 1
        let current = generation
        // A connection that stays silent for minutes belongs to a client that is gone.
        queue.asyncAfter(deadline: .now() + Self.idleTimeout) { [weak self] in
            guard let self, !self.closed, self.generation == current else { return }
            self.close()
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty, self.consume(data) {
                return
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            self.receive()
        }
    }

    /// Feeds one network chunk. Returns true when the caller must wait for a response or for the connection to close.
    private func consume(_ data: Data) -> Bool {
        var body = Data()
        if head == nil {
            headerBytes.append(contentsOf: data)
            guard let headerEnd = Self.indexOf(headerBytes, Self.headerTerminator, from: headerScan) else {
                headerScan = max(0, headerBytes.count - 3)
                if headerBytes.count > Self.maximumHeaderBytes {
                    respondError(400, "Bad Request")
                    return true
                }
                return false
            }
            let trailing = headerBytes.count - headerEnd - Self.headerTerminator.count
            if trailing > 0 {
                body = Data(data.suffix(trailing))
            }
            let headerText = String(decoding: headerBytes[..<headerEnd], as: UTF8.self)
            headerBytes = []
            headerScan = 0
            guard let parsed = Self.parseHead(headerText) else {
                respondError(400, "Bad Request")
                return true
            }
            guard parsed.method == "POST" else {
                respondError(405, "Method Not Allowed")
                return true
            }
            head = parsed
            if parsed.isChunked {
                framing = .chunked
            } else if let length = parsed.contentLength, length >= 0 {
                framing = .length(length)
            } else {
                respondError(411, "Length Required")
                return true
            }
            if parsed.expectsContinue {
                connection.send(
                    content: Self.continueResponse,
                    contentContext: .defaultMessage,
                    isComplete: true,
                    completion: .contentProcessed { _ in }
                )
            }
        } else {
            body = data
        }
        if case .length(0)? = framing {
            finishRequest()
            return true
        }
        if body.isEmpty {
            return false
        }
        return deliver(body)
    }

    private func deliver(_ body: Data) -> Bool {
        var decoded = Data()
        var complete = false
        switch framing {
        case .length(let length):
            guard bodyBytes + body.count <= length else {
                respondError(400, "Bad Request")
                return true
            }
            decoded = body
            bodyBytes += body.count
            complete = bodyBytes >= length
        case .chunked:
            rawBytes.append(contentsOf: body)
            guard let result = decodeChunked() else {
                respondError(400, "Bad Request")
                return true
            }
            decoded = result.data
            bodyBytes += result.data.count
            complete = result.done
        case nil:
            respondError(400, "Bad Request")
            return true
        }
        if bodyBytes > maximumDocumentBytes {
            respondError(413, "Payload Too Large")
            return true
        }
        if !decoded.isEmpty, !accept(decoded) {
            return true
        }
        if complete {
            finishRequest()
            return true
        }
        return false
    }

    /// Adds body bytes to the IPP attribute prefix until it parses, then streams the document to a temporary file.
    private func accept(_ decoded: Data) -> Bool {
        var rest = decoded
        if request == nil {
            prefix.append(decoded)
            guard let parsed = IPPCodec.parseRequest(prefix) else {
                if prefix.count > Self.maximumAttributeBytes {
                    respondError(400, "Bad Request")
                    return false
                }
                return true
            }
            request = parsed
            let documentStart = parsed.documentOffset < prefix.count ? prefix.startIndex + parsed.documentOffset : prefix.endIndex
            rest = parsed.documentOffset < prefix.count ? prefix.subdata(in: documentStart ..< prefix.endIndex) : Data()
            prefix = Data()
        }
        guard !rest.isEmpty, request?.operation == IPP.Operation.printJob else { return true }
        do {
            try openDocument()
            try document?.write(contentsOf: rest)
            return true
        } catch {
            respondError(500, "Internal Server Error")
            return false
        }
    }

    private func finishRequest() {
        let currentRequest = request
        let documentPath = documentURL
        request = nil
        prefix = Data()
        if let document {
            try? document.close()
        }
        document = nil
        documentURL = nil
        guard let currentRequest else {
            respondError(400, "Bad Request")
            return
        }
        let body = handler(currentRequest, documentPath)
            ?? currentRequest.response(status: IPP.Status.serverErrorInternalError)
        // A rejected job leaves its temporary file behind; a saved one has already been moved.
        if let documentPath, FileManager.default.fileExists(atPath: documentPath.path) {
            try? FileManager.default.removeItem(at: documentPath)
        }
        var response = Data(Array(responseHead(
            status: "200 OK",
            contentType: "application/ipp",
            contentLength: body.count,
            keepAlive: head?.keepAlive ?? false
        ).utf8))
        response.append(body)
        send(response, closeAfter: !(head?.keepAlive ?? false))
    }

    private func respondError(_ code: Int, _ message: String) {
        let body = Data((String(code) + " " + message + Self.crlf).utf8)
        var response = Data(Array(responseHead(
            status: String(code) + " " + message,
            contentType: "text/plain; charset=utf-8",
            contentLength: body.count,
            keepAlive: false
        ).utf8))
        response.append(body)
        send(response, closeAfter: true)
    }

    private func responseHead(status: String, contentType: String, contentLength: Int, keepAlive: Bool) -> String {
        [
            "HTTP/1.1 " + status,
            "Server: " + serverName,
            "Content-Type: " + contentType,
            "Content-Length: " + String(contentLength),
            "Connection: " + (keepAlive ? "keep-alive" : "close")
        ].joined(separator: Self.crlf) + Self.crlf + Self.crlf
    }

    private func send(_ data: Data, closeAfter: Bool) {
        connection.send(
            content: data,
            contentContext: .defaultMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] error in
                guard let self, !self.closed else { return }
                if error != nil || closeAfter {
                    self.close()
                    return
                }
                self.reset()
                self.receive()
            }
        )
    }

    private func reset() {
        head = nil
        framing = nil
        chunkPhase = .size
        chunkRemaining = 0
        rawBytes = []
        bodyBytes = 0
    }

    private func openDocument() throws {
        guard document == nil else { return }
        let url = pendingDirectory.appendingPathComponent(".incoming-" + UUID().uuidString + ".part")
        let manager = FileManager.default
        try manager.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        guard manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        documentURL = url
        document = try FileHandle(forWritingTo: url)
    }

    /// Decodes as much of the buffered chunked body as possible.
    private func decodeChunked() -> (data: Data, done: Bool)? {
        var decoded: [UInt8] = []
        var index = 0
        let count = rawBytes.count
        decodeLoop: while index < count {
            switch chunkPhase {
            case .size:
                guard let lineEnd = Self.indexOf(rawBytes, Self.crlfBytes, from: index) else { break decodeLoop }
                let line = String(decoding: rawBytes[index ..< lineEnd], as: UTF8.self)
                let sizeText = line.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else { return nil }
                index = lineEnd + Self.crlfBytes.count
                if size == 0 {
                    chunkPhase = .trailers
                } else {
                    chunkRemaining = size
                    chunkPhase = .data
                }
            case .data:
                let take = min(chunkRemaining, count - index)
                guard take > 0 else { break decodeLoop }
                decoded.append(contentsOf: rawBytes[index ..< index + take])
                index += take
                chunkRemaining -= take
                if chunkRemaining == 0 {
                    chunkPhase = .crlf
                }
            case .crlf:
                guard index + Self.crlfBytes.count <= count else { break decodeLoop }
                guard Array(rawBytes[index ..< index + Self.crlfBytes.count]) == Self.crlfBytes else { return nil }
                index += Self.crlfBytes.count
                chunkPhase = .size
            case .trailers:
                guard let lineEnd = Self.indexOf(rawBytes, Self.crlfBytes, from: index) else { break decodeLoop }
                let isEmpty = lineEnd == index
                index = lineEnd + Self.crlfBytes.count
                if isEmpty {
                    rawBytes.removeFirst(index)
                    return (Data(decoded), true)
                }
            }
        }
        if index > 0 {
            rawBytes.removeFirst(index)
        }
        return (Data(decoded), false)
    }

    private static func parseHead(_ text: String) -> Head? {
        let lines = text.components(separatedBy: crlf)
        let requestLine = lines.first?.split(separator: " ", omittingEmptySubsequences: true) ?? []
        guard requestLine.count == 3 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Head(method: String(requestLine[0]).uppercased(), headers: headers)
    }

    private static func indexOf(_ bytes: [UInt8], _ pattern: [UInt8], from start: Int) -> Int? {
        guard bytes.count >= pattern.count, start <= bytes.count - pattern.count else { return nil }
        for index in start ... bytes.count - pattern.count where Array(bytes[index ..< index + pattern.count]) == pattern {
            return index
        }
        return nil
    }
}
