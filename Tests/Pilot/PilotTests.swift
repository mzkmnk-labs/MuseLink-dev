import Foundation
#if canImport(UIKit)
import UIKit
#endif

@main enum PilotTests {
    static let frame = "37fa5a21de84"
    static let spot = PilotPoint(x: 650, y: 443)

    static func main() async throws {
        validate()
        let hostID = "org.example.control"
        let runnerID = hostID + ".pilot.xctrunner"
        let pluginID = hostID + ".pilot"
        expectEqual(PilotTarget.checkedHost(hostID, runner: runnerID, plugin: pluginID), hostID)
        expect(PilotTarget.checkedHost(nil, runner: runnerID, plugin: pluginID) == nil)
        expect(PilotTarget.checkedHost(hostID, runner: "other", plugin: pluginID) == nil)
        expect(PilotTarget.checkedHost(hostID, runner: runnerID, plugin: "other") == nil)
        try screenContracts()
        try await pendingResult()
        progress()
        #if os(macOS)
        systemProgressSubtitles()
        #endif
        swipes()
        sessions()
        requestLifecycle()
        progressStops()
        multiApp()
        try envelopes()
        try await pair()
        #if canImport(UIKit)
        keyboardLayout()
        try await bitmaps()
        denseImage()
        #endif
        finish("Screen-directed gestures, session isolation and loopback")
    }

    @MainActor static func pendingResult() async throws {
        var count = 0
        let gate = AsyncStream<Void>.makeStream()
        let pending = PilotPendingAction {
            count += 1
            for await _ in gate.stream { break }
            return .finished
        }
        for _ in 0..<3 {
            let reply = try await pending.wait(interval: .zero) { true }
            let payload = reply.message(id: "poll")["payload"] as? [String: Any]
            expectEqual(payload?["input_pending"] as? Bool, true)
            expect(payload?["frame"] == nil && payload?["input_performed"] == nil)
        }
        gate.continuation.finish()
        let reply = try await pending.wait { false }
        expectEqual(count, 1)
        if case .finished = reply {} else { expect(false, "Missing completed input") }
        do {
            _ = try await pending.wait { true }
            expect(false, "Consumed a result twice")
        } catch is CancellationError {}
        let cancel = PilotPendingAction { count += 1; return .finished }
        cancel.cancel()
        do {
            _ = try await cancel.wait { true }
            expect(false, "Cancelled input ran")
        } catch is CancellationError {}
        await Task.yield()
        expectEqual(count, 1)
        let lost = PilotPendingAction { throw TapFault.timeout }
        do {
            _ = try await lost.wait { false }
            expect(false, "Lost Runner appeared successful")
        } catch TapFault.timeout {}
    }

    static func progress() {
        let start = ContinuousClock.now
        let date = Date(timeIntervalSince1970: 1000)
        var window = PilotProgress(started: start, startDate: date)
        let end = start + .seconds(PilotGrant.lifetime)
        var reporter = PilotProgress.Reporter()
        expectEqual(reporter.report(window, at: start - .milliseconds(1)), nil)
        expectEqual(reporter.report(window, at: start)?.remaining, 180)
        expectEqual(reporter.report(window, at: start), nil)
        window.update(.waiting, deadline: end)
        expectEqual(reporter.report(window, at: start)?.status, .waiting)
        expectEqual(reporter.report(window, at: start + .seconds(10))?.logSample, true)
        expectEqual(reporter.report(window, at: start + .seconds(9)), nil)
        window.update(.working, deadline: end + .seconds(30))
        expectEqual(reporter.report(window, at: start + .seconds(10))?.logSample, false)
        expectEqual(reporter.report(window, at: end - .seconds(1))?.remaining, 1)
        expectEqual(reporter.report(window, at: end)?.status, .outOfTime)
        expectEqual(reporter.report(window, at: end + .seconds(1)), nil)
        expectEqual(window.window, date...date.addingTimeInterval(180))

        // Synthetic waits for a slow owner response followed by a fast app switch.
        for (grant, open, expiry) in [(1000, 29250, 32500), (1500, 37250, 40000)] {
            var clock = PilotProgress(started: start)
            var reports = PilotProgress.Reporter()
            var previous = 0
            var samples = 0
            for ms in (Array(stride(from: grant, to: expiry, by: 5000)) + [open]).sorted() {
                let waiting = ms < open
                clock.update(waiting ? .waiting : .working, deadline: end)
                guard let report = reports.report(clock, at: start + .milliseconds(ms)) else {
                    expect(false, "missing progress at \(ms)ms")
                    continue
                }
                expect(ms - previous <= 5000)
                expectEqual(report.elapsed, Int64(ms / 1000))
                expectEqual(report.remaining, Int64((180000 - ms) / 1000))
                expectEqual(report.status, waiting ? .waiting : .working)
                if report.logSample { samples += 1 }
                previous = ms
            }
            expect(samples >= 3)
            expect(expiry - previous <= 5000)
        }
    }

