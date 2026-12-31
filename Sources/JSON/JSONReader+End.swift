// Where an object or an array ends.

import SIMDKit

extension JSONReader {
    /// The place after an object or an array, without looking at what is in it. 64 bytes at a time become bits, and a few steps of arithmetic say for all
    /// of them which are in a string.
    static func end(_ bytes: RawSpan, from start: Int) -> Int? {
        var i = start, depth = 0, isEscaped: UInt64 = 0, isInside: UInt64 = 0
        while i < bytes.byteCount {
            let block = bytes.block(at: i)
            let quotes = block.bits { $0 .== 0x22 } & ~escaped(by: block.bits { $0 .== 0x5C }, &isEscaped)
            // In a string is what has an odd number of quotes up to it. What the block before ended in goes on.
            var inside = quotes
            for n in [1, 2, 4, 8, 16, 32] as InlineArray<6, UInt64> { inside ^= inside &<< n }
            inside ^= isInside
            isInside = UInt64(bitPattern: Int64(bitPattern: inside) &>> 63)
            let opens = block.bits { ($0 | 0x20) .== 0x7B } & ~inside
            var closes = block.bits { ($0 | 0x20) .== 0x7D } & ~inside
            if depth <= closes.nonzeroBitCount {
                // It can end here.
                var open = depth
                while closes != 0 {
                    let place = closes.trailingZeroBitCount
                    if open &+ (opens & (1 &<< UInt64(place) &- 1)).nonzeroBitCount == 1 { return i &+ place &+ 1 }
                    open &-= 1
                    closes &= closes &- 1
                }
                depth = open &+ opens.nonzeroBitCount
            } else { depth &+= opens.nonzeroBitCount &- closes.nonzeroBitCount }
            i &+= 64
        }
        return nil
    }

    /// Which bytes come after a backslash that counts. In a row of them, only every other one does.
    /// - Parameter isEscaped: Whether the first byte of the block does, and then whether that of the next one does.
    @inline(__always)
    private static func escaped(by slashes: UInt64, _ isEscaped: inout UInt64) -> UInt64 {
        guard slashes != 0 else { defer { isEscaped = 0 }; return isEscaped }
        let even = 0x5555_5555_5555_5555 as UInt64, slashes = slashes & ~isEscaped, follow = slashes &<< 1 | isEscaped
        // Adding a row to its start carries over to the end of it, and so says where it ends: at an even place, or at an odd one.
        let (ends, isOver) = (slashes & ~even & ~follow).addingReportingOverflow(slashes)
        isEscaped = isOver ? 1 : 0
        return (even ^ ends &<< 1) & follow
    }
}
