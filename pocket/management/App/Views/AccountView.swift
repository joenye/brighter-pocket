import SwiftUI

struct AccountView: View {
    @Environment(SetupModel.self) private var model
    @State private var teamID = ""
    @State private var showManual = false

    private var paid: [DeveloperTeam] { model.teams.filter { $0.kind == .paid } }

    var body: some View {
        StepPage(step: .account,
                 summary: "Pocket is built and signed with your own Apple Account, the one you use for the App Store. A free account works: Apple's signature then lasts 7 days, so you renew Pocket from this Mac once a week. It takes a few minutes.") {
            if !model.scannedTeams {
                CheckRow("Looking for your developer account…", status: .checking)
            } else if let team = model.state.team, team.kind == .free {
                Callout(.success, "Using your free Apple Account",
                        message: "Pocket will be built with \(team.name). It works for 7 days at a time: once a week, connect your \(model.deviceWord) and renew it from this app. Your game and settings stay.")
            } else if let team = model.state.team, team.kind == .paid || team.kind == .unknown {
                Callout(team.kind == .paid ? .success : .info,
                        team.kind == .paid ? "You have a paid membership" : "Your account will be checked when Pocket is built",
                        message: team.kind == .paid
                            ? "Pocket will be built with \(team.name)."
                            : "The first build checks it with Apple. If the membership turns out to be a free one, that is fine: the build carries on the free way.")
            } else if !paid.isEmpty {
                Callout(.info, "Choose the team to build with", message: "This Mac knows several teams with a paid membership.")
            } else if model.teams.contains(where: { $0.kind == .free }) {
                Callout(.info, "Choose your account below",
                        message: "Click Use This Team next to your name. A free account (Personal Team) works: Pocket then needs renewing from this Mac once a week.")
            } else if model.teams.contains(where: { $0.kind == .expired }) {
                Callout(.error, "Your membership seems to have expired",
                        message: "Renew it at developer.apple.com, then check again.") {
                    HStack {
                        Link("Open Your Developer Account", destination: Links.membership)
                        Button("Check Again") { model.scanMembership() }
                    }
                }
            } else if model.xcodeAccounts == 0 {
                Callout(.warning, "Sign in to Xcode with your Apple Account",
                        message: "Xcode builds Pocket with your Apple Account, so it needs to be signed in. The free account you already use for the App Store works.") {
                    NumberedSteps(steps: ["Click **Open Xcode** below.",
                                          "In the menu bar, choose **Xcode > Settings**, then click **Apple Accounts**.",
                                          "Click **+** at the bottom left, choose **Apple Account**, and sign in. If your iPhone shows a code, type it in.",
                                          "Come back here. This page notices by itself."])
                    HStack {
                        if let xcode = model.xcode {
                            Button("Open Xcode") { NSWorkspace.shared.open(xcode.url) }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button("Get Xcode") { NSWorkspace.shared.open(Toolchain.xcodeAppStore) }
                                .buttonStyle(.borderedProminent)
                        }
                        Button("Check Again") { model.scanMembership() }
                    }
                }
                optionalMembership
            } else {
                Callout(.info, "One more step: choose your name in Xcode",
                        message: "Xcode is signed in, but it only remembers your account here once it has used it. Choose it once in a small empty project, and this page picks it up.") {
                    NumberedSteps(steps: ["Click **Choose Team in Xcode**. It opens Team Check, a small empty project made for this. Nothing is built.",
                                          "In Xcode, click **Team Check** at the top of the left column, then the **Signing & Capabilities** tab.",
                                          "In the **Team** menu, choose your name. With a free account it says **(Personal Team)**, and that is fine.",
                                          "Come back here. This page picks it up by itself."])
                    HStack {
                        Button("Choose Team in Xcode") { model.openTeamProbe() }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.xcode == nil)
                        Button("Check Again") { model.scanMembership() }
                    }
                    if let error = model.teamProbeError {
                        Text(error).font(.callout).foregroundStyle(.red)
                    } else if model.teamProbeOpened {
                        Text("Waiting for your choice in Team Check…").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }

            if !model.teams.isEmpty {
                Form {
                    Section("Teams on this Mac") {
                        ForEach(model.teams) { team in
                            CheckRow(team.name, detail: description(team.kind),
                                     status: team.kind == .paid || team.kind == .free ? .ok : team.kind == .unknown ? .warning : .failed) {
                                if team.kind != .expired {
                                    if model.state.team?.id == team.id {
                                        Text("Selected").foregroundStyle(.secondary)
                                    } else {
                                        Button("Use This Team") { model.chooseTeam(team) }
                                    }
                                }
                            }
                        }
                    }
                }
                .pageForm()
            }

            if model.scannedTeams {
                DisclosureGroup("I have a paid membership, but it is not listed", isExpanded: $showManual) {
                    VStack(alignment: .leading, spacing: 8) {
                        teamIDHelp
                        teamEntry
                    }
                    .padding(.top, 6)
                }
            }
        }
        .task {
            // Xcode may save its team list while this page is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if model.state.team == nil || model.state.team?.kind == .unknown { model.scanMembership() }
            }
        }
    }

    /// A paid membership, as an option, not a requirement.
    private var optionalMembership: some View {
        HStack(spacing: 6) {
            Text("Optional: a paid Apple Developer Program membership ($99 a year, paid to Apple) means renewing once a year instead of every week.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Link("About it", destination: Links.enroll).font(.callout)
        }
    }

    private var teamIDHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            NumberedSteps(steps: ["Open your Apple Developer account and sign in with the Apple Account of your membership.",
                                  "Under **Membership details**, copy the **Team ID**: 10 letters and digits.",
                                  "Paste it here and click **Use Team ID**. The first build confirms your membership with Apple."])
            Link(destination: Links.membershipDetails) {
                Label("Open Membership Details on developer.apple.com", systemImage: "arrow.up.right.square")
            }
        }
    }

    private var teamEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Team ID", text: $teamID, prompt: Text("Team ID, 10 letters and digits"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                    .onSubmit(useTyped)
                Button("Use Team ID", action: useTyped)
                    .disabled(MembershipScanner.teamID(fromTyped: teamID) == nil)
            }
            Text("Xcode must be signed in to the same account: it signs Pocket.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func useTyped() {
        model.enterTeam(teamID)
        showManual = false
    }

    private func description(_ kind: DeveloperTeam.Kind) -> String {
        switch kind {
        case .paid: "Paid membership: renewed once a year"
        case .free: "Free account: renewed once a week"
        case .expired: "Expired"
        case .unknown: "Not yet confirmed"
        }
    }
}
