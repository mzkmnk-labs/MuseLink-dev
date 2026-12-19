import Foundation

extension PilotTests {
    static func screenContracts() throws {
        screenCommands()
        elementMap()
        labelLookup()
        ownerReview()
        readbackAndBudget()
        try screenPayloads()
    }

    private static func screenCommands() {
        func tap(_ args: [String: Any]) -> PilotCommand? { PilotCommand.parse("phone.tap", args) }
        expectEqual(tap(["frame": frame, "element": 1]), .element(frame, 1))
        expectEqual(tap(["frame": frame, "element": "1000000"]), .element(frame, 1_000_000))
        for bad: Any in [true, 0, -1, 1_000_001, 1.2, "01", "+1", "1.0", NSNull(), []] {
            expectEqual(tap(["frame": frame, "element": bad]), nil)
        }
        for bad: [String: Any] in [
            ["element": 1], ["frame": "short", "element": 1], ["frame": frame],
            ["frame": frame, "element": 1, "x": 200], ["frame": frame, "element": 1, "y": 300],
            ["frame": frame, "element": 1, "x": 200, "y": 300], ["frame": frame, "label": "Next"]
        ] { expectEqual(tap(bad), nil) }

        func path(_ labels: Any) -> PilotCommand? {
            PilotCommand.parse("phone.path", ["frame": frame, "labels": labels])
        }
        guard case .path(let key, let route) = path("  First → 次へ  ") else { expect(false); return }
        expectEqual(key, frame)
        expectEqual(route.labels, ["First", "次へ"])
        let longest = String(repeating: "あ", count: 40)
        let twenty = (1...20).map { "Page \($0)" }.joined(separator: "→")
        expect(path(longest) != nil && path(twenty) != nil)
        for bad: Any in ["", " ", "→Foo", "Foo→", "Foo→  →Bar", "Foo\nBar", "A\u{202e}B", "a@b",
                         "x://y", "••", "123 456", longest + "a", twenty + "→End", ["Next"],
                         String(repeating: " ", count: 2500) + "A"] {
            expectEqual(path(bad), nil)
        }
        expectEqual(PilotCommand.parse("phone.path", ["labels": "Next"]), nil)
        expectEqual(PilotCommand.parse("phone.path", ["frame": frame, "labels": "Next", "extra": "x"]), nil)

        // The Runner only spends a resolved gesture, once, against its own current frame.
        var grant = PilotGrant()
        let current = grant.observe(now: 1)!
        for request: PilotCommand in [.element(current, 1), .path(current, route), .ownerRequired] {
            expect(!grant.accepts(request, now: 2))
        }
        expect(grant.spend(current, .tap(spot), now: 2))
        expect(!grant.spend(current, .tap(spot), now: 3))
        expectEqual(grant.inputs, 1)
    }

    private static func elementMap() {
        var index = PilotElementIndex()
        let other = PilotPoint(x: 200, y: 300)
        func sample(_ title: String, _ point: PilotPoint, _ identity: Int? = nil) -> PilotElementIndex.Sample {
            .init(role: .button, label: title, center: point, identity: identity)
        }
        let first = [sample("Next", spot, 91), sample("Back", other), sample("Help", .init(x: 420, y: 220))]
        let old = index.elements(first, app: "A")
        expectEqual(old.count, 3)
        guard old.count == 3 else { return }
        let reset = PilotDelta(current: old, previous: nil)
        expect(reset.reset && reset.changes == old && reset.removed.isEmpty)
        let now = index.elements([sample("Next", .init(x: 550, y: 340), 91), first[1]], app: "A")
        expectEqual(now.map(\.id), [old[0].id, old[1].id])
        let delta = PilotDelta(current: now, previous: old)
        expect(!delta.reset)
        expectEqual(delta.changes, Array(now.prefix(1)))
        expectEqual(delta.removed, [old[2].id])
        expectEqual(index.elements([sample("Done", other, 91)], app: "A").first?.id, old[0].id)
        expectEqual(index.elements([sample(" ＢＡＣＫ ", spot)], app: "A").first?.id, old[1].id)
        let second = index.elements(first, app: "B")
        expectEqual(second.count, first.count)
        expect(Set(second.map(\.id)).isDisjoint(with: old.map(\.id)))
        expectEqual(index.elements(first, app: "A"), old)
        expect(index.elements([first[1], sample("BACK", spot)], app: "A").isEmpty)
        expect(index.elements([first[0], sample("Other", other, 91)], app: "A").isEmpty)

        // A clock tick can regenerate tab identifiers. Rechecking a tap
        // still needs a unique name, the same role and an unchanged center.
        func tab(_ name: String, _ point: PilotPoint, _ identity: Int?) -> PilotElementIndex.Sample {
            .init(role: .tab, label: name, center: point, identity: identity)
        }
        let stopwatch = index.elements([tab("ストップウォッチ", spot, 101)], app: "A")
        expectEqual(stopwatch.count, 1)
        expectEqual(index.elements([tab("ストップウォッチ", spot, 202)], app: "A"), stopwatch)
        expectEqual(index.elements([tab("ストップウォッチ", spot, nil)], app: "A"), stopwatch)
        let moved = index.elements([tab("ストップウォッチ", other, 303)], app: "A")
        expectEqual(moved.first?.id, stopwatch.first?.id)
        expect(moved != stopwatch)
        expect(index.elements([tab("タイマー", spot, 101)], app: "A").first?.id != stopwatch.first?.id)
        expect(index.elements([tab("ストップウォッチ", spot, 101)], app: "B").first?.id != stopwatch.first?.id)
        expect(index.elements([tab("Timer", spot, 404), tab("ＴＩＭＥＲ", other, 505)], app: "A").isEmpty)

        for point in [PilotPoint(x: 21, y: 500), .init(x: 500, y: 79), .init(x: 500, y: 964)] {
            expect(index.elements([sample("Hidden", point)], app: "A").isEmpty)
            expect(!PilotElement.allowed([.init(id: 1, role: .button, label: "Hidden", center: point)]))
        }
        expect(index.elements([sample("••", spot), sample("123456", spot)], app: "A").isEmpty)
        let page = index.elements((1...33).map { sample("Row \($0)", spot) }, app: "A")
        expectEqual(page.count, 32)
        expect(PilotElement.allowed(page))
        expect(!PilotElement.allowed(old + old))
        expect(!PilotElement.allowed(page + old))
    }

