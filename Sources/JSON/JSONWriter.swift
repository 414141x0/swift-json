// Writing JSON (RFC 8259).

import SIMDKit

/// Writes JSON.
///
/// ```swift
/// var json = JSONWriter()
/// json.object {
///     $0.field("status", text)
///     $0.field("in_reply_to_id", parent?.id)      // Isn't there if there is none
///     $0.field("poll") {
///         $0.object {
///             $0.field("options", options)
///             $0.field("expires_in", 86400)
///         }
///     }
/// }
/// send(json.bytes)
/// ```
///
/// Commas and quotes come by themselves. Whether every field has one value, and an object only fields, is up to you.
public struct JSONWriter: Sendable {
    public private(set) var bytes: [UInt8] = []
    /// Whether something is before what comes next.
    private var follows = false

    public init() {}

    public var string: String { String(decoding: bytes, as: UTF8.self) }

    public mutating func object(_ fields: (inout JSONWriter) -> Void) { nest(0x7B, 0x7D, fields) }
    public mutating func array(_ elements: (inout JSONWriter) -> Void) { nest(0x5B, 0x5D, elements) }

    /// Writes a value: one of an array, or everything.
    public mutating func value(_ value: some JSONWritable) {
        begin()
        follows = false
        value.write(to: &self)
        follows = true
    }
    /// Writes a field of an object. Nothing for nil; write ``JSONNull`` if there should be a `null`.
    public mutating func field(_ name: String, _ value: (some JSONWritable)?) {
        guard let value else { return }
        field(name) { $0.value(value) }
    }
    /// Writes a field of an object, with what `value` writes.
    public mutating func field(_ name: String, _ value: (inout JSONWriter) -> Void) {
        begin()
        text(name)
        bytes.append(0x3A)
        follows = false
        value(&self)
        follows = true
    }
    /// Writes what is JSON already.
    public mutating func raw(_ json: Span<UInt8>) {
        begin()
        for i in json.indices { bytes.append(json[i]) }
        follows = true
    }

    private mutating func begin() { if follows { bytes.append(0x2C) } }
    private mutating func nest(_ start: UInt8, _ end: UInt8, _ body: (inout JSONWriter) -> Void) {
        begin()
        bytes.append(start)
        follows = false
        body(&self)
        bytes.append(end)
        follows = true
    }

    fileprivate mutating func word(_ word: String) { bytes += word.utf8 }
    fileprivate mutating func text(_ text: String) {
        bytes.append(0x22)
        let span = text.utf8Span.span
        if span.bytes.firstByte(where: { ($0 .== 0x22) .| ($0 .== 0x5C) .| ($0 .< 0x20) }) == nil { bytes += text.utf8 } else {
            for i in span.indices {
                let byte = span[i]
                switch byte {
                case 0x22, 0x5C: bytes.append(0x5C); bytes.append(byte)
                case 0x0A: word("\\n")
                case 0x0D: word("\\r")
                case 0x09: word("\\t")
                case ..<0x20:
                    word(byte < 0x10 ? "\\u000" : "\\u001")
                    bytes.append((byte & 15) &+ (byte & 15 < 10 ? 0x30 : 0x57))
                default: bytes.append(byte)
                }
            }
        }
        bytes.append(0x22)
    }
}

/// Something that can be written as JSON. Make your own types ones:
///
/// ```swift
/// extension Point: JSONWritable {
///     func write(to json: inout JSONWriter) {
///         json.object { $0.field("x", x); $0.field("y", y) }
///     }
/// }
/// ```
public protocol JSONWritable {
    /// Writes exactly one value.
    func write(to json: inout JSONWriter)
}

extension String: JSONWritable { public func write(to json: inout JSONWriter) { json.text(self) } }
extension Bool: JSONWritable { public func write(to json: inout JSONWriter) { json.word(self ? "true" : "false") } }
extension Int: JSONWritable { public func write(to json: inout JSONWriter) { json.word(description) } }
extension UInt64: JSONWritable { public func write(to json: inout JSONWriter) { json.word(description) } }
/// With as many digits as it takes to read the same number again. JSON has no word for infinity, so that is `null`.
extension Double: JSONWritable { public func write(to json: inout JSONWriter) { json.word(isFinite ? description : "null") } }
extension Array: JSONWritable where Element: JSONWritable {
    public func write(to json: inout JSONWriter) { json.array { for one in self { $0.value(one) } } }
}
/// A `null`.
public struct JSONNull: JSONWritable, Sendable {
    public init() {}
    public func write(to json: inout JSONWriter) { json.word("null") }
}
