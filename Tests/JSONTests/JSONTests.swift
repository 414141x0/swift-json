import Foundation
import Testing
@testable import JSON

/// Anything JSON can be. Built through the reader, to compare it with Foundation.
indirect enum Tree: Equatable {
    case null, bool(Bool), number(Double), string(String), array([Tree]), object([String: Tree])

    init?(_ json: inout JSONReader) {
        if json.null() { self = .null; return }
        if let b = json.bool() { self = .bool(b); return }
        if let s = json.string() { self = .string(s); return }
        if let d = json.double() { self = .number(d); return }
        var all: [Tree] = [], fields: [String: Tree] = [:]
        if json.array({ if let t = Tree(&$0) { all.append(t) } }) { self = .array(all); return }
        if json.object({ fields[$0.string] = Tree(&$1) }) { self = .object(fields); return }
        return nil
    }
    init(foundation: Any) {
        switch foundation {
        case is NSNull: self = .null
        case let n as NSNumber: self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map(Tree.init(foundation:)))
        case let d as [String: Any]: self = .object(d.mapValues(Tree.init(foundation:)))
        default: fatalError()
        }
    }
    static func random(_ g: inout SystemRandomNumberGenerator, _ deep: Int = 0) -> Tree {
        switch Int.random(in: 0..<(deep > 4 ? 5 : 8), using: &g) {
        case 0: .null
        case 1: .bool(.random(using: &g))
        case 2: .number(Double(Int.random(in: -1_000_000...1_000_000, using: &g)) / 64)
        case 3: .number(Double(sign: .plus, exponent: .random(in: 0...60, using: &g), significand: 1))
        case 4: .string(String((0..<Int.random(in: 0..<40, using: &g)).map { _ in "abc \"\\/\n\t\u{1}\u{1f}é😀\u{2028}{}[]:,".randomElement(using: &g)! }))
        case 5, 6: .array((0..<Int.random(in: 0..<6, using: &g)).map { _ in random(&g, deep + 1) })
        default: .object(Dictionary((0..<Int.random(in: 0..<6, using: &g)).map { ("k\($0)\"", random(&g, deep + 1)) }) { a, _ in a })
        }
    }
}
extension Tree: JSONWritable {
    func write(to json: inout JSONWriter) {
        switch self {
        case .null: JSONNull().write(to: &json)
        case .bool(let b): b.write(to: &json)
        case .number(let d): d.write(to: &json)
        case .string(let s): s.write(to: &json)
        case .array(let a): a.write(to: &json)
        case .object(let o): json.object { for (k, v) in o { $0.field(k, v) } }
        }
    }
}

@discardableResult func read<T>(_ text: String, _ body: (inout JSONReader) -> T) -> T {
    let bytes = Array(text.utf8)
    var json = JSONReader(bytes.span)
    return body(&json)
}

@Test func `Fields that nobody reads, or that are something else, don't get in the way`() {
    var id = 0, name = "?", tags: [String] = [], isBroken = true
    read(#" { "a" : [1,{"b":"]}\""},[]] , "name":null,"id" : 7 , "tags":["x",null,5,"y"], "name" : 3 , "id":"no", "name":{"name":1}, "e":true} "#) { json in
        json.object { key, json in
            switch key {
            case "id": id = json.integer() ?? id
            case "name": name = json.string() ?? name
            case "tags": tags = json.compactMap { $0.string() }
            default: break
            }
        }
        isBroken = !json.isAtEnd()
    }
    #expect(id == 7 && name == "?" && tags == ["x", "y"] && !isBroken)
}

@Test func `Variables keep their value if there is no other`() {
    var a = "a", b = 1 as UInt8, c = 0.5, d = true, count = 0
    read(#"["b",2,1.5,false,null,300,"x",0]"#) { json in
        json.array {
            switch count % 4 { case 0: $0.read(&a); case 1: $0.read(&b); case 2: $0.read(&c); default: $0.read(&d) }
            count += 1
        }
    }
    #expect(a == "b" && b == 2 && c == 1.5 && !d && count == 8)
}

