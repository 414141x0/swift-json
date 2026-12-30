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
