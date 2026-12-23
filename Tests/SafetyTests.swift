import Foundation
import Testing
@testable import MuseLink

struct SafetyTests {
    private let root = Element(id: 1, parent: nil, bounds: Box(x: 0, y: 0, width: 390, height: 844),
                               role: "Application")

    private func tree(_ controls: [Element] = []) -> Tree {
        Tree(app: DevicePeer.maps, pid: 44, width: 390, height: 844, nodes: [root] + controls)
    }

    private func frame(_ controls: [Element]) throws -> Frame {
        try Safety.frame(Observation(tree: tree(controls), image: Data(), sample: [0], generation: 1, captured: .now))
    }

    @Test func masksCoverPixelsAndExcludeTreeBranches() throws {
        let normal = Element(id: 2, parent: 0, bounds: Box(x: 20, y: 100, width: 320, height: 80),
                             role: "UISearchBarTextField", label: "Search", value: "private", focused: true)
        let keyboard = Element(id: 3, parent: 0, bounds: Box(x: 0, y: 550, width: 390, height: 294),
                               role: "UIKeyboard")
        let accessory = Element(id: 4, parent: 2, bounds: Box(x: 0, y: 490, width: 200, height: 40),
                                role: "UIButton", label: "private")
        let overlay = Element(id: 5, parent: 0, bounds: Box(x: 10, y: 540, width: 200, height: 40),
                              role: "UILabel", label: "private")
        let screen = try frame([normal, keyboard, accessory, overlay])
        #expect(screen.visible == [1])
        let clean = try screen.elements.data().range(of: Data("private".utf8)) == nil
        #expect(clean)
        let render = try Redaction.render(DevicePeer().image, tree: screen.observation.tree)
        #expect(render.jpeg.starts(with: [0xff, 0xd8]))
        let samples = render.sample
        #expect(samples[2 * 96 + 48] < 5)
        #expect(samples[60 * 96 + 48] > 250)
        #expect(samples[145 * 96 + 48] < 5)
        #expect(samples[190 * 96 + 48] < 5)
        let start = Point(x: 80, y: 140), end = Point(x: 80, y: 650)
        #expect(throws: Failure.mask) {
            try Safety.review(.swipe(screen.id, start, end, 250), frame: screen)
        }
        #expect(throws: Failure.mask) { try Safety.review(.point(screen.id, end), frame: screen) }
    }

    @Test func hiddenFocusAndProtectedSurfaces() throws {
        let hidden = Element(id: 2, parent: 0, bounds: Box(x: 10, y: 80, width: 320, height: 120),
                             role: "Container", visible: false)
        let child = Element(id: 3, parent: 1, bounds: Box(x: 15, y: 100, width: 310, height: 60),
                            role: "UITextField", focused: true)
        let screen = try frame([hidden, child])
        #expect(screen.visible.isEmpty)
        #expect(throws: Failure.mask) { try Safety.review(.type(screen.id, "test"), frame: screen) }
        #expect(try Outcome(screen: screen).toolResult()["structuredContent"]["can_type"].bool == false)
        for kind in ["SecureTextField", "UIAlertController", "AuthenticationView", "PasscodeField"] {
            let danger = Element(id: 2, parent: 0, bounds: nil, role: kind)
            #expect(throws: Failure.protectedScreen) { try frame([danger]) }
        }
        var malformed = hidden
        malformed.parent = 1
        #expect(throws: Failure.accessibility) { try frame([malformed]) }
        let invalid = Tree(app: DevicePeer.maps, pid: 43, width: 844, height: 390, nodes: [root])
        #expect(throws: Failure.display) { try Safety.masks(invalid) }
    }

    @Test func pathCrossingMaskWithBothEndsOutside() throws {
        let obstruction = Element(id: 2, parent: 0, bounds: Box(x: 100, y: 260, width: 120, height: 50),
                                  role: "UIKeyboardFloating")
        let screen = try frame([obstruction])
        let a = Point(x: 30, y: 135), b = Point(x: 285, y: 440)
        for (from, to) in [(a, b), (b, a)] {
            #expect(throws: Failure.mask) { try Safety.review(.swipe(screen.id, from, to, 150), frame: screen) }
        }
        #expect(throws: Failure.mask) { try Safety.review(.point(screen.id, Point(x: .nan, y: 220)), frame: screen) }
        #expect(throws: Failure.mask) { try Safety.review(.point(screen.id, Point(x: 388, y: 400)), frame: screen) }
    }

    @Test func frameIdentityAndVisualChanges() throws {
        let view = tree()
        let sampled = [UInt8](repeating: 120, count: 200)
        func observe(_ sample: [UInt8], _ generation: UInt64, _ tree: Tree) -> Observation {
            .init(tree: tree, image: Data(), sample: sample, generation: generation, captured: .now)
        }
        let before = observe(sampled, 1, view)
        try Safety.verify(before, observe(sampled, 1, view))
        #expect(throws: Failure.stale) { try Safety.verify(before, observe(sampled, 2, view)) }
        var moved = view
        moved.nodes[0].identifier = "changed"
        #expect(throws: Failure.stale) { try Safety.verify(before, observe(sampled, 1, moved)) }
        var changed = sampled
        changed.replaceSubrange(50..<53, with: [255, 255, 255])
        #expect(throws: Failure.stale) { try Safety.verify(before, observe(changed, 1, view)) }
    }

    @Test func rejectUnrecognizedControlsEvenWithFamiliarLabels() throws {
        let ordinary = Element(id: 2, parent: 0, bounds: Box(x: 20, y: 200, width: 200, height: 60),
                               role: "UIButton", label: "7")
        let screen = try frame([ordinary])
        #expect(try Safety.review(.tap(screen.id, 1), frame: screen).1 == .unknown)
        for name in ["ＳＥＮＤ", "Post", "返信", "紙飛行機で送る"] { #expect(Safety.classify(name) == .send) }
        for name in ["Remove", "Trash", "すべて削除", "破棄"] { #expect(Safety.classify(name) == .deletion) }
        for name in ["Checkout", "Pay now", "決済", "送金"] { #expect(Safety.classify(name) == .payment) }
    }

    @Test func textAndToolValidation() throws {
        try Safety.validateText("東京駅")
        for invalid in ["", "a\r", "\n", "a\tb", "test\u{2028}", "\0", String(repeating: "x", count: 257)] {
            #expect(throws: Failure.invalidArguments) { try Safety.validateText(invalid) }
        }
        for target in ["com.apple.Preferences", "com.apple.Wallet", "app://data", "/tmp/app", "invalid"] {
            #expect(!Safety.validApp(target))
        }
        #expect(throws: Failure.invalidArguments) { try Tool.wait.command(["milliseconds": 10001]) }
        #expect(throws: Failure.invalidArguments) { try Tool.tap.command(["x": 1, "y": 2]) }
        #expect(throws: Failure.invalidArguments) { try Tool.type.command(["frame": "fake", "text": "a"]) }
        #expect(throws: Failure.invalidArguments) {
            try Tool.launch.command(["app": "com.apple.Maps", "arguments": ["--flag"]])
        }
        let nested = String(repeating: "[", count: 41) + String(repeating: "]", count: 41)
        #expect(throws: Failure.invalidRequest) { try JSON.parse(Data(nested.utf8)) }
    }
}
