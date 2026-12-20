import Foundation

/// Single USB Power Delivery (HVC) Source Capability profile advertised by the attached charger.
public struct PowerPDOProfile: Codable, Equatable, Sendable {
    public let index: Int
    public let maxVoltageMV: Int
    public let maxCurrentMA: Int

    public init(index: Int, maxVoltageMV: Int, maxCurrentMA: Int) {
        self.index = index
        self.maxVoltageMV = maxVoltageMV
        self.maxCurrentMA = maxCurrentMA
    }

    public var watts: Double {
        guard maxVoltageMV > 0, maxCurrentMA > 0 else { return 0.0 }
        return Double(maxVoltageMV) * Double(maxCurrentMA) / 1_000_000.0
    }

    public var roundedWatts: Int {
        Int(watts.rounded())
    }

    public func formattedTag(isSelected: Bool) -> String {
        let volts = Double(maxVoltageMV) / 1000.0
        let amps = Double(maxCurrentMA) / 1000.0
        let vText = (maxVoltageMV % 1000 == 0)
            ? "\(maxVoltageMV / 1000)V"
            : String(format: "%.1fV", volts)
        let aText = String(format: "%.2gA", amps)
        let base = "\(vText)/\(aText) (\(roundedWatts)W)"
        return isSelected ? "▸ [\(base)]*" : base
    }

    public func detailedMenuLine(isSelected: Bool) -> String {
        let volts = Double(maxVoltageMV) / 1000.0
        let amps = Double(maxCurrentMA) / 1000.0
        let prefix = isSelected ? "▸ " : "   "
        let suffix = isSelected ? " — Active Contract" : ""
        return String(format: "%@PDO #%d: %.1fV @ %.2fA (%dW)%@", prefix, index, volts, amps, roundedWatts, suffix)
    }

    public var reportDictionary: [String: Any] {
        [
            "index": index,
            "max_voltage_mv": maxVoltageMV,
            "max_current_ma": maxCurrentMA,
            "watts": roundedWatts
        ]
    }
}

/// High-level physical classification of the external power source.
public enum PowerSourceKind: String, Codable, Equatable, Sendable {
    case disconnected = "Disconnected"
    case usbCPDHighVoltage = "USB-C PD Brick"
    case usbCPDHubPassThrough = "USB-C PD Hub / Pass-Through"
    case usbC5VLowPower = "5V USB-C Strip / Port"
    case usbC5VHubLowPower = "5V USB-C Hub / Strip"
    case magSafe = "MagSafe Adapter"
    case legacyUSB = "Legacy 5V USB"
    case wireless = "Wireless Charger"
    case acAdapter = "AC Power Adapter"
}

/// Immutable snapshot of negotiated USB-C PD / MagSafe adapter capabilities and live VBUS telemetry.
/// Parsed purely from `AppleSmartBattery` IORegistry dictionaries with zero extra syscalls.
public struct PowerAdapterTelemetry: Codable, Equatable, Sendable {
    public let isConnected: Bool
    public let kind: PowerSourceKind
    public let rawDescription: String
    public let watts: Int
    public let negotiatedVoltageMV: Int
    public let negotiatedCurrentMA: Int
    public let pmuConfiguredCurrentMA: Int
    public let pmuInputPowerMW: Int
    public let liveInputVoltageMV: Int
    public let liveInputCurrentMA: Int
    public let liveInputPowerMW: Int
    public let systemLoadMW: Int
    public let powerTier: Int
    public let activePDOIndex: Int?
    public let pdoMenu: [PowerPDOProfile]
    public let portNumber: Int?
    public let pdSpecRevision: Int?
    public let isDualRolePort: Bool
    public let vendorID: Int?
    public let productID: Int?
    public let slowChargingReason: Int
    public let isDRPRoleReversed: Bool

