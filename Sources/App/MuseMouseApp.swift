import SwiftUI
import UniformTypeIdentifiers

@main struct MuseMouseApp: App {
    @StateObject private var model = LinkModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("Home", systemImage: "house") {
                    NavigationStack { HomeView(model: model) }
                }
                Tab("Activity", systemImage: "clock.arrow.circlepath") {
                    NavigationStack { ActivityView(model: model) }
                }
                Tab("Settings", systemImage: "gearshape") {
                    NavigationStack { SettingsView(model: model) }
                }
            }
            .task { await model.begin() }
            .onChange(of: scenePhase) { previous, phase in
                if previous == .active || phase == .background { model.interruptLaunch() }
                if phase == .active { model.foreground() }
            }
            .fileImporter(isPresented: $model.choosingFile, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url): Task { await model.read(url) }
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { model.fail(.badFile) }
                }
            }
            .alert(item: $model.alert, content: showAlert)
        }
    }

    private func showAlert(_ alert: LinkModel.Alert) -> Alert {
        switch alert {
        case .optIn:
            Alert(title: Text("Start automatically with MuseMouse?"),
                  message: Text("Each time you open MuseMouse, Muse can open apps, see their screens and text, tap, swipe and type for up to three minutes. Actions take effect immediately. Stay with your phone. Go Home to stop."),
                  primaryButton: .default(Text("Enable automatic sessions")) { model.setAutomatic(true) },
                  secondaryButton: .cancel(Text("Not now")))
        case .forget:
            Alert(title: Text("Forget pairing?"),
                  message: Text("This removes the pairing from this iPhone and turns off automatic sessions. To revoke access, also remove the device in Muse."),
                  primaryButton: .destructive(Text("Forget pairing")) { model.forget() },
                  secondaryButton: .cancel())
        case .clear:
            Alert(title: Text("Clear activity?"),
                  message: Text("All saved event codes and times will be deleted from this iPhone."),
                  primaryButton: .destructive(Text("Clear activity")) { model.clear() },
                  secondaryButton: .cancel())
        case .badFile:
            Alert(title: Text("Couldn’t read the pairing file"),
                  message: Text("Choose the JSON file created by the Mac pairing tool. Make sure it has finished downloading."))
        case .storageFailed:
            Alert(title: Text("Couldn’t update Keychain"),
                  message: Text("Unlock this iPhone and try again. Automatic sessions are off."))
        case .startFailed:
            Alert(title: Text("Session unavailable"),
                  message: Text("Open MuseMouse again and keep MuseMouse Settings in front until the session starts."))
        }
    }
}