    private static func labelLookup() {
        let far = PilotPoint(x: 200, y: 443)
        let one = PilotElement(id: 1, role: .button, label: "Next", center: spot)
        let two = PilotElement(id: 2, role: .button, label: "NEXT", center: far)
        let hint = PilotWord(label: "Next", center: spot)
        let duplicate = PilotWord(label: "next", center: far)
        let below = PilotWord(label: "Next", center: .init(x: spot.x, y: 820))
        func view(_ elements: [PilotElement], _ words: [PilotWord]) -> PilotObservation {
            .init(frame: frame, jpeg: Data([1]), words: words, remaining: nil, changed: nil,
                  details: .init(elements: elements))
        }
        expectEqual(view([one], [hint]).locate(" ＮＥＸＴ ").element, one)
        expectEqual(view([], [hint]).locate("next").point, spot)
        expectEqual(view([one], []).locate("Nex").failure, .missing)
        var duplicateView = view([], [hint])
        duplicateView.details?.excludeDuplicates(in: [
            .init(role: .button, label: "Next", center: spot, identity: nil),
            .init(role: .button, label: "ＮＥＸＴ", center: far, identity: nil)
        ])
        expectEqual(duplicateView.locate("Next").failure, .ambiguous)
        expect(duplicateView.locate("next").point == nil)
        let many = (1...33).flatMap { value -> [PilotElementIndex.Sample] in
            let item = PilotElementIndex.Sample(role: .button, label: "More \(value)", center: spot, identity: nil)
            return [item, item]
        }
        duplicateView.details?.excludeDuplicates(in: many)
        expectEqual(duplicateView.locate("Next").failure, .ambiguous)
        expect(duplicateView.details?.ambiguous.isEmpty == true)
        let masked = PilotWord(label: "Next", center: .init(x: 500, y: 964))
        expectEqual(view([], [masked]).locate("Next").failure, .missing)
        for screen in [view([one, two], [hint]), view([one], [hint, duplicate]),
                       view([one], [duplicate]), view([one], [below])] {
            let match = screen.locate("Next")
            expectEqual(match.failure, .ambiguous)
            expect(match.point == nil && match.element == nil)
        }
    }

