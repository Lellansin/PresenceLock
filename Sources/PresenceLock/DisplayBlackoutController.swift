import CoreGraphics
import Darwin
import Foundation

/// Controls visual screen blackout across built-in and external displays:
/// - Built-in displays: sets hardware backlight brightness to 0.0 via DisplayServices.
/// - External displays: zeroes RGB display gamma LUT via CoreGraphics.
/// Persists pre-blackout brightness to disk so displays always recover cleanly after crashes/restarts.
final class DisplayBlackoutController {
    private struct PersistedState: Codable {
        var active: Bool
        var savedBuiltin: [String: Float]
    }

    private typealias CanChangeFn = @convention(c) (UInt32) -> Bool
    private typealias GetBrightFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightFn = @convention(c) (UInt32, Float) -> Int32

    private let dsHandle: UnsafeMutableRawPointer?
    private let canChangeFn: CanChangeFn?
    private let getBrightFn: GetBrightFn?
    private let setBrightFn: SetBrightFn?

    private var savedBuiltin: [String: Float] = [:]
    private var lastKnownBuiltin: [String: Float] = [:]
    private var didDimBuiltin: Bool = false
    private let stateURL: URL

    init() {
        try? FileManager.default.createDirectory(at: AppSettings.configDirURL, withIntermediateDirectories: true)
        self.stateURL = AppSettings.configDirURL.appendingPathComponent("blackout-state.json")

        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        self.dsHandle = handle
        if let handle {
            self.canChangeFn = dlsym(handle, "DisplayServicesCanChangeBrightness").map { unsafeBitCast($0, to: CanChangeFn.self) }
            self.getBrightFn = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetBrightFn.self) }
            self.setBrightFn = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetBrightFn.self) }
        } else {
            self.canChangeFn = nil
            self.getBrightFn = nil
            self.setBrightFn = nil
        }
    }

    deinit {
        if let dsHandle {
            dlclose(dsHandle)
        }
    }

    private func onlineDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    func recoverOnStartupIfNeeded() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data),
              state.active else {
            return
        }
        savedBuiltin = state.savedBuiltin
        Logger.shared.log("[BLACKOUT] Recovering displays from prior active blackout state on startup")
        restoreDisplays(reason: "startup-recovery")
    }

    /// Periodically caches live built-in display brightness while the lid is open and displays are active,
    /// so a lid-closed blackout can still restore the exact prior brightness when the lid reopens.
    func cacheCurrentBuiltinBrightness() {
        for did in onlineDisplays() {
            if CGDisplayIsBuiltin(did) != 0, canChangeFn?(did) == true {
                var current: Float = -1.0
                if getBrightFn?(did, &current) == 0, current > 0.02 {
                    lastKnownBuiltin["\(did)"] = current
                }
            }
        }
    }

    func engageBlackout(reason: String) {
        savedBuiltin = [:]
        didDimBuiltin = false
        let displays = onlineDisplays()
        for did in displays {
            if CGDisplayIsBuiltin(did) != 0, canChangeFn?(did) == true {
                var current: Float = -1.0
                if getBrightFn?(did, &current) == 0, current > 0.02 {
                    savedBuiltin["\(did)"] = current
                    lastKnownBuiltin["\(did)"] = current
                } else if let cached = lastKnownBuiltin["\(did)"] {
                    savedBuiltin["\(did)"] = cached
                } else {
                    savedBuiltin["\(did)"] = 0.55
                }
                _ = setBrightFn?(did, 0.0)
                didDimBuiltin = true
            } else {
                CGSetDisplayTransferByFormula(did, 0, 0, 1, 0, 0, 1, 0, 0, 1)
            }
        }
        // If lid was already closed (built-in display offline), seed savedBuiltin from last cached brightness
        if savedBuiltin.isEmpty && !lastKnownBuiltin.isEmpty {
            savedBuiltin = lastKnownBuiltin
        }
        persistState(active: true)
        Logger.shared.log("[BLACKOUT] Engaged soft blackout on \(displays.count) display(s) (reason=\(reason))")
    }

    func reassertBlackout() {
        for did in onlineDisplays() {
            if CGDisplayIsBuiltin(did) != 0, canChangeFn?(did) == true {
                var current: Float = -1.0
                if getBrightFn?(did, &current) == 0, current > 0.005 {
                    if savedBuiltin["\(did)"] == nil {
                        savedBuiltin["\(did)"] = lastKnownBuiltin["\(did)"] ?? current
                    }
                    _ = setBrightFn?(did, 0.0)
                    didDimBuiltin = true
                }
            } else {
                CGSetDisplayTransferByFormula(did, 0, 0, 1, 0, 0, 1, 0, 0, 1)
            }
        }
    }

    func restoreDisplays(reason: String) {
        var toRestore = savedBuiltin
        if toRestore.isEmpty,
           let data = try? Data(contentsOf: stateURL),
           let persisted = try? JSONDecoder().decode(PersistedState.self, from: data) {
            toRestore = persisted.savedBuiltin
        }

        for did in onlineDisplays() {
            if CGDisplayIsBuiltin(did) != 0, canChangeFn?(did) == true {
                if let saved = toRestore["\(did)"] {
                    let target = max(0.05, min(1.0, saved))
                    _ = setBrightFn?(did, target)
                } else if didDimBuiltin {
                    _ = setBrightFn?(did, 0.55)
                }
            }
        }
        didDimBuiltin = false
        CGDisplayRestoreColorSyncSettings()
        persistState(active: false)
        Logger.shared.log("[BLACKOUT] Restored displays (reason=\(reason))")
    }

    private func persistState(active: Bool) {
        let state = PersistedState(active: active, savedBuiltin: savedBuiltin)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }
}