    #if os(macOS)
    // The standalone Mac test runs at the repository root, outside an app bundle.
    static func systemProgressSubtitles() {
        let root = FileManager.default.currentDirectoryPath
        guard let ja = Bundle(path: root + "/Resources/ja.lproj"),
              let en = Bundle(path: root + "/Resources/en.lproj"),
              let tokyo = TimeZone(identifier: "Asia/Tokyo"),
              let utc = TimeZone(secondsFromGMT: 0) else { expect(false); return }
        let start = ContinuousClock.now
        let date = Date(timeIntervalSince1970: 42015) // 11:40:15 UTC
        var progress = PilotProgress(started: start, startDate: date)
        let limit = progress.deadline
        let japanese = Locale(identifier: "ja_JP@hours=h23")
        let english = Locale(identifier: "en_US@hours=h12")
        func subtitle(_ status: SessionStatus) -> String {
            progress.systemSubtitle(for: status, locale: japanese, timeZone: tokyo, bundle: ja)
        }
        expectEqual(subtitle(.working), "最長 20:43:15 まで")
        let clock12 = progress.systemSubtitle(for: .working, locale: english, timeZone: tokyo, bundle: en)
        expectEqual(clock12.split(whereSeparator: \.isWhitespace).joined(separator: " "), "Ends by 8:43:15 PM")
        expectEqual(progress.systemSubtitle(for: .waiting, locale: Locale(identifier: "en_US@hours=h23"),
                                            timeZone: utc, bundle: en), "Ends by 11:43:15")

        var reporter = PilotProgress.Reporter()
        for seconds in [40, 45] {
            let now = start + .seconds(seconds)
            guard let report = reporter.report(progress, at: now) else { expect(false); return }
            expectEqual(report.remaining, Int64(180 - seconds))
            expectEqual(subtitle(report.status), "最長 20:43:15 まで")
        }
        let shorter = start + .seconds(66)
        progress.update(.waiting, deadline: shorter, at: start + .seconds(46))
        expectEqual(subtitle(.waiting), "最長 20:41:21 まで")
        progress.update(.working, deadline: limit, at: start + .seconds(50))
        expectEqual(subtitle(.working), "最長 20:41:21 まで")
        expectEqual(subtitle(progress.status(at: shorter)), "操作を終了しました")
    }
    #endif

    static func validate() {
        let tap = PilotCommand.act(frame, .tap(spot))
        expectEqual(PilotCommand.parse("phone.screen", nil), .screen)
        expectEqual(PilotCommand.parse("phone.screen", [:]), .screen)
        expectEqual(PilotCommand.parse("phone.screen", NSNull()), .screen)
        for bad: Any in [[], "{}", false, 0] { expectEqual(PilotCommand.parse("phone.screen", bad), nil) }
        expectEqual(PilotCommand.parse("phone.tap", NSNull()), nil)
        expectEqual(PilotCommand.parse("phone.screen", ["app": "other"]), nil)
        expectEqual(PilotCommand.parse("phone.screen", ["fromMuse": true]), nil)
        expectEqual(PilotCommand.parse("phone.captureFromMuse", nil), nil)
        expect(PilotControl.guide.contains("スマホ操作して"))
        expect(!PilotTarget.allCases.contains { $0.rawValue == PilotTarget.museIdentifier })
        expectEqual(PilotCommand.parse("phone.tap", ["x": 650, "y": 443, "frame": frame] as [String: Any]), tap)
        expectEqual(PilotCommand.parse("phone.tap", ["x": 650.0, "y": 443.0, "frame": frame] as [String: Any]), tap)
        expectEqual(PilotCommand.parse("phone.tap", ["x": "650", "y": "443", "frame": frame]), tap)
        expectEqual(PilotCommand.parse("phone.swipe", ["direction": "up", "frame": frame]), .act(frame, .swipeUp))
        expectEqual(PilotCommand.parse("phone.swipe", ["direction": "down", "frame": frame]), .act(frame, .swipeDown))
        expectEqual(PilotCommand.parse("phone.finish", ["frame": frame]), .finish(frame))
        for outcome in [PilotCommand.Outcome.complete, .uncertain, .declined, .needsConfirmation] {
            expectEqual(PilotCommand.parse("phone.finish", ["frame": frame, "outcome": outcome.rawValue]),
                        .finish(frame, outcome))
            expectEqual(PilotCommand.parse("phone.finish", ["outcome": outcome.rawValue]),
                        outcome.beforeScreen ? .finish(nil, outcome) : nil)
        }
        expectEqual(PilotCommand.parse("phone.finish", nil), nil)
        expectEqual(PilotCommand.parse("phone.finish", ["outcome": "declined", "reason": "private"]), nil)
        expectEqual(PilotCommand.parse("phone.finish", ["frame": frame, "outcome": "free text"]), nil)
        expectEqual(PilotCommand.parse("phone.finish", ["frame": frame, "outcome": "complete", "extra": "x"]), nil)
        for x: Any in [true, false, "01", "+70", "2e2", 91.5, Double.nan, Double.infinity, NSNull(), 0, 21, 979, 1001, "", [], "700\n"] {
            expectEqual(PilotCommand.parse("phone.tap", ["frame": frame, "x": x, "y": 100]), nil)
        }
        for y in [0, 79, 964, Int.max] {
            expectEqual(PilotCommand.parse("phone.tap", ["x": 650, "y": y, "frame": frame] as [String: Any]), nil)
        }
        for y in [936, 955, 963] {
            let caption = PilotPoint(x: 650, y: y)
            expect(!caption.safe && caption.lowerControl)
            let motion = PilotMotion.tap(caption)
            expectEqual(motion.path?.start, PilotPoint(x: 650, y: 935))
            expect(motion.path?.start.safe == true && motion.path?.end.safe == true)
            expectEqual(PilotCommand.parse("phone.tap", ["x": 650, "y": y, "frame": frame] as [String: Any]),
                        .act(frame, motion))
        }
        for id in ["", frame + "0", "AAAAAAAAAAAA", "27f098q4abab", "７3456789abcf"] {
            expectEqual(PilotCommand.parse("phone.finish", ["frame": id]), nil)
        }
        expectEqual(PilotCommand.parse("phone.finish", ["x": "1", "frame": frame]), nil)
        expectEqual(PilotCommand.parse("phone.tap", ["frame": frame, "x": "100", "y": "100", "app": "other"]), nil)
        for tool in ["phone.type", "phone.home", "phone.open", "phone.execute", "phone.request"] {
            expectEqual(PilotCommand.parse(tool, ["frame": frame]), nil)
        }
        let words = [PilotWord(label: "test", center: spot), PilotWord(label: "top", center: .init(x: 9, y: 4))]
        let result = PilotReply.image(.init(frame: frame, jpeg: Data(repeating: 23, count: 120 * 1024),
                                            words: words, remaining: 3, changed: false, details: .init(allowHints: true)))
        let body = result.message(id: "1")
        let payload = body["payload"] as? [String: Any]
        expect((try? JSONSerialization.data(withJSONObject: body).count) ?? Int.max < 256 * 1024)
        expectEqual(payload?["screen_changed"] as? Bool, false)
        expectEqual(payload?["input_performed"] as? Bool, true)
        let corrected = PilotReply.image(.init(frame: frame, jpeg: Data([1]), words: words,
                                              remaining: 6, changed: nil, refreshed: true))
        let fresh = corrected.message(id: "refresh")["payload"] as? [String: Any]
        expectEqual(fresh?["input_performed"] as? Bool, false)
        expectEqual(fresh?["reason"] as? String, "screen_changed_before_input")
        expect(fresh?["screen_changed"] == nil)
        expectEqual((fresh?["texts"] as? [Any])?.count, 0)
        expectEqual((payload?["texts"] as? [Any])?.count, 1)
        expectEqual(payload?["format"] as? String, "jpeg-base64")
        expectEqual(payload?["frame"] as? String, frame)
        expectEqual(PilotReply.refused.message(id: "1")["ok"] as? Bool, false)
        let big = PilotObservation(frame: frame, jpeg: Data(repeating: 8, count: 120 * 1024 + 1),
                                    words: [], remaining: 1, changed: nil)
        expect(PilotReply.image(big).message(id: "1")["payload"] == nil)
        expectEqual(PilotReply.finished.message(id: "1")["ok"] as? Bool, true)
    }

