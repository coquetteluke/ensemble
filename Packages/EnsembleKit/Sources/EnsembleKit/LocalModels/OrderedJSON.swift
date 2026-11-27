import Foundation

/// JSON as it is written: object members keep their order and numbers keep their exact text, so a file can be read,
/// changed in one place and written back with nothing lost but its white space.
///
/// The reader is strict (RFC 8259): no comments, no trailing commas, no duplicate keys, no byte order mark. Anything
/// it refuses is something it could not write back as it was, so the caller leaves such a file alone.
indirect enum OrderedJSON: Equatable, Sendable {
    struct Member: Equatable, Sendable {
        var key: String
        var value: OrderedJSON
    }

    case object([Member])
    case array([OrderedJSON])
    case string(String)
    /// The number's text as written (`1.50`, `1e3`), never reformatted.
    case number(String)
    case bool(Bool)
    case null

    struct SyntaxError: Error, Equatable, Sendable {
        /// What is wrong, in a few words.
        var reason: String
        /// The 1-based line it was found on.
        var line: Int
    }

    // MARK: Reading

    static func parse(_ data: Data) throws -> OrderedJSON {
        var reader = Reader(bytes: Array(data))
        return try reader.document()
    }

    /// The value of the member `key`, for an object.
    subscript(key: String) -> OrderedJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    var members: [Member]? {
        if case .object(let members) = self { return members }
        return nil
    }

    /// The object with `key` set to `value`: in its place when the key is there, else added at the end.
    func setting(_ key: String, to value: OrderedJSON) -> OrderedJSON {
        guard case .object(var members) = self else { return self }
        if let index = members.firstIndex(where: { $0.key == key }) {
            members[index].value = value
        } else {
            members.append(Member(key: key, value: value))
        }
        return .object(members)
    }

    /// The object without the member `key`.
    func removing(_ key: String) -> OrderedJSON {
        guard case .object(let members) = self else { return self }
        return .object(members.filter { $0.key != key })
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0
        var depth = 0
        /// Deeper than any config file is: each level is a few stack frames, and a test thread's stack is small.
        static let maxDepth = 64

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        var line: Int { bytes[..<min(index, bytes.count)].reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) } }

        func fail(_ reason: String) -> SyntaxError { SyntaxError(reason: reason, line: line) }

        mutating func document() throws -> OrderedJSON {
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { throw fail("the file starts with a byte order mark") }
            skipSpace()
            let value = try self.value()
            skipSpace()
            guard index == bytes.count else {
                throw fail(peek == UInt8(ascii: "/") ? "a comment" : "text after the end of the JSON")
            }
            return value
        }

        var peek: UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func skipSpace() {
            while let byte = peek, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { index += 1 }
        }

        mutating func expect(_ text: String) throws {
            for byte in text.utf8 {
                guard peek == byte else { throw fail("unexpected text") }
                index += 1
            }
        }

        mutating func value() throws -> OrderedJSON {
            guard let byte = peek else { throw fail("the JSON ends too early") }
            switch byte {
            case UInt8(ascii: "{"): return try object()
            case UInt8(ascii: "["): return try array()
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try expect("true"); return .bool(true)
            case UInt8(ascii: "f"): try expect("false"); return .bool(false)
            case UInt8(ascii: "n"): try expect("null"); return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try number())
            case UInt8(ascii: "/"): throw fail("a comment")
            default: throw fail("unexpected text")
            }
        }

        mutating func enter() throws {
            depth += 1
            if depth > Self.maxDepth { throw fail("nested too deeply") }
        }

        mutating func object() throws -> OrderedJSON {
            try enter()
            defer { depth -= 1 }
            index += 1
            var members: [Member] = []
            var keys = Set<String>()
            skipSpace()
            if peek == UInt8(ascii: "}") {
                index += 1
                return .object([])
            }
            while true {
                skipSpace()
                guard peek == UInt8(ascii: "\"") else {
                    throw fail(peek == UInt8(ascii: "}") ? "a comma before }" : peek == UInt8(ascii: "/") ? "a comment" : "a key that is not a string")
                }
                let key = try string()
                guard keys.insert(key).inserted else { throw fail("the key \"\(key)\" twice in one object") }
                skipSpace()
                guard peek == UInt8(ascii: ":") else { throw fail("a missing colon") }
                index += 1
                skipSpace()
                members.append(Member(key: key, value: try value()))
                skipSpace()
                switch peek {
                case UInt8(ascii: ","): index += 1
                case UInt8(ascii: "}"): index += 1; return .object(members)
                case UInt8(ascii: "/"): throw fail("a comment")
                default: throw fail("a missing comma")
                }
            }
        }

        mutating func array() throws -> OrderedJSON {
            try enter()
            defer { depth -= 1 }
            index += 1
            var items: [OrderedJSON] = []
            skipSpace()
            if peek == UInt8(ascii: "]") {
                index += 1
                return .array([])
            }
            while true {
                skipSpace()
                if peek == UInt8(ascii: "]") { throw fail("a comma before ]") }
                items.append(try value())
                skipSpace()
                switch peek {
                case UInt8(ascii: ","): index += 1
                case UInt8(ascii: "]"): index += 1; return .array(items)
                case UInt8(ascii: "/"): throw fail("a comment")
                default: throw fail("a missing comma")
                }
            }
        }

        mutating func number() throws -> String {
            let start = index
            if peek == UInt8(ascii: "-") { index += 1 }
            guard let first = peek, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first) else { throw fail("a broken number") }
            if first == UInt8(ascii: "0") {
                index += 1
            } else {
                digits()
            }
            if peek == UInt8(ascii: ".") {
                index += 1
                guard digits() > 0 else { throw fail("a broken number") }
            }
            if peek == UInt8(ascii: "e") || peek == UInt8(ascii: "E") {
                index += 1
                if peek == UInt8(ascii: "+") || peek == UInt8(ascii: "-") { index += 1 }
                guard digits() > 0 else { throw fail("a broken number") }
            }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        @discardableResult
        mutating func digits() -> Int {
            var count = 0
            while let byte = peek, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) {
                index += 1
                count += 1
            }
            return count
        }

        mutating func string() throws -> String {
            index += 1
            var scalars = String.UnicodeScalarView()
            var run: [UInt8] = []
            func flush() throws {
                guard !run.isEmpty else { return }
                guard let text = String(validating: run, as: UTF8.self) else { throw fail("text that is not UTF-8") }
                scalars.append(contentsOf: text.unicodeScalars)
                run.removeAll(keepingCapacity: true)
            }
            while true {
                guard let byte = peek else { throw fail("a string that never ends") }
                index += 1
                switch byte {
                case UInt8(ascii: "\""):
                    try flush()
                    return String(scalars)
                case UInt8(ascii: "\\"):
                    try flush()
                    scalars.append(try escape())
                case 0x00..<0x20:
                    throw fail("a control character inside a string")
                default:
                    run.append(byte)
                }
            }
        }

        mutating func escape() throws -> Unicode.Scalar {
            guard let byte = peek else { throw fail("a string that never ends") }
            index += 1
            switch byte {
            case UInt8(ascii: "\""): return "\""
            case UInt8(ascii: "\\"): return "\\"
            case UInt8(ascii: "/"): return "/"
            case UInt8(ascii: "b"): return "\u{08}"
            case UInt8(ascii: "f"): return "\u{0C}"
            case UInt8(ascii: "n"): return "\n"
            case UInt8(ascii: "r"): return "\r"
            case UInt8(ascii: "t"): return "\t"
            case UInt8(ascii: "u"):
                let high = try hex4()
                if (0xD800...0xDBFF).contains(high) {
                    guard peek == UInt8(ascii: "\\") else { throw fail("half of a character") }
                    index += 1
                    guard peek == UInt8(ascii: "u") else { throw fail("half of a character") }
                    index += 1
                    let low = try hex4()
                    guard (0xDC00...0xDFFF).contains(low),
                          let scalar = Unicode.Scalar(0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)) else { throw fail("half of a character") }
                    return scalar
                }
                guard let scalar = Unicode.Scalar(high) else { throw fail("half of a character") }
                return scalar
            default:
                throw fail("an unknown escape")
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard index + 4 <= bytes.count, let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
                throw fail("a broken \\u escape")
            }
            index += 4
            return value
        }
    }

    // MARK: Writing

    /// The JSON with two spaces per level, members in their order, numbers as they were read, and a final newline.
    func text() -> String {
        var out = ""
        write(into: &out, indent: 0)
        out += "\n"
        return out
    }

    private func write(into out: inout String, indent: Int) {
        let pad = String(repeating: "  ", count: indent + 1)
        let close = String(repeating: "  ", count: indent)
        switch self {
        case .object(let members):
            guard !members.isEmpty else { out += "{}"; return }
            out += "{\n"
            for (offset, member) in members.enumerated() {
                out += pad + Self.quoted(member.key) + ": "
                member.value.write(into: &out, indent: indent + 1)
                out += offset == members.count - 1 ? "\n" : ",\n"
            }
            out += close + "}"
        case .array(let items):
            guard !items.isEmpty else { out += "[]"; return }
            // A short list of plain values stays on one line: `["text", "image"]`.
            if items.count <= 8, items.allSatisfy(\.isScalar) {
                out += "[" + items.map { $0.inlineText }.joined(separator: ", ") + "]"
                return
            }
            out += "[\n"
            for (offset, item) in items.enumerated() {
                out += pad
                item.write(into: &out, indent: indent + 1)
                out += offset == items.count - 1 ? "\n" : ",\n"
            }
            out += close + "]"
        case .string, .number, .bool, .null:
            out += inlineText
        }
    }

    private var isScalar: Bool {
        switch self {
        case .object, .array: false
        default: true
        }
    }

    private var inlineText: String {
        switch self {
        case .string(let text): Self.quoted(text)
        case .number(let text): text
        case .bool(let value): value ? "true" : "false"
        case .null: "null"
        case .object, .array: ""
        }
    }

    static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where scalar.value < 0x20:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

extension OrderedJSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(String(value)) }
}
