import AppKit
import SwiftUI

private enum DashboardTab: String, CaseIterable, Identifiable {
    case overview
    case sensors
    case network
    case protection
    case activity

    var id: String { rawValue }

    func title(for lang: AppLanguage) -> String {
        switch self {
        case .overview: return lang.text("Overview", "概览")
        case .sensors: return lang.text("Sensors", "蓝牙与镜头")
        case .network: return lang.text("Network", "网络规则")
        case .protection: return lang.text("Protection", "防窥保护")
        case .activity: return lang.text("Activity", "运行日志")
        }
    }

    var icon: String {
        switch self {
        case .overview: return "shield.lefthalf.filled"
        case .sensors: return "antenna.radiowaves.left.and.right"
        case .network: return "wifi"
        case .protection: return "moon.stars.fill"
        case .activity: return "terminal.fill"
        }
    }

    var tint: Color {
        switch self {
        case .overview: return .green
        case .sensors: return .blue
        case .network: return .teal
        case .protection: return .indigo
        case .activity: return .gray
        }
    }
}

private struct SidebarVisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Native SwiftUI settings and live status dashboard for PresenceLock.
struct DashboardView: View {
    @ObservedObject var controller: PresenceController
    @State private var selectedTab: DashboardTab = .overview
    @State private var newWifiLabel: String = ""
    @State private var wifiSearchText: String = ""
    @State private var showBtAdvanced: Bool = false
    @State private var showCamAdvanced: Bool = false
    @State private var copiedLogs: Bool = false

    private var lang: AppLanguage { controller.settings.language }

    private func t(_ en: String, _ zh: String) -> String {
        lang.text(en, zh)
    }

    private var accentStatusColor: Color {
        if controller.paused { return .orange }
        if controller.isSoftBlackout { return .indigo }
        if !controller.isWifiAllowed { return .secondary }
        return .green
    }

    private var shortStatusLabel: String {
        if controller.paused { return t("Paused", "已暂停") }
        if controller.isSoftBlackout { return t("Soft Blackout", "软黑屏中") }
        if !controller.isWifiAllowed { return t("Network Standby", "网络规则待机") }
        return t("Protecting", "实时守护中")
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 186)
                .background(SidebarVisualEffect())

