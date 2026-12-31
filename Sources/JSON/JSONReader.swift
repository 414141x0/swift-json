// Reading JSON (RFC 8259).

import SIMDKit

/// Reads JSON from front to back, straight into your own types, without a tree of everything in between.
///
/// ```swift
/// var json = JSONReader(bytes.span)
/// json.object { key, json in
///     switch key {
///     case "name": json.read(&name)
///     case "followers": json.read(&followers)
///     case "tags": tags = json.compactMap { $0.string() }
///     default: break
///     }
/// }
/// ```
///
/// What is asked for and isn't there comes back as nil and is left where it is: a `null` instead of a name, or a name instead of a number. ``object(_:)`` and ``array(_:)`` go past whatever nobody has read, so an app gets by with fields it doesn't know and with ones that aren't as promised.
///
/// JSON that ends early or isn't any sets ``isBroken``. What was read until then stays.
public struct JSONReader: ~Escapable {
    @usableFromInline let bytes: Span<UInt8>
    @usableFromInline var at = 0
    private var depth = 0
    /// Whether something wasn't JSON. Nothing more is read then.
    public private(set) var isBroken = false

    /// How many objects and arrays can be inside of each other. More can be skipped, but not read, since each takes room on the stack.
    public static let deepest = 128

    @_lifetime(copy bytes)
    public init(_ bytes: Span<UInt8>) { self.bytes = bytes }

    /// Whether everything has been read, and was JSON.
    public mutating func isAtEnd() -> Bool { next() == nil && !isBroken }

    // MARK: What has others in it

    /// Goes through the fields of an object. If `field` throws, that ends it, and the reader stays where it is then.
    /// - Returns: Whether there is one here.
    @discardableResult
    public mutating func object<Problem: Error>(_ field: (JSONKey, inout JSONReader) throws(Problem) -> Void) throws(Problem) -> Bool {
        guard open(0x7B) else { return false }
        if !take(0x7D) {
            repeat {
                guard let key = quoted(), take(0x3A) else { fail(); break }
                _ = next()
                let start = at
                if key.isEscaped {
                    let plain = Array(Self.string(key.bytes, isEscaped: true).utf8)
                    try field(JSONKey(bytes: plain.span), &self)
                } else { try field(JSONKey(bytes: key.bytes), &self) }
                if at == start { skip() }
            } while take(0x2C)
            if !take(0x7D) { fail() }
        }
        depth &-= 1
        return true
    }

    /// Goes through the elements of an array.
    /// - Returns: Whether there is one here.
    @discardableResult
    public mutating func array<Problem: Error>(_ element: (inout JSONReader) throws(Problem) -> Void) throws(Problem) -> Bool {
        guard open(0x5B) else { return false }
        if !take(0x5D) {
            repeat {
                _ = next()
                let start = at
                try element(&self)
                if at == start { skip() }
            } while take(0x2C)
            if !take(0x5D) { fail() }
        }
        depth &-= 1
        return true
    }

    /// What `element` makes of the elements of an array, without those it makes nothing of. Empty if there is no array here.
    @inlinable
    public mutating func compactMap<Element, Problem: Error>(_ element: (inout JSONReader) throws(Problem) -> Element?) throws(Problem) -> [Element] {
        var all: [Element] = []
        try array { json throws(Problem) in if let one = try element(&json) { all.append(one) } }
        return all
    }

    // MARK: Values

    /// A string. Halves of characters, which JSON can have in it, become "�".
    public mutating func string() -> String? {
        guard next() == 0x22, let text = quoted() else { return nil }
        return Self.string(text.bytes, isEscaped: text.isEscaped)
    }

    /// The bytes that a string has as Base64, with either kind of letters, or nil if it isn't that.
    public mutating func base64() -> [UInt8]? {
        let start = at
        if next() == 0x22, let text = quoted() {
            let bytes = text.isEscaped ? Base64.decode(Array(Self.string(text.bytes, isEscaped: true).utf8).span) : Base64.decode(text.bytes)
            if let bytes { return bytes }
            at = start
        }
        return nil
    }