    public init(
        isConnected: Bool,
        kind: PowerSourceKind,
        rawDescription: String = "",
        watts: Int = 0,
        negotiatedVoltageMV: Int = 0,
        negotiatedCurrentMA: Int = 0,
        pmuConfiguredCurrentMA: Int = 0,
        pmuInputPowerMW: Int = 0,
        liveInputVoltageMV: Int = 0,
        liveInputCurrentMA: Int = 0,
        liveInputPowerMW: Int = 0,
        systemLoadMW: Int = 0,
        powerTier: Int = 0,
        activePDOIndex: Int? = nil,
        pdoMenu: [PowerPDOProfile] = [],
        portNumber: Int? = nil,
        pdSpecRevision: Int? = nil,
        isDualRolePort: Bool = false,
        vendorID: Int? = nil,
        productID: Int? = nil,
        slowChargingReason: Int = 0,
        isDRPRoleReversed: Bool = false
    ) {
        self.isConnected = isConnected
        self.kind = kind
        self.rawDescription = rawDescription
        self.watts = watts
        self.negotiatedVoltageMV = negotiatedVoltageMV
        self.negotiatedCurrentMA = negotiatedCurrentMA
        self.pmuConfiguredCurrentMA = pmuConfiguredCurrentMA
        self.pmuInputPowerMW = pmuInputPowerMW
        self.liveInputVoltageMV = liveInputVoltageMV
        self.liveInputCurrentMA = liveInputCurrentMA
        self.liveInputPowerMW = liveInputPowerMW
        self.systemLoadMW = systemLoadMW
        self.powerTier = powerTier
        self.activePDOIndex = activePDOIndex
        self.pdoMenu = pdoMenu
        self.portNumber = portNumber
        self.pdSpecRevision = pdSpecRevision
        self.isDualRolePort = isDualRolePort
        self.vendorID = vendorID
        self.productID = productID
        self.slowChargingReason = slowChargingReason
        self.isDRPRoleReversed = isDRPRoleReversed
    }

    public static let disconnected = PowerAdapterTelemetry(isConnected: false, kind: .disconnected)

    /// True when attached to a 5V-only or sub-20W source that cannot sustain Mac peaks or 0% dead-battery boot.
    public var isUnderpoweredForColdBoot: Bool {
        guard isConnected else { return false }
        if negotiatedVoltageMV > 0 && negotiatedVoltageMV < 9000 { return true }
        if watts > 0 && watts < 20 { return true }
        return false
    }

    /// Positive millivolt drop from the negotiated contract voltage to live VBUS input voltage.
    public var voltageSagMV: Int? {
        guard isConnected, negotiatedVoltageMV > 0, liveInputVoltageMV > 0 else { return nil }
        return negotiatedVoltageMV - liveInputVoltageMV
    }

    /// True when live VBUS sags more than 6% below negotiated voltage (e.g. <4.70V on a 5V rail).
    public var hasSevereVoltageSag: Bool {
        guard let sag = voltageSagMV, negotiatedVoltageMV > 0 else { return false }
        return Double(sag) / Double(negotiatedVoltageMV) >= 0.06
    }

    public var vendorName: String? {
        guard let vid = vendorID, vid > 0 else { return nil }
        switch vid {
        case 0x05ac: return "Apple"
        case 0x291a: return "Anker"
        case 0x2b89, 0x2ebd: return "UGREEN"
        case 0x2e95: return "Baseus"
        case 0x346d: return "Sharge"
        case 0x050d: return "Belkin"
        case 0x2109: return "VIA Labs"
        case 0x05e3: return "Genesys"
        case 0x0bda: return "Realtek"
        case 0x0451: return "TI"
        case 0x04b4: return "Infineon"
        case 0x18d1: return "Google"
        case 0x413c: return "Dell"
        case 0x17ef: return "Lenovo"
        case 0x04e8: return "Samsung"
        default: return nil
        }
    }

    public var usbIDTag: String? {
        guard let vid = vendorID, vid > 0 else { return nil }
        let hexPair: String
        if let pid = productID, pid > 0 {
            hexPair = String(format: "%04x:%04x", vid, pid)
        } else {
            hexPair = String(format: "%04x", vid)
        }
        if let name = vendorName {
            return "\(name) \(hexPair)"
        }
        return hexPair
    }

    public var pdRevisionLabel: String? {
        guard let rev = pdSpecRevision, rev > 0 else { return nil }
        switch rev {
        case 1: return "PD 1.0"
        case 2: return "PD 2.0"
        case 3: return "PD 3.x"
        default: return "PD v\(rev)"
        }
    }