            Divider()

            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch selectedTab {
                        case .overview:
                            overviewPage
                        case .sensors:
                            sensorsPage
                        case .network:
                            networkPage
                        case .protection:
                            protectionPage
                        case .activity:
                            activityPage
                        }
                    }
                    .padding(22)
                    .padding(.bottom, selectedTab == .overview ? 28 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if selectedTab == .overview {
                    languageTogglePill
                        .padding(.trailing, 14)
                        .padding(.bottom, 14)
                }
            }
            .background(Color(NSColor.windowBackgroundColor))
        }
        .frame(minWidth: 700, idealWidth: 740, minHeight: 500, idealHeight: 540)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [accentStatusColor.opacity(0.9), accentStatusColor.opacity(0.6)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 34, height: 34)
                    Image(systemName: controller.paused ? "pause.fill" : "lock.shield.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("PresenceLock")
                        .font(.system(size: 13.5, weight: .semibold))
                    HStack(spacing: 5) {
                        Circle()
                            .fill(accentStatusColor)
                            .frame(width: 6, height: 6)
                        Text(shortStatusLabel)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 18)

            VStack(spacing: 4) {
                ForEach(DashboardTab.allCases) { tab in
                    sidebarItem(tab)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            VStack(spacing: 8) {
                Divider()
                    .opacity(0.5)
                    .padding(.bottom, 4)

                Button {
                    controller.togglePause()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: controller.paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 11))
                        Text(controller.paused ? t("Resume", "恢复监控") : t("Pause", "暂停监控"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button {
                    controller.lockNow()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11))
                        Text(t("Lock Now", "立即锁屏"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
    }

    private var languageTogglePill: some View {
        HStack(spacing: 4) {
            Image(systemName: "globe")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.leading, 7)

            HStack(spacing: 1) {
                ForEach(AppLanguage.allCases) { option in
                    let isSelected = (lang == option)
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            controller.settings.language = option
                        }
                    } label: {
                        Text(option.shortLabel)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                            .foregroundColor(isSelected ? .primary : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.primary.opacity(0.14) : Color.clear)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
        }
        .background(
            Capsule()
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.55))
        )
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .help(t("Switch interface language (English / 简体中文)", "切换界面语言（English / 简体中文）"))
    }

    private func sidebarItem(_ tab: DashboardTab) -> some View {
        let active = (selectedTab == tab)
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedTab = tab
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? tab.tint : tab.tint.opacity(0.18))
                        .frame(width: 24, height: 24)
                    Image(systemName: tab.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(active ? .white : tab.tint)
                }
                Text(tab.title(for: lang))
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                    .foregroundColor(active ? .primary : .secondary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Color.primary.opacity(0.09) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Reusable Card Primitives

    private func sectionCard<Content: View, Trailing: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                trailing()
            }
            .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(NSColor.controlBackgroundColor).opacity(0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private func switchRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(disabled ? .secondary : .primary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .opacity(disabled ? 0.55 : 1.0)
    }

    private func sliderRow(
        title: String,
        valueBadge: String,
        badgeColor: Color = .accentColor,
        hint: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
                Text(valueBadge)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(badgeColor.opacity(0.14))
                    .foregroundColor(badgeColor)
                    .clipShape(Capsule())
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
            if let hint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var rowDivider: some View {
        Divider()
            .opacity(0.45)
            .padding(.leading, 14)
    }

    // MARK: - Tab 1: Overview

    private var overviewPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(accentStatusColor.opacity(0.16))
                        .frame(width: 46, height: 46)
                    Image(systemName: controller.paused ? "pause.circle.fill" : (controller.isSoftBlackout ? "moon.fill" : "checkmark.shield.fill"))
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(accentStatusColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(localizedOverallStatus)
                        .font(.system(size: 15, weight: .semibold))
                    Text(overviewSubline)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accentStatusColor.opacity(0.14), Color(NSColor.controlBackgroundColor).opacity(0.75)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(accentStatusColor.opacity(0.24), lineWidth: 1)
            )

            HStack(spacing: 10) {
                metricTile(
                    icon: "dot.radiowaves.left.and.right",
                    label: t("Bluetooth", "蓝牙近场"),
                    value: controller.bluetoothIsNearby == true
                        ? (controller.bestSelectedRssi.map { "\($0) dBm" } ?? t("Nearby", "在附近"))
                        : (controller.bluetoothIsNearby == false ? t("Away", "已远离") : t("Unset", "未选设备")),
                    caption: controller.bluetoothIsNearby == true
                        ? t("Within desk range", "在工位范围内")
                        : (controller.bluetoothIsNearby == false ? t("Signal attenuated", "信号衰减 / 离席") : t("Select in Sensors", "点击勾选随身设备")),
                    tint: controller.bluetoothIsNearby == true ? .green : (controller.bluetoothIsNearby == false ? .orange : .secondary),
                    action: { withAnimation(.easeInOut(duration: 0.14)) { selectedTab = .sensors } }
                )

                metricTile(
                    icon: "keyboard",
                    label: t("HID Input", "键鼠状态"),
                    value: controller.hidIdleSeconds < 2
                        ? t("Active", "活跃")
                        : t("Idle \(Int(controller.hidIdleSeconds))s", "空闲 \(Int(controller.hidIdleSeconds))s"),
                    caption: controller.hidIdleSeconds < 2
                        ? t("Active veto engaged", "活跃期间绝不锁屏")
                        : t("Threshold \(Int(controller.settings.bluetoothMinHidIdleSeconds))s", "停手满 \(Int(controller.settings.bluetoothMinHidIdleSeconds))s 放行"),
                    tint: .blue,
                    action: nil
                )

                metricTile(
                    icon: "wifi",
                    label: t("Network", "网络范围"),
                    value: controller.wifiDisplayName,
                    caption: localizedWifiRuleReason,
                    tint: controller.isWifiAllowed ? .green : .orange,
                    action: { withAnimation(.easeInOut(duration: 0.14)) { selectedTab = .network } }
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(t("Trigger Strategy", "触发策略"))
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 2)

                let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(TriggerMode.allCases) { mode in
                        modeTile(mode)
                    }
                }
            }
        }
    }

    private var localizedOverallStatus: String {
        if controller.paused { return t("Monitoring Paused", "监控已暂停") }
        if controller.isSoftBlackout {
            return t("Soft Blackout Active", "软黑屏保护中")
        }
        if !controller.isWifiAllowed { return localizedWifiRuleReason }
        if controller.isScreenLocked { return t("Screen Locked", "屏幕已锁定") }
        if controller.hidIdleSeconds < 2 {
            return controller.bluetoothIsNearby == true
                ? t("Active · Bluetooth Nearby", "使用中 · 蓝牙在附近")
                : t("Active (Keyboard / Mouse)", "使用中（键鼠活跃）")
        }
        return controller.overallStatusText
    }

    private var localizedWifiRuleReason: String {
        if !controller.currentWifi.isWifiActive {
            return controller.isWifiAllowed
                ? t("Offline protection active", "离线保护中")
                : t("Standby (Wi-Fi disconnected)", "未连接 Wi-Fi，自动待机")
        }
        switch controller.settings.wifiPolicy {
        case .allNetworks:
            return t("Active on all networks", "所有网络模式 · 已生效")
        case .allowSelected:
            if controller.settings.savedWifiProfiles.isEmpty {
                return t("Select a Wi-Fi network", "请先勾选生效 Wi-Fi")
            }
            return controller.isWifiAllowed
                ? t("Matched allowlisted Wi-Fi", "已命中生效 Wi-Fi")
                : t("Outside allowlisted Wi-Fi", "不在生效 Wi-Fi 列表，已待机")
        case .excludeSelected:
            return controller.isWifiAllowed
                ? t("Protected (not excluded)", "非排除网络 · 已生效")
                : t("Trusted Wi-Fi excluded", "命中安全 Wi-Fi，自动待机")
        }
    }

    private var overviewSubline: String {
        let blackoutNote = controller.settings.softBlackoutBeforeLock
            ? t("Soft blackout (\(Int(controller.settings.softBlackoutMinutes))m before hard lock)", "软黑屏 \(Int(controller.settings.softBlackoutMinutes)) 分钟后转真锁屏")
            : t("Direct native lock on departure", "离席直接系统真锁屏")
        let lidNote = controller.settings.blackoutOnLidClose
            ? t(" · Lid-close blackout", " · 合盖自动黑屏")
            : ""
        return "\(controller.settings.mode.title(for: lang)) · \(blackoutNote)\(lidNote)"
    }

    private func metricTile(
        icon: String,
        label: String,
        value: String,
        caption: String,
        tint: Color,
        action: (() -> Void)? = nil
    ) -> some View {
        let card = VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(tint)
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.secondary.opacity(0.5))
                }
            }
            Text(value)
                .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                .foregroundColor(.primary)
                .lineLimit(1)
            Text(caption)
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())

        return Group {
            if let action {
                Button(action: action) { card }
                    .buttonStyle(.plain)
            } else {
                card
            }
        }
    }

    private func modeIcon(_ mode: TriggerMode) -> String {
        switch mode {
        case .smartHybrid: return "sparkles"
        case .bluetoothOnly: return "antenna.radiowaves.left.and.right"
        case .cameraOnly: return "camera.viewfinder"
        case .bothRequired: return "checkmark.seal.fill"
        }
    }

    private func modeTile(_ mode: TriggerMode) -> some View {
        let selected = (controller.settings.mode == mode)
        return Button {
            controller.settings.mode = mode
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: modeIcon(mode))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(selected ? .accentColor : .secondary)
                    Text(mode.title(for: lang))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                    if mode == .smartHybrid {
                        Text(t("Best", "推荐"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor.opacity(0.16))
                            .foregroundColor(.accentColor)
                            .clipShape(Capsule())
                    }
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundColor(selected ? .accentColor : .secondary.opacity(0.4))
                }
                Text(mode.subtitle(for: lang))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.10) : Color(NSColor.controlBackgroundColor).opacity(0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08), lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Sensors

    private var sensorsPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionCard(
                title: t("Companion Bluetooth Devices", "随身蓝牙设备"),
                subtitle: "\(controller.bluetoothSummaryText) · \(controller.bleStatusText)",
                trailing: {
                    Button {
                        controller.refreshBluetoothNow()
                    } label: {
                        Label(t("Refresh", "刷新"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                }
            ) {
                if controller.bluetoothDevices.isEmpty {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(t("Scanning Bluetooth devices...", "正在扫描附近蓝牙设备..."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .padding(14)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(controller.bluetoothDevices.enumerated()), id: \.element.id) { idx, dev in
                            if idx > 0 { rowDivider }
                            bluetoothRow(dev)
                        }
                    }
                }
            }
            .opacity(controller.settings.mode == .cameraOnly ? 0.5 : 1.0)

            sectionCard(
                title: t("Bluetooth Sensitivity", "蓝牙离席灵敏度"),
                trailing: {
                    if let cur = controller.bestSelectedRssi {
                        let near = cur >= controller.settings.bluetoothRssiThreshold
                        Text(t("Live \(cur) dBm", "当前 \(cur) dBm"))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background((near ? Color.green : Color.orange).opacity(0.15))
                            .foregroundColor(near ? .green : .orange)
                            .clipShape(Capsule())
                    }
                }
            ) {
                sliderRow(
                    title: t("Away RSSI Threshold", "远离信号阈值"),
                    valueBadge: "\(controller.settings.bluetoothRssiThreshold) dBm",
                    hint: t(
                        "Typical desk: -35 to -55 dBm · Recover at \(min(-40, controller.settings.bluetoothRssiThreshold + controller.settings.bluetoothHysteresisDb)) dBm",
                        "数值越接近 0 越灵敏（桌边约 -35~-55 dBm，恢复阈值 \(min(-40, controller.settings.bluetoothRssiThreshold + controller.settings.bluetoothHysteresisDb)) dBm）"
                    ),
                    value: Binding(
                        get: { Double(controller.settings.bluetoothRssiThreshold) },
                        set: { controller.settings.bluetoothRssiThreshold = Int($0.rounded()) }
                    ),
                    range: -95 ... -45,
                    step: 1
                )

                rowDivider

                DisclosureGroup(isExpanded: $showBtAdvanced) {
                    VStack(spacing: 0) {
                        rowDivider
                        sliderRow(
                            title: t("Deep-away Duration", "远距兜底持续时长"),
                            valueBadge: "\(Int(controller.settings.bluetoothAwaySeconds))s",
                            value: $controller.settings.bluetoothAwaySeconds,
                            range: 3 ... 120,
                            step: 1
                        )
                        rowDivider
                        sliderRow(
                            title: t("Minimum HID Idle", "键鼠最少空闲门槛"),
                            valueBadge: "\(Int(controller.settings.bluetoothMinHidIdleSeconds))s",
                            hint: t(
                                "Prevents false triggers while actively typing or using the mouse",
                                "设为 0 表示关闭蓝牙或离开时无视键鼠立即触发"
                            ),
                            value: $controller.settings.bluetoothMinHidIdleSeconds,
                            range: 0 ... 30,
                            step: 1
                        )
                    }
                } label: {
                    Text(t("Advanced Bluetooth Timing", "高级蓝牙参数（持续时长 / 键鼠门槛）"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .opacity(controller.settings.mode == .cameraOnly ? 0.5 : 1.0)

            sectionCard(
                title: t("Built-in Camera Fallback", "内置摄像头兜底"),
                subtitle: controller.cameraStatusText,
                trailing: {
                    Button {
                        controller.testCameraNow()
                    } label: {
                        Label(t("Test Once", "测试一次"), systemImage: "camera")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                }
            ) {
                sliderRow(
                    title: t("Lock After Unattended", "持续无人锁屏时长"),
                    valueBadge: "\(Int(controller.settings.cameraAbsentSeconds))s",
                    hint: t(
                        "On-device Apple Vision in memory only; distant background people are filtered out",
                        "仅使用内置镜头且全程内存本地识别，自动过滤后排远景同事"
                    ),
                    value: $controller.settings.cameraAbsentSeconds,
                    range: 20 ... 300,
                    step: 5
                )

                rowDivider

                DisclosureGroup(isExpanded: $showCamAdvanced) {
                    VStack(spacing: 0) {
                        rowDivider
                        sliderRow(
                            title: t("HID Idle Before First Check", "键鼠空闲多久才首检"),
                            valueBadge: "\(Int(controller.settings.idleBeforeCameraSeconds))s",
                            value: $controller.settings.idleBeforeCameraSeconds,
                            range: 10 ... 120,
                            step: 5
                        )
                        rowDivider
                        sliderRow(
                            title: t("Check Interval", "复核间隔"),
                            valueBadge: "\(Int(controller.settings.cameraCheckIntervalSeconds))s",
                            value: $controller.settings.cameraCheckIntervalSeconds,
                            range: 5 ... 30,
                            step: 5
                        )
                        rowDivider
                        HStack {
                            Text(t("Required Empty Checks", "连续无人确认次数"))
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                            Text("\(controller.settings.cameraRequiredEmptyChecks)x")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14))
                                .foregroundColor(.accentColor)
                                .clipShape(Capsule())
                            Stepper("", value: $controller.settings.cameraRequiredEmptyChecks, in: 1 ... 5)
                                .labelsHidden()
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                } label: {
                    Text(t("Advanced Camera Timing", "高级摄像头参数（首检延迟 / 复核次数）"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .opacity(controller.settings.mode == .bluetoothOnly ? 0.5 : 1.0)
        }
    }

    private func deviceSymbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("watch") { return "applewatch" }
        if lower.contains("buds") || lower.contains("airpods") || lower.contains("head") || lower.contains("pods") {
            return "headphones"
        }
        if lower.contains("mac") || lower.contains("book") { return "laptopcomputer" }
        if lower.contains("ipad") { return "ipad" }
        return "iphone"
    }

    private func bluetoothRow(_ dev: BluetoothDeviceInfo) -> some View {
        let selected = controller.settings.selectedBluetoothKeys.contains(dev.key)
        return HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                    .frame(width: 30, height: 30)
                Image(systemName: deviceSymbol(for: dev.name))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(selected ? .accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(dev.name)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(dev.source == "Paired" ? t("Paired", "已配对") : t("BLE Scan", "BLE 扫描"))
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            Spacer()

            if let rssi = dev.rssi {
                let near = rssi >= controller.settings.bluetoothRssiThreshold
                Text("\(rssi) dBm")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((near ? Color.green : Color.orange).opacity(0.15))
                    .foregroundColor(near ? .green : .orange)
                    .clipShape(Capsule())
            } else if dev.connected {
                Text(t("Connected", "已连接"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.green)
            } else {
                Text(t("No signal", "无信号"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16))
                .foregroundColor(selected ? .accentColor : .secondary.opacity(0.35))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(selected ? Color.accentColor.opacity(0.05) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            controller.toggleBluetoothSelection(dev.key)
        }
    }

    // MARK: - Tab 3: Network Rules & Standby Conditions

    private var filteredHistoricalWifis: [String] {
        let q = wifiSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = q.isEmpty
            ? controller.preferredWifiNetworks
            : controller.preferredWifiNetworks.filter { $0.localizedCaseInsensitiveContains(q) }
        return base.sorted { a, b in
            let sa = controller.isHistoricalWifiSelected(a)
            let sb = controller.isHistoricalWifiSelected(b)
            if sa != sb { return sa }
            return false
        }
    }

    private var networkPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionCard(
                title: t("Wi-Fi Geofencing Policy", "Wi-Fi 生效策略"),
                subtitle: "\(t("Active", "当前网络")): \(controller.wifiDisplayName) · \(localizedWifiRuleReason)",
                trailing: {
                    Button {
                        controller.refreshWifi(force: true)
                        controller.refreshPreferredWifiNetworks()
                    } label: {
                        Label(t("Refresh", "刷新"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(t("Policy", "策略"), selection: $controller.settings.wifiPolicy) {
                        ForEach(WifiPolicyMode.allCases) { p in
                            Text(p.title(for: lang)).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Text(controller.settings.wifiPolicy.subtitle(for: lang))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Image(systemName: controller.locationAuthorized ? "checkmark.circle.fill" : "info.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(controller.locationAuthorized ? .green : .orange)
                        if controller.locationAuthorized {
                            Text(
                                t(
                                    "Exact SSID reading authorized (current: \(controller.currentWifi.ssid ?? "disconnected")). Any historical Wi-Fi selected below matches by name.",
                                    "已授权读取精确 Wi-Fi 名称（当前 SSID：\(controller.currentWifi.ssid ?? "未连接")），勾选任意历史 Wi-Fi 均可直接按名称生效。"
                                )
                            )
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        } else {
                            Text(
                                t(
                                    "macOS redacts SSID by default: fingerprinted networks match without Location Services, or grant optional Location access to match any historical SSID.",
                                    "macOS 默认隐藏当前 SSID：已录入指纹的网络可直接匹配；若想按名称匹配任意历史 Wi-Fi，可开启定位授权。"
                                )
                            )
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            Spacer(minLength: 6)
                            Button(t("Enable SSID Access", "授权读取名称")) {
                                controller.requestLocationForWifiSSID()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(9)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill((controller.locationAuthorized ? Color.green : Color.orange).opacity(0.09))
                    )
                }
                .padding(14)
            }

            if controller.settings.wifiPolicy != .allNetworks {
                sectionCard(
                    title: controller.settings.wifiPolicy == .allowSelected
                        ? t("Allowlisted Wi-Fi Networks (\(controller.settings.savedWifiProfiles.count))", "已选生效 Wi-Fi（\(controller.settings.savedWifiProfiles.count)）")
                        : t("Excluded Safe Wi-Fi Networks (\(controller.settings.savedWifiProfiles.count))", "已选排除的安全 Wi-Fi（\(controller.settings.savedWifiProfiles.count)）"),
                    subtitle: t(
                        "Save the current network's DHCP/router/802.1X fingerprint for zero-permission matching",
                        "连上目标网络时点「录入当前指纹」，无需定位权限也能精准识别"
                    )
                ) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            TextField(t("Label current Wi-Fi (optional, e.g. Office Wi-Fi)", "给当前网络命名（可选，如 公司WiFi / 家里）"), text: $newWifiLabel)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                            Button {
                                controller.saveCurrentWifiProfile(customLabel: newWifiLabel)
                                newWifiLabel = ""
                            } label: {
                                Label(t("Bind Current", "录入当前指纹"), systemImage: "plus.circle.fill")
                                    .font(.system(size: 11.5))
                            }
                            .controlSize(.small)
                            .disabled(!controller.currentWifi.isWifiActive)
                        }
                        .padding(12)

                        if controller.settings.savedWifiProfiles.isEmpty {
                            rowDivider
                            Text(
                                t(
                                    "No Wi-Fi networks selected yet. Bind the current network above or search your historical Wi-Fi list below.",
                                    "尚未添加任何 Wi-Fi，可在上方录入当前网络，或在下方历史 Wi-Fi 中搜索勾选。"
                                )
                            )
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .padding(14)
                        } else {
                            ForEach(controller.settings.savedWifiProfiles) { profile in
                                rowDivider
                                let isHit = controller.currentWifi.matches(profile)
                                HStack(spacing: 10) {
                                    Image(systemName: isHit ? "wifi" : "wifi.circle")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundColor(isHit ? .green : .secondary)
                                        .frame(width: 22)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(profile.label)
                                                .font(.system(size: 12.5, weight: .semibold))
                                            if isHit {
                                                Text(t("Active Match", "当前命中"))
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1.5)
                                                    .background(Color.green.opacity(0.16))
                                                    .foregroundColor(.green)
                                                    .clipShape(Capsule())
                                            } else if !profile.hasFingerprint && !controller.locationAuthorized {
                                                Text(t("Needs SSID/Fingerprint", "待绑定指纹/授权"))
                                                    .font(.system(size: 9.5, weight: .medium))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1.5)
                                                    .background(Color.orange.opacity(0.15))
                                                    .foregroundColor(.orange)
                                                    .clipShape(Capsule())
                                            }
                                        }
                                        Text(profile.summaryDescription)
                                            .font(.system(size: 10.5))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Button {
                                        controller.removeWifiProfile(id: profile.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11.5))
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                            }
                        }
                    }
                }

                sectionCard(
                    title: t("Search Historical Wi-Fi Networks", "从历史 Wi-Fi 中搜索勾选"),
                    subtitle: t(
                        "Discovered \(controller.preferredWifiNetworks.count) saved networks from macOS Wi-Fi history",
                        "已自动读取本机保存的 \(controller.preferredWifiNetworks.count) 个历史网络"
                    )
                ) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            TextField(t("Search historical Wi-Fi SSIDs...", "搜索历史 Wi-Fi 名称（如公司名、家里、热点）..."), text: $wifiSearchText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                            if !wifiSearchText.isEmpty {
                                Button {
                                    wifiSearchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)

                        rowDivider

                        if filteredHistoricalWifis.isEmpty {
                            Text(
                                controller.preferredWifiNetworks.isEmpty
                                    ? t("Loading preferred Wi-Fi networks...", "正在读取历史 Wi-Fi 列表...")
                                    : t("No networks matching \"\(wifiSearchText)\"", "未找到匹配「\(wifiSearchText)」的历史 Wi-Fi")
                            )
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .padding(14)
                        } else {
                            ScrollView {
                                VStack(spacing: 0) {
                                    ForEach(Array(filteredHistoricalWifis.enumerated()), id: \.element) { idx, ssid in
                                        if idx > 0 { rowDivider }
                                        let selected = controller.isHistoricalWifiSelected(ssid)
                                        let isLive = controller.currentWifi.ssid?.caseInsensitiveCompare(ssid) == .orderedSame
                                        HStack(spacing: 10) {
                                            Image(systemName: "wifi")
                                                .font(.system(size: 12))
                                                .foregroundColor(selected ? .accentColor : .secondary)
                                            Text(ssid)
                                                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                                .lineLimit(1)
                                            if isLive {
                                                Text(t("Connected", "当前连接"))
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1.5)
                                                    .background(Color.green.opacity(0.15))
                                                    .foregroundColor(.green)
                                                    .clipShape(Capsule())
                                            }
                                            Spacer()
                                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 15))
                                                .foregroundColor(selected ? .accentColor : .secondary.opacity(0.35))
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(selected ? Color.accentColor.opacity(0.05) : Color.clear)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            controller.toggleHistoricalWifi(ssid)
                                        }
                                    }
                                }
                            }
                            .frame(maxHeight: 190)
                        }
                    }
                }
            }

            sectionCard(title: t("When PresenceLock Stands By (No Lock / No Blackout)", "哪些情况自动待机（不会黑屏 / 不会锁屏）")) {
                if controller.settings.wifiPolicy != .allowSelected {
                    switchRow(
                        title: t("Stand by when Wi-Fi is disconnected", "未连接 Wi-Fi（断网 / 飞行模式）时自动待机"),
                        subtitle: t(
                            "Disable to keep Bluetooth + camera protection active even when offline",
                            "关闭后即使断网离开工位，也会继续按蓝牙与摄像头规则自动保护"
                        ),
                        isOn: $controller.settings.pauseWhenNoWifi
                    )
                    rowDivider
                }
                standbyConditionRow(
                    icon: "wifi.slash",
                    title: controller.settings.wifiPolicy == .allowSelected
                        ? t("Outside allowlisted Wi-Fi or offline", "连接到非白名单 Wi-Fi 或断网")
                        : (controller.settings.wifiPolicy == .excludeSelected
                            ? t("Connected to an excluded safe Wi-Fi", "连接到已排除的安全 Wi-Fi")
                            : t("Controlled by offline switch above", "按上方断网开关控制")),
                    detail: t(
                        "Drops to low-power 30s standby with zero camera checks and zero lock triggers.",
                        "自动进入低功耗待机（30s 轮询），完全不亮摄像头绿灯，也不触发黑屏/锁屏。"
                    )
                )
                rowDivider
                standbyConditionRow(
                    icon: "keyboard",
                    title: t("Keyboard, mouse, or trackpad active", "正在打字或操作鼠标 / 触控板"),
                    detail: t(
                        "HID activity always vetoes lock/blackout while idle is under \(Int(controller.settings.bluetoothMinHidIdleSeconds))s.",
                        "键鼠活跃拥有一票否决权（空闲不足 \(Int(controller.settings.bluetoothMinHidIdleSeconds))s 绝不黑屏或锁屏）。"
                    )
                )
                rowDivider
                standbyConditionRow(
                    icon: "video.fill",
                    title: t("Video call or camera in use by another app", "正在视频会议或其他应用占用摄像头"),
                    detail: t(
                        "Detected via CoreMediaIO so calls are never interrupted.",
                        "通过 CoreMediaIO 自动识别会议状态，会议中绝不打断或误锁。"
                    )
                )
                rowDivider
                standbyConditionRow(
                    icon: "pause.circle",
                    title: t("Manually paused from menu bar or sidebar", "手动点击「暂停监控」"),
                    detail: t(
                        "No display blackout or screen lock runs until resumed.",
                        "随时可在菜单栏或左下角暂停，恢复前不会执行任何黑屏或锁屏。"
                    )
                )
            }
        }
    }

    private func standbyConditionRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundColor(.teal)
                .frame(width: 20, height: 20)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: - Tab 4: Protection & Preferences

    private var protectionPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionCard(title: t("Soft Blackout & Lid Protection", "两段式软黑屏与合盖防窥")) {
                switchRow(
                    title: t("Two-Stage Bluetooth Soft Blackout", "两段式蓝牙软黑屏"),
                    subtitle: t(
                        "Black out displays first and restore seamlessly on return; any input while away immediately locks macOS",
                        "离席先将所有屏幕拉黑，带手机回来自动亮回；期间若有人碰键鼠立即拉起系统真锁屏"
                    ),
                    isOn: $controller.settings.softBlackoutBeforeLock,
                    disabled: controller.settings.mode == .cameraOnly
                )

                if controller.settings.softBlackoutBeforeLock && controller.settings.mode != .cameraOnly {
                    rowDivider
                    sliderRow(
                        title: t("Upgrade to Hard Lock After", "软黑屏超时转真锁屏"),
                        valueBadge: t("\(Int(controller.settings.softBlackoutMinutes)) min", "\(Int(controller.settings.softBlackoutMinutes)) 分钟"),
                        badgeColor: .indigo,
                        value: $controller.settings.softBlackoutMinutes,
                        range: 1 ... 120,
                        step: 1
                    )
                }

                rowDivider

                switchRow(
                    title: t("Black Out When Laptop Lid Closes", "合上笔记本盖子立即软黑屏"),
                    subtitle: t(
                        "Protects external monitors in clamshell mode; auto-restores when you reopen the lid nearby",
                        "防止外接显示器在合盖后继续常亮；重新开盖且本人在场时自动恢复"
                    ),
                    isOn: $controller.settings.blackoutOnLidClose
                )
            }

            sectionCard(title: t("Display Behavior", "显示与唤醒")) {
                switchRow(
                    title: t("Force Display Sleep on Lock", "真锁屏时强制息屏"),
                    subtitle: t(
                        "Bypasses NoDisplaySleepAssertion held by background tools",
                        "绕过 Antigravity 等应用的防息屏锁（NoDisplaySleepAssertion）"
                    ),
                    isOn: $controller.settings.sleepDisplayOnLock
                )
                rowDivider
                switchRow(
                    title: t("Wake Lock Screen on Approach", "靠近自动唤醒锁屏"),
                    subtitle: t(
                        "Lights up the lock screen for Touch ID when your device returns (no password stored)",
                        "真锁屏后携带手机走近自动亮起锁屏界面，方便直接按 Touch ID"
                    ),
                    isOn: $controller.settings.wakeDisplayOnApproach
                )
            }
        }
    }

    // MARK: - Tab 5: Activity Log

    private var activityPage: some View {
        sectionCard(
            title: t("Recent Activity", "实时运行日志"),
            subtitle: Logger.shared.logFilePath,
            trailing: {
                HStack(spacing: 6) {
                    Button {
                        let text = controller.recentLogs.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copiedLogs = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedLogs = false
                        }
                    } label: {
                        Label(
                            copiedLogs ? t("Copied", "已复制") : t("Copy", "复制"),
                            systemImage: copiedLogs ? "checkmark" : "doc.on.doc"
                        )
                        .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                    .disabled(controller.recentLogs.isEmpty)

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Logger.shared.logFilePath)])
                    } label: {
                        Label(t("Reveal", "定位文件"), systemImage: "folder")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                }
            }
        ) {
            if controller.recentLogs.isEmpty {
                Text(t("No events recorded yet.", "暂无运行日志"))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .padding(16)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(controller.recentLogs.reversed().enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(logLineColor(line))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        }
    }

    private func logLineColor(_ line: String) -> Color {
        if line.contains("[BLACKOUT]") { return .indigo }
        if line.contains("[LID]") { return .cyan }
        if line.contains("[BT+CAMERA]") { return .purple }
        if line.contains("[ACTION]") { return .orange }
        return .secondary
    }
}