    private static func ownerReview() {
        for label in ["ＰＡＹ now", "Apple Pay", "De\u{200b}lete", "Move to Trash", "Transfer funds",
                      "支払い", "注文を確定", "送金", "削除する", "ゴミ箱", "暗証番号"] {
            expect(ActionReview.requiresOwner(label), label)
        }
        for label in ["Display", "Playback", "Next", "次へ", "タイマー"] {
            expect(!ActionReview.requiresOwner(label), label)
        }
        for app in ["Wallet", "Apple Wallet", " ウォレット ", "COM.APPLE.Passbook",
                    "com.apple.passbook.ui", "com.apple.wallet"] {
            expect(ActionReview.wallet(app))
            expectEqual(PilotDestination.resolve(app), nil)
            expectEqual(PilotCommand.parse("phone.open", ["app": app], roaming: true), .ownerRequired)
        }
        expect(!ActionReview.wallet("com.example.Maps"))
        for label in ["Send message", "Allow", "送信", "保存", "変更を確定"] {
            expect(ActionReview.singleStepOnly(label))
        }
        for label in ["Second", "タイマー", "Next page"] {
            expect(!ActionReview.singleStepOnly(label))
        }
        let warning = PilotWord(label: "削除", center: spot)
        let start = PilotPoint(x: spot.x, y: 200), end = PilotPoint(x: spot.x, y: 800)
        expect(ActionReview.closeToSensitiveText([warning], from: spot, to: spot))
        expect(ActionReview.closeToSensitiveText([warning], from: end, to: start))
        expect(!ActionReview.closeToSensitiveText([warning], from: start, to: start))
    }

    private static func readbackAndBudget() {
        expectEqual(PilotReadback.compare(before: "A", after: "AB", input: "B"), .matched)
        expectEqual(PilotReadback.compare(before: "Old", after: "New", input: "New"), .matched)
        expectEqual(PilotReadback.compare(before: "AxxC", after: "AあC", input: "あ"), .matched)
        expectEqual(PilotReadback.compare(before: "A", after: "A", input: "A"), .different)
        expectEqual(PilotReadback.compare(before: "A", after: "XBY", input: "B"), .different)
        expectEqual(PilotReadback.compare(before: nil, after: "B", input: "B"), .unavailable)
        expectEqual(PilotReadback.compare(before: "A", after: nil, input: "B"), .unavailable)
        let large = String(repeating: "あ", count: 1800)
        expectEqual(PilotReadback.compare(before: large, after: "B", input: "B"), .unavailable)
        expectEqual(PilotReadback.compare(before: "", after: large, input: "B"), .unavailable)

        expectEqual(PilotBudget.remaining(session: 90, graceSpent: nil, estimate: 2), 90)
        expectEqual(PilotBudget.remaining(session: 5, graceSpent: 1, estimate: 20), 5)
        expectEqual(PilotBudget.remaining(session: 90, graceSpent: 1, estimate: 8), 8)
        expectEqual(PilotBudget.remaining(session: 90, graceSpent: 22, estimate: 20), 4)
        expectEqual(PilotBudget.remaining(session: 90, graceSpent: 27, estimate: 20), 0)
        expect(PilotBudget.canBegin(4))
        for time: Double in [0, 3.5, .nan, .infinity] { expect(!PilotBudget.canBegin(time)) }
        expectEqual(PilotBudget.inputWindow(remaining: 12, frameAge: 0), 8)
        expectEqual(PilotBudget.inputWindow(remaining: 180, frameAge: 5), 32)
        expectEqual(PilotBudget.inputWindow(remaining: 4.49, frameAge: 0), 0)
        expectEqual(PilotBudget.inputWindow(remaining: 4.5, frameAge: 0), 1)
        for age: Double in [-1, 37, 50, .nan, .infinity] {
            expectEqual(PilotBudget.inputWindow(remaining: 180, frameAge: age), 0)
        }
        for time: Double in [0, 3.5, .nan, .infinity] {
            expectEqual(PilotBudget.inputWindow(remaining: time, frameAge: 0), 0)
        }
    }

