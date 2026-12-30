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
    private let bytes: Span<UInt8>
    private var at = 0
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

    /// Goes through the fields of an object.
    /// - Returns: Whether there is one here.
    @discardableResult
    public mutating func object(_ field: (JSONKey, inout JSONReader) -> Void) -> Bool {
        guard open(0x7B) else { return false }
        if !take(0x7D) {
            repeat {
                guard let key = quoted(), take(0x3A) else { fail(); break }
                _ = next()
                let start = at
                field(JSONKey(bytes: key.bytes, isEscaped: key.isEscaped), &self)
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
    public mutating func array(_ element: (inout JSONReader) -> Void) -> Bool {
        guard open(0x5B) else { return false }
        if !take(0x5D) {
            repeat {
                _ = next()
                let start = at
                element(&self)
                if at == start { skip() }
            } while take(0x2C)
            if !take(0x5D) { fail() }
        }
        depth &-= 1
        return true
    }

    /// What `element` makes of the elements of an array, without those it makes nothing of. Empty if there is no array here.
    public mutating func compactMap<Element>(_ element: (inout JSONReader) -> Element?) -> [Element] {
        var all: [Element] = []
        array { if let one = element(&$0) { all.append(one) } }
        return all
    }

    // MARK: Values

    /// A string. Halves of characters, which JSON can have in it, become "�".
    public mutating func string() -> String? {
        guard next() == 0x22, let text = quoted() else { return nil }
        return Self.string(text.bytes, isEscaped: text.isEscaped)
    }

    /// A whole number that fits into `Number`, such as `Int` or `UInt64`. Also one in quotes, since that is how large ones are sent to JavaScript.
    public mutating func integer<Number: FixedWidthInteger>(_ type: Number.Type = Number.self) -> Number? {
        let start = at
        if let digits = number(), let value = Self.integer(digits, as: type) { return value }
        at = start
        return nil
    }

    /// A number, to the last digit. Also one in quotes.
    public mutating func double() -> Double? {
        let start = at
        if let digits = number(), let value = Self.double(digits) { return value }
        at = start
        return nil
    }

    public mutating func bool() -> Bool? { take("true") ? true : take("false") ? false : nil }

    /// Takes a `null`.
    /// - Returns: Whether there is one here.
    @discardableResult
    public mutating func null() -> Bool { take("null") }

    /// Takes a string into a variable. If there is none here, the variable stays as it is, and so has the value for what is missing from the start.
    public mutating func read(_ value: inout String) { if let v = string() { value = v } }
    /// The same for whole numbers.
    public mutating func read<Number: FixedWidthInteger>(_ value: inout Number) { if let v = integer(Number.self) { value = v } }
    /// The same for numbers.
    public mutating func read(_ value: inout Double) { if let v = double() { value = v } }
    /// The same for true and false.
    public mutating func read(_ value: inout Bool) { if let v = bool() { value = v } }

    /// Goes past a value, whatever is in it. Inside of objects and arrays, only their ends are looked for.
    public mutating func skip() {
        guard let first = next() else { return fail() }
        switch first {
        case 0x22: if quoted() == nil { fail() }
        case 0x7B, 0x5B:
            var open = 0
            repeat {
                guard let i = bytes.bytes.firstByte(from: at, where: { ($0 .== 0x22) .| (($0 | 0x20) .== 0x7B) .| (($0 | 0x20) .== 0x7D) }) else { return fail() }
                at = i
                switch bytes[i] {
                case 0x22: if quoted() == nil { return fail() }
                case 0x7B, 0x5B: open &+= 1; at &+= 1
                default: open &-= 1; at &+= 1
                }
            } while open > 0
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

    private mutating func fail() { isBroken = true; at = bytes.count }

    /// The next byte that isn't space. Nothing is taken.
    private mutating func next() -> UInt8? {
        while at < bytes.count {
            let byte = bytes[at]
            if byte > 0x20 { return byte }
            guard byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 else { return byte }
            at &+= 1
        }
        return nil
    }
    private mutating func take(_ byte: UInt8) -> Bool {
        guard next() == byte else { return false }
        at &+= 1
        return true
    }
    private mutating func open(_ byte: UInt8) -> Bool {
        guard depth < Self.deepest, take(byte) else { return false }
        depth &+= 1
        return true
    }
    private mutating func take(_ word: String) -> Bool {
        guard next() == word.utf8.first else { return false }
        let start = at, end = start &+ literal()
        if JSONKey(bytes: bytes.extracting(start..<end), isEscaped: false).isEqual(word) { return true }
        at = start
        return false
    }
    /// Goes past a number or a word, and says how long it is.
    private mutating func literal() -> Int {
        let start = at
        while at < bytes.count, bytes[at] > 0x20, bytes[at] != 0x2C, bytes[at] | 0x20 != 0x7D, bytes[at] | 0x20 != 0x7B, bytes[at] != 0x3A, bytes[at] != 0x22 { at &+= 1 }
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
        // Most are short.
        for i in start..<min(start &+ 16, bytes.count) {
            if bytes[i] == 0x22 {
                at = i &+ 1
                return Quoted(bytes.extracting(start..<i), false)
            }
            if bytes[i] == 0x5C { break }
        }
        while let i = bytes.bytes.firstByte(from: at, where: { ($0 .== 0x22) .| ($0 .== 0x5C) }) {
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

    @_lifetime(copy self)
    private mutating func number() -> Span<UInt8>? {
        guard let first = next() else { return nil }
        if first == 0x22 { return quoted()?.bytes }
        guard first == 0x2D || first &- 0x30 < 10 else { return nil }
        let start = at
        _ = literal()
        return bytes.extracting(start..<at)
    }

    // MARK: What the bytes say

    private static func integer<Number: FixedWidthInteger>(_ digits: Span<UInt8>, as type: Number.Type) -> Number? {
        let isNegative = digits.count > 0 && digits[0] == 0x2D
        guard digits.count > (isNegative ? 1 : 0) else { return nil }
        var value = Number.zero
        for i in (isNegative ? 1 : 0)..<digits.count {
            let digit = digits[i] &- 0x30
            // Such as 3.0 or 1e3.
            guard digit < 10 else { return double(digits).flatMap { Number(exactly: $0) } }
            let (tens, a) = value.multipliedReportingOverflow(by: 10)
            let (sum, b) = isNegative ? tens.subtractingReportingOverflow(Number(digit)) : tens.addingReportingOverflow(Number(digit))
            guard !a, !b else { return nil }
            value = sum
        }
        return value
    }

    private static func double(_ digits: Span<UInt8>) -> Double? {
        // Up to 2^53 and 10^22 are exact, and so what comes of them is the nearest there is.
        var i = 0, whole: UInt64 = 0, count = 0, after = 0, isNegative = false
        if i < digits.count, digits[i] == 0x2D { isNegative = true; i = 1 }
        let start = i
        while i < digits.count, digits[i] &- 0x30 < 10 { whole = whole &* 10 &+ UInt64(digits[i] &- 0x30); count &+= 1; i &+= 1 }
        guard i > start else { return nil }
        if i < digits.count, digits[i] == 0x2E {
            i &+= 1
            let point = i
            while i < digits.count, digits[i] &- 0x30 < 10 { whole = whole &* 10 &+ UInt64(digits[i] &- 0x30); count &+= 1; after &+= 1; i &+= 1 }
            guard i > point else { return nil }
        }
        if i == digits.count, count <= 19, whole <= 1 &<< 53, after <= 22 {
            let value = Double(whole) / tens[after]
            return isNegative ? -value : value
        }
        if i < digits.count {
            guard digits[i] | 0x20 == 0x65 else { return nil }
            i &+= 1
            if i < digits.count, digits[i] == 0x2B || digits[i] == 0x2D { i &+= 1 }
            let power = i
            while i < digits.count, digits[i] &- 0x30 < 10 { i &+= 1 }
            guard i > power, i == digits.count else { return nil }
        }
        return Double(string(digits, isEscaped: false)).flatMap { $0.isFinite ? $0 : nil }
    }
    private static let tens: InlineArray<23, Double> = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22]

    static func string(_ text: Span<UInt8>, isEscaped: Bool) -> String {
        guard isEscaped else {
            if let valid = try? UTF8Span(validating: text) { return String(copying: valid) }
            return String(decoding: [UInt8](capacity: text.count) { for i in text.indices { $0.append(text[i]) } }, as: UTF8.self)
        }
        var out: [UInt8] = []
        out.reserveCapacity(text.count)
        var i = 0
        while i < text.count {
            guard text[i] == 0x5C, i &+ 1 < text.count else { out.append(text[i]); i &+= 1; continue }
            let kind = text[i &+ 1]
            i &+= 2
            switch kind {
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0C)
            case 0x6E: out.append(0x0A)
            case 0x72: out.append(0x0D)
            case 0x74: out.append(0x09)
            case 0x75:
                guard var code = unit(text, i) else { out += "\u{FFFD}".utf8; continue }
                i &+= 4
                if code &>> 10 == 0x36, i &+ 1 < text.count, text[i] == 0x5C, text[i &+ 1] == 0x75, let low = unit(text, i &+ 2), low &>> 10 == 0x37 {
                    code = 0x10000 &+ (code & 0x3FF) &<< 10 | (low & 0x3FF)
                    i &+= 6
                }
                out += (Unicode.Scalar(code) ?? "\u{FFFD}").utf8
            default: out.append(kind)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
    /// The four digits after \u.
    private static func unit(_ text: Span<UInt8>, _ start: Int) -> UInt32? {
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
    /// The name as it is in the JSON, and so in rare cases with escapes in it.
    public let bytes: Span<UInt8>
    @usableFromInline let isEscaped: Bool

    @_lifetime(copy bytes)
    init(bytes: Span<UInt8>, isEscaped: Bool) { self.bytes = bytes; self.isEscaped = isEscaped }

    public var string: String { JSONReader.string(bytes, isEscaped: isEscaped) }

    @inlinable @inline(always)
    func isEqual(_ name: String) -> Bool {
        if isEscaped { return string == name }
        guard name.utf8.count == bytes.count else { return false }
        let name = name.utf8Span.span
        for i in name.indices where name[i] != bytes[i] { return false }
        return true
    }

    @inlinable public static func == (key: borrowing JSONKey, name: String) -> Bool { key.isEqual(name) }
    @inlinable public static func ~= (name: String, key: borrowing JSONKey) -> Bool { key.isEqual(name) }
}
