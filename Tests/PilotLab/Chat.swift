import SwiftUI

#if !targetEnvironment(simulator)
#error("The offline conversation fixture is for the dedicated Simulator only.")
#endif

/// A foreground source with no input handlers, SDK, local storage or network.
@main struct ChatFixture: App {
    private let mode = try? String(contentsOf:
        FileManager.default.temporaryDirectory.appendingPathComponent("pilot-test-case"), encoding: .utf8)

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 24) {
                Label("Offline chat", systemImage: "bubble.left.and.bubble.right")
                    .font(.title2.bold())
                Text(mode == "--roam" || mode == "--move" ? "Find the smallest number on Board. Type 東京 followed by that number in Writer." :
                     mode == "--roam-scroll" ? "Scroll down in Board. Type the title of the mountain card in Writer." :
                     mode == "--roam-pages" ? "Go to the next page in Board. Type the title of the sea card in Writer." :
                     mode == "--many" ? "Open the counter and advance to 7." :
                     "Show the stopwatch and switch to the timer. Don’t start either.")
                    .font(.headline).lineSpacing(5).padding(20)
                    .foregroundStyle(.white).background(.blue, in: .rect(cornerRadius: 22))
                Text("Simulator only · No data sent to Muse")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(28)
        }
    }
}
