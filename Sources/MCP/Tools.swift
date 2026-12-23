import Foundation

enum Tool: String, CaseIterable, Sendable {
    case status = "device_status"
    case launch = "launch_app"
    case screen
    case element = "tap_element"
    case tap
    case swipe
    case type = "type_text"
    case wait

    var summary: String {
        switch self {
        case .status: "Read the supervised session, connection route and time remaining."
        case .launch: "Activate an allowed bundle ID. Omit frame only before the first launch."
        case .screen: "Refresh the masked JPEG and accessible elements of the active target."
        case .element: "Tap one element number from this frame."
        case .tap: "Tap a point in screen points, measured from the top left."
        case .swipe: "Move one finger along a straight segment in screen points."
        case .type: "Replace the focused field using the phone clipboard. Check verification before continuing."
        case .wait: "Wait for the specified milliseconds, then return a fresh screen."
        }
    }

    private var fields: [String: JSON] {
        let frame: JSON = ["type": "string", "format": "uuid"]
        let coordinate: JSON = ["type": "number", "minimum": 0, "maximum": 2600]
        switch self {
        case .status, .screen: return [:]
        case .launch: return ["app": ["type": "string", "minLength": 3, "maxLength": 180], "frame": frame]
        case .element: return ["frame": frame, "element": ["type": "integer", "minimum": 1, "maximum": 1500]]
        case .tap: return ["frame": frame, "x": coordinate, "y": coordinate]
        case .swipe:
            return ["frame": frame, "x": coordinate, "y": coordinate, "to_x": coordinate, "to_y": coordinate,
                    "duration_ms": ["type": "integer", "minimum": 100, "maximum": 1200]]
        case .type: return ["frame": frame, "text": ["type": "string", "minLength": 1, "maxLength": 256]]
        case .wait: return ["milliseconds": ["type": "integer", "minimum": 1, "maximum": 10_000]]
        }
    }

    private var required: [String] {
        fields.keys.filter { !(self == .launch && $0 == "frame") && $0 != "duration_ms" }.sorted()
    }

    var schema: JSON {
        let reads = self == .screen || self == .status || self == .wait
        return ["name": .string(rawValue), "description": .string(summary),
                "inputSchema": ["type": "object", "properties": .object(fields),
                                "required": .array(required.map(JSON.string)), "additionalProperties": false],
                "annotations": ["readOnlyHint": .bool(reads), "destructiveHint": .bool(!reads),
                                "idempotentHint": false, "openWorldHint": true]]
    }

    func command(_ params: JSON) throws -> Command {
        guard let values = params.object, Set(values.keys).isSubset(of: fields.keys),
              Set(required).isSubset(of: values.keys) else { throw Failure.invalidArguments }
        for (key, value) in values {
            guard let rule = fields[key] else { throw Failure.invalidArguments }
            switch rule["type"].string {
            case "string":
                guard let text = value.string, text.count >= (rule["minLength"].int ?? 1),
                      text.count <= (rule["maxLength"].int ?? 36),
                      key != "frame" || UUID(uuidString: text) != nil else { throw Failure.invalidArguments }
            case "number", "integer":
                guard let number = value.double, number.isFinite, number >= (rule["minimum"].double ?? 0),
                      number <= (rule["maximum"].double ?? 0),
                      rule["type"].string != "integer" || value.int != nil else { throw Failure.invalidArguments }
            default: throw Failure.invalidArguments
            }
        }
        let frame = params["frame"].string ?? ""
        let start = Point(x: params["x"].double ?? 0, y: params["y"].double ?? 0)
        switch self {
        case .status: return .status
        case .screen: return .screen
        case .launch:
            let app = params["app"].string ?? ""
            guard Safety.validApp(app) else { throw Failure.appNotAllowed }
            return .launch(app, params["frame"].string)
        case .element: return .tap(frame, params["element"].int ?? 0)
        case .tap: return .point(frame, start)
        case .swipe:
            let end = Point(x: params["to_x"].double ?? 0, y: params["to_y"].double ?? 0)
            return .swipe(frame, start, end, params["duration_ms"].int ?? 350)
        case .type:
            let text = params["text"].string ?? ""
            try Safety.validateText(text)
            return .type(frame, text)
        case .wait: return .wait(params["milliseconds"].int ?? 0)
        }
    }
}

extension Frame {
    var elements: JSON {
        let tree = observation.tree
        var ids: [Int: Int] = [:]
        var nodes: [JSON] = []
        for i in visible {
            let item = tree.nodes[i]
            guard let rect = item.bounds else { continue }
            let index = nodes.count + 1
            ids[i] = index
            var parent = item.parent
            while let n = parent, ids[n] == nil { parent = tree.nodes[n].parent }
            var node: [String: JSON] = [
                "element": .integer(index), "parent": parent.flatMap { ids[$0] }.map(JSON.integer) ?? .null,
                "role": .string(String(item.role.prefix(80))),
                "label": .string(String(item.label.prefix(128))),
                "enabled": .bool(item.enabled), "focused": .bool(item.focused),
                "editable": .bool(item.editable), "selected": .bool(item.traits & 4 != 0),
                "x": .number(rect.center.x), "y": .number(rect.center.y),
                "bounds": [.number(rect.x), .number(rect.y), .number(rect.width), .number(rect.height)],
            ]
            if !item.editable, let value = item.value { node["value"] = .string(String(value.prefix(128))) }
            nodes.append(.object(node))
        }
        return .array(nodes)
    }
}

extension Outcome {
    func toolResult() throws -> JSON {
        var fields: [String: JSON] = ["input_performed": .bool(inputPerformed)]
        if let session { fields["session"] = .string(session) }
        if let remaining { fields["remaining_seconds"] = .integer(remaining) }
        if let verification { fields["verification"] = .string(verification.rawValue) }
        if let status {
            fields["route"] = .string(status.route.rawValue)
            fields["ready"] = .bool(status.issue == nil)
            fields["issue"] = status.issue.map { .string($0.rawValue) } ?? .null
        }
        if let screen {
            let tree = screen.observation.tree
            fields["app"] = .string(tree.app)
            fields["frame"] = .string(screen.id)
            fields["width"] = .number(tree.width)
            fields["height"] = .number(tree.height)
            fields["elements"] = screen.elements
            fields["can_type"] = .bool((try? Safety.focused(screen)) != nil)
        }
        let body = JSON.object(fields)
        var blocks: [JSON] = [["type": "text", "text": .string(String(decoding: try body.data(), as: UTF8.self))]]
        if let screen {
            blocks.append(["type": "image", "mimeType": "image/jpeg",
                           "data": .string(screen.observation.image.base64EncodedString())])
        }
        return ["content": .array(blocks), "structuredContent": body,
                "isError": .bool(verification != nil && verification != .matched)]
    }
}
