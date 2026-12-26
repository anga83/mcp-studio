import Foundation

public enum JSON: Codable, Equatable, Hashable, Sendable {
    case object([String: JSON])
    case array([JSON])
    case string(String)
    case integer(Int64)
    case unsigned(UInt64)
    case number(Decimal)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let item = try? value.decode(Bool.self) { self = .bool(item) }
        else if let item = try? value.decode(Int64.self) { self = .integer(item) }
        else if let item = try? value.decode(UInt64.self) { self = .unsigned(item) }
        else if let item = try? value.decode(Decimal.self) { self = .number(item) }
        else if let item = try? value.decode(String.self) { self = .string(item) }
        else if let item = try? value.decode([JSON].self) { self = .array(item) }
        else { self = .object(try value.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .unsigned(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public static func parse(_ data: Data) throws -> JSON {
        try JSONDecoder().decode(Self.self, from: data)
    }

    public static func parse(_ text: String) throws -> JSON {
        try parse(Data(text.utf8))
    }

    public func data(pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public func text(pretty: Bool = true) -> String {
        guard let data = try? data(pretty: pretty) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    public var object: [String: JSON]? { if case .object(let value) = self { value } else { nil } }
    public var array: [JSON]? { if case .array(let value) = self { value } else { nil } }
    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var integer: Int64? { if case .integer(let value) = self { value } else { nil } }
    public subscript(_ key: String) -> JSON? { object?[key] }

    public var type: String {
        switch self {
        case .object: "Objekt"
        case .array: "Liste"
        case .string: "Text"
        case .integer, .unsigned: "Ganzzahl"
        case .number: "Zahl"
        case .bool: "Boolean"
        case .null: "Null"
        }
    }

    public var csv: String? {
        guard let rows = array, !rows.isEmpty else { return nil }
        let records = rows.compactMap(\.object)
        guard records.count == rows.count,
              records.allSatisfy({ $0.values.allSatisfy { $0.array == nil && $0.object == nil } })
        else { return nil }
        let columns = Set(records.flatMap(\.keys)).sorted()
        guard !columns.isEmpty else { return nil }
        func quote(_ value: String, untrustedText: Bool) -> String {
            let startsFormula = value.first.map { "=+-@\t\r\n".contains($0) } ?? false
            let safe = untrustedText && startsFormula ? "'" + value : value
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let header = columns.map { quote($0, untrustedText: true) }.joined(separator: ",")
        let lines = records.map { record in
            columns.map { key in
                guard let value = record[key], value != .null else { return "\"\"" }
                return quote(value.string ?? value.text(pretty: false), untrustedText: value.string != nil)
            }.joined(separator: ",")
        }
        return ([header] + lines).joined(separator: "\r\n") + "\r\n"
    }
}