    public var portAndProtocolSummary: String {
        guard isConnected else { return "Unplugged" }
        var parts: [String] = []
        if let port = portNumber {
            parts.append("Port \(port)")
        }
        if let pd = pdRevisionLabel {
            parts.append(pd)
        }
        if isDualRolePort {
            parts.append("DRP/Hub")
        }
        if let idTag = usbIDTag {
            parts.append(idTag)
        }
        if parts.isEmpty {
            return rawDescription.isEmpty ? kind.rawValue : rawDescription
        }
        return parts.joined(separator: " · ")
    }

    public var compactMenuBarBadge: String? {
        if isDRPRoleReversed { return "⚠️DRP" }
        guard isConnected, watts > 0 else { return nil }
        return "\(watts)W"
    }

    public var menuBarSubmenuTitle: String {
        if isDRPRoleReversed {
            var details: [String] = []
            if let port = portNumber { details.append("Port \(port)") }
            if let idTag = usbIDTag { details.append(idTag) }
            let meta = details.isEmpty ? "" : " (\(details.joined(separator: " · ")))"
            return "⚠️ DRP Reversed: Mac Powering Hub\(meta) — Replug"
        }
        guard isConnected else {
            return "🔋 Power Source: Battery (Unplugged)"
        }
        let volts = Double(negotiatedVoltageMV) / 1000.0
        let amps = Double(negotiatedCurrentMA) / 1000.0
        let badge = isUnderpoweredForColdBoot ? "⚠️" : "🟢"
        let suffix = isUnderpoweredForColdBoot ? " · Low Power" : ""
        if negotiatedVoltageMV > 0 && negotiatedCurrentMA > 0 {
            let vStr = (negotiatedVoltageMV % 1000 == 0) ? "\(negotiatedVoltageMV / 1000)V" : String(format: "%.1fV", volts)
            return String(format: "%@ Source: %dW %@ (%@ · %.2gA%@)", badge, watts, kind.rawValue, vStr, amps, suffix)
        }
        return "\(badge) Source: \(watts)W \(kind.rawValue)\(suffix)"
    }

    public var contractHeadline: String {
        if isDRPRoleReversed {
            var details: [String] = []
            if let port = portNumber { details.append("Port \(port)") }
            if let idTag = usbIDTag { details.append(idTag) }
            let meta = details.isEmpty ? "" : " (\(details.joined(separator: " · ")) — replug USB-C)"
            let loadStr = systemLoadMW > 0 ? String(format: "  •  Mac System Load: %.2fW", Double(systemLoadMW) / 1000.0) : ""
            return "⚠️ DRP Hub Power-Role Reversed — Mac is powering hub!\(meta)\(loadStr)"
        }
        guard isConnected else {
            let loadStr = systemLoadMW > 0 ? String(format: "  •  Mac System Load: %.2fW", Double(systemLoadMW) / 1000.0) : ""
            return "🔋 Disconnected — Running on Battery\(loadStr)"
        }
        let badge = isUnderpoweredForColdBoot ? "⚠️" : "🟢"
        let volts = Double(negotiatedVoltageMV) / 1000.0
        let amps = Double(negotiatedCurrentMA) / 1000.0
        var capPart = ""
        if pmuInputPowerMW > 0 && abs(pmuInputPowerMW - watts * 1000) >= 1000 {
            capPart = String(format: " (PMU Cap %.1fW)", Double(pmuInputPowerMW) / 1000.0)
        } else if isUnderpoweredForColdBoot {
            capPart = " (<20W — Cannot Cold-Boot 0%)"
        }
        let contract = (negotiatedVoltageMV > 0 && negotiatedCurrentMA > 0)
            ? String(format: "%dW %@ — %.1fV @ %.2fA%@", watts, kind.rawValue, volts, amps, capPart)
            : "\(watts)W \(kind.rawValue)\(capPart)"
        let meta = portAndProtocolSummary
        return meta.isEmpty ? "\(badge) \(contract)" : "\(badge) \(contract)  •  \(meta)"
    }

