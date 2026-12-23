import AppKit

/// The work that takes a while, one at a time, each shown as it goes (JobPanel).
extension SetupModel {
    private func start(_ kind: Job.Kind, title: String, phase: String, _ work: @escaping @MainActor (Job) async throws -> Void) {
        guard !isBusy else { return }
        let job = Job(kind: kind, title: title, phase: phase)
        self.job = job
        lastJobs[kind] = job
        job.task = Task { @MainActor in
            do {
                try await work(job)
            } catch is CancellationError {
                job.failure = Job.stopped
            } catch {
                job.failure = error.localizedDescription
                job.diagnosis = Diagnoser.diagnose(job.output + "\n" + error.localizedDescription, source: source?.root, freeTeam: self.personalTeam)
            }
            if Task.isCancelled && job.failure == nil { job.failure = Job.stopped }
            job.finished = Date()
            job.hint = nil
            job.detail = nil
            if self.job === job { self.job = nil }
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func cancelJob() { job?.task?.cancel() }

    func installXcodegen() {
        start(.xcodegen, title: "Installing the build helper", phase: "Installing the build helper…") { job in
            try await Toolchain.installXcodegen(line: job.sink())
            await self.checkMac()
        }
    }

    func pair(_ device: Device) {
        guard let xcode else { return }
        start(.pair, title: "Pairing", phase: "Waiting for you to tap Trust on \(device.name)…") { job in
            job.hint = "Unlock your \(device.type) and tap Trust, then enter its passcode."
            try await Devices.pair(device, xcode: xcode)
            await self.refreshDevices()
        }
    }

    func openOnDevice() {
        guard let xcode, let device = selectedDevice, let bundleID = state.effectiveBundleID else { return }
        start(.launch, title: "Opening Pocket", phase: "Opening Pocket on \(device.name)…") { job in
            job.hint = "Unlock your \(self.deviceWord)."
            try await Devices.launch(bundleID: bundleID, on: device, xcode: xcode)
            job.phase = "Pocket is open on \(device.name)."
        }
    }

    /// Saves the log of Pocket's last start, for a problem report when Pocket cannot share its own.
    func saveLog(to url: URL) {
        guard let xcode, let device = selectedDevice, let bundleID = state.effectiveBundleID else { return }
        start(.log, title: "Saving the log", phase: "Copying the log from \(device.name)…") { job in
            try await Devices.copy("Documents/native-guest.log", to: url, bundleID: bundleID, device: device, xcode: xcode)
            job.phase = "Saved \(url.lastPathComponent)."
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: Installing

    /// Builds Pocket with the player's team, installs it over any that is there, and gives it the key it signs the game
    /// with (tools/install.sh). Renewing is the same: Xcode signs it afresh.
    func installPocket() {
        let renews = isInstalled
        start(.install, title: renews ? "Renewing Pocket" : "Installing Pocket", phase: "Preparing…") { job in
            try await self.performInstall(job)
            job.phase = "Pocket is on your \(self.deviceWord)."
            self.selection = .play
        }
    }

    private func performInstall(_ job: Job) async throws {
        guard let xcode else { throw SetupError(message: "Xcode is needed.") }
        if source == nil { await prepareSource() }
        guard let source else { throw SetupError(message: sourceError ?? "No Brighter Pocket source.") }
        // The build helper, if the This Mac step has not installed it yet.
        if Toolchain.xcodegen == nil {
            job.phase = "Installing the build helper…"
            try await Toolchain.installXcodegen(line: job.sink())
            await checkMac()
        }
        job.phase = "Building Pocket for your \(deviceWord)…"
        job.hint = "The first build takes a few minutes. Keep your \(deviceWord) connected and unlocked."
        let watcher = watchBuild(job, logs: source.root.appendingPathComponent("logs"))
        defer { watcher.cancel() }
        do {
            try await build(job, source: source, xcode: xcode)
        } catch let error as CommandError where !personalTeam && Self.isPersonalTeamRefusal(error.result.output) {
            // A team not known to be free turned out to be: build again without what it cannot sign.
            if var team = state.team { (team.kind, team.evidence) = (.free, "Xcode: a Personal Team"); state.team = team }
            job.phase = "Building Pocket for a free Apple Account…"
            try await build(job, source: source, xcode: xcode)
        }
        let values = try environmentValues()
        state.installed = .init(commit: source.identity, team: values.team, bundleID: values.bundleID, device: values.device, date: Date())
        // The build proved the membership; remember it.
        if var team = state.team, team.kind == .unknown { (team.kind, team.evidence) = (.paid, "Built Brighter Pocket"); state.team = team }
        pocketOnDevice = true
        scanMembership()
    }

    private func build(_ job: Job, source: SourceTree, xcode: XcodeInstallation) async throws {
        try LocalEnv.write(try environmentValues(), to: source)
        let sink = job.sink(), word = deviceWord
        try await Shell.check("/bin/bash", [source.root.appendingPathComponent("tools/install.sh").path],
                              environment: Toolchain.environment(xcode: xcode), directory: source.root) { line in
            sink(line)
            // tools/give_signing_identity.sh: macOS asks to let it use the signing key.
            guard line.hasPrefix("Giving Brighter Pocket your developer identity") else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                job.phase = "Letting your \(word) sign the game…"
                job.hint = "Your Mac asks to let export_signing_identity use a key in your keychain. Type your Mac password and click Allow. Your \(word) needs it to start the game and its updates; the key stays on your own devices."
                job.detail = nil
            } }
        }
    }

    /// Shows what Xcode is doing, once a second, until cancelled.
    private func watchBuild(_ job: Job, logs: URL) -> Task<Void, Never> {
        let started = Date()
        return Task { @MainActor in
            while !Task.isCancelled {
                if let activity = BuildActivity.current(logs: logs, since: started) { job.detail = activity }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// local.env for the current choices.
    private func environmentValues() throws -> LocalEnv.Values {
        guard let team = state.team, let bundleID = state.effectiveBundleID else { throw SetupError(message: "Choose your Apple Account's team first.") }
        guard let device = state.device else { throw SetupError(message: "Choose your \(deviceWord) first.") }
        return LocalEnv.Values(team: team.id, bundleID: bundleID, device: device, signing: team.kind == .free ? "personal" : "")
    }

    /// Xcode's refusal of a capability for a free Personal Team (the tunnel, extended virtual addressing).
    nonisolated static func isPersonalTeamRefusal(_ output: String) -> Bool {
        ["Personal development teams", "does not support the Network Extensions capability", "Personal Team"]
            .contains { output.localizedCaseInsensitiveContains($0) }
    }
}
