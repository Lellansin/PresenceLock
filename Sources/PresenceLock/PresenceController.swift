import AppKit
import AVFoundation
import Combine
import Foundation

/// Central observable state machine coordinating Wi-Fi geofencing, Bluetooth RSSI
/// smoothing/hysteresis, low-frequency Vision camera checks, and lock execution.
final class PresenceController: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            if settings != oldValue {
                settings.save()
                var strippedNew = settings
                var strippedOld = oldValue
                strippedNew.language = .en
                strippedOld.language = .en
                if strippedNew == strippedOld {
                    refreshLocalizedState()
                    onMenuRefresh?()
                } else {
                    resetTimersOnConfigChange()
                }
            }
        }
    }

    @Published var paused: Bool = false
    @Published var currentWifi: WifiSnapshot = WifiSnapshot(
        interface: "en0",
        isWifiActive: false,
        ssid: nil,
        security: "",
        dhcpDnsServers: [],
        routers: []
    )
    @Published var isWifiAllowed: Bool = true
    @Published var wifiDisplayName: String = "Checking..."
    @Published var wifiRuleReason: String = "Checking..."
    @Published var preferredWifiNetworks: [String] = []
    @Published var locationAuthorized: Bool = false
    @Published var hidIdleSeconds: Double = 0
    @Published var isScreenLocked: Bool = false

    @Published var cameraAuthorized: Bool = false
    @Published var cameraStatusText: String = "Idle (camera off)"
    @Published var cameraAbsentSeconds: Double = 0
    @Published var cameraEmptyCount: Int = 0

    @Published var bluetoothDevices: [BluetoothDeviceInfo] = []
    @Published var bleStatusText: String = "Initializing"
    @Published var bluetoothSummaryText: String = "No companion devices selected"
    @Published var bluetoothIsNearby: Bool? = nil
    @Published var bluetoothAwaySeconds: Double = 0
    @Published var bestSelectedRssi: Int? = nil

    @Published var overallStatusText: String = "Starting..."
    @Published var recentLogs: [String] = []

    let detector = CameraPresenceDetector()
    let btMonitor = BluetoothMonitor()
    let blackoutCtrl = DisplayBlackoutController()
    let locationAuth = LocationAuthorizer()

    @Published var isSoftBlackout: Bool = false
    private var softBlackoutStartedAt: Date? = nil
    private var blackoutIntrusionGraceUntil = Date.distantPast
    private var blackoutTriggeredByLidClose: Bool = false
    private var btWentAwayDuringLidBlackout: Bool = false
    private var lastLidClosed: Bool? = nil
    private var lastBlackoutHidIdle: Double = 0
    private var lastBlackoutReassertAt = Date.distantPast
    private var blackoutGuardTimer: Timer?
    private var currentBtPollInterval: TimeInterval = 2.0
    var isDashboardVisible: (() -> Bool)?

    private var lastWifiCheck = Date.distantPast
    private var lastPresentAt = Date()
    private var lastCameraCheckAt = Date.distantPast
    private var lastBtNearAt = Date()
    private var lastLockAt = Date.distantPast

    // Rolling 3-sample median buffer and logging throttle state for Bluetooth RSSI
    private var btRssiSamples: [String: [Int]] = [:]
    private var lastBtLogAt = Date.distantPast
    private var lastBtLoggedNear: Bool? = nil
    private var lastBtLoggedRssi: Int? = nil
    private var minRssiSinceNear: Int? = nil
    private var btObservedWeakSignal: Bool = false
    private var btObservedFarSignal: Bool = false
    private var btWasAwayWhileLocked: Bool = false
    private var lastWakeAt = Date.distantPast
    private var lastBtVerifyPresentAt = Date.distantPast
    private var lastBtVerifyPresentRssi: Int? = nil
    private var lastBtVerifyPresentWasFace: Bool = false
    private var btSilenceVerifyInFlight: Bool = false
    private var timer: Timer?

    var onMenuRefresh: (() -> Void)?

    init() {
        self.settings = AppSettings.load()
        Logger.shared.onNewLine = { [weak self] line in
            guard let self else { return }
            self.recentLogs.append(line)
            if self.recentLogs.count > 40 {
                self.recentLogs.removeFirst(self.recentLogs.count - 40)
            }
        }
        btMonitor.onUpdate = { [weak self] devices, bleStatus in
            guard let self else { return }
            self.bluetoothDevices = devices
            self.bleStatusText = bleStatus
            self.evaluateBluetoothPresence()
        }
        locationAuthorized = locationAuth.isAuthorized
        locationAuth.onStatusChange = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.locationAuthorized = self.locationAuth.isAuthorized
                self.refreshWifi(force: true)
            }
        }
    }

    func start() {
        Logger.shared.log(
            "[START] PresenceLock started (mode=\(settings.mode.rawValue), wifiPolicy=\(settings.wifiPolicy.rawValue)/\(settings.savedWifiProfiles.count), softBlackout=\(settings.softBlackoutBeforeLock)/\(Int(settings.softBlackoutMinutes))m, btThr=\(settings.bluetoothRssiThreshold)dBm, btAway=\(Int(settings.bluetoothAwaySeconds))s, camIdle=\(Int(settings.idleBeforeCameraSeconds))s, camAbsent=\(Int(settings.cameraAbsentSeconds))s)"
        )
        blackoutCtrl.recoverOnStartupIfNeeded()
        refreshCameraAuth(requestIfNotDetermined: true)
        refreshWifi(force: true)
        refreshPreferredWifiNetworks()
        btMonitor.pollSystemPairedDevices(force: true)

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func tr(_ en: String, _ zh: String) -> String {
        settings.language.text(en, zh)
    }

    private func refreshLocalizedState() {
        refreshWifi(force: true, logIfForced: false)
        evaluateBluetoothPresence()
        if paused {
            overallStatusText = tr("Paused", "已暂停")
        } else if !isWifiAllowed {
            overallStatusText = wifiRuleReason
        } else if isSoftBlackout {
            let elapsed = softBlackoutStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            let remainMin = max(0, Int(ceil((settings.softBlackoutMinutes * 60.0 - elapsed) / 60.0)))
            overallStatusText = tr(
                "Soft blackout active (hard lock in ~\(remainMin)m)",
                "软黑屏保护中（约 \(remainMin) 分钟后转真锁屏）"
            )
        } else if isScreenLocked {
            overallStatusText = tr("Screen locked", "屏幕已锁定")
        } else {
            overallStatusText = (bluetoothIsNearby == true)
                ? tr("Active · Bluetooth nearby", "使用中 · 蓝牙在附近")
                : tr("Active (keyboard/mouse)", "使用中（键鼠活跃）")
        }
        if cameraAuthorized {
            cameraStatusText = tr(
                "Authorized (checks after \(Int(settings.idleBeforeCameraSeconds))s idle)",
                "已授权（空闲满 \(Int(settings.idleBeforeCameraSeconds))s 后检测）"
            )
        }
    }

    func refreshCameraAuth(requestIfNotDetermined: Bool) {
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        switch auth {
        case .authorized:
            cameraAuthorized = true
            cameraStatusText = tr(
                "Authorized (checks after \(Int(settings.idleBeforeCameraSeconds))s idle)",
                "已授权（空闲满 \(Int(settings.idleBeforeCameraSeconds))s 后检测）"
            )
        case .notDetermined:
            cameraAuthorized = false
            if requestIfNotDetermined {
                Logger.shared.log("[CAMERA] Requesting camera permission...")
                NSApp.activate(ignoringOtherApps: true)
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    Logger.shared.log("[CAMERA] Permission result: \(granted)")
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.cameraAuthorized = granted
                        self.cameraStatusText = granted
                            ? self.tr("Authorized (idle)", "已授权（待机）")
                            : self.tr("Camera permission denied", "未授权摄像头权限")
                    }
                }
            }
        default:
            cameraAuthorized = false
            cameraStatusText = tr(
                "Unauthorized (enable in System Settings > Privacy & Security > Camera)",
                "未授权（请在系统设置 → 隐私与安全性 → 相机中开启）"
            )
        }
    }

    func refreshWifi(force: Bool = false, logIfForced: Bool = true) {
        let now = Date()
        if !force && now.timeIntervalSince(lastWifiCheck) < 15.0 { return }
        lastWifiCheck = now

        let snapshot = SystemHelper.inspectWifi(interface: settings.wifiInterface)
        let (allowed, displayName, reason, logReason) = evaluateWifiPolicy(snapshot)
        let changed = allowed != isWifiAllowed || snapshot.displaySummary != currentWifi.displaySummary
        if changed || (force && logIfForced) {
            Logger.shared.log(
                "[WIFI] active=\(snapshot.isWifiActive) summary=\(snapshot.displaySummary) allowed=\(allowed) policy=\(settings.wifiPolicy.rawValue) reason=\(logReason)"
            )
        }
        currentWifi = snapshot
        isWifiAllowed = allowed
        wifiDisplayName = displayName
        wifiRuleReason = reason
    }

    private func evaluateWifiPolicy(_ snapshot: WifiSnapshot) -> (Bool, String, String, String) {
        let matchedProfile = settings.savedWifiProfiles.first { snapshot.matches($0) }
        let activeName = matchedProfile?.label ?? snapshot.displaySummary

        switch settings.wifiPolicy {
        case .allNetworks:
            if !snapshot.isWifiActive && settings.pauseWhenNoWifi {
                return (false, tr("Wi-Fi inactive", "未连接 Wi-Fi"), tr("Standby while offline", "断网自动待机"), "offline-standby")
            }
            return (
                true,
                activeName,
                snapshot.isWifiActive ? tr("Active on all networks", "所有网络模式 · 已生效") : tr("Offline protection active", "离线保护中"),
                snapshot.isWifiActive ? "all-networks" : "offline-protected"
            )

        case .allowSelected:
            if !snapshot.isWifiActive {
                return (false, tr("Wi-Fi inactive", "未连接 Wi-Fi"), tr("Standby (Wi-Fi disconnected)", "未连接 Wi-Fi，自动待机"), "offline-standby")
            }
            if settings.savedWifiProfiles.isEmpty {
                return (false, activeName, tr("Select at least one Wi-Fi network", "请先勾选生效 Wi-Fi"), "allowlist-empty")
            }
            if let hit = matchedProfile {
                return (true, hit.label, tr("Matched allowlisted Wi-Fi", "已命中生效 Wi-Fi"), "matched-allowlist")
            }
            return (false, activeName, tr("Standby (outside selected Wi-Fi)", "不在生效 Wi-Fi 列表，已待机"), "outside-allowlist")

        case .excludeSelected:
            if !snapshot.isWifiActive {
                return (
                    !settings.pauseWhenNoWifi,
                    tr("Wi-Fi inactive", "未连接 Wi-Fi"),
                    settings.pauseWhenNoWifi ? tr("Standby while offline", "断网自动待机") : tr("Offline protection active", "离线保护中"),
                    settings.pauseWhenNoWifi ? "offline-standby" : "offline-protected"
                )
            }
            if let excluded = matchedProfile {
                return (false, excluded.label, tr("Standby (trusted Wi-Fi excluded)", "命中安全 Wi-Fi，自动待机"), "excluded-safe-wifi")
            }
            return (true, activeName, tr("Protected (not excluded)", "非排除网络 · 已生效"), "not-excluded")
        }
    }

    func refreshPreferredWifiNetworks() {
        let iface = settings.wifiInterface
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let names = SystemHelper.listPreferredWifiNetworks(interface: iface)
            DispatchQueue.main.async {
                self?.preferredWifiNetworks = names
            }
        }
    }

    func isHistoricalWifiSelected(_ ssid: String) -> Bool {
        settings.savedWifiProfiles.contains {
            ($0.ssid?.caseInsensitiveCompare(ssid) == .orderedSame)
                || ($0.label.caseInsensitiveCompare(ssid) == .orderedSame)
        }
    }

    func toggleHistoricalWifi(_ ssid: String) {
        if let idx = settings.savedWifiProfiles.firstIndex(where: {
            ($0.ssid?.caseInsensitiveCompare(ssid) == .orderedSame)
                || ($0.label.caseInsensitiveCompare(ssid) == .orderedSame)
        }) {
            settings.savedWifiProfiles.remove(at: idx)
        } else if currentWifi.isWifiActive,
                  let liveSSID = currentWifi.ssid,
                  liveSSID.caseInsensitiveCompare(ssid) == .orderedSame {
            settings.savedWifiProfiles.append(currentWifi.toProfile(label: ssid, ssidOverride: ssid))
        } else {
            settings.savedWifiProfiles.append(
                WifiProfile(
                    id: UUID().uuidString,
                    label: ssid,
                    ssid: ssid,
                    security: "",
                    requireEnterprise8021X: false,
                    dhcpDnsServers: [],
                    routers: []
                )
            )
        }
        refreshWifi(force: true)
    }

    func saveCurrentWifiProfile(customLabel: String? = nil) {
        refreshWifi(force: true)
        guard currentWifi.isWifiActive else {
            Logger.shared.log("[WIFI] Cannot save profile: Wi-Fi is not active")
            return
        }
        let trimmed = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (trimmed?.isEmpty == false) ? trimmed : nil

        if let liveSSID = currentWifi.ssid,
           let idx = settings.savedWifiProfiles.firstIndex(where: { $0.ssid?.caseInsensitiveCompare(liveSSID) == .orderedSame }) {
            let enriched = currentWifi.toProfile(label: label ?? settings.savedWifiProfiles[idx].label, ssidOverride: liveSSID)
            settings.savedWifiProfiles[idx] = enriched
        } else if let label,
                  let idx = settings.savedWifiProfiles.firstIndex(where: { $0.label.caseInsensitiveCompare(label) == .orderedSame }) {
            let enriched = currentWifi.toProfile(label: label, ssidOverride: settings.savedWifiProfiles[idx].ssid ?? label)
            settings.savedWifiProfiles[idx] = enriched
        } else if !settings.savedWifiProfiles.contains(where: { currentWifi.matches($0) }) {
            let profile = currentWifi.toProfile(label: label)
            settings.savedWifiProfiles.append(profile)
            Logger.shared.log("[WIFI] Saved Wi-Fi profile: \(profile.label) (\(profile.summaryDescription))")
        }
        if settings.wifiPolicy == .allNetworks {
            settings.wifiPolicy = .allowSelected
        }
        refreshWifi(force: true)
    }

    func removeWifiProfile(id: String) {
        settings.savedWifiProfiles.removeAll { $0.id == id }
        refreshWifi(force: true)
    }

    func requestLocationForWifiSSID() {
        locationAuth.requestAccess()
    }

    func refreshBluetoothNow() {
        btMonitor.pollSystemPairedDevices(force: true)
    }

    func toggleBluetoothSelection(_ key: String) {
        var list = settings.selectedBluetoothKeys
        if let idx = list.firstIndex(of: key) {
            list.remove(at: idx)
        } else {
            list.append(key)
        }
        settings.selectedBluetoothKeys = list
        lastBtNearAt = Date()
        evaluateBluetoothPresence()
    }

    func togglePause() {
        paused.toggle()
        if !paused {
            lastPresentAt = Date()
            lastBtNearAt = Date()
            cameraEmptyCount = 0
            btObservedWeakSignal = false
            btObservedFarSignal = false
        }
        Logger.shared.log("[UI] paused=\(paused)")
        onMenuRefresh?()
    }

    func lockNow() {
        lastLockAt = Date()
        SystemHelper.lockScreen(sleepDisplay: settings.sleepDisplayOnLock, reason: "manual")
    }

    func testCameraNow() {
        Logger.shared.log("[MANUAL] Running one-shot camera presence check...")
        cameraStatusText = "Checking..."
        detector.checkPresence { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .present(let detail):
                    Logger.shared.log("[MANUAL] PRESENT (\(detail))")
                    self.cameraStatusText = "Test result: Present (\(detail))"
                case .absent:
                    Logger.shared.log("[MANUAL] ABSENT")
                    self.cameraStatusText = "Test result: Nobody detected"
                case .skipped(let reason):
                    Logger.shared.log("[MANUAL] SKIPPED (\(reason))")
                    self.cameraStatusText = "Skipped: \(reason)"
                case .unauthorized:
                    self.refreshCameraAuth(requestIfNotDetermined: true)
                }
            }
        }
    }

    private func resetTimersOnConfigChange() {
        lastPresentAt = Date()
        lastBtNearAt = Date()
        cameraEmptyCount = 0
        cameraAbsentSeconds = 0
        bluetoothAwaySeconds = 0
        btObservedWeakSignal = false
        btObservedFarSignal = false
        btRssiSamples.removeAll()
        let (allowed, displayName, reason, _) = evaluateWifiPolicy(currentWifi)
        isWifiAllowed = allowed
        wifiDisplayName = displayName
        wifiRuleReason = reason
        evaluateBluetoothPresence()
        onMenuRefresh?()
    }

    private func tryWakeDisplayOnApproach(deviceName: String, rssi: Int?, now: Date) {
        guard settings.wakeDisplayOnApproach,
              btWasAwayWhileLocked,
              SystemHelper.isScreenLocked(),
              let rssi else {
            return
        }
        let wakeThreshold = max(-58, settings.bluetoothRssiThreshold + 2)
        guard rssi >= wakeThreshold,
              now.timeIntervalSince(lastLockAt) >= 12.0,
              now.timeIntervalSince(lastWakeAt) >= 20.0 else {
            return
        }
        btWasAwayWhileLocked = false
        lastWakeAt = now
        SystemHelper.wakeDisplay(reason: "approach \(deviceName) rssi=\(rssi)dBm >= \(wakeThreshold)dBm")
    }

    private func evaluateBluetoothPresence() {
        let selected = Set(settings.selectedBluetoothKeys)
        guard !selected.isEmpty else {
            bluetoothIsNearby = nil
            bestSelectedRssi = nil
            bluetoothAwaySeconds = 0
            bluetoothSummaryText = tr("No companion devices selected", "未勾选随身设备")
            return
        }

        let now = Date()
        let wasAway = (bluetoothIsNearby == false)
        // Apply hysteresis when transitioning Away -> Near to prevent multipath bounces from resetting the timer
        let effectiveThreshold = wasAway
            ? min(-40, settings.bluetoothRssiThreshold + max(0, settings.bluetoothHysteresisDb))
            : settings.bluetoothRssiThreshold

        var bestSmoothedRssi: Int? = nil
        var bestRawRssi: Int? = nil
        var anyNear = false
        var bestName = ""
        var newestNearSeen: Date? = nil

        for dev in bluetoothDevices where selected.contains(dev.key) {
            let freshnessWindow = max(8.0, currentBtPollInterval + 4.0)
            let isFresh = dev.lastSeenAt.map { now.timeIntervalSince($0) <= freshnessWindow } ?? false
            if let raw = dev.rssi, isFresh {
                var history = btRssiSamples[dev.key] ?? []
                let prevRaw = history.last
                // Fast-drop bypass: on a sharp drop below threshold (e.g. standing up),
                // don't let 2 older desk readings delay the 3-sample median by extra poll cycles.
                if raw < effectiveThreshold, let prev = prevRaw, (prev - raw >= 10 || raw <= settings.bluetoothFarRssiThreshold) {
                    history = [raw]
                } else {
                    history.append(raw)
                    if history.count > 3 { history.removeFirst(history.count - 3) }
                }
                btRssiSamples[dev.key] = history
                let sorted = history.sorted()
                let smoothed = sorted[sorted.count / 2]

                if bestSmoothedRssi == nil || smoothed > bestSmoothedRssi! {
                    bestSmoothedRssi = smoothed
                    bestRawRssi = raw
                    bestName = dev.name
                }
                if smoothed >= effectiveThreshold {
                    anyNear = true
                    if let seen = dev.lastSeenAt, newestNearSeen == nil || seen > newestNearSeen! {
                        newestNearSeen = seen
                    }
                }
            } else if dev.connected {
                anyNear = true
                newestNearSeen = now
                if bestName.isEmpty { bestName = dev.name }
            } else {
                btRssiSamples[dev.key] = []
            }
        }

        if let raw = bestRawRssi {
            if minRssiSinceNear == nil || raw < minRssiSinceNear! {
                minRssiSinceNear = raw
            }
        }

        bestSelectedRssi = bestSmoothedRssi
        if anyNear {
            if lastBtLoggedNear == false {
                let minStr = minRssiSinceNear.map { "\($0) dBm" } ?? "no-signal"
                Logger.shared.log(
                    "[BT] Returned NEAR (\(bestName) smooth=\(bestSmoothedRssi.map(String.init) ?? "conn") raw=\(bestRawRssi.map(String.init) ?? "conn") dBm, minDuringAway=\(minStr))"
                )
                lastBtLogAt = now
                lastBtLoggedRssi = bestSmoothedRssi
            } else if let s = bestSmoothedRssi,
                      (lastBtLoggedRssi == nil || abs(s - lastBtLoggedRssi!) >= 8) && now.timeIntervalSince(lastBtLogAt) >= 5.0 {
                Logger.shared.log("[BT] Near \(bestName) rssi=\(s) dBm (raw=\(bestRawRssi ?? s), thr=\(settings.bluetoothRssiThreshold))")
                lastBtLogAt = now
                lastBtLoggedRssi = s
            }
            // Clear the 30s anti-blink camera cooldown only once signal reaches strong desk strength (>= -48 dBm),
            // preventing repeated camera flashes when a pocketed phone hovers around -54..-65 dBm.
            if let s = bestSmoothedRssi, s >= -48 {
                lastBtVerifyPresentAt = .distantPast
                lastBtVerifyPresentRssi = nil
                lastBtVerifyPresentWasFace = false
            }
            lastBtLoggedNear = true
            minRssiSinceNear = bestRawRssi
            btObservedWeakSignal = false
            btObservedFarSignal = false

            // Seamless restore when owner's Bluetooth returns during two-stage soft blackout
            // (covers both strong RSSI readings and reconnected devices without fresh RSSI).
            // For lid-close blackout, require Bluetooth to have gone away first (or the lid to re-open)
            // so closing the lid while your phone is on the desk does not immediately bounce back on.
            if isSoftBlackout && (!blackoutTriggeredByLidClose || btWentAwayDuringLidBlackout) {
                let wakeThreshold = max(-58, settings.bluetoothRssiThreshold + 2)
                if let rssi = bestSmoothedRssi {
                    if rssi >= wakeThreshold {
                        exitSoftBlackoutForOwnerReturn(deviceName: bestName, rssiLabel: "\(rssi)dBm")
                    }
                } else {
                    exitSoftBlackoutForOwnerReturn(deviceName: bestName, rssiLabel: "connected")
                }
            }

            // Immediate approach wake-display when returning while screen is locked
            tryWakeDisplayOnApproach(deviceName: bestName, rssi: bestSmoothedRssi, now: now)

            if let seen = newestNearSeen, seen > lastBtNearAt {
                lastBtNearAt = seen
            }
            bluetoothIsNearby = true
            bluetoothAwaySeconds = 0
            if let r = bestSmoothedRssi {
                bluetoothSummaryText = tr("Nearby (\(bestName) \(r) dBm)", "在附近（\(bestName) \(r) dBm）")
            } else {
                bluetoothSummaryText = tr("Connected (\(bestName))", "已连接（\(bestName)）")
            }
        } else {
            bluetoothIsNearby = false
            if isSoftBlackout && blackoutTriggeredByLidClose {
                btWentAwayDuringLidBlackout = true
            }
            bluetoothAwaySeconds = max(0, now.timeIntervalSince(lastBtNearAt))
            if let smoothed = bestSmoothedRssi {
                // Concrete weak-RSSI observation confirms attenuation;
                // only treat as deep-far while CURRENT smoothed RSSI stays <= far threshold
                btObservedWeakSignal = true
                btObservedFarSignal = (smoothed <= settings.bluetoothFarRssiThreshold)
            }
            let awayLogInterval: TimeInterval = (isScreenLocked || isSoftBlackout) ? 60.0 : 5.0
            if lastBtLoggedNear != false || now.timeIntervalSince(lastBtLogAt) >= awayLogInterval {
                let rssiStr = bestSmoothedRssi.map { "smooth=\($0) raw=\(bestRawRssi ?? $0) dBm" } ?? "no-signal"
                Logger.shared.log(
                    String(
                        format: "[BT] AWAY (%@, weakSeen=%@, thr=%d, recover=%d, away=%.0fs / %.0fs, min=%@)",
                        rssiStr,
                        btObservedWeakSignal ? "true" : "false",
                        settings.bluetoothRssiThreshold,
                        effectiveThreshold,
                        bluetoothAwaySeconds,
                        settings.bluetoothAwaySeconds,
                        minRssiSinceNear.map { "\($0)dBm" } ?? "none"
                    )
                )
                lastBtLogAt = now
                lastBtLoggedRssi = bestSmoothedRssi
            }
            lastBtLoggedNear = false

            if let r = bestSmoothedRssi {
                bluetoothSummaryText = tr(
                    String(format: "Weak signal (%@ %d dBm < %d · %.0fs / %.0fs)", bestName, r, settings.bluetoothRssiThreshold, bluetoothAwaySeconds, settings.bluetoothAwaySeconds),
                    String(format: "信号弱（%@ %d dBm < %d · %.0fs / %.0fs）", bestName, r, settings.bluetoothRssiThreshold, bluetoothAwaySeconds, settings.bluetoothAwaySeconds)
                )
            } else if btObservedWeakSignal {
                bluetoothSummaryText = tr(
                    String(format: "Out of range (%.0fs / %.0fs)", bluetoothAwaySeconds, settings.bluetoothAwaySeconds),
                    String(format: "远离后失联（%.0fs / %.0fs）", bluetoothAwaySeconds, settings.bluetoothAwaySeconds)
                )
            } else {
                let waitSecs = settings.mode == .bluetoothOnly
                    ? max(45.0, settings.bluetoothAwaySeconds * 2.0)
                    : max(25.0, settings.bluetoothAwaySeconds)
                bluetoothSummaryText = tr(
                    String(format: "BLE sleep silence (%.0fs / %.0fs verify)", bluetoothAwaySeconds, waitSecs),
                    String(format: "蓝牙静默休眠中（%.0fs / %.0fs 复核）", bluetoothAwaySeconds, waitSecs)
                )
            }

            // Event-driven fast launch: trigger fast camera confirmation directly on RSSI drop
            // without waiting for the next timer tick.
            if settings.mode == .smartHybrid
                && cameraAuthorized
                && btObservedWeakSignal
                && !isSoftBlackout
                && !paused
                && isWifiAllowed
                && !SystemHelper.isScreenLocked()
                && SystemHelper.hidIdleSeconds() >= settings.bluetoothMinHidIdleSeconds {
                let rssiNote = bestSmoothedRssi.map { "\($0)dBm" } ?? "no-signal"
                runFastBluetoothDropCameraConfirm(rssiNote: rssiNote, reasonTag: "bt-drop")
            }
        }
    }

    // MARK: - Two-Stage Soft Blackout -> Delayed Hard Lock & Intrusion Trap

    func cleanupBeforeExit() {
        if isSoftBlackout {
            stopBlackoutGuardTimer()
            isSoftBlackout = false
            blackoutTriggeredByLidClose = false
            btWentAwayDuringLidBlackout = false
            blackoutCtrl.restoreDisplays(reason: "app-exit")
        }
    }

    private func handleBluetoothAwayAction(reason: String) {
        if settings.softBlackoutBeforeLock {
            enterSoftBlackout(reason: reason)
        } else {
            lastLockAt = Date()
            lastPresentAt = Date()
            lastBtNearAt = Date()
            btObservedWeakSignal = false
            btObservedFarSignal = false
            btWasAwayWhileLocked = true
            cameraEmptyCount = 0
            overallStatusText = tr("Bluetooth away — locking screen", "蓝牙离席，已触发锁屏")
            onMenuRefresh?()
            SystemHelper.lockScreen(sleepDisplay: settings.sleepDisplayOnLock, reason: reason)
        }
    }

    private func enterSoftBlackout(reason: String, intrusionGraceSeconds: TimeInterval = 0.0) {
        guard !isSoftBlackout, !SystemHelper.isScreenLocked() else { return }
        let now = Date()
        isSoftBlackout = true
        softBlackoutStartedAt = now
        blackoutIntrusionGraceUntil = now.addingTimeInterval(intrusionGraceSeconds)
        lastBlackoutHidIdle = SystemHelper.hidIdleSeconds()
        lastBlackoutReassertAt = now
        btObservedWeakSignal = false
        btObservedFarSignal = false
        cameraEmptyCount = 0
        overallStatusText = (reason == "lid-closed")
            ? tr("Lid-closed blackout active (hard lock in \(Int(settings.softBlackoutMinutes))m)", "合盖软黑屏保护中（\(Int(settings.softBlackoutMinutes)) 分钟后真锁屏）")
            : tr("Soft blackout active (hard lock in \(Int(settings.softBlackoutMinutes))m)", "软黑屏保护中（\(Int(settings.softBlackoutMinutes)) 分钟后真锁屏）")
        blackoutCtrl.engageBlackout(reason: reason)
        startBlackoutGuardTimer()
        onMenuRefresh?()
    }

    private func exitSoftBlackoutForOwnerReturn(deviceName: String, rssiLabel: String) {
        guard isSoftBlackout else { return }
        stopBlackoutGuardTimer()
        isSoftBlackout = false
        softBlackoutStartedAt = nil
        blackoutTriggeredByLidClose = false
        btWentAwayDuringLidBlackout = false
        lastPresentAt = Date()
        lastBtNearAt = Date()
        cameraEmptyCount = 0
        blackoutCtrl.restoreDisplays(reason: "owner-return(\(deviceName) \(rssiLabel))")
        overallStatusText = (deviceName == "lid-open")
            ? tr("Lid opened with owner nearby — displays restored", "已开盖且本人在场，屏幕已恢复")
            : tr("Bluetooth returned — displays restored", "蓝牙已回到工位，已自动恢复屏幕")
        onMenuRefresh?()
    }

    private func escalateSoftBlackoutToNativeLock(reason: String, sleepDisplay: Bool) {
        guard isSoftBlackout else { return }
        stopBlackoutGuardTimer()
        isSoftBlackout = false
        softBlackoutStartedAt = nil
        blackoutTriggeredByLidClose = false
        btWentAwayDuringLidBlackout = false
        lastLockAt = Date()
        lastPresentAt = Date()
        lastBtNearAt = Date()
        btWasAwayWhileLocked = true
        cameraEmptyCount = 0
        overallStatusText = sleepDisplay
            ? tr("Blackout timeout — hard locked", "软黑屏超时，已转真锁屏息屏")
            : tr("Input detected while away — locked", "检测到外人碰键鼠，已拉起原生锁屏")
        onMenuRefresh?()

        // Engage macOS native Lock Screen FIRST while displays remain pitch black so the desktop
        // never flashes; restore display brightness/gamma only after the lock screen is active.
        SystemHelper.lockScreen(sleepDisplay: false, reason: reason)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.blackoutCtrl.restoreDisplays(reason: "post-lock(\(reason))")
            if sleepDisplay {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                    proc.arguments = ["displaysleepnow"]
                    try? proc.run()
                    proc.waitUntilExit()
                    Logger.shared.log("[ACTION] pmset displaysleepnow exited with \(proc.terminationStatus)")
                }
            }
        }
    }

    private func startBlackoutGuardTimer() {
        stopBlackoutGuardTimer()
        let t = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            self?.checkBlackoutGuard()
        }
        blackoutGuardTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func stopBlackoutGuardTimer() {
        blackoutGuardTimer?.invalidate()
        blackoutGuardTimer = nil
    }

    private func checkBlackoutGuard() {
        guard isSoftBlackout else {
            stopBlackoutGuardTimer()
            return
        }

        if SystemHelper.isScreenLocked() {
            stopBlackoutGuardTimer()
            isSoftBlackout = false
            softBlackoutStartedAt = nil
            blackoutTriggeredByLidClose = false
            btWentAwayDuringLidBlackout = false
            blackoutCtrl.restoreDisplays(reason: "already-locked")
            return
        }

        let now = Date()
        let curIdle = SystemHelper.hidIdleSeconds()

        // Intrusion lock trap: any keyboard/mouse input during soft blackout (after any brief lid-close grace)
        // immediately raises the native macOS Lock Screen without exposing the desktop.
        if now >= blackoutIntrusionGraceUntil {
            let sinceGrace = now.timeIntervalSince(blackoutIntrusionGraceUntil)
            let inputDetected = (curIdle < min(1.5, sinceGrace)) || (curIdle + 0.5 < lastBlackoutHidIdle)
            lastBlackoutHidIdle = curIdle
            if inputDetected {
                Logger.shared.log(String(format: "[BLACKOUT] HID input detected while protected (idle=%.2fs); escalating to native lock screen", curIdle))
                escalateSoftBlackoutToNativeLock(reason: "blackout-intrusion-input", sleepDisplay: false)
                return
            }
        } else {
            lastBlackoutHidIdle = curIdle
        }

        let elapsed = softBlackoutStartedAt.map { now.timeIntervalSince($0) } ?? 0
        let hardLockSecs = max(60.0, settings.softBlackoutMinutes * 60.0)
        if elapsed >= hardLockSecs {
            Logger.shared.log(String(format: "[BLACKOUT] Soft blackout reached %.0fs limit; escalating to hard lock + display sleep", elapsed))
            escalateSoftBlackoutToNativeLock(reason: "blackout-timeout(\(Int(elapsed))s)", sleepDisplay: settings.sleepDisplayOnLock)
            return
        }

        if now.timeIntervalSince(lastBlackoutReassertAt) >= 3.0 {
            blackoutCtrl.reassertBlackout()
            lastBlackoutReassertAt = now
        }
    }

    /// Event-driven fast 2-shot camera confirmation (~4-6s total) triggered immediately on
    /// Bluetooth attenuation. Includes a 30s anti-blink cooldown when the user is confirmed seated.
    private func runFastBluetoothDropCameraConfirm(rssiNote: String, reasonTag: String) {
        let now = Date()
        let sincePresent = now.timeIntervalSince(lastBtVerifyPresentAt)
        // If check #1 caught the user mid-standup (e.g. body at -65 dBm) and RSSI keeps dropping
        // significantly (>= 7 dBm further, or vanishes to no-signal) >= 4s later, break the 30s
        // cooldown early to re-verify instead of waiting 30s.
        let furtherDropBypass: Bool = {
            guard sincePresent >= 4.0, let prevRssi = lastBtVerifyPresentRssi else { return false }
            if let curRssi = bestSelectedRssi {
                return (prevRssi - curRssi) >= 7
            }
            return btObservedWeakSignal
        }()
        guard !btSilenceVerifyInFlight,
              !isSoftBlackout,
              cameraAuthorized,
              !paused,
              !SystemHelper.isScreenLocked(),
              now.timeIntervalSince(lastLockAt) >= 15.0,
              (sincePresent >= 30.0 || furtherDropBypass),
              SystemHelper.hidIdleSeconds() >= settings.bluetoothMinHidIdleSeconds else {
            return
        }

        btSilenceVerifyInFlight = true
        let bypassTag = furtherDropBypass && sincePresent < 30.0 ? ", cooldown-break" : ""
        Logger.shared.log("[BT+CAMERA] Fast confirm #1 triggered (\(reasonTag), \(rssiNote)\(bypassTag))")
        overallStatusText = tr("Bluetooth drop — verifying via camera...", "蓝牙衰减，摄像头快速确认中...")
        onMenuRefresh?()

        detector.checkPresence { [weak self] firstResult in
            DispatchQueue.main.async {
                guard let self else { return }
                switch firstResult {
                case .present(let detail):
                    self.btSilenceVerifyInFlight = false
                    self.lastBtVerifyPresentAt = Date()
                    self.lastBtVerifyPresentRssi = self.bestSelectedRssi
                    self.lastBtVerifyPresentWasFace = detail.hasPrefix("face")
                    self.lastBtNearAt = Date()
                    self.lastPresentAt = Date()
                    self.bluetoothAwaySeconds = 0
                    self.btObservedFarSignal = false
                    Logger.shared.log("[BT+CAMERA] Fast confirm #1 PRESENT (\(detail)); suppressing lock (30s cooldown, baseRssi=\(self.lastBtVerifyPresentRssi.map { "\($0)dBm" } ?? "none"))")
                    self.cameraStatusText = self.tr("Present (\(detail)) — 30s cooldown", "蓝牙衰减复核有人（\(detail)），30s 冷却")
                    self.overallStatusText = self.tr("Weak BT · Person present", "蓝牙偏弱 · 摄像头确认有人")
                    self.onMenuRefresh?()

                case .absent:
                    // In reversible soft-blackout mode, a strong Bluetooth drop (<= -70 dBm)
                    // or complete signal loss after weak RSSI confirms departure after check #1 (~0.5s).
                    let deepDrop = self.bestSelectedRssi.map { $0 <= -70 } ?? self.btObservedWeakSignal
                    if self.settings.softBlackoutBeforeLock && deepDrop {
                        self.btSilenceVerifyInFlight = false
                        if !self.paused
                            && !self.isSoftBlackout
                            && self.isWifiAllowed
                            && self.bluetoothIsNearby == false
                            && !SystemHelper.isScreenLocked()
                            && SystemHelper.hidIdleSeconds() >= self.settings.bluetoothMinHidIdleSeconds {
                            Logger.shared.log("[BT+CAMERA] Fast confirm #1 ABSENT with deep BT drop (\(rssiNote)); engaging soft blackout immediately")
                            self.cameraStatusText = self.tr("Deep BT drop + absent — blackout engaged", "蓝牙大幅衰减 + 无人，已秒黑屏")
                            self.handleBluetoothAwayAction(reason: "\(reasonTag)+camera-1x-absent(\(rssiNote))")
                        } else {
                            Logger.shared.log("[BT+CAMERA] Fast confirm #1 action cancelled (state changed during capture)")
                        }
                        self.onMenuRefresh?()
                        return
                    }

                    let confirmGap: TimeInterval = self.settings.softBlackoutBeforeLock ? 1.0 : 1.5
                    Logger.shared.log(String(format: "[BT+CAMERA] Fast confirm #1 ABSENT; re-checking in %.1fs...", confirmGap))
                    self.cameraStatusText = self.tr(
                        String(format: "Empty #1 — confirming in %.1fs...", confirmGap),
                        String(format: "第 1 次无人，%.1fs 后二次确认...", confirmGap)
                    )
                    self.overallStatusText = self.tr(
                        String(format: "Nobody detected — confirming in %.1fs...", confirmGap),
                        String(format: "未检测到人，%.1fs 后二次确认...", confirmGap)
                    )
                    self.onMenuRefresh?()

                    DispatchQueue.main.asyncAfter(deadline: .now() + confirmGap) { [weak self] in
                        guard let self else { return }
                        if self.paused
                            || !self.isWifiAllowed
                            || SystemHelper.isScreenLocked()
                            || SystemHelper.hidIdleSeconds() < self.settings.bluetoothMinHidIdleSeconds
                            || self.bluetoothIsNearby == true {
                            self.btSilenceVerifyInFlight = false
                            Logger.shared.log("[BT+CAMERA] Fast confirm #2 cancelled (user active, Bluetooth returned, or Wi-Fi changed)")
                            return
                        }

                        self.detector.checkPresence { [weak self] secondResult in
                            DispatchQueue.main.async {
                                guard let self else { return }
                                self.btSilenceVerifyInFlight = false
                                switch secondResult {
                                case .present(let detail):
                                    self.lastBtVerifyPresentAt = Date()
                                    self.lastBtVerifyPresentRssi = self.bestSelectedRssi
                                    self.lastBtVerifyPresentWasFace = detail.hasPrefix("face")
                                    self.lastBtNearAt = Date()
                                    self.lastPresentAt = Date()
                                    self.bluetoothAwaySeconds = 0
                                    self.btObservedFarSignal = false
                                    Logger.shared.log("[BT+CAMERA] Fast confirm #2 PRESENT (\(detail)); cancelling lock (30s cooldown, baseRssi=\(self.lastBtVerifyPresentRssi.map { "\($0)dBm" } ?? "none"))")
                                    self.cameraStatusText = self.tr("Confirm #2 present (\(detail)) — 30s cooldown", "二次确认有人（\(detail)），30s 冷却")
                                    self.overallStatusText = self.tr("Person present — lock cancelled", "摄像头确认有人，已取消锁屏")
                                case .absent:
                                    if !self.paused
                                        && !self.isSoftBlackout
                                        && self.isWifiAllowed
                                        && self.bluetoothIsNearby == false
                                        && !SystemHelper.isScreenLocked()
                                        && SystemHelper.hidIdleSeconds() >= self.settings.bluetoothMinHidIdleSeconds {
                                        Logger.shared.log("[BT+CAMERA] Fast confirm #2 ABSENT (\(rssiNote)); triggering Bluetooth away action")
                                        self.cameraStatusText = self.settings.softBlackoutBeforeLock
                                            ? self.tr("BT drop + 2x absent — soft blackout", "蓝牙衰减 + 无人，已进入软黑屏")
                                            : self.tr("BT drop + 2x absent — locked", "蓝牙衰减 + 连续 2 次无人，已锁屏")
                                        self.handleBluetoothAwayAction(reason: "\(reasonTag)+camera-2x-absent(\(rssiNote))")
                                    } else {
                                        Logger.shared.log("[BT+CAMERA] Fast confirm #2 action cancelled (state changed during capture)")
                                    }
                                case .skipped(let reason):
                                    Logger.shared.log("[BT+CAMERA] Fast confirm #2 skipped: \(reason)")
                                case .unauthorized:
                                    self.cameraAuthorized = false
                                }
                                self.onMenuRefresh?()
                            }
                        }
                    }

                case .skipped(let reason):
                    self.btSilenceVerifyInFlight = false
                    Logger.shared.log("[BT+CAMERA] Fast confirm #1 skipped: \(reason)")
                    self.onMenuRefresh?()

                case .unauthorized:
                    self.btSilenceVerifyInFlight = false
                    self.cameraAuthorized = false
                    self.onMenuRefresh?()
                }
            }
        }
    }

    /// 3-gear adaptive Bluetooth polling cadence:
    /// - 1.0s (Turbo): Bluetooth signal degraded/away OR soft blackout active (rapid blackout & return restore)
    /// - 1.5s (Alert): settings window open, user stopped typing/mousing, or RSSI in warning zone (< threshold + 5 dB)
    /// - 5.0s (Locked): screen locked with approach-wake enabled (60s if disabled)
    /// - 10.0s (Eco): user actively typing/mousing with strong desk signal
    /// - 30.0s (Standby): paused or outside saved Wi-Fi networks
    private func desiredBluetoothPollInterval() -> TimeInterval {
        if paused || !isWifiAllowed {
            return 30.0
        }
        if isSoftBlackout {
            return 1.0
        }
        if isScreenLocked {
            return settings.wakeDisplayOnApproach ? 5.0 : 60.0
        }
        if bluetoothIsNearby == false {
            return 1.0
        }
        if isDashboardVisible?() == true {
            return 1.5
        }
        if let rssi = bestSelectedRssi, rssi < settings.bluetoothRssiThreshold + 5 {
            return 1.5
        }
        let activeCutoff = max(2.0, settings.bluetoothMinHidIdleSeconds)
        if hidIdleSeconds < activeCutoff {
            return 10.0
        }
        return 1.5
    }

    private func tick() {
        refreshWifi(force: false)
        isScreenLocked = SystemHelper.isScreenLocked()
        hidIdleSeconds = SystemHelper.hidIdleSeconds()
        let lidClosed = SystemHelper.isLidClosed()
        let prevLidClosed = lastLidClosed
        lastLidClosed = lidClosed

        if settings.mode != .cameraOnly {
            let pollInterval = desiredBluetoothPollInterval()
            currentBtPollInterval = pollInterval
            btMonitor.pollSystemPairedDevices(force: false, minInterval: pollInterval)
            evaluateBluetoothPresence()
        }

        if !isSoftBlackout && !isScreenLocked && !lidClosed {
            blackoutCtrl.cacheCurrentBuiltinBrightness()
        }

        if paused {
            if isSoftBlackout {
                stopBlackoutGuardTimer()
                isSoftBlackout = false
                softBlackoutStartedAt = nil
                blackoutTriggeredByLidClose = false
                btWentAwayDuringLidBlackout = false
                blackoutCtrl.restoreDisplays(reason: "paused")
            }
            overallStatusText = tr("Paused", "已暂停")
            onMenuRefresh?()
            return
        }

        if !isWifiAllowed {
            if isSoftBlackout {
                stopBlackoutGuardTimer()
                isSoftBlackout = false
                softBlackoutStartedAt = nil
                blackoutTriggeredByLidClose = false
                btWentAwayDuringLidBlackout = false
                blackoutCtrl.restoreDisplays(reason: "wifi-policy-standby")
            }
            lastPresentAt = Date()
            lastBtNearAt = Date()
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            overallStatusText = wifiRuleReason
            onMenuRefresh?()
            return
        }

        // Lid-open edge: restore lid-triggered soft blackout when owner's Bluetooth is nearby
        if prevLidClosed == true && lidClosed == false {
            Logger.shared.log("[LID] Laptop lid opened")
            if isSoftBlackout && blackoutTriggeredByLidClose {
                let btEnabledForLid = settings.mode != .cameraOnly && !settings.selectedBluetoothKeys.isEmpty
                if !btEnabledForLid || bluetoothIsNearby == true {
                    let rssiLabel = bestSelectedRssi.map { "\($0)dBm" } ?? "nearby"
                    exitSoftBlackoutForOwnerReturn(deviceName: "lid-open", rssiLabel: rssiLabel)
                    // Built-in display may take ~0.5s to come back online after lid open; re-apply saved brightness
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self, !self.isSoftBlackout, !SystemHelper.isScreenLocked() else { return }
                        self.blackoutCtrl.restoreDisplays(reason: "lid-open-reconfirm")
                    }
                } else {
                    Logger.shared.log("[LID] Lid opened while companion Bluetooth is away; keeping soft blackout active")
                }
            }
        }

        // Lid-close edge: immediately engage soft blackout once to protect external displays in clamshell mode
        if prevLidClosed == false && lidClosed == true {
            Logger.shared.log("[LID] Laptop lid closed")
            if settings.blackoutOnLidClose && !isSoftBlackout && !isScreenLocked {
                blackoutTriggeredByLidClose = true
                btWentAwayDuringLidBlackout = (bluetoothIsNearby == false)
                enterSoftBlackout(reason: "lid-closed", intrusionGraceSeconds: 2.0)
                // Reassert blackout after macOS clamshell display reconfiguration (~0.8s & ~1.8s)
                for delay in [0.8, 1.8] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self, self.isSoftBlackout else { return }
                        self.blackoutCtrl.reassertBlackout()
                    }
                }
                return
            }
        }

        if isSoftBlackout {
            let elapsed = softBlackoutStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            let remainMin = max(0, Int(ceil((settings.softBlackoutMinutes * 60.0 - elapsed) / 60.0)))
            overallStatusText = tr("Soft blackout active (hard lock in ~\(remainMin)m)", "软黑屏保护中（约 \(remainMin) 分钟后转真锁屏）")
            onMenuRefresh?()
            return
        }

        if isScreenLocked {
            lastPresentAt = Date()
            lastBtNearAt = Date()
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            overallStatusText = tr("Screen locked", "屏幕已锁定")

            // Approach auto-wake: safely light up the lock screen for Touch ID when returning nearby
            let btEnabledLocked = settings.mode != .cameraOnly && !settings.selectedBluetoothKeys.isEmpty
            if btEnabledLocked && settings.wakeDisplayOnApproach {
                if bluetoothIsNearby == false {
                    btWasAwayWhileLocked = true
                } else {
                    tryWakeDisplayOnApproach(deviceName: "companion", rssi: bestSelectedRssi, now: Date())
                }
            }

            onMenuRefresh?()
            return
        }

        btWasAwayWhileLocked = false

        let now = Date()
        if now.timeIntervalSince(lastLockAt) < 15.0 {
            return
        }

        // HID active veto: never lock, open camera, or accumulate stale BT away debt while typing/mousing
        if hidIdleSeconds < settings.bluetoothMinHidIdleSeconds {
            lastBtNearAt = now
            bluetoothAwaySeconds = 0
        }
        if hidIdleSeconds < min(settings.idleBeforeCameraSeconds, settings.bluetoothMinHidIdleSeconds) {
            let lastHid = now.addingTimeInterval(-hidIdleSeconds)
            if lastHid > lastPresentAt { lastPresentAt = lastHid }
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
        }

        // 1. Three-signal fusion: HID veto + immediate 2-shot camera confirm on Bluetooth drop + far fallback
        let btEnabled = settings.mode != .cameraOnly && !settings.selectedBluetoothKeys.isEmpty
        if btEnabled && (bluetoothIsNearby == false) && (hidIdleSeconds >= settings.bluetoothMinHidIdleSeconds) {
            if settings.mode == .smartHybrid && cameraAuthorized && btObservedWeakSignal {
                let rssiNote = bestSelectedRssi.map { "\($0)dBm" } ?? "no-signal"
                runFastBluetoothDropCameraConfirm(rssiNote: rssiNote, reasonTag: "bt-drop")
                // Wait for the in-flight camera confirmation rather than firing BT-far fallback on the same tick
                if btSilenceVerifyInFlight {
                    onMenuRefresh?()
                    return
                }
            }

            if btObservedFarSignal {
                // Deep out-of-room fallback (<= -82 dBm): only honor the 30s camera cooldown when
                // a foreground face was explicitly confirmed; body-only detections must not block
                // deep walk-away blackout.
                let recentlyVerifiedPresent = (settings.mode == .smartHybrid && cameraAuthorized)
                    && lastBtVerifyPresentWasFace
                    && (now.timeIntervalSince(lastBtVerifyPresentAt) < 30.0)
                if !recentlyVerifiedPresent
                    && bluetoothAwaySeconds >= settings.bluetoothAwaySeconds
                    && (settings.mode == .smartHybrid || settings.mode == .bluetoothOnly) {
                    handleBluetoothAwayAction(
                        reason: "bluetooth-far-away(\(Int(bluetoothAwaySeconds))s, min=\(minRssiSinceNear ?? -99)dBm)"
                    )
                    return
                }
            } else if btObservedWeakSignal {
                if (settings.mode == .bluetoothOnly || (settings.mode == .smartHybrid && !cameraAuthorized))
                    && bluetoothAwaySeconds >= settings.bluetoothAwaySeconds {
                    handleBluetoothAwayAction(reason: "bluetooth-weak-away(\(Int(bluetoothAwaySeconds))s)")
                    return
                }
            } else {
                // Sudden no-signal from strong RSSI (e.g. iOS locked BLE power-saving silence for ~20-30s)
                if settings.mode == .smartHybrid && cameraAuthorized {
                    let silenceVerifySeconds = max(25.0, settings.bluetoothAwaySeconds)
                    if bluetoothAwaySeconds >= silenceVerifySeconds {
                        runFastBluetoothDropCameraConfirm(rssiNote: "no-signal(\(Int(bluetoothAwaySeconds))s)", reasonTag: "bt-silence")
                    }
                } else if settings.mode == .bluetoothOnly || (settings.mode == .smartHybrid && !cameraAuthorized) {
                    let silenceLockSeconds = max(45.0, settings.bluetoothAwaySeconds * 2.0)
                    if bluetoothAwaySeconds >= silenceLockSeconds {
                        handleBluetoothAwayAction(reason: "bluetooth-silence-away(\(Int(bluetoothAwaySeconds))s)")
                        return
                    }
                }
            }
        }

        if settings.mode == .bluetoothOnly {
            if settings.selectedBluetoothKeys.isEmpty {
                overallStatusText = tr("Select at least one Bluetooth device", "请先勾选至少一个随身蓝牙设备")
            } else if bluetoothIsNearby == true {
                overallStatusText = tr("Bluetooth nearby (camera disabled)", "蓝牙在附近（不调用摄像头）")
            } else {
                let remain = max(0, Int(ceil(settings.bluetoothAwaySeconds - bluetoothAwaySeconds)))
                overallStatusText = tr("Bluetooth away — locking in \(remain)s", "蓝牙远离中（\(remain)s 后触发）")
            }
            onMenuRefresh?()
            return
        }

        // Avoid overwriting fast-confirm status text while an async Bluetooth-drop camera check is in flight
        if btSilenceVerifyInFlight {
            onMenuRefresh?()
            return
        }

        // 2. Camera fallback path (only after extended keyboard/mouse inactivity)
        if hidIdleSeconds < settings.idleBeforeCameraSeconds {
            let lastHid = now.addingTimeInterval(-hidIdleSeconds)
            if lastHid > lastPresentAt { lastPresentAt = lastHid }
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            cameraStatusText = tr("Idle (keyboard/mouse active)", "待机（键鼠活跃）")
            overallStatusText = (btEnabled && bluetoothIsNearby == true)
                ? tr("Active · Bluetooth nearby", "使用中 · 蓝牙在附近")
                : tr("Active (keyboard/mouse)", "使用中（键鼠活跃）")
            onMenuRefresh?()
            return
        }

        // In Dual Confirm mode, skip camera completely while Bluetooth is nearby
        if settings.mode == .bothRequired && btEnabled && bluetoothIsNearby == true {
            lastPresentAt = now
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            cameraStatusText = tr("Idle (Bluetooth nearby)", "待机（蓝牙在附近）")
            overallStatusText = tr("Bluetooth nearby (Dual Confirm)", "蓝牙在附近（双重确认）")
            onMenuRefresh?()
            return
        }

        if now.timeIntervalSince(lastCameraCheckAt) < settings.cameraCheckIntervalSeconds {
            if cameraEmptyCount > 0 {
                cameraAbsentSeconds = now.timeIntervalSince(lastPresentAt)
                let remain = max(0, Int(ceil(settings.cameraAbsentSeconds - cameraAbsentSeconds)))
                overallStatusText = tr("Nobody detected — locking in \(remain)s", "未检测到人（\(remain)s 后锁屏）")
            }
            onMenuRefresh?()
            return
        }
        lastCameraCheckAt = now

        guard cameraAuthorized else {
            overallStatusText = tr("Waiting for Camera permission", "等待摄像头权限")
            onMenuRefresh?()
            return
        }

        detector.checkPresence { [weak self] result in
            DispatchQueue.main.async {
                self?.handleCameraResult(result)
            }
        }
    }

    private func handleCameraResult(_ result: PresenceCheckResult) {
        if paused || isSoftBlackout || !isWifiAllowed {
            return
        }
        let now = Date()
        hidIdleSeconds = SystemHelper.hidIdleSeconds()
        if hidIdleSeconds < settings.idleBeforeCameraSeconds {
            lastPresentAt = now.addingTimeInterval(-hidIdleSeconds)
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            cameraStatusText = tr("Idle (keyboard/mouse active)", "待机（键鼠活跃）")
            overallStatusText = tr("Active (keyboard/mouse)", "使用中（键鼠活跃）")
            onMenuRefresh?()
            return
        }

        switch result {
        case .present(let detail):
            lastPresentAt = now
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            Logger.shared.log("[CAMERA] Present: \(detail)")
            cameraStatusText = tr("Present (\(detail))", "检测到有人（\(detail)）")
            overallStatusText = tr("Person detected (\(detail))", "屏幕前有人（\(detail)）")

        case .absent:
            cameraEmptyCount += 1
            cameraAbsentSeconds = now.timeIntervalSince(lastPresentAt)
            Logger.shared.log(
                String(format: "[CAMERA] Absent #%d (absent=%.1fs / %.0fs)", cameraEmptyCount, cameraAbsentSeconds, settings.cameraAbsentSeconds)
            )
            // Cross-channel fusion: if regular camera check sees nobody while Bluetooth is ALSO away,
            // trigger Bluetooth away action immediately instead of waiting for the 60s camera-only timeout.
            if settings.mode == .smartHybrid
                && !isSoftBlackout
                && !SystemHelper.isScreenLocked()
                && bluetoothIsNearby == false
                && btObservedWeakSignal
                && SystemHelper.hidIdleSeconds() >= settings.bluetoothMinHidIdleSeconds {
                Logger.shared.log("[BT+CAMERA] Regular camera check confirmed ABSENT while BT away; triggering immediately")
                handleBluetoothAwayAction(reason: "camera-absent+bt-away(\(Int(bluetoothAwaySeconds))s)")
                return
            }
            let remain = max(0, Int(ceil(settings.cameraAbsentSeconds - cameraAbsentSeconds)))
            cameraStatusText = tr("Nobody detected (check #\(cameraEmptyCount))", "未检测到人（第 \(cameraEmptyCount) 次）")
            overallStatusText = tr("Nobody detected — locking in \(remain)s", "未检测到人（\(remain)s 后锁屏）")

            let camReady = cameraAbsentSeconds >= settings.cameraAbsentSeconds
                && cameraEmptyCount >= settings.cameraRequiredEmptyChecks

            let btAllowsLock: Bool
            if settings.mode == .bothRequired && !settings.selectedBluetoothKeys.isEmpty {
                btAllowsLock = (bluetoothIsNearby == false) && (bluetoothAwaySeconds >= settings.bluetoothAwaySeconds)
            } else {
                btAllowsLock = true
            }

            if camReady && btAllowsLock && !SystemHelper.isScreenLocked() {
                if settings.mode == .bothRequired
                    && settings.softBlackoutBeforeLock
                    && !settings.selectedBluetoothKeys.isEmpty
                    && bluetoothIsNearby == false {
                    handleBluetoothAwayAction(reason: "dual-confirm-absent(\(Int(cameraAbsentSeconds))s)")
                } else {
                    lastLockAt = now
                    cameraEmptyCount = 0
                    lastPresentAt = now
                    if bluetoothIsNearby == false {
                        btWasAwayWhileLocked = true
                    }
                    overallStatusText = tr("Absence timeout — locking screen", "无人超时，已触发锁屏")
                    SystemHelper.lockScreen(
                        sleepDisplay: settings.sleepDisplayOnLock,
                        reason: "camera-absent(\(Int(cameraAbsentSeconds))s)"
                    )
                }
            }

        case .skipped(let reason):
            Logger.shared.log("[CAMERA] Skipped: \(reason)")
            cameraStatusText = tr("Skipped (\(reason))", "跳过（\(reason)）")

        case .unauthorized:
            cameraAuthorized = false
            cameraStatusText = tr("Camera permission required", "未授权摄像头权限")
        }
        onMenuRefresh?()
    }
}