@Test func `Numbers`() {
    #expect(read("9223372036854775807") { $0.integer() } == Int.max)
    #expect(read("-9223372036854775808") { $0.integer() } == Int.min)
    #expect(read("9223372036854775808") { $0.integer(Int.self) } == nil)
    #expect(read("\"18446744073709551615\"") { $0.integer() } == UInt64.max)
    #expect(read("-1") { $0.integer(UInt32.self) } == nil)
    #expect(read("4294967296") { $0.integer(UInt32.self) } == nil)
    #expect(read("3.0") { $0.integer() } == 3)
    #expect(read("1e3") { $0.integer() } == 1000)
    #expect(read("3.5") { $0.integer(Int.self) } == nil)
    #expect(read("[3.5]") { json in json.compactMap { $0.integer(Int.self) ?? Int($0.double()! * 2) } } == [7])
    for bad in ["", "-", "1.", ".5", "1e", "+1", "1x", "--1", "\"\"", "1e999", "NaN", "0x10"] { #expect(read(bad) { $0.double() } == nil, "\(bad)") }
    for good in ["0", "-0", "0.1", "1e-7", "123456789012345678901234567890", "2.2250738585072014e-308", "5e-324", "1.7976931348623157e308", "9007199254740993", "0.30000000000000004"] {
        #expect(read(good) { $0.double() } == Double(good), "\(good)")
    }
}

@Test func `Every number comes back as it was`() {
    for _ in 0..<20_000 {
        let number = Double(bitPattern: .random(in: 0...UInt64.max)), digits = (0...Int.random(in: 0...30)).map { _ in String(Int.random(in: 0...9)) }.joined()
        guard number.isFinite else { continue }
        for text in [number.description, "0.\(digits)", "7.\(digits)e\(Int.random(in: -330...300))"] { #expect(read(text) { $0.double() } == Double(text), "\(text)") }
        let small = String(Double.random(in: -1000...1000))
        #expect(read(small) { $0.double() } == Double(small), "\(small)")
    }
}

@Test func `Strings`() {
    #expect(read(#""a\"\\\/\b\f\n\r\té😀😀""#) { $0.string() } == "a\"\\/\u{8}\u{c}\n\r\té😀😀")
    #expect(read(#""\ud83d x \ude00 \ud83d\u0041 \u12""#) { $0.string() } == "\u{FFFD} x \u{FFFD} \u{FFFD}A \u{FFFD}12")
    for bad in ["\"no end", #""no end\"#, #""no end\""#] { #expect(read(bad) { $0.string() == nil && $0.isBroken }) }
    #expect(read(#"{"\u006eame":1}"#) { json in var n = 0; json.object { if $0 == "name" { n = $1.integer() ?? 0 } }; return n } == 1)
}

@Test func `What isn't JSON is broken, and ends`() {
    for bad in ["[", "[1", "[1,", "[1,]", "[,]", "{", "{\"a\"", "{\"a\":", "{\"a\":1", "{\"a\":1,", "{\"a\":1,}", "{a:1}", "{\"a\" 1}", "[1 2]", "[1}", "", "}", "[\"a]"] {
        #expect(read(bad) { json in
            if json.array({ _ = $0 }) || json.object({ _, _ in }) {} else { json.skip() }
            return json.isAtEnd()
        } == false, "\(bad)")
    }
}

@Test func `Deep JSON is skipped, not a crash`() {
    let deep = String(repeating: "[", count: 200_000) + String(repeating: "]", count: 200_000)
    func depth(_ json: inout JSONReader) -> Int { var d = 0; return json.array { d = depth(&$0) } ? d + 1 : 0 }
    #expect(read(deep) { depth(&$0) == JSONReader.deepest && $0.isAtEnd() })
}

@Test func `Raw values`() {
    let bytes = Array(#"{"op":10,"d": {"a":[1,"}"]} ,"s":null}"#.utf8)
    var json = JSONReader(bytes.span), d = ""
    json.object { if $0 == "d" { let raw = $1.raw(); d = String(decoding: raw.indices.map { raw[$0] }, as: UTF8.self) } }
    #expect(d == #"{"a":[1,"}"]}"#)
}

@Test func `Reads what Foundation writes, and writes what Foundation reads`() throws {
    var g = SystemRandomNumberGenerator()
    for _ in 0..<3000 {
        let tree = Tree.random(&g)
        var writer = JSONWriter()
        writer.value(tree)
        let foundation = try #require(try? JSONSerialization.jsonObject(with: Data(writer.bytes), options: .fragmentsAllowed), "\(writer.string)")
        #expect(Tree(foundation: foundation) == tree)
        let bytes = Array(try JSONSerialization.data(withJSONObject: foundation, options: [.fragmentsAllowed, .prettyPrinted]))
        var json = JSONReader(bytes.span)
        let again = Tree(&json)
        #expect(again == tree)
        let isAtEnd = json.isAtEnd()
        #expect(isAtEnd)
    }
}

@Test func `Damaged JSON never crashes`() {
    var g = SystemRandomNumberGenerator()
    for _ in 0..<300 {
        var writer = JSONWriter()
        writer.value(Tree.random(&g))
        for _ in 0..<100 where !writer.bytes.isEmpty {
            var bytes = writer.bytes
            for _ in 0..<Int.random(in: 1...3) { bytes[.random(in: bytes.indices)] = Bool.random() ? .random(in: 0...255) : Array("[]{}\",:\\0-e.".utf8).randomElement()! }
            if Bool.random() { bytes.removeLast(.random(in: 0..<bytes.count)) }
            var json = JSONReader(bytes.span)
            _ = Tree(&json)
        }
    }
}

@Test func `Nothing is written for nil`() {
    var json = JSONWriter()
    json.object {
        $0.field("a", nil as String?)
        $0.field("b", [1, 2])
        $0.field("c") { $0.object { _ in } }
        $0.field("d", JSONNull())
        $0.field("e", Double.nan)
        $0.field("f", "\u{0}\u{1f}")
    }
    #expect(json.string == #"{"b":[1,2],"c":{},"d":null,"e":null,"f":"\u0000\u001f"}"#)
}

@Test func `Whole numbers are exact, however they are written`() {
    for (text, number) in [("9007199254740993", 9_007_199_254_740_993), ("9007199254740993.0", 9_007_199_254_740_993), ("9007199254740993000e-3", 9_007_199_254_740_993), ("922337203685477580.7e1", Int.max), ("-9.223372036854775808e18", Int.min),
                           ("0.0000000000000000000000000000001e31", 1), ("100000000000000000000000000000e-29", 1), ("-0", 0), ("0e99999999999999999999", 0), ("0.000000000000000000000000", 0), ("12.5e1", 125)] {
        #expect(read(text) { $0.integer() } == number, "\(text)")
        #expect(read("\"\(text)\"") { $0.integer() } == number, "\(text)")
    }
    for text in ["9223372036854775808", "-9223372036854775809", "9223372036854775807.5", "1e19", "0.1", "1e-1", "1e99999999999999999999", "01", "-01", "1.", "\"1 \"", "\" 1\"", "\"\"", "\"-\""] { #expect(read(text) { $0.integer(Int.self) } == nil, "\(text)") }
    // Such as serial numbers with 24 digits.
    #expect(read("123456789012345678901234") { $0.integer() } == Int128("123456789012345678901234"))
    #expect(read("-170141183460469231731687303715884105728") { $0.integer() } == Int128.min)
    #expect(read("340282366920938463463374607431768211456") { $0.integer(UInt128.self) } == nil)
    #expect(read("-1") { $0.integer(UInt128.self) } == nil && read("-128") { $0.integer() } == Int8.min && read("-129") { $0.integer(Int8.self) } == nil)
    for _ in 0..<20_000 {
        let n = Int.random(in: .min ... .max), zeros = Int.random(in: 0...12)
        #expect(read("\(n)") { $0.integer() } == n && read("\(n).\(String(repeating: "0", count: zeros))0") { $0.integer() } == n && read("\(n)\(String(repeating: "0", count: zeros))e-\(zeros)") { $0.integer() } == n)
    }
}

@Test func `The nearest number is found, also next to a half`() {
    var texts = ["900000000000.00006103515625", "900000000000.000061035156250000000000001", "900000000000.00006103515624999999", "9007199254740993", "9007199254740992.5", "9007199254740991.4999999999", "1.1", "2476979795053773e-15", "16777217", "16777217.0000000000001", "1.00000017881393432617187499", "1.00000017881393421514957253748434595763683319091796875001", "7.0385307e-26", "3.4028235e38", "1e-27", "18446744073709551615e27", "18446744073709551615e-27", "1e27"]
    for _ in 0..<100_000 {
        let digits = UInt64.random(in: 0...(.max >> UInt64.random(in: 0..<64))), power = Int.random(in: -30...30)
        texts.append("\(digits)e\(power)")
        // Halves between two numbers next to each other, to the last digit or nearly.
        let even = UInt64.random(in: 1 << 52..<1 << 53), half = UInt128(even) * 2 + 1
        texts.append("\(half * 5)e-1"); texts.append("\(half << UInt128(Int.random(in: 0...9)))")
        let small = UInt64.random(in: 1 << 23..<1 << 24)
        texts.append("\(small * 2 + 1)"); texts.append("\(small).5"); texts.append("\(small).50000000000\(Int.random(in: 0...1))")
    }
    for text in texts {
        #expect(read(text) { $0.double() } == Double(text), "\(text)")
        #expect(read(text) { $0.float() } == Float(text).flatMap { $0.isFinite ? $0 : nil }, "\(text)")
        #expect(read("-\(text)") { $0.double()?.bitPattern } == Double("-\(text)")?.bitPattern, "\(text)")
    }
    #expect(read("1e39") { $0.float() } == nil && read("-0.0") { $0.float() }?.sign == .minus && read("-0") { $0.double() }?.sign == .minus)
}

@Test func `What is skipped ends where it ends, wherever that is`() {
    var g = SystemRandomNumberGenerator()
    for _ in 0..<20_000 {
        // Rows of backslashes, quotes and brackets in strings, of all lengths, over the edges of blocks.
        func text() -> String { "\"" + (0..<Int.random(in: 0...50, using: &g)).map { _ in ["\\\\", "\\\"", "[", "}", "x", ",", "]", "{"].randomElement(using: &g)! }.joined() + "\"" }
        let all = (0..<Int.random(in: 0...6, using: &g)).map { _ in Bool.random(using: &g) ? text() : "{\(text()):[\(text())]}" }.joined(separator: ",")
        let json = "[" + all + "]", after = String(repeating: " ", count: Int.random(in: 0...70, using: &g)) + "]\"\\"
        let end = read(json + after) { r in r.skip(); return r.at }
        #expect(end == json.utf8.count, "\(json)")
        #expect(read(String(json.dropLast())) { r in r.skip(); return r.isBroken })
    }
}

@Test func `Escapes that aren't right`() {
    #expect(read(#""\u\u\u\u\u""#) { $0.string() } == String(repeating: "\u{FFFD}", count: 5))
    #expect(read(#""\ud83d\ude0""#) { $0.string() } == "\u{FFFD}\u{FFFD}de0")
}

@Test func `Bytes are Base64`() {
    let bytes = (0..<100).map { UInt8($0 * 2) }
    var json = JSONWriter()
    json.object { $0.field("a", base64: bytes.span); $0.field("b", base64: bytes.span, forURLs: true); $0.field("c", [1, 2] as [UInt8]); $0.field("d", base64: Span()) }
    var all: [[UInt8]?] = []
    read(json.string.replacing("/", with: "\\/")) { $0.object { all.append($1.base64()) } }
    #expect(all == [bytes, bytes, nil, []])
    #expect(read(#"["no?","A",1]"#) { json in json.compactMap { $0.base64() } } == [])
}

@Test func `Every kind of number is written`() {
    var json = JSONWriter()
    json.array {
        $0.value(Int8.min); $0.value(UInt8.max); $0.value(Int64.min); $0.value(UInt64.max); $0.value(0); $0.value(-10); $0.value(Int128.min); $0.value(Float(0.1)); $0.value(0.1); $0.value(-Double.infinity)
    }
    #expect(json.string == "[-128,255,-9223372036854775808,18446744073709551615,0,-10,-170141183460469231731687303715884105728,0.1,0.1,null]")
}

struct Settings: JSONRecord, Equatable {
    struct Window: JSONRecord, Equatable {
        var width = 100 as UInt16, isOpen = true
        mutating func fields(_ json: inout JSONFields) { json.field("width", &width); json.field("is open", &isOpen) }
    }
    var name = "?", size = 12.5, folders: [String] = [], theme: String?, windows: [Window] = [], main = Window(), counts: [String: Int] = [:]
    mutating func fields(_ json: inout JSONFields) {
        json.field("name", &name)
        json.field("size", &size)
        json.field("folders", &folders)
        json.field("theme", &theme)
        json.field("windows", &windows)
        json.field("main", &main)
        json.field("counts", &counts)
    }
}

@Test func `Fields that are said once are read and written`() {
    var json = JSONWriter()
    let some = Settings(name: "a\"b", size: 1, folders: ["x", "y"], theme: nil, windows: [.init(width: 7, isOpen: false), .init()], main: .init(width: 9), counts: ["b": 2, "a": 1])
    json.value(some)
    #expect(json.string == #"{"name":"a\"b","size":1.0,"folders":["x","y"],"windows":[{"width":7,"is open":false},{"width":100,"is open":true}],"main":{"width":9,"is open":true},"counts":{"a":1,"b":2}}"#)
    #expect(read(json.string) { $0.value() } == some)
    #expect(read(#"{"theme":"dark","new":[{}],"size":"x","main":{"width":70000,"is open":false},"n\u0061me":"n","folders":null,"windows":[1,{}]}"#) { $0.value() } == Settings(name: "n", theme: "dark", windows: [.init()], main: .init(isOpen: false)))
    #expect(read("[1]") { $0.value(Settings.self) } == nil && read("[{},{\"theme\":null}, 5]") { $0.value([Settings].self) } == [Settings(), Settings()])
    var kept = Settings(theme: "dark")
    read(#"{"theme":null}"#) { json in json.read(&kept) }
    #expect(kept.theme == nil)
    #expect(read(#"{"name":"x","main":{"width":1"#) { json in let s = json.value(Settings.self); return s?.name == "x" && json.isBroken })
}

@Test func `Values one after another`() {
    var all: [Int?] = []
    let isRight = read("{\"n\":1}\n{\"n\":2}\n\n[3]\n{\"n\":4} 5") { json in json.values { json in var n: Int?; json.object { if $0 == "n" { n = $1.integer() } }; all.append(n) }; return json.isAtEnd() }
    #expect(all == [1, 2, nil, 4, nil] && isRight)
    var count = 0
    read("[1]\n[2\n[3]") { json in json.values { $0.skip(); count += 1 } }
    #expect(count == 2)
}

@Test func `The first byte that isn't right`() {
    func fault(_ bytes: [UInt8]) -> Int? { JSONReader.fault(in: bytes.span) }
    for (text, place) in [("", 0), (" ", 1), ("[1,]", 3), ("[1 2]", 3), ("{\"a\":1,}", 7), ("{\"a\" 1}", 5), ("{a:1}", 1), ("[1}", 2), ("]", 0), ("[", 1), ("{\"a\":[1,2}", 9), ("1 2", 2), ("[01]", 1), ("[1.]", 1), ("[.5]", 1), ("[+1]", 1), ("[-]", 1), ("[1e]", 1), ("[tru]", 1), ("[truee]", 1), ("[nul", 1),
                          ("[\"a\nb\"]", 3), ("[\"\\x\"]", 2), ("[\"\\ud83d\"]", 2), ("[\"\\ud83d\\u0041\"]", 2), ("[\"\\ude00\"]", 2), ("[\"\\u12g4\"]", 2), ("[\"abc]", 6), ("[\"\\", 2), ("[1],", 3), ("{1:2}", 1), ("[1e999]", Int?.none), ("[\"\u{7f}\"]", nil), (" {} ", nil), ("0", nil), ("[\"\\ud83d\\ude00\\/\"]", nil)] {
        #expect(fault(Array(text.utf8)) == place, "\(text)")
    }
    let cut = Array("[\"é".utf8).dropLast() + Array("\"]".utf8)
    #expect(fault(Array(cut)) == 2)
    #expect(fault([UInt8](repeating: 0x5B, count: 128) + [UInt8](repeating: 0x5D, count: 128)) == nil)
    #expect(fault([UInt8](repeating: 0x5B, count: 100_000)) == 128)
}

/// Foundation takes a comma before the end and text that isn't UTF-8, and refuses numbers that are too large for `Double`. Nothing else may differ.
@Test func `What is right for Foundation is right here`() {
    var g = SystemRandomNumberGenerator()
    for _ in 0..<2000 {
        var writer = JSONWriter()
        writer.value(Tree.random(&g))
        #expect(JSONReader.fault(in: writer.bytes.span) == nil)
        for _ in 0..<20 where !writer.bytes.isEmpty {
            var bytes = writer.bytes
            for _ in 0..<Int.random(in: 1...2) { bytes[.random(in: bytes.indices)] = Array("[]{}\",:\\0-e.1 tu".utf8).randomElement()! }
            var refusal: String?
            do { _ = try JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed) } catch { refusal = "\((error as NSError).userInfo["NSDebugDescription"] ?? error)" }
            let isExplained = switch (JSONReader.fault(in: bytes.span), refusal) {
            case (nil, nil), (.some, .some): true
            case (nil, let refusal?): refusal.contains("wound up as NaN")
            case (let place?, nil): String(validating: bytes, as: UTF8.self) == nil || [0x5D, 0x7D].contains(bytes[place]) && bytes[..<place].last { $0 > 0x20 } == 0x2C
            }
            #expect(isExplained, "\(String(decoding: bytes, as: UTF8.self)) \(refusal ?? "")")
        }
    }
}

@Test func `One who is strict throws`() throws {
    struct Missing: Error, Equatable { var name = "" }
    func number(_ text: String) throws(Missing) -> Int {
        let bytes = Array(text.utf8)
        var json = JSONReader(bytes.span), sum = 0
        try json.object { key, json throws(Missing) in
            let all = try json.compactMap { json throws(Missing) in
                guard let n = json.integer(Int.self) else { throw Missing(name: key.string) }
                return n
            }
            sum += all.reduce(0, +)
        }
        return sum
    }
    #expect(try number(#"{"a":[1,2],"b":[3]}"#) == 6)
    #expect(throws: Missing(name: "b")) { try number(#"{"a":[1,2],"b":[3,"x"]}"#) }
    var json = JSONWriter()
    #expect(throws: Missing()) { try json.object { json throws(Missing) in try json.field("a") { _ throws(Missing) in throw Missing() } } }
}

@Test func `Text that is only bytes`() throws {
    let bytes = Array("é\"\n".utf8), text = try UTF8Span(validating: bytes.span)
    var json = JSONWriter()
    json.array { $0.value(text); $0.value(base64: bytes.span); $0.value(1) }
    #expect(json.string == #"["é\"\n","w6kiCg==",1]"#)
}