    /// A whole number that fits into `Number`, such as `Int` or `UInt64`. Also one in quotes, since that is how large ones are sent to JavaScript.
    ///
    /// It is exact, also if it is written as `3.0` or `12e2`: what isn't whole or doesn't fit is nil, and never another number near it.
    @inlinable
    public mutating func integer<Number: FixedWidthInteger>(_ type: Number.Type = Number.self) -> Number? {
        let start = at
        if let (size, isNegative) = whole() {
            if !isNegative { if let value = Number(exactly: size) { return value } }
            else if let value = Number(exactly: 0 - Int128(size)) { return value }
        } else if Number.bitWidth > 64, let value = large(type) { return value }
        at = start
        return nil
    }
    /// One of more than 64 bits.
    @inlinable
    mutating func large<Number: FixedWidthInteger>(_ type: Number.Type) -> Number? {
        guard let digits = numeral() else { return nil }
        let isNegative = digits[0] == 0x2D
        var value = Number.zero
        for i in (isNegative ? 1 : 0)..<digits.count {
            guard digits[i] &- 0x30 < 10 else { return nil }
            let (tens, a) = value.multipliedReportingOverflow(by: 10), digit = Number(digits[i] &- 0x30)
            let (sum, b) = isNegative ? tens.subtractingReportingOverflow(digit) : tens.addingReportingOverflow(digit)
            guard !a, !b else { return nil }
            value = sum
        }
        return value
    }

    /// The nearest number there is to what is written. Also one in quotes.
    public mutating func double() -> Double? {
        let start = at
        if let number = decimal(), let value = number.double ?? Double(text(number)), value.isFinite { return value }
        at = start
        return nil
    }
    /// The same for `Float`. By way of ``double()`` it would be rounded twice, and sometimes be the second nearest.
    public mutating func float() -> Float? {
        let start = at
        if let number = decimal(), let value = number.float ?? Float(text(number)), value.isFinite { return value }
        at = start
        return nil
    }

    public mutating func bool() -> Bool? {
        guard let first = next() else { return nil }
        if first == 0x74, take(0x6575_7274, at) { return true }
        return first == 0x66 && take(0x6573_6C61, at &+ 1) ? false : nil
    }

    /// Takes a `null`.
    /// - Returns: Whether there is one here.
    @discardableResult
    public mutating func null() -> Bool { next() == 0x6E && take(0x6C6C_756E, at) }

    /// Goes through values that stand one after another, such as one on each line.
    ///
    ///     json.values { if let entry = Entry(&$0) { log.append(entry) } }
    public mutating func values<Problem: Error>(_ value: (inout JSONReader) throws(Problem) -> Void) throws(Problem) {
        while next() != nil {
            let start = at
            try value(&self)
            if at == start { skip() }
        }
    }

    /// Goes past a value, whatever is in it. Inside of objects and arrays, only their ends are looked for.
    public mutating func skip() {
        guard let first = next() else { return fail() }
        switch first {
        case 0x22: if quoted() == nil { fail() }
        case 0x7B, 0x5B: if let end = Self.end(bytes.bytes, from: at) { at = end } else { fail() }
        default: if literal() == 0 { fail() }
        }
    }

    /// The bytes of a value as they are, to read it later or never.
    @_lifetime(copy self)
    public mutating func raw() -> Span<UInt8> {
        _ = next()
        let start = at
        skip()
        return bytes.extracting(start..<(isBroken ? start : at))
    }

    // MARK: Bytes

    /// Goes on where a copy of it has got to.
    @usableFromInline
    mutating func go(to copy: borrowing JSONReader) { at = copy.at; isBroken = copy.isBroken }
    private mutating func fail() { isBroken = true; at = bytes.count }

