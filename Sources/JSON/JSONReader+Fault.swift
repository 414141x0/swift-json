// Judging JSON.

import SIMDKit

extension JSONReader {
    /// Where bytes stop being JSON, or nil if all of them are.
    ///
    /// Reading takes what it can get. This is for when it matters that everything is right, as before something is signed or kept: it also finds text that
    /// isn't UTF-8, halves of characters, zeros in front of numbers, and more than ``deepest`` objects in each other.
    ///
    ///     guard JSONReader.fault(in: bytes.span) == nil else { throw Problem.damaged }
    public static func fault(in bytes: Span<UInt8>) -> Int? {
        var json = JSONReader(bytes)
        let isRight = json.checkAll()
        // Text is looked at last, but can be wrong before that.
        do { _ = try UTF8Span(validating: bytes) } catch { return isRight ? error.byteOffsets.lowerBound : min(error.byteOffsets.lowerBound, json.at) }
        return isRight ? nil : json.at
    }

    /// Goes through everything, and stays at what isn't right.
    private mutating func checkAll() -> Bool {
        // A bit for each that is open: whether it is an object. The innermost is lowest.
        var kinds: UInt128 = 0, depth = 0
        while true {
            // A value begins here.
            switch next() {
            case let first? where first == 0x7B || first == 0x5B:
                guard depth < Self.deepest else { return false }
                let isObject = first == 0x7B
                at &+= 1
                if take(isObject ? 0x7D : 0x5D) { break }
                kinds = kinds &<< 1 | (isObject ? 1 : 0)
                depth &+= 1
                if isObject { guard checkName() else { return false } }
                continue
            case 0x22?: guard checkText() else { return false }
            case 0x74?, 0x66?: guard bool() != nil else { return false }
            case 0x6E?: guard null() else { return false }
            case let first?: guard first != 0x22, decimal() != nil else { return false }
            case nil: return false
            }
            // It has ended, and perhaps others with it.
            while true {
                guard depth > 0 else { return next() == nil }
                let isObject = kinds & 1 == 1
                if take(0x2C) {
                    if isObject { guard checkName() else { return false } }
                    break
                }
                guard take(isObject ? 0x7D : 0x5D) else { return false }
                kinds &>>= 1
                depth &-= 1
            }
        }
    }
    private mutating func checkName() -> Bool { next() == 0x22 && checkText() && take(0x3A) }
    private mutating func checkText() -> Bool {
        at &+= 1
        while let i = find(from: at, { ($0 .== 0x22) .| ($0 .== 0x5C) .| ($0 .< 0x20) }) {
            at = i
            if bytes[i] == 0x22 { at &+= 1; return true }
            guard bytes[i] == 0x5C, i &+ 1 < bytes.count else { return false }
            switch bytes[i &+ 1] {
            case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74: at &+= 2
            case 0x75:
                guard let code = Self.unit(bytes, i &+ 2) else { return false }
                if code &>> 11 == 0x1B {
                    // Half of a character. The other one has to follow.
                    guard code &>> 10 == 0x36, i &+ 7 < bytes.count, bytes[i &+ 6] == 0x5C, bytes[i &+ 7] == 0x75, let low = Self.unit(bytes, i &+ 8), low &>> 10 == 0x37 else { return false }
                    at &+= 6
                }
                at &+= 6
            default: return false
            }
        }
        at = bytes.count
        return false
    }
}
