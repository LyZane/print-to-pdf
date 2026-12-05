import Foundation

/// A PDF that CUPS delivered to the built-in print server.
struct IPPPrintJob: Equatable {
    let jobID: Int32
    let title: String
    let originator: String
    let fileURL: URL
    let byteCount: Int
}

/// One received or rejected print job. Reports show it without the document title.
struct IPPPrintJobEvent: Equatable {
    let timestamp: Date
    let jobID: Int32
    let result: String
    let byteCount: Int
}

/// Constants from RFC 8011 for the subset of IPP that the print server implements.
enum IPP {
    enum ValueTag {
        static let integer: UInt8 = 0x21
        static let boolean: UInt8 = 0x22
        static let enumeration: UInt8 = 0x23
        static let dateTime: UInt8 = 0x31
        static let range: UInt8 = 0x33
        static let beginCollection: UInt8 = 0x34
        static let endCollection: UInt8 = 0x37
        static let text: UInt8 = 0x41
        static let name: UInt8 = 0x42
        static let keyword: UInt8 = 0x44
        static let uri: UInt8 = 0x45
        static let charset: UInt8 = 0x47
        static let naturalLanguage: UInt8 = 0x48
        static let mimeType: UInt8 = 0x49
        static let memberName: UInt8 = 0x4A
    }

    enum GroupTag {
        static let operation: UInt8 = 0x01
        static let job: UInt8 = 0x02
        static let end: UInt8 = 0x03
        static let printer: UInt8 = 0x04
    }

    enum Operation {
        static let printJob: UInt16 = 0x0002
        static let validateJob: UInt16 = 0x0004
        static let cancelJob: UInt16 = 0x0008
        static let getJobAttributes: UInt16 = 0x0009
        static let getJobs: UInt16 = 0x000A
        static let getPrinterAttributes: UInt16 = 0x000B
    }

    enum Status {
        static let successfulOK: UInt16 = 0x0000
        static let clientErrorBadRequest: UInt16 = 0x0400
        static let clientErrorNotFound: UInt16 = 0x0406
        static let clientErrorRequestEntityTooLarge: UInt16 = 0x0408
        static let clientErrorDocumentFormatNotSupported: UInt16 = 0x040B
        static let serverErrorInternalError: UInt16 = 0x0500
        static let serverErrorOperationNotSupported: UInt16 = 0x0501
        static let serverErrorVersionNotSupported: UInt16 = 0x0503
    }
}

struct IPPAttribute: Equatable {
    let group: UInt8
    let tag: UInt8
    let name: String
    let value: Data
}

/// The attribute section of one IPP request. The document, if any, starts at `documentOffset`.
struct IPPRequest: Equatable {
    let versionMajor: UInt8
    let versionMinor: UInt8
    let operation: UInt16
    let requestID: UInt32
    let attributes: [IPPAttribute]
    let documentOffset: Int

    func first(_ name: String) -> IPPAttribute? {
        attributes.first { $0.name == name }
    }

    func text(_ name: String) -> String? {
        guard let attribute = first(name) else { return nil }
        switch attribute.tag {
        case IPP.ValueTag.text, IPP.ValueTag.name, IPP.ValueTag.keyword, IPP.ValueTag.uri,
             IPP.ValueTag.charset, IPP.ValueTag.naturalLanguage, IPP.ValueTag.mimeType:
            return String(decoding: attribute.value, as: UTF8.self)
        default:
            return nil
        }
    }

    func integer(_ name: String) -> Int32? {
        guard let attribute = first(name), attribute.value.count == 4 else { return nil }
        return attribute.value.reduce(Int32(0)) { ($0 << 8) | Int32($1) }
    }

    func response(status: UInt16, _ fill: ((IPPResponseBuilder) -> Void)? = nil) -> Data {
        let builder = IPPResponseBuilder(
            versionMajor: versionMajor,
            versionMinor: versionMinor,
            status: status,
            requestID: requestID
        )
        builder.beginGroup(IPP.GroupTag.operation)
        builder.add("attributes-charset", tag: IPP.ValueTag.charset, ["utf-8"])
        builder.add("attributes-natural-language", tag: IPP.ValueTag.naturalLanguage, ["en"])
        fill?(builder)
        return builder.end()
    }
}

