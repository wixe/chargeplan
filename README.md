<p align="left">
  <img src="assets/AppIcon_1024.png" width="84" height="84" alt="ChargePlan Icon" />
</p>

# ChargePlan

> **Native, featherweight battery governor for Apple Silicon.** Stop battery degradation, prevent hardware charge creep, and maintain custom charge ceilings with closed-loop telemetry.

[![Build](https://github.com/wixe/chargeplan/actions/workflows/build.yml/badge.svg)](https://github.com/wixe/chargeplan/actions)
[![Release](https://img.shields.io/github/v/release/wixe/chargeplan?color=10b981)](https://github.com/wixe/chargeplan/releases/latest)
[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B%20%7C%20Apple%20Silicon-blue.svg)](https://apple.com/macos)
[![Swift](https://img.shields.io/badge/Swift-5.9%20%7C%206.0-orange.svg)](https://swift.org)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
[![Author](https://img.shields.io/badge/developer-wixe-purple.svg)](https://github.com/wixe)

---

## ⚡ What is ChargePlan?

**ChargePlan** is a native, featherweight power governor, menu bar app, and CLI utility designed specifically for Apple Silicon MacBooks (M-Series: M1 through M6+):

* **Closed-Loop Hardware Verification:** Instead of writing a charge target once and hoping the hardware remembers it after sleep, lid closing, or USB-C PD negotiation, ChargePlan monitors system power events and continuously re-asserts your configured limit.
* **True AC Pass-Through:** Inhibits cell charging while powering system load directly from the wall adapter (`0 mA` battery current, `0.00W` battery stress) without cutting AC input.
* **Drift Margin Control:** Prevents constant micro-trickling into lithium cells by allowing State of Charge (SoC) to float naturally within a configurable window (e.g. 47%–50% for a 50% storage limit).
* **Thermal-Aware Chemistry Protection:** Automatically throttles or pauses charging when system or battery thermal pressure rises, reducing additive heat stress.
* **Menu Bar App & Background Service:** Includes a native macOS Menu Bar app (`ChargePlan.app`) with a live Settings dashboard alongside a standard macOS system service so limits remain enforced even when logged out or sleeping.
* **Local IPC Control:** Communicates locally via `/var/run/chargeplan.sock` with standard POSIX peer credential validation, keeping controls secure without opening any network ports.
* **Ultra-Lightweight:** Compiled native Swift binary is **< 300 KB** with **< 10 MB RAM** footprint, zero open TCP/UDP ports, and 0% CPU usage.

---

## 📊 Architecture & Specifications

| Capability | ChargePlan Implementation |
| :--- | :--- |
| **Control Loop Architecture** | Closed-loop power event observer + periodic hardware register verification |
| **Power Path Routing** | Hardware AC Pass-Through (`AppleSmartBatteryManager` / system power management) |
| **Charge Regulation** | Configurable target setpoint (30%–100%) with **Drift Margin** (`±1%` to `±10%`) |
| **Thermal Protection** | Automatic charge inhibition under elevated IOKit thermal pressure |
| **Security & Access** | Non-privileged read telemetry; administrative group or console ownership for setting limits |
| **IPC Transport** | Local POSIX domain socket (`/var/run/chargeplan.sock`) with standard timeouts |
| **Operating Modes** | Native AppKit Menu Bar app (`ChargePlan.app`) and background system service |
| **Footprint & License** | **< 300 KB** Native arm64 binary, **< 10 MB RAM**, **0% CPU**, **100% Open Source (MIT)** |

---

## 🚀 Quick Start (No Compiler or Terminal Required)

### Option 1: macOS Menu Bar App (`ChargePlan.dmg` — Drag & Drop)
1. Download **[`ChargePlan.dmg`](https://github.com/wixe/chargeplan/releases/latest/download/ChargePlan.dmg)** and open it.
2. Drag **`ChargePlan.app`** into the **`Applications`** folder.
3. Open **`ChargePlan`** from `/Applications` — it adds the **`⚡ ChargePlan`** icon to your top-right macOS Menu Bar, opens the Settings window, and lets you manage background services or adjust charge limits with 1 click.
   > **Note on macOS Gatekeeper:** Because ChargePlan is free, open-source software signed ad-hoc (`codesign --sign -`), macOS may show an *"unverified developer"* prompt the first time you open a browser-downloaded `.dmg`. Either click **Open Anyway** in **System Settings → Privacy & Security**, or run `xattr -cr /Applications/ChargePlan.app` once in Terminal (or use Option 2 below, which bypasses browser quarantine automatically).

### Option 2: One-Line Terminal Install
```bash
curl -fsSL https://raw.githubusercontent.com/wixe/chargeplan/main/install.sh | sudo bash
```

### Option 3: Clone & Install (Uses Precompiled Universal Binary `bin/chargeplan`)
```bash
git clone https://github.com/wixe/chargeplan.git
cd chargeplan
sudo ./install.sh
```

### Option 4: Build from Source (Optional, requires Swift)
```bash
sudo ./install.sh --build
```

---

## 💻 CLI & Local Socket Usage

ChargePlan includes a clean CLI and local Unix Domain Socket (`/var/run/chargeplan.sock`):

```bash
# Display live battery health, voltage, wattage, and governor status (no sudo required)
chargeplan status

# Output machine-readable JSON for monitoring scripts (no sudo required)
chargeplan status --json

# Set target charge limit (requires sudo or running daemon)
chargeplan set 50

# Configure drift margin (requires sudo or running daemon)
chargeplan drift on 3

# Turn off drift margin / strict cap (requires sudo or running daemon)
chargeplan drift off

# Query or control directly via local socket
echo "STATUS" | nc -U /var/run/chargeplan.sock
echo "SET 50" | nc -U /var/run/chargeplan.sock

# Install background service (keeps limits enforced when sleeping or logged out)
sudo chargeplan install

# Uninstall background service
sudo chargeplan uninstall

# Check for updates or upgrade CLI & Menu Bar App from GitHub
chargeplan update --check
sudo chargeplan update
```

---

## 🖥️ Live Telemetry Output

Running `chargeplan status` displays high-precision hardware diagnostics:

```text
========================================================================
⚡ CHARGEPLAN POWER TELEMETRY & CONTROLLER
========================================================================
  Battery Level:      55.12% (🔌 AC Connected (Not Charging))
  Target Limit:       50% (Drift -3%)
  Control Mode:       Holding Cap at 50% (Idle AC Pass-through)
  Health Condition:   [██████████████████░░] 86.2%
  Cycle Count:        121 cycles
  Voltage & Current:  11389 mV  •  0 mA (0.00W)
  Hardware Capacity:  2412 / 4370 / 4382 mAh
  Thermal State:      Nominal
  Hardware Backend:   macOS Native PowerUI (AC Pass-Through)
  Serial Number:      D862125AQVYPJYRA4
  Icon Legend:        ⚡ Charging  •  🔌 AC Pass-Through (Hold)  •  🔋 On Battery
========================================================================
```

### 🏷️ Status Icon Legend

| Icon | Power State | Hardware Description |
| :---: | :--- | :--- |
| **⚡** | **Charging** | Battery cells are actively accepting power and charging towards configured limit |
| **🔌** | **AC Pass-Through** | Wall power connected; cell charging inhibited (`0 mA`, `0.00W` battery stress) |
| **🔋** | **On Battery** | Discharging on battery power; AC adapter disconnected |
| **⠋** | **Refreshing** | Animated spinner while syncing daemon status or settling USB-C PD negotiation |
| **❗** | **Daemon Stopped** | Background controller daemon is not running — open ChargePlan to install/restart it |
| **⚠️ DRP** | **DRP Role Reversed** | USB-C Dual-Role Power hub negotiated backwards (`FedPortPowerRole = 1`, Mac powering hub) — unplug USB-C for 3s, power hub first, then replug |

---

## 🛠️ Configuration

Configuration is stored at `/etc/chargeplan.json` (or `~/.config/chargeplan/config.json`):

```json
{
  "autoServerMode": true,
  "driftMargin": 3,
  "driftEnabled": true,
  "pollIntervalSeconds": 5.0,
  "targetLimit": 50,
  "thermalProtectionEnabled": true
}
```

---

## macOS 27 (Golden Gate) Notes

On macOS 27 (and firmware shipping with recent security updates), Apple gated legacy SMC charge-inhibit keys behind private entitlements. 

ChargePlan automatically uses Apple’s native manual charge-limit mechanism inside `powerd`:

- For limits from 80% to 100% it uses PowerUI's `setMCLLimit:` (the same backend as System Settings → Battery → Charge Limit).
- For limits below 80% (e.g. 50%) that call is rejected (`PowerUISmartChargingErrorDomain` error 4) and would otherwise leave the previous 80% ceiling in place, so the battery keeps charging. The root daemon writes `mclLimitValue` into `com.apple.smartcharging.topoffprotection` and posts `com.apple.smartcharging.defaultschanged`. The 80–100% check lives only in the XPC handler; PowerUIAgent forwards the preference to `powerd` without it.
- The daemon republishes that ceiling only when `powerd`'s registered SoC does not match the target. It never disables the limit to force a refresh: `disableMCL` clears the policy and charging resumes.

Once the battery reaches the target, the Mac runs entirely from the adapter. The governor continues to re-assert the limit after sleep, lid events, or power renegotiation.

The hardware backend reported by `chargeplan status` displays **macOS Native PowerUI (AC Pass-Through)** when this mode is active.

---

## ⚠️ Disclaimer

> [!CAUTION]
> **Use at your own risk.** ChargePlan interfaces directly with low-level macOS power management and battery charging subsystems. While designed with safety boundaries and thermal fail-safes, **the developer is not responsible for any hardware damage, battery degradation, data loss, voided warranties, or system issues** resulting from the use of this software. This software is provided "as is", without warranty of any kind.

---

## 📄 License

ChargePlan is open-source software licensed under the [MIT License](LICENSE).
Copyright © 2026 [Wixe](https://github.com/wixe).
