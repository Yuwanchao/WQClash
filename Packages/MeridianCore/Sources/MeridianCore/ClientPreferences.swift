import Carbon.HIToolbox
import Foundation

public enum CorePreference {
    public static func lastProfile(in ids: [UUID], defaults: UserDefaults = .standard) -> UUID? {
        if let key = defaults.string(forKey:"lastProfileID"), let id = UUID(uuidString:key), ids.contains(id) {
            return id
        }
        return ids.count == 1 ? ids.first : nil
    }

    public static func startupProfile(in ids: [UUID], isolated: Bool, defaults: UserDefaults = .standard) -> UUID? {
        guard !isolated, defaults.bool(forKey:"preferLiveCore") else { return nil }
        return lastProfile(in:ids,defaults:defaults)
    }

    public static func save(_ profile: UUID?, defaults: UserDefaults = .standard) {
        if let profile { defaults.set(profile.uuidString,forKey:"lastProfileID") }
        defaults.set(profile != nil,forKey:"preferLiveCore")
    }
}

public enum SpotlightPreset: String, CaseIterable, Sendable {
    case commandShiftK, optionSpace, controlOptionK

    public var title: String {
        switch self {
        case .commandShiftK: "⌘⇧K"
        case .optionSpace: "⌥Space"
        case .controlOptionK: "⌃⌥K"
        }
    }
    public var keyCode: UInt32 { UInt32(self == .optionSpace ? kVK_Space : kVK_ANSI_K) }
    public var modifiers: UInt32 {
        switch self {
        case .commandShiftK: UInt32(cmdKey | shiftKey)
        case .optionSpace: UInt32(optionKey)
        case .controlOptionK: UInt32(controlKey | optionKey)
        }
    }

    public static func restore(_ defaults: UserDefaults) -> (preset: Self, enabled: Bool) {
        let legacy = defaults.bool(forKey: "globalCommandK")
        let enabled = (defaults.object(forKey: "globalSpotlightEnabled") as? Bool) ?? legacy
        let preset = Self(rawValue: defaults.string(forKey: "globalSpotlightPreset") ?? "") ?? .commandShiftK
        if defaults.object(forKey: "globalCommandK") != nil {
            preset.save(enabled: enabled, in: defaults)
            defaults.removeObject(forKey: "globalCommandK")
        }
        return (preset, enabled)
    }

    public func save(enabled: Bool, in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: "globalSpotlightPreset")
        defaults.set(enabled, forKey: "globalSpotlightEnabled")
    }
}

extension LocalEndpoint {
    public static func shellCommand(port: UInt16) -> String {
        let host = "127.0.0.1:\(port)"
        return "export https_proxy=http://\(host) http_proxy=http://\(host) all_proxy=socks5://\(host)"
    }
}
