import AppKit

/// What this Mac and the phone say, asked again whenever it may have changed.
extension SetupModel {
    /// Everything, from the start. Asked for during a check, it goes round once more.
    func refreshAll() async {
        guard !isBusy else { return }
        guard !checking else { checkAgain = true; return }
        checking = true
        repeat {
            checkAgain = false
            await prepareSource()
            scanMembership()
            await checkMac()
            await refreshDevices()
            await checkPocketOnDevice()
        } while checkAgain
        checking = false
        checkedAll = Date()
    }

    /// The window is in front again, or the Mac woke: what held before may not any more (Xcode updated or removed, the
    /// team gone, Pocket deleted from the phone, its signature running out). Everything is checked again, and the window
    /// goes back to the first step that no longer holds.
    func cameBack() async {
        guard let last = checkedAll, Date().timeIntervalSince(last) > 10, !checking, !isBusy else { return }
        let held = SetupStep.allCases.filter(isComplete)
        await refreshAll()
        guard !isBusy else { return }
        if let lost = Self.lost(held: held, holds: isComplete, unplugged: state.device != nil && !deviceConnected, open: selection) { selection = lost }
    }

    /// The first step before the open one that held and no longer does. A phone that is only unplugged is not one: the
    /// page that needs it says so.
    nonisolated static func lost(held: [SetupStep], holds: (SetupStep) -> Bool, unplugged: Bool, open: SetupStep) -> SetupStep? {
        SetupStep.allCases.prefix { $0 != open }.first { held.contains($0) && !holds($0) && !($0 == .device && unplugged) }
    }

    /// The phone comes and goes while a page that uses it is open: they notice by themselves.
    func watchDevice() async {
        guard [.install, .play].contains(selection), checkedAll != nil, !checking, xcode != nil, !isBusy, NSApp.isActive else { return }
        await refreshDevices()
    }

    func prepareSource() async {
        do {
            source = try await Workspace.prepare(overridePath: state.sourceOverride)
            sourceError = nil
        } catch {
            source = nil
            sourceError = error.localizedDescription
        }
    }

    // MARK: This Mac

    func checkMac() async {
        xcode = Toolchain.findXcode()
        xcodegen = Toolchain.xcodegen
        freeSpace = Toolchain.freeSpace(at: AppPaths.support)
        if let xcode {
            xcodeReady = await Toolchain.firstLaunchDone(xcode)
            sdkVersion = await Toolchain.iosSDKVersion(xcode)
        } else {
            xcodeReady = nil
            sdkVersion = nil
        }
        python = await Toolchain.pythonVersion(xcode)
        checkedMac = true
    }

    // MARK: The Apple Account

    func scanMembership() {
        let scan = MembershipScanner.scan()
        teams = scan.teams
        xcodeAccounts = scan.xcodeAccounts
        if let team = state.team, let bundleID = state.effectiveBundleID {
            profileExpiry = MembershipScanner.expiry(team: team.id, bundleID: bundleID, in: MembershipScanner.provisioningProfiles())
        }
        scannedTeams = true
        guard let chosen = state.team, !Self.isGone(chosen, known: teams) else {
            state.team = nil
            if let team = Self.onlyChoice(teams, chosenInXcode: scan.chosenInXcode) { chooseTeam(team) }
            return
        }
        // Keep the chosen team current.
        if let fresh = teams.first(where: { $0.id == chosen.id }), chosen.kind != .unknown || fresh.kind != .unknown { state.team = fresh }
    }

    /// The chosen team is in nothing Xcode or the keychain keeps (signed out, its certificate gone): not one to build
    /// with. One typed in by hand never was.
    nonisolated static func isGone(_ chosen: DeveloperTeam, known: [DeveloperTeam]) -> Bool {
        chosen.evidence != DeveloperTeam.typedIn && !known.contains { $0.id == chosen.id }
    }

    /// The team to build with, when there is no question which: the only paid one, else the one chosen in Xcode for us
    /// (the first build confirms it), else the only free one.
    nonisolated static func onlyChoice(_ teams: [DeveloperTeam], chosenInXcode: [String]) -> DeveloperTeam? {
        let paid = teams.filter { $0.kind == .paid }, free = teams.filter { $0.kind == .free }
        if !paid.isEmpty { return paid.count == 1 ? paid[0] : nil }
        if chosenInXcode.count == 1, let chosen = teams.first(where: { $0.id == chosenInXcode[0] && $0.kind == .unknown }) { return chosen }
        return free.count == 1 && !teams.contains { $0.kind == .unknown } ? free[0] : nil
    }

    func chooseTeam(_ team: DeveloperTeam) {
        state.team = team
    }

    /// A team ID typed in by the player, checked for real by the first build.
    func enterTeam(_ typed: String) {
        guard let id = MembershipScanner.teamID(fromTyped: typed) else { return }
        state.team = teams.first { $0.id == id } ?? DeveloperTeam(id: id, name: "Team \(id)", kind: .unknown, evidence: DeveloperTeam.typedIn)
    }

    /// Opens the Team Check project in Xcode, so the player can choose their team in its Signing & Capabilities editor
    /// (see TeamProbe).
    func openTeamProbe() {
        guard let xcode else { return }
        do {
            let project = try TeamProbe.create()
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([project], withApplicationAt: xcode.url, configuration: configuration) { _, error in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.teamProbeError = error?.localizedDescription }
                }
            }
            teamProbeOpened = true
            teamProbeError = nil
        } catch {
            teamProbeError = error.localizedDescription
        }
    }

    // MARK: The iPhone or iPad

    func refreshDevices() async {
        guard let xcode else {
            devices = []
            deviceError = "Xcode is needed to talk to your \(deviceWord)."
            return
        }
        do {
            devices = try await Devices.list(xcode: xcode)
            deviceError = nil
        } catch {
            devices = []   // (what they were a moment ago says nothing now)
            deviceError = error.localizedDescription
        }
        scannedDevices = true
        let connected = devices.filter(\.available)
        if state.device == nil, connected.count == 1 { chooseDevice(connected[0]) }
        if let device = selectedDevice { (state.deviceName, state.deviceType) = (device.name, device.type) }
    }

    func chooseDevice(_ device: Device) {
        (state.device, state.deviceName, state.deviceType) = (device.id, device.name, device.type)
        (pocketOnDevice, otherPockets) = (nil, [])
    }

    /// Whether Pocket is still on the device. One that does not answer (locked, or gone meanwhile) says nothing.
    func checkPocketOnDevice() async {
        guard let xcode, let device = selectedDevice, device.available, device.paired, let bundleID = state.effectiveBundleID,
              let found = await Devices.pockets(on: device, bundleID: bundleID, xcode: xcode),
              device.id == state.device, bundleID == state.effectiveBundleID, !isBusy else { return }
        otherPockets = found.filter { $0 != bundleID }
        pocketOnDevice = found.contains(bundleID)
        // Deleted there: it is to be installed again.
        if pocketOnDevice == false, state.installed?.device == device.id, state.installed?.bundleID == bundleID { state.installed = nil }
    }

    /// Goes on with the Pocket already on the device: its game, sign-in and settings stay, and the next build installs
    /// over it under the same ID.
    func adopt(_ bundleID: String) {
        state.bundleID = bundleID
        otherPockets.removeAll { $0 == bundleID }
        pocketOnDevice = true
    }
}
