import CoreBluetooth
import Foundation

/// Represents a paired or BLE-discovered companion Bluetooth device.
struct BluetoothDeviceInfo: Identifiable, Equatable {
    let key: String      // "mac:<ADDR>" for paired devices or "ble:<UUID>" for scanned peripherals
    var name: String
    var source: String   // "Paired" or "BLE Scan"
    var connected: Bool
    var rssi: Int?       // Latest RSSI in dBm (e.g., -52)
    var lastSeenAt: Date?

    var id: String { key }
}

/// Combines macOS system paired device RSSI (which resolves Apple rotating BLE addresses
/// to stable device identities) with passive CoreBluetooth BLE scanning.
final class BluetoothMonitor: NSObject, CBCentralManagerDelegate {
    private let queue = DispatchQueue(label: "io.github.lellansin.presence-lock.bt")
    private var central: CBCentralManager?
    private var devicesByKey: [String: BluetoothDeviceInfo] = [:]
    private var lastSystemPoll = Date.distantPast
    private var isPollingSystem = false
    private var pendingForcedPoll = false

    private(set) var bleStatusText: String = "Initializing"
    var onUpdate: (([BluetoothDeviceInfo], String) -> Void)?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: queue, options: [
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            bleStatusText = "BLE scan active"
            Logger.shared.log("[BT] CoreBluetooth powered on; starting passive BLE scan")
            central.scanForPeripherals(withServices: nil, options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: true
            ])
        case .unauthorized:
            bleStatusText = "BLE unauthorized (using paired list)"
            Logger.shared.log("[BT] CoreBluetooth unauthorized; relying on system paired devices")
        case .poweredOff:
            bleStatusText = "Bluetooth powered off"
            Logger.shared.log("[BT] System Bluetooth is powered off")
        case .unsupported:
            bleStatusText = "BLE unsupported"
        default:
            bleStatusText = "BLE state: \(central.state.rawValue)"
        }
        emitUpdate()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiVal = RSSI.intValue
        guard rssiVal < 0 && rssiVal > -120 else { return }

        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let periphName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (advName?.isEmpty == false ? advName : nil)
            ?? (periphName?.isEmpty == false ? periphName : nil)
        guard let validName = resolvedName, !validName.isEmpty else { return }

        let now = Date()

        // Enrich an existing paired device entry if the advertised name matches
        var matchedPairedKey: String?
        for (key, existing) in devicesByKey where existing.source == "Paired" {
            if existing.name.caseInsensitiveCompare(validName) == .orderedSame {
                matchedPairedKey = key
                break
            }
        }

        if let pairedKey = matchedPairedKey, var info = devicesByKey[pairedKey] {
            info.rssi = rssiVal
            info.lastSeenAt = now
            devicesByKey[pairedKey] = info
        } else {
            let bleKey = "ble:\(peripheral.identifier.uuidString)"
            devicesByKey[bleKey] = BluetoothDeviceInfo(
                key: bleKey,
                name: validName,
                source: "BLE Scan",
                connected: false,
                rssi: rssiVal,
                lastSeenAt: now
            )
        }
    }

    func pollSystemPairedDevices(force: Bool = false, minInterval: TimeInterval = 2.0) {
        queue.async { [weak self] in
            guard let self else { return }
            let now = Date()
            if self.isPollingSystem {
                if force {
                    self.pendingForcedPoll = true
                } else {
                    self.emitUpdate()
                }
                return
            }
            if !force && now.timeIntervalSince(self.lastSystemPoll) < minInterval {
                self.emitUpdate()
                return
            }
            self.isPollingSystem = true
            self.pendingForcedPoll = false
            self.lastSystemPoll = now
            let staleAfter = max(6.0, minInterval + 2.0)

            // Execute system_profiler off the serial BT queue so CoreBluetooth callbacks are never blocked
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
                proc.arguments = ["SPBluetoothDataType", "-json"]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = Pipe()
                var outputData: Data?
                var runError: Error?
                do {
                    try proc.run()
                    outputData = pipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                } catch {
                    runError = error
                }

                self?.queue.async { [weak self] in
                    guard let self else { return }
                    if let data = outputData {
                        self.parseSystemBluetoothJSON(data, now: Date(), staleAfter: staleAfter)
                    } else if let err = runError {
                        Logger.shared.log("[BT] system_profiler failed: \(err.localizedDescription)")
                    }

                    let staleCutoff = Date().addingTimeInterval(-60)
                    for (key, dev) in self.devicesByKey where dev.source == "BLE Scan" {
                        if let seen = dev.lastSeenAt, seen < staleCutoff {
                            self.devicesByKey[key]?.rssi = nil
                        }
                    }

                    self.isPollingSystem = false
                    self.emitUpdate()
                    if self.pendingForcedPoll {
                        self.pendingForcedPoll = false
                        self.pollSystemPairedDevices(force: true, minInterval: minInterval)
                    }
                }
            }
        }
    }

    private func parseSystemBluetoothJSON(_ data: Data, now: Date, staleAfter: TimeInterval) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["SPBluetoothDataType"] as? [[String: Any]],
              let controller = list.first else {
            return
        }

        func ingest(sectionKey: String, connected: Bool) {
            guard let entries = controller[sectionKey] as? [[String: Any]] else { return }
            for entry in entries {
                for (name, rawValue) in entry {
                    guard let infoDict = rawValue as? [String: Any] else { continue }
                    let address = (infoDict["device_address"] as? String)?
                        .uppercased()
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? name
                    let key = "mac:\(address)"

                    var parsedRssi: Int? = nil
                    if let r = infoDict["device_rssi"] as? Int, r < 0 && r > -120 {
                        parsedRssi = r
                    } else if let rStr = infoDict["device_rssi"] as? String,
                              let r = Int(rStr), r < 0 && r > -120 {
                        parsedRssi = r
                    }

                    var existing = devicesByKey[key] ?? BluetoothDeviceInfo(
                        key: key,
                        name: name,
                        source: "Paired",
                        connected: connected,
                        rssi: nil,
                        lastSeenAt: nil
                    )
                    existing.name = name
                    existing.connected = connected
                    if let r = parsedRssi {
                        existing.rssi = r
                        existing.lastSeenAt = now
                    } else if connected {
                        existing.lastSeenAt = now
                    } else if let seen = existing.lastSeenAt, now.timeIntervalSince(seen) > staleAfter {
                        existing.rssi = nil
                    }
                    devicesByKey[key] = existing
                }
            }
        }

        ingest(sectionKey: "device_connected", connected: true)
        ingest(sectionKey: "device_not_connected", connected: false)
    }

    private func emitUpdate() {
        let sorted = devicesByKey.values.sorted { a, b in
            if a.source != b.source {
                return a.source == "Paired"
            }
            let aLive = a.rssi != nil || a.connected
            let bLive = b.rssi != nil || b.connected
            if aLive != bLive { return aLive }
            if let ra = a.rssi, let rb = b.rssi, ra != rb { return ra > rb }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        let status = bleStatusText
        let callback = onUpdate
        DispatchQueue.main.async {
            callback?(sorted, status)
        }
    }
}
