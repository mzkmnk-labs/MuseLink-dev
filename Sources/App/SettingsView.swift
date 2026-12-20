import SwiftUI

enum ProjectLinks {
    static let repository = URL(string: "https://github.com/mzkmnk-labs/MuseLink-dev")!
    static var setup: URL {
        let language = Bundle.main.preferredLocalizations.first
        return repository.appending(path: language == "ja" ? "blob/main/docs/setup.ja.md" : "blob/main/docs/setup.md")
    }
}

struct SettingsView: View {
    @ObservedObject var model: LinkModel

    var body: some View {
        Form {
            Section {
                #if !targetEnvironment(simulator)
                Toggle("Start automatically with MuseMouse", isOn: Binding(
                    get: { model.automatic },
                    set: { enabled in
                        if enabled { model.alert = .optIn }
                        else { model.setAutomatic(false) }
                    }
                )).disabled(!model.paired)
                #else
                Label("Sessions are unavailable in Simulator.", systemImage: "iphone")
                #endif
            } header: {
                Text("Sessions")
            } footer: {
                #if !targetEnvironment(simulator)
                Text("Open MuseMouse to start. Automatic sessions let Muse move between apps and type. Opening MuseMouse Settings or importing a pairing file never starts a session.")
                #endif
            }
            Section {
                LabeledContent("Muse", value: model.paired ? String(localized: "Paired") : String(localized: "Not paired"))
                Button("Import pairing file") { model.choosingFile = true }
                if model.paired {
                    Button("Forget pairing", role: .destructive) { model.alert = .forget }
                }
            } header: {
                Text("Pairing")
            } footer: {
                Text("Credentials stay in this iPhone’s Keychain. Importing a new file replaces your current pairing.")
            }.disabled(model.importing)
            Section("About") {
                Link(destination: ProjectLinks.setup) { Label("Full setup guide", systemImage: "book") }
                Link(destination: ProjectLinks.repository) { Label("Source on GitHub", systemImage: "chevron.left.forwardslash.chevron.right") }
                NavigationLink("Open source licenses") { NoticesView() }
                LabeledContent("Version", value: version)
            }
        }
        .navigationTitle("Settings")
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let number = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(number) (\(build))"
    }
}

private struct NoticesView: View {
    var body: some View {
        List(["NOTICE", "LICENSE", "THIRD_PARTY_NOTICES.md"], id: \.self) { file in
            NavigationLink(file) {
                ScrollView {
                    Text(verbatim: contents(file)).font(.footnote.monospaced())
                        .textSelection(.enabled).padding()
                }.navigationTitle(file).navigationBarTitleDisplayMode(.inline)
            }
        }.navigationTitle("Open source licenses").navigationBarTitleDisplayMode(.inline)
    }

    private func contents(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return name }
        return text
    }
}
