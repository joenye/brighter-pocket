import SwiftUI

struct InstallView: View {
    @Environment(SetupModel.self) private var model

    var body: some View {
        StepPage(step: .install, summary: "This Mac builds Pocket with your Apple Account and installs it on your \(model.deviceWord).") {
            RenewalCallout()
            AdoptCallout()
            if model.installIsCurrent, let installed = model.state.installed {
                Form {
                    Section {
                        CheckRow("Pocket is on \(model.deviceName)",
                                 detail: "Installed \(installed.date.formatted(date: .abbreviated, time: .shortened)).", status: .ok)
                        if let expiry = model.profileExpiry {
                            CheckRow("It opens until \(expiry.formatted(date: .long, time: .omitted))",
                                     detail: model.personalTeam
                                        ? "With a free Apple Account, Apple's signature lasts 7 days. Renew Pocket here once a week. The game and your settings stay."
                                        : "Renew Pocket here before then. The game and your settings stay.", status: .ok)
                        }
                    }
                }
                .pageForm()
            } else if !model.isInstalled {
                Text("The first build takes a few minutes. If Pocket is on your \(model.deviceWord) already, its game and settings stay.")
                    .foregroundStyle(.secondary)
            }
            if let job = model.lastJobs[.install] { JobPanel(job: job) }
            if !model.isBusy, !model.renewalDue {
                HStack {
                    InstallButton(prominent: !model.installIsCurrent)
                    if !model.deviceConnected {
                        Text("Connect your \(model.deviceWord) and unlock it first.").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Install Pocket, or Renew Pocket once it is there: the same work.
private struct InstallButton: View {
    @Environment(SetupModel.self) private var model
    var prominent: Bool

    var body: some View {
        let button = Button(model.isInstalled ? "Renew Pocket" : "Install Pocket") {
            model.selection = .install
            model.installPocket()
        }
        .controlSize(.large)
        .disabled(model.isBusy || !model.deviceConnected)
        if prominent { button.buttonStyle(.borderedProminent) } else { button }
    }
}

/// Pocket's signature runs out within two days, or has: a banner with the one button that fixes it.
struct RenewalCallout: View {
    @Environment(SetupModel.self) private var model

    var body: some View {
        if model.renewalDue, let expiry = model.profileExpiry {
            Callout(.warning, expiry < Date() ? "Pocket no longer opens: renew it" : "Pocket stops opening on \(expiry.formatted(date: .complete, time: .omitted))",
                    message: "Apple's signature \(expiry < Date() ? "has run out" : "is running out")\(model.personalTeam ? " (it lasts 7 days with a free Apple Account)" : ""). Connect your \(model.deviceWord), unlock it, and click Renew Pocket. The game and your settings stay.") {
                InstallButton(prominent: true)
            }
        }
    }
}

/// Offers to go on with a Pocket that is already on the device under another bundle ID.
private struct AdoptCallout: View {
    @Environment(SetupModel.self) private var model

    var body: some View {
        if model.pocketOnDevice == false, let other = model.otherPockets.first {
            Callout(.info, "Pocket is already on \(model.deviceName)",
                    message: "Use that one to keep its game and settings: the next install goes over it. Otherwise this adds a second one, which downloads the game again.") {
                Button("Use That One") { model.adopt(other) }
            }
        }
    }
}
