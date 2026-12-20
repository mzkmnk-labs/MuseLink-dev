import XCTest
import UIKit

/// Transient, local snapshot. Extract only a small set of named controls.
/// A value, raw identifier or the tree itself must never leave the Runner.
@MainActor struct ScreenReview {
    private(set) var samples: [PilotElementIndex.Sample] = []
    private(set) var block: (any Error)?
    private(set) var reliable = false
    private(set) var ownerRequired = false
    private(set) var containsField = false
    private(set) var touchesField = false
    private var visited = 0
    private let screen: CGRect
    private let visible: CGRect
    private let input: CGRect?
    private let limit: ContinuousClock.Instant

    /// Some input views expose only ordinary containers in an auxiliary
    /// window. Check for these before OCR, even on the first observation.
    /// A docked sheet in the editor's own window is not evidence of a panel.
    static func panelIssue(in app: XCUIApplication) -> PilotKeyboardIssue? {
        guard app.windows.count > 1 else { return nil }
        guard let root = try? app.snapshot() else { return .inspection }
        let screen = root.frame
        var hasEditor = false, hasPanel = false
        var visited = 0
        for window in root.children where window.elementType == .window {
            var editor = false, panel = false
            var stack: [any XCUIElementSnapshot] = [window]
            while let item = stack.popLast() {
                visited += 1
                guard visited <= 1800 else { return .inspection }
                switch item.elementType {
                case .textField, .textView, .searchField, .secureTextField:
                    if item.frame.intersects(screen) { editor = true }
                case .keyboard, .key:
                    if item.frame.intersects(screen) && !item.frame.isEmpty { return .uncovered }
                default:
                    if item.elementType == .other || item.elementType == .window {
                        panel = panel || PilotKeyboard.docked(item.frame, in: screen)
                    }
                    stack.append(contentsOf: item.children)
                }
                if (hasEditor && panel) || (hasPanel && editor) { return .panel }
                if editor && panel { break }
            }
            hasEditor = hasEditor || editor
            hasPanel = hasPanel || panel
        }
        return nil
    }

    init(_ app: XCUIApplication, image: PilotFrame, from: PilotPoint? = nil, through: PilotPoint? = nil) {
        let clock = ContinuousClock.now
        let window = app.frame
        screen = window
        let top = PilotFrame.topMask * window.height
        visible = CGRect(x: 0, y: top, width: window.width, height: image.visibleBottom * window.height - top)
        if let start = from {
            let end = through ?? start
            input = CGRect(x: CGFloat(min(start.x, end.x)) * window.width / 1000,
                           y: CGFloat(min(start.y, end.y)) * window.height / 1000,
                           width: CGFloat(abs(start.x - end.x)) * window.width / 1000,
                           height: CGFloat(abs(start.y - end.y)) * window.height / 1000)
                .insetBy(dx: -2, dy: -2)
        } else { input = nil }
        // snapshot() is a synchronous XCTest call. Ignore late results, and
        // keep the independent Vision scan running during the snapshot.
        limit = clock + .milliseconds(from == nil ? 450 : 700)
        guard window.width > 0, window.height > 0,
              abs(window.width / window.height - image.size.width / image.size.height) < 0.01,
              let root = try? app.snapshot(), .now < limit else { return }
        guard abs(root.frame.width - screen.width) <= 2, abs(root.frame.height - screen.height) <= 2,
              root.frame.origin == .zero else { return }
        reliable = true
        visit(root, inTabBar: false, depth: 0)
        if !reliable || block != nil { samples.removeAll() }
    }

    private mutating func visit(_ node: any XCUIElementSnapshot, inTabBar: Bool, depth: Int) {
        guard reliable, block == nil else { return }
        visited += 1
        guard visited <= 900, depth < 42, .now < limit else { reliable = false; return }
        let type = node.elementType
        switch type {
        case .alert: block = PilotBlock.appAlert; return
        case .secureTextField: block = PilotBlock.secureField; return
        case .keyboard, .key:
            containsField = true
            // A keyboard that appeared after capture must not leak through
            // a mask based on an earlier query. Do not inspect its children.
            if node.frame.intersects(visible) && !node.frame.isEmpty { block = PilotKeyboardIssue.overlap }
            return
        case .textField, .searchField, .textView:
            containsField = true
            if let input, node.frame.contains(CGPoint(x: input.midX, y: input.midY)) {
                touchesField = true
            }
        case .statusBar: return
        default: break
        }
        let tabs = inTabBar || type == .tabBar
        let box = node.frame
        guard !box.isInfinite, !box.isNull, box.minX.isFinite, box.minY.isFinite else { return }
        if !box.isEmpty, !box.intersects(visible) { return }
        if let input, box.intersects(input), box.height < screen.height * 0.5,
           !node.label.isEmpty, ActionReview.requiresOwner(node.label) {
            ownerRequired = true
        }
        if let role = Self.role(type, tab: tabs), node.isEnabled, !box.isEmpty {
            // A tab may extend beneath the home indicator. Use only the
            // visible interior. Other controls must fit fully in the mask.
            let area = box.intersection(visible)
            if !area.isEmpty, (visible.contains(box) || (role == .tab && area.height >= box.height * 0.8)),
               box.height <= screen.height * 0.4 {
                let point = PilotPoint(x: Int((area.midX * 1000 / screen.width).rounded()),
                                       y: Int((area.midY * 1000 / screen.height).rounded()))
                // A field label can reflect its value. Send neither. A generic
                // role still lets a caller point at a verified field.
                let label = role == .field ? "Text field" : node.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if point.visible, PilotElement.allowedLabel(label) {
                    samples.append(.init(role: role, label: label, center: point,
                                         identity: node.identifier.isEmpty ? nil : node.identifier.hashValue))
                }
            }
        }
        // Never enumerate a field's descendants, suggestions or editing text.
        if [.textField, .searchField, .textView].contains(type) { return }
        for child in node.children {
            visit(child, inTabBar: tabs, depth: depth + 1)
            if !reliable || block != nil { break }
        }
    }

    private static func role(_ type: XCUIElement.ElementType, tab: Bool) -> PilotElement.Role? {
        switch type {
        case .button: tab ? .tab : .button
        case .link: .link
        case .switch: .toggle
        case .textField, .searchField, .textView: .field
        default: nil
        }
    }

    /// Never expose the actual field value. Require the original focused
    /// field to remain an ordinary visible edit control after typeText.
    static func value(of field: XCUIElement) -> String? {
        guard field.exists, [.textField, .searchField, .textView].contains(field.elementType),
              field.isEnabled, field.isHittable, let text = field.value as? String,
              text.utf8.count <= 5120, !text.contains("••") else { return nil }
        return text == field.placeholderValue ? "" : text
    }
}
