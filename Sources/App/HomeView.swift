import SwiftUI

struct HomeView: View {
    @ObservedObject var model: LinkModel
    @State private var showSetup = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                switch model.policy.mode {
                case .automatic:
                    ProgressView("Starting a session…").padding(.vertical, 80)
                case .manual:
                    ManualView(model: model)
                case .idle:
                    if model.paired {
                        ready
                    } else {
                        setup
                    }
                }
                if let event = model.latest.first, model.policy.mode == .idle {
                    NavigationLink {
                        ActivityView(model: model)
                    } label: {
                        HStack(spacing: 16) {
                            Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Last session").font(.caption).foregroundStyle(.secondary)
                                Text(event.code.summary).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
                        }.panel()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("MuseMouse Settings")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSetup) { SetupGuide() }
    }

    private func hero(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(spacing: 14) {
            Image("LinkMark").resizable().frame(width: 84, height: 84)
                .clipShape(.rect(cornerRadius: 21, style: .continuous))
                .shadow(color: Color.accentColor.opacity(0.18), radius: 12, y: 7)
                .padding(.bottom, 10).accessibilityHidden(true)
            Text(title).font(.largeTitle.bold()).fontDesign(.rounded)
            Text(detail).font(.body).foregroundStyle(.secondary).lineSpacing(3)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 24)
    }

    @ViewBuilder private var setup: some View {
        hero("Connect Muse", "Let Muse see and operate apps on this iPhone during sessions you start.")
        VStack(spacing: 14) {
            Button {
                model.choosingFile = true
            } label: {
                Label("Import pairing file", systemImage: "folder")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
            }
            .accessibilityIdentifier("import-pairing")
            .buttonStyle(.borderedProminent)
            .disabled(model.importing)
            Button("How to pair on a Mac") { showSetup = true }
                .font(.subheadline.weight(.semibold)).frame(minHeight: 38)
        }
        VStack(alignment: .leading, spacing: 12) {
            Label("Try it offline", systemImage: "iphone").font(.headline)
            Text("Open MuseMouse and choose On this device. You can test a screen action without pairing or sending images to Muse.")
                .font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
        }.panel()
    }

    @ViewBuilder private var ready: some View {
        hero("Paired with Muse", model.automatic
             ? "Open MuseMouse to start a session. MuseMouse Settings will briefly appear, then Muse will open."
             : "Open MuseMouse to choose an app and start a session.")
        VStack(alignment: .leading, spacing: 18) {
            if model.automatic {
                GuideStep(icon: "bubble.left", title: "Ask in Muse",
                          detail: "Say “Use my phone. Open Clock and show the stopwatch. Don’t start it.” Stay in Muse while it connects.")
            } else {
                GuideStep(icon: "hand.tap", title: "Choose a mode",
                          detail: "Try a local action or share one app with Muse. For multiple apps, enable automatic sessions in Settings.")
            }
            Divider()
            GuideStep(icon: "eye", title: "Watch the screen",
                      detail: "Actions affect real apps. Go to the Home Screen to stop. A session lasts up to three minutes.")
        }.panel()
    }
}

private struct SetupGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    GuideStep(icon: "macbook", title: "Run the pairing tool",
                              detail: "On your Mac, run scripts/muse-pair.sh from the repository root. Paste your own SDK token into the hidden prompt.")
                    GuideStep(icon: "antenna.radiowaves.left.and.right", title: "Add the device in Muse",
                              detail: "Select MG-mac, then press Return on the Mac when it asks you to confirm. Approve only your own request.")
                    GuideStep(icon: "square.and.arrow.down", title: "Transfer the file",
                              detail: "Send muse-pairing.json to your iPhone privately. Import it here, then delete any extra copies. Never share the file.")
                    Link(destination: ProjectLinks.setup) {
                        Label("Full setup guide", systemImage: "arrow.up.right.square")
                    }
                }
                .padding(24)
            }
            .navigationTitle("Pair on a Mac").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }
}

struct GuideStep: View {
    let icon: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint)
                .frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
            }
        }
    }
}

extension View {
    func panel() -> some View {
        padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }
}