    static func swipes() {
        func parse(_ values: [String: Any]) -> PilotCommand? {
            let args = ["frame": frame, "direction": "left"] as [String: Any]
            return PilotCommand.parse("phone.swipe", args.merging(values) { _, v in v })
        }
        expectEqual(parse([:]), .act(frame, .swipe(from: .init(x: 730, y: 515), to: .init(x: 270, y: 515))))
        for (name, x, y) in [("up", 0, -1), ("down", 0, 1), ("left", -1, 0), ("right", 1, 0)] {
            for length in [100, 219, 500] {
                let result = parse(["direction": name, "center_x": 500, "center_y": "500", "distance": length])
                guard case .act(_, let motion) = result else { expect(false); continue }
                expect(motion.valid)
                guard let path = motion.path else { expect(false); continue }
                expectEqual(path.end.x - path.start.x, x * length)
                expectEqual(path.end.y - path.start.y, y * length)
            }
        }
        for bad: Any in [0, 99, 501, -100, Int.max, Int.min, true, 220.2, "200px", "0100", NSNull(), []] {
            expectEqual(parse(["distance": bad]), nil)
        }
        for bad: [String: Any] in [
            ["center_x": 300], ["center_y": 410], ["center_x": Int.max, "center_y": 400],
            ["center_x": 260, "center_y": 420], ["center_x": 500, "center_y": 860],
            ["direction": "down", "center_x": 350, "center_y": 710],
            ["direction": "diagonal"], ["direction": "UP"], ["duration": 20], ["frame": "stale"]
        ] { expectEqual(parse(bad), nil) }

        var grant = PilotGrant()
        let key = grant.observe(now: 1)!
        let center = PilotPoint(x: 500, y: 500)
        for endpoint in [center, .init(x: 550, y: 500), .init(x: 400, y: 400),
                         .init(x: 125, y: 500), .init(x: Int.max, y: Int.min)] {
            expect(!grant.spend(key, .swipe(from: center, to: endpoint), now: 2))
        }
        expect(!grant.spend(key, .swipe(from: .init(x: 150, y: 515), to: .init(x: 850, y: 515)), now: 2))
        let swipe = PilotMotion.directed("right")!
        expect(grant.spend(key, swipe, now: 3))
        expect(!grant.spend(key, swipe, now: 4))
        expectEqual(grant.inputs, 1)
    }

