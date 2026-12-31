import AppKit
import CoreGraphics
import CoreLocation
import CoreWLAN
import Darwin
import Foundation
import IOKit

/// Optional helper that requests Location Services only when the user opts into exact SSID matching.
final class LocationAuthorizer: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onStatusChange: ((CLAuthorizationStatus) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
    }

    var isAuthorized: Bool {
        let s = manager.authorizationStatus
        return s == .authorizedAlways || s == .authorized
    }

    func requestAccess() {
        NSApp.activate(ignoringOtherApps: true)
        manager.requestAlwaysAuthorization()
        manager.startUpdatingLocation()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.manager.stopUpdatingLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onStatusChange?(manager.authorizationStatus)
    }
}

/// Low-level macOS system helpers for HID idle time, screen lock state,
/// Wi-Fi fingerprinting, and lock + forced display sleep execution.
enum SystemHelper {
    /// Returns seconds elapsed since the last keyboard, mouse, or trackpad event.
    static func hidIdleSeconds() -> TimeInterval {
        let secs = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: CGEventType(rawValue: ~0)!
        )
        if secs.isNaN || secs < 0 || secs > 1e9 {
            return 0
        }
        return secs
    }

    /// Returns true if the active console session is currently at the macOS lock screen.
    static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
            return locked
        }
        if let lockedNum = dict["CGSSessionScreenIsLocked"] as? NSNumber {
            return lockedNum.boolValue
        }
        return false
    }

    /// Returns true if the MacBook lid is currently closed (`AppleClamshellState == true`).
    static func isLidClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return false
        }
        return (prop as? Bool) ?? false
    }

    /// Reads the current Wi-Fi interface fingerprint via CoreWLAN (when authorized) + `ipconfig getsummary`.
    static func inspectWifi(interface: String = "en0") -> WifiSnapshot {
        let cwSSID = CWWiFiClient.shared().interface(withName: interface)?.ssid()?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/ipconfig")
        proc.arguments = ["getsummary", interface]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let out = String(data: data, encoding: .utf8) ?? ""
            return parseIpconfigSummary(out, interface: interface, cwSSID: cwSSID)
        } catch {
            return WifiSnapshot(
                interface: interface,
                isWifiActive: false,
                ssid: nil,
                security: "",
                dhcpDnsServers: [],
                routers: []
            )
        }
    }

    /// Lists historical preferred Wi-Fi networks saved on this Mac via `networksetup`.
    static func listPreferredWifiNetworks(interface: String = "en0") -> [String] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        proc.arguments = ["-listpreferredwirelessnetworks", interface]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let out = String(data: data, encoding: .utf8) ?? ""
            var seen = Set<String>()
            var result: [String] = []
            for rawLine in out.components(separatedBy: .newlines).dropFirst() {
                let name = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && seen.insert(name).inserted {
                    result.append(name)
                }
            }
            return result
        } catch {
            return []
        }
    }

    private static func parseIpconfigSummary(_ out: String, interface: String, cwSSID: String?) -> WifiSnapshot {
        let isWifi = out.range(of: #"InterfaceType\s*:\s*WiFi\b"#, options: .regularExpression) != nil
        let linkUp = out.range(of: #"LinkStatusActive\s*:\s*TRUE\b"#, options: .regularExpression) != nil
        guard isWifi && linkUp else {
            return WifiSnapshot(
                interface: interface,
                isWifiActive: false,
                ssid: nil,
                security: "",
                dhcpDnsServers: [],
                routers: []
            )
        }

        let rawSSID = firstCapture(in: out, pattern: #"SSID\s*:\s*(.+)"#)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ipconfigSSID: String? = (rawSSID == nil || rawSSID == "<redacted>" || rawSSID?.isEmpty == true)
            ? nil
            : rawSSID
        let ssid: String? = (cwSSID?.isEmpty == false && cwSSID != "<redacted>") ? cwSSID : ipconfigSSID

        let security = firstCapture(in: out, pattern: #"Security\s*:\s*(\S+)"#) ?? ""

        // Extract DHCP DNS servers from `domain_name_server (ip_mult): {a, b}`
        var dnsSet = Set<String>()
        for block in allCaptures(in: out, pattern: #"domain_name_server\s*\([^)]*\)\s*:\s*\{([^}]*)\}"#) {
            for ip in allMatches(in: block, pattern: #"\b\d{1,3}(?:\.\d{1,3}){3}\b"#) {
                dnsSet.insert(ip)
            }
        }

        // Extract IPv4 routers from `Router : x.x.x.x` or `router (ip_mult): {x.x.x.x}`
        var routerSet = Set<String>()
        for ip in allCaptures(in: out, pattern: #"Router\s*:\s*(\d{1,3}(?:\.\d{1,3}){3})"#) {
            routerSet.insert(ip)
        }
        for block in allCaptures(in: out, pattern: #"router\s*\([^)]*\)\s*:\s*\{([^}]*)\}"#) {
            for ip in allMatches(in: block, pattern: #"\b\d{1,3}(?:\.\d{1,3}){3}\b"#) {
                routerSet.insert(ip)
            }
        }

        return WifiSnapshot(
            interface: interface,
            isWifiActive: true,
            ssid: ssid,
            security: security,
            dhcpDnsServers: dnsSet.sorted(),
            routers: routerSet.sorted()
        )
    }

    /// Immediately locks macOS and optionally puts all displays to sleep.
    /// Using `pmset displaysleepnow` bypasses lingering `NoDisplaySleepAssertion` locks
    /// held by Electron apps, IDEs, or background agents.
    static func lockScreen(sleepDisplay: Bool, reason: String) {
        Logger.shared.log("[ACTION] Locking screen (sleepDisplay=\(sleepDisplay), reason=\(reason))")
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            typealias LockFn = @convention(c) () -> Void
            let lockFn = unsafeBitCast(sym, to: LockFn.self)
            lockFn()
            dlclose(handle)
        } else {
            Logger.shared.log("[WARN] SACLockScreenImmediate unavailable; falling back to display sleep")
        }

        if sleepDisplay {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                proc.arguments = ["displaysleepnow"]
                try? proc.run()
                proc.waitUntilExit()
                Logger.shared.log("[ACTION] pmset displaysleepnow exited with \(proc.terminationStatus)")
            }
        }
    }

    /// Wakes the display to the lock screen (no password stored; ready for Touch ID / Apple Watch).
    static func wakeDisplay(reason: String) {
        Logger.shared.log("[ACTION] Waking display on Bluetooth approach (reason=\(reason))")
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
            proc.arguments = ["-u", "-t", "2"]
            try? proc.run()
            proc.waitUntilExit()
        }
    }

    // MARK: - Regex Helpers

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func allCaptures(in text: String, pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let matches = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { m -> String? in
            guard m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }

    private static func allMatches(in text: String, pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let matches = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { m -> String? in
            guard let r = Range(m.range, in: text) else { return nil }
            return String(text[r])
        }
    }
}
