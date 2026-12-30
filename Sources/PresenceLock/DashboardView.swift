import AppKit
import SwiftUI

/// Native SwiftUI settings and live status dashboard for PresenceLock.
struct DashboardView: View {
    @ObservedObject var controller: PresenceController
    @State private var newWifiLabel: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerCard
                modeCard
                bluetoothCard
                cameraCard
                wifiGeofenceCard
                logCard
            }
            .padding(16)
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 680, idealHeight: 760)
    }

    // MARK: - Header Status Card

    private var headerCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: controller.paused ? "pause.circle.fill" : "lock.shield.fill")
                        .font(.title2)
                        .foregroundColor(controller.paused ? .orange : .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PresenceLock")
                            .font(.headline)
                        Text(controller.overallStatusText)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(controller.paused ? "Resume" : "Pause") {
                        controller.togglePause()
                    }
                    Button("Lock Now") {
                        controller.lockNow()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Divider()

                HStack(spacing: 18) {
                    statusPill(
                        icon: "wifi",
                        title: "Network",
                        value: controller.currentWifi.displaySummary,
                        color: controller.isWifiMatched ? .green : .secondary
                    )
                    statusPill(
                        icon: "keyboard",
                        title: "HID Idle",
                        value: "\(Int(controller.hidIdleSeconds))s",
                        color: .blue
                    )
                    statusPill(
                        icon: "dot.radiowaves.left.and.right",
                        title: "Bluetooth",
                        value: controller.bluetoothIsNearby == true
                            ? "Nearby"
                            : (controller.bluetoothIsNearby == false ? "Away" : "Unset"),
                        color: controller.bluetoothIsNearby == true
                            ? .green
                            : (controller.bluetoothIsNearby == false ? .orange : .secondary)
                    )
                }
            }
            .padding(6)
        }
    }

    private func statusPill(icon: String, title: String, value: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundColor(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption2).foregroundColor(.secondary)
                Text(value).font(.caption).bold().lineLimit(1)
            }
        }
    }

    // MARK: - Trigger Mode

    private var modeCard: some View {
        GroupBox(label: Label("Trigger Strategy", systemImage: "slider.horizontal.3")) {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Mode", selection: $controller.settings.mode) {
                    ForEach(TriggerMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(controller.settings.mode.subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(6)
        }
    }

    // MARK: - Bluetooth Proximity

    private var bluetoothCard: some View {
        GroupBox(label: HStack {
            Label("Bluetooth Proximity (Zero Camera LED)", systemImage: "antenna.radiowaves.left.and.right")
            Spacer()
            Button("Refresh") { controller.refreshBluetoothNow() }
                .controlSize(.small)
        }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Status: \(controller.bluetoothSummaryText)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(controller.bleStatusText)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Select companion devices (phone / watch; multi-select supported):")
                        .font(.caption)
                        .bold()

                    if controller.bluetoothDevices.isEmpty {
                        Text("Scanning Bluetooth devices...")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ScrollView {
                            VStack(spacing: 4) {
                                ForEach(controller.bluetoothDevices) { dev in
                                    bluetoothRow(dev)
                                }
                            }
                        }
                        .frame(maxHeight: 145)
                        .padding(4)
                        .background(Color(NSColor.controlBackgroundColor))
                        .cornerRadius(6)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Away RSSI threshold: \(controller.settings.bluetoothRssiThreshold) dBm (recover at \(min(-40, controller.settings.bluetoothRssiThreshold + controller.settings.bluetoothHysteresisDb)) dBm)")
                            .font(.caption)
                        Spacer()
                        if let cur = controller.bestSelectedRssi {
                            Text("Live: \(cur) dBm")
                                .font(.caption)
                                .foregroundColor(cur >= controller.settings.bluetoothRssiThreshold ? .green : .orange)
                        }
                    }
                    Slider(
                        value: Binding(
                            get: { Double(controller.settings.bluetoothRssiThreshold) },
                            set: { controller.settings.bluetoothRssiThreshold = Int($0.rounded()) }
                        ),
                        in: -95 ... -45,
                        step: 1
                    )
                    Text("Typical desk range: -35 to -55 dBm. Open-plan office walk-away: -65 dBm recommended.")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    HStack {
                        Text("Lock after away/missing for: \(Int(controller.settings.bluetoothAwaySeconds))s")
                            .font(.caption)
                        Spacer()
                    }
                    Slider(value: $controller.settings.bluetoothAwaySeconds, in: 3 ... 120, step: 1)

                    HStack {
                        Text("Require keyboard/mouse idle for at least: \(Int(controller.settings.bluetoothMinHidIdleSeconds))s")
                            .font(.caption)
                        Spacer()
                    }
                    Slider(value: $controller.settings.bluetoothMinHidIdleSeconds, in: 0 ... 30, step: 1)
                }
            }
            .padding(6)
        }
        .opacity(controller.settings.mode == .cameraOnly ? 0.5 : 1.0)
    }

    private func bluetoothRow(_ dev: BluetoothDeviceInfo) -> some View {
        let selected = controller.settings.selectedBluetoothKeys.contains(dev.key)
        return HStack(spacing: 8) {
            Image(systemName: selected ? "checkmark.square.fill" : "square")
                .foregroundColor(selected ? .accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(dev.name).font(.caption).bold()
                Text(dev.source).font(.caption2).foregroundColor(.secondary)
            }
            Spacer()
            if let rssi = dev.rssi {
                let near = rssi >= controller.settings.bluetoothRssiThreshold
                Text("\(rssi) dBm")
                    .font(.system(.caption, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((near ? Color.green : Color.orange).opacity(0.18))
                    .foregroundColor(near ? .green : .orange)
                    .cornerRadius(4)
            } else if dev.connected {
                Text("Connected")
                    .font(.caption2)
                    .foregroundColor(.green)
            } else {
                Text("No signal")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            controller.toggleBluetoothSelection(dev.key)
        }
    }

    // MARK: - Camera Presence Fallback

    private var cameraCard: some View {
        GroupBox(label: HStack {
            Label("Built-in Camera Fallback (On-Device Apple Vision)", systemImage: "camera")
            Spacer()
            Button("Test Once") { controller.testCameraNow() }
                .controlSize(.small)
        }) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Status: \(controller.cameraStatusText)")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text("Lock after nobody detected for: \(Int(controller.settings.cameraAbsentSeconds))s")
                    .font(.caption)
                Slider(value: $controller.settings.cameraAbsentSeconds, in: 20 ... 300, step: 5)

                Text("Wait for HID inactivity before opening camera: \(Int(controller.settings.idleBeforeCameraSeconds))s")
                    .font(.caption)
                Slider(value: $controller.settings.idleBeforeCameraSeconds, in: 10 ... 120, step: 5)

                HStack {
                    Text("Check interval: \(Int(controller.settings.cameraCheckIntervalSeconds))s (require \(controller.settings.cameraRequiredEmptyChecks) empty checks)")
                        .font(.caption)
                    Spacer()
                    Stepper("", value: $controller.settings.cameraRequiredEmptyChecks, in: 1 ... 5)
                        .labelsHidden()
                        .controlSize(.small)
                }
                Slider(value: $controller.settings.cameraCheckIntervalSeconds, in: 5 ... 30, step: 5)

                Text("Frames are processed strictly in memory via Apple Vision and never saved or uploaded.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(6)
        }
        .opacity(controller.settings.mode == .bluetoothOnly ? 0.5 : 1.0)
    }

    // MARK: - Wi-Fi Geofencing & General Options

    private var wifiGeofenceCard: some View {
        GroupBox(label: Label("Wi-Fi Geofence & Display Options", systemImage: "wifi.circle")) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Two-stage Bluetooth blackout: black out displays first (auto-restore on Bluetooth return), hard lock later", isOn: $controller.settings.softBlackoutBeforeLock)
                    .disabled(controller.settings.mode == .cameraOnly)
                if controller.settings.softBlackoutBeforeLock && controller.settings.mode != .cameraOnly {
                    HStack {
                        Text("Upgrade soft blackout to native hard lock after: \(Int(controller.settings.softBlackoutMinutes)) min")
                            .font(.caption)
                        Spacer()
                    }
                    Slider(value: $controller.settings.softBlackoutMinutes, in: 1 ... 120, step: 1)
                    Text("Applies to Bluetooth-away triggers (phone-on-desk camera fallback always hard-locks directly). Any keyboard/mouse input while away immediately raises the native macOS Lock Screen before restoring brightness.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Divider()

                Toggle("Force displays to sleep on lock (bypasses NoDisplaySleepAssertion)", isOn: $controller.settings.sleepDisplayOnLock)
                Toggle("Wake display when returning nearby (no password stored; ready for Touch ID)", isOn: $controller.settings.wakeDisplayOnApproach)

                Divider()

                Toggle("Only enforce on saved office Wi-Fi networks", isOn: $controller.settings.restrictToSavedWifi)

                HStack(spacing: 8) {
                    TextField("Profile label (e.g. Office Wi-Fi)", text: $newWifiLabel)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    Button("Add Current Wi-Fi") {
                        controller.saveCurrentWifiProfile(customLabel: newWifiLabel)
                        newWifiLabel = ""
                    }
                    .controlSize(.small)
                    .disabled(!controller.currentWifi.isWifiActive)
                }

                if controller.settings.savedWifiProfiles.isEmpty {
                    Text("No saved Wi-Fi profiles yet. Click \"Add Current Wi-Fi\" while connected to your office network (fingerprints DHCP DNS/router & 802.1X even when macOS redacts SSID).")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                } else {
                    VStack(spacing: 4) {
                        ForEach(controller.settings.savedWifiProfiles) { profile in
                            HStack {
                                Image(systemName: controller.currentWifi.matches(profile) ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(controller.currentWifi.matches(profile) ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(profile.label).font(.caption).bold()
                                    Text(profile.summaryDescription)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    controller.removeWifiProfile(id: profile.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Recent Logs

    private var logCard: some View {
        GroupBox(label: HStack {
            Label("Recent Activity Log", systemImage: "text.alignleft")
            Spacer()
            Text(Logger.shared.logFilePath)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }) {
            VStack(alignment: .leading, spacing: 2) {
                if controller.recentLogs.isEmpty {
                    Text("No events recorded yet.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(controller.recentLogs.suffix(6).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}
