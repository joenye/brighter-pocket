import Foundation

/// The setup's steps, in order. This Mac comes before the Apple Account: signing in needs Xcode. words.json names them
/// as here.
enum SetupStep: String, CaseIterable, Identifiable {
    case welcome, computer, account, device, install, play
    var id: String { rawValue }

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .computer: "This Mac"
        case .account: "Apple Account"
        case .device: "iPhone or iPad"
        case .install: "Install"
        case .play: "Play"
        }
    }

    var symbol: String {
        switch self {
        case .welcome: "hand.wave"
        case .computer: "laptopcomputer"
        case .account: "person.badge.key"
        case .device: "iphone"
        case .install: "square.and.arrow.down.on.square"
        case .play: "play.circle"
        }
    }
}

/// What the player set up, kept between launches in Application Support.
/// Device identifiers and the team stay on this Mac.
struct SetupState: Codable, Equatable {
    /// The last install: Pocket is current while all of it still holds.
    struct Install: Codable, Equatable {
        var commit: String      // the source it was built from (SourceTree.identity)
        var team: String
        var bundleID: String
        var device: String
        var date: Date
    }

    var welcomed = false
    var team: DeveloperTeam?
    var bundleID: String?       // when not the team's own (LocalEnv.defaultBundleID)
    var device: String?
    var deviceName: String?
    var deviceType: String?     // "iPad" or "iPhone"
    var installed: Install?
    var sourceOverride: String?

    init() {}

    /// Every key is optional, so a state saved by an older or newer version keeps what it can instead of starting over.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        welcomed = (try? c.decodeIfPresent(Bool.self, forKey: .welcomed)) ?? false
        team = try? c.decodeIfPresent(DeveloperTeam.self, forKey: .team)
        bundleID = try? c.decodeIfPresent(String.self, forKey: .bundleID)
        device = try? c.decodeIfPresent(String.self, forKey: .device)
        deviceName = try? c.decodeIfPresent(String.self, forKey: .deviceName)
        deviceType = try? c.decodeIfPresent(String.self, forKey: .deviceType)
        installed = try? c.decodeIfPresent(Install.self, forKey: .installed)
        sourceOverride = try? c.decodeIfPresent(String.self, forKey: .sourceOverride)
    }

    var effectiveBundleID: String? { bundleID ?? team.map { LocalEnv.defaultBundleID(team: $0.id) } }

    static func load() -> SetupState {
        guard let data = try? Data(contentsOf: AppPaths.state) else { return SetupState() }
        return (try? read(data)) ?? SetupState()
    }

    static func read(_ data: Data) throws -> SetupState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SetupState.self, from: data)
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) { try? data.write(to: AppPaths.state, options: .atomic) }
    }
}
