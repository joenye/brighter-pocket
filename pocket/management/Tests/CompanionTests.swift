import XCTest
@testable import Tolkara_Management

/// The release notes it carries, and its own updates.
final class UpdateTests: XCTestCase {
    func testChangelogSections() {
        let text = """
        # Changelog

        Intro text.

        ## [Unreleased]

        ## [0.2.0] - 2026-12-01

        ### Added

        - One thing, which goes on
          over two lines.
        - Another.

        ## [0.1.0] - 2026-11-20

        ### Fixed

        - A fix.

        [0.2.0]: https://example.com
        """
        let sections = ChangelogSection.parse(text)
        XCTAssertEqual(sections.map(\.version), ["0.2.0", "0.1.0"])
        XCTAssertEqual(sections[0].date, "2026-12-01")
        XCTAssertEqual(sections[0].lines, ["### Added", "- One thing, which goes on over two lines.", "- Another."])
        XCTAssertEqual(sections[1].lines, ["### Fixed", "- A fix."])
    }

    func testTheChangelogHasThisVersion() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"), "the app carries CHANGELOG.md")
        let sections = ChangelogSection.parse(try String(contentsOf: url, encoding: .utf8))
        let version = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        if version.first?.isNumber == true, version != "0.0" {
            XCTAssertTrue(sections.contains { $0.version == version && !$0.lines.isEmpty }, "CHANGELOG.md has notes for \(version)")
        }
    }

    func testSparkleKeys() {
        XCTAssertTrue(Updater.isEdKey("pfIShU4dEXqPd5ObYNfDBiQWcXozk7estwzTnF9BamQ="))
        XCTAssertFalse(Updater.isEdKey(""))
        XCTAssertFalse(Updater.isEdKey("$(POCKET_SPARKLE_PUBLIC_KEY)"))
        XCTAssertFalse(Updater.isEdKey("c2hvcnQ="))
    }

    @MainActor func testUpdatesAreOffWhileTestsHostTheApp() {
        XCTAssertFalse(Updater.shared.isAvailable)
    }
}

/// What it says (words.json), and which failure is which.
final class WordsTests: XCTestCase {
    private func title(_ output: String) -> String? { Diagnoser.diagnose(output, source: nil)?.title }

    func testKnownFailures() {
        XCTAssertEqual(Diagnoser.diagnose("error: Personal development teams, including \"Me\", do not support the Network Extensions capability.", source: nil)?.step, .account)
        XCTAssertEqual(title("ERROR: The device is locked.\n device is locked"), "Your iPhone or iPad is locked")
        XCTAssertEqual(title("SIGNING KEY NOT GIVEN"), "Pocket didn't get its signing key")
        // (the key needs the device too: a device that locked or went away is the cause then)
        XCTAssertEqual(title("ERROR: The device is locked\nCOPY FAILED: keep the device connected and unlocked\nSIGNING KEY NOT GIVEN"), "Your iPhone or iPad is locked")
        XCTAssertEqual(title("COPY FAILED: keep the device connected and unlocked\nSIGNING KEY NOT GIVEN"), "The connection to your iPhone or iPad dropped")
        XCTAssertNil(title("something unexpected"))
    }

    func testNarrowCausesComeFirst() {
        // A free account's log names "Personal Team" whatever went wrong: the narrow cause wins.
        XCTAssertEqual(title("error: Personal Team \"Me\": The maximum number of apps for free development profiles has been reached."),
                       "Your free Apple Account has 3 apps already")
        XCTAssertEqual(title("Your maximum App ID limit has been reached. You may create up to 10 App IDs every 7 days."),
                       "Apple's weekly limit for new apps is reached")
        XCTAssertEqual(Diagnoser.diagnose("iOS 27.2 is not installed. To use with Xcode, first download and install the platform", source: nil)?.step, .computer)
        XCTAssertEqual(Diagnoser.diagnose("error: Provisioning profile \"iOS Team Provisioning Profile\" has expired.", source: nil)?.step, .install)
        XCTAssertEqual(title("The app has not been explicitly trusted by the user."), "Your iPhone or iPad doesn't trust your Apple Account yet")
    }

