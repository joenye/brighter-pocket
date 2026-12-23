import SwiftUI

struct ContentView: View {
    @Environment(SetupModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: Binding(get: { model.selection }, set: { if let step = $0 { model.selection = step } })) {
                ForEach(SetupStep.allCases) { step in
                    SidebarRow(step: step, status: model.status(step))
                        .tag(step)
                        .disabled(!model.isReachable(step) && !model.isComplete(step))
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) {
                Button { model.asksStartOver = true } label: {
                    Label("Start Over…", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .help("Set up again from the first step")
                .disabled(!model.state.welcomed || model.isBusy)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
        } detail: {
            Group {
                switch model.selection {
                case .welcome: WelcomeView()
                case .computer: MacView()
                case .account: AccountView()
                case .device: DeviceView()
                case .install: InstallView()
                case .play: PlayView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.refreshAll() }
                    } label: {
                        if model.checking {
                            ProgressView().controlSize(.small).accessibilityLabel("Checking")
                        } else {
                            Label("Check Again", systemImage: "arrow.clockwise")
                        }
                    }
                    .help("Check everything again (⌘R)")
                    .disabled(model.isBusy || model.checking)
                }
            }
        }
        .navigationTitle("Brighter Pocket Companion")
        .sheet(isPresented: Bindable(WhatsNew.shared).isShown) {
            WhatsNewView(section: WhatsNew.shared.notes, version: WhatsNew.shared.version)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from Xcode, or days away.
            Task { await model.cameBack() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            Task { await model.cameBack() }
        }
        .confirmationDialog("Start over?", isPresented: $model.asksStartOver) {
            Button("Start Over", role: .destructive) { model.startOver() }
        } message: {
            StartOverMessage()
        }
        .task {
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await model.watchDevice()
            }
        }
        .task {
            // Unit tests host the app; they test the logic, not this Mac.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            await model.refreshAll()
            if model.state.welcomed { model.selection = model.firstIncompleteStep }
            // `-showStep install` on the command line opens a step directly (for screenshots).
            if let step = UserDefaults.standard.string(forKey: "showStep").flatMap(SetupStep.init(rawValue:)) { model.selection = step }
            // The app's own updates start with it (Updater); once after one, what changed.
            _ = Updater.shared
            WhatsNew.shared.showIfUpdated()
        }
    }
}

/// What Start Over does, wherever it is asked (here and in Settings).
struct StartOverMessage: View {
    @Environment(SetupModel.self) private var model
    var body: some View {
        Text("Everything is checked again from the first step, and your account and device are chosen again. Pocket and Brighter Shores stay on your \(model.deviceWord).")
    }
}

private struct SidebarRow: View {
    var step: SetupStep
    var status: StepStatus

    var body: some View {
        Label {
            Text(step.title)
        } icon: {
            switch status {
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .attention: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            case .current: Image(systemName: step.symbol)
            case .pending: Image(systemName: step.symbol).foregroundStyle(.tertiary)
            }
        }
        .accessibilityValue(status == .done ? "Done" : status == .attention ? "Needs attention" : "")
    }
}
