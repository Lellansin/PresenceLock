import Foundation

/// Strategy governing how Bluetooth proximity and built-in camera checks cooperate.
enum TriggerMode: String, CaseIterable, Codable, Identifiable {
    case smartHybrid = "smart_hybrid"
    case bluetoothOnly = "bluetooth_only"
    case cameraOnly = "camera_only"
    case bothRequired = "both_required"

    var id: String { rawValue }

    var title: String { title(for: .en) }
    var subtitle: String { subtitle(for: .en) }

    func title(for lang: AppLanguage) -> String {
        switch self {
        case .smartHybrid: return lang.text("Smart Hybrid", "智能协同")
        case .bluetoothOnly: return lang.text("Bluetooth Only", "仅蓝牙离席")
        case .cameraOnly: return lang.text("Camera Only", "仅摄像头检测")
        case .bothRequired: return lang.text("Dual Confirm", "双重确认")
        }
    }

    func subtitle(for lang: AppLanguage) -> String {
        switch self {
        case .smartHybrid:
            return lang.text(
                "Locks silently via Bluetooth on departure. Falls back to low-frequency camera checks if your phone stays on the desk.",
                "蓝牙离席快速响应，手机落桌上时由内置摄像头低频兜底锁屏。"
            )
        case .bluetoothOnly:
            return lang.text(
                "Never accesses the camera. Triggers when all selected Bluetooth devices move out of range.",
                "纯蓝牙信号判定，全程完全不亮摄像头绿灯。"
            )
        case .cameraOnly:
            return lang.text(
                "Ignores Bluetooth. Uses the built-in camera with Apple Vision after keyboard/mouse inactivity.",
                "不依赖蓝牙，键鼠空闲后使用内置摄像头本地检测。"
            )
        case .bothRequired:
            return lang.text(
                "Only triggers when both Bluetooth reports away and the camera confirms nobody is seated.",
                "需蓝牙远离且摄像头无人同时满足，最大程度防误触。"
            )
        }
    }
}

/// Network geofencing policy controlling which Wi-Fi networks enable or pause protection.
enum WifiPolicyMode: String, CaseIterable, Codable, Identifiable {
    case allNetworks = "all_networks"
    case allowSelected = "allow_selected"
    case excludeSelected = "exclude_selected"

    var id: String { rawValue }

    var title: String { title(for: .en) }
    var subtitle: String { subtitle(for: .en) }

    func title(for lang: AppLanguage) -> String {
        switch self {
        case .allNetworks: return lang.text("All Networks", "所有网络均开启")
        case .allowSelected: return lang.text("Selected Only", "仅指定 Wi-Fi 开启")
        case .excludeSelected: return lang.text("Exclude Safe Wi-Fi", "排除安全 Wi-Fi")
        }
    }

