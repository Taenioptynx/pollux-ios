import Foundation

/// Shared App Group storage synchronizing config & CopilotAdvice between:
/// - Main PolluxApp (SwiftUI + Shortcuts AppIntent)
/// - PolluxKeyboard (Keyboard Extension)
///
/// Automatically discovers team-remapped App Group IDs from `embedded.mobileprovision`
/// so sideloading with Sideloadly / AltStore / SideStore works seamlessly out of the box!
final class PolluxSharedStore {
    static let shared = PolluxSharedStore()

    static let defaultAppGroupId = "group.com.pollux.ios.shared"
    static let darwinAdviceUpdatedNotification = "com.pollux.ios.adviceUpdated"

    private let configKey = "pollux_copilot_config_v1"
    private let snapshotKey = "pollux_copilot_snapshot_v1"

    let resolvedAppGroupId: String
    private let defaults: UserDefaults

    private init() {
        let discovered = PolluxSharedStore.discoverProvisionedAppGroup()
            ?? PolluxSharedStore.defaultAppGroupId
        self.resolvedAppGroupId = discovered
        if let suite = UserDefaults(suiteName: discovered) {
            self.defaults = suite
        } else {
            self.defaults = UserDefaults.standard
        }
    }

    var isUsingSharedContainer: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: resolvedAppGroupId) != nil
    }

    func loadConfig() -> CopilotConfig {
        guard let data = defaults.data(forKey: configKey),
              let decoded = try? JSONDecoder().decode(CopilotConfig.self, from: data) else {
            return CopilotConfig()
        }
        return decoded
    }

    func saveConfig(_ config: CopilotConfig) {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: configKey)
            defaults.synchronize()
            postCrossProcessNotification()
        }
    }

    func loadSnapshot() -> CopilotSharedSnapshot {
        guard let data = defaults.data(forKey: snapshotKey),
              let decoded = try? JSONDecoder().decode(CopilotSharedSnapshot.self, from: data) else {
            return CopilotSharedSnapshot()
        }
        return decoded
    }

    func saveSnapshot(_ snapshot: CopilotSharedSnapshot) {
        var updated = snapshot
        updated.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: snapshotKey)
            defaults.synchronize()
            postCrossProcessNotification()
        }
    }

    func postCrossProcessNotification() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let name = CFNotificationName(PolluxSharedStore.darwinAdviceUpdatedNotification as CFString)
        CFNotificationCenterPostNotification(center, name, nil, nil, true)
    }

    /// Reads `embedded.mobileprovision` (when signed by Xcode, TestFlight, Sideloadly, AltStore, or SideStore)
    /// to obtain the exact runtime App Group identifier (e.g. `group.com.pollux.ios.shared.TEAMID`).
    private static func discoverProvisionedAppGroup() -> String? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url),
              let text = String(data: raw, encoding: .isoLatin1) else {
            return nil
        }
        guard let startRange = text.range(of: "<plist"),
              let endRange = text.range(of: "</plist>") else {
            return nil
        }
        let plistStr = String(text[startRange.lowerBound..<endRange.upperBound])
        guard let plistData = plistStr.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String],
              let first = groups.first,
              !first.isEmpty else {
            return nil
        }
        return first
    }
}
