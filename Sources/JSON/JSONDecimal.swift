// What the digits of a number say.

/// A number as it is written: `digits` times ten to the `power`.
struct JSONDecimal {
    private(set) var start: Int, end: Int
    private(set) var isNegative = false
    /// As many of its first digits as 64 bits have room for.
    private var digits: UInt64 = 0
    private var power = 0
    /// Whether there are others after those, so that it is a little larger.
    private var hasMore = false

    /// Reads a number as JSON has them, and no other: `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`
    init?(_ text: borrowing Span<UInt8>, from start: Int) {
        self.start = start
        var i = start
        if i < text.count, text[i] == 0x2D { isNegative = true; i &+= 1 }
        let first = i
        i = Self.digits(text, i, &digits)
        guard i > first, text[first] != 0x30 || i == first &+ 1 else { return nil }
        var count = i &- first
        if i < text.count, text[i] == 0x2E {
            let point = i &+ 1
            i = Self.digits(text, point, &digits)
            guard i > point else { return nil }
            power = point &- i
            count &-= power
        }
        end = i
        if count > 19 { readAgain(text, first..<i) }
        if i < text.count, text[i] | 0x20 == 0x65 {
            i &+= 1
            var isBelow = false, size = 0
            if i < text.count, text[i] == 0x2B || text[i] == 0x2D { isBelow = text[i] == 0x2D; i &+= 1 }
            let first = i
            // Nobody writes so many digits that it matters where this stops.
            while i < text.count, text[i] &- 0x30 < 10 { size = min(size &* 10 &+ Int(text[i] &- 0x30), 1 &<< 32); i &+= 1 }
            guard i > first else { return nil }
            power &+= isBelow ? 0 &- size : size
            end = i
        }
    }
    func moved(by n: Int) -> JSONDecimal { var d = self; d.start &+= n; d.end &+= n; return d }

    @inline(__always)
    private static func digits(_ text: borrowing Span<UInt8>, _ start: Int, _ value: inout UInt64) -> Int {
        var i = start
        while i &+ 8 <= text.count, let eight = Self.eight(text.bytes.load(fromByteOffset: i, as: UInt64.self)) { value = value &* 100_000_000 &+ eight; i &+= 8 }
        while i < text.count, text[i] &- 0x30 < 10 { value = value &* 10 &+ UInt64(text[i] &- 0x30); i &+= 1 }
        return i
    }
    /// What eight digits say, of which the first is the lowest byte. Nil if they aren't all digits.
    @inline(__always)
    private static func eight(_ text: UInt64) -> UInt64? {
        guard (text & 0xF0F0_F0F0_F0F0_F0F0) | ((text &+ 0x0606_0606_0606_0606) & 0xF0F0_F0F0_F0F0_F0F0) &>> 4 == 0x3333_3333_3333_3333 else { return nil }
        // Four pairs, then two times four digits, then all.
        let ones = text & 0x0F0F_0F0F_0F0F_0F0F, pairs = (ones &* 10 &+ ones &>> 8) & 0x00FF_00FF_00FF_00FF, fours = (pairs &* 100 &+ pairs &>> 16) & 0x0000_FFFF_0000_FFFF
        return (fours &* 10_000 &+ fours &>> 32) & 0xFFFF_FFFF
    }
    /// There are more than 19, but those at the start can be zeros.
    private mutating func readAgain(_ text: borrowing Span<UInt8>, _ range: Range<Int>) {
        var isAfterPoint = false, isFull = false
        digits = 0; power = 0
        for i in range {
            guard text[i] != 0x2E else { isAfterPoint = true; continue }
            let digit = UInt64(text[i] &- 0x30), (tens, a) = digits.multipliedReportingOverflow(by: 10), (sum, b) = tens.addingReportingOverflow(digit)
            isFull = isFull || a || b
            if !isFull { digits = sum } else if digit != 0 { hasMore = true }
            if isFull != isAfterPoint { power &+= isAfterPoint ? -1 : 1 }
        }
    }

