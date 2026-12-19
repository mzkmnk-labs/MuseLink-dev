import SwiftUI

#if !targetEnvironment(simulator)
#error("The offline conversation fixture is for the dedicated Simulator only.")
#endif

/// A foreground source with no input handlers, SDK, local storage or network.
@main struct ChatFixture: App {
    private let mode = try? String(contentsOf:
        FileManager.default.temporaryDirectory.appendingPathComponent("pilot-test-case"), encoding: .utf8)

    private var request: String {
        switch mode {
        case "--refresh-field", "--late-field", "--pending-field", "--dense-field", "--opening-field", "--anonymous-field",
             "--renamed-field", "--stale-field": "Type 東京駅 in Writer after refreshing the screen."
        case "--unstable-screen": "Open Writer. Stop if the screen keeps moving."
        case "--no-keyboard", "--button-field", "--replaced-field", "--reused-field", "--duplicate-field":
            "Check the field in Writer. Stop if the input target is unclear."
        case "--roam", "--move": "Find the smallest number on Board. Type 東京 followed by that number in Writer."
        case "--roam-scroll": "Scroll down in Board. Type the title of the mountain card in Writer."
        case "--roam-pages": "Go to the next page in Board. Type the title of the sea card in Writer."
        case "--page-cycle": "Move to the next page in Board and back three times."
        case "--many": "Open the counter and advance to 7."
        default: "Show the stopwatch and switch to the timer. Don’t start either."
        }
    }

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 24) {
                Label("Offline chat", systemImage: "bubble.left.and.bubble.right")
                    .font(.title2.bold())
                Text(request)
                    .font(.headline).lineSpacing(5).padding(20)
                    .foregroundStyle(.white).background(.blue, in: .rect(cornerRadius: 22))
                Text("Simulator only · No data sent to Muse")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(28)
        }
    }
}
