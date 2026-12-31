// Types that say once what is in them, for reading and writing.

/// Something that can be read from JSON.
///
/// ```swift
/// extension Point: JSONReadable {
///     init?(_ json: inout JSONReader) {
///         var x: Double?, y: Double?
///         json.object { key, json in
///             switch key { case "x": x = json.double(); case "y": y = json.double(); default: break }
///         }
///         guard let x, let y else { return nil }
///         self.init(x: x, y: y)
///     }
/// }
/// let points = json.value([Point].self)
/// ```
public protocol JSONReadable {
    /// Reads a value, or leaves the reader where it is and is nil.
    init?(_ json: inout JSONReader)
}

/// A type that says once what its fields are, for reading and for writing. What isn't there when it is read stays as `init()` made it.
///
/// ```swift
/// struct Settings: JSONRecord {
///     var name = "", size = 12.0, folders: [String] = [], theme: String?
///
///     mutating func fields(_ json: inout JSONFields) {
///         json.field("name", &name)
///         json.field("size", &size)
///         json.field("folders", &folders)
///         json.field("theme", &theme)         // Isn't written while it is nil
///     }
/// }
/// ```
///
/// That suits what you keep yourself. For the formats of others, where a missing field may mean that the whole is worth nothing, be ``JSONReadable``.
public protocol JSONRecord: JSONReadable, JSONWritable {
    init()
    /// Calls `field` once for each field, always the same ones.
    mutating func fields(_ json: inout JSONFields)
}

/// Reads fields into variables, or writes what is in them.
public struct JSONFields: ~Escapable {
    @usableFromInline var reader: JSONReader, writer = JSONWriter()
    /// The field that is being read.
    @usableFromInline let key: JSONKey, isWriting: Bool

    @usableFromInline @_lifetime(copy reader, copy key)
    init(_ reader: borrowing JSONReader, _ key: borrowing JSONKey, isWriting: Bool) { self.reader = copy reader; self.key = copy key; self.isWriting = isWriting }

    @inlinable @inline(always)
    public mutating func field(_ name: String, _ value: inout some JSONReadable & JSONWritable) {
        if isWriting { writer.field(name, value) } else if key == name { reader.read(&value) }
    }
    /// One that isn't written while it is nil, and becomes nil when a `null` is read.
    @inlinable @inline(always)
    public mutating func field<Value: JSONReadable & JSONWritable>(_ name: String, _ value: inout Value?) {
        if isWriting { writer.field(name, value) } else if key == name {
            if reader.null() { value = nil } else if let new = reader.value(Value.self) { value = new }
        }
    }
}

extension JSONRecord {
    @inlinable
    public init?(_ json: inout JSONReader) {
        var new = Self()
        guard json.object({ key, json in
            var fields = JSONFields(json, key, isWriting: false)
            new.fields(&fields)
            json.go(to: fields.reader)
        }) else { return nil }
        self = new
    }
    @inlinable
    public func write(to json: inout JSONWriter) {
        var copy = self
        json.object {
            var fields = JSONFields(JSONReader(Span()), JSONKey(bytes: Span()), isWriting: true)
            // The bytes have one owner at a time, so that they are never copied.
            swap(&fields.writer, &$0)
            copy.fields(&fields)
            swap(&fields.writer, &$0)
        }
    }
}

extension JSONReader {
    /// A value of a type that can be read, or nil.
    @inlinable
    public mutating func value<Value: JSONReadable>(_ type: Value.Type = Value.self) -> Value? { Value(&self) }
    /// Takes a value into a variable. If there is none of its type here, the variable stays as it is.
    @inlinable
    public mutating func read(_ value: inout some JSONReadable) { if let v = self.value(type(of: value)) { value = v } }
}

extension String: JSONReadable { public init?(_ json: inout JSONReader) { guard let v = json.string() else { return nil }; self = v } }
extension Bool: JSONReadable { public init?(_ json: inout JSONReader) { guard let v = json.bool() else { return nil }; self = v } }
extension Double: JSONReadable { public init?(_ json: inout JSONReader) { guard let v = json.double() else { return nil }; self = v } }
extension Float: JSONReadable { public init?(_ json: inout JSONReader) { guard let v = json.float() else { return nil }; self = v } }
extension JSONReadable where Self: FixedWidthInteger {
    @inlinable public init?(_ json: inout JSONReader) { guard let v = json.integer(Self.self) else { return nil }; self = v }
}
extension Int: JSONReadable {}
extension Int8: JSONReadable {}
extension Int16: JSONReadable {}
extension Int32: JSONReadable {}
extension Int64: JSONReadable {}
extension Int128: JSONReadable {}
extension UInt: JSONReadable {}
extension UInt8: JSONReadable {}
extension UInt16: JSONReadable {}
extension UInt32: JSONReadable {}
extension UInt64: JSONReadable {}
extension UInt128: JSONReadable {}
/// Without those elements that aren't as they should be.
extension Array: JSONReadable where Element: JSONReadable {
    @inlinable public init?(_ json: inout JSONReader) {
        var all: [Element] = []
        guard json.array({ if let one = Element(&$0) { all.append(one) } }) else { return nil }
        self = all
    }
}
extension Dictionary: JSONReadable where Key == String, Value: JSONReadable {
    @inlinable public init?(_ json: inout JSONReader) {
        var all: [String: Value] = [:]
        guard json.object({ if let one = Value(&$1) { all[$0.string] = one } }) else { return nil }
        self = all
    }
}
extension Dictionary: JSONWritable where Key == String, Value: JSONWritable {
    /// In the order of the names, so that the same is always written the same.
    @inlinable public func write(to json: inout JSONWriter) { json.object { for (name, value) in self.sorted(by: { $0.key < $1.key }) { $0.field(name, value) } } }
}