    /// The next byte that isn't space. Nothing is taken.
    @inline(__always)
    mutating func next() -> UInt8? {
        if at < bytes.count, bytes[at] > 0x20 { return bytes[at] }
        // Mostly the one after a colon.
        if at &+ 1 < bytes.count, bytes[at] == 0x20, bytes[at &+ 1] > 0x20 { at &+= 1; return bytes[at] }
        return afterSpace()
    }
    private mutating func afterSpace() -> UInt8? {
        while at < bytes.count {
            let byte = bytes[at]
            switch byte {
            case 0x20, 0x09, 0x0D: at &+= 1
            // What comes after a new line is often far to the right.
            case 0x0A: at = find(from: at &+ 1) { ($0 .> 0x20) .| ($0 .< 0x20) } ?? bytes.count
            default: return byte
            }
        }
        return nil
    }
    @inline(__always)
    mutating func take(_ byte: UInt8) -> Bool {
        guard next() == byte else { return false }
        at &+= 1
        return true
    }
    private mutating func open(_ byte: UInt8) -> Bool {
        guard depth < Self.deepest, take(byte) else { return false }
        depth &+= 1
        return true
    }
    /// The first byte that passes a test and is probably near.
    @inline(__always)
    func find(from i: Int, _ test: (SIMD16<UInt8>) -> ByteMask) -> Int? {
        guard i &+ 16 <= bytes.count else { return bytes.bytes.firstByte(from: i, where: test) }
        let mask = test(bytes.bytes.load(fromByteOffset: i, as: SIMD16<UInt8>.self)), place = mask.first
        return place < 16 ? i &+ place : bytes.bytes.firstByte(from: i &+ 16, where: test)
    }
    /// Goes past four letters, if they are there and nothing else follows.
    private mutating func take(_ letters: UInt32, _ start: Int) -> Bool {
        guard start &+ 4 <= bytes.count, bytes.bytes.load(fromByteOffset: start, as: UInt32.self) == letters, isEnd(start &+ 4) else { return false }
        at = start &+ 4
        return true
    }
    /// Whether a number or a word can end here.
    @inline(__always)
    private func isEnd(_ i: Int) -> Bool {
        guard i < bytes.count else { return true }
        return switch bytes[i] {
        case ...0x20, 0x22, 0x2C, 0x3A, 0x5B, 0x5D, 0x7B, 0x7D: true
        default: false
        }
    }
    /// Goes past a number or a word, and says how long it is.
    private mutating func literal() -> Int {
        let start = at
        while !isEnd(at) { at &+= 1 }
        return at &- start
    }

    private struct Quoted: ~Escapable {
        let bytes: Span<UInt8>, isEscaped: Bool
        @_lifetime(copy bytes)
        init(_ bytes: Span<UInt8>, _ isEscaped: Bool) { self.bytes = bytes; self.isEscaped = isEscaped }
    }
    /// What is between quotes.
    @_lifetime(copy self)
    private mutating func quoted() -> Quoted? {
        guard take(0x22) else { return nil }
        let start = at
        var isEscaped = false
        while let i = find(from: at, { ($0 .== 0x22) .| ($0 .== 0x5C) }) {
            if bytes[i] == 0x22 {
                at = i &+ 1
                return Quoted(bytes.extracting(start..<i), isEscaped)
            }
            isEscaped = true
            at = i &+ 2
            if at > bytes.count { break }
        }
        fail()
        return nil
    }

    // MARK: Numbers

    /// The next number as its digits say.
    mutating func decimal() -> JSONDecimal? {
        guard let first = next() else { return nil }
        if first == 0x22 {
            guard let text = quoted()?.bytes, let number = JSONDecimal(text, from: 0), number.end == text.count else { return nil }
            // Where it is in everything, for those who want to read it another way.
            return number.moved(by: at &- 1 &- text.count)
        }
        guard let number = JSONDecimal(bytes, from: at), isEnd(number.end) else { return nil }
        at = number.end
        return number
    }
    private func text(_ number: JSONDecimal) -> String { Self.string(bytes.extracting(number.start..<number.end), isEscaped: false) }

