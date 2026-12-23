import SwiftUI

@main
struct CompanionApp: App {
    @State private var model = SetupModel()

    var body: some Scene {
        Window("Brighter Pocket Companion", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 600)
        }
        .defaultSize(width: 980, height: 700)
        .commands {
            CommandGroup(after: .appInfo) {
                UpdateCommand()
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .toolbar) {
                Button("Check Again") { Task { await model.refreshAll() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.isBusy || model.checking)
                Button("Start Over…") { model.asksStartOver = true }
                    .disabled(!model.state.welcomed || model.isBusy)
            }
            CommandGroup(replacing: .help) {
                Button("What's New in Brighter Pocket Companion") { WhatsNew.shared.isShown = true }
                Divider()
                Link("Brighter Pocket Companion Help", destination: Links.guide)
                Link("Building Brighter Pocket by Hand", destination: Links.building)
                Link("What Works", destination: Links.compatibility)
                Divider()
                Link("Report a Problem…", destination: Links.issues)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Check for Updates, or why there is none in this build.
private struct UpdateCommand: View {
    private var updater = Updater.shared

    var body: some View {
        if updater.isAvailable {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        } else {
            Button("Updates Are Off in This Build") {}
                .disabled(true)
        }
    }
}

enum Links {
    static let developerMode = URL(string: "https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device")!
    static let guide = URL(string: "https://github.com/joenye/brighter-pocket#set-up")!
    static let building = URL(string: "https://github.com/joenye/brighter-pocket/blob/main/docs/building.md")!
    static let compatibility = URL(string: "https://github.com/joenye/brighter-pocket/blob/main/docs/status.md")!
    static let issues = URL(string: "https://github.com/joenye/brighter-pocket/issues")!
    static let enroll = URL(string: "https://developer.apple.com/programs/enroll/")!
    static let membership = URL(string: "https://developer.apple.com/account")!
    static let membershipDetails = URL(string: "https://developer.apple.com/account#MembershipDetailsCard")!
}