    static func sessions() {
        var grant = PilotGrant()
        expect(grant.accepts(.finish(nil, .declined), now: 1))
        expect(grant.accepts(.finish(nil, .needsConfirmation), now: 1))
        expect(!grant.accepts(.finish(nil, .complete), now: 1))
        expect(!grant.accepts(.finish(nil), now: 1))
        expect(!grant.accepts(.act(frame, .tap(spot)), now: 1))
        expect(!grant.accepts(.finish(frame), now: 1))
        let first = grant.observe(now: 5)!
        expect(!grant.accepts(.finish(nil, .declined), now: 5))
        expect(grant.accepts(.finish(first, .declined), now: 5))
        expect(grant.accepts(.act(first, .swipeUp), now: 44))
        expect(!grant.accepts(.act(first, .swipeUp), now: 46))
        expect(!grant.accepts(.act(first, .swipeUp), now: 4))
        for n in 0..<320 {
            let id = grant.observe(now: 80)!
            expect(!grant.spend(first, .tap(spot), now: 81))
            expect(grant.spend(id, .tap(spot), now: 81))
            expect(!grant.spend(id, .tap(spot), now: 81))
            expectEqual(grant.inputs, n + 1)
        }
        let end = grant.observe(now: 99)!
        expect(grant.accepts(.finish(end), now: 99))
        expect(grant.spend(end, .swipeUp, now: 99))
        grant.stop()
        expect(!grant.accepts(.screen, now: 100))
        expect(!grant.accepts(.finish(end), now: 100))
        expectEqual(grant.observe(now: 100), nil)
        var restarted = PilotGrant()
        expect(!restarted.accepts(.finish(end), now: 100))
        let fresh = restarted.observe(now: 100)!
        expect(!restarted.spend(end, .swipeUp, now: 101))
        expect(restarted.accepts(.finish(fresh), now: 101))
        var counter = PilotGrant()
        for n in 1...200 { expect(counter.observe(now: Double(n)) != nil) }
        expect(counter.observe(now: 201) != nil)
        expect(counter.accepts(.screen, now: 201))

        var changing = PilotGrant()
        let original = changing.observe(now: 2)!
        let update = changing.replace(original, .tap(spot), now: 4)!
        expect(update != original)
        expectEqual(changing.inputs, 0)
        expectEqual(changing.frames, 2)
        expect(!changing.spend(original, .tap(spot), now: 5))
        expect(!changing.accepts(.finish(original), now: 5))
        expect(!changing.accepts(.finish(original, .complete), now: 5))
        expectEqual(changing.replace(update, .tap(spot), now: 6), nil)
        let reread = changing.observe(now: 7)!
        expectEqual(changing.replace(reread, .tap(spot), now: 8), nil)
        expect(changing.spend(reread, .tap(spot), now: 8))
        let after = changing.observe(now: 9)!
        expect(changing.replace(after, .tap(spot), now: 10) != nil)
        expectEqual(changing.inputs, 1)
        changing.stop()
        expectEqual(changing.replace(after, .tap(spot), now: 11), nil)

        var remote = GadgetControl(roaming: false)
        let register = remote.registration(node: "fake")
        let params = register["params"] as? [String: Any]
        let list = (params?["commands_v2"] as? [String: Any]) ?? [:]
        expectEqual(Set(list.keys), ["device.guide", "device.health", "phone.tap", "phone.screen", "phone.swipe", "phone.path", "phone.finish"])
        let finish = list["phone.finish"] as? [String: Any]
        expectEqual((finish?["optional"] as? [String: [String: String]])?["outcome"]?["type"], "string")
        let read = ["id": "read", "method": "link.invoke", "command": "phone.screen"]
        func refused(_ event: GadgetControl.Event) {
            guard case .reply(let result) = event else { expect(false); return }
            expectEqual(result["ok"] as? Bool, false)
        }
        refused(remote.accept(read))
        _ = remote.accept(["id": remote.registerID, "ok": true])
        let health = ["id": "ping", "method": "link.invoke", "command": "device.health"]
        if case .reply(let reply) = remote.accept(health) {
            expectEqual(reply["payload"] as? [String: Bool], ["screen_session": true, "can_request": false])
        } else { expect(false) }
        if case .pilot("read", .screen) = remote.accept(read) { expect(true) }
        else { expect(false) }
        refused(remote.accept(read))
        refused(remote.accept(["id": "request", "method": "link.invoke", "command": "phone.request",
                               "params": ["kind": "map", "value": "example"]]))
        refused(remote.accept(["id": "tap", "method": "link.invoke", "command": "phone.tap",
                               "params": ["label": "7"]]))
        refused(remote.accept(["id": "open", "method": "link.invoke", "command": "phone.open",
                               "params": ["app": "maps"]]))
        refused(remote.accept(["id": "type", "method": "link.invoke", "command": "phone.type",
                               "params": ["frame": frame, "text": "test"]]))
    }