    public var liveRailSummary: String {
        guard isConnected else {
            if systemLoadMW > 0 {
                return String(format: "VBUS In: 0.00V (Offline)  •  Mac System Load: %.2fW", Double(systemLoadMW) / 1000.0)
            }
            return "VBUS In: 0.00V (Offline)"
        }
        var segments: [String] = []
        if liveInputVoltageMV > 0 {
            let vIn = Double(liveInputVoltageMV) / 1000.0
            let pIn = Double(liveInputPowerMW) / 1000.0
            segments.append(String(format: "Live VBUS: %.2fV · %d mA (%.2fW)", vIn, liveInputCurrentMA, pIn))
        }
        if let sag = voltageSagMV {
            let sagVolts = Double(sag) / 1000.0
            let prefix = hasSevereVoltageSag ? "⚠️ Sag: " : "Drop: "
            let sign = sag >= 0 ? "−" : "+"
            segments.append(String(format: "%@%@%.2fV", prefix, sign, abs(sagVolts)))
        }
        if systemLoadMW > 0 {
            segments.append(String(format: "System Load: %.2fW", Double(systemLoadMW) / 1000.0))
        }
        return segments.isEmpty ? "Live VBUS telemetry unavailable" : segments.joined(separator: "  •  ")
    }

    public var pdoMenuSummary: String {
        guard isConnected else {
            return "PDO Menu: Plug in any USB-C cable/brick to inspect negotiated capabilities live"
        }
        guard !pdoMenu.isEmpty else {
            if kind == .magSafe {
                return "Protocol: Apple MagSafe Dedicated Rail"
            }
            return "PDO Menu: None advertised (Fixed 5V Type-C / Legacy USB resistor advertisement)"
        }
        let joined = pdoMenu
            .map { $0.formattedTag(isSelected: $0.index == activePDOIndex) }
            .joined(separator: "  ·  ")
        let hasHV = pdoMenu.contains { $0.maxVoltageMV >= 9000 }
        let suffix = hasHV ? "" : "  (5V-only — no 9V/15V/20V PD)"
        return "PDO Menu: \(joined)\(suffix)"
    }

    public var reportDictionary: [String: Any] {
        var dict: [String: Any] = [
            "connected": isConnected,
            "kind": kind.rawValue,
            "raw_description": rawDescription,
            "watts": watts,
            "negotiated_voltage_mv": negotiatedVoltageMV,
            "negotiated_current_ma": negotiatedCurrentMA,
            "pmu_configured_current_ma": pmuConfiguredCurrentMA,
            "pmu_input_power_mw": pmuInputPowerMW,
            "live_input_voltage_mv": liveInputVoltageMV,
            "live_input_current_ma": liveInputCurrentMA,
            "live_input_power_mw": liveInputPowerMW,
            "system_load_mw": systemLoadMW,
            "power_tier": powerTier,
            "is_dual_role_port": isDualRolePort,
            "drp_role_reversed": isDRPRoleReversed,
            "underpowered_for_cold_boot": isUnderpoweredForColdBoot,
            "severe_voltage_sag": hasSevereVoltageSag,
            "slow_charging_reason": slowChargingReason,
            "pdo_menu": pdoMenu.map(\.reportDictionary)
        ]
        if let activePDOIndex { dict["active_pdo_index"] = activePDOIndex }
        if let portNumber { dict["port_number"] = portNumber }
        if let pdSpecRevision { dict["pd_spec_revision"] = pdSpecRevision }
        if let vendorID { dict["vendor_id"] = vendorID }
        if let productID { dict["product_id"] = productID }
        if let vendorName { dict["vendor_name"] = vendorName }
        if let sag = voltageSagMV { dict["voltage_sag_mv"] = sag }
        return dict
    }

    // MARK: - Pure IORegistry Dictionary Parser

    private static func signedInt(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let num = value as? NSNumber { return Int(truncatingIfNeeded: num.int64Value) }
        return nil
    }

    private static func boolVal(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = signedInt(value) { return n != 0 }
        return nil
    }

