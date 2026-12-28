import Foundation

/// Strategy governing how Bluetooth proximity and built-in camera checks cooperate.
enum TriggerMode: String, CaseIterable, Codable, Identifiable {
    case smartHybrid = "smart_hybrid"
    case bluetoothOnly = "bluetooth_only"
    case cameraOnly = "camera_only"
    case bothRequired = "both_required"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartHybrid: return "Smart Hybrid"
        case .bluetoothOnly: return "Bluetooth Only"
        case .cameraOnly: return "Camera Only"
        case .bothRequired: return "Dual Confirm"
        }
    }

    var subtitle: String {
        switch self {
        case .smartHybrid:
            return "Locks silently via Bluetooth when you take your device away (zero camera LED). Falls back to low-frequency camera checks if you leave your phone on the desk."
        case .bluetoothOnly:
            return "Never accesses the camera. Locks when all selected Bluetooth companion devices move out of range."
        case .cameraOnly:
            return "Ignores Bluetooth. Uses the built-in camera with Apple Vision after keyboard/mouse inactivity."
        case .bothRequired:
            return "Only locks when both Bluetooth reports away and the camera confirms nobody is in front of the screen."
        }
    }
}

/// Network fingerprint captured locally from `ipconfig getsummary` so Wi-Fi geofencing
/// continues to work on modern macOS even when SSID/BSSID are redacted without Location Services.
struct WifiProfile: Codable, Equatable, Identifiable {
    var id: String
    var label: String
    var ssid: String?
    var security: String
    var requireEnterprise8021X: Bool
    var dhcpDnsServers: [String]
    var routers: [String]

    var summaryDescription: String {
        var parts: [String] = []
        if let ssid, !ssid.isEmpty { parts.append("SSID: \(ssid)") }
        if requireEnterprise8021X { parts.append("802.1X") }
        if !dhcpDnsServers.isEmpty { parts.append("DNS: \(dhcpDnsServers.joined(separator: ", "))") }
        if !routers.isEmpty { parts.append("GW: \(routers.joined(separator: ", "))") }
        return parts.isEmpty ? label : parts.joined(separator: " · ")
    }
}

/// Live snapshot of the active Wi-Fi interface returned by `SystemHelper.inspectWifi`.
struct WifiSnapshot: Equatable {
    let interface: String
    let isWifiActive: Bool
    let ssid: String?
    let security: String
    let dhcpDnsServers: [String]
    let routers: [String]

    var isEnterprise8021X: Bool {
        security.localizedCaseInsensitiveContains("8021X")
    }

    var displaySummary: String {
        guard isWifiActive else { return "Wi-Fi inactive" }
        if let ssid, !ssid.isEmpty { return ssid }
        var tags: [String] = []
        if !security.isEmpty { tags.append(security) }
        if let firstRouter = routers.first { tags.append(firstRouter) }
        return tags.isEmpty ? "Wi-Fi connected" : tags.joined(separator: " · ")
    }

    func toProfile(label: String? = nil) -> WifiProfile {
        let autoLabel = label ?? (ssid ?? (isEnterprise8021X ? "Enterprise Wi-Fi" : "Saved Wi-Fi"))
        return WifiProfile(
            id: UUID().uuidString,
            label: autoLabel,
            ssid: ssid,
            security: security,
            requireEnterprise8021X: isEnterprise8021X,
            dhcpDnsServers: dhcpDnsServers,
            routers: routers
        )
    }

    func matches(_ profile: WifiProfile) -> Bool {
        guard isWifiActive else { return false }

        // Direct SSID match when macOS exposes a non-redacted SSID
        if let targetSSID = profile.ssid, !targetSSID.isEmpty,
           let currentSSID = ssid, !currentSSID.isEmpty,
           targetSSID == currentSSID {
            return true
        }

        if profile.requireEnterprise8021X && !isEnterprise8021X {
            return false
        }

        let dnsOverlap = !Set(dhcpDnsServers).isDisjoint(with: Set(profile.dhcpDnsServers))
        let routerOverlap = !Set(routers).isDisjoint(with: Set(profile.routers))

        if !profile.dhcpDnsServers.isEmpty || !profile.routers.isEmpty {
            return dnsOverlap || routerOverlap
        }
        return profile.requireEnterprise8021X && isEnterprise8021X
    }
}