    static func multiApp() {
        let maps = "com.apple.Maps"
        func parse(_ name: String, _ args: [String: String]) -> PilotCommand? {
            PilotCommand.parse(name, args, roaming: true)
        }
        expectEqual(parse("phone.open", ["app": "Maps"]), .open(nil, maps))
        expectEqual(parse("phone.open", ["app": "マップ"]), .open(nil, maps))
        expectEqual(parse("phone.open", ["app": "com.apple.maps"]), .open(nil, maps))
        for (name, bundle) in PilotTarget.aliases {
            expectEqual(PilotDestination.resolve(name), bundle)
            expectEqual(PilotDestination.resolve(bundle), bundle)
        }
        expectEqual(parse("phone.open", ["app": maps, "frame": frame]), .open(frame, maps))
        expectEqual(PilotCommand.parse("phone.open", ["app": "maps"]), nil)
        expectEqual(PilotCommand.parse("phone.type", ["frame": frame, "text": "abc"]), nil)
        expectEqual(parse("phone.open", ["app": "maps", "frame": "bad"]), nil)
        expectEqual(parse("phone.open", ["app": "maps", "scheme": "url"]), nil)
        for invalid in ["", "https://example.com", "maps://", "x..y", "My App", "com.apple.springboard",
                        "com.apple.someService", PilotTarget.hostIdentifier, PilotTarget.hostIdentifier + ".pilot.xctrunner",
                        "COM.FACEBOOK.HATCH", "test/../example", "com.bad\nid", "com.runner.xctrunner"] {
            expectEqual(parse("phone.open", ["app": invalid]), nil)
        }
        #if !targetEnvironment(simulator)
        expectEqual(PilotDestination.resolve("Google マップ"), "com.google.Maps")
        expectEqual(PilotDestination.resolve("時計"), "com.apple.mobiletimer")
        expectEqual(parse("phone.open", ["app": "com.example.Editor"]), .open(nil, "com.example.Editor"))
        #endif
        for text in ["日本語。", "Hello, world!", "東京駅 2026", "👩‍💻", String(repeating: "a", count: 256)] {
            expectEqual(parse("phone.type", ["frame": frame, "text": text]), .act(frame, .type(text)))
        }
        for text in ["", "a\nb", "a\rb", "a\tb", "\u{08}", "\u{2028}", "\u{f700}", String(repeating: "あ", count: 257)] {
            expectEqual(parse("phone.type", ["frame": frame, "text": text]), nil)
        }
        expectEqual(parse("phone.type", ["frame": frame, "text": "test", "send": "true"]), nil)
        var grant = PilotGrant()
        expect(!grant.switchApp(frame, to: maps, now: 1))
        expect(grant.switchApp(nil, to: maps, now: 1))
        expect(!grant.switchApp(nil, to: maps, now: 1))
        let old = grant.observe(now: 2)!
        expect(!grant.switchApp(nil, to: maps, now: 3))
        expect(!grant.switchApp(old, to: maps, now: 43))
        expect(grant.switchApp(old, to: maps, now: 4))
        expect(!grant.spend(old, .type("テスト"), now: 4))
        let fresh = grant.observe(now: 5)!
        expect(!grant.switchApp(old, to: maps, now: 6))
        expect(grant.spend(fresh, .type("テスト"), now: 6))
        let reply = PilotReply.image(.init(frame: frame, jpeg: Data([1]), words: [], remaining: nil,
                                           changed: true, app: maps))
        let payload = reply.message(id: "result")["payload"] as? [String: Any]
        expectEqual(payload?["app"] as? String, maps)
        expect(payload?["remaining_inputs"] == nil)
        var remote = GadgetControl(roaming: true)
        _ = remote.accept(["id": remote.registerID, "ok": true])
        for i in 0..<260 {
            let message: [String: Any] = ["id": "req-\(i)", "method": "link.invoke", "command": "phone.open",
                                         "params": ["app": "maps"]]
            if case .pilot(_, .open(nil, _)) = remote.accept(message) {} else { expect(false) }
            if case .reply(let reply) = remote.accept(message) {
                expectEqual(reply["ok"] as? Bool, false)
            } else { expect(false) }
        }
    }

    static func envelopes() throws {
        let sender = TapTicket(), receiver = TapTicket()
        var a = try PilotBox(ticket: sender, peer: receiver.key.publicKey, runner: false)
        var b = try PilotBox(ticket: receiver, peer: sender.key.publicKey, runner: true)
        var c = try PilotBox(ticket: TapTicket(), peer: sender.key.publicKey, runner: true)
        let first = try a.encode(.capture, now: 2)
        let next = try a.encode(.commit, now: 3)
        expect((try? a.decode(first, now: 2)) == nil)
        expect((try? b.decode(next, now: 3)) == nil)
        expect((try? c.decode(first, now: 2)) == nil)
        var tampered = first
        tampered[15] ^= 1
        expect((try? b.decode(tampered, now: 2)) == nil)
        expect((try? b.decode(first, now: 9)) == nil)
        expectEqual(try? b.decode(first, now: 2.1), .capture)
        expect((try? b.decode(first, now: 2.2)) == nil)
        expect((try? b.decode(next, now: 4)) == nil)
        expectEqual(try? b.decode(next, now: 3.2), .commit)
        let other = try b.encode(.ready, now: 4)
        expectEqual(try? a.decode(other, now: 4.1), .ready)
        let handoff = try a.encode(.captureFromMuse, now: 5)
        expectEqual(try? b.decode(handoff, now: 5.1), .captureFromMuse)
        expect((try? b.decode(handoff, now: 5.2)) == nil)
        let denied = try b.encode(.wrongSource, now: 5.3)
        expectEqual(try? a.decode(denied, now: 5.4), .wrongSource)
        let swipe = PilotPacket.perform(frame, .directed("left")!)
        expectEqual(try? b.decode(a.encode(swipe, now: 5.5), now: 5.6), swipe)
        for i in 1...560 {
            let packet = PilotPacket.perform(frame, .type("東京\(i)"))
            let sealed = try a.encode(packet, now: 7)
            expectEqual(try? b.decode(sealed, now: 7.2), packet)
            expect((try? b.decode(sealed, now: 7.2)) == nil)
        }
        expect((try? a.encode(.preview(frame, Data(count: 200000), changed: nil, words: nil))) == nil)
    }

