import Foundation

enum AXTree {
    static func decode(_ record: ArchiveValue, app: String, pid: Int32, root: UInt64) throws -> Tree {
        let fields = record["UIAccessibilitySnapshotKeyAttributes"]
        guard fields["3003"].string == app, let frame = fields["2003"].rect,
              frame.x == 0, frame.y == 0 else { throw Failure.foreground }
        var responder: UInt64?
        let first = fields["3002"]["UIAccessibilitySnapshotKeyElement"]
        if case .fields = first {
            let handle = try AXHandle(first)
            guard handle.pid == pid else { throw Failure.foreground }
            responder = handle.id
        }
        var nodes: [Element] = []
        func walk(_ record: ArchiveValue, _ parent: Int?, _ depth: Int) throws {
            guard depth < 48, nodes.count < 1500,
                  let children = record["UIAccessibilitySnapshotKeyChildren"].array,
                  let count = record["UIAccessibilitySnapshotKeyChildrenCount"].int,
                  children.count == count, count < 512 else { throw Failure.accessibility }
            let token = try AXHandle(record["UIAccessibilitySnapshotKeyElement"])
            guard token.pid == pid, parent != nil || token.id == root else { throw Failure.foreground }
            let attributes = record["UIAccessibilitySnapshotKeyAttributes"]
            guard case .fields = attributes else { throw Failure.accessibility }
            let traits = attributes["2004"].number?.uint64Value ?? 0
            let kind = attributes["5003"].string ?? attributes["5004"].string ?? "element"
            let value = attributes["2006"].string ?? attributes["2006"].number?.stringValue
            let index = nodes.count
            let item = Element(id: token.id, parent: parent, bounds: attributes["2003"].rect, role: kind,
                               label: attributes["2001"].string ?? "", hint: attributes["2002"].string ?? "",
                               identifier: attributes["5019"].string ?? "", value: value, traits: traits,
                               visible: attributes["2025"].boolean ?? true, focused: responder == token.id,
                               enabled: traits & 0x100 == 0)
            nodes.append(item)
            for child in children { try walk(child, index, depth + 1) }
        }
        try walk(record, nil, 0)
        let tree = Tree(app: app, pid: pid, width: frame.width, height: frame.height, nodes: nodes)
        _ = try Safety.masks(tree)
        return tree
    }
}
