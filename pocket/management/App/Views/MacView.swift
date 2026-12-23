import SwiftUI

struct MacView: View {
    @Environment(SetupModel.self) private var model

    var body: some View {
        StepPage(step: .computer, summary: "Pocket is built on this Mac with Xcode, Apple's free app for making apps. This step gets it ready. Everything here is free.") {
            Form {
                Section {
                    let macOS = ProcessInfo.processInfo.operatingSystemVersionString
                    CheckRow("macOS", detail: macOS, status: .ok)
                    xcodeRows
                    if model.xcode != nil {
                        CheckRow("Build helper", detail: model.xcodegen != nil ? "Installed." : "A small free tool the build uses. It installs by itself; if it does not, click Install.",
                                 status: model.xcodegen != nil ? .ok : (model.checkedMac ? .failed : .checking)) {
                            if model.xcodegen == nil {
                                Button("Install") { model.installXcodegen() }
                                    .disabled(model.isBusy)
                            }
                        }
                        CheckRow("Python 3", detail: model.python.map { "Version \($0)" } ?? "Comes with Xcode once it is set up.",
                                 status: model.python != nil ? .ok : (model.checkedMac ? .failed : .checking))
                    }
                    if let space = model.freeSpace {
                        CheckRow("Free space on this Mac", detail: "\(space.bytes) free. Pocket's build needs about 10 GB.",
                                 status: space > 10_000_000_000 ? .ok : .warning) {
                            if space <= 10_000_000_000 {
                                Button("Free Up Space") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!) }
                            }
                        }
                    }
                }
            }
            .pageForm()
            if let xcode = model.xcode, model.xcodeReady == false {
                Callout(.info, "Let Xcode finish setting itself up") {
                    NumberedSteps(steps: ["Click **Open Xcode**.",
                                          "If it asks, click **Agree** and type your Mac password.",
                                          "If it asks which platforms you want, tick **iOS** and click **Download**. Wait for it to finish.",
                                          "Come back here. This page notices by itself."])
                    HStack {
                        Button("Open Xcode") { NSWorkspace.shared.open(xcode.url) }
                            .buttonStyle(.borderedProminent)
                        Button("Check Again") { Task { await model.checkMac() } }
                    }
                }
            }
            if let job = model.lastJobs[.xcodegen] { JobPanel(job: job) }
        }
        .task {
            // Notice Xcode arriving and finishing its setup, without a click.
            while !Task.isCancelled && !model.isComplete(.computer) {
                try? await Task.sleep(for: .seconds(5))
                if !model.isBusy { await model.checkMac() }
            }
        }
        .task(id: model.xcodeReady) {
            // The build helper installs itself once Xcode is ready.
            if model.xcode != nil, model.xcodeReady == true, model.xcodegen == nil, !model.isBusy,
               model.lastJobs[.xcodegen]?.failure == nil {
                model.installXcodegen()
            }
        }
    }

    @ViewBuilder private var xcodeRows: some View {
        if let xcode = model.xcode {
            CheckRow("Xcode", detail: "Version \(xcode.version) at \(xcode.url.path)", status: .ok)
            CheckRow("Xcode is set up",
                     detail: model.xcodeReady == true ? "Ready." : "Xcode needs to finish setting itself up. See below.",
                     status: model.xcodeReady == true ? .ok : (model.xcodeReady == nil ? .checking : .failed))
        } else {
            CheckRow("Xcode", detail: model.checkedMac ? "Not installed yet. Click Get Xcode, then Get in the App Store. It is a large download, so it can take a while. This page notices when it is done." : nil,
                     status: model.checkedMac ? .failed : .checking) {
                if model.checkedMac {
                    Button("Get Xcode") { NSWorkspace.shared.open(Toolchain.xcodeAppStore) }
                    Button("Check Again") { Task { await model.checkMac() } }
                }
            }
        }
    }
}
