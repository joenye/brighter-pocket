import Foundation

/// An iPad or iPhone as Xcode's devicectl reports it.
struct Device: Identifiable, Hashable {
    var id: String              // UDID: what xcodebuild and devicectl are given
    var name: String
    var model: String           // "iPad Pro 11-inch (M5)"
    var type: String            // "iPad", "iPhone"
    var osVersion: String
    var paired: Bool
    var developerMode: Bool?    // nil: not known until paired
    var wired: Bool
    var available: Bool         // connected now, not just remembered

    var osMajor: Int { Int(osVersion.split(separator: ".").first ?? "") ?? 0 }
    var isIPad: Bool { type == "iPad" }
}

/// Xcode's devicectl: which phones are there, and what is on them.
enum Devices {
    private static func devicectl(_ arguments: [String], xcode: XcodeInstallation) async throws {
        try await Shell.check("/usr/bin/xcrun", ["devicectl"] + arguments, environment: Toolchain.environment(xcode: xcode))
    }

    /// What devicectl answers as JSON, which it writes to a file.
    private static func ask(_ arguments: [String], xcode: XcodeInstallation) async throws -> Data {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: output) }
        try await devicectl(arguments + ["--quiet", "--json-output", output.path], xcode: xcode)
        return try Data(contentsOf: output)
    }

    private static func result(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["result"] as? [String: Any]
    }

    /// Physical iPads and iPhones, connected ones and iPads first.
    static func list(xcode: XcodeInstallation) async throws -> [Device] { parse(try await ask(["list", "devices"], xcode: xcode)) }

    static func parse(_ data: Data) -> [Device] {
        (result(data)?["devices"] as? [[String: Any]] ?? []).compactMap { entry -> Device? in
            let hardware = entry["hardwareProperties"] as? [String: Any] ?? [:]
            let properties = entry["deviceProperties"] as? [String: Any] ?? [:]
            let connection = entry["connectionProperties"] as? [String: Any] ?? [:]
            guard let udid = hardware["udid"] as? String, hardware["platform"] as? String == "iOS",
                  (hardware["reality"] as? String ?? "physical") == "physical" else { return nil }
            let type = hardware["deviceType"] as? String ?? "Device"
            guard type == "iPad" || type == "iPhone" else { return nil }
            let developerMode: Bool?
            switch properties["developerModeStatus"] as? String {
            case "enabled": developerMode = true
            case "disabled": developerMode = false
            default: developerMode = nil
            }
            let transport = connection["transportType"] as? String
            let tunnel = connection["tunnelState"] as? String
            return Device(id: udid, name: properties["name"] as? String ?? type,
                          model: hardware["marketingName"] as? String ?? type, type: type,
                          osVersion: properties["osVersionNumber"] as? String ?? "",
                          paired: connection["pairingState"] as? String == "paired",
                          developerMode: developerMode, wired: transport == "wired",
                          available: transport != nil && tunnel != "unavailable")
        }.sorted { a, b in
            (a.available ? 0 : 1, a.isIPad ? 0 : 1, a.name.localizedLowercase) < (b.available ? 0 : 1, b.isIPad ? 0 : 1, b.name.localizedLowercase)
        }
    }

    /// Asks the device to trust this Mac (the Trust prompt on it).
    static func pair(_ device: Device, xcode: XcodeInstallation) async throws {
        try await devicectl(["manage", "pair", "--device", device.id], xcode: xcode)
    }

    /// The bundle IDs Pocket is on the device under: ours, and any installed by hand, from Windows or with another team.
    /// Nil when the device did not answer: locked, or gone meanwhile.
    static func pockets(on device: Device, bundleID: String, xcode: XcodeInstallation) async -> [String]? {
        (try? await ask(["device", "info", "apps", "--device", device.id], xcode: xcode)).flatMap { pockets(fromApps: $0, bundleID: bundleID) }
    }

    static func pockets(fromApps data: Data, bundleID: String) -> [String]? {
        guard let apps = result(data)?["apps"] as? [[String: Any]] else { return nil }
        // "Pocket" on the Home Screen, "Brighter Pocket" before that, "Tolkara" in the first builds.
        return apps.filter { app in
            app["bundleIdentifier"] as? String == bundleID
                || ["Pocket", "Brighter Pocket", "Tolkara"].contains(app["name"] as? String) && app["builtByDeveloper"] as? Bool != false
        }.compactMap { $0["bundleIdentifier"] as? String }.sorted()
    }

    /// Opens Pocket on the device, as tapping its icon would.
    static func launch(bundleID: String, on device: Device, xcode: XcodeInstallation) async throws {
        try await devicectl(["device", "process", "launch", "--terminate-existing", "--device", device.id, bundleID], xcode: xcode)
    }

    /// Copies a file out of Pocket's container on the device.
    static func copy(_ path: String, to destination: URL, bundleID: String, device: Device, xcode: XcodeInstallation) async throws {
        try await devicectl(["device", "copy", "from", "--device", device.id, "--domain-type", "appDataContainer",
                             "--domain-identifier", bundleID, "--source", path, "--destination", destination.path], xcode: xcode)
    }
}
