import AppKit
import Foundation

/// Encodes only read requests. Live handles may be echoed only on their source channel.
final class AXHandle: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let pid: Int32
    let id: UInt64
    let application: Bool
    let populated: Bool
    let raw: Data?
    let bridge: NSObject?

    init(hitTest: Void = ()) {
        pid = 0
        id = UInt64.random(in: 1...UInt64.max)
        application = false
        populated = false
        raw = nil
        bridge = nil
    }

    init(_ value: ArchiveValue) throws {
        guard value["$type"].string == "AXPTranslationObject",
              let process = value["pid"].int.flatMap(Int32.init(exactly:)), process > 0,
              let object = value["objectID"].number else { throw Failure.accessibility }
        pid = process
        id = object.uint64Value
        application = value["isApplicationElement"].boolean == true
        populated = value["didPopuldateAppInfo"].boolean == true
        raw = value["rawElementData"].data
        let token = value["bridgeDelegateToken"]
        switch token {
        case .bytes(let v): bridge = v as NSData
        case .text(let v): bridge = v as NSString
        case .scalar(let v): bridge = v
        case .absent: bridge = nil
        default: throw Failure.accessibility
        }
    }

    func encode(with coder: NSCoder) {
        coder.encode(pid, forKey: "pid")
        coder.encode(NSNumber(value: id), forKey: "objectID")
        coder.encode(application, forKey: "isApplicationElement")
        coder.encode(populated, forKey: "didPopuldateAppInfo")
        coder.encode(raw, forKey: "rawElementData")
        coder.encode(bridge, forKey: "bridgeDelegateToken")
    }

    required init?(coder: NSCoder) { nil }
}

final class AXQuery: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let type: Int
    let attribute: Int
    let handle: AXHandle?
    let parameters: NSDictionary

    private init(type: Int, attribute: Int = 0, handle: AXHandle?, parameters: NSDictionary) {
        self.type = type
        self.attribute = attribute
        self.handle = handle
        self.parameters = parameters
    }

    static func hit(_ point: Point) -> AXQuery {
        let location = NSValue(point: NSPoint(x: point.x, y: point.y))
        return AXQuery(type: 6, handle: AXHandle(), parameters: ["displayId": 0, "point": location])
    }

    static func application(_ pid: Int32) -> AXQuery {
        AXQuery(type: 1, handle: nil, parameters: ["pid": NSNumber(value: pid)])
    }

    static func snapshot(_ root: AXHandle) -> AXQuery {
        // Native attributes: label, hint, frame, traits, value, visibility,
        // first responder, bundle, class, class description and identifier.
        let selection: NSDictionary = [
            "attributes": [2001, 2002, 2003, 2004, 2006, 2025, 3002, 3003, 5003, 5004, 5019],
            "maxDepth": 48, "maxChildren": 512, "maxArrayCount": 512,
            "traverseFromParentsToChildren": true, "snapshotKeyHonorModalViews": true,
        ]
        return AXQuery(type: 2, attribute: 52, handle: root, parameters: ["parameter": selection])
    }

    static func state(_ element: AXHandle) -> AXQuery {
        AXQuery(type: 5, handle: element, parameters: ["attributes": [21, 27, 32, 33, 45, 51, 53, 77]])
    }

    func encode(with coder: NSCoder) {
        coder.encode(type, forKey: "requestType")
        coder.encode(0, forKey: "actionType")
        coder.encode(attribute, forKey: "attributeType")
        coder.encode(0, forKey: "clientType")
        coder.encode(handle, forKey: "translation")
        coder.encode(parameters, forKey: "parameters")
    }

    required init?(coder: NSCoder) { nil }
}

enum ArchiveValue {
    case fields([String: ArchiveValue]), list([ArchiveValue]), text(String), bytes(Data), scalar(NSNumber), absent

    subscript(key: String) -> ArchiveValue {
        if case .fields(let values) = self { return values[key] ?? .absent }
        return .absent
    }
    var number: NSNumber? { if case .scalar(let v) = self { v } else { nil } }
    var int: Int? { number?.intValue }
    var boolean: Bool? { number?.boolValue }
    var data: Data? { if case .bytes(let v) = self { v } else { nil } }
    var string: String? { if case .text(let v) = self { v } else { nil } }
    var array: [ArchiveValue]? { if case .list(let v) = self { v } else { nil } }
    var rect: Box? {
        guard let encoded = self["NS.rectval"].string, encoded.utf8.count < 160 else { return nil }
        let value = NSRectFromString(encoded)
        let rect = Box(x: value.minX, y: value.minY, width: value.size.width, height: value.size.height)
        return rect.valid ? rect : nil
    }
}