    func testAFreeTeamIsNotToldItIsFree() {
        let refusal = "error: Personal development teams, including \"Me\", do not support the Network Extensions capability."
        XCTAssertNil(Diagnoser.diagnose(refusal, source: nil, freeTeam: true))
    }

    func testOnlyThisCompanionsProblems() {
        XCTAssertNil(title("error sending request"), "the one for Windows signs in to Apple itself")
        let text = Diagnoser.diagnose("No space left on device", source: nil)?.advice ?? ""
        XCTAssertTrue(text.contains("this Mac"), text)
    }

    func testReadsTheNamedLog() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("logs"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "error: No Accounts: Add a new account in Accounts settings.".write(to: folder.appendingPathComponent("logs/install-1.log"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Diagnoser.diagnose("BUILD FAILED -> logs/install-1.log", source: folder)?.step, .account)
    }

    /// Every step the words name is one of this app's.
    func testTheStepsAreKnown() {
        for problem in Words.shared.problems { if let step = problem.step { XCTAssertNotNil(SetupStep(rawValue: step), problem.id) } }
    }

    func testOnThePhone() {
        XCTAssertEqual(Words.onThePhone(freeAccount: false).count, 1)
        XCTAssertTrue(Words.onThePhone(freeAccount: true).first?.hasPrefix("**Trust your Apple Account.**") == true)
    }

    func testBuildActivity() {
        XCTAssertEqual(BuildActivity.describe("CompileC /x/NativeGuest.o /Users/me/runtime/NativeGuest.m normal arm64 objective-c"), "Compiling NativeGuest.m")
        XCTAssertEqual(BuildActivity.describe("CodeSign /x/Tolkara.app (in target 'Tolkara')"), "Signing Tolkara.app")
        XCTAssertNil(BuildActivity.describe("    cd /Users/me"))
    }
}

/// The settings a build gets, and the source it is built from.
final class BuildTests: XCTestCase {
    func testLocalEnv() throws {
        let values = LocalEnv.Values(team: "ABCDE12345", bundleID: LocalEnv.defaultBundleID(team: "ABCDE12345"), device: "00000000-0001", signing: "personal")
        XCTAssertEqual(try LocalEnv.render(values).split(separator: "\n").dropFirst().map(String.init),
                       ["DEVELOPMENT_TEAM=\"ABCDE12345\"", "TOLKARA_BUNDLE_ID=\"local.tolkara.abcde12345\"", "DEVICE=\"00000000-0001\"", "TOLKARA_SIGNING=\"personal\""])
        for bundleID in ["a$HOME", "a\"b", "a`x`", "a\\b", "a\nb"] {
            XCTAssertThrowsError(try LocalEnv.render(.init(team: "T", bundleID: bundleID, device: "d")), bundleID)
        }
    }

    func testTheAppCarriesItsSource() async throws {
        let archive = try XCTUnwrap(Bundle.main.url(forResource: "Tolkara-source", withExtension: "tar.gz"), "the app carries no source")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await Shell.check("/usr/bin/tar", ["-xzf", archive.path, "-C", folder.path])
        XCTAssertTrue(Workspace.isSource(folder))
        for file in ["profiles/brighter-shores/profile.json", "profiles/brighter-shores/imports.json", "tools/give_signing_identity.sh"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path), file)
        }
        XCTAssertNotNil(Workspace.bundledVersion())
    }
}