    @MainActor static func pair() async throws {
        let runner = TapTicket()
        let sample = runner.offer(now: 123)
        expect(TapTicket.Offer(sample, now: 122) == nil)
        expect(TapTicket.Offer(sample, now: 123) != nil)
        expect(TapTicket.Offer(sample, now: 123 + TapTicket.lifetime) == nil)
        expect(TapTicket.Offer("bad", now: 123) == nil)
        var peer: PilotWire?
        let app = try await PilotWire.accept(TapTicket.Offer(runner.offer())!) { marker in
            expect(TapTicket.Response(marker) != nil)
            expect(TapTicket.Response("invalid." + marker) == nil)
            peer = try? PilotWire.connect(marker: marker, ticket: runner)
        }
        guard let peer else { expect(false); return }
        defer { peer.close(); app.close() }
        // Base64 for 0xff is all slashes. It must fit even alongside OCR.
        let image = Data(repeating: 255, count: 120 * 1024)
        let row = PilotWord(label: String(repeating: "a", count: 160), center: spot)
        let labels = Array(repeating: row, count: 100)
        expect(PilotWord.checked(labels) == labels)
        expect(PilotWord.checked(Array(repeating: row, count: 144)) == nil)
        expect(PilotWord.checked([PilotWord(label: row.label + "b", center: spot)]) == nil)
        expect(PilotWord.checked([PilotWord(label: "outside", center: .init(x: 300, y: 964))]) == nil)
        expect(PilotWord.checked(nil) == nil)
        expect(PilotWord.checked([]) == [])
        let reading = PilotReading.local([true, false, true])
        expect(!PilotReading.hints.needsText(after: 0))
        expect(!reading.needsText(after: -1))
        expect(reading.needsText(after: 0))
        expect(!reading.needsText(after: 1))
        expect(reading.needsText(after: 2))
        expect(!reading.needsText(after: 3))
        let packet = PilotPacket.preview(frame, image, changed: true, words: labels)
        try peer.send(.directReady)
        try peer.send(packet)
        let got = try await app.next(until: .now + .seconds(6))
        let observed = try await app.next(until: .now + .seconds(6))
        expect(got == .directReady)
        expect(observed == packet)
        try app.send(.perform(frame, .tap(spot)))
        let step = try await peer.next(until: .now + .seconds(3))
        expectEqual(step, .perform(frame, .tap(spot)))
        let replacement = PilotPacket.refreshed(frame, image, nearInput: true, words: [row],
                                                details: .init(typing: .ready, reduced: true))
        try peer.send(replacement)
        let received = try await app.next(until: .now + .seconds(3))
        expectEqual(received, replacement)
        let events: [PilotPacket] = [
            .activating, .appReady, .dispatching, .inputReturned, .blocked(.systemAlert), .blocked(.appAlert), .blocked(.secureField),
            .blocked(.keyboardMask), .blocked(.image), .blocked(.unstable), .fieldRejected(.missing),
            .fieldRejected(.ambiguous), .fieldRejected(.changed), .fieldRejected(.expired)
        ]
        for event in events {
            try peer.send(event)
            let received = try await app.next(until: .now + .seconds(3))
            expectEqual(received, event)
        }
        // A mixed-version pair must still agree on the terminal refusal.
        enum EarlierPacket: Codable, Equatable { case blocked(PilotBlock) }
        let old = try JSONEncoder().encode(EarlierPacket.blocked(.unstable))
        expectEqual(try JSONDecoder().decode(PilotPacket.self, from: old), .blocked(.unstable))
        for stage in PilotOpeningTimeout.allCases {
            let packet = PilotPacket.blocked(.unstable, opening: stage)
            try peer.send(packet)
            expectEqual(try await app.next(until: .now + .seconds(3)), packet)
            let encoded = try JSONEncoder().encode(packet)
            expectEqual(try JSONDecoder().decode(EarlierPacket.self, from: encoded), .blocked(.unstable))
        }
        let oldMask = try JSONEncoder().encode(EarlierPacket.blocked(.keyboardMask))
        expectEqual(try JSONDecoder().decode(PilotPacket.self, from: oldMask), .blocked(.keyboardMask))
        for issue in PilotKeyboardIssue.allCases {
            let packet = PilotPacket.blocked(.keyboardMask, keyboard: issue)
            try peer.send(packet)
            expectEqual(try await app.next(until: .now + .seconds(3)), packet)
            let encoded = try JSONEncoder().encode(packet)
            expectEqual(try JSONDecoder().decode(EarlierPacket.self, from: encoded), .blocked(.keyboardMask))
        }
        do { _ = try await peer.next(until: .now + .milliseconds(75)); expect(false) }
        catch TapFault.timeout { expect(true) }
        expect(peer.closed)
    }

