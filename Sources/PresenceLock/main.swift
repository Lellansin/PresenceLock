import AppKit
import SwiftUI

/// Menu-bar AppDelegate hosting the SwiftUI settings window and ensuring single-instance behavior.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let openUINotification = Notification.Name("io.github.lellansin.presence-lock.openUI")

    private let controller = PresenceController()
    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var openMenuItem: NSMenuItem!
    private var testCamMenuItem: NSMenuItem!
    private var lockNowMenuItem: NSMenuItem!
    private var pauseMenuItem: NSMenuItem!
    private var quitMenuItem: NSMenuItem!
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Single-instance guard: relaunching the .app brings the existing window forward
        let bundleId = Bundle.main.bundleIdentifier ?? "io.github.lellansin.presence-lock"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        if running.count > 1 {
            DistributedNotificationCenter.default().post(name: Self.openUINotification, object: nil)
            NSApp.terminate(nil)
            return
        }

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(openSettingsWindow),
            name: Self.openUINotification,
            object: nil
        )

        setupMenuBar()
        controller.onMenuRefresh = { [weak self] in self?.refreshMenuItems() }
        controller.isDashboardVisible = { [weak self] in self?.settingsWindow?.isVisible == true }
        controller.start()

        if CommandLine.arguments.contains("--open-ui") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.openSettingsWindow()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow()
        return true
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()

        let menu = NSMenu()
        statusMenuItem = NSMenuItem(title: "Status: Starting...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "Open Settings & Monitor…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        openItem.target = self
        openMenuItem = openItem
        menu.addItem(openItem)

        let testCamItem = NSMenuItem(title: "Test Camera Detection", action: #selector(testCameraClicked), keyEquivalent: "")
        testCamItem.target = self
        testCamMenuItem = testCamItem
        menu.addItem(testCamItem)

        let lockNowItem = NSMenuItem(title: "Lock & Sleep Displays Now", action: #selector(lockNowClicked), keyEquivalent: "")
        lockNowItem.target = self
        lockNowMenuItem = lockNowItem
        menu.addItem(lockNowItem)

        menu.addItem(.separator())

        pauseMenuItem = NSMenuItem(title: "Pause Monitoring", action: #selector(togglePauseClicked), keyEquivalent: "")
        pauseMenuItem.target = self
        menu.addItem(pauseMenuItem)

        let quitItem = NSMenuItem(title: "Quit PresenceLock", action: #selector(quitClicked), keyEquivalent: "q")
        quitItem.target = self
        quitMenuItem = quitItem
        menu.addItem(quitItem)

        statusItem.menu = menu
        refreshMenuItems()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbol = controller.paused ? "eye.slash" : "lock.shield"
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "PresenceLock") {
            image.isTemplate = true
            button.image = image
        } else {
            button.title = controller.paused ? "⏸" : "🛡"
        }
    }

    private func refreshMenuItems() {
        let lang = controller.settings.language
        statusMenuItem?.title = "\(lang.text("Status", "状态")): \(controller.overallStatusText)"
        openMenuItem?.title = lang.text("Open Settings & Monitor…", "打开配置界面…")
        testCamMenuItem?.title = lang.text("Test Camera Detection", "立即测试摄像头检测")
        lockNowMenuItem?.title = lang.text("Lock & Sleep Displays Now", "立即锁屏并息屏")
        pauseMenuItem?.title = controller.paused
            ? lang.text("Resume Monitoring", "恢复监控")
            : lang.text("Pause Monitoring", "暂停监控")
        quitMenuItem?.title = lang.text("Quit PresenceLock", "退出 PresenceLock")
        updateStatusIcon()
    }

    @objc func openSettingsWindow() {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: DashboardView(controller: controller))
            let window = NSWindow(contentViewController: hosting)
            window.title = "PresenceLock"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.titlebarAppearsTransparent = true
            window.setContentSize(NSSize(width: 740, height: 540))
            window.minSize = NSSize(width: 700, height: 500)
            window.center()
            window.isReleasedWhenClosed = false
            settingsWindow = window
        }
        controller.refreshBluetoothNow()
        controller.refreshWifi(force: true)
        controller.refreshPreferredWifiNetworks()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func testCameraClicked() {
        controller.testCameraNow()
    }

    @objc private func lockNowClicked() {
        controller.lockNow()
    }

    @objc private func togglePauseClicked() {
        controller.togglePause()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.cleanupBeforeExit()
    }

    @objc private func quitClicked() {
        Logger.shared.log("[EXIT] Quit requested from menu bar")
        controller.cleanupBeforeExit()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
