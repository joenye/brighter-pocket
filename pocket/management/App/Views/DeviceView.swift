import SwiftUI

struct DeviceView: View {
    @Environment(SetupModel.self) private var model

    var body: some View {
        StepPage(step: .device, summary: "Pocket is installed on your iPhone or iPad from this Mac. Connect it with a cable for setup. Afterwards it works on its own.") {
            if model.devices.filter(\.available).count > 1 || (model.state.device != nil && model.selectedDevice == nil && !model.devices.isEmpty) {
                Picker("Device", selection: Binding(get: { model.state.device ?? "" },
                                                    set: { id in if let device = model.devices.first(where: { $0.id == id }) { model.chooseDevice(device) } })) {
                    ForEach(model.devices) { device in
                        Text("\(device.name) (\(device.model))\(device.available ? "" : ", not connected")").tag(device.id)
                    }
                }
                .frame(maxWidth: 420)
            }
            Form {
                Section {
                    let device = model.selectedDevice
                    CheckRow("Connected",
                             detail: device.map { "\($0.name), \($0.model), \($0.isIPad ? "iPadOS" : "iOS") \($0.osVersion)\($0.available && !$0.wired ? ", over the network. A cable is faster." : "")" }
                                ?? "Connect your iPad or iPhone to this Mac with a cable and unlock it.",
                             status: device?.available == true ? .ok : (model.scannedDevices ? .waiting : .checking))
                    CheckRow("Trusts this Mac",
                             detail: device?.paired == true ? nil : "Unlock your \(model.deviceWord). When it asks whether to trust this computer, tap Trust and enter its passcode.",
                             status: device?.paired == true ? .ok : .waiting) {
                        if let device, device.available, !device.paired {
                            Button("Ask \(model.deviceWord) to Trust") { model.pair(device) }
                                .disabled(model.isBusy)
                        }
                    }
                    CheckRow("Developer Mode", detail: developerModeDetail(device), status: device?.developerMode == true ? .ok : .waiting)
                    if let device, device.isIPad == false {
                        CheckRow("Playing on iPhone",
                                 detail: "Use the buttons in the corner of the screen: the keyboard, the trackpad, and the gear for settings. A Bluetooth keyboard and mouse also work. Played on an iPhone with iOS 27.2.",
                                 status: .ok)
                    }
                    if model.xcodeTooOldForDevice, let device {
                        CheckRow("Xcode is older than \(device.isIPad ? "iPadOS" : "iOS") \(device.osVersion)",
                                 detail: "Update Xcode in the App Store so that it can install apps on this \(model.deviceWord).", status: .failed) {
                            Button("Update Xcode") { NSWorkspace.shared.open(Toolchain.xcodeAppStore) }
                        }
                    }
                }
            }
            .pageForm()

            if let device = model.selectedDevice, device.paired, device.developerMode == false {
                Callout(.info, "Turn on Developer Mode") {
                    NumberedSteps(steps: ["On your \(model.deviceWord), open **Settings**, then **Privacy & Security**.",
                                          "Scroll to the bottom and tap **Developer Mode**. Turn it on.",
                                          "Tap **Restart**. Your \(model.deviceWord) says Developer Mode lowers its security: that is Apple's standard wording. It only lets apps you built yourself run.",
                                          "After the restart, unlock it, tap **Turn On**, and type your passcode.",
                                          "This page notices by itself when it is done."])
                    Link("Apple's guide to Developer Mode", destination: Links.developerMode)
                    Text("Don't see Developer Mode?").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    NumberedSteps(steps: ["Keep your \(model.deviceWord) connected and unlocked.",
                                          "Click **Open Xcode**, then choose **Window > Devices and Simulators** in the menu bar.",
                                          "Wait until your \(model.deviceWord) shows there, then look in **Settings > Privacy & Security** again."])
                    Button("Open Xcode") { if let xcode = model.xcode { NSWorkspace.shared.open(xcode.url) } }
                }
            }
            if let error = model.deviceError, model.devices.isEmpty {
                Text(error).font(.callout).foregroundStyle(.secondary)
            }
            if let job = model.lastJobs[.pair], job.failure != nil || job.isRunning { JobPanel(job: job) }
        }
        .task {
            // Watch it while this page is open, so each change shows by itself.
            while !Task.isCancelled {
                await model.refreshDevices()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func developerModeDetail(_ device: Device?) -> String? {
        switch device?.developerMode {
        case true: return nil
        case false: return "Needed to run apps you build yourself. See below."
        default: return "Shown once the \(model.deviceWord) trusts this Mac."
        }
    }
}
