# MicroController — iOS app for Micromega M-One (M-100 / M-150)

A modern, clean iOS remote control app for the Micromega M-One series integrated amplifiers.
Replaces the outdated official app (last updated 2019).

---

## Protocol

The M-100/M-150 runs a **Frontier Silicon FSAPI** server on port 80 (sometimes 2244).
All control uses plain HTTP GET requests; responses are XML.

```
# Create session
GET http://<device-ip>/fsapi/CREATE_SESSION?pin=1234

# Get a value
GET http://<device-ip>/fsapi/GET/netRemote.sys.audio.volume?pin=1234&sid=<sid>

# Set a value
GET http://<device-ip>/fsapi/SET/netRemote.sys.audio.volume?pin=1234&sid=<sid>&value=15

# List items (modes, presets, EQ)
GET http://<device-ip>/fsapi/LIST_GET_NEXT/netRemote.sys.caps.validModes/-1?pin=1234&sid=<sid>&maxItems=50
```

Default PIN is **1234**.

### Key API nodes

| Node | Description |
|------|-------------|
| `netRemote.sys.power` | Power on (1) / standby (0) |
| `netRemote.sys.audio.volume` | Volume level (0–max) |
| `netRemote.sys.caps.volumeSteps` | Maximum volume steps |
| `netRemote.sys.audio.mute` | Mute on/off |
| `netRemote.sys.mode` | Active input (index) |
| `netRemote.sys.caps.validModes` | List all available inputs |
| `netRemote.play.info.name` | Now-playing track/station name |
| `netRemote.play.info.artist` | Artist name |
| `netRemote.play.info.album` | Album name |
| `netRemote.play.info.graphicUri` | Artwork URL |
| `netRemote.play.status` | 1=buffering, 2=playing, 3=paused |
| `netRemote.play.control` | 1=play, 2=pause, 3=next, 4=prev |
| `netRemote.sys.audio.eqPreset` | Active EQ preset |
| `netRemote.sys.caps.eqPresets` | List EQ presets |
| `netRemote.sys.sleep` | Sleep timer (seconds, 0=off) |
| `netRemote.sys.info.friendlyName` | Device name |
| `netRemote.sys.info.version` | Firmware version |

---

## Device Discovery

The app uses two discovery methods:
1. **SSDP multicast** — sends `M-SEARCH` to `239.255.255.250:1900` targeting `urn:schemas-frontier-silicon-com:fs_reference:fsapi:1`
2. **Network scan fallback** — scans `192.168.x.1-254` on ports 80 and 2244 and probes for FSAPI responses

---

## Xcode Setup

### Requirements
- Mac with Xcode 15+
- iOS 16.0+ deployment target
- Physical device or simulator (local network requires a device for real discovery)

### Steps

1. **Create a new Xcode project**
   - File → New → Project → iOS → App
   - Product Name: `MicroController`
   - Interface: `SwiftUI`
   - Language: `Swift`
   - Minimum Deployments: `iOS 16.0`

2. **Replace / add source files**
   - Delete the auto-generated `ContentView.swift`
   - Drag all folders from `MicroController/` into the Xcode project navigator:
     - `App/`
     - `Network/`
     - `Models/`
     - `ViewModels/`
     - `Views/`
   - Make sure "Copy items if needed" and your app target are checked

3. **Update Info.plist**
   - Open your project's `Info.plist` (or `<AppName>-Info.plist`)
   - Add these two keys:

   | Key | Value |
   |-----|-------|
   | `NSLocalNetworkUsageDescription` | `MicroController needs access to your local network to find your Micromega M-One.` |
   | `NSBonjourServices` | Array: `_http._tcp`, `_fsapi._tcp` |

   Without these iOS 14+ will silently block local network access.

4. **Build & Run**
   - Select your iOS device (local network discovery won't work in simulator)
   - Build with ⌘R

---

## Features

- **Auto-discovery** via SSDP multicast + fallback IP scan
- **Manual IP entry** for static IP setups
- **Volume control** — large slider + step buttons, live numeric display
- **Power on/off** toggle
- **Mute** toggle
- **Input selector** — dynamically loaded from device, with icons
- **Now playing** — track name, artist, album, album art (for streaming/DLNA modes)
- **Playback transport** (play/pause/skip) — shown only when streaming
- **EQ preset** selection
- **Sleep timer** (15–180 min)
- **Recent devices** — remembers last 5 connections
- **Dark premium UI** with orange accents

---

## Troubleshooting

| Problem | Fix |
|---------|-----|
| App can't find device | Ensure phone and M-One are on the same Wi-Fi subnet. Try entering the IP manually (check router DHCP table or M-One web interface). |
| "Access denied — check PIN" | Default PIN is `1234`. Some units may have been changed. Access `http://<device-ip>/` in a browser to check. |
| Wrong port | Try port `2244` instead of `80` in manual entry. |
| Volume range wrong | The app queries `netRemote.sys.caps.volumeSteps` on connect to get the correct max. |
| Modes list is empty | The device may still be booting. Wait 30 s and reconnect. |

---

## Architecture

```
FSAPIClient     — HTTP + XML, session management, all FSAPI calls
SSDPDiscovery   — UDP multicast M-SEARCH, parses responses
NetworkScanner  — concurrent TCP probe of local subnet
DeviceViewModel — @Published state, 2-second polling loop
DiscoveryViewModel — SSDP + scan orchestration, UserDefaults persistence
Views           — SwiftUI, dark theme, orange accents
```

No external dependencies. Pure Swift + SwiftUI + Foundation + Network + Darwin.
