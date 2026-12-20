import XCTest
@testable import ChargePlanCore

final class ChargePlanTests: XCTestCase {
    func testBatteryMonitor() {
        let monitor = BatteryMonitor()
        let status = monitor.getCurrentStatus()
        XCTAssertGreaterThanOrEqual(status.percent, 0)
        XCTAssertLessThanOrEqual(status.percent, 100)
        XCTAssertGreaterThanOrEqual(status.exactPercent, 0.0)
        XCTAssertLessThanOrEqual(status.exactPercent, 100.0)
        XCTAssertFalse(status.serialNumber.isEmpty)
    }
    
    func testConfigManager() {
        let cfg = GovernorConfig.default
        XCTAssertEqual(cfg.targetLimit, 50)
        XCTAssertTrue(cfg.driftEnabled)
        XCTAssertEqual(cfg.driftMargin, 3)
        // Backwards compatibility alias
        XCTAssertTrue(cfg.deadbandEnabled)
        XCTAssertEqual(cfg.deadbandDelta, 3)
    }
    
    func testGovernorInitialization() {
        let governor = AIGovernor()
        let report = governor.getCombinedReport()
        XCTAssertNotNil(report["battery"])
        XCTAssertNotNil(report["governor"])
    }
    
    func testConfigSerialization() throws {
        let cfg = GovernorConfig(
            targetLimit: 80,
            driftEnabled: false,
            driftMargin: 5,
            thermalProtectionEnabled: true,
            autoServerMode: false,
            pollIntervalSeconds: 10.0
        )
        let data = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(GovernorConfig.self, from: data)
        XCTAssertEqual(decoded.targetLimit, 80)
        XCTAssertFalse(decoded.driftEnabled)
        XCTAssertEqual(decoded.driftMargin, 5)
        // Backwards compatibility alias
        XCTAssertFalse(decoded.deadbandEnabled)
        XCTAssertEqual(decoded.deadbandDelta, 5)
    }
    
