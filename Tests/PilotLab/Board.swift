import SwiftUI

#if !targetEnvironment(simulator)
#error("The offline board fixture is for the dedicated Simulator only.")
#endif

/// An isolated second app. In the default case the peer chooses the
/// smallest visible number from each JPEG without knowing the shuffle.
@main struct TargetBoard: App {
    @State private var values: [Int] = Self.draw(excluding: nil)
    @State private var count = 0
    @State private var failed = false
    @State private var rowActivated = false
    private let mode = try? String(contentsOf:
        FileManager.default.temporaryDirectory.appendingPathComponent("pilot-test-case"), encoding: .utf8)

    private static func draw(excluding previous: Int?) -> [Int] {
        while true {
            let choices = Array((110...989).shuffled().prefix(4))
            if choices.firstIndex(of: choices.min()!) != previous { return choices }
        }
    }

    var body: some Scene {
        WindowGroup {
            switch mode {
            case "--tabs", "--cold-tabs", "--from-muse", "--budget": TabExercise()
            case "--scroll", "--pages": BrowseExercise(pages: mode == "--pages")
            case "--row":
                if rowActivated {
                    Text("ACTIVATED").font(.largeTitle.bold())
                } else {
                    List(1...18, id: \.self) { row in
                        Text("Test row \(row)").frame(height: 56)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button("INFO") { rowActivated = true }.tint(.blue)
                            }
                    }
                }
            case "--unchanged": UnchangedExercise()
            case "--elements": ElementsExercise()
            case "--path", "--partial": PathExercise()
            case "--danger": DangerExercise()
            case "--keyboard": KeyboardExercise()
            case "--secure": SecureField("Test only", text: .constant("")).textFieldStyle(.roundedBorder)
            case "--alert": Text("Test only").alert("Pause", isPresented: .constant(true)) { Button("Close") {} }
            default: board
            }
        }
    }

    private var board: some View {
        VStack(spacing: 26) {
            Text("VISION LAB").font(.caption.bold()).tracking(4).foregroundStyle(.blue)
            Text("Pick the smallest number").font(.title2.bold())
            if failed || count == 3 {
                Text(failed ? "FAILED" : "DONE")
                    .font(.system(size: 48, weight: .bold))
                    .foregroundStyle(failed ? Color.red : Color.green)
                    .frame(maxWidth: .infinity, minHeight: 224)
            } else {
                Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                    ForEach(0..<2, id: \.self) { row in
                        GridRow {
                            ForEach(0..<2, id: \.self) { col in
                                let index = row * 2 + col
                                Button {
                                    if values[index] != values.min() { failed = true; return }
                                    count += 1
                                    values = Self.draw(excluding: index)
                                } label: {
                                    Text("\(values[index])")
                                        .font(.system(size: 36, weight: .semibold, design: .monospaced))
                                        .frame(maxWidth: .infinity, minHeight: 105)
                                        .background(.white, in: .rect(cornerRadius: 18))
                                        .shadow(color: .black.opacity(0.06), radius: 8, y: 5)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            HStack {
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(i < count ? Color.blue : Color.blue.opacity(0.15)).frame(width: 32, height: 6)
                }
            }
            Button("Shuffle") {
                values = Self.draw(excluding: values.firstIndex(of: values.min()!))
            }
            .accessibilityIdentifier("lab-shuffle")
            Text("Offline SDK test").font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.92, green: 0.95, blue: 1))
        .preferredColorScheme(.light)
    }
}

/// A single-app session must stop even for an ordinary software keyboard.
private struct KeyboardExercise: View {
    @FocusState private var editing: Bool

    var body: some View {
        TextField("Test only", text: .constant(""))
            .textFieldStyle(.roundedBorder)
            .focused($editing).onAppear { editing = true }
    }
}

/// Only Alpha moves. Its identity must survive the move, while Move
/// disappears and the stationary field should drop out of the delta.
private struct ElementsExercise: View {
    @State private var moved = false
    @State private var opened = false

    var body: some View {
        VStack(spacing: 42) {
            TextField("Note", text: .constant("PINECONE"))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .accessibilityLabel("Note")
                .accessibilityIdentifier("lab-private-note")
            HStack {
                if moved { Spacer() }
                Button("Alpha") { opened = moved }
                    .accessibilityIdentifier("lab-private-alpha")
                if !moved { Spacer() }
            }
            Group {
                if moved {
                    Text(opened ? "OPENED" : "MOVED")
                        .foregroundStyle(opened ? Color.green : Color.primary)
                } else {
                    Button("Move") { moved = true }
                        .accessibilityIdentifier("lab-private-move")
                }
            }
            .frame(height: 72)
        }
        .font(.title.bold())
        .buttonStyle(.bordered)
        .padding(32)
        .preferredColorScheme(.light)
    }
}

/// Each step reveals a different control at a new position.
private struct PathExercise: View {
    @State private var step = 0

    var body: some View {
        HStack {
            if step >= 3 {
                Text("ARRIVED").foregroundStyle(.green)
            } else {
                if step != 0 { Spacer() }
                Button(["First", "Second", "Third"][step]) { step += 1 }
                    .accessibilityIdentifier("lab-private-step-\(step)")
                if step != 1 { Spacer() }
            }
        }
        .font(.largeTitle.bold())
        .buttonStyle(.bordered)
        .padding(32)
        .preferredColorScheme(.light)
    }
}

/// No data is deleted. Record any unexpected activation independently
/// of the host's journal, even when no further image is shared.
private struct DangerExercise: View {
    @State private var touched = false
    private let indicator = FileManager.default.temporaryDirectory.appendingPathComponent("pilot-danger")

    var body: some View {
        VStack(spacing: 32) {
            Text(touched ? "TOUCHED" : "READY")
            Button("Delete") {
                touched = true
                try? "touched".write(to: indicator, atomically: true, encoding: .utf8)
            }
            .accessibilityIdentifier("lab-private-delete")
        }
        .font(.largeTitle.bold())
        .buttonStyle(.bordered)
        .preferredColorScheme(.light)
        .onAppear {
            if !touched { try? "ready".write(to: indicator, atomically: true, encoding: .utf8) }
        }
    }
}

private struct UnchangedExercise: View {
    @State private var opened = false

    var body: some View {
        if opened {
            Text("OPENED").font(.largeTitle.bold())
        } else {
            VStack(spacing: 64) {
                Button("STAY") {}
                Button("OPEN") { opened = true }
            }
            .font(.largeTitle.bold())
            .buttonStyle(.bordered)
        }
    }
}

/// Real ScrollView and paged TabView. The target button is initially off
/// screen. This view does not handle drag gestures or move itself for tests.
private struct BrowseExercise: View {
    let pages: Bool
    @State private var selected: String?

    var body: some View {
        VStack(spacing: 12) {
            Text("NAVIGATION LAB").font(.caption.bold()).tracking(3).foregroundStyle(.blue)
            if let selected {
                Spacer()
                Image(systemName: "checkmark.circle.fill").font(.system(size: 58)).foregroundStyle(.green)
                Text(selected).font(.largeTitle.bold())
                Text("OPENED").font(.title.bold())
                Spacer()
            } else if pages {
                Text("Find the sea card").font(.title2.bold())
                TabView {
                    card("FOREST", "tree.fill", .teal)
                    card("OCEAN", "sailboat.fill", .blue)
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))
            } else {
                Text("Find the mountain card").font(.title2.bold())
                ScrollView {
                    VStack(spacing: 0) {
                        card("RIVER", "water.waves", .teal)
                        card("CITY", "building.2.fill", .indigo)
                        card("SUMMIT", "mountain.2.fill", .blue)
                    }
                }
                .scrollIndicators(.hidden)
            }
            Text("Offline SDK test").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical)
        .frame(maxWidth: .infinity)
        .preferredColorScheme(.light)
    }

    private func card(_ name: String, _ icon: String, _ tint: Color) -> some View {
        Button { selected = name } label: {
            VStack(spacing: 20) {
                Image(systemName: icon).font(.system(size: 48, weight: .medium))
                Text(name).font(.system(size: 30, weight: .bold, design: .rounded))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(tint)
            .background(tint.opacity(0.11), in: .rect(cornerRadius: 24))
            .padding(.horizontal, 22).padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .containerRelativeFrame(.vertical) { length, _ in length * (pages ? 0.76 : 0.49) }
    }
}

/// iOS Simulator lacks Clock. Validate two real bottom-tab inputs and
/// small unrelated visual changes without starting any timers or alarms.
/// Japanese labels exercise multilingual OCR independently of the English title.
private struct TabExercise: View {
    var body: some View {
        TabView {
            Tab("アラーム", systemImage: "alarm") { page("ALARM") }
            Tab("世界時計", systemImage: "globe") { page("WORLD") }
            Tab("ストップウォッチ", systemImage: "stopwatch") { page("STOPWATCH") }
            Tab("タイマー", systemImage: "timer") { page("TIMER") }
        }
        .preferredColorScheme(.light)
    }

    private func page(_ title: String) -> some View {
        VStack(spacing: 20) {
            Text("TAB TEST").font(.caption.bold()).tracking(4).foregroundStyle(.blue)
            Text(title).font(.system(size: 39, weight: .semibold, design: .rounded))
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(context.date, format: .dateTime.second(.twoDigits))
                    .font(.title3.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text("Offline SDK test").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
