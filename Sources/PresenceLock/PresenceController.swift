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
                resetTimersOnConfigChange()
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
    @Published var isWifiMatched: Bool = true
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

    @Published var isSoftBlackout: Bool = false
    private var softBlackoutStartedAt: Date? = nil
    private var lastBlackoutHidIdle: Double = 0
    private var lastBlackoutReassertAt = Date.distantPast
    private var blackoutGuardTimer: Timer?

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
    }

    func start() {
        Logger.shared.log(
            "[START] PresenceLock started (mode=\(settings.mode.rawValue), softBlackout=\(settings.softBlackoutBeforeLock)/\(Int(settings.softBlackoutMinutes))m, btThr=\(settings.bluetoothRssiThreshold)dBm, btAway=\(Int(settings.bluetoothAwaySeconds))s, camIdle=\(Int(settings.idleBeforeCameraSeconds))s, camAbsent=\(Int(settings.cameraAbsentSeconds))s, wifiRestricted=\(settings.restrictToSavedWifi))"
        )
        blackoutCtrl.recoverOnStartupIfNeeded()
        refreshCameraAuth(requestIfNotDetermined: true)
        refreshWifi(force: true)
        btMonitor.pollSystemPairedDevices(force: true)

        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func refreshCameraAuth(requestIfNotDetermined: Bool) {
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        switch auth {
        case .authorized:
            cameraAuthorized = true
            cameraStatusText = "Authorized (checks after \(Int(settings.idleBeforeCameraSeconds))s idle)"
        case .notDetermined:
            cameraAuthorized = false
            if requestIfNotDetermined {
                Logger.shared.log("[CAMERA] Requesting camera permission...")
                NSApp.activate(ignoringOtherApps: true)
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    Logger.shared.log("[CAMERA] Permission result: \(granted)")
                    DispatchQueue.main.async {
                        self?.cameraAuthorized = granted
                        self?.cameraStatusText = granted ? "Authorized (idle)" : "Camera permission denied"
                    }
                }
            }
        default:
            cameraAuthorized = false
            cameraStatusText = "Unauthorized (enable in System Settings > Privacy & Security > Camera)"
        }
    }

    func refreshWifi(force: Bool = false) {
        let now = Date()
        if !force && now.timeIntervalSince(lastWifiCheck) < 15.0 { return }
        lastWifiCheck = now

        let snapshot = SystemHelper.inspectWifi(interface: settings.wifiInterface)
        let matched = computeWifiMatch(snapshot)
        if matched != isWifiMatched || snapshot.displaySummary != currentWifi.displaySummary || force {
            Logger.shared.log(
                "[WIFI] active=\(snapshot.isWifiActive) summary=\(snapshot.displaySummary) matched=\(matched) restricted=\(settings.restrictToSavedWifi)"
            )
        }
        currentWifi = snapshot
        isWifiMatched = matched
    }

    private func computeWifiMatch(_ snapshot: WifiSnapshot) -> Bool {
        guard settings.restrictToSavedWifi else { return true }
        guard !settings.savedWifiProfiles.isEmpty else { return false }
        return settings.savedWifiProfiles.contains { snapshot.matches($0) }
    }

    func saveCurrentWifiProfile(customLabel: String? = nil) {
        refreshWifi(force: true)
        guard currentWifi.isWifiActive else {
            Logger.shared.log("[WIFI] Cannot save profile: Wi-Fi is not active")
            return
        }
        let trimmed = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (trimmed?.isEmpty == false) ? trimmed : nil
        let profile = currentWifi.toProfile(label: label)

        // Avoid duplicate fingerprint entries
        if !settings.savedWifiProfiles.contains(where: { currentWifi.matches($0) }) {
            settings.savedWifiProfiles.append(profile)
            settings.restrictToSavedWifi = true
            Logger.shared.log("[WIFI] Saved office Wi-Fi profile: \(profile.label) (\(profile.summaryDescription))")
        }
        refreshWifi(force: true)
    }

    func removeWifiProfile(id: String) {
        settings.savedWifiProfiles.removeAll { $0.id == id }
        refreshWifi(force: true)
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
        isWifiMatched = computeWifiMatch(currentWifi)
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
            bluetoothSummaryText = "No companion devices selected"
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
            let isFresh = dev.lastSeenAt.map { now.timeIntervalSince($0) <= 8.0 } ?? false
            if let raw = dev.rssi, isFresh {
                var history = btRssiSamples[dev.key] ?? []
                history.append(raw)
                if history.count > 3 { history.removeFirst(history.count - 3) }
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
            lastBtLoggedNear = true
            minRssiSinceNear = bestRawRssi
            btObservedWeakSignal = false
            btObservedFarSignal = false

            // Seamless restore when owner's Bluetooth returns during two-stage soft blackout
            // (covers both strong RSSI readings and reconnected devices without fresh RSSI)
            if isSoftBlackout {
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
                bluetoothSummaryText = "Nearby (\(bestName) \(r) dBm)"
            } else {
                bluetoothSummaryText = "Connected (\(bestName))"
            }
        } else {
            bluetoothIsNearby = false
            bluetoothAwaySeconds = max(0, now.timeIntervalSince(lastBtNearAt))
            if let smoothed = bestSmoothedRssi {
                // Concrete weak-RSSI observation confirms attenuation; <= far threshold skips camera confirm
                btObservedWeakSignal = true
                if smoothed <= settings.bluetoothFarRssiThreshold {
                    btObservedFarSignal = true
                }
            }
            let awayLogInterval: TimeInterval = isScreenLocked ? 60.0 : 5.0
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
                bluetoothSummaryText = String(
                    format: "Weak signal (%@ %d dBm < %d · %.0fs / %.0fs)",
                    bestName, r, settings.bluetoothRssiThreshold, bluetoothAwaySeconds, settings.bluetoothAwaySeconds
                )
            } else if btObservedWeakSignal {
                bluetoothSummaryText = String(
                    format: "Out of range (%.0fs / %.0fs)",
                    bluetoothAwaySeconds, settings.bluetoothAwaySeconds
                )
            } else {
                let waitSecs = settings.mode == .bluetoothOnly
                    ? max(45.0, settings.bluetoothAwaySeconds * 2.0)
                    : max(25.0, settings.bluetoothAwaySeconds)
                bluetoothSummaryText = String(
                    format: "BLE sleep silence (%.0fs / %.0fs verify)",
                    bluetoothAwaySeconds, waitSecs
                )
            }
        }
    }

    // MARK: - Two-Stage Soft Blackout -> Delayed Hard Lock & Intrusion Trap

    func cleanupBeforeExit() {
        if isSoftBlackout {
            stopBlackoutGuardTimer()
            isSoftBlackout = false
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
            overallStatusText = "Bluetooth away — locking screen"
            onMenuRefresh?()
            SystemHelper.lockScreen(sleepDisplay: settings.sleepDisplayOnLock, reason: reason)
        }
    }

    private func enterSoftBlackout(reason: String) {
        guard !isSoftBlackout, !SystemHelper.isScreenLocked() else { return }
        let now = Date()
        isSoftBlackout = true
        softBlackoutStartedAt = now
        lastBlackoutHidIdle = SystemHelper.hidIdleSeconds()
        lastBlackoutReassertAt = now
        btObservedWeakSignal = false
        btObservedFarSignal = false
        cameraEmptyCount = 0
        overallStatusText = "Soft blackout active (hard lock in \(Int(settings.softBlackoutMinutes))m)"
        blackoutCtrl.engageBlackout(reason: reason)
        startBlackoutGuardTimer()
        onMenuRefresh?()
    }

    private func exitSoftBlackoutForOwnerReturn(deviceName: String, rssiLabel: String) {
        guard isSoftBlackout else { return }
        stopBlackoutGuardTimer()
        isSoftBlackout = false
        softBlackoutStartedAt = nil
        lastPresentAt = Date()
        lastBtNearAt = Date()
        cameraEmptyCount = 0
        blackoutCtrl.restoreDisplays(reason: "owner-return(\(deviceName) \(rssiLabel))")
        overallStatusText = "Bluetooth returned — displays restored"
        onMenuRefresh?()
    }

    private func escalateSoftBlackoutToNativeLock(reason: String, sleepDisplay: Bool) {
        guard isSoftBlackout else { return }
        stopBlackoutGuardTimer()
        isSoftBlackout = false
        softBlackoutStartedAt = nil
        lastLockAt = Date()
        lastPresentAt = Date()
        lastBtNearAt = Date()
        btWasAwayWhileLocked = true
        cameraEmptyCount = 0
        overallStatusText = sleepDisplay
            ? "Blackout timeout — hard locked"
            : "Input detected while away — locked"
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
            blackoutCtrl.restoreDisplays(reason: "already-locked")
            return
        }

        let now = Date()
        let curIdle = SystemHelper.hidIdleSeconds()

        // Intrusion lock trap: any keyboard/mouse input while owner's Bluetooth is still away
        // immediately raises the native macOS Lock Screen without exposing the desktop.
        let inputDetected = (curIdle < 1.5) || (curIdle + 0.5 < lastBlackoutHidIdle)
        lastBlackoutHidIdle = curIdle
        if inputDetected {
            Logger.shared.log(String(format: "[BLACKOUT] HID input detected while Bluetooth away (idle=%.2fs); escalating to native lock screen", curIdle))
            escalateSoftBlackoutToNativeLock(reason: "blackout-intrusion-input", sleepDisplay: false)
            return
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
        guard !btSilenceVerifyInFlight,
              !isSoftBlackout,
              cameraAuthorized,
              !paused,
              !SystemHelper.isScreenLocked(),
              now.timeIntervalSince(lastLockAt) >= 15.0,
              now.timeIntervalSince(lastBtVerifyPresentAt) >= 30.0,
              SystemHelper.hidIdleSeconds() >= settings.bluetoothMinHidIdleSeconds else {
            return
        }

        btSilenceVerifyInFlight = true
        Logger.shared.log("[BT+CAMERA] Fast confirm #1 triggered (\(reasonTag), \(rssiNote))")
        overallStatusText = "Bluetooth drop — verifying via camera..."
        onMenuRefresh?()

        detector.checkPresence { [weak self] firstResult in
            DispatchQueue.main.async {
                guard let self else { return }
                switch firstResult {
                case .present(let detail):
                    self.btSilenceVerifyInFlight = false
                    self.lastBtVerifyPresentAt = Date()
                    self.lastBtNearAt = Date()
                    self.lastPresentAt = Date()
                    self.bluetoothAwaySeconds = 0
                    self.btObservedWeakSignal = false
                    self.btObservedFarSignal = false
                    Logger.shared.log("[BT+CAMERA] Fast confirm #1 PRESENT (\(detail)); suppressing lock (30s cooldown)")
                    self.cameraStatusText = "Present (\(detail)) — 30s cooldown"
                    self.overallStatusText = "Weak BT · Person present"
                    self.onMenuRefresh?()

                case .absent:
                    Logger.shared.log("[BT+CAMERA] Fast confirm #1 ABSENT; re-checking in 2s...")
                    self.cameraStatusText = "Empty #1 — confirming in 2s..."
                    self.overallStatusText = "Nobody detected — confirming in 2s..."
                    self.onMenuRefresh?()

                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        guard let self else { return }
                        if self.paused
                            || SystemHelper.isScreenLocked()
                            || SystemHelper.hidIdleSeconds() < self.settings.bluetoothMinHidIdleSeconds
                            || self.bluetoothIsNearby == true {
                            self.btSilenceVerifyInFlight = false
                            Logger.shared.log("[BT+CAMERA] Fast confirm #2 cancelled (user active or Bluetooth returned)")
                            return
                        }

                        self.detector.checkPresence { [weak self] secondResult in
                            DispatchQueue.main.async {
                                guard let self else { return }
                                self.btSilenceVerifyInFlight = false
                                switch secondResult {
                                case .present(let detail):
                                    self.lastBtVerifyPresentAt = Date()
                                    self.lastBtNearAt = Date()
                                    self.lastPresentAt = Date()
                                    self.bluetoothAwaySeconds = 0
                                    self.btObservedWeakSignal = false
                                    self.btObservedFarSignal = false
                                    Logger.shared.log("[BT+CAMERA] Fast confirm #2 PRESENT (\(detail)); cancelling lock (30s cooldown)")
                                    self.cameraStatusText = "Confirm #2 present (\(detail)) — 30s cooldown"
                                    self.overallStatusText = "Person present — lock cancelled"
                                case .absent:
                                    if !self.paused
                                        && !self.isSoftBlackout
                                        && !SystemHelper.isScreenLocked()
                                        && SystemHelper.hidIdleSeconds() >= self.settings.bluetoothMinHidIdleSeconds {
                                        Logger.shared.log("[BT+CAMERA] Fast confirm #2 ABSENT (\(rssiNote)); triggering Bluetooth away action")
                                        self.cameraStatusText = self.settings.softBlackoutBeforeLock
                                            ? "BT drop + 2x absent — soft blackout"
                                            : "BT drop + 2x absent — locked"
                                        self.handleBluetoothAwayAction(reason: "\(reasonTag)+camera-2x-absent(\(rssiNote))")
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

    private func tick() {
        refreshWifi(force: false)
        isScreenLocked = SystemHelper.isScreenLocked()
        hidIdleSeconds = SystemHelper.hidIdleSeconds()

        if settings.mode != .cameraOnly {
            btMonitor.pollSystemPairedDevices(force: false)
            evaluateBluetoothPresence()
        }

        if paused {
            if isSoftBlackout {
                stopBlackoutGuardTimer()
                isSoftBlackout = false
                softBlackoutStartedAt = nil
                blackoutCtrl.restoreDisplays(reason: "paused")
            }
            overallStatusText = "Paused"
            onMenuRefresh?()
            return
        }

        if settings.restrictToSavedWifi && !isWifiMatched {
            if isSoftBlackout {
                stopBlackoutGuardTimer()
                isSoftBlackout = false
                softBlackoutStartedAt = nil
                blackoutCtrl.restoreDisplays(reason: "left-saved-wifi")
            }
            lastPresentAt = Date()
            lastBtNearAt = Date()
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            overallStatusText = settings.savedWifiProfiles.isEmpty
                ? "Standby (add an office Wi-Fi profile first)"
                : "Standby (outside saved Wi-Fi)"
            onMenuRefresh?()
            return
        }

        if isSoftBlackout {
            let elapsed = softBlackoutStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            let remainMin = max(0, Int(ceil((settings.softBlackoutMinutes * 60.0 - elapsed) / 60.0)))
            overallStatusText = "Soft blackout active (hard lock in ~\(remainMin)m)"
            onMenuRefresh?()
            return
        }

        if isScreenLocked {
            lastPresentAt = Date()
            lastBtNearAt = Date()
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            overallStatusText = "Screen locked"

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

        // HID active veto: never lock or open camera while keyboard/mouse is active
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
            }

            if btObservedFarSignal {
                if bluetoothAwaySeconds >= settings.bluetoothAwaySeconds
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
                overallStatusText = "Select at least one Bluetooth device"
            } else if bluetoothIsNearby == true {
                overallStatusText = "Bluetooth nearby (camera disabled)"
            } else {
                let remain = max(0, Int(ceil(settings.bluetoothAwaySeconds - bluetoothAwaySeconds)))
                overallStatusText = "Bluetooth away — locking in \(remain)s"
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
            cameraStatusText = "Idle (keyboard/mouse active)"
            overallStatusText = (btEnabled && bluetoothIsNearby == true)
                ? "Active · Bluetooth nearby"
                : "Active (keyboard/mouse)"
            onMenuRefresh?()
            return
        }

        // In Dual Confirm mode, skip camera completely while Bluetooth is nearby
        if settings.mode == .bothRequired && btEnabled && bluetoothIsNearby == true {
            lastPresentAt = now
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            cameraStatusText = "Idle (Bluetooth nearby)"
            overallStatusText = "Bluetooth nearby (Dual Confirm)"
            onMenuRefresh?()
            return
        }

        if now.timeIntervalSince(lastCameraCheckAt) < settings.cameraCheckIntervalSeconds {
            if cameraEmptyCount > 0 {
                cameraAbsentSeconds = now.timeIntervalSince(lastPresentAt)
                let remain = max(0, Int(ceil(settings.cameraAbsentSeconds - cameraAbsentSeconds)))
                overallStatusText = "Nobody detected — locking in \(remain)s"
            }
            onMenuRefresh?()
            return
        }
        lastCameraCheckAt = now

        guard cameraAuthorized else {
            overallStatusText = "Waiting for Camera permission"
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
        let now = Date()
        hidIdleSeconds = SystemHelper.hidIdleSeconds()
        if hidIdleSeconds < settings.idleBeforeCameraSeconds {
            lastPresentAt = now.addingTimeInterval(-hidIdleSeconds)
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            cameraStatusText = "Idle (keyboard/mouse active)"
            overallStatusText = "Active (keyboard/mouse)"
            onMenuRefresh?()
            return
        }

        switch result {
        case .present(let detail):
            lastPresentAt = now
            cameraEmptyCount = 0
            cameraAbsentSeconds = 0
            Logger.shared.log("[CAMERA] Present: \(detail)")
            cameraStatusText = "Present (\(detail))"
            overallStatusText = "Person detected (\(detail))"

        case .absent:
            cameraEmptyCount += 1
            cameraAbsentSeconds = now.timeIntervalSince(lastPresentAt)
            Logger.shared.log(
                String(format: "[CAMERA] Absent #%d (absent=%.1fs / %.0fs)", cameraEmptyCount, cameraAbsentSeconds, settings.cameraAbsentSeconds)
            )
            let remain = max(0, Int(ceil(settings.cameraAbsentSeconds - cameraAbsentSeconds)))
            cameraStatusText = "Nobody detected (check #\(cameraEmptyCount))"
            overallStatusText = "Nobody detected — locking in \(remain)s"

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
                    overallStatusText = "Absence timeout — locking screen"
                    SystemHelper.lockScreen(
                        sleepDisplay: settings.sleepDisplayOnLock,
                        reason: "camera-absent(\(Int(cameraAbsentSeconds))s)"
                    )
                }
            }

        case .skipped(let reason):
            Logger.shared.log("[CAMERA] Skipped: \(reason)")
            cameraStatusText = "Skipped (\(reason))"

        case .unauthorized:
            cameraAuthorized = false
            cameraStatusText = "Camera permission required"
        }
        onMenuRefresh?()
    }
}
