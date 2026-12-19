import SwiftUI

struct ManualView: View {
    @ObservedObject var model: LinkModel
    @State private var target = PilotTarget.allCases[0]
    @State private var remote = false
    @State private var instructions = ""

    private var ready: Bool {
        remote ? model.paired && target.canShare : LaunchPolicy.labels(instructions) != nil
    }

    private var example: String {
        #if targetEnvironment(simulator)
        String(localized: "General → Keyboard")
        #else
        String(localized: "Stopwatch → Timers")
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Start a session").font(.largeTitle.bold()).fontDesign(.rounded)
            Picker("Mode", selection: $remote) {
                Text("On this device").tag(false)
                if model.paired { Text("Ask Muse").tag(true) }
            }
            .pickerStyle(.segmented)
            .disabled(!model.paired)
            VStack(alignment: .leading, spacing: 16) {
                Picker("App", selection: $target) {
                    ForEach(PilotTarget.allCases.filter { !remote || $0.canShare }, id: \.self) { app in
                        Text(app.title).tag(app)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: remote) {
                    if remote, !target.canShare { target = .maps }
                }
                Divider()
                if remote {
                    Text("Muse will see screens and recognized text from this app. It can tap and swipe immediately. Watch the screen and go Home to stop.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Labels to tap").font(.headline)
                    TextField("One label per line", text: $instructions, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...5)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("local-steps")
                    #if targetEnvironment(simulator)
                    if target == .settings { exampleButton }
                    #else
                    if target == .clock { exampleButton }
                    #endif
                    Text("Use → between labels or enter ↑ or ↓ to swipe. Screen recognition stays on this iPhone. Go Home to stop.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }.panel()
            Button {
                model.start(target: target, remote: remote, instructions: instructions)
                instructions = ""
            } label: {
                Label("Start", systemImage: "play.fill").font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent).disabled(!ready).accessibilityIdentifier("manual-start")
            Text("Start within 90 seconds of opening MuseMouse. If it expires, open MuseMouse again.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.top, 18)
    }

    private var exampleButton: some View {
        Button { instructions = example } label: {
            Label(example, systemImage: "plus.circle").font(.subheadline)
        }
        .accessibilityIdentifier("local-example")
    }
}
