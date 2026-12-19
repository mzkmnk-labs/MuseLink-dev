import SwiftUI

#if !targetEnvironment(simulator)
#error("The offline text fixture is for the dedicated Simulator only.")
#endif

/// A separate application, without a shared store or access to Board.
@main struct Writer: App {
    @State private var text = ""
    @State private var count = 0
    @State private var moving = false
    @FocusState private var editing: Bool
    private let mode = try? String(contentsOf:
        FileManager.default.temporaryDirectory.appendingPathComponent("pilot-test-case"), encoding: .utf8)

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 22) {
                Text("WRITER LAB").font(.caption.bold()).tracking(4).foregroundStyle(.teal)
                if mode == "--late-field" {
                    DeferredSearch(text: $text, moving: $moving)
                        .frame(height: 52)
                    Text(text == "東京駅" ? "STATION" : moving ? "WAIT" : "READY").font(.title.bold())
                } else if mode == "--many" {
                    Text("STEP \(count)").font(.largeTitle.bold())
                    Button("NEXT") { count += 1 }
                        .font(.title.bold()).buttonStyle(.borderedProminent).tint(.teal)
                    if count == 7 { Text("DONE").font(.title.bold()).foregroundStyle(.green) }
                } else {
                    Text("Test note").font(.title.bold())
                    TextField("", text: $text, prompt: Text("INPUT").foregroundStyle(.secondary))
                        .accessibilityLabel("Test note")
                        .accessibilityIdentifier("lab-private-writer")
                        .font(.title.bold()).multilineTextAlignment(.center)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .focused($editing)
                        .padding(.vertical, 16)
                        .background(.white, in: .rect(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(editing ? .teal : .gray, lineWidth: 2))
                    if mode == "--refresh-field" || mode == "--pending-field", text == "東京駅" {
                        Text("STATION").font(.title.bold())
                    } else if text.hasPrefix("東京"), text.count == 5, text.suffix(3).allSatisfy(\.isNumber) {
                        Text("TOKYO").font(.title.bold()).foregroundStyle(.teal)
                        Text(String(text.suffix(3))).font(.system(size: 34, weight: .bold, design: .monospaced))
                    } else {
                        Text(editing ? "EDITING" : "READY").font(.title3.bold()).foregroundStyle(.secondary)
                    }
                }
                Text("Simulator only · No saving or sending").font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.top, ((mode == "--move" || mode == "--refresh-field" || mode == "--pending-field") && !editing) ||
                     (mode == "--late-field" && !moving) ? 300 : 90).padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.93, green: 0.98, blue: 0.97))
            .preferredColorScheme(.light)
        }
    }
}

/// Simulate a search sheet whose field moves first. The keyboard appears
/// only after the peer has seen the first response, regardless of CPU load.
private struct DeferredSearch: UIViewRepresentable {
    @Binding var text: String
    @Binding var moving: Bool

    func makeUIView(context: Context) -> UISearchTextField {
        let field = UISearchTextField()
        field.placeholder = "INPUT"
        field.accessibilityIdentifier = "lab-deferred-search"
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UISearchTextField, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        let parent: DeferredSearch
        var ready = false

        init(_ parent: DeferredSearch) { self.parent = parent }

        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }

        func textFieldShouldBeginEditing(_ textField: UITextField) -> Bool {
            if ready { return true }
            guard !parent.moving else { return false }
            parent.moving = true
            Task { [weak textField] in
                let flag = FileManager.default.temporaryDirectory.appendingPathComponent("show-keyboard")
                for _ in 0..<200 {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    if FileManager.default.fileExists(atPath: flag.path) {
                        ready = true
                        textField?.becomeFirstResponder()
                        break
                    }
                }
            }
            return false
        }
    }
}
