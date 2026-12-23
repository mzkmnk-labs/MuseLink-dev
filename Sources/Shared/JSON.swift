import Foundation

enum JSON: Sendable, Equatable, Codable, ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral,
           ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
    case object([String: JSON]), array([JSON]), string(String), integer(Int), number(Double), bool(Bool), null

    init(dictionaryLiteral pairs: (String, JSON)...) { self = .object(Dictionary(uniqueKeysWithValues: pairs)) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .integer(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }

    init(from decoder: any Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .null }
        else if let value = try? box.decode(Bool.self) { self = .bool(value) }
        else if let value = try? box.decode(Int.self) { self = .integer(value) }
        else if let value = try? box.decode(Double.self), value.isFinite { self = .number(value) }
        else if let value = try? box.decode(String.self) { self = .string(value) }
        else if let value = try? box.decode([JSON].self) { self = .array(value) }
        else { self = .object(try box.decode([String: JSON].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .object(let v): try box.encode(v)
        case .array(let v): try box.encode(v)
        case .string(let v): try box.encode(v)
        case .integer(let v): try box.encode(v)
        case .number(let v): try box.encode(v)
        case .bool(let v): try box.encode(v)
        case .null: try box.encodeNil()
        }
    }

    var object: [String: JSON]? { if case .object(let v) = self { v } else { nil } }
    var array: [JSON]? { if case .array(let v) = self { v } else { nil } }
    var string: String? { if case .string(let v) = self { v } else { nil } }
    var int: Int? { if case .integer(let v) = self { v } else { nil } }
    var double: Double? {
        switch self {
        case .number(let v): v
        case .integer(let v): Double(v)
        default: nil
        }
    }
    var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    subscript(key: String) -> JSON { object?[key] ?? .null }

    func data() throws -> Data {
        let writer = JSONEncoder()
        writer.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return try writer.encode(self)
    }

    static func parse(_ data: Data) throws -> JSON {
        // Reject deeply nested untrusted requests before recursive decoding.
        var depth = 0, escaped = false, quoted = false
        for byte in data {
            if escaped { escaped = false; continue }
            if byte == 34 { quoted.toggle() }
            if quoted {
                if byte == 92 { escaped = true }
            } else if byte == 91 || byte == 123 {
                depth += 1
                if depth > 40 { throw Failure.invalidRequest }
            } else if byte == 93 || byte == 125 {
                depth -= 1
                if depth < 0 { throw Failure.invalidRequest }
            }
        }
        guard depth == 0, !quoted, !data.contains(0), String(data: data, encoding: .utf8) != nil,
              let value = try? JSONDecoder().decode(Self.self, from: data)
        else { throw Failure.invalidRequest }
        return value
    }
}
