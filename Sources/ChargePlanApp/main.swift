import AppKit
import Foundation
import notify
import ChargePlanCore

@MainActor
final class ChargePlanAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private struct DaemonSnapshot {
        let running: Bool
        let mode: String
        let backend: String?
        let version: String?
        let hold: Int?
        let targetLimit: Int?
        let percent: Int?
        let exactPercent: Double?
        let isCharging: Bool?
        let isACConnected: Bool?
        let amperageMA: Int?
        let adapterWatts: Int?
        let adapterUnderpowered: Bool
        let drpRoleReversed: Bool
    }

    private struct MenuBarRenderState: Equatable {
        let title: String
        let isHighlightedOrange: Bool
    }

    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private var lastMenuBarRender: MenuBarRenderState?
    private var refreshTimer: Timer?
    private var windowTelemetryTimer: Timer?
    private var adapterNotifyToken: Int32 = NOTIFY_TOKEN_INVALID
    private var powerSourceNotifyToken: Int32 = NOTIFY_TOKEN_INVALID
    private var settingsWindow: NSWindow?
    
    // Settings window controls
    private var batteryLabel: NSTextField?
    private var governorLabel: NSTextField?
    private var telemetryLabel: NSTextField?
    private var cellLabel: NSTextField?
    private var adapterHeadlineLabel: NSTextField?
    private var adapterLiveRailLabel: NSTextField?
    private var adapterPDOLabel: NSTextField?
    private var daemonBadgeLabel: NSTextField?
    private var energyLabel: NSTextField?
    private let batteryGraphView = BatteryGraphView(frame: NSRect(x: 12, y: 12, width: 528, height: 132))
    private var yScaleControl: NSSegmentedControl?
    private var limitSlider: NSSlider?
    private var limitValueLabel: NSTextField?
    private var driftCheckbox: NSButton?
    private var loginCheckbox: NSButton?
    private var installDaemonButton: NSButton?
    private var uninstallDaemonButton: NSButton?
    
    // Update state & controls
    private var latestRelease: ReleaseInfo?
    private var isUpdatingApp: Bool = false
    private var isAutoSyncingDaemon: Bool = false
    private var lastDaemonRunning: Bool = true
    private var isRefreshingStatus: Bool = false
    private var startupGraceUntil: Date = Date().addingTimeInterval(8.0)
    private var spinnerTimer: Timer?
    private var spinnerIndex: Int = 0
    private static let spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    private var menuIsOpen = false
    private var replacingMenu = false
    private var controlNotice: String?
    private var controlNoticeUntil = Date.distantPast
    private var lastAutoSyncAttempt = Date.distantPast
    private var updateStatusText: String = ""
    private var updateBox: NSBox?
    private var updateLabel: NSTextField?
    private var updateSubLabel: NSTextField?
    private var updateActionButton: NSButton?
    
    private let monitor = BatteryMonitor()
    private lazy var fallbackHardware = HardwareBackend()
    private let launchAgentPath: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let legacyPath = ChargePlanLayout.legacyLaunchAgentPath(home: home)
        if FileManager.default.fileExists(atPath: legacyPath) {
            _ = try? FileManager.default.removeItem(atPath: legacyPath)
        }
        return ChargePlanLayout.launchAgentPath(home: home)
    }()
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "⠋ --%"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        }
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        
        // Enable Launch at Login by default on first run if installed in /Applications
        if Bundle.main.bundlePath.hasPrefix("/Applications") && !FileManager.default.fileExists(atPath: launchAgentPath) {
            setLaunchAtLogin(true)
        }
        
        startupGraceUntil = Date().addingTimeInterval(8.0)
        backgroundTick()
        if !lastDaemonRunning {
            startRefreshSpinner(for: 8.0)
            for delayMs in [500, 1200, 2000, 3000, 4500, 6000, 8100] {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                    self?.backgroundTick()
                }
            }
        }
        registerLiveAdapterNotifications()
        
        // Background check for updates (cached 24h, 0 overhead)
        Task {
            await checkUpdateSilently()
        }
        
        // Show the Settings / Dashboard window if launched interactively (not via --background Login Agent)
        if !CommandLine.arguments.contains("--background") {
            showSettingsWindow()
        }
        
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.backgroundTick()
            }
        }
    }

    private func registerLiveAdapterNotifications() {
        let onPowerEvent: notify_handler_t = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAdapterChangeBurst()
            }
        }
        var adpTok: Int32 = NOTIFY_TOKEN_INVALID
        if notify_register_dispatch("com.apple.system.powermanagement.poweradapter", &adpTok, .main, onPowerEvent) == NOTIFY_STATUS_OK {
            adapterNotifyToken = adpTok
        }
        var srcTok: Int32 = NOTIFY_TOKEN_INVALID
        if notify_register_dispatch("com.apple.system.powersources.source", &srcTok, .main, onPowerEvent) == NOTIFY_STATUS_OK {
            powerSourceNotifyToken = srcTok
        }
    }

    /// Captures multi-stage USB-C PD negotiation (5V CC attach -> SOP PD contract -> PMU settle) live.
    private func handleAdapterChangeBurst() {
        startRefreshSpinner(for: 1.05)
        let immediate = monitor.getCurrentStatus(maxAge: 0)
        let cfg = ConfigManager.shared.load()
        applyMenuBarTitle(percent: immediate.percent, target: cfg.targetLimit, status: immediate)
        if menuIsOpen {
            populateMenu(statusMenu)
        }
        if let win = settingsWindow, win.isVisible, !win.isMiniaturized {
            refreshSettingsWindow(forceFreshHardware: true)
        }
        for delayMs in [350, 1000] {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                guard let self else { return }
                let status = self.monitor.getCurrentStatus(maxAge: 0)
                let currentCfg = ConfigManager.shared.load()
                self.applyMenuBarTitle(percent: status.percent, target: currentCfg.targetLimit, status: status)
                if self.menuIsOpen {
                    self.populateMenu(self.statusMenu)
                }
                if let win = self.settingsWindow, win.isVisible, !win.isMiniaturized {
                    self.refreshSettingsWindow(forceFreshHardware: true)
                }
            }
        }
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettingsWindow()
        return true
    }
    
    private func fetchDaemonSnapshot() -> DaemonSnapshot {
        autoreleasepool {
            if let liveJson = UnixSocketClient.send("STATUS"),
               let data = liveJson.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let gov = obj["governor"] as? [String: Any],
               let mode = gov["mode"] as? String {
                let batt = obj["battery"] as? [String: Any]
                let adp = obj["adapter"] as? [String: Any]
                let adpWatts = adp?["watts"] as? Int
                let underpowered = (adp?["underpowered_for_cold_boot"] as? Bool) ?? false
                let drpRev = (adp?["drp_role_reversed"] as? Bool) ?? false
                return DaemonSnapshot(
                    running: true,
                    mode: mode,
                    backend: gov["backend"] as? String,
                    version: gov["version"] as? String,
                    hold: gov["hold_limit"] as? Int,
                    targetLimit: gov["target_limit"] as? Int,
                    percent: batt?["percent"] as? Int,
                    exactPercent: batt?["exact_percent"] as? Double,
                    isCharging: batt?["is_charging"] as? Bool,
                    isACConnected: batt?["is_ac_connected"] as? Bool,
                    amperageMA: batt?["amperage_ma"] as? Int,
                    adapterWatts: adpWatts,
                    adapterUnderpowered: underpowered,
                    drpRoleReversed: drpRev
                )
            }
            return DaemonSnapshot(
                running: false,
                mode: Date() < startupGraceUntil ? "Refreshing Daemon Status…" : "Daemon Not Installed",
                backend: nil,
                version: nil,
                hold: nil,
                targetLimit: nil,
                percent: nil,
                exactPercent: nil,
                isCharging: nil,
                isACConnected: nil,
                amperageMA: nil,
                adapterWatts: nil,
                adapterUnderpowered: false,
                drpRoleReversed: false
            )
        }
    }

    private func fetchDaemonStatus() -> (running: Bool, mode: String, backend: String?, version: String?, hold: Int?) {
        let snap = fetchDaemonSnapshot()
        return (snap.running, snap.mode, snap.backend, snap.version, snap.hold)
    }

    /// Lightweight 5s background tick: zero NSMenu allocations when menu is closed,
    /// single daemon IPC read, and deduplicated WindowServer button title updates.
    private func backgroundTick() {
        autoreleasepool {
            let snap = fetchDaemonSnapshot()
            autoSyncDaemonIfNeeded(snapshot: snap)

            if snap.running,
               let pct = snap.percent,
               let exact = snap.exactPercent,
               let charging = snap.isCharging,
               let ac = snap.isACConnected {
                let target = snap.targetLimit ?? ConfigManager.shared.load().targetLimit
                let amp = snap.amperageMA ?? 0
                self.lastDaemonRunning = snap.running
                if snap.running && !self.isAutoSyncingDaemon && Date() < self.startupGraceUntil {
                    self.stopRefreshSpinner()
                }
                let symbol = snap.running ? ((charging || amp > 50) ? "⚡" : (ac ? "🔌" : "🔋")) : "❗"
                applyMenuBarSummary(
                    symbol: symbol,
                    percent: pct,
                    target: target,
                    isACConnected: ac,
                    adapterWatts: snap.adapterWatts,
                    adapterUnderpowered: snap.adapterUnderpowered,
                    drpRoleReversed: snap.drpRoleReversed,
                    daemonRunning: snap.running
                )
                batteryGraphView.addSample(percent: exact, targetLimit: target, isCharging: charging)
            } else {
                self.lastDaemonRunning = snap.running
                if !snap.running && Date() < self.startupGraceUntil && !self.isRefreshingStatus {
                    self.startRefreshSpinner(for: max(0.5, self.startupGraceUntil.timeIntervalSinceNow))
                }
                let status = monitor.getCurrentStatus()
                let cfg = ConfigManager.shared.load()
                applyMenuBarTitle(percent: status.percent, target: cfg.targetLimit, status: status, daemonRunning: snap.running)
                batteryGraphView.addSample(percent: status.exactPercent, targetLimit: cfg.targetLimit, isCharging: status.isCharging)
            }

            if let win = settingsWindow, win.isVisible, !win.isMiniaturized {
                refreshSettingsWindow(snapshot: snap)
            }
        }
    }

    private func rebuildMenu() {
        guard menuIsOpen else {
            backgroundTick()
            return
        }
        populateMenu(statusMenu)
    }

    private func populateMenu(_ menu: NSMenu) {
        replacingMenu = true
        defer { replacingMenu = false }
        menu.removeAllItems()

        let status = monitor.getCurrentStatus()
        let cfg = ConfigManager.shared.load()
        let daemonInfo = fetchDaemonStatus()
        let daemonActive = daemonInfo.running
        self.lastDaemonRunning = daemonActive
        let govMode = daemonInfo.mode
        let backendName = daemonInfo.backend ?? fallbackHardware.modeName
        let iconPrefix = menuBarSymbol(for: status)
        applyMenuBarTitle(percent: status.percent, target: cfg.targetLimit, status: status, daemonRunning: daemonActive)

        if status.adapter.isDRPRoleReversed {
            let portTxt = status.adapter.portNumber.map { "Port \($0)" } ?? "USB-C"
            let warnTitle = NSMenuItem(
                title: "⚠️ Mac is Powering Your USB-C Hub (\(portTxt) — Not Charging!)",
                action: nil,
                keyEquivalent: ""
            )
            warnTitle.isEnabled = false
            menu.addItem(warnTitle)
            let warnFix = NSMenuItem(
                title: "   Fix: Unplug USB-C from Mac 3s → Power hub first → Replug",
                action: nil,
                keyEquivalent: ""
            )
            warnFix.isEnabled = false
            menu.addItem(warnFix)
            menu.addItem(.separator())
        }
        
        if let rel = latestRelease, UpdateChecker.isVersion(rel.version, newerThan: ChargePlanVersion) {
            let updateItem = NSMenuItem(title: "⬆️ Update Available (\(rel.tagName))…", action: #selector(triggerAppUpdate), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
        } else {
            let latestItem = NSMenuItem(title: "ChargePlan \(ChargePlanVersion)", action: nil, keyEquivalent: "")
            latestItem.isEnabled = false
            menu.addItem(latestItem)
        }
        
        let stateStr = status.isCharging ? "Charging" : (status.isACConnected ? "AC Pass-Through" : "On Battery")
        let wattageStr = String(format: "%.1fW", abs(status.wattageW))
        let pctFormatted = String(format: "%.2f%%", status.exactPercent)
        batteryGraphView.addSample(percent: status.exactPercent, targetLimit: cfg.targetLimit, isCharging: status.isCharging)
        
        var infoLines = [
            "Battery: \(pctFormatted) (\(stateStr))",
            "Target: \(cfg.targetLimit)% \(cfg.driftEnabled ? "(Drift -\(cfg.driftMargin)%)" : "(Strict)")",
            "Control Mode: \(govMode)",
            "Power: \(wattageStr) • \(status.voltageMV) mV • \(status.amperageMA) mA",
            "Health: \(String(format: "%.1f", status.healthPercent))% (\(status.cycleCount) cycles) • \(status.thermalState)"
        ]
        if !status.cellVoltagesMV.isEmpty {
            let cellsStr = status.cellVoltagesMV.map { String(format: "%.2fV", Double($0) / 1000.0) }.joined(separator: " • ")
            let delta = status.cellImbalanceMV != nil ? " (Δ \(status.cellImbalanceMV!) mV)" : ""
            let temp = status.temperatureC != nil ? String(format: " • %.1f°C", status.temperatureC!) : ""
            infoLines.append("Cells: \(cellsStr)\(delta)\(temp)")
        } else if let temp = status.temperatureC {
            infoLines.append(String(format: "Battery Temp: %.1f°C", temp))
        }
        infoLines.append("Backend: \(backendName)")
        
        let readingsMenu = NSMenu()
        for line in infoLines {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            readingsMenu.addItem(item)
        }
        let readingsRoot = NSMenuItem(title: "\(iconPrefix) \(status.percent)% · \(stateStr)", action: nil, keyEquivalent: "")
        readingsRoot.submenu = readingsMenu
        menu.addItem(readingsRoot)

        // Power Source & USB-C PD Negotiation Submenu
        let adp = status.adapter
        let adapterMenu = NSMenu()
        if adp.isConnected {
            var adpLines = [
                "Source Type: \(adp.kind.rawValue)\(adp.rawDescription.isEmpty ? "" : " (\(adp.rawDescription))")",
                String(
                    format: "Negotiated Contract: %dW (%.2fV @ %.2fA)",
                    adp.watts,
                    Double(adp.negotiatedVoltageMV) / 1000.0,
                    Double(adp.negotiatedCurrentMA) / 1000.0
                )
            ]
            if adp.pmuInputPowerMW > 0 {
                adpLines.append(
                    String(
                        format: "PMU Input Ceiling: %.1fW (%d mA configured)",
                        Double(adp.pmuInputPowerMW) / 1000.0,
                        adp.pmuConfiguredCurrentMA
                    )
                )
            }
            adpLines.append("Port & Controller: \(adp.portAndProtocolSummary)")
            adpLines.append(adp.liveRailSummary)
            if adp.isUnderpoweredForColdBoot {
                adpLines.append("⚠️ Low-Power 5V Source (<20W) — Cannot cold-boot from 0%")
            }
            for line in adpLines {
                let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
                item.isEnabled = false
                adapterMenu.addItem(item)
            }
            adapterMenu.addItem(.separator())
            let pdoHeader = NSMenuItem(title: "Advertised USB-PD Source Capabilities:", action: nil, keyEquivalent: "")
            pdoHeader.isEnabled = false
            adapterMenu.addItem(pdoHeader)
            if adp.pdoMenu.isEmpty {
                let noneItem = NSMenuItem(title: "   None (Fixed 5V Type-C / Non-PD Source)", action: nil, keyEquivalent: "")
                noneItem.isEnabled = false
                adapterMenu.addItem(noneItem)
            } else {
                for pdo in adp.pdoMenu {
                    let isSelected = (pdo.index == adp.activePDOIndex)
                    let pdoItem = NSMenuItem(title: pdo.detailedMenuLine(isSelected: isSelected), action: nil, keyEquivalent: "")
                    pdoItem.isEnabled = false
                    adapterMenu.addItem(pdoItem)
                }
            }
        } else {
            let offItem = NSMenuItem(title: adp.contractHeadline, action: nil, keyEquivalent: "")
            offItem.isEnabled = false
            adapterMenu.addItem(offItem)
            let hintTitle = adp.isDRPRoleReversed
                ? "Fix: Unplug USB-C from Mac for 3s, power hub first, then replug"
                : "Plug in a USB-C / MagSafe charger to inspect live PD negotiation"
            let hintItem = NSMenuItem(title: hintTitle, action: nil, keyEquivalent: "")
            hintItem.isEnabled = false
            adapterMenu.addItem(hintItem)
        }
        let adapterRoot = NSMenuItem(title: adp.menuBarSubmenuTitle, action: nil, keyEquivalent: "")
        adapterRoot.submenu = adapterMenu
        menu.addItem(adapterRoot)
        
        let presets: [(Int, String)] = [
            (30, "30% — Minimum Safe Floor"),
            (40, "40% — Cold Storage"),
            (50, "50% — Daily Midpoint"),
            (60, "60% — Desk / Docked"),
            (70, "70% — Hybrid"),
            (80, "80% — Longevity"),
            (100, "100% — Full Charge")
        ]
        let capMenu = NSMenu()
        for (limit, label) in presets {
            let item = NSMenuItem(title: label, action: #selector(selectPresetLimit(_:)), keyEquivalent: "")
            item.target = self
            item.tag = limit
            item.state = (cfg.targetLimit == limit) ? .on : .off
            capMenu.addItem(item)
        }
        let capRoot = NSMenuItem(title: "Target: \(cfg.targetLimit)%", action: nil, keyEquivalent: "")
        capRoot.submenu = capMenu
        menu.addItem(capRoot)
        
        menu.addItem(.separator())
        
        // Drift Margin Submenu
        let driftMenu = NSMenu()
        for (enabled, margin, title) in [(true, 3, "Enabled (-3% Drift)"), (true, 5, "Enabled (-5% Drift)"), (false, 3, "Disabled (Strict)")] {
            let dItem = NSMenuItem(title: title, action: #selector(selectDriftOption(_:)), keyEquivalent: "")
            dItem.target = self
            dItem.tag = enabled ? margin : 0
            dItem.state = (cfg.driftEnabled == enabled && (!enabled || cfg.driftMargin == margin)) ? .on : .off
            driftMenu.addItem(dItem)
        }
        let driftTitle = cfg.driftEnabled ? "Drift Margin: −\(cfg.driftMargin)%" : "Drift Margin: Off"
        let driftRoot = NSMenuItem(title: driftTitle, action: nil, keyEquivalent: "")
        driftRoot.submenu = driftMenu
        menu.addItem(driftRoot)
        
        // Status Icon Legend Submenu
        let legendMenu = NSMenu()
        let legendItems = [
            ("⚡", "Charging", "Cells actively accepting power to target"),
            ("🔌", "AC Pass-Through", "Wall power idle hold (0.00W battery stress)"),
            ("🔋", "On Battery", "Discharging, AC adapter disconnected"),
            ("⠋", "Refreshing", "Syncing daemon status or settling USB-C PD negotiation"),
            ("❗", "Daemon Stopped", "Background daemon not running — open ChargePlan to restart"),
            ("⚠️ DRP", "Role Reversed", "Mac is powering the USB-C hub instead of charging — unplug 3s, power hub first, then replug")
        ]
        for (icon, title, desc) in legendItems {
            let item = NSMenuItem(title: "\(icon)  \(title) — \(desc)", action: nil, keyEquivalent: "")
            item.isEnabled = false
            legendMenu.addItem(item)
        }
        let legendRoot = NSMenuItem(title: "Status Icon Legend", action: nil, keyEquivalent: "")
        legendRoot.submenu = legendMenu
        menu.addItem(legendRoot)
        
        menu.addItem(.separator())
        
        let openSettingsItem = NSMenuItem(title: "Open ChargePlan Settings & Installer…", action: #selector(showSettingsWindow), keyEquivalent: ",")
        openSettingsItem.target = self
        menu.addItem(openSettingsItem)
        
        let checkUpdateItem = NSMenuItem(title: "Check for Updates…", action: #selector(menuCheckForUpdates), keyEquivalent: "")
        checkUpdateItem.target = self
        menu.addItem(checkUpdateItem)
        
        let loginItem = NSMenuItem(title: "Start Menu Bar Icon at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = isLaunchAtLoginEnabled() ? .on : .off
        menu.addItem(loginItem)
        
        if !daemonActive {
            let installItem = NSMenuItem(title: "⚠️ Enable Background Controller Daemon…", action: #selector(installDaemonAction), keyEquivalent: "")
            installItem.target = self
            menu.addItem(installItem)
        } else if !isDaemonBinaryUpToDate(runningDaemonVersion: daemonInfo.version) {
            let updateItem = NSMenuItem(title: "⚠️ Update Background Daemon…", action: #selector(installDaemonAction), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
            let uninstallItem = NSMenuItem(title: "Uninstall Background Daemon…", action: #selector(uninstallDaemonAction), keyEquivalent: "")
            uninstallItem.target = self
            menu.addItem(uninstallItem)
        } else {
            let restartItem = NSMenuItem(title: "Restart Background Daemon", action: #selector(installDaemonAction), keyEquivalent: "")
            restartItem.target = self
            menu.addItem(restartItem)
            let uninstallItem = NSMenuItem(title: "Uninstall Background Daemon…", action: #selector(uninstallDaemonAction), keyEquivalent: "")
            uninstallItem.target = self
            menu.addItem(uninstallItem)
        }
        
        menu.addItem(.separator())
        
        let quitItem = NSMenuItem(title: "Quit ChargePlan Menu Bar", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        autoreleasepool {
            populateMenu(menu)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
    }
    
    @objc private func openProjectPage(_ sender: Any?) {
        NSWorkspace.shared.open(ChargePlanLayout.projectURL)
    }
    
    @objc private func yAxisSegmentChanged(_ sender: NSSegmentedControl) {
        batteryGraphView.yAxisMode = (sender.selectedSegment == 1) ? .zoomed : .full
    }
    
    /// Keeps the settings window inside the area below the menu bar and above the Dock.
    private func placeSettingsWindowOnScreen() {
        guard let win = settingsWindow else { return }
        guard let screen = win.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame = win.frame
        frame.size.width = min(frame.width, visible.width - 12)
        frame.size.height = min(frame.height, visible.height - 12)
        frame.origin.x = floor(visible.midX - frame.width / 2)
        frame.origin.y = floor(visible.midY - frame.height / 2)
        if frame.minX < visible.minX { frame.origin.x = visible.minX + 6 }
        if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width - 6 }
        if frame.minY < visible.minY { frame.origin.y = visible.minY + 6 }
        if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height - 6 }
        win.setFrame(frame, display: true)
    }
    
    @objc private func showSettingsWindow() {
        if settingsWindow == nil {
            // 6pt grid. Controls take the left 2/3. The graph column is the right 1/3.
            let unit: CGFloat = 6
            let margin = unit * 3
            let gutter = unit * 2
            let graphColW = unit * 32
            let controlW = graphColW * 2
            let innerW = graphColW + gutter + controlW
            let width = innerW + margin * 2
            let titleH = unit * 4
            let energyH = unit * 4
            let badgeH = unit * 6
            let battH = unit * 20
            let adapterH = unit * 16
            let graphBoxH = unit * 44
            let legendBoxH = unit * 21
            let columnH = graphBoxH + gutter + legendBoxH
            let controlX = margin
            let graphX = margin + controlW + gutter
            
            var cursor = margin
            let columnsY = cursor
            cursor += columnH + gutter
            let adapterY = cursor
            cursor += adapterH + gutter
            let battY = cursor
            cursor += battH + gutter
            let badgeY = cursor
            cursor += badgeH + unit
            let energyY = cursor
            cursor += energyH + unit
            let titleY = cursor
            cursor += titleH + margin
            let height = cursor
            let columnTop = columnsY + columnH
            
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            win.title = "ChargePlan Settings"
            win.isReleasedWhenClosed = false
            win.delegate = self
            
            let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            win.contentView = content
            
            let linkW = unit * 36
            let title = NSTextField(labelWithString: "⚡ ChargePlan Charge Controller")
            title.font = NSFont.boldSystemFont(ofSize: 16)
            title.cell?.wraps = true
            title.cell?.isScrollable = false
            title.lineBreakMode = .byTruncatingTail
            title.frame = NSRect(x: margin, y: titleY, width: innerW - linkW - gutter, height: titleH)
            content.addSubview(title)
            
            let projectLink = LinkButton(title: ChargePlanLayout.projectLinkTitle, target: self, action: #selector(openProjectPage(_:)))
            projectLink.isBordered = false
            projectLink.attributedTitle = NSAttributedString(
                string: ChargePlanLayout.projectLinkTitle,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ]
            )
            projectLink.alignment = .right
            projectLink.lineBreakMode = .byTruncatingTail
            projectLink.toolTip = ChargePlanLayout.projectURL.absoluteString
            projectLink.frame = NSRect(x: margin + innerW - linkW, y: titleY, width: linkW, height: titleH)
            content.addSubview(projectLink)
            
            let energy = NSTextField(labelWithString: "")
            energy.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            energy.textColor = .secondaryLabelColor
            energy.lineBreakMode = .byTruncatingTail
            energy.frame = NSRect(x: margin, y: energyY, width: innerW, height: energyH)
            content.addSubview(energy)
            self.energyLabel = energy
            
            let daemonBadge = NSTextField(labelWithString: "")
            daemonBadge.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            daemonBadge.cell?.wraps = true
            daemonBadge.cell?.isScrollable = false
            daemonBadge.maximumNumberOfLines = 2
            daemonBadge.lineBreakMode = .byWordWrapping
            daemonBadge.frame = NSRect(x: margin, y: badgeY, width: innerW, height: badgeH)
            content.addSubview(daemonBadge)
            self.daemonBadgeLabel = daemonBadge
            
            let battBox = NSBox(frame: NSRect(x: margin, y: battY, width: innerW, height: battH))
            battBox.title = "Live Battery & Controller Telemetry"
            battBox.contentViewMargins = NSSize(width: unit, height: unit)
            content.addSubview(battBox)
            let battBounds = battBox.contentView?.bounds ?? .zero
            let battRowH = unit * 4
            let battRowW = battBounds.width - unit * 2
            let battRowY = (0..<4).map { battBounds.height - battRowH * CGFloat($0 + 1) }
            
            let bLabel = NSTextField(labelWithString: "")
            bLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
            bLabel.cell?.wraps = true
            bLabel.cell?.isScrollable = false
            bLabel.maximumNumberOfLines = 2
            bLabel.lineBreakMode = .byWordWrapping
            bLabel.frame = NSRect(x: unit, y: battRowY[0], width: battRowW, height: battRowH)
            battBox.contentView?.addSubview(bLabel)
            self.batteryLabel = bLabel
            
            let gLabel = NSTextField(labelWithString: "")
            gLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            gLabel.cell?.wraps = true
            gLabel.cell?.isScrollable = false
            gLabel.maximumNumberOfLines = 2
            gLabel.lineBreakMode = .byWordWrapping
            gLabel.frame = NSRect(x: unit, y: battRowY[1], width: battRowW, height: battRowH)
            battBox.contentView?.addSubview(gLabel)
            self.governorLabel = gLabel
            
            let tLabel = NSTextField(labelWithString: "")
            tLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            tLabel.textColor = .secondaryLabelColor
            tLabel.cell?.wraps = true
            tLabel.cell?.isScrollable = false
            tLabel.maximumNumberOfLines = 2
            tLabel.lineBreakMode = .byWordWrapping
            tLabel.frame = NSRect(x: unit, y: battRowY[2], width: battRowW, height: battRowH)
            battBox.contentView?.addSubview(tLabel)
            self.telemetryLabel = tLabel
            
            let cLabel = NSTextField(labelWithString: "")
            cLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            cLabel.textColor = .secondaryLabelColor
            cLabel.cell?.wraps = true
            cLabel.cell?.isScrollable = false
            cLabel.maximumNumberOfLines = 2
            cLabel.lineBreakMode = .byWordWrapping
            cLabel.frame = NSRect(x: unit, y: battRowY[3], width: battRowW, height: battRowH)
            battBox.contentView?.addSubview(cLabel)
            self.cellLabel = cLabel

            let adapterBox = NSBox(frame: NSRect(x: margin, y: adapterY, width: innerW, height: adapterH))
            adapterBox.title = "USB-C PD & Power Source Negotiation (Live)"
            adapterBox.contentViewMargins = NSSize(width: unit, height: unit)
            content.addSubview(adapterBox)
            let adapterBounds = adapterBox.contentView?.bounds ?? .zero
            let adapterRowH = unit * 4
            let adapterRowW = adapterBounds.width - unit * 2
            let adapterRowY = (0..<3).map { adapterBounds.height - adapterRowH * CGFloat($0 + 1) }

            let aHeadline = NSTextField(labelWithString: "")
            aHeadline.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            aHeadline.lineBreakMode = .byTruncatingTail
            aHeadline.frame = NSRect(x: unit, y: adapterRowY[0], width: adapterRowW, height: adapterRowH)
            adapterBox.contentView?.addSubview(aHeadline)
            self.adapterHeadlineLabel = aHeadline

            let aRail = NSTextField(labelWithString: "")
            aRail.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            aRail.lineBreakMode = .byTruncatingTail
            aRail.frame = NSRect(x: unit, y: adapterRowY[1], width: adapterRowW, height: adapterRowH)
            adapterBox.contentView?.addSubview(aRail)
            self.adapterLiveRailLabel = aRail

            let aPDO = NSTextField(labelWithString: "")
            aPDO.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            aPDO.textColor = .secondaryLabelColor
            aPDO.lineBreakMode = .byTruncatingTail
            aPDO.frame = NSRect(x: unit, y: adapterRowY[2], width: adapterRowW, height: adapterRowH)
            adapterBox.contentView?.addSubview(aPDO)
            self.adapterPDOLabel = aPDO
            
            let graphBox = NSBox(frame: NSRect(x: graphX, y: columnsY + legendBoxH + gutter, width: graphColW, height: graphBoxH))
            graphBox.title = "30m Timeline"
            graphBox.contentViewMargins = NSSize(width: unit, height: unit)
            content.addSubview(graphBox)
            let graphBounds = graphBox.contentView?.bounds ?? .zero
            let scaleH = unit * 4
            let graphW = unit * 28
            let graphH = unit * 34
            
            let yLabel = NSTextField(labelWithString: "Y-Scale")
            yLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
            yLabel.textColor = .secondaryLabelColor
            yLabel.alignment = .left
            yLabel.frame = NSRect(x: 0, y: graphBounds.height - scaleH, width: unit * 8, height: scaleH)
            graphBox.contentView?.addSubview(yLabel)
            
            let yControl = NSSegmentedControl(labels: ["0–100%", "Zoomed"], trackingMode: .selectOne, target: self, action: #selector(yAxisSegmentChanged(_:)))
            yControl.selectedSegment = (self.batteryGraphView.yAxisMode == .zoomed) ? 1 : 0
            yControl.controlSize = .small
            yControl.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            yControl.frame = NSRect(x: unit * 9, y: graphBounds.height - scaleH, width: unit * 20, height: scaleH)
            graphBox.contentView?.addSubview(yControl)
            self.yScaleControl = yControl
            
            batteryGraphView.frame = NSRect(x: unit, y: unit, width: graphW, height: graphH)
            if batteryGraphView.superview == nil {
                graphBox.contentView?.addSubview(batteryGraphView)
            }
            
            let legendBox = NSBox(frame: NSRect(x: graphX, y: columnsY, width: graphColW, height: legendBoxH))
            legendBox.title = "Power Status"
            legendBox.contentViewMargins = NSSize(width: unit, height: unit)
            content.addSubview(legendBox)
            let legendBounds = legendBox.contentView?.bounds ?? .zero
            let legendRowH = unit * 5
            let legendRowW = legendBounds.width - unit * 2
            let legendRowY = (0..<3).map { legendBounds.height - legendRowH * CGFloat($0 + 1) - unit * CGFloat($0) }
            
            let leg1 = NSTextField(labelWithString: "⚡ Charging\nCells accepting current")
            leg1.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            leg1.cell?.wraps = true
            leg1.lineBreakMode = .byWordWrapping
            leg1.maximumNumberOfLines = 2
            leg1.frame = NSRect(x: unit, y: legendRowY[0], width: legendRowW, height: legendRowH)
            legendBox.contentView?.addSubview(leg1)
            
            let leg2 = NSTextField(labelWithString: "🔌 AC Pass-Through\nWall power hold, 0 W")
            leg2.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            leg2.cell?.wraps = true
            leg2.lineBreakMode = .byWordWrapping
            leg2.maximumNumberOfLines = 2
            leg2.frame = NSRect(x: unit, y: legendRowY[1], width: legendRowW, height: legendRowH)
            legendBox.contentView?.addSubview(leg2)
            
            let leg3 = NSTextField(labelWithString: "🔋 On Battery\nAdapter disconnected")
            leg3.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            leg3.cell?.wraps = true
            leg3.lineBreakMode = .byWordWrapping
            leg3.maximumNumberOfLines = 2
            leg3.frame = NSRect(x: unit, y: legendRowY[2], width: legendRowW, height: legendRowH)
            legendBox.contentView?.addSubview(leg3)
            
            let cfg = ConfigManager.shared.load()
            let capH = unit * 4
            let sliderH = unit * 5
            let tierH = unit * 3
            let checkH = unit * 4
            let updateH = unit * 16
            let buttonH = unit * 5
            let applyW = unit * 16
            var down = columnTop
            down -= capH
            let capTitleY = down
            down -= unit * 5 + sliderH
            let sliderY = down
            down -= unit * 3 + tierH
            let tierY = down
            down -= unit * 5 + checkH
            let driftY = down
            down -= unit * 3 + checkH
            let loginY = down
            down -= unit * 5 + updateH
            let updateY = down
            down -= unit * 5 + buttonH
            let buttonY = down
            
            let sliderTitle = NSTextField(labelWithString: "Target")
            sliderTitle.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            sliderTitle.lineBreakMode = .byTruncatingTail
            sliderTitle.frame = NSRect(x: controlX, y: capTitleY, width: controlW - unit * 11, height: capH)
            content.addSubview(sliderTitle)
            
            let valLabel = NSTextField(labelWithString: "\(cfg.targetLimit)%")
            valLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
            valLabel.frame = NSRect(x: controlX + controlW - unit * 10, y: capTitleY, width: unit * 10, height: capH)
            valLabel.alignment = .right
            content.addSubview(valLabel)
            self.limitValueLabel = valLabel
            
            let slider = NSSlider(value: Double(max(30, min(100, cfg.targetLimit))), minValue: 30, maxValue: 100, target: self, action: #selector(sliderChanged(_:)))
            slider.frame = NSRect(x: controlX, y: sliderY, width: controlW - applyW - gutter, height: sliderH)
            slider.numberOfTickMarks = 8
            slider.allowsTickMarkValuesOnly = false
            content.addSubview(slider)
            self.limitSlider = slider
            
            let applyBtn = NSButton(title: "Apply", target: self, action: #selector(applySliderLimit))
            applyBtn.bezelStyle = .rounded
            applyBtn.controlSize = .small
            applyBtn.frame = NSRect(x: controlX + controlW - applyW, y: sliderY, width: applyW, height: sliderH)
            content.addSubview(applyBtn)
            
            let tierGuideLabel = NSTextField(labelWithString: "30% floor   ·   50% daily   ·   80% health   ·   100% full")
            tierGuideLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            tierGuideLabel.textColor = .secondaryLabelColor
            tierGuideLabel.lineBreakMode = .byTruncatingTail
            tierGuideLabel.frame = NSRect(x: controlX, y: tierY, width: controlW, height: tierH)
            content.addSubview(tierGuideLabel)
            
            let driftCheck = NSButton(checkboxWithTitle: "Drift margin (−3%), avoids micro-cycling", target: self, action: #selector(toggleDriftCheckbox(_:)))
            driftCheck.state = cfg.driftEnabled ? .on : .off
            driftCheck.controlSize = .small
            driftCheck.frame = NSRect(x: controlX, y: driftY, width: controlW, height: checkH)
            content.addSubview(driftCheck)
            self.driftCheckbox = driftCheck
            
            let loginCheck = NSButton(checkboxWithTitle: "Show the menu bar icon at login", target: self, action: #selector(toggleLaunchAtLogin))
            loginCheck.state = isLaunchAtLoginEnabled() ? .on : .off
            loginCheck.controlSize = .small
            loginCheck.frame = NSRect(x: controlX, y: loginY, width: controlW, height: checkH)
            content.addSubview(loginCheck)
            self.loginCheckbox = loginCheck
            
            let uBox = NSBox(frame: NSRect(x: controlX, y: updateY, width: controlW, height: updateH))
            uBox.title = "Software Updates"
            uBox.contentViewMargins = NSSize(width: unit, height: unit)
            content.addSubview(uBox)
            self.updateBox = uBox
            let updateBounds = uBox.contentView?.bounds ?? .zero
            let updateBtnW = unit * 20
            
            let uLabel = NSTextField(labelWithString: "ChargePlan v\(ChargePlanVersion)")
            uLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            uLabel.lineBreakMode = .byTruncatingTail
            uLabel.frame = NSRect(x: unit, y: updateBounds.height - unit * 5, width: updateBounds.width - updateBtnW - unit * 3, height: unit * 4)
            uBox.contentView?.addSubview(uLabel)
            self.updateLabel = uLabel
            
            let uSub = NSTextField(labelWithString: "You are on the latest version.")
            uSub.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            uSub.textColor = .secondaryLabelColor
            uSub.lineBreakMode = .byTruncatingTail
            uSub.frame = NSRect(x: unit, y: unit * 2, width: updateBounds.width - updateBtnW - unit * 3, height: unit * 4)
            uBox.contentView?.addSubview(uSub)
            self.updateSubLabel = uSub
            
            let uBtn = NSButton(title: "Check Updates", target: self, action: #selector(updateActionButtonClicked))
            uBtn.bezelStyle = .rounded
            uBtn.controlSize = .small
            uBtn.frame = NSRect(x: updateBounds.width - updateBtnW - unit, y: unit * 3, width: updateBtnW, height: unit * 6)
            uBox.contentView?.addSubview(uBtn)
            self.updateActionButton = uBtn
            
            let buttonW = (controlW - gutter) / 2
            let installBtn = NSButton(title: "Install Daemon", target: self, action: #selector(installDaemonAction))
            installBtn.bezelStyle = .rounded
            installBtn.controlSize = .small
            installBtn.frame = NSRect(x: controlX, y: buttonY, width: buttonW, height: buttonH)
            content.addSubview(installBtn)
            self.installDaemonButton = installBtn
            
            let uninstallBtn = NSButton(title: "Uninstall Daemon", target: self, action: #selector(uninstallDaemonAction))
            uninstallBtn.bezelStyle = .rounded
            uninstallBtn.controlSize = .small
            uninstallBtn.frame = NSRect(x: controlX + buttonW + gutter, y: buttonY, width: buttonW, height: buttonH)
            content.addSubview(uninstallBtn)
            self.uninstallDaemonButton = uninstallBtn
            
            self.settingsWindow = win
        }
        
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        refreshSettingsWindow()
        placeSettingsWindowOnScreen()
        startFastTelemetryTimer()
    }
    
    private func isDaemonBinaryUpToDate(runningDaemonVersion: String? = nil) -> Bool {
        if let runningVer = runningDaemonVersion {
            return UpdateChecker.compareVersion(runningVer, ChargePlanVersion) != .orderedAscending
        }
        
        let installed = FileManager.default.isExecutableFile(atPath: ChargePlanLayout.daemonBinary)
            ? ChargePlanLayout.daemonBinary
            : ChargePlanLayout.cliBinary
        guard FileManager.default.isExecutableFile(atPath: installed) else {
            return false
        }
        
        let result = Shell.run(installed, ["version"])
        guard result.exitCode == 0 else { return false }
        let parts = result.output.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: " ")
        guard let ver = parts.last, !ver.isEmpty else { return false }
        return UpdateChecker.compareVersion(ver, ChargePlanVersion) != .orderedAscending
    }
    
    private func autoSyncDaemonIfNeeded(snapshot: DaemonSnapshot? = nil) {
        guard !isAutoSyncingDaemon else { return }
        if lastAutoSyncAttempt != .distantPast, Date().timeIntervalSince(lastAutoSyncAttempt) < 60 {
            return
        }
        let daemonInfo = snapshot ?? fetchDaemonSnapshot()
        guard daemonInfo.running else { return }
        let upToDate = isDaemonBinaryUpToDate(runningDaemonVersion: daemonInfo.version)
        guard !upToDate else { return }
        
        isAutoSyncingDaemon = true
        startRefreshSpinner(for: 3.0)
        lastAutoSyncAttempt = Date()
        let bundled = bundledCLIBinaryPath()
        
        // Socket UPGRADE only. An older daemon that rejects it stays on the
        // explicit "Update Background Daemon" menu item, which the user chooses.
        Task.detached { [weak self] in
            let response = UnixSocketClient.send("UPGRADE \(bundled)")
            let ok = UnixSocketClient.isSuccess(response)
            if ok {
                try? await Task.sleep(nanoseconds: 600_000_000)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isAutoSyncingDaemon = false
                self.stopRefreshSpinner()
                if ok {
                    self.rebuildMenu()
                    self.refreshSettingsWindow()
                }
            }
        }
    }
    
    private func refreshSettingsWindow(snapshot: DaemonSnapshot? = nil, forceFreshHardware: Bool = false) {
        guard let win = settingsWindow, win.isVisible, !win.isMiniaturized else { return }
        let status = monitor.getCurrentStatus(maxAge: forceFreshHardware ? 0.25 : 0.8)
        let cfg = ConfigManager.shared.load()
        let daemonSnap = snapshot ?? fetchDaemonSnapshot()
        let daemonActive = daemonSnap.running
        let upToDate = daemonActive ? isDaemonBinaryUpToDate(runningDaemonVersion: daemonSnap.version) : false
        let govMode = daemonSnap.mode
        
        if let notice = controlNotice, Date() < controlNoticeUntil {
            governorLabel?.stringValue = notice
            governorLabel?.textColor = .systemRed
        } else {
            controlNotice = nil
            governorLabel?.stringValue = "Control Mode: \(govMode)"
            governorLabel?.textColor = .labelColor
        }
        
        if daemonActive && upToDate {
            daemonBadgeLabel?.stringValue = "✅ Background Controller Daemon Active & Running"
            daemonBadgeLabel?.textColor = .systemGreen
            installDaemonButton?.title = "Restart Daemon"
        } else if daemonActive && !upToDate {
            if isAutoSyncingDaemon {
                daemonBadgeLabel?.stringValue = "⚡ Automatically Updating Background Daemon…"
                daemonBadgeLabel?.textColor = .systemBlue
                installDaemonButton?.title = "Updating Daemon…"
            } else {
                daemonBadgeLabel?.stringValue = "⚠️ Daemon Update Available — Auto-updating…"
                daemonBadgeLabel?.textColor = .systemOrange
                installDaemonButton?.title = "Update Daemon"
            }
        } else if isRefreshingStatus || Date() < startupGraceUntil {
            daemonBadgeLabel?.stringValue = "⏳ Refreshing Background Daemon Status…"
            daemonBadgeLabel?.textColor = .secondaryLabelColor
            installDaemonButton?.title = "Checking…"
        } else {
            daemonBadgeLabel?.stringValue = "⚠️ Background Daemon Not Running — Click 'Install Background Daemon' below"
            daemonBadgeLabel?.textColor = .systemOrange
            installDaemonButton?.title = "Install Daemon"
        }
        
        if let energy = status.energyWattHours {
            energyLabel?.stringValue = String(format: "%.1f Wh / %.1f Wh", energy.remaining, energy.total)
        } else {
            energyLabel?.stringValue = "— Wh"
        }
        
        let stateStr = status.isCharging ? "⚡ Charging" : (status.isACConnected ? "🔌 AC Connected (Not Charging)" : "🔋 On Battery")
        let pctStr = String(format: "%.2f%%", status.exactPercent)
        batteryLabel?.stringValue = "Battery: \(pctStr) (\(stateStr))  •  Target: \(cfg.targetLimit)%  •  Live (1s poll)"
        let capText = status.remainingCapacityMAh > 0 ? "Capacity: \(status.remainingCapacityMAh) / \(status.fullChargeCapacityMAh) mAh • " : ""
        telemetryLabel?.stringValue = String(format: "%.2fW (%d mV, %d mA) • %@Health: %.1f%% (%d cycles) • %@", abs(status.wattageW), status.voltageMV, status.amperageMA, capText, status.healthPercent, status.cycleCount, status.thermalState)
        
        if !status.cellVoltagesMV.isEmpty {
            let cellsStr = status.cellVoltagesMV.map { String(format: "%.3fV", Double($0) / 1000.0) }.joined(separator: "  •  ")
            let deltaStr = status.cellImbalanceMV != nil ? "  (Δ \(status.cellImbalanceMV!) mV balance)" : ""
            let tempStr = status.temperatureC != nil ? String(format: "  •  Temp: %.1f°C (%.1f°F)", status.temperatureC!, status.temperatureC! * 9.0 / 5.0 + 32.0) : ""
            cellLabel?.stringValue = "Cells: \(cellsStr)\(deltaStr)\(tempStr)"
        } else if let temp = status.temperatureC {
            cellLabel?.stringValue = String(format: "Battery Pack Temperature: %.1f°C (%.1f°F)", temp, temp * 9.0 / 5.0 + 32.0)
        } else {
            cellLabel?.stringValue = ""
        }

        let adp = status.adapter
        adapterHeadlineLabel?.stringValue = adp.contractHeadline
        if adp.isDRPRoleReversed {
            adapterHeadlineLabel?.textColor = .systemRed
        } else if !adp.isConnected {
            adapterHeadlineLabel?.textColor = .secondaryLabelColor
        } else if adp.isUnderpoweredForColdBoot {
            adapterHeadlineLabel?.textColor = .systemOrange
        } else {
            adapterHeadlineLabel?.textColor = .systemGreen
        }
        adapterLiveRailLabel?.stringValue = adp.liveRailSummary
        adapterLiveRailLabel?.textColor = adp.hasSevereVoltageSag ? .systemOrange : .labelColor
        adapterPDOLabel?.stringValue = adp.pdoMenuSummary
        
        batteryGraphView.addSample(percent: status.exactPercent, targetLimit: cfg.targetLimit, isCharging: status.isCharging)
        
        driftCheckbox?.state = cfg.driftEnabled ? .on : .off
        loginCheckbox?.state = isLaunchAtLoginEnabled() ? .on : .off
        uninstallDaemonButton?.isEnabled = daemonActive
        
        // Update software updates section
        if isUpdatingApp {
            updateLabel?.stringValue = "⚡ Updating ChargePlan…"
            updateLabel?.textColor = .systemBlue
            updateSubLabel?.stringValue = updateStatusText
            updateActionButton?.title = "Updating…"
            updateActionButton?.isEnabled = false
        } else if let rel = latestRelease, UpdateChecker.isVersion(rel.version, newerThan: ChargePlanVersion) {
            updateLabel?.stringValue = "🎉 Update Available: \(rel.tagName)"
            updateLabel?.textColor = .systemOrange
            updateSubLabel?.stringValue = updateStatusText.isEmpty ? "New version ready to install." : updateStatusText
            updateActionButton?.title = "Update Now"
            updateActionButton?.isEnabled = true
        } else {
            updateLabel?.stringValue = "✓ ChargePlan v\(ChargePlanVersion) (Latest)"
            updateLabel?.textColor = .systemGreen
            updateSubLabel?.stringValue = updateStatusText.isEmpty ? "Up to date (Checked automatically)." : updateStatusText
            updateActionButton?.title = "Check Updates"
            updateActionButton?.isEnabled = true
        }
    }
    
    @objc private func sliderChanged(_ sender: NSSlider) {
        let rounded = Int((sender.doubleValue / 5.0).rounded()) * 5
        let clamped = max(30, min(100, rounded))
        sender.integerValue = clamped
        limitValueLabel?.stringValue = "\(clamped)%"
    }
    
    @objc private func applySliderLimit() {
        let val = limitSlider?.integerValue ?? 50
        applyLimit(val)
    }
    
    @objc private func selectPresetLimit(_ sender: NSMenuItem) {
        applyLimit(sender.tag)
    }
    
    @objc private func selectDriftOption(_ sender: NSMenuItem) {
        let margin = sender.tag
        let cmd = margin > 0 ? "DRIFT on \(margin)" : "DRIFT off"
        sendControl(cmd, failure: "Drift was not changed.")
    }
    
    @objc private func toggleDriftCheckbox(_ sender: NSButton) {
        let on = (sender.state == .on)
        let cmd = "DRIFT \(on ? "on 3" : "off")"
        sendControl(cmd, failure: "Drift was not changed.")
    }
    
    /// Menu presets and the settings slider talk only to the running daemon.
    /// Install and uninstall still ask for an administrator when the user chooses them.
    private func applyLimit(_ limit: Int) {
        let clamped = max(30, min(100, limit))
        limitSlider?.integerValue = clamped
        limitValueLabel?.stringValue = "\(clamped)%"
        sendControl("SET \(clamped)", failure: "Target was not changed.")
    }

    private func sendControl(_ command: String, failure: String) {
        Task.detached { [weak self] in
            let response = UnixSocketClient.send(command)
            let ok = UnixSocketClient.isSuccess(response)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if ok {
                    self.controlNotice = nil
                } else {
                    self.controlNotice = "The background controller did not accept the change. \(failure)"
                    self.controlNoticeUntil = Date().addingTimeInterval(6)
                }
                self.rebuildMenu()
                self.refreshSettingsWindow()
            }
        }
    }
    
    private func bundledCLIBinaryPath() -> String {
        if let resPath = Bundle.main.resourcePath {
            let candidate = "\(resPath)/chargeplan"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return ChargePlanLayout.cliBinary
    }
    
    @objc private func installDaemonAction() {
        let bundled = bundledCLIBinaryPath()
        let daemonBin = ChargePlanLayout.daemonBinary
        let cliBin = ChargePlanLayout.cliBinary
        let cmd = "mkdir -p \(ChargePlanLayout.cliDirectory) '\(ChargePlanLayout.supportDirectory)' && install -m 755 '\(bundled)' '\(daemonBin)' && install -m 755 '\(bundled)' \(cliBin) && xattr -cr '\(daemonBin)' \(cliBin) 2>/dev/null || true && codesign --force --sign - '\(daemonBin)' \(cliBin) 2>/dev/null || true && \(cliBin) install"
        let script = "do shell script \"\(cmd)\" with administrator privileges"
        _ = Shell.run("/usr/bin/osascript", ["-e", script])
        
        Thread.sleep(forTimeInterval: 0.5)
        rebuildMenu()
        refreshSettingsWindow()
    }
    
    @objc private func uninstallDaemonAction() {
        let cmd = "\(ChargePlanLayout.cliBinary) uninstall && rm -rf '\(ChargePlanLayout.supportDirectory)' '\(ChargePlanLayout.legacySupportDirectory)' \(ChargePlanLayout.cliBinary) \(ChargePlanLayout.socketPath) \(ChargePlanLayout.legacySocketPath)"
        let script = "do shell script \"\(cmd)\" with administrator privileges"
        _ = Shell.run("/usr/bin/osascript", ["-e", script])
        
        rebuildMenu()
        refreshSettingsWindow()
    }
    
    private func isLaunchAtLoginEnabled() -> Bool {
        return FileManager.default.fileExists(atPath: launchAgentPath)
    }
    
    private func setLaunchAtLogin(_ enabled: Bool) {
        let fm = FileManager.default
        if enabled {
            let parent = (launchAgentPath as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
            let execPath = Bundle.main.executablePath ?? "\(ChargePlanLayout.appBundle)/Contents/MacOS/ChargePlanApp"
            let plist = ChargePlanLayout.appLaunchAgentXML(executable: execPath)
            try? plist.write(toFile: launchAgentPath, atomically: true, encoding: .utf8)
        } else {
            try? fm.removeItem(atPath: launchAgentPath)
        }
    }
    
    @objc private func toggleLaunchAtLogin() {
        setLaunchAtLogin(!isLaunchAtLoginEnabled())
        rebuildMenu()
        refreshSettingsWindow()
    }
    
    private func checkUpdateSilently(force: Bool = false) async {
        if let info = await UpdateChecker.checkForUpdate(currentVersion: ChargePlanVersion, force: force) {
            await MainActor.run {
                self.latestRelease = info
                self.rebuildMenu()
                self.refreshSettingsWindow()
            }
        }
    }
    
    @objc private func updateActionButtonClicked() {
        if let release = latestRelease, UpdateChecker.isVersion(release.version, newerThan: ChargePlanVersion) {
            triggerAppUpdate()
        } else {
            manualCheckUpdate()
        }
    }
    
    @objc private func triggerAppUpdate() {
        startRefreshSpinner(for: 15.0)
        showSettingsWindow()
        guard let release = latestRelease, UpdateChecker.isVersion(release.version, newerThan: ChargePlanVersion) else { return }
        guard let dmgUrl = URL(string: release.dmgUrl) else { return }
        
        isUpdatingApp = true
        updateStatusText = "Downloading update disk image…"
        refreshSettingsWindow()
        
        Task { [weak self] in
            guard let self = self else { return }
            do {
                try await UpdateChecker.installAppUpdate(dmgUrl: dmgUrl, relaunch: true) { [weak self] step in
                    Task { @MainActor in
                        self?.updateStatusText = step
                        self?.refreshSettingsWindow()
                    }
                }
            } catch {
                await MainActor.run {
                    self.isUpdatingApp = false
                    self.updateStatusText = "Update failed: \(error.localizedDescription)"
                    self.refreshSettingsWindow()
                }
            }
        }
    }
    
    @objc private func menuCheckForUpdates() {
        manualCheckUpdate(showAlertIfUpToDate: true)
    }
    
    @objc private func manualCheckUpdate() {
        manualCheckUpdate(showAlertIfUpToDate: true)
    }
    
    private func manualCheckUpdate(showAlertIfUpToDate: Bool = false) {
        updateStatusText = "Checking GitHub…"
        updateActionButton?.isEnabled = false
        refreshSettingsWindow()
        Task {
            let info = await UpdateChecker.checkForUpdate(currentVersion: ChargePlanVersion, force: true)
            await MainActor.run {
                self.latestRelease = info
                self.updateActionButton?.isEnabled = true
                let formatter = DateFormatter()
                formatter.timeStyle = .short
                let timeStr = formatter.string(from: Date())
                
                if let inf = info, UpdateChecker.isVersion(inf.version, newerThan: ChargePlanVersion) {
                    self.updateStatusText = "New release found: \(inf.tagName)"
                    self.rebuildMenu()
                    self.refreshSettingsWindow()
                    self.showSettingsWindow()
                } else {
                    self.updateStatusText = "✓ Up to date (checked at \(timeStr))"
                    self.rebuildMenu()
                    self.refreshSettingsWindow()
                    if showAlertIfUpToDate {
                        let alert = NSAlert()
                        alert.messageText = "ChargePlan is Up to Date"
                        alert.informativeText = "Version \(ChargePlanVersion) is currently the newest version available."
                        alert.alertStyle = .informational
                        alert.addButton(withTitle: "OK")
                        alert.runModal()
                    }
                }
            }
        }
    }
    
    // MARK: - NSWindowDelegate & Fast Telemetry
    func windowDidBecomeKey(_ notification: Notification) {
        startFastTelemetryTimer()
    }
    
    func windowWillClose(_ notification: Notification) {
        stopFastTelemetryTimer()
    }
    
    func windowDidMiniaturize(_ notification: Notification) {
        stopFastTelemetryTimer()
    }
    
    func windowDidDeminiaturize(_ notification: Notification) {
        startFastTelemetryTimer()
    }
    
    private func startFastTelemetryTimer() {
        guard windowTelemetryTimer == nil else { return }
        refreshSettingsWindow(forceFreshHardware: true)
        windowTelemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let win = self.settingsWindow, win.isVisible, !win.isMiniaturized else {
                    self?.stopFastTelemetryTimer()
                    return
                }
                self.refreshSettingsWindow(forceFreshHardware: true)
                self.updateMenuBarTitleOnly()
            }
        }
    }
    
    private func stopFastTelemetryTimer() {
        windowTelemetryTimer?.invalidate()
        windowTelemetryTimer = nil
    }
    
    private func menuBarSymbol(for status: BatteryStatus) -> String {
        if status.isCharging || status.amperageMA > 50 {
            return "⚡"
        }
        if status.isACConnected {
            return "🔌"
        }
        return "🔋"
    }
    
    private func updateMenuBarTitleOnly() {
        let status = monitor.getCurrentStatus(maxAge: 0.25)
        let cfg = ConfigManager.shared.load()
        applyMenuBarTitle(percent: status.percent, target: cfg.targetLimit, status: status)
    }
    
    /// Orange while plugged in above the saved setpoint or on an underpowered (<20W / 5V) adapter.
    private func applyMenuBarTitle(percent: Int, target: Int, status: BatteryStatus, daemonRunning: Bool? = nil) {
        let adp = status.adapter
        let isRunning = daemonRunning ?? self.lastDaemonRunning
        applyMenuBarSummary(
            symbol: isRunning ? menuBarSymbol(for: status) : "❗",
            percent: percent,
            target: target,
            isACConnected: status.isACConnected,
            adapterWatts: adp.isConnected && adp.watts > 0 ? adp.watts : nil,
            adapterUnderpowered: adp.isUnderpoweredForColdBoot,
            drpRoleReversed: adp.isDRPRoleReversed,
            daemonRunning: isRunning
        )
    }

    private func applyMenuBarSummary(
        symbol: String,
        percent: Int,
        target: Int,
        isACConnected: Bool,
        adapterWatts: Int? = nil,
        adapterUnderpowered: Bool = false,
        drpRoleReversed: Bool = false,
        daemonRunning: Bool = true
    ) {
        guard let button = statusItem.button else { return }
        let inGrace = !daemonRunning && Date() < startupGraceUntil
        let showSpinner = isRefreshingStatus || isAutoSyncingDaemon || inGrace
        let displaySymbol = showSpinner
            ? Self.spinnerFrames[spinnerIndex % Self.spinnerFrames.count]
            : (daemonRunning ? symbol : "❗")
        let wattsSuffix: String
        if drpRoleReversed {
            wattsSuffix = " · ⚠️ DRP"
        } else if isACConnected, let w = adapterWatts, w > 0 {
            wattsSuffix = adapterUnderpowered ? " · \(w)W ⚠️" : " · \(w)W"
        } else {
            wattsSuffix = ""
        }
        let title = "\(displaySymbol) \(percent)% → \(target)%\(wattsSuffix)"
        let highlightOrange = (!daemonRunning && !showSpinner) || drpRoleReversed || (isACConnected && percent > target) || (isACConnected && adapterUnderpowered)
        let nextRender = MenuBarRenderState(title: title, isHighlightedOrange: highlightOrange)
        guard lastMenuBarRender != nextRender else { return }
        lastMenuBarRender = nextRender

        let color: NSColor = highlightOrange ? .systemOrange : .labelColor
        let font = button.font ?? NSFont.menuBarFont(ofSize: 0)
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: color,
            .font: font
        ])
    }

    private func startRefreshSpinner(for duration: TimeInterval) {
        isRefreshingStatus = true
        if spinnerTimer == nil {
            spinnerTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRefreshingStatus else { return }
                    self.spinnerIndex = (self.spinnerIndex + 1) % Self.spinnerFrames.count
                    self.updateMenuBarTitleOnly()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, !self.isAutoSyncingDaemon else { return }
            self.stopRefreshSpinner()
        }
    }

    private func stopRefreshSpinner() {
        isRefreshingStatus = false
        spinnerTimer?.invalidate()
        spinnerTimer = nil
        updateMenuBarTitleOnly()
    }

    @objc private func quitApp() {
        if adapterNotifyToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(adapterNotifyToken)
            adapterNotifyToken = NOTIFY_TOKEN_INVALID
        }
        if powerSourceNotifyToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(powerSourceNotifyToken)
            powerSourceNotifyToken = NOTIFY_TOKEN_INVALID
        }
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { ChargePlanAppDelegate() }
app.delegate = delegate
app.run()