    #if canImport(UIKit)
    static func keyboardLayout() {
        let window = CGRect(x: 0, y: 20, width: 400, height: 800)
        let panel = CGRect(x: 0, y: 428, width: 400, height: 392)
        let other = CGRect(x: 0, y: 508, width: 400, height: 312)
        let hardware = CGRect(x: 0, y: 820, width: 400, height: 300)
        expectEqual(PilotKeyboard.layout([], in: window), .hidden)
        expectEqual(PilotKeyboard.layout([hardware], in: window), .visible(1))
        expectEqual(PilotKeyboard.layout([hardware, panel, other], in: window), .visible(0.5))
        expectEqual(PilotKeyboard.layout([other, panel, hardware], in: window), .visible(0.5))
        expectEqual(PilotKeyboard.layout([panel], in: .zero), .invalid(.geometry))
        expect(PilotKeyboard.docked(panel, in: window))
        expect(PilotKeyboard.docked(CGRect(x: 0, y: 778, width: 400, height: 42), in: window))
        for box in [CGRect.zero, .infinite, .null, window, hardware, panel.offsetBy(dx: 0, dy: -50),
                    CGRect(x: 0, y: 420, width: 150, height: 400)] {
            expect(!PilotKeyboard.docked(box, in: window))
        }
        for bad: CGRect in [.zero, .null, .infinite, window, CGRect(x: 0, y: CGFloat.nan, width: 30, height: 20)] {
            expectEqual(PilotKeyboard.layout([panel, bad], in: window), .invalid(.geometry))
        }
        let visible = PilotKeyboard.visible(0.55)
        expectEqual(PilotKeyboard.hidden.mismatch(with: visible), .visibilityChanged)
        expectEqual(visible.mismatch(with: .hidden), .visibilityChanged)
        expectEqual(visible.mismatch(with: .visible(0.54)), .positionChanged)
        expect(visible.mismatch(with: visible) == nil && PilotKeyboard.hidden.mismatch(with: .hidden) == nil)
        for issue in PilotKeyboardIssue.allCases {
            var stability = PilotFrame.Stability()
            expect(!stability.restart(after: issue, expectingKeyboard: false))
            if issue == .visibilityChanged || issue == .positionChanged { continue }
            let failed = PilotKeyboard.invalid(issue)
            expectEqual(failed.mismatch(with: failed), issue)
            expectEqual(failed.mismatch(with: visible), issue)
            expectEqual(visible.mismatch(with: failed), issue)
            expect(!stability.restart(after: issue, expectingKeyboard: true))
        }
    }

    /// A deterministic, high-detail fixture that cannot fit the wire at
    /// the normal resolution. Never store either version of the image.
    @MainActor static func denseImage() {
        var dense = DenseImage()
        let width = dense.width
        func capture() -> PilotFrame? { PilotFrame(dense.image, keyboardTop: 0.69) }
        guard let first = capture() else { expect(false); return }
        expect(first.reduced && first.jpeg.count <= PilotFrame.maximum)
        expect(first.reviewJPEG.count > PilotFrame.maximum && first.reviewJPEG.count <= PilotFrame.maximumLocal)
        expectEqual(UIImage(data: first.reviewJPEG)?.size.width, 630)
        expect((UIImage(data: first.jpeg)?.size.width ?? 0) >= 378)
        expectEqual(first.size, CGSize(width: width, height: dense.height))
        for row in [10, 1120, 1340] {
            for i in row * width..<(row + 8) * width { dense.bytes[i] = 0 }
        }
        guard let hidden = capture() else { expect(false); return }
        expect(first.jpeg == hidden.jpeg && first.reviewJPEG == hidden.reviewJPEG)
        expect(first.matches(hidden))
        for y in 580..<630 {
            for x in 380..<438 { dense.bytes[y * width + x] = 0 }
        }
        guard let altered = capture() else { expect(false); return }
        expect(first.changes(from: altered, around: spot)?.nearInput == true)
    }