/// What is kept between launches, whichever version wrote it.
final class StateTests: XCTestCase {
    func testAStateFromAnyVersionKeepsWhatItCan() throws {
        let state = try SetupState.read(Data(#"{"welcomed":true,"device":"D","future":1,"installed":"another shape"}"#.utf8))
        XCTAssertTrue(state.welcomed)
        XCTAssertEqual(state.device, "D")
        XCTAssertNil(state.installed)
    }

    /// Saved by 0.9.7, which copied the game over: the install is still known, so that it is renewed.
    func testAStateFromBeforeLoads() throws {
        let state = try SetupState.read(Data("""
        {"checkForUpdates":true,"welcomed":true,"device":"D","gameFolder":"/Games/Brighter Shores","mode":"local-signing",
         "gameCopy":{"bundleID":"b","device":"D","source":"/Games/Brighter Shores","date":"2026-11-12T10:00:00Z"},
         "installed":{"commit":"c","team":"T","bundleID":"b","device":"D","date":"2026-11-12T09:00:00Z","executable":"abc","mode":"local-signing"},
         "team":{"evidence":"Provisioning profile","id":"ABCDE12345","kind":3,"name":"Me"}}
        """.utf8))
        XCTAssertEqual(state.installed?.bundleID, "b")
        XCTAssertEqual(state.team?.kind, .paid)

        // Saved again, it reads back the same, in today's keys only.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let saved = try encoder.encode(state)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("game"))
        XCTAssertEqual(try SetupState.read(saved), state)
    }
}

/// The steps, and what no longer holds on coming back to the window.
final class StepTests: XCTestCase {
    /// Every step held before; `gone`: the ones that no longer do.
    private func lost(_ gone: Set<SetupStep>, held: [SetupStep] = SetupStep.allCases, unplugged: Bool = false, open: SetupStep) -> SetupStep? {
        SetupModel.lost(held: held, holds: { !gone.contains($0) }, unplugged: unplugged, open: open)
    }

    func testStepOrder() {
        XCTAssertEqual(SetupStep.allCases, [.welcome, .computer, .account, .device, .install, .play], "This Mac (Xcode) comes before signing in to Xcode")
    }

    func testTheWindowGoesBackToTheFirstStepThatNoLongerHolds() {
        XCTAssertNil(lost([], open: .play))
        XCTAssertEqual(lost([.computer, .install], open: .play), .computer)
        XCTAssertEqual(lost([.install], open: .play), .install, "Pocket was deleted from the phone")
        XCTAssertNil(lost([.install], open: .account), "a later step is no reason to leave the open one")
        XCTAssertNil(lost([.install], open: .install))
        XCTAssertNil(lost([.account], held: [.welcome, .computer], open: .play), "it never held")
    }

    func testAnUnpluggedPhoneMovesNothing() {
        XCTAssertNil(lost([.device], unplugged: true, open: .play))
        XCTAssertEqual(lost([.device], open: .install), .device, "connected, and Developer Mode is off again")
        XCTAssertEqual(lost([.device, .install], unplugged: true, open: .play), .install)
    }

    func testATeamNothingKnowsAnyMoreIsGone() {
        let team = DeveloperTeam(id: "ABCDE12345", name: "Me", kind: .paid, evidence: "Signed in to Xcode")
        let other = DeveloperTeam(id: "FGHIJ67890", name: "You", kind: .free, evidence: "Signed in to Xcode")
        XCTAssertFalse(SetupModel.isGone(team, known: [other, team]))
        XCTAssertTrue(SetupModel.isGone(team, known: [other]))
        XCTAssertFalse(SetupModel.isGone(DeveloperTeam(id: "ABCDE12345", name: "Me", kind: .unknown, evidence: DeveloperTeam.typedIn), known: []))
    }

    func testTheOnlyTeamIsChosen() {
        func team(_ id: String, _ kind: DeveloperTeam.Kind) -> DeveloperTeam { DeveloperTeam(id: id, name: id, kind: kind, evidence: "") }
        let free = team("FREE123456", .free), paid = team("PAID123456", .paid), unknown = team("UNKN123456", .unknown)
        XCTAssertEqual(SetupModel.onlyChoice([free, paid], chosenInXcode: []), paid)
        XCTAssertEqual(SetupModel.onlyChoice([free], chosenInXcode: []), free)
        XCTAssertEqual(SetupModel.onlyChoice([free, unknown], chosenInXcode: [unknown.id]), unknown)
        XCTAssertNil(SetupModel.onlyChoice([free, unknown], chosenInXcode: []), "the unknown one may be the better one")
        XCTAssertNil(SetupModel.onlyChoice([paid, team("PAID654321", .paid)], chosenInXcode: []))
    }

    func testRenewalIsDueTwoDaysAhead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(SetupModel.renewalDue(expiry: nil, now: now))
        XCTAssertFalse(SetupModel.renewalDue(expiry: now.addingTimeInterval(3 * 86400), now: now))
        XCTAssertTrue(SetupModel.renewalDue(expiry: now.addingTimeInterval(86400), now: now))
        XCTAssertTrue(SetupModel.renewalDue(expiry: now.addingTimeInterval(-60), now: now), "already run out")
    }
}
