# PresenceLock

**Smart walk-away auto-lock for macOS — Bluetooth proximity + on-device Apple Vision fallback, built in pure Swift with zero third-party dependencies.**

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](https://lellansin.github.io/PresenceLock/)
[![Swift](https://img.shields.io/badge/Swift-Native%20AppKit%20%2B%20SwiftUI-F05138?logo=swift&logoColor=white)](Sources/PresenceLock)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Docs](https://img.shields.io/badge/Website-GitHub%20Pages-22c55e)](https://lellansin.github.io/PresenceLock/)

---

## Why PresenceLock?

Modern developer Macs frequently run Electron IDEs, AI coding agents, browser automation tools, or local background daemons that hold a `NoDisplaySleepAssertion` / `PreventUserIdleDisplaySleep` power assertion for hours or days. When that happens, **macOS's built-in display sleep and auto-lock silently stop working** — leaving your workstation unlocked in an open-plan office.

Existing workarounds each have blind spots:
- **Bluetooth-only lockers** fail the moment you leave your phone on your desk and walk away.
- **Camera-only lockers** blink the green camera LED constantly while you are simply reading code or docs.
- **Closed-source utilities** asking for Camera + Bluetooth permissions are hard to trust.

**PresenceLock** fuses three local signals cleanly in ~1,000 lines of auditable native Swift:

1. **Event-Driven Bluetooth + Vision Fusion (~4–6s Walk-Away Lock)** — Tracks your paired iPhone / Apple Watch / BLE device with 3-sample median RSSI smoothing and `+6 dBm` hysteresis. Active keyboard/mouse input always vetoes locking. The moment Bluetooth attenuates below threshold (default `-60 dBm`) while idle, PresenceLock runs a rapid 2-shot Vision check (2s apart) to lock in ~4–6 seconds — or immediately cancels with a 30s anti-blink cooldown if you are still seated with your phone in your pocket. Deep walk-away (`≤ -76 dBm`) also triggers cleanly even if the lid is closed.
2. **iOS BLE Sleep & Phone-on-Desk Resilient** — Distinguishes sudden iOS locked-screen BLE silence (`no-signal` without attenuation) from physical walk-away drops so your Mac never false-locks while your phone naps on the desk. If you leave your phone behind and walk away, low-frequency Vision checks (`40s` idle → `20s` interval → `60s`) catch it automatically. Active video calls are detected via CoreMediaIO and never interrupted.
3. **Bypasses `NoDisplaySleepAssertion` + Safe Approach Wake** — Locks immediately via `SACLockScreenImmediate` and turns off all displays via `pmset displaysleepnow`, overriding awake assertions held by Electron apps or AI agents. When you walk back to your desk (`≥ -58 dBm`), PresenceLock wakes the lock screen (`caffeinate -u -t 2`) so Touch ID or Apple Watch Unlock is ready instantly — without ever storing or injecting passwords.
4. **Optional Two-Stage Soft Blackout + Intrusion Lock Trap** — For short breaks (e.g. grabbing coffee), optionally black out all displays first (built-in backlight `0.0` + external gamma `0.0`) and restore seamlessly when your Bluetooth device returns — while any keyboard/mouse input while you are away immediately raises the native macOS Lock Screen *before* restoring brightness (zero desktop flash), and long absences automatically upgrade to hard lock + display sleep after your configured timeout (`1–120 min`). You can also enable **lid-close soft blackout** so closing a MacBook connected to an external monitor immediately blacks out the external display (auto-restoring when you re-open the lid with your companion device nearby).
5. **Flexible Wi-Fi Geofencing & Historical Search (Works Even When macOS Redacts SSID)** — Choose **All Networks**, **Selected Only (Allowlist)**, or **Exclude Safe Wi-Fi (Denylist)**, search macOS historical preferred Wi-Fi networks directly in the Settings sidebar, or bind the current network's 802.1X / DHCP DNS / gateway fingerprint with one click (with optional CoreLocation SSID access).
6. **Native macOS Sidebar UI + EN / 中文 Switching** — Clean Apple System Settings–style sidebar dashboard (`Overview`, `Sensors`, `Network`, `Protection`, `Activity`), defaulting to English with one-time system-locale auto-detection and an instant in-app English / 简体中文 switcher.

---

## Trigger Modes

| Mode | Behavior | Best For |
| --- | --- | --- |
| **Smart Hybrid** *(default)* | Locks via Bluetooth immediately when your companion device moves away (0 camera LED); falls back to low-frequency camera checks if you leave your phone on the desk. | Daily office use |
| **Bluetooth Only** | Never opens the camera. Locks only when all selected companion Bluetooth devices move out of range. | Users who always carry their phone/watch |
| **Camera Only** | Ignores Bluetooth. Checks the built-in camera after keyboard/mouse inactivity and locks when nobody is detected. | Desktops without a Bluetooth companion |
| **Dual Confirm** | Skips camera while Bluetooth is nearby; locks only when Bluetooth is away *and* camera confirms nobody is present. | Maximum protection against false locks |

---

## Quick Start

Requires **macOS 13+** (Apple Silicon or Intel) and Xcode Command Line Tools (`swiftc`).

```bash
git clone https://github.com/Lellansin/PresenceLock.git
cd PresenceLock

# 1. (Recommended) Create a local 10-year code signing cert in your login Keychain
#    so macOS preserves Camera & Bluetooth permissions across future rebuilds.
./scripts/setup-signing-cert.sh

# 2. Build, install into ~/Applications, and enable LaunchAgent auto-start
./scripts/install-launchagent.sh
```

On first launch:
1. Approve the **Camera** and **Bluetooth** macOS permission prompts (one-time if you ran `setup-signing-cert.sh`).
2. Select your companion phone or watch in the **Bluetooth Proximity** section and verify its live RSSI (`-35` to `-55 dBm` at the desk; default `-60 dBm` / `8s` with 2-shot fast Vision confirm works great in open offices).
3. *(Optional)* Connect to your office Wi-Fi and click **Add Current Wi-Fi** to restrict enforcement to work networks.

### Manual Build / Uninstall

```bash
# Build only (outputs build/PresenceLock.app)
./scripts/build.sh

# Stop LaunchAgent and remove ~/Applications/PresenceLock.app (keeps config)
./scripts/uninstall.sh

# Remove everything including config and logs
./scripts/uninstall.sh --purge
```

---

## Configuration & Logs

All personal settings stay strictly on your local machine — nothing is ever hardcoded into the repository:

- **Config file**: `~/.config/presence-lock/config.json` (auto-saved from the SwiftUI dashboard)
- **Activity log**: `~/Library/Logs/PresenceLock/presence-lock.log` (auto-rotates at 2 MB)
- **LaunchAgent**: `~/Library/LaunchAgents/io.github.lellansin.presence-lock.plist`

---

## Privacy & Security Guarantee

- **100% On-Device**: Zero network requests, zero telemetry, zero third-party SDKs.
- **In-Memory Vision Only**: Camera frames are passed directly as `CVPixelBuffer` to Apple's `Vision.framework` (`VNDetectFaceRectanglesRequest` + `VNDetectHumanRectanglesRequest`) and discarded immediately. No image is ever written to disk.
- **Built-in Camera Only**: Uses `AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera])` so it never triggers Continuity Camera on nearby iPhones.
- **Call-Safe**: Checks `kCMIODevicePropertyDeviceIsRunningSomewhere` before opening the camera; active video calls are always treated as present.

---

## Architecture

```
Sources/PresenceLock/
├── main.swift                    # Menu bar status item, single-instance guard, SwiftUI window host
├── Models.swift                  # TriggerMode, WifiProfile fingerprinting, AppSettings persistence
├── PresenceController.swift      # State machine: median RSSI smoothing, hysteresis, hybrid lock & soft blackout
├── DisplayBlackoutController.swift # Built-in backlight 0 + external gamma blackout & crash-safe recovery
├── BluetoothMonitor.swift        # Paired device RSSI polling + passive CoreBluetooth BLE scanning
├── CameraDetector.swift          # Built-in camera burst capture + Apple Vision face/upper-body check
├── SystemHelper.swift            # HID idle time, lock state, ipconfig Wi-Fi parser, lock + display sleep
├── DashboardView.swift           # Native SwiftUI settings & live monitor UI
└── Logger.swift                  # Thread-safe rotating file logger
```

## License

[MIT](LICENSE) © 2026 Lellansin Huang
