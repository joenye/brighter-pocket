import AppKit
import Observation

enum StepStatus { case done, attention, current, pending }

/// Everything the window shows: live checks of this Mac and the phone (SetupModel+Checks), what the player set up, and
/// the job that is running (SetupModel+Jobs).
@MainActor @Observable
final class SetupModel {
    var state = SetupState.load() { didSet { if state != oldValue { state.save() } } }
    var selection: SetupStep = .welcome

    /// Brighter Pocket's source, which this Mac builds.
    var source: SourceTree?
    var sourceError: String?

    // This Mac
    var xcode: XcodeInstallation?
    var xcodeReady: Bool?
    var sdkVersion: String?
    var python: String?
    var xcodegen: String?
    var freeSpace: Int64?
    var checkedMac = false

    // The Apple Account
    var teams: [DeveloperTeam] = []
    var scannedTeams = false
    /// Accounts signed in to Xcode.
    var xcodeAccounts = 0
    var teamProbeOpened = false
    var teamProbeError: String?
    /// When Apple's signature for the installed Pocket runs out.
    var profileExpiry: Date?

    // The iPhone or iPad
    var devices: [Device] = []
    var deviceError: String?
    var scannedDevices = false
    /// Nil until the device has said.
    var pocketOnDevice: Bool?
    /// Pocket on the device under another bundle ID (installed by hand, from Windows or with another team).
    var otherPockets: [String] = []

    // Jobs
    var job: Job?
    var lastJobs: [Job.Kind: Job] = [:]

    // Checking everything
    var checking = false
    var checkAgain = false
    /// When everything was last checked; nil until the first time.
    var checkedAll: Date?
    /// The question before starting over is open.
    var asksStartOver = false

    init() {
        if state.welcomed { selection = firstIncompleteStep }
    }

    // MARK: What holds

    var isBusy: Bool { job?.isRunning == true }

    var selectedDevice: Device? { devices.first { $0.id == state.device } }
    var deviceConnected: Bool { selectedDevice?.available == true }
    /// "iPad" or "iPhone": what the player connected, in the words of every page.
    var deviceWord: String { selectedDevice?.type ?? state.deviceType ?? "iPhone" }
    var deviceName: String { selectedDevice?.name ?? state.deviceName ?? "your \(deviceWord)" }

    /// A free Personal Team: its signature lasts seven days, and it cannot sign every capability.
    var personalTeam: Bool { state.team?.kind == .free }

    /// iOS on the device must not be newer than the SDK Xcode builds with.
    var xcodeTooOldForDevice: Bool {
        guard let device = selectedDevice, let sdk = sdkVersion, let major = Int(sdk.split(separator: ".").first ?? "") else { return false }
        return device.osMajor > major
    }

    /// Pocket was installed from here on the chosen device, by this version or an older one: the next install renews it.
    var isInstalled: Bool {
        guard let installed = state.installed else { return false }
        return installed.device == state.device && installed.bundleID == state.effectiveBundleID
    }

    /// Pocket on the chosen device is this version, signed by the chosen team, and not about to stop opening.
    var installIsCurrent: Bool {
        isInstalled && state.installed?.commit == source?.identity && state.installed?.team == state.team?.id && !renewalDue
    }

    /// The installed Pocket needs renewing now. (By the last check's time too, so that a window left open for days says it.)
    var renewalDue: Bool { state.installed != nil && Self.renewalDue(expiry: profileExpiry, now: max(Date(), checkedAll ?? .distantPast)) }

    /// Apple's signature runs out within two days (or has): the app is renewed before it stops opening.
    nonisolated static func renewalDue(expiry: Date?, now: Date = Date()) -> Bool {
        guard let expiry else { return false }
        return expiry.timeIntervalSince(now) < Double(Words.shared.renewWithinDays) * 86400
    }

    // MARK: Steps

    func isComplete(_ step: SetupStep) -> Bool {
        switch step {
        case .welcome: return state.welcomed
        case .computer: return xcode != nil && xcodeReady == true && xcodegen != nil && python != nil
        case .account: return state.team.map { $0.kind != .expired } ?? false
        case .device:
            // Unplugged, with nothing left to install, it is done with: playing needs no cable.
            guard let device = selectedDevice, device.available else { return installIsCurrent }
            return device.paired && device.developerMode == true
        case .install: return installIsCurrent
        case .play: return false
        }
    }

    private func before(_ step: SetupStep) -> ArraySlice<SetupStep> { SetupStep.allCases.prefix { $0 != step } }

    /// A step can be opened once every step before it is complete.
    func isReachable(_ step: SetupStep) -> Bool { before(step).allSatisfy(isComplete) }

    var firstIncompleteStep: SetupStep { SetupStep.allCases.first { !isComplete($0) } ?? .play }

    func status(_ step: SetupStep) -> StepStatus {
        if isComplete(step) { return .done }
        if !isReachable(step) { return .pending }
        return needsAttention(step) ? .attention : .current
    }

    private func needsAttention(_ step: SetupStep) -> Bool {
        switch step {
        case .computer: return checkedMac
        case .account: return scannedTeams
        case .device: return scannedDevices
        case .install: return lastJobs[.install]?.failure != nil
        case .welcome, .play: return false
        }
    }

    var next: SetupStep? { SetupStep.allCases.drop { $0 != selection }.dropFirst().first }
    var previous: SetupStep? { before(selection).last }

    func goNext() {
        if selection == .welcome { state.welcomed = true }
        if let next, isComplete(selection) { selection = next }
    }

    /// From the first step, with nothing taken as done: the choices are forgotten and everything is checked again.
    func startOver() {
        guard !isBusy else { return }
        let sourceOverride = state.sourceOverride
        state = SetupState()
        state.sourceOverride = sourceOverride
        // The team chosen in the Team Check project is a choice too.
        try? FileManager.default.removeItem(at: TeamProbe.folder)
        (teams, scannedTeams, xcodeAccounts, teamProbeOpened, teamProbeError, profileExpiry) = ([], false, 0, false, nil, nil)
        (xcode, xcodeReady, sdkVersion, python, xcodegen, freeSpace, checkedMac) = (nil, nil, nil, nil, nil, nil, false)
        (devices, deviceError, scannedDevices, pocketOnDevice, otherPockets) = ([], nil, false, nil, [])
        lastJobs = [:]
        selection = .welcome
        Task { await refreshAll() }
    }
}
