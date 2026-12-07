<p align="center">
  <img src="assets/reacx-logo.png" alt="Reacx Optimizer Logo" width="160" />
</p>

<h1 align="center">Reacx Optimizer</h1>

<p align="center">
  <strong>Cross-version Windows 7 / 8 / 8.1 / 10 / 11 PC Optimizer, Low-Latency Gaming Tweaker, Drive Health Monitor &amp; Batch App Installer</strong>
</p>

<p align="center">
  <a href="https://ashlovescoding.github.io/ReacxOptimizer/">GitHub Pages Site</a> &bull;
  <a href="https://github.com/ashlovescoding/ReacxOptimizer/releases/latest">Download Reacx.exe</a> &bull;
  <a href="#all-app-versions">All Versions</a> &bull;
  <a href="#features">Features</a>
</p>

---

## Quick Launch

### 1. Run Standalone Windows Executables
Download from [Releases](https://github.com/ashlovescoding/ReacxOptimizer/releases/latest) or [the GitHub Pages site](https://ashlovescoding.github.io/ReacxOptimizer/) and double-click (prompts once for UAC Administrator with zero flashing PowerShell window):
- **Windows 8 / 8.1 / 10 / 11 (Standard Edition — no Win7 bloat/tweaks):** [`Reacx.exe`](dist/Reacx.exe)
- **Windows 7 Edition (with .NET 4.x):** [`Reacx-Win7.exe`](dist/Reacx-Win7.exe)
- **Stock Windows 7 SP1 (.NET 3.5 / no .NET 4.x):** [`Reacx-Win7-Net35.exe`](dist/Reacx-Win7-Net35.exe)

### 2. One-Line Launch from Administrator PowerShell
- **Windows 8 / 8.1 / 10 / 11 (Standard Edition):**
```powershell
irm https://ashlovescoding.github.io/ReacxOptimizer/reacx.ps1 | iex
```
- **Windows 7 Edition (Windows 7 Tweaks + Chocolatey-only Graphics/Audio Drivers, .NET, Browsers, Steam & Emulators):**
```powershell
irm https://ashlovescoding.github.io/ReacxOptimizer/reacx-win7.ps1 | iex
```
*(Stock Windows 7 SP1 ships with PowerShell 2.0 / TLS 1.0, which lacks `irm`; use [`Reacx-Win7-Net35.exe`](dist/Reacx-Win7-Net35.exe) or [`reacx-win7.ps1`](dist/reacx-win7.ps1) directly if WMF/TLS 1.2 isn't installed yet.)*

---

## What Reacx Does <a id="features"></a>

Reacx inspects your PC's live configuration and gives you safe, reversible control over performance, gaming latency, privacy, GPU tuning, bloatware, and bulk app installs without breaking older Windows versions:

- **Home Hardware & Storage Dashboard**:
  - Displays live **CPU** (model, cores/threads, clock), **GPU** (adapter, full registry VRAM, driver version), **RAM** (capacity, DDR type, speed MHz, DIMMs, free RAM), **Motherboard & BIOS**, **Display Resolution/Hz & Active Power Plan**, and **OS Edition/Build**.
  - **Enabled Tweaks Feed**: Lists every tweak currently detected as enabled on your system and updates live after every Apply/Undo.
  - **Drives & Disk Health**: Lists every physical drive mapped to its Windows drive letters and volume labels (`C:`, `D:`, free/total capacity), media tag (`NVMe`, `SSD`, `HDD`, `USB`), remaining SSD/NVMe life `%` (via Storage Reliability / SMART when run as Admin), temperature, and health bar.
- **Borderless Dark UI & Collapsible Sidebar**:
  - Borderless `WindowChrome` top bar with zero non-client white strip, a **3-stripe (`☰`) sidebar toggle** to expand or collapse categories anytime, **sidebar global search** + **in-section search bars**, and live header progress status.
- **Optimization Presets (`Presets` section)**:
  - One-click selection and execution for **Competitive Gaming**, **Standard Recommended**, **Minimal / Safe Essentials**, and **Clear Selection**.
- **50 OS-Gated, Reversible Tweaks (`Win7` – `Win11` / `PS 2.0` – `5.1+`)**:
  - **Essential & UI**: Show file extensions, hidden files, disable Sticky Keys/Mouse Accel, menu delay `0`, visual effects for performance, Ultimate Performance (Win10/11) or High Performance (Win7/8) power plan, hibernation toggle, taskbar tweaks, End Task, Dark Mode.
  - **Privacy & Telemetry**: Disable telemetry services/policies (`DiagTrack`), CEIP scheduled tasks, consumer/suggested apps, Advertising ID, Tailored Experiences, Activity History, Bing Start search, Copilot/Recall policies, Widgets, Lock Screen tips, and Win7/8 upgrade nags.
  - **Gaming & Network**: Raw 1:1 mouse input, Game Mode, disable Game DVR, HAGS (Win10 2004+), MMCSS Gaming priority (`GPU Priority = 8`), `Win32PrioritySeparation = 26`, per-NIC Nagle off (`TCPNoDelay` + `TcpAckFrequency`), Delivery Optimization P2P off, safe background services to Manual, and SysMain/Superfetch toggle.
  - **NVIDIA & AMD GPU**: Disable NVIDIA Telemetry & tasks, PowerMizer Prefer Max Performance, Dynamic P-State off, Ansel off, AMD ULPS off, AMD Crash Defender telemetry off, PCIe MSI Mode across GPUs, Disable DWM Multi-Plane Overlay (MPO), shader cache cleaners, plus quick installs for **NVCleanstall**, **NVIDIA Profile Inspector**, **AMD OCAT**, **Universal x86 Tuning Utility**, **DDU**, **MSI Afterburner**, **RTSS**, **GPU-Z**, and **CapFrameX**.
  - **Dedicated Windows 7 Edition (`reacx-win7.ps1` / `Reacx-Win7-Net35.exe`)**: Keeps **Windows 7-only tweaks** (Aero Glass off, TLS 1.2 Strong Crypto, EOS/GWX popup removal, Gadgets off, HomeGroup/WMC off, ReadyBoost off, Classic Zero-Animation & USB Selective Suspend off) strictly separated from the Windows 10/11 build, plus a dedicated **Win7 Drivers & Apps** section under **Windows Updates** using **Chocolatey exclusively** for Graphics/Audio/Chipset/SDIO drivers, NVIDIA/AMD/Intel/Realtek legacy driver portals, **.NET 4.8 / 6 / 8 / VC++ AIO / DirectX**, Win7 browsers (**Supermium**, **Firefox ESR**, **Pale Moon**), **Steam**, and Emulators (**RetroArch**, **PPSSPP**, **Dolphin**, **PCSX2**, **mGBA**, **Snes9x**).
- **Winget + Chocolatey Batch App Installs**:
  - Switch between **Winget (Win10/11)** and **Chocolatey (Win7–11)**, bootstrap Chocolatey with one click if missing, select multiple apps across **Browsers**, **Gaming & Voice**, **GPU & Monitoring**, **Utilities & Dev**, and **Media & Security**, and click **Install Selected Apps** to install them all sequentially in the background.
- **Debloat, Startup, Config & Windows Updates**:
  - Safe AppX bloatware checklist (Win10/11, protecting Store & core dependencies), `HKCU`/`HKLM` Startup entries manager, System Restore Point backup, JSON registry backup & profile Export/Import, `sfc /scannow`, `DISM /RestoreHealth` (Win8+), DNS switcher (`1.1.1.1`, `9.9.9.9`, `8.8.8.8`, DHCP) + Winsock reset, and Windows Update security policies.

---

## All App Versions <a id="all-app-versions"></a>

| Version | Edition | Highlights | EXE | PowerShell Script |
| :--- | :--- | :--- | :--- | :--- |
| **v2.0.0** *(Latest)* | **Reacx Borderless Sidebar + GPU** | Home Specs & Disk Health, 3-stripe sidebar, Presets, NVIDIA/AMD GPU tuning, split Win8–11 (`reacx.ps1`) + Win7 (`reacx-win7.ps1`, Chocolatey drivers/apps) | [`Reacx.exe`](dist/Reacx.exe) / [`Win7 EXE`](dist/Reacx-Win7-Net35.exe) | [`reacx.ps1`](dist/reacx.ps1) / [`reacx-win7.ps1`](dist/reacx-win7.ps1) |
| **v1.0.0** | **Classic Modular Cyan Edition** | Initial Win7–Win11 modular release (`src\Reacx.ps1`), cyan WPF dashboard, 30+ tweaks, AppX debloat, Winget bundles & CLI presets | [`Reacx-v1.0.0.exe`](versions/v1.0.0/Reacx-v1.0.0.exe) | [`reacx-v1.0.0.ps1`](versions/v1.0.0/reacx-v1.0.0.ps1) |

Checksums for the latest binaries are recorded in [`dist/reacx.sha256`](dist/reacx.sha256).

---

## Project Layout & Developer Build Guide

```text
ReacxOptimizer/
├── .github/workflows/pages.yml   # Deploys site/public to GitHub Pages
├── assets/                       # Official Reacx PNG logos & multi-res reacx.ico
├── dist/                         # Latest compiled standalone reacx.ps1, Reacx.exe & SHA256
├── site/public/                  # GitHub Pages site + Cloudflare/Vercel/Netlify static root
├── src/
│   ├── ReacxMain.ps1             # Current v2.0.0 unified WPF GUI & tweak/app engine
│   ├── ReacxLauncher.cs          # .NET WinExe wrapper embedding Reacx.ico & reacx.ps1
│   └── ...                       # Original v1.0.0 modular PowerShell sources
├── tests/Test-Reacx.ps1          # Automated AST, PS 2.0-5.1, EXE, specs, disk health & live WPF test suite
├── versions/                     # Archived release binaries & scripts (v1.0.0, v2.0.0)
└── build.ps1                     # Builds dist/reacx.ps1, dist/Reacx.exe & syncs versions/ + site/public/
```

Build everything from source and run the full automated verification suite:
```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
powershell -ExecutionPolicy Bypass -STA -File .\tests\Test-Reacx.ps1
```
