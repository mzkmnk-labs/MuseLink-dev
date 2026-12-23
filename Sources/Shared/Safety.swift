import Foundation

enum Safety {
    static let frameLifetime: Duration = .seconds(40)
    static let reserve: Duration = .milliseconds(3500)
    static let maxSeconds = 1800

    static func validName(_ name: String) -> Bool {
        name.utf8.count <= 48 && name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]*/) != nil
    }

    static func validApp(_ id: String) -> Bool {
        id.utf8.count <= 180 && id.wholeMatch(of: /[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/) != nil
            && !["com.apple.springboard", "com.apple.passbook", "com.apple.wallet",
                 "com.apple.passwords", "com.apple.preferences", "com.apple.mobilephone",
                 "com.apple.authkitui"].contains(id.lowercased())
            && id.first?.isLetter == true
    }

    static func validateText(_ text: String) throws {
        guard !text.isEmpty, text.count <= 256, text.utf8.count <= 1024,
              text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.union(.newlines).contains($0) })
        else { throw Failure.invalidArguments }
    }

    static func masks(_ tree: Tree) throws -> [Box] {
        let w = tree.width, h = tree.height
        guard (240...1200).contains(w), (w...2600).contains(h), h > w, !tree.nodes.isEmpty,
              tree.nodes.count <= 1500, tree.pid > 0 else { throw Failure.display }
        var masks = [Box(x: 0, y: 0, width: w, height: max(48, h * 0.065)),
                     Box(x: 0, y: h * 0.955, width: w, height: h * 0.045)]
        for (i, node) in tree.nodes.enumerated() {
            guard node.parent.map({ $0 >= 0 && $0 < i }) ?? (i == 0),
                  node.bounds?.valid != false else { throw Failure.accessibility }
            guard node.visible else { continue }
            let kind = node.role.lowercased()
            let fields = [node.role, node.label, node.identifier, node.hint].joined(separator: " ").lowercased()
            guard !["alertcontroller", "alertview", "systemalert", "actionsheet", "notificationbanner",
                    "passcode", "securetext", "password", "one-time code", "verification code",
                    "one-time password", "onetimecode", "apple pay", "touch id", "face id",
                    "パスワード", "暗証番号", "パスコード", "認証コード", "確認コード"].contains(where: fields.contains),
                  !kind.contains("secure"), !kind.contains("authentication"),
                  !(node.editable && node.value?.contains("••") == true)
            else { throw Failure.protectedScreen }
            if node.keyboard {
                guard let rect = node.bounds else { throw Failure.protectedScreen }
                masks.append(rect)
            }
        }
        return masks
    }

    static func frame(_ observation: Observation) throws -> Frame {
        let tree = observation.tree
        let hidden = try masks(tree)
        var excluded = Set<Int>()
        let visible = tree.nodes.indices.filter { i in
            let item = tree.nodes[i]
            guard item.visible, !item.keyboard, item.parent.map({ !excluded.contains($0) }) ?? true else {
                excluded.insert(i)
                return false
            }
            guard let rect = item.bounds, tree.bounds.contains(rect.center),
                  !hidden.contains(where: { $0.intersects(rect) }) else { return false }
            return true
        }
        return Frame(id: UUID().uuidString, observation: observation, visible: visible)
    }

    static func review(_ command: Command, frame: Frame) throws -> (Input, Risk?) {
        let tree = frame.observation.tree
        let hidden = try masks(tree)
        switch command {
        case let .tap(_, index):
            guard index > 0, frame.visible.indices.contains(index - 1),
                  let rect = tree.nodes[frame.visible[index - 1]].bounds,
                  tree.nodes[frame.visible[index - 1]].enabled else { throw Failure.unavailable }
            let point = rect.center
            return (.tap(point, tree.nodes[frame.visible[index - 1]].id), try risk(tree, hidden, point, point))
        case let .point(_, point):
            return (.tap(point, nil), try risk(tree, hidden, point, point))
        case let .swipe(_, from, to, duration):
            guard (100...1200).contains(duration), hypot(to.x - from.x, to.y - from.y) >= 12
            else { throw Failure.invalidArguments }
            // Even a short drag can reveal and activate a hidden list action.
            return (.swipe(from, to, duration), try risk(tree, hidden, from, to) ?? .unknown)
        case let .type(_, text):
            try validateText(text)
            let field = try focused(frame)
            guard let rect = field.bounds, tree.bounds.contains(rect.center),
                  !hidden.contains(where: { $0.intersects(rect) }) else { throw Failure.mask }
            let effect = try risk(tree, hidden, rect.center, rect.center)
            return (.replace(text), effect ?? (knownControl(field, app: tree.app) ? nil : .unknown))
        default: throw Failure.invalidArguments
        }
    }

    static func focused(_ tree: Tree) throws -> Element {
        let matches = tree.nodes.filter { $0.focused && $0.visible && $0.enabled && $0.editable }
        guard matches.count == 1, let field = matches.first, field.bounds != nil else { throw Failure.noFocus }
        return field
    }

    static func focused(_ frame: Frame) throws -> Element {
        let target = try focused(frame.observation.tree)
        guard frame.visible.contains(where: { frame.observation.tree.nodes[$0] == target })
        else { throw Failure.mask }
        return target
    }

    static func classify(_ text: String) -> Risk? {
        let s = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                             locale: Locale(identifier: "en_US_POSIX"))
        if ["delete", "remove", "erase", "trash", "discard", "destroy", "clear all", "uninstall",
            "削除", "消去", "破棄", "ゴミ箱", "ごみ箱", "取り除く", "すべて消す"].contains(where: s.contains) { return .deletion }
        if ["pay", "buy", "purchase", "checkout", "order", "transfer", "subscribe", "donate", "redeem",
            "支払", "決済", "購入", "注文", "課金", "送金", "振込", "寄付", "定期購読"].contains(where: s.contains) { return .payment }
        if ["send", "submit", "post", "publish", "share", "reply", "forward", "confirm", "upload", "paperplane",
            "送信", "送る", "提出", "投稿", "公開", "共有", "返信", "転送", "確定", "送付", "送出"].contains(where: s.contains) { return .send }
        return nil
    }

    /// A label alone cannot prove a button is safe. Give a narrow set of
    /// ordinary, application-specific controls the benefit of the initial grant.
    private static func knownControl(_ node: Element, app: String) -> Bool {
        let label = node.label.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch app {
        case "com.apple.calculator":
            return label.wholeMatch(of: /[0-9]/) != nil ||
                ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"].contains(label)
        case "com.apple.mobiletimer":
            return ["world clock", "stopwatch", "世界時計", "ストップウォッチ"].contains(label)
        case "com.apple.Maps":
            return node.editable && (node.role.lowercased().contains("search")
                || label.contains("search") || label.contains("検索"))
        default: return false
        }
    }

    private static func risk(_ tree: Tree, _ masks: [Box], _ a: Point, _ b: Point) throws -> Risk? {
        guard tree.bounds.contains(a), tree.bounds.contains(b),
              min(a.x, b.x) >= 8, max(a.x, b.x) <= tree.width - 8,
              !masks.contains(where: { $0.touchesSegment(from: a, to: b) }) else { throw Failure.mask }
        var known = false, uncertain = false
        for node in tree.nodes where node.visible {
            guard let rect = node.bounds, rect.touchesSegment(from: a, to: b) else { continue }
            if let reason = classify(node.searchable) { return reason }
            if rect.width * rect.height < tree.width * tree.height * 0.45,
               node.enabled && (!node.label.isEmpty || node.editable || !node.identifier.isEmpty) {
                if knownControl(node, app: tree.app) { known = true }
                else if node.editable || node.role.lowercased().contains("button") || node.traits & 1 != 0 {
                    uncertain = true
                }
            }
        }
        return known && !uncertain ? nil : .unknown
    }

    static func verify(_ old: Observation, _ new: Observation) throws {
        guard old.generation == new.generation, old.tree == new.tree, !old.sample.isEmpty,
              old.sample.count == new.sample.count else { throw Failure.stale }
        var changed = 0
        for (a, b) in zip(old.sample, new.sample) where abs(Int(a) - Int(b)) > 24 { changed += 1 }
        guard changed <= max(1, old.sample.count / 100) else { throw Failure.stale }
    }
}