    func testLegacyDeadbandConfigDecoding() throws {
        let legacyJson = """
        {
            "targetLimit": 60,
            "deadbandEnabled": true,
            "deadbandDelta": 4,
            "thermalProtectionEnabled": true,
            "autoServerMode": true,
            "pollIntervalSeconds": 5.0
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(GovernorConfig.self, from: legacyJson)
        XCTAssertEqual(decoded.targetLimit, 60)
        XCTAssertTrue(decoded.driftEnabled)
        XCTAssertEqual(decoded.driftMargin, 4)
    }
    
    func testSMCParamStructLayout() {
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.size, 80)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.stride, 80)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.key), 0)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.vers), 4)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.pLimitData), 12)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.keyInfo), 28)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.result), 40)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.status), 41)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.data8), 42)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.data32), 44)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \.bytes), 48)
    }
    
    func testUpdateSemverComparison() {
        XCTAssertEqual(UpdateChecker.compareVersion("0.2.0", "0.2.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compareVersion("0.3.0", "0.2.0"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersion("0.2.0", "0.3.0"), .orderedAscending)
        XCTAssertEqual(UpdateChecker.compareVersion("v1.0.0", "0.9.9"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersion("0.2.1", "0.2.0"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersion("0.2", "0.2.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compareVersion("1.0.0", "v1.0.0"), .orderedSame)
        
        XCTAssertTrue(UpdateChecker.isVersion("0.3.0", newerThan: "0.2.0"))
        XCTAssertFalse(UpdateChecker.isVersion("0.2.0", newerThan: "0.2.0"))
        XCTAssertFalse(UpdateChecker.isVersion("0.1.9", newerThan: "0.2.0"))
    }
    
    func testReleaseInfoSerialization() throws {
        let info = ReleaseInfo(
            version: "0.4.3",
            tagName: "v0.4.3",
            title: "ChargePlan 0.4.3",
            releaseNotes: "Feature update",
            htmlUrl: "https://github.com/wixe/chargeplan/releases/tag/v0.4.3",
            dmgUrl: "https://github.com/wixe/chargeplan/raw/main/dist/ChargePlan.dmg",
            binaryUrl: "https://raw.githubusercontent.com/wixe/chargeplan/main/bin/chargeplan",
            isNewer: true
        )
        let data = try JSONEncoder().encode(info)
        let decoded = try JSONDecoder().decode(ReleaseInfo.self, from: data)
        XCTAssertEqual(decoded.version, "0.4.3")
        XCTAssertEqual(decoded.tagName, "v0.4.3")
        XCTAssertTrue(decoded.isNewer)
    }
    
    func testPowerdSocParsing() {
        let sample = """
        Battery level limits:
        (
                {
                chargeSocLimitSoc = 80;
                chargeSocLimitReason = manualChargeLimit;
            },
                {
                chargeSocLimitSoc = 50;
            }
        )
        """
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits(sample), [80, 50])
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits("No battery level limits set\n"), [])
        let crowded = "chargeSocLimitOwner = 71566; chargeSocLimitSoc = 50; chargeSocLimitDrain = 1;"
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits(crowded), [50])
        let live = """
        (
                {
                Terminated = 0;
                chargeSocLimitNoChargeToFull = 0;
                chargeSocLimitSoc = 50;
            },
                {
                Terminated = 0;
                chargeSocLimitNoChargeToFull = 1;
                chargeSocLimitSoc = 80;
            }
        )
        """
        let records = HardwareBackend.parsePowerdSocLimitRecords(live)
        XCTAssertEqual(records.map(\.soc), [50, 80])
        XCTAssertFalse(records[0].noChargeToFull)
        XCTAssertTrue(records[1].noChargeToFull)
        XCTAssertFalse(records[0].terminated)
    }
    
    func testReportOmitsKickFields() {
        let governor = AIGovernor()
        let report = governor.getCombinedReport()
        guard let gov = report["governor"] as? [String: Any] else {
            XCTFail("Missing governor dictionary")
            return
        }
        XCTAssertNotNil(gov["enforced_soc"])
        XCTAssertNil(gov["kick_count"])
        XCTAssertNil(gov["last_kick_percent"])
        XCTAssertNil(gov["kick_cooldown_seconds"])
    }
    
    func testLegacyKickConfigKeysAreIgnored() throws {
        let json = """
        {"targetLimit":50,"driftEnabled":true,"driftMargin":3,"thermalProtectionEnabled":true,"autoServerMode":true,"pollIntervalSeconds":5,"kickCooldownSeconds":12,"kickDwellSeconds":8}
        """.data(using: .utf8)!
        let cfg = try JSONDecoder().decode(GovernorConfig.self, from: json)
        XCTAssertEqual(cfg.targetLimit, 50)
        XCTAssertEqual(cfg.driftMargin, 3)
        let encoded = try JSONEncoder().encode(cfg)
        let obj = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        XCTAssertNil(obj?["kickCooldownSeconds"])
        XCTAssertNil(obj?["kickDwellSeconds"])
    }
    
    func testSailingConfigKeysStillDecode() throws {
        let json = """
        {"targetLimit":70,"sailingEnabled":false,"sailingDelta":2,"thermalProtectionEnabled":true,"autoServerMode":true,"pollIntervalSeconds":5}
        """.data(using: .utf8)!
        let cfg = try JSONDecoder().decode(GovernorConfig.self, from: json)
        XCTAssertEqual(cfg.targetLimit, 70)
        XCTAssertFalse(cfg.driftEnabled)
        XCTAssertEqual(cfg.driftMargin, 2)
    }
    
    func testDaemonPlistUsesCurrentLabel() {
        let xml = ChargePlanLayout.daemonPlistXML(program: ChargePlanLayout.daemonBinary)
        XCTAssertTrue(xml.contains("<string>\(ChargePlanLayout.daemonLabel)</string>"))
        XCTAssertTrue(xml.contains("<string>\(ChargePlanLayout.daemonBinary)</string>"))
        XCTAssertTrue(xml.contains("<key>KeepAlive</key>"))
        XCTAssertFalse(xml.contains("chargecap"))
    }
    
    func testAppLaunchAgentStaysInBackground() {
        let xml = ChargePlanLayout.appLaunchAgentXML(executable: "\(ChargePlanLayout.appBundle)/Contents/MacOS/ChargePlanApp")
        XCTAssertTrue(xml.contains(ChargePlanLayout.appLabel))
        XCTAssertTrue(xml.contains("--background"))
    }
    
    func testChargeReportShape() {
        let batt = BatteryStatus(
            percent: 60,
            exactPercent: 60.2,
            isCharging: false,
            isACConnected: true,
            isFullyCharged: false,
            cycleCount: 10,
            voltageMV: 11000,
            amperageMA: 0,
            wattageW: 0,
            designCapacityMAh: 4000,
            fullChargeCapacityMAh: 3800,
            remainingCapacityMAh: 2200,
            nominalCapacityMAh: 3900,
            healthPercent: 95,
            timeRemainingMinutes: 100,
            serialNumber: "TEST",
            thermalState: "Nominal"
        )
        let report = ChargeReport.dictionary(
            battery: batt,
            config: .default,
            state: .initial,
            backend: "test",
            enforcedSoc: 60
        )
        let gov = report["governor"] as? [String: Any]
        XCTAssertEqual(gov?["enforced_soc"] as? Int, 60)
        XCTAssertEqual(gov?["version"] as? String, ChargePlanVersion)
        XCTAssertEqual(gov?["deadband_enabled"] as? Bool, true)
        XCTAssertNil(gov?["kick_count"])
    }
    
    func testShellEcho() {
        let result = Shell.run("/bin/echo", ["chargeplan"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.output, "chargeplan\n")
    }
    
    func testSignedBinaryRejectsTinySource() throws {
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("cp-tiny-\(UUID().uuidString)")
        try Data("nope".utf8).write(to: src)
        defer { try? FileManager.default.removeItem(at: src) }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("cp-dest-\(UUID().uuidString)")
        XCTAssertFalse(SignedBinary.install(from: src.path, to: dest.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertEqual(SignedBinary.byteCount(src.path), 4)
    }

    func testPowerdSocParsingFiltersTerminatedRecordsAndBounds() {
        let samoSample = """
        Battery level limits:
        (
            {
                Terminated = 0;
                chargeSocLimitDrain = 1;
                chargeSocLimitIsEOC = 1;
                chargeSocLimitNoChargeToFull = 0;
                chargeSocLimitOwner = 69998;
                chargeSocLimitReason = manualChargeLimit;
                chargeSocLimitSoc = 77;
            },
            {
                Terminated = 1;
                chargeSocLimitDrain = 1;
                chargeSocLimitIsEOC = 0;
                chargeSocLimitNoChargeToFull = 0;
                chargeSocLimitOwner = 663;
                chargeSocLimitReason = optimizedBatteryCharging;
                chargeSocLimitSoc = 80;
            },
            {
                Terminated = 0;
                chargeSocLimitDrain = 1;
                chargeSocLimitIsEOC = 1;
                chargeSocLimitNoChargeToFull = 0;
                chargeSocLimitOwner = 0;
                chargeSocLimitReason = manualChargeLimit;
                chargeSocLimitSoc = 77;
            }
        )
        """
        let allRecords = HardwareBackend.parsePowerdSocLimitRecords(samoSample)
        XCTAssertEqual(allRecords.map(\.soc), [77, 80, 77])
        XCTAssertEqual(allRecords.map(\.terminated), [false, true, false])
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits(samoSample), [77, 77])
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits(samoSample).max(), 77)

        let allTerminated = "{ Terminated = 1; chargeSocLimitSoc = 80; }"
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits(allTerminated), [])
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits(""), [])
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits("{ chargeSocLimitSoc = 0; }"), [])
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits("{ chargeSocLimitSoc = 101; }"), [])
        XCTAssertEqual(HardwareBackend.parsePowerdSocLimits("{ chargeSocLimitSoc = 1000; }"), [])
    }

    func testFunctionalGovernorPolicyTransitions() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cfg = GovernorConfig(
            targetLimit: 50,
            driftEnabled: true,
            driftMargin: 3,
            thermalProtectionEnabled: true,
            autoServerMode: true,
            pollIntervalSeconds: 5.0
        )

        func makeBattery(
            percent: Int,
            isCharging: Bool = false,
            isAC: Bool = true,
            amperage: Int = 0,
            thermal: String = "Nominal"
        ) -> BatteryStatus {
            BatteryStatus(
                percent: percent,
                exactPercent: Double(percent),
                isCharging: isCharging,
                isACConnected: isAC,
                isFullyCharged: percent >= 100,
                cycleCount: 50,
                voltageMV: 12000,
                amperageMA: amperage,
                wattageW: Double(amperage) * 12.0 / 1000.0,
                designCapacityMAh: 4382,
                fullChargeCapacityMAh: 4000,
                remainingCapacityMAh: percent * 40,
                nominalCapacityMAh: 4100,
                healthPercent: 91.3,
                timeRemainingMinutes: -1,
                serialNumber: "TEST-SN",
                thermalState: thermal,
                timestamp: now
            )
        }

        // 1. Steady-state hold on Native PowerUI when enforced == 77 (above 50% target) emits zero writes
        let mem77 = CeilingMemory(lowWater: 77, chargeCatch: nil, lastRequestedCeiling: 77, lastReassertAt: now.addingTimeInterval(-120))
        let holdStep = GovernorPolicy.evaluate(
            config: cfg,
            diskConfig: cfg,
            state: .initial,
            memory: mem77,
            battery: makeBattery(percent: 77),
            powerd: PowerdSnapshot(enforcedSoc: 77, reportedNoCeiling: false),
            usesNativePowerUI: true,
            now: now
        )
        XCTAssertEqual(holdStep.effects, [])
        XCTAssertEqual(holdStep.state.activeTarget, 77)
        XCTAssertTrue(holdStep.state.isChargingInhibited)

        // 2. Unplugged drift lowers lowWater from 77 -> 72 without publishing to powerd
        let unpluggedStep = GovernorPolicy.evaluate(
            config: cfg,
            diskConfig: cfg,
            state: holdStep.state,
            memory: holdStep.memory,
            battery: makeBattery(percent: 72, isAC: false, amperage: -600),
            powerd: PowerdSnapshot(enforcedSoc: nil, reportedNoCeiling: true),
            usesNativePowerUI: true,
            now: now.addingTimeInterval(30)
        )
        XCTAssertEqual(unpluggedStep.effects, [])
        XCTAssertEqual(unpluggedStep.memory.lowWater, 72)
        XCTAssertEqual(unpluggedStep.state.activeTarget, 72)

        // 3. Charging above target arms +1% chargeCatch and publishes immediately when powerd differs
        let catchStep = GovernorPolicy.evaluate(
            config: cfg,
            diskConfig: cfg,
            state: unpluggedStep.state,
            memory: unpluggedStep.memory,
            battery: makeBattery(percent: 72, isCharging: true, isAC: true, amperage: 900),
            powerd: PowerdSnapshot(enforcedSoc: 80, reportedNoCeiling: false),
            usesNativePowerUI: true,
            now: now.addingTimeInterval(60)
        )
        XCTAssertEqual(catchStep.memory.chargeCatch, 73)
        XCTAssertEqual(catchStep.effects, [.publishCeiling(limit: 73, delta: 3, force: false)])

        // 4. Thermal throttling inhibits charging once and recovers on Nominal
        let hotStep = GovernorPolicy.evaluate(
            config: cfg,
            diskConfig: cfg,
            state: .initial,
            memory: .initial,
            battery: makeBattery(percent: 45, isCharging: true, isAC: true, amperage: 1200, thermal: "Serious (Throttled)"),
            powerd: PowerdSnapshot(enforcedSoc: 50, reportedNoCeiling: false),
            usesNativePowerUI: true,
            now: now
        )
        XCTAssertTrue(hotStep.state.isThermalThrottled)
        XCTAssertEqual(hotStep.effects, [.setChargingInhibited(true)])
    }

    func testISO8601FormatAndSocketIPCEdgeCases() {
        XCTAssertEqual(ChargeReport.formatISO8601(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00Z")

        let sockPath = "/tmp/cp-ipc-\(UUID().uuidString.prefix(8)).sock"
        let governor = AIGovernor()
        let server = UnixSocketServer(socketPath: sockPath, governor: governor)
        server.start()
        defer { server.stop() }
        Thread.sleep(forTimeInterval: 0.05)

        let statusResp = UnixSocketClient.send("STATUS", socketPath: sockPath)
        XCTAssertNotNil(statusResp)
        XCTAssertTrue(statusResp?.contains("\"governor\"") == true)

        let badLimit = UnixSocketClient.send("SET 10", socketPath: sockPath)
        XCTAssertFalse(UnixSocketClient.isSuccess(badLimit))

        let highLimit = UnixSocketClient.send("SET 105", socketPath: sockPath)
        XCTAssertFalse(UnixSocketClient.isSuccess(highLimit))

        let unknown = UnixSocketClient.send("BOGUS_CMD", socketPath: sockPath)
        XCTAssertTrue(unknown?.contains("Unknown command") == true)

        XCTAssertNil(UnixSocketClient.send("STATUS", socketPath: "/tmp/cp-nonexistent-\(UUID().uuidString.prefix(8)).sock"))
    }

    func testPowerAdapterTelemetryParsing70WUSBPDvs8WStrip() {
        // 1. 70W Anker 20V USB-PD brick (sasa profile)
        let sasaDict: [String: Any] = [
            "AdapterDetails": [
                "IsWireless": false,
                "AdapterVoltage": 20000,
                "AdapterPowerTier": 2,
                "Watts": 70,
                "UsbHvcHvcIndex": 3,
                "Current": 3500,
                "PMUConfiguration": 2400,
                "Description": "pd charger",
                "UsbHvcMenu": [
                    ["Index": 0, "MaxCurrent": 3000, "MaxVoltage": 5000],
                    ["Index": 1, "MaxCurrent": 3000, "MaxVoltage": 9000],
                    ["Index": 2, "MaxCurrent": 3000, "MaxVoltage": 15000],
                    ["Index": 3, "MaxCurrent": 3500, "MaxVoltage": 20000]
                ]
            ],
            "PowerDistribution": [
                "IPDInputPower": 48000,
                "IPDInputVoltage": 20000,
                "IPDInputCurrent": 2400
            ],
            "ChargerData": [
                "PMUConfigured": 2320,
                "SlowChargingReason": 0
            ],
            "PowerTelemetryData": [
                "SystemVoltageIn": 19834,
                "SystemCurrentIn": 160,
                "SystemPowerIn": 3184,
                "SystemLoad": 3184
            ],
            "FedDetails": [
                ["FedExternalConnected": 0, "FedVendorID": 0, "FedProductID": 0],
                ["FedExternalConnected": 1, "FedVendorID": 10522, "FedProductID": 9029, "FedPdSpecRevision": 2, "FedDualRolePower": 0]
            ]
        ]

        let pd70 = PowerAdapterTelemetry.parse(fromSmartBatteryDict: sasaDict, isACConnected: true)
        XCTAssertTrue(pd70.isConnected)
        XCTAssertEqual(pd70.kind, .usbCPDHighVoltage)
        XCTAssertEqual(pd70.watts, 70)
        XCTAssertEqual(pd70.negotiatedVoltageMV, 20000)
        XCTAssertEqual(pd70.negotiatedCurrentMA, 3500)
        XCTAssertEqual(pd70.activePDOIndex, 3)
        XCTAssertEqual(pd70.pdoMenu.count, 4)
        XCTAssertEqual(pd70.portNumber, 2)
        XCTAssertEqual(pd70.vendorName, "Anker")
        XCTAssertEqual(pd70.usbIDTag, "Anker 291a:2345")
        XCTAssertFalse(pd70.isUnderpoweredForColdBoot)
        XCTAssertFalse(pd70.hasSevereVoltageSag)
        XCTAssertTrue(pd70.pdoMenuSummary.contains("▸ [20V/3.5A (70W)]*"))

        // 2. 8W 5V plain USB-C power strip sagging to 4.55V (samo profile)
        let samoDict: [String: Any] = [
            "AdapterDetails": [
                "IsWireless": false,
                "AdapterVoltage": 5000,
                "AdapterPowerTier": 1,
                "Watts": 8,
                "UsbHvcHvcIndex": 0,
                "Current": 1600,
                "PMUConfiguration": 1600,
                "Description": "pd charger",
                "UsbHvcMenu": [
                    ["Index": 0, "MaxCurrent": 1600, "MaxVoltage": 5000]
                ]
            ],
            "PowerDistribution": [
                "IPDInputPower": 8000,
                "IPDInputVoltage": 5000,
                "IPDInputCurrent": 1600
            ],
            "ChargerData": [
                "PMUConfigured": 1520,
                "SlowChargingReason": 0
            ],
            "PowerTelemetryData": [
                "SystemVoltageIn": 4551,
                "SystemCurrentIn": 705,
                "SystemPowerIn": 3458,
                "SystemLoad": 3458
            ],
            "FedDetails": [
                ["FedExternalConnected": 0],
                ["FedExternalConnected": 1, "FedVendorID": 1406, "FedProductID": 8195, "FedPdSpecRevision": 2, "FedDualRolePower": 1]
            ]
        ]

        let strip8W = PowerAdapterTelemetry.parse(fromSmartBatteryDict: samoDict, isACConnected: true)
        XCTAssertTrue(strip8W.isConnected)
        XCTAssertEqual(strip8W.kind, .usbC5VHubLowPower)
        XCTAssertEqual(strip8W.watts, 8)
        XCTAssertEqual(strip8W.negotiatedVoltageMV, 5000)
        XCTAssertEqual(strip8W.negotiatedCurrentMA, 1600)
        XCTAssertTrue(strip8W.isUnderpoweredForColdBoot)
        XCTAssertTrue(strip8W.hasSevereVoltageSag)
        XCTAssertEqual(strip8W.voltageSagMV, 449)
        XCTAssertTrue(strip8W.contractHeadline.contains("⚠️"))
        XCTAssertTrue(strip8W.pdoMenuSummary.contains("5V-only"))

        // 3. Disconnected state preserves system load cleanly (no FedPortPowerRole == 1)
        let unplugged = PowerAdapterTelemetry.parse(fromSmartBatteryDict: samoDict, isACConnected: false)
        XCTAssertFalse(unplugged.isConnected)
        XCTAssertEqual(unplugged.kind, .disconnected)
        XCTAssertEqual(unplugged.systemLoadMW, 3458)
        XCTAssertFalse(unplugged.isDRPRoleReversed)

        // 4. DRP Hub Power-Role Reversal (Mac stuck in Source role: FedPortPowerRole == 1)
        let drpReversedDict: [String: Any] = [
            "PowerTelemetryData": ["SystemLoad": 2060],
            "FedDetails": [
                ["FedExternalConnected": 0, "FedDualRolePower": 0, "FedPortPowerRole": 0],
                [
                    "FedExternalConnected": 1,
                    "FedDualRolePower": 1,
                    "FedPortPowerRole": 1,
                    "FedVendorID": 1406,
                    "FedProductID": 8195
                ]
            ]
        ]
        let reversed = PowerAdapterTelemetry.parse(fromSmartBatteryDict: drpReversedDict, isACConnected: false)
        XCTAssertFalse(reversed.isConnected)
        XCTAssertTrue(reversed.isDRPRoleReversed)
        XCTAssertTrue(reversed.isDualRolePort)
        XCTAssertEqual(reversed.portNumber, 2)
        XCTAssertEqual(reversed.usbIDTag, "057e:2003")
        XCTAssertEqual(reversed.compactMenuBarBadge, "⚠️DRP")
        XCTAssertTrue(reversed.contractHeadline.contains("DRP Hub Power-Role Reversed"))
        XCTAssertTrue(reversed.menuBarSubmenuTitle.contains("DRP Reversed"))
        XCTAssertEqual(reversed.reportDictionary["drp_role_reversed"] as? Bool, true)
    }
}
