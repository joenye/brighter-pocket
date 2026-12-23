import SwiftUI

struct WelcomeView: View {
    @Environment(SetupModel.self) private var model

    var body: some View {
        StepPage(step: .welcome,
                 summary: "Pocket plays Brighter Shores on your iPhone or iPad. This app checks that you have everything, builds Pocket on this Mac with your Apple Account, and installs it on your phone. Pocket then downloads the game from Steam.",
                 continueTitle: "Get Started") {
            HStack(alignment: .top, spacing: 20) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 12) {
                    Text("What you need").font(.title2.weight(.semibold))
                    Requirement(symbol: "hammer", title: "Xcode on this Mac",
                                detail: "Apple's free app for making apps. Get it from the App Store. It is a large download, so start it first.")
                    Requirement(symbol: "person.badge.key", title: "Your Apple Account",
                                detail: "The free one you already use for the App Store works. Pocket then needs renewing from this Mac once a week, which takes a few minutes. A paid Apple Developer Program membership ($99 a year) makes that once a year.")
                    Requirement(symbol: "iphone", title: "An iPhone or iPad, and a cable",
                                detail: "On iOS 17 or later, with about 2 GB free.")
                    Requirement(symbol: "gamecontroller", title: "Brighter Shores on Steam",
                                detail: "Your own copy. You sign in to Steam in Pocket, on your phone. This Mac needs neither Steam nor the game.")
                    if model.checkedMac && model.xcode == nil {
                        Button("Get Xcode") { NSWorkspace.shared.open(Toolchain.xcodeAppStore) }
                            .padding(.leading, 40)
                    }
                }
            }
            Credit()
        }
    }
}

/// Who makes Brighter Pocket and what it runs on: on the welcome step and in Settings.
struct Credit: View {
    var body: some View {
        Text("Brighter Pocket runs on Tolkara ([https://github.com/tolkara/tolkara](https://github.com/tolkara/tolkara)), a compatibility layer: like Wine or Proton, but for iOS. From Brighter Atlas ([https://brighteratlas.com](https://brighteratlas.com)). An independent open-source project, not affiliated with Apple, Valve or Fen Research.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Requirement: View {
    var symbol: String
    var title: String
    var detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
