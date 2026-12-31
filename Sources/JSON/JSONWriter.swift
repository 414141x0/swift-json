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
    @usableFromInline var follows = false

    public init() {}

    public var string: String { String(decoding: bytes, as: UTF8.self) }

    /// If `fields` throws, what is written until then has no end.
    public mutating func object<Problem: Error>(_ fields: (inout JSONWriter) throws(Problem) -> Void) throws(Problem) { try nest(0x7B, 0x7D, fields) }
    public mutating func array<Problem: Error>(_ elements: (inout JSONWriter) throws(Problem) -> Void) throws(Problem) { try nest(0x5B, 0x5D, elements) }

    /// Writes a value: one of an array, or everything.
    @inlinable
    public mutating func value(_ value: some JSONWritable) {
        begin()
        value.write(to: &self)
        end()
    }
    /// Writes a field of an object. Nothing for nil; write ``JSONNull`` if there should be a `null`.
    @inlinable
    public mutating func field(_ name: String, _ value: (some JSONWritable)?) {
        guard let value else { return }
        begin(name)
        value.write(to: &self)
        end()
    }
    /// Writes a field of an object, with what `value` writes.
    @inlinable
    public mutating func field<Problem: Error>(_ name: String, _ value: (inout JSONWriter) throws(Problem) -> Void) throws(Problem) {
        begin(name)
        try value(&self)
        end()
    }
    /// Writes a field with bytes as Base64, since JSON has only text. ``JSONReader/base64()`` reads it.
    public mutating func field(_ name: String, base64 bytes: Span<UInt8>, forURLs: Bool = false) {
        begin(name)
        value(base64: bytes, forURLs: forURLs)
    }
    public mutating func value(base64 bytes: Span<UInt8>, forURLs: Bool = false) {
        begin()
        self.bytes.append(0x22)
        self.bytes += Base64.encode(bytes, forURLs: forURLs)
        self.bytes.append(0x22)
        end()
    }
    /// Writes text that is only bytes as yet, without making a `String` of it.
    public mutating func value(_ text: UTF8Span) {
        begin()
        self.text(text)
        end()
    }
    /// Writes what is JSON already.
    public mutating func raw(_ json: Span<UInt8>) {
        begin()
        bytes.append(addingCapacity: json.count &+ 16) { for i in stride(from: 0, to: json.count, by: 16) { $0.append(json.bytes.vector(at: i), count: min(16, json.count &- i)) } }
        end()
    }

    @usableFromInline
    mutating func begin() {
        if follows { bytes.append(0x2C) }
        follows = false
    }
    @usableFromInline
    mutating func begin(_ name: String) { text(name.utf8Span, isName: true) }
    @inlinable
    mutating func end() { follows = true }
    private mutating func nest<Problem: Error>(_ start: UInt8, _ end: UInt8, _ body: (inout JSONWriter) throws(Problem) -> Void) throws(Problem) {
        begin()
        bytes.append(start)
        try body(&self)
        bytes.append(end)
        follows = true
    }

    fileprivate mutating func word(_ word: String) { bytes += word.utf8 }
    fileprivate mutating func word(_ letters: SIMD4<UInt8>) { bytes.append(addingCapacity: 4) { for i in 0..<4 { $0.append(letters[i]) } } }
    /// Digits from the last to the first, which is the way they come out.
    fileprivate mutating func number(_ size: UInt64, isNegative: Bool) {
        var digits = InlineArray<20, UInt8>(repeating: 0x2D), first = 20, rest = size
        repeat {
            first &-= 1
            let (tens, ones) = rest.quotientAndRemainder(dividingBy: 10)
            digits[first] = 0x30 &+ UInt8(truncatingIfNeeded: ones)
            rest = tens
        } while rest > 0
        bytes.append(addingCapacity: 21) {
            if isNegative { $0.append(0x2D) }
            for i in first..<20 { $0.append(digits[i]) }
        }
    }
    /// - Parameter isName: Whether it is the name of a field, with a comma before it if something is there, and a colon after it.
    fileprivate mutating func text(_ text: UTF8Span, isName: Bool = false) {
        let span = text.span.bytes, count = span.byteCount
        var i = 0, isOpen = false
        repeat {
            // Room for all, if little of it has to be written in another way.
            bytes.append(addingCapacity: count &- i &+ 64) { out in
                if !isOpen {
                    if isName, follows { out.append(0x2C) }
                    out.append(0x22)
                    isOpen = true
                }
                while i < count, out.freeCapacity >= 32 {
                    let vector = span.vector(at: i), end = min(16, count &- i), special = ((vector .== 0x22) .| (vector .== 0x5C) .| (vector .< 0x20)).first
                    out.append(vector, count: min(special, end))
                    i &+= special
                    if special < end { Self.escape(vector[special], into: &out); i &+= 1 }
                }
                guard i >= count else { return }
                out.append(0x22)
                if isName { out.append(0x3A) }
            }
        } while i < count
        if isName { follows = false }
    }
    @_lifetime(out: copy out)
    private static func escape(_ byte: UInt8, into out: inout OutputSpan<UInt8>) {
        out.append(0x5C)
        switch byte {
        case 0x22, 0x5C: out.append(byte)
        case 0x0A: out.append(0x6E)
        case 0x0D: out.append(0x72)
        case 0x09: out.append(0x74)
        default:
            out.append(0x75); out.append(0x30); out.append(0x30)
            out.append(0x30 | byte &>> 4)
            out.append((byte & 15) &+ (byte & 15 < 10 ? 0x30 : 0x57))
        }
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

extension String: JSONWritable { public func write(to json: inout JSONWriter) { json.text(utf8Span) } }
extension Bool: JSONWritable { public func write(to json: inout JSONWriter) { if self { json.word(SIMD4(0x74, 0x72, 0x75, 0x65)) } else { json.word("false") } } }
extension JSONWritable where Self: FixedWidthInteger {
    /// Writes all of its digits. Readers in JavaScript round what is larger than 2^53; for those write large ones as a string: `String(id)`.
    public func write(to json: inout JSONWriter) {
        if let size = UInt64(exactly: magnitude) { json.number(size, isNegative: self < 0) } else { json.word(String(self)) }
    }
}
extension Int: JSONWritable {}
extension Int8: JSONWritable {}
extension Int16: JSONWritable {}
extension Int32: JSONWritable {}
extension Int64: JSONWritable {}
extension Int128: JSONWritable {}
extension UInt: JSONWritable {}
extension UInt8: JSONWritable {}
extension UInt16: JSONWritable {}
extension UInt32: JSONWritable {}
extension UInt64: JSONWritable {}
extension UInt128: JSONWritable {}
/// With as many digits as it takes to read the same number again. JSON has no word for infinity, so that is `null`.
extension Double: JSONWritable { public func write(to json: inout JSONWriter) { json.word(isFinite ? description : "null") } }
extension Float: JSONWritable { public func write(to json: inout JSONWriter) { json.word(isFinite ? description : "null") } }
extension Array: JSONWritable where Element: JSONWritable {
    @inlinable public func write(to json: inout JSONWriter) { json.array { for one in self { $0.value(one) } } }
}
/// A `null`.
public struct JSONNull: JSONWritable, Sendable {
    public init() {}
    public func write(to json: inout JSONWriter) { json.word(SIMD4(0x6E, 0x75, 0x6C, 0x6C)) }
}
