import Foundation

public protocol KeptList: Sequence { init<S: Sequence>(_ elements: S) where S.Element == Element }
extension Array: KeptList {}
extension Set: KeptList {}

/// A list in `automations.json`. An entry this build can't read (an agent or event kind from a newer one) is set aside and
/// written back as it was: it neither empties the list nor gets lost on the next save.
@propertyWrapper
public struct KeepsUnknown<List: KeptList & Codable & Sendable & Equatable>: Codable, Sendable, Equatable where List.Element: Codable {
    public var wrappedValue: List
    private var unknown: [JSONValue] = []
    public init(wrappedValue: List) { self.wrappedValue = wrappedValue }

    private enum Entry: Decodable {
        case known(List.Element), unknown(JSONValue)
        init(from decoder: Decoder) throws {
            if let e = try? List.Element(from: decoder) { self = .known(e) } else { self = .unknown(try JSONValue(from: decoder)) }
        }
    }

    public init(from decoder: Decoder) throws {
        let entries = try [Entry](from: decoder)
        wrappedValue = List(entries.compactMap { if case .known(let e) = $0 { e } else { nil } })
        unknown = entries.compactMap { if case .unknown(let raw) = $0 { raw } else { nil } }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        for e in wrappedValue { try c.encode(e) }
        for raw in unknown { try c.encode(raw) }
    }
}

/// One value in `automations.json` read as `wrappedValue`'s fallback because this build doesn't know it; `unknown` is written
/// back until something sets the value.
@propertyWrapper
public struct KeepsUnknownValue<Value: RawRepresentable & Encodable & Sendable & Equatable>: Encodable, Sendable, Equatable where Value.RawValue == String {
    public var wrappedValue: Value { didSet { unknown = nil } }
    var unknown: String?
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(unknown ?? wrappedValue.rawValue)
    }
}

/// Any JSON, kept as read.
enum JSONValue: Codable, Sendable, Equatable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}
