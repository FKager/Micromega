# Micromega Control — iOS app for the Micromega M-One (M-100 / M-150)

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

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen      # once
xcodegen generate          # after adding/removing files or editing project.yml
open MicromegaControl.xcodeproj
```

- Deployment target: iOS 17.0, iPhone + iPad; English and German
- Info.plist keys (local network usage, Bonjour services, ATS local networking) live in `project.yml`
- Set your signing team in Xcode (Signing & Capabilities) before running on a device

### Tests

```bash
xcodebuild test -project MicromegaControl.xcodeproj -scheme MicromegaControl \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

### Development without the amplifier

Debug builds accept `-demo YES` (an in-app simulated amplifier, used by the UI tests) and a `-connect host:port` launch argument (Edit Scheme → Run → Arguments)
that connects straight to that address, e.g. `-connect 127.0.0.1:8080` against a local FSAPI mock.
The simulator shares the Mac's network, so a mock on the Mac is reachable at `127.0.0.1`.

### TestFlight

```bash
scripts/release-testflight.sh 1.0.1 "Was ist neu (Deutsch, für die Tester)"
```

Archives a Release build, signs it, uploads it and waits until TestFlight has processed it.
The internal group **Internal** gets every build automatically. The build number is one above
the highest uploaded build; the commit is tagged `v<version>`; dSYMs are kept in `build/dSYMs/`.

| What | Value |
|---|---|
| App Store Connect app | Micromega Control, Apple ID `6844551897`, SKU `microcontroller`, de-DE |
| Bundle ID | `it.a11y.MicroController` (`QG9BB5X782`, from the app's first name; not visible to users), team `5Q57Y9YT8J` |
| Signing | Apple Distribution `8679Y3Y7H3` (team-wide), profile "MicroController AppStore" (`WQ966N495A`, until 2027-11-30) |
| API key | `asc` configuration; `.p8` in `~/.appstoreconnect/private_keys` |
| Tester group | Internal (`f55490c5-f8e4-4ad9-9913-ad776b0a5fe1`), access to all builds |

The distribution `.p12` comes from `$SIGNING_DIR` (default: the HOTO Waage signing folder) and is
loaded into a temporary keychain that is deleted afterwards. Archiving uses manual signing, so no
new certificates are created on the account. Export compliance is answered in the Info.plist
(`ITSAppUsesNonExemptEncryption = NO`: the app uses plain HTTP on the local network only).

### Notes on discovery

Sending SSDP multicast from iOS requires the restricted `com.apple.developer.networking.multicast`
entitlement (must be requested from Apple). Without it the SSDP phase finds nothing and the app falls
back to probing the Wi-Fi subnet (`en0`, ports 80 and 2244, 64 probes in parallel), which takes a few seconds.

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
- **VoiceOver first**: volume adjustable by swiping up/down one step at a time, states spoken
  ("Stumm, Aus"), connection loss announced; Dynamic Type up to the largest sizes; German and English
- **Auto-connect** to the last amplifier at launch (can be turned off in Settings)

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
FSAPIClient     — actor: HTTP + XML, single shared session (coalesced CREATE_SESSION,
                  automatic re-creation on HTTP 404 / FS_TIMEOUT), all FSAPI calls
SSDPDiscovery   — UDP multicast M-SEARCH, parses responses
NetworkScanner  — concurrent TCP probe of local subnet
DeviceViewModel — @Published state, 2-second polling loop, optimistic updates,
                  connection-loss detection, pauses polling in background
DiscoveryViewModel — SSDP + scan orchestration, UserDefaults persistence
Views           — SwiftUI, dark theme, orange accents
```

No external dependencies. Pure Swift + SwiftUI + Foundation + Network + Darwin.