    public static func parse(fromSmartBatteryDict dict: [String: Any], isACConnected: Bool) -> PowerAdapterTelemetry {
        let telemetryDict = dict["PowerTelemetryData"] as? [String: Any]
        let rawSystemLoad = max(0, signedInt(telemetryDict?["SystemLoad"]) ?? 0)

        guard isACConnected else {
            // Detect USB-C DRP hub power-role reversal: hub is physically attached (FedExternalConnected == 1),
            // Dual-Role Power (FedDualRolePower == 1), and Mac negotiated as Source (FedPortPowerRole == 1)
            // instead of Sink — leaving the Mac silently draining on battery while powering the hub!
            if let fedArray = dict["FedDetails"] as? [[String: Any]] {
                for (idx, portDict) in fedArray.enumerated() {
                    let extConn = boolVal(portDict["FedExternalConnected"]) ?? false
                    let isDRP = boolVal(portDict["FedDualRolePower"]) ?? false
                    let role = signedInt(portDict["FedPortPowerRole"]) ?? 0
                    if extConn && isDRP && role == 1 {
                        let revRev = signedInt(portDict["FedPdSpecRevision"]).flatMap { $0 > 0 ? $0 : nil }
                        let revVID = signedInt(portDict["FedVendorID"]).flatMap { $0 > 0 ? $0 : nil }
                        let revPID = signedInt(portDict["FedProductID"]).flatMap { $0 > 0 ? $0 : nil }
                        return PowerAdapterTelemetry(
                            isConnected: false,
                            kind: .disconnected,
                            systemLoadMW: rawSystemLoad,
                            portNumber: idx + 1,
                            pdSpecRevision: revRev,
                            isDualRolePort: true,
                            vendorID: revVID,
                            productID: revPID,
                            isDRPRoleReversed: true
                        )
                    }
                }
            }
            return PowerAdapterTelemetry(
                isConnected: false,
                kind: .disconnected,
                systemLoadMW: rawSystemLoad
            )
        }

        let adapterDict: [String: Any] = {
            if let direct = dict["AdapterDetails"] as? [String: Any], !direct.isEmpty {
                return direct
            }
            if let rawList = dict["AppleRawAdapterDetails"] as? [[String: Any]], let first = rawList.first {
                return first
            }
            return [:]
        }()

        let chargerDict = dict["ChargerData"] as? [String: Any]
        let distDict = dict["PowerDistribution"] as? [String: Any]

        let desc = (adapterDict["Description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isWireless = boolVal(adapterDict["IsWireless"]) ?? false
        let watts = max(0, signedInt(adapterDict["Watts"]) ?? 0)
        let negotiatedV = max(0, signedInt(adapterDict["AdapterVoltage"]) ?? signedInt(distDict?["IPDInputVoltage"]) ?? 0)
        let negotiatedI = max(0, signedInt(adapterDict["Current"]) ?? signedInt(distDict?["IPDInputCurrent"]) ?? 0)
        let pmuConfiguredI = max(0, signedInt(chargerDict?["PMUConfigured"]) ?? signedInt(adapterDict["PMUConfiguration"]) ?? 0)
        let pmuInputPower = max(0, signedInt(distDict?["IPDInputPower"]) ?? 0)
        let powerTier = max(0, signedInt(adapterDict["AdapterPowerTier"]) ?? 0)
        let activePDO = signedInt(adapterDict["UsbHvcHvcIndex"])
        let slowReason = max(0, signedInt(chargerDict?["SlowChargingReason"]) ?? 0)

        let liveV = max(0, signedInt(telemetryDict?["SystemVoltageIn"]) ?? 0)
        let liveI = max(0, signedInt(telemetryDict?["SystemCurrentIn"]) ?? 0)
        let liveP = max(0, signedInt(telemetryDict?["SystemPowerIn"]) ?? 0)

        var pdoProfiles: [PowerPDOProfile] = []
        if let rawMenu = adapterDict["UsbHvcMenu"] as? [[String: Any]] {
            pdoProfiles.reserveCapacity(rawMenu.count)
            for (fallbackIdx, entry) in rawMenu.enumerated() {
                let idx = signedInt(entry["Index"]) ?? fallbackIdx
                let maxV = max(0, signedInt(entry["MaxVoltage"]) ?? 0)
                let maxI = max(0, signedInt(entry["MaxCurrent"]) ?? 0)
                if maxV > 0 && maxI > 0 {
                    pdoProfiles.append(PowerPDOProfile(index: idx, maxVoltageMV: maxV, maxCurrentMA: maxI))
                }
            }
            pdoProfiles.sort { $0.index < $1.index }
        }

        var portNumber: Int? = nil
        var pdSpecRev: Int? = nil
        var isDualRole = false
        var vendorID: Int? = nil
        var productID: Int? = nil

        if let fedArray = dict["FedDetails"] as? [[String: Any]] {
            for (idx, portDict) in fedArray.enumerated() {
                if (boolVal(portDict["FedExternalConnected"]) ?? false) {
                    portNumber = idx + 1
                    if let rev = signedInt(portDict["FedPdSpecRevision"]), rev > 0 {
                        pdSpecRev = rev
                    }
                    isDualRole = boolVal(portDict["FedDualRolePower"]) ?? false
                    if let vid = signedInt(portDict["FedVendorID"]), vid > 0 {
                        vendorID = vid
                    }
                    if let pid = signedInt(portDict["FedProductID"]), pid > 0 {
                        productID = pid
                    }
                    break
                }
            }
        }

        let effectiveWatts: Int
        if watts > 0 {
            effectiveWatts = watts
        } else if negotiatedV > 0 && negotiatedI > 0 {
            effectiveWatts = Int((Double(negotiatedV) * Double(negotiatedI) / 1_000_000.0).rounded())
        } else {
            effectiveWatts = 0
        }

        let kind = classifySource(
            description: desc,
            isWireless: isWireless,
            watts: effectiveWatts,
            negotiatedVoltageMV: negotiatedV,
            pdoProfiles: pdoProfiles,
            pdSpecRevision: pdSpecRev,
            isDualRolePort: isDualRole
        )

        return PowerAdapterTelemetry(
            isConnected: true,
            kind: kind,
            rawDescription: desc,
            watts: effectiveWatts,
            negotiatedVoltageMV: negotiatedV,
            negotiatedCurrentMA: negotiatedI,
            pmuConfiguredCurrentMA: pmuConfiguredI,
            pmuInputPowerMW: pmuInputPower,
            liveInputVoltageMV: liveV,
            liveInputCurrentMA: liveI,
            liveInputPowerMW: liveP,
            systemLoadMW: rawSystemLoad,
            powerTier: powerTier,
            activePDOIndex: activePDO,
            pdoMenu: pdoProfiles,
            portNumber: portNumber,
            pdSpecRevision: pdSpecRev,
            isDualRolePort: isDualRole,
            vendorID: vendorID,
            productID: productID,
            slowChargingReason: slowReason
        )
    }

    public static func classifySource(
        description: String,
        isWireless: Bool,
        watts: Int,
        negotiatedVoltageMV: Int,
        pdoProfiles: [PowerPDOProfile],
        pdSpecRevision: Int?,
        isDualRolePort: Bool
    ) -> PowerSourceKind {
        if isWireless { return .wireless }
        let lowerDesc = description.lowercased()
        if lowerDesc.contains("magsafe") {
            return .magSafe
        }
        if lowerDesc.contains("usb host") || (pdoProfiles.isEmpty && pdSpecRevision == nil && negotiatedVoltageMV > 0 && negotiatedVoltageMV <= 5500) {
            return .legacyUSB
        }
        let isPD = lowerDesc.contains("pd") || !pdoProfiles.isEmpty || (pdSpecRevision ?? 0) > 0
        if isPD {
            if negotiatedVoltageMV >= 9000 || watts >= 20 {
                return isDualRolePort ? .usbCPDHubPassThrough : .usbCPDHighVoltage
            }
            return isDualRolePort ? .usbC5VHubLowPower : .usbC5VLowPower
        }
        if negotiatedVoltageMV > 0 && negotiatedVoltageMV < 9000 {
            return isDualRolePort ? .usbC5VHubLowPower : .usbC5VLowPower
        }
        return .acAdapter
    }
}
