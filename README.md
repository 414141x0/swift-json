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
- Numbers are exact to the last digit, and whole ones are also taken from quotes, since that is how services send large ones.
- However deep it is nested, it can't crash. From 128 levels on it is skipped.
- `raw()` gives you the bytes of a value, to read them later.

Writing takes care of commas and quotes:

```swift
var json = JSONWriter()
json.object {
    $0.field("status", text)
    $0.field("in_reply_to_id", parent?.id)      // Isn't there if there is none
    $0.field("poll") { $0.object { $0.field("options", options) } }
}
send(json.bytes)
```

## How fast it is

40 posts from a Mastodon server, 200 KB, with 14 fields of each read into Swift strings and numbers. On one core of an M4 Pro:

| | |
|---|---|
| swift-json | 0.31 ms |
| `JSONDecoder` | 0.55 ms |
| `JSONSerialization` | 0.74 ms |
| swift-json, skipping it | 0.14 ms |

## What it doesn't do

It is made for data from services, not for judging it. Inside of what is skipped, only the end is looked for, and control characters in strings are taken as they are. Of two fields with the same name you get both. There is no pretty printing.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-json.git", .upToNextMinor(from: "0.1.0"))
```

It uses [swift-simd](https://github.com/414141x0/swift-simd) to look through text 16 bytes at a time, and nothing else. `Tools/audit.sh` compiles it as Embedded Swift with strict memory safety. There is no `unsafe` in it.

MIT License.