    func subtitle(for lang: AppLanguage) -> String {
        switch self {
        case .allNetworks:
            return lang.text(
                "Active on every Wi-Fi network (office, cafe, or home).",
                "无论连接哪个 Wi-Fi（公司、咖啡厅或家里）都会开启自动保护。"
            )
        case .allowSelected:
            return lang.text(
                "Allowlist mode: active only on selected Wi-Fi networks; stands by everywhere else.",
                "白名单模式：仅在下方勾选的 Wi-Fi 下开启自动黑屏/锁屏，其他网络自动待机。"
            )
        case .excludeSelected:
            return lang.text(
                "Exclusion mode: pauses on trusted Wi-Fi networks (e.g. home or hotspot) and protects everywhere else.",
                "黑名单模式：排除下方勾选的安全 Wi-Fi（如家里/热点），其余网络全部开启保护。"
            )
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

    var hasFingerprint: Bool {
        requireEnterprise8021X || !dhcpDnsServers.isEmpty || !routers.isEmpty
    }

    var summaryDescription: String {
        var parts: [String] = []
        if requireEnterprise8021X { parts.append("802.1X") }
        if !routers.isEmpty { parts.append("GW \(routers.joined(separator: ", "))") }
        if !dhcpDnsServers.isEmpty { parts.append("DNS \(dhcpDnsServers.prefix(2).joined(separator: ", "))") }
        return parts.isEmpty ? "Matches by SSID name" : parts.joined(separator: " · ")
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

    func toProfile(label: String? = nil, ssidOverride: String? = nil) -> WifiProfile {
        let resolvedSSID = (ssidOverride?.isEmpty == false ? ssidOverride : nil) ?? ssid
        let autoLabel = (label?.isEmpty == false ? label : nil)
            ?? resolvedSSID
            ?? (isEnterprise8021X ? "Enterprise Wi-Fi" : "Saved Wi-Fi")
        return WifiProfile(
            id: UUID().uuidString,
            label: autoLabel,
            ssid: resolvedSSID,
            security: security,
            requireEnterprise8021X: isEnterprise8021X,
            dhcpDnsServers: dhcpDnsServers,
            routers: routers
        )
    }

    private static func isPrivateIPv4(_ ip: String) -> Bool {
        if ip.hasPrefix("10.") || ip.hasPrefix("192.168.") { return true }
        if ip.hasPrefix("172.") {
            let parts = ip.split(separator: ".")
            if parts.count == 4, let second = Int(parts[1]), (16 ... 31).contains(second) {
                return true
            }
        }
        return false
    }

    func matches(_ profile: WifiProfile) -> Bool {
        guard isWifiActive else { return false }

        // Direct SSID match when macOS exposes a non-redacted SSID
        if let targetSSID = profile.ssid, !targetSSID.isEmpty,
           let currentSSID = ssid, !currentSSID.isEmpty {
            return targetSSID.caseInsensitiveCompare(currentSSID) == .orderedSame
        }

        guard profile.hasFingerprint else { return false }

        if profile.requireEnterprise8021X && !isEnterprise8021X {
            return false
        }

        let liveDns = Set(dhcpDnsServers)
        let profDns = Set(profile.dhcpDnsServers)
        let liveRouters = Set(routers)
        let profRouters = Set(profile.routers)

        let dnsOverlap = !profDns.isEmpty && !liveDns.isDisjoint(with: profDns)
        let privateDnsOverlap = !profDns.filter(Self.isPrivateIPv4).isDisjoint(with: liveDns.filter(Self.isPrivateIPv4))
        let routerOverlap = !profRouters.isEmpty && !liveRouters.isDisjoint(with: profRouters)

        // When both router and DNS are recorded, require stronger agreement so a shared public DNS
        // (e.g. 8.8.8.8) or common consumer router (192.168.1.1) cannot match unrelated networks.
        if !profRouters.isEmpty && !profDns.isEmpty {
            if routerOverlap && dnsOverlap {
                return true
            }
            // Enterprise 802.1X campuses may roam across floor VLAN routers while sharing private internal DNS
            return profile.requireEnterprise8021X && isEnterprise8021X && privateDnsOverlap
        }
        if !profRouters.isEmpty {
            return routerOverlap && (!profile.requireEnterprise8021X || isEnterprise8021X)
        }
        if !profDns.isEmpty {
            return privateDnsOverlap && (!profile.requireEnterprise8021X || isEnterprise8021X)
        }
        return profile.requireEnterprise8021X && isEnterprise8021X
    }
}

/// User-local configuration stored at `~/.config/presence-lock/config.json`.
struct AppSettings: Codable, Equatable {
    var language: AppLanguage = .en
    var mode: TriggerMode = .smartHybrid
    var wifiInterface: String = "en0"
    var restrictToSavedWifi: Bool = false
    var wifiPolicy: WifiPolicyMode = .allNetworks
    var pauseWhenNoWifi: Bool = false
    var savedWifiProfiles: [WifiProfile] = []
    var sleepDisplayOnLock: Bool = true
    var wakeDisplayOnApproach: Bool = true
    var softBlackoutBeforeLock: Bool = false
    var softBlackoutMinutes: Double = 10.0
    var blackoutOnLidClose: Bool = false

    // Camera presence detection (tuned to minimize green LED blinking)
    var cameraAbsentSeconds: Double = 60.0
    var idleBeforeCameraSeconds: Double = 40.0
    var cameraCheckIntervalSeconds: Double = 20.0
    var cameraRequiredEmptyChecks: Int = 2

    // Bluetooth proximity detection
    var selectedBluetoothKeys: [String] = []
    var bluetoothRssiThreshold: Int = -60
    var bluetoothFarRssiThreshold: Int = -82
    var bluetoothHysteresisDb: Int = 4
    var bluetoothAwaySeconds: Double = 5.0
    var bluetoothMinHidIdleSeconds: Double = 2.0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? AppLanguage.detectSystemDefault()
        mode = try c.decodeIfPresent(TriggerMode.self, forKey: .mode) ?? .smartHybrid
        wifiInterface = try c.decodeIfPresent(String.self, forKey: .wifiInterface) ?? "en0"
        restrictToSavedWifi = try c.decodeIfPresent(Bool.self, forKey: .restrictToSavedWifi) ?? false
        wifiPolicy = try c.decodeIfPresent(WifiPolicyMode.self, forKey: .wifiPolicy)
            ?? (restrictToSavedWifi ? .allowSelected : .allNetworks)
        pauseWhenNoWifi = try c.decodeIfPresent(Bool.self, forKey: .pauseWhenNoWifi) ?? false
        savedWifiProfiles = try c.decodeIfPresent([WifiProfile].self, forKey: .savedWifiProfiles) ?? []
        sleepDisplayOnLock = try c.decodeIfPresent(Bool.self, forKey: .sleepDisplayOnLock) ?? true
        wakeDisplayOnApproach = try c.decodeIfPresent(Bool.self, forKey: .wakeDisplayOnApproach) ?? true
        softBlackoutBeforeLock = try c.decodeIfPresent(Bool.self, forKey: .softBlackoutBeforeLock) ?? false
        softBlackoutMinutes = try c.decodeIfPresent(Double.self, forKey: .softBlackoutMinutes) ?? 10.0
        blackoutOnLidClose = try c.decodeIfPresent(Bool.self, forKey: .blackoutOnLidClose) ?? false
        cameraAbsentSeconds = try c.decodeIfPresent(Double.self, forKey: .cameraAbsentSeconds) ?? 60.0
        idleBeforeCameraSeconds = try c.decodeIfPresent(Double.self, forKey: .idleBeforeCameraSeconds) ?? 40.0
        cameraCheckIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .cameraCheckIntervalSeconds) ?? 20.0
        cameraRequiredEmptyChecks = try c.decodeIfPresent(Int.self, forKey: .cameraRequiredEmptyChecks) ?? 2
        selectedBluetoothKeys = try c.decodeIfPresent([String].self, forKey: .selectedBluetoothKeys) ?? []
        bluetoothRssiThreshold = try c.decodeIfPresent(Int.self, forKey: .bluetoothRssiThreshold) ?? -60
        bluetoothFarRssiThreshold = try c.decodeIfPresent(Int.self, forKey: .bluetoothFarRssiThreshold) ?? -82
        bluetoothHysteresisDb = try c.decodeIfPresent(Int.self, forKey: .bluetoothHysteresisDb) ?? 4
        bluetoothAwaySeconds = try c.decodeIfPresent(Double.self, forKey: .bluetoothAwaySeconds) ?? 5.0
        bluetoothMinHidIdleSeconds = try c.decodeIfPresent(Double.self, forKey: .bluetoothMinHidIdleSeconds) ?? 2.0
    }

    static let configDirURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/presence-lock", isDirectory: true)
    }()

    static let configURL: URL = {
        configDirURL.appendingPathComponent("config.json")
    }()

    static func load() -> AppSettings {
        if FileManager.default.fileExists(atPath: configURL.path) {
            do {
                let data = try Data(contentsOf: configURL)
                let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
                // Upgrade older configs missing `language` once without clobbering user data
                if let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   raw["language"] == nil {
                    decoded.save()
                }
                return decoded
            } catch {
                Logger.shared.log("[CONFIG] Failed to decode existing config (\(error.localizedDescription)); preserving file and using defaults")
                var fallback = AppSettings()
                fallback.language = AppLanguage.detectSystemDefault()
                return fallback
            }
        }
        // First launch: default is English, auto-initialized once from macOS system locale
        var initial = AppSettings()
        initial.language = AppLanguage.detectSystemDefault()
        initial.save()
        return initial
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