/// Treat remote keyed archives as data. No class in a device response is
/// instantiated, even when a field is unused or names a Foundation class.
enum Archive {
    static func pack(_ object: Any) throws -> Data {
        let writer = NSKeyedArchiver(requiringSecureCoding: true)
        writer.setClassName("AXPTranslatorRequest", for: AXQuery.self)
        writer.setClassName("AXPTranslationObject", for: AXHandle.self)
        writer.encode(object, forKey: NSKeyedArchiveRootObjectKey)
        writer.finishEncoding()
        guard writer.error == nil else { throw Failure.protocolMismatch }
        return writer.encodedData
    }

    static func unpack(_ data: Data) throws -> ArchiveValue {
        guard data.count <= 8 * 1024 * 1024, data.starts(with: "bplist00".utf8) else { throw Failure.protocolMismatch }
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let archive = plist as? [String: Any], archive["$archiver"] as? String == "NSKeyedArchiver",
              let items = archive["$objects"] as? [Any], items.count <= 50_000 else { throw Failure.protocolMismatch }
        // The public XML representation exposes archive references as CF$UID.
        // Give them an ordinary key so the property-list reader leaves them numeric.
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        guard xml.count <= 32 * 1024 * 1024, let text = String(data: xml, encoding: .utf8),
              !text.contains("<key>ml-reference</key>") else { throw Failure.tooLarge }
        let numeric = text.replacingOccurrences(of: "<key>CF$UID</key>", with: "<key>ml-reference</key>")
        guard let graph = try PropertyListSerialization.propertyList(from: Data(numeric.utf8), format: nil) as? [String: Any],
              let top = graph["$top"] as? [String: Any], let root = top["root"],
              let table = graph["$objects"] as? [Any] else { throw Failure.protocolMismatch }
        var decoder = Graph(table: table)
        return try decoder.value(root, depth: 0)
    }

    private struct Graph {
        let table: [Any]
        var path = Set<Int>()
        var budget = 200_000

        func reference(_ raw: Any?) -> Int? {
            guard let ref = raw as? [String: Any], ref.count == 1 else { return nil }
            return ref["ml-reference"] as? Int
        }

        mutating func value(_ raw: Any, depth: Int) throws -> ArchiveValue {
            guard depth <= 320 && budget > 0 else { throw Failure.tooLarge }
            budget -= 1
            if let index = reference(raw) {
                if index == 0 { return .absent }
                guard table.indices.contains(index), path.insert(index).inserted else { throw Failure.protocolMismatch }
                defer { path.remove(index) }
                return try value(table[index], depth: depth + 1)
            }
            if let value = raw as? String { return .text(value) }
            if let value = raw as? Data { return .bytes(value) }
            if let value = raw as? NSNumber { return .scalar(value) }
            if let values = raw as? [Any] { return .list(try values.map { try value($0, depth: depth + 1) }) }
            guard let object = raw as? [String: Any] else { throw Failure.protocolMismatch }
            var type = ""
            if let index = reference(object["$class"]) {
                guard table.indices.contains(index),
                      let name = (table[index] as? [String: Any])?["$classname"] as? String
                else { throw Failure.protocolMismatch }
                type = name
            }
            if let objects = object["NS.objects"] as? [Any] {
                if let keys = object["NS.keys"] as? [Any] {
                    guard keys.count == objects.count else { throw Failure.protocolMismatch }
                    var fields: [String: ArchiveValue] = [:]
                    for i in objects.indices {
                        let key = try value(keys[i], depth: depth + 1)
                        guard let name = key.string ?? key.number?.stringValue, fields[name] == nil, name != "$type"
                        else { throw Failure.protocolMismatch }
                        fields[name] = try value(objects[i], depth: depth + 1)
                    }
                    return .fields(fields)
                }
                return .list(try objects.map { try value($0, depth: depth + 1) })
            }
            for key in ["NSString", "NS.string", "NS.data"] {
                if let raw = object[key] { return try value(raw, depth: depth + 1) }
            }
            var fields: [String: ArchiveValue] = ["$type": .text(type)]
            for (key, item) in object where key != "$class" && key != "$type" {
                fields[key] = try value(item, depth: depth + 1)
            }
            return .fields(fields)
        }
    }
}