    private static func screenPayloads() throws {
        var index = PilotElementIndex()
        let items = index.elements([.init(role: .field, label: "Text field", center: spot, identity: 987654321)], app: "A")
        let typed = PilotReadback.compare(before: "Original", after: "OriginalInput", input: "Input")
        let details = PilotDetails(elements: items, typed: typed, fieldIssue: .ambiguous, reduced: true, allowHints: true)
        let data = try JSONEncoder().encode(details)
        expectEqual(try? JSONDecoder().decode(PilotDetails.self, from: data), details)
        let hints = ["Unshared", "••••", "123456", "a@b"].map { PilotWord(label: $0, center: spot) }
        var image = PilotObservation(frame: frame, jpeg: Data([1]), words: hints, remaining: nil,
                                     changed: true, details: details, delta: PilotDelta(current: items, previous: nil),
                                     path: .init(completed: 2, reason: .complete), secondsLeft: 12, inputWindow: 8)
        func payload() -> [String: Any] {
            PilotReply.image(image).message(id: "test")["payload"] as? [String: Any] ?? [:]
        }
        let result = payload()
        for key in ["fieldIssue", "reduced", "ambiguous"] { expect(result[key] == nil) }
        let element = (result["elements"] as? [[String: Any]])?.first ?? [:]
        expectEqual(Set(element.keys), ["id", "role", "label", "x", "y"])
        expectEqual(element["id"] as? Int, items.first?.id)
        expectEqual(result["elements_reset"] as? Bool, true)
        expectEqual(result["input_verification"] as? String, "matched")
        expectEqual(result["remaining_seconds"] as? Int, 12)
        expectEqual(result["input_window_seconds"] as? Int, 8)
        expectEqual((result["texts"] as? [Any])?.count, 0)
        for encoded in [data, try JSONSerialization.data(withJSONObject: result)] {
            let text = String(decoding: encoded, as: UTF8.self)
            for hidden in ["987654321", "identity", "value", "Original", "Input", "Unshared"] {
                expect(!text.contains(hidden), hidden)
            }
        }

        // A path that stops before the first gesture must not report the previous input.
        image.refreshed = true
        image.beginPath()
        expect(image.path == nil && !image.refreshed && image.changed == nil)
        expectEqual(image.details?.allowHints, false)
        expectEqual(image.details?.elements, items)
        image.path = .init(completed: 0, reason: .missing)
        image.delta = PilotDelta(current: items, previous: items)
        let stopped = payload()
        expectEqual(stopped["input_performed"] as? Bool, false)
        for key in ["reason", "input_verification", "screen_changed"] { expect(stopped[key] == nil, key) }
        let path = stopped["path"] as? [String: Any]
        expectEqual(path?["completed"] as? Int, 0)
        expectEqual(path?["status"] as? String, "missing")
        expectEqual(stopped["elements_reset"] as? Bool, false)
        expectEqual((stopped["elements"] as? [Any])?.count, 0)

        // OCR may replace a missing map only after an explicit, safe opt-in.
        image.delta = PilotDelta(current: [], previous: items)
        image.details = .init(allowHints: true)
        let fallback = payload()
        expectEqual(fallback["removed_elements"] as? [Int], items.map(\.id))
        let visible = fallback["texts"] as? [[String: Any]]
        expectEqual(visible?.compactMap { $0["text"] as? String }, ["Unshared"])
        image.beginPath()
        expectEqual((payload()["texts"] as? [Any])?.count, 0)
        image.details = .init(allowHints: true)
        image.canType = true
        expectEqual((payload()["texts"] as? [Any])?.count, 0)
        image.canType = false
        image.refreshed = true
        expectEqual((payload()["texts"] as? [Any])?.count, 0)
        image.refreshed = false
        for blocked: PilotDetails? in [nil, .init(), .init(typed: .unavailable, allowHints: true),
                                      .init(elements: items, allowHints: true)] {
            image.details = blocked
            expectEqual((payload()["texts"] as? [Any])?.count, 0)
        }

        image.canType = false
        image.details = .init(typing: .waiting)
        expectEqual(payload()["typing_status"] as? String, "refresh_once")
        expect((payload()["next"] as? String)?.contains("phone.screen once") == true)
        image.refreshed = true
        expect(payload()["typing_status"] == nil && payload()["next"] == nil)
        image.canType = true
        image.details = .init(typing: .ready)
        expectEqual(payload()["typing_status"] as? String, "ready")
        expectEqual(payload()["input_performed"] as? Bool, false)
        expectEqual(payload()["reason"] as? String, "screen_changed_before_input")
        expect((payload()["next"] as? String)?.contains("Do not retap") == true)
        image.canType = false
        image.beginPath()
        expect(payload()["typing_status"] == nil && payload()["next"] == nil)
        for reason: PilotTyping in [.noKeyboard, .unavailable] {
            image.details = .init(typing: reason)
            expect((payload()["next"] as? String)?.contains("Do not type or retap") == true)
        }
        for failure: PilotReply.InputFailure in [.screen, .field, .stale, .timeout, .unknown, .stopped] {
            let reply = PilotReply.interrupted(failure).message(id: "terminal")
            expectEqual(reply["ok"] as? Bool, false)
            expect(reply["payload"] == nil)
            expect((reply["error"] as? String)?.contains("Do not retry") == true)
        }
        let denied = PilotReply.ownerRequired.message(id: "stop")
        expectEqual(denied["ok"] as? Bool, false)
        expect(denied["payload"] == nil)
        let expired = PilotReply.timeLimit.message(id: "end")
        expectEqual(expired["ok"] as? Bool, false)
        expect(expired["payload"] == nil)
        expect((expired["error"] as? String)?.contains("Too little time") == true)
        for guide in [PilotControl.guide, PilotControl.roamingGuide] {
            expect(guide.contains("input_window_seconds") && guide.contains("phone.path"))
            expect((1...4096).contains(guide.utf8.count))
        }
        for term in ["input_pending", "refresh_once", "phone.screen", "can_type", "input_verification"] {
            expect(PilotControl.roamingGuide.contains(term))
        }
    }
}
