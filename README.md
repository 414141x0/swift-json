# swift-json

Reads JSON straight into your own types, and writes it. Without Foundation, without `Codable`, and in Embedded Swift too.

```swift
import JSON

extension Person {
    init?(_ json: inout JSONReader) {
        var id: UInt64?, name = "Nobody", tags: [String] = []
        json.object { key, json in
            switch key {
            case "id": id = json.integer()
            case "name": json.read(&name)      // Stays "Nobody" if it is null
            case "tags": tags = json.compactMap { $0.string() }
            default: break
            }
        }
        guard let id else { return nil }
        self.init(id: id, name: name, tags: tags)
    }
}

var json = JSONReader(bytes.span)
let people = json.compactMap { Person(&$0) }
```

- What you ask for and isn't there comes back as nil: a `null` instead of a name, a name instead of a number, a number that is too large for its type.
- Whatever you don't read is skipped, also what is of another type than you expected. One odd field never costs you the rest.
- JSON that ends early, or isn't any, sets `isBroken`. What was read until then stays.
- Whole numbers are exact to the last digit, up to 128 bits, however they are written: `9007199254740993.0` isn't rounded, and `0.5` is no whole number. They are also taken from quotes, since that is how services send large ones.
- `Double` and `Float` are the nearest there is to what is written.
- However deep it is nested, it can't crash. From 128 levels on it is skipped.
- `raw()` gives you the bytes of a value, to read them later. `values` goes through one after another, such as one on each line.

Writing takes care of commas and quotes:

```swift
var json = JSONWriter()
json.object {
    $0.field("status", text)
    $0.field("in_reply_to_id", parent?.id)      // Isn't there if there is none
    $0.field("poll") { $0.object { $0.field("options", options) } }
    $0.field("preview", base64: picture.span)
}
send(json.bytes)
```

## Saying it once

For what your own app keeps, one list of the fields is enough to read it and to write it:

```swift
struct Settings: JSONRecord {
    var name = "", size = 12.0, folders: [String] = [], theme: String?

    mutating func fields(_ json: inout JSONFields) {
        json.field("name", &name)
        json.field("size", &size)
        json.field("folders", &folders)
        json.field("theme", &theme)
    }
}

let settings = json.value(Settings.self)
```

The names are yours and don't change when you rename a variable. A field that isn't there keeps what `Settings()` has, so old files go on working. There is no macro and nothing is generated.

## Is it JSON?

Reading takes what it can get. When everything has to be right, ask first:

```swift
if let place = JSONReader.fault(in: bytes.span) { throw Problem.damaged(at: place) }
```

It is as strict as the standard, RFC 8259, and also finds text that isn't UTF-8 and halves of characters such as `"\ud83d"`.

## How fast it is

On one core of an M4 Pro, into and from the same types with the same contents:

| | swift-json | `JSONDecoder`, `JSONEncoder` |
|---|---|---|
| Reading 100 posts with everything in them, 632 KB | 0.65 ms | 3.3 ms |
| Reading 5000 records, 942 KB | 2.3 ms | 11.1 ms |
| Writing them | 1.3 ms | 9.5 ms |

Skipping what you don't need runs at 3.1 GB a second, and `fault(in:)` at 1.1 to 1.5.

## What it doesn't do

Inside of what is skipped, only the end is looked for, and control characters in strings are taken as they are. `fault(in:)` finds those. Of two fields with the same name you get both. There is no pretty printing, and infinity is written as `null`, because JSON has no word for it.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-json.git", .upToNextMinor(from: "0.2.1"))
```

It uses [swift-simd](https://github.com/414141x0/swift-simd) to look through text 16 to 64 bytes at a time, and nothing else. `Tools/audit.sh` compiles it as Embedded Swift with strict memory safety. There is no `unsafe` in it.

MIT License.
