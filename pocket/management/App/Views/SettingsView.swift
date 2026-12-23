import SwiftUI

/// Sparkle's automatic checks (Updater), or why this build has none.
private struct UpdateSettings: View {
    @State private var updater = Updater.shared

    var body: some View {
        Toggle("Check for new versions automatically", isOn: $updater.checksAutomatically)
            .disabled(!updater.isAvailable)
        if updater.isAvailable {
            Button("Check Now") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        } else {
            Text("Updates are off in this build: it was built without the release key, so it cannot check what it would install. Download a release to get updates.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

struct SettingsView: View {
    @Environment(SetupModel.self) private var model
    @State private var asksStartOver = false

    var body: some View {
        @Bindable var model = model
        TabView {
            Form {
                Section {
                    UpdateSettings()
                    LabeledContent("Pocket version", value: model.source?.version ?? "unknown")
                } footer: {
                    Credit()
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Section {
                    TextField("App identifier", text: Binding(get: { model.state.effectiveBundleID ?? "" },
                                                              set: { model.state.bundleID = $0.isEmpty ? nil : $0 }))
                } footer: {
                    Text("The bundle identifier Brighter Pocket is installed under. Change it only if Apple says it is taken: a different identifier installs a second Pocket, which downloads the game again.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    LabeledContent("Brighter Pocket source") {
                        Text(model.state.sourceOverride ?? "The copy inside this app").lineLimit(1).truncationMode(.middle)
                    }
                    HStack {
                        Button("Choose Folder…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.message = "Choose Brighter Pocket's source: a prepared tree (the folder with tools/install.sh), which tools/prepare.py in Brighter Pocket's repository writes."
                            guard panel.runModal() == .OK, let url = panel.url else { return }
                            model.state.sourceOverride = url.path
                            Task { await model.prepareSource() }
                        }
                        Button("Use Built-in Copy") {
                            model.state.sourceOverride = nil
                            Task { await model.prepareSource() }
                        }
                        .disabled(model.state.sourceOverride == nil)
                        Button("Show Work Folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.source?.root ?? AppPaths.support])
                        }
                    }
                } footer: {
                    Text("For developers: build from your own Brighter Pocket source instead, a prepared tree that tools/prepare.py in Brighter Pocket's repository writes. The work folder holds local.env and the build output, so you can also run the build scripts there by hand.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Start Over…", role: .destructive) { asksStartOver = true }
                        .disabled(model.isBusy)
                } footer: {
                    Text("Forgets your choices in this app. Nothing is removed from your iPhone or iPad.").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 520, height: 420)
        .confirmationDialog("Start over?", isPresented: $asksStartOver) {
            Button("Start Over", role: .destructive) { model.startOver() }
        } message: {
            StartOverMessage()
        }
    }
}