enum IPPCodec {
    /// Returns nil while the attribute section is still incomplete or malformed.
    static func parseRequest(_ data: Data) -> IPPRequest? {
        let count = data.count
        guard count >= 8 else { return nil }
        let base = data.startIndex

        func byte(_ offset: Int) -> UInt8 {
            data[data.index(base, offsetBy: offset)]
        }

        func uint16(_ offset: Int) -> UInt16 {
            UInt16(byte(offset)) << 8 | UInt16(byte(offset + 1))
        }

        var offset = 8
        var group: UInt8 = 0
        var attributes: [IPPAttribute] = []
        while offset < count {
            let tag = byte(offset)
            offset += 1
            if tag == IPP.GroupTag.end {
                return IPPRequest(
                    versionMajor: byte(0),
                    versionMinor: byte(1),
                    operation: uint16(2),
                    requestID: UInt32(uint16(4)) << 16 | UInt32(uint16(6)),
                    attributes: attributes,
                    documentOffset: offset
                )
            }
            if tag < 0x10 {
                group = tag
                continue
            }
            guard offset + 2 <= count else { return nil }
            let nameLength = Int(uint16(offset))
            offset += 2
            guard offset + nameLength + 2 <= count else { return nil }
            let name = nameLength == 0
                ? ""
                : String(decoding: data[data.index(base, offsetBy: offset) ..< data.index(base, offsetBy: offset + nameLength)], as: UTF8.self)
            offset += nameLength
            let valueLength = Int(uint16(offset))
            offset += 2
            guard offset + valueLength <= count else { return nil }
            let valueStart = data.index(base, offsetBy: offset)
            let value = Data(data[valueStart ..< data.index(valueStart, offsetBy: valueLength)])
            offset += valueLength
            attributes.append(IPPAttribute(group: group, tag: tag, name: name, value: value))
        }
        return nil
    }
}

final class IPPResponseBuilder {
    private var data: Data

    init(versionMajor: UInt8, versionMinor: UInt8, status: UInt16, requestID: UInt32) {
        data = Data([versionMajor, versionMinor])
        append(status)
        append(requestID)
    }

    func beginGroup(_ tag: UInt8) {
        data.append(tag)
    }

    func add(_ name: String, tag: UInt8, _ values: [String]) {
        add(name, tag: tag, values.map { Data($0.utf8) })
    }

    func add(_ name: String, tag: UInt8, _ values: [Data]) {
        precondition(!values.isEmpty)
        for (index, value) in values.enumerated() {
            data.append(tag)
            append(UInt16(index == 0 ? name.utf8.count : 0))
            if index == 0 {
                data.append(contentsOf: Array(name.utf8))
            }
            append(UInt16(value.count))
            data.append(value)
        }
    }

    func charset(_ name: String, _ value: String) {
        add(name, tag: IPP.ValueTag.charset, [value])
    }

    func naturalLanguage(_ name: String, _ value: String) {
        add(name, tag: IPP.ValueTag.naturalLanguage, [value])
    }

    func text(_ name: String, _ value: String) {
        add(name, tag: IPP.ValueTag.text, [value])
    }

    func nameValue(_ name: String, _ value: String) {
        add(name, tag: IPP.ValueTag.name, [value])
    }

    func keyword(_ name: String, _ values: [String]) {
        add(name, tag: IPP.ValueTag.keyword, values)
    }

    func uri(_ name: String, _ value: String) {
        add(name, tag: IPP.ValueTag.uri, [value])
    }

    func mimeType(_ name: String, _ values: [String]) {
        add(name, tag: IPP.ValueTag.mimeType, values)
    }

    func integer(_ name: String, _ value: Int32) {
        add(name, tag: IPP.ValueTag.integer, [Self.bigEndian(value)])
    }

    func enumeration(_ name: String, _ values: [Int32]) {
        add(name, tag: IPP.ValueTag.enumeration, values.map(Self.bigEndian))
    }

    func boolean(_ name: String, _ value: Bool) {
        add(name, tag: IPP.ValueTag.boolean, [Data([value ? 1 : 0])])
    }

    func range(_ name: String, _ lower: Int32, _ upper: Int32) {
        add(name, tag: IPP.ValueTag.range, [Self.bigEndian(lower) + Self.bigEndian(upper)])
    }

    func dateTime(_ name: String, _ date: Date) {
        add(name, tag: IPP.ValueTag.dateTime, [Self.ippDateTime(date)])
    }

    // Collection members are encoded as nameless attributes between the two collection tags.
    func beginCollection(_ name: String) {
        add(name, tag: IPP.ValueTag.beginCollection, [Data()])
    }

    func endCollection() {
        add("", tag: IPP.ValueTag.endCollection, [Data()])
    }

    func memberName(_ value: String) {
        add("", tag: IPP.ValueTag.memberName, [value])
    }

    func end() -> Data {
        data.append(IPP.GroupTag.end)
        return data
    }

    private static func bigEndian(_ value: Int32) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    private static func bigEndian16(_ value: UInt16) -> Data {
        var big = value.bigEndian
        return withUnsafeBytes(of: &big) { Data($0) }
    }

    private static func ippDateTime(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = TimeZone.current.secondsFromGMT(for: date)
        let magnitude = abs(offset)
        return bigEndian16(UInt16(parts.year ?? 1900)) + Data([
                UInt8(parts.month ?? 1), UInt8(parts.day ?? 1), UInt8(parts.hour ?? 0),
                UInt8(parts.minute ?? 0), UInt8(parts.second ?? 0), 0,
                UInt8(UnicodeScalar(offset < 0 ? "-" : "+").value),
                UInt8(magnitude / 3600), UInt8((magnitude % 3600) / 60)
            ])
    }

    private func append(_ value: UInt16) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    private func append(_ value: UInt32) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }
}