    /// Its size, if it is whole and has 64 bits at most.
    var whole: UInt64? {
        if power == 0 { return hasMore ? nil : digits }
        guard !hasMore, digits > 0 else { return digits == 0 ? 0 : nil }
        guard power > -20, power < 20 else { return nil }
        if power < 0 {
            let (whole, rest) = digits.quotientAndRemainder(dividingBy: Self.powers[0 &- power])
            return rest == 0 ? whole : nil
        }
        let (whole, isTooLarge) = digits.multipliedReportingOverflow(by: Self.powers[power])
        return isTooLarge ? nil : whole
    }
    private static let powers: InlineArray<20, UInt64> = { var p = InlineArray<20, UInt64>(repeating: 1); for i in 1..<20 { p[i] = p[i - 1] * 10 }; return p }()

    // MARK: The nearest

    /// The nearest number, unless there are more digits or powers than are easy.
    var double: Double? {
        // Both are exact up to 2^53 and 10^22, and so what comes of them is the nearest.
        if digits <= 1 &<< 53, power > -23, power < 23, !hasMore {
            let size = power < 0 ? Double(digits) / Self.tens[0 &- power] : Double(digits) * Self.tens[power]
            return isNegative ? -size : size
        }
        guard let (bits, exponent, isExact) = binary else { return nil }
        let half = bits & 0x7FF, even = bits &>> 11
        return size(half > 0x400 || half == 0x400 && (!isExact || even & 1 == 1) ? even &+ 1 : even, exponent &+ 11)
    }
    var float: Float? {
        guard digits > 0 else { return hasMore ? nil : isNegative ? -0.0 : 0 }
        guard let (bits, exponent, isExact) = binary else { return nil }
        // An odd last bit says that there is more. It is so far behind that rounding once more finds the right one.
        let odd = bits &>> 11 | (isExact && bits & 0x7FF == 0 ? 0 : 1)
        return Float(size(odd, exponent &+ 11))
    }
    /// `number` doubled so often. That is exact, since it is far from the ends of what there is.
    private func size(_ number: UInt64, _ exponent: Int) -> Double { Double(isNegative ? 0 &- Int64(number) : Int64(number)) * Double(bitPattern: UInt64(exponent &+ 1023) &<< 52) }
    private static let tens: InlineArray<23, Double> = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22]

    /// 64 bits, of which the highest is set, and how often they are doubled. For up to 19 digits and 22 powers, which is nearly everything that is ever
    /// written, whole numbers are enough to know it exactly.
    private var binary: (bits: UInt64, exponent: Int, isExact: Bool)? {
        guard digits > 0, !hasMore, power > -23, power < 23 else { return nil }
        var five: UInt64 = 1
        for _ in 0..<abs(power) { five &*= 5 }
        let zeros = digits.leadingZeroBitCount, top = digits &<< UInt64(zeros)
        if power >= 0 {
            let (high, low) = top.multipliedFullWidth(by: five), more = UInt64(high.leadingZeroBitCount)
            let bits = more == 0 ? high : high &<< more | low &>> (64 &- more)
            return high == 0 ? (low, power &- zeros, true) : (bits, 64 &- zeros &- Int(more) &+ power, low &<< more == 0)
        }
        // As on paper, with as many bits at a time as there is room for.
        var (bits, rest) = top.quotientAndRemainder(dividingBy: five), more = 0
        while bits.leadingZeroBitCount > 0 {
            guard rest > 0 else { more &+= bits.leadingZeroBitCount; bits &<<= UInt64(bits.leadingZeroBitCount); break }
            let room = UInt64(min(bits.leadingZeroBitCount, five.leadingZeroBitCount)), next = (rest &<< room).quotientAndRemainder(dividingBy: five)
            bits = bits &<< room | next.quotient
            rest = next.remainder
            more &+= Int(room)
        }
        return (bits, power &- zeros &- more, rest == 0)
    }
}