    /// The next number if it is a whole one with 64 bits at most.
    @usableFromInline
    mutating func whole() -> (size: UInt64, isNegative: Bool)? {
        let start = at
        if let number = decimal(), let size = number.whole { return (size, number.isNegative) }
        at = start
        return nil
    }
    /// How the next number is written.
    @_lifetime(copy self)
    @usableFromInline
    mutating func numeral() -> Span<UInt8>? {
        guard let number = decimal() else { return nil }
        return bytes.extracting(number.start..<number.end)
    }

    // MARK: Text

    static func string(_ text: Span<UInt8>, isEscaped: Bool) -> String {
        guard isEscaped else {
            if let valid = try? UTF8Span(validating: text) { return String(copying: valid) }
            return String(decoding: [UInt8](capacity: text.count) { for i in text.indices { $0.append(text[i]) } }, as: UTF8.self)
        }
        // It gets shorter, but for escapes that aren't right: two bytes become the three of a "�".
        return withTemporaryAllocation(of: UInt8.self, capacity: text.count &* 2) { out in
            unescape(text, into: &out)
            return string(out.span, isEscaped: false)
        }
    }
    private static func unescape(_ text: Span<UInt8>, into out: inout OutputSpan<UInt8>) {
        var i = 0
        while i < text.count {
            let end = text.bytes.firstByte(from: i) { $0 .== 0x5C } ?? text.count
            for k in i..<end { out.append(text[k]) }
            i = end &+ 2
            guard end &+ 1 < text.count else { break }
            switch text[end &+ 1] {
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0C)
            case 0x6E: out.append(0x0A)
            case 0x72: out.append(0x0D)
            case 0x74: out.append(0x09)
            case 0x75:
                var code = unit(text, i)
                if let high = code {
                    i &+= 4
                    if high &>> 10 == 0x36, i &+ 1 < text.count, text[i] == 0x5C, text[i &+ 1] == 0x75, let low = unit(text, i &+ 2), low &>> 10 == 0x37 {
                        code = 0x10000 &+ (high & 0x3FF) &<< 10 | (low & 0x3FF)
                        i &+= 6
                    }
                }
                for byte in UTF8.encode(code.flatMap { Unicode.Scalar($0) } ?? "\u{FFFD}")! { out.append(byte) }
            case let other: out.append(other)
            }
        }
    }
    /// The four digits after \u.
    static func unit(_ text: Span<UInt8>, _ start: Int) -> UInt32? {
        guard start &+ 4 <= text.count else { return nil }
        var code: UInt32 = 0
        for i in start..<start &+ 4 {
            let digit = text[i] &- 0x30, letter = (text[i] | 0x20) &- 0x61
            guard digit < 10 || letter < 6 else { return nil }
            code = code &<< 4 | UInt32(digit < 10 ? digit : letter &+ 10)
        }
        return code
    }
}

/// The name of a field. `switch` compares it with strings, and makes none for that.
public struct JSONKey: ~Escapable {
    public let bytes: Span<UInt8>

    @usableFromInline @_lifetime(copy bytes)
    init(bytes: Span<UInt8>) { self.bytes = bytes }

    public var string: String { JSONReader.string(bytes, isEscaped: false) }

    // Most names have another length, which is known without looking at them.
    @inlinable @inline(always) public static func == (key: borrowing JSONKey, name: String) -> Bool { name.utf8.count == key.bytes.count && key.isSame(as: name) }
    @inlinable @inline(always) public static func ~= (name: String, key: borrowing JSONKey) -> Bool { key == name }

    /// Compares it with a name of the same length.
    @usableFromInline
    func isSame(as name: String) -> Bool {
        let a = bytes.bytes, b = name.utf8Span.span.bytes, count = a.byteCount
        guard count >= 8 else {
            for i in 0..<count where a.load(fromByteOffset: i, as: UInt8.self) != b.load(fromByteOffset: i, as: UInt8.self) { return false }
            return true
        }
        // Eight at a time, and the last eight, whether some of them were there before or not.
        var i = 0
        while i < count {
            let place = min(i, count &- 8)
            if a.load(fromByteOffset: place, as: UInt64.self) != b.load(fromByteOffset: place, as: UInt64.self) { return false }
            i &+= 8
        }
        return true
    }
}
