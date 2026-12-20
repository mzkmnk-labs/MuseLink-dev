import SwiftUI

#if !targetEnvironment(simulator)
#error("The offline text fixture is for the dedicated Simulator only.")
#endif

/// A separate application, without a shared store or access to Board.
@main struct Writer: App {
    @State private var text = ""
    @State private var count = 0
    @State private var moving = false
    @State private var changed = false
    @FocusState private var editing: Bool
    private let mode = try? String(contentsOf:
        FileManager.default.temporaryDirectory.appendingPathComponent("pilot-test-case"), encoding: .utf8)

    private var deferred: Bool {
        switch mode {
        case "--late-field", "--anonymous-field", "--renamed-field", "--no-keyboard",
             "--replaced-field", "--reused-field", "--custom-panel", "--tap-panel": true
        default: false
        }
    }

    private var lowered: Bool {
        if deferred { return !moving }
        return !editing && ["--move", "--refresh-field", "--pending-field", "--dense-field",
                            "--opening-field", "--stale-field"].contains(mode)
    }

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 22) {
                Text("WRITER LAB").font(.caption.bold()).tracking(4).foregroundStyle(.teal)
                if deferred {
                    if mode == "--replaced-field", moving {
                        TextField("Different field", text: $text)
                            .accessibilityIdentifier("lab-private-replacement")
                            .focused($editing).onAppear { editing = true }
                            .frame(height: 52)
                    } else {
                        DeferredSearch(text: $text, moving: $moving, mode: mode)
                            // Only this case replaces the instance and reuses its accessibility identifier.
                            .id(mode == "--reused-field" && moving)
                            .frame(height: 52)
                    }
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
                    if mode == "--button-field" {
                        Button("Edit") { editing = true }.buttonStyle(.borderedProminent)
                    } else if mode == "--duplicate-field" {
                        TextField("OTHER", text: .constant(""))
                            .accessibilityIdentifier("lab-private-writer")
                            .textFieldStyle(.roundedBorder)
                    } else if text == "東京駅" {
                        Text("STATION").font(.title.bold()).padding(8).background(.white)
                    } else if mode == "--stale-field", editing {
                        Text(changed ? "REVIEW" : "EDITING").font(.title.bold())
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .background(changed ? Color.orange : Color.white)
                            .task {
                                let flag = FileManager.default.temporaryDirectory.appendingPathComponent("change-screen")
                                for _ in 0..<200 {
                                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                                    if FileManager.default.fileExists(atPath: flag.path) {
                                        changed = true
                                        return
                                    }
                                }
                            }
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
            .padding(.top, lowered ? 300 : 90)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if mode == "--dense-field" || mode == "--opening-field" {
                    Image(uiImage: Self.texture).resizable().interpolation(.none).ignoresSafeArea()
                } else {
                    Color(red: 0.93, green: 0.98, blue: 0.97).ignoresSafeArea()
                }
            }
            .overlay {
                if mode == "--opening-field" || mode == "--unstable-screen" {
                    OpeningCover(continuous: mode == "--unstable-screen")
                }
            }
            .preferredColorScheme(.light)
        }
    }

    private static let texture = DenseImage().image
}

/// Change large regions on every tick. Start again on activation so
/// prelaunching the fixture cannot skip the transition.
private struct OpeningCover: View {
    let continuous: Bool
    @Environment(\.scenePhase) private var phase
    @State private var tick = 0

    var body: some View {
        ZStack {
            if continuous || tick < 24 {
                GeometryReader { view in
                    Color.teal.frame(width: view.size.width / 10)
                        .offset(x: view.size.width * CGFloat(tick % 64) / 70)
                }.background(.white).ignoresSafeArea()
            }
        }
        .task(id: phase) {
            tick = 0
            guard phase == .active else { return }
            while continuous || tick < 24 {
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                tick += 1
            }
        }
    }
}

/// Simulate a search sheet whose field moves first. The keyboard appears
/// only after the peer has seen the first response, regardless of CPU load.
private struct DeferredSearch: UIViewRepresentable {
    @Binding var text: String
    @Binding var moving: Bool
    let mode: String?

    func makeUIView(context: Context) -> UISearchTextField {
        let field = UISearchTextField()
        if mode == "--custom-panel" || mode == "--tap-panel" {
            // UIKit presents this in another window without a keyboard role.
            let panel = UIInputView(frame: CGRect(x: 0, y: 0, width: 390, height: 275), inputViewStyle: .keyboard)
            let marker = UILabel(frame: CGRect(x: 32, y: 24, width: 300, height: 80))
            marker.text = "PANEL"
            marker.font = .boldSystemFont(ofSize: 40)
            panel.addSubview(marker)
            field.inputView = panel
            context.coordinator.ready = mode == "--tap-panel"
        }
        field.placeholder = "INPUT"
        if mode != "--anonymous-field" { field.accessibilityIdentifier = "lab-private-deferred" }
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        if mode == "--reused-field", moving {
            context.coordinator.ready = true
            Task { @MainActor [weak field] in field?.becomeFirstResponder() }
        }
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
            if ["--replaced-field", "--reused-field", "--no-keyboard"].contains(parent.mode) { return false }
            Task { [weak textField] in
                let flag = FileManager.default.temporaryDirectory.appendingPathComponent("show-keyboard")
                for _ in 0..<200 {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    if FileManager.default.fileExists(atPath: flag.path) {
                        ready = true
                        if parent.mode == "--renamed-field" {
                            textField?.accessibilityIdentifier = "lab-private-renamed"
                        }
                        textField?.becomeFirstResponder()
                        break
                    }
                }
            }
            return false
        }
    }
}
