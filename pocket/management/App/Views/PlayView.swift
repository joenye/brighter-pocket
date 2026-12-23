import SwiftUI

struct PlayView: View {
    @Environment(SetupModel.self) private var model

    var body: some View {
        StepPage(step: .play, summary: "Pocket is on your \(model.deviceWord). The rest happens there, and you can unplug it.") {
            RenewalCallout()
            NumberedSteps(steps: Words.onThePhone(freeAccount: model.personalTeam))
            HStack {
                Button("Open Pocket on \(model.deviceWord)") { model.openOnDevice() }
                    .disabled(model.isBusy || !model.deviceConnected)
                if let job = model.lastJobs[.launch], job.isRunning, let hint = job.hint {
                    Text(hint).foregroundStyle(.secondary)
                }
            }
            if let job = model.lastJobs[.launch], job.failure != nil { JobPanel(job: job) }

            GroupBox("Keep it working") {
                VStack(alignment: .leading, spacing: 6) {
                    Label(model.personalTeam
                          ? "With a free Apple Account, Apple's signature lasts 7 days. Come back here once a week and click Renew Pocket on the Install step. The game and your settings stay."
                          : "Apple's signature lasts a year. Come back here before then and click Renew Pocket on the Install step. The game and your settings stay.",
                          systemImage: "calendar")
                    Label("Deleting Pocket from your \(model.deviceWord) also deletes the game. Installing it again over the top keeps it.", systemImage: "trash")
                }
                .foregroundStyle(.secondary)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("If something goes wrong") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("In Pocket, choose **Share Bug Report**: it is on the screen that says what went wrong, and in the settings. If Pocket doesn't open at all, save its log to this Mac instead.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Save Log…", action: saveLog)
                            .disabled(model.isBusy || !model.deviceConnected)
                        Link("What Works", destination: Links.compatibility)
                        Link("Report a Problem", destination: Links.issues)
                    }
                    if let job = model.lastJobs[.log] { JobPanel(job: job) }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func saveLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Brighter Pocket.log"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.saveLog(to: url)
    }
}