/// User-local configuration stored at `~/.config/presence-lock/config.json`.
struct AppSettings: Codable, Equatable {
    var mode: TriggerMode = .smartHybrid
    var wifiInterface: String = "en0"
    var restrictToSavedWifi: Bool = false
    var savedWifiProfiles: [WifiProfile] = []
    var sleepDisplayOnLock: Bool = true
    var wakeDisplayOnApproach: Bool = true
    var softBlackoutBeforeLock: Bool = false
    var softBlackoutMinutes: Double = 10.0

    // Camera presence detection (tuned to minimize green LED blinking)
    var cameraAbsentSeconds: Double = 60.0
    var idleBeforeCameraSeconds: Double = 40.0
    var cameraCheckIntervalSeconds: Double = 20.0
    var cameraRequiredEmptyChecks: Int = 2

    // Bluetooth proximity detection
    var selectedBluetoothKeys: [String] = []
    var bluetoothRssiThreshold: Int = -60
    var bluetoothFarRssiThreshold: Int = -76
    var bluetoothHysteresisDb: Int = 6
    var bluetoothAwaySeconds: Double = 8.0
    var bluetoothMinHidIdleSeconds: Double = 3.0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(TriggerMode.self, forKey: .mode) ?? .smartHybrid
        wifiInterface = try c.decodeIfPresent(String.self, forKey: .wifiInterface) ?? "en0"
        restrictToSavedWifi = try c.decodeIfPresent(Bool.self, forKey: .restrictToSavedWifi) ?? false
        savedWifiProfiles = try c.decodeIfPresent([WifiProfile].self, forKey: .savedWifiProfiles) ?? []
        sleepDisplayOnLock = try c.decodeIfPresent(Bool.self, forKey: .sleepDisplayOnLock) ?? true
        wakeDisplayOnApproach = try c.decodeIfPresent(Bool.self, forKey: .wakeDisplayOnApproach) ?? true
        softBlackoutBeforeLock = try c.decodeIfPresent(Bool.self, forKey: .softBlackoutBeforeLock) ?? false
        softBlackoutMinutes = try c.decodeIfPresent(Double.self, forKey: .softBlackoutMinutes) ?? 10.0
        cameraAbsentSeconds = try c.decodeIfPresent(Double.self, forKey: .cameraAbsentSeconds) ?? 60.0
        idleBeforeCameraSeconds = try c.decodeIfPresent(Double.self, forKey: .idleBeforeCameraSeconds) ?? 40.0
        cameraCheckIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .cameraCheckIntervalSeconds) ?? 20.0
        cameraRequiredEmptyChecks = try c.decodeIfPresent(Int.self, forKey: .cameraRequiredEmptyChecks) ?? 2
        selectedBluetoothKeys = try c.decodeIfPresent([String].self, forKey: .selectedBluetoothKeys) ?? []
        bluetoothRssiThreshold = try c.decodeIfPresent(Int.self, forKey: .bluetoothRssiThreshold) ?? -60
        bluetoothFarRssiThreshold = try c.decodeIfPresent(Int.self, forKey: .bluetoothFarRssiThreshold) ?? -76
        bluetoothHysteresisDb = try c.decodeIfPresent(Int.self, forKey: .bluetoothHysteresisDb) ?? 6
        bluetoothAwaySeconds = try c.decodeIfPresent(Double.self, forKey: .bluetoothAwaySeconds) ?? 8.0
        bluetoothMinHidIdleSeconds = try c.decodeIfPresent(Double.self, forKey: .bluetoothMinHidIdleSeconds) ?? 3.0
    }

    static let configDirURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/presence-lock", isDirectory: true)
    }()

    static let configURL: URL = {
        configDirURL.appendingPathComponent("config.json")
    }()

    static func load() -> AppSettings {
        guard let data = try? Data(contentsOf: configURL),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.configDirURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: Self.configURL, options: .atomic)
        }
    }
}