    @MainActor static func bitmaps() async throws {
        func sample(_ point: PilotPoint? = nil, landscape: Bool = false, tabs: Bool = false,
                    square: CGFloat = 20, keyboard: CGFloat? = nil) -> PilotFrame.Sample? {
            let size = landscape ? CGSize(width: 840, height: 390) : CGSize(width: 390, height: 840)
            let renderer = UIGraphicsImageRenderer(size: size)
            let input = renderer.image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                ("Read this" as NSString).draw(at: CGPoint(x: 80, y: 300), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 38), .foregroundColor: UIColor.black])
                if let point {
                    UIColor.red.setFill()
                    context.fill(CGRect(x: 390.0 * CGFloat(point.x) / 1000 - square / 2,
                                        y: 840.0 * CGFloat(point.y) / 1000 - square / 2, width: square, height: square))
                }
            }
            return PilotFrame.sample(input, tabBar: tabs, keyboardTop: keyboard)
        }
        func frame(_ point: PilotPoint? = nil, landscape: Bool = false, tabs: Bool = false,
                   square: CGFloat = 20, keyboard: CGFloat? = nil) -> PilotFrame? {
            try? sample(point, landscape: landscape, tabs: tabs, square: square, keyboard: keyboard)?.encoded()
        }
        guard let clear = sample(), let small = sample(spot), let moving = sample(spot, square: 88),
              let masked = sample(keyboard: 0.55), let tabs = sample(tabs: true) else { expect(false); return }
        var stability = PilotFrame.Stability()
        // A moving opening cover must not count towards either end of a stable pair.
        expectEqual(stability.openingTimeout, .noSample)
        expect(!stability.accept(clear))
        expectEqual(stability.openingTimeout, .oneSample)
        expect(!stability.accept(small))
        expectEqual(stability.openingTimeout, .needsConfirmation)
        for sample in [moving, clear] {
            expect(!stability.accept(sample))
            expectEqual(stability.openingTimeout, .largeChange)
        }
        expect(!stability.accept(small))
        expectEqual(stability.openingTimeout, .needsConfirmation)
        expect(stability.accept(clear))
        expectEqual(stability.openingTimeout, .finalReview)
        expect(!stability.accept(masked))
        expectEqual(stability.openingTimeout, .geometryChanged)
        expect(stability.accept(masked))
        expectEqual(stability.openingTimeout, .finalReview)
        // A field tap can span several keyboard transitions. No sample or
        // confirmation from before a transition can complete a pair.
        expect(stability.restart(after: .visibilityChanged, expectingKeyboard: true))
        expectEqual(stability.keyboardChange, .visibilityChanged)
        expect(!stability.accept(masked))
        for _ in 0..<4 {
            let before = PilotKeyboard.visible(0.55)
            guard let change = before.mismatch(with: .visible(0.54)) else { expect(false); return }
            expect(stability.restart(after: change, expectingKeyboard: true))
            expectEqual(stability.keyboardChange, .positionChanged)
            expectEqual(stability.openingTimeout, .noSample)
        }
        expect(!stability.accept(masked))
        expect(stability.keyboardChange == nil)
        expect(stability.accept(masked))
        expect(!stability.accept(clear))
        expect(!stability.accept(tabs))
        expectEqual(stability.openingTimeout, .geometryChanged)
        expect(!stability.accept(clear))
        expect(!stability.accept(small, around: spot))
        expect(!stability.accept(clear, around: spot))
        expect(stability.accept(clear, around: spot))
        guard let base = frame(), let altered = frame(spot) else { expect(false); return }
        expect(!base.reduced && base.reviewJPEG == base.jpeg)
        expect(frame(landscape: true) == nil)
        expect(frame(keyboard: .nan) == nil)
        expect(frame(keyboard: -0.1) == nil)
        let typing = frame(keyboard: 0.55)!
        let hiddenKey = PilotPoint(x: 300, y: 740)
        expectEqual(typing.jpeg, frame(hiddenKey, keyboard: 0.55)?.jpeg)
        expect(!typing.matches(frame(spot, keyboard: 0.55)!))
        expect(base.changes(from: base, around: spot)?.settled == true)
        expect(base.changes(from: altered, around: spot)?.settled == false)
        expect(base.changes(from: altered, around: spot)?.nearInput == true)
        expect(base.changes(from: altered, around: .init(x: 650, y: 912))?.settled == true)
        let top = PilotPoint(x: 650, y: 245), bottom = PilotPoint(x: 650, y: 725)
        expect(base.changes(from: altered, around: top)?.settled == true)
        expect(base.changes(from: altered, around: top, through: bottom)?.nearInput == true)
        expect(base.changes(from: altered, around: bottom, through: top)?.nearInput == true)
        expect(base.changes(from: altered, around: .init(x: 400, y: 443),
                            through: .init(x: 800, y: 443))?.nearInput == true)
        let distant = base.changes(from: frame(spot, square: 88)!, around: .init(x: 650, y: 912))
        expect(distant?.settled == false && distant?.nearInput == false)
        expect(!base.matches(altered))
        expect(base.matches(frame(.init(x: 550, y: 25))!))
        expect(base.matches(frame(.init(x: 500, y: 982))!))
        let tabBase = frame(tabs: true)!
        expect(tabBase.matches(frame(.init(x: 500, y: 989), tabs: true)!))
        let caption = PilotPoint(x: 600, y: 962)
        expect(base.matches(frame(caption, square: 14)!))
        expect(!tabBase.matches(frame(caption, tabs: true, square: 14)!))
        let local = PilotWord(label: "caption", center: caption)
        expectEqual(PilotOCR.unique(local.label, in: [local]), caption)
        expectEqual(PilotOCR.unique(local.label, in: [local, local]), nil)
        let words = PilotOCR.read(base.jpeg)
        let point = PilotOCR.unique("Read this", in: words)
        expect(point != nil)
        expect(PilotOCR.unique("Read this", in: words + words) == nil)
        expect(PilotOCR.unique("Read", in: words) == nil)
        expect(PilotOCR.unique("different", in: words) == nil)
    }
    #endif
}
