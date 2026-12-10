# Micromega Control — iOS app for the Micromega M-One (M-100 / M-150)

A modern, clean iOS remote control app for the Micromega M-One series integrated amplifiers.
Replaces the outdated official app (last updated 2019).

---

## Protocol

The M-One's network module (Linux, "Portable SDK for UPnP devices", plus AirPlay) is a
**UPnP/DLNA media renderer**. It does *not* speak Frontier Silicon FSAPI, so power, input
selection, EQ and sleep timer cannot be controlled over the network.

| What | Where |
|---|---|
| Device description | `http://<ip>:49152/amr.xml` |
| RenderingControl:1 | `/upnp/control/RenderingControl`: Get/SetVolume (0–100), Get/SetMute |
| AVTransport:1 | `/upnp/control/AVTransport`: SetAVTransportURI, SetNextAVTransportURI, Play, Pause, Stop, GetPositionInfo |
| Formats (GetProtocolInfo) | MP3, AAC/M4A, FLAC, WAV, AIFF, DSF/DFF over `http-get` |
| Port 80 | firmware update page only |

The module's clock is never set (year 2000), so **https streams fail**; radio stations are
plain `http`.

Discovery: an SSDP `M-SEARCH` is sent by **unicast** to every address of the subnet
(multicast needs a restricted iOS entitlement and does not cross the FRITZ!Repeater).

Music library: a **Lyrion Music Server** (JSON-RPC on port 9000) is browsed by the app; songs
go to the M-One as `http://<server>:9000/music/<id>/download`. The app keeps the play queue
and preloads the next song with `SetNextAVTransportURI`, so albums continue for one song
while the app is in the background; after that the app has to be opened again.

Harmony Hub: the M-One's network volume (RenderingControl) is stored but does **not** change the
loudness. The amplifier's real volume, power and inputs only react to infrared, so the app can send
them through a Logitech Harmony Hub over its local WebSocket API (no cloud): `POST
http://<hub>:8088/` with `setup.account?getProvisionInfo` gives the hub id, then
`ws://<hub>:8088/?domain=svcs.myharmony.com&hubId=<id>` carries `engine?config` (devices and
their commands) and `engine?holdAction` (press/release). The amplifier must be set up in the
Harmony app first. Debug builds simulate a hub with `-demo YES -demoHarmony YES`.

Apple Music: copy protected, so the M-One cannot fetch it over UPnP. The app browses with MusicKit
(library, recently played, catalog search) and plays through the system music player
(`SystemMusicPlayer`, keeps playing when the app is closed); the M-One is chosen as **AirPlay** output
with Apple's route picker. While Apple Music plays, the main screen's controls follow it; starting
radio or the music server pauses it. Needs the **MusicKit** app service on the App ID
(developer.apple.com → Identifiers → it.a11y.MicroController → App Services) and an Apple Music
subscription for the catalog.

Radio: built-in station list (all ORF stations, Deutschlandfunk, BR, WDR, SWR, NDR, SRG, …) plus
search in radio-browser.info.

Listen again: past programs of **Ö1** and **Radio Steiermark** (about 30 days) from the ORF audio
API, `https://audioapi.orf.at/<oe1|stm>/api/json/current/broadcasts/<yyyymmdd>` (list) and the
broadcast's `href` (detail with `streams[].loopStreamId`). Recordings are https only:
`https://loopstream01.apa.at/?channel=oe1&id=<id>` and
`https://loopstreamoe2st.apa.at/?channel=oe2st&id=<id>`. Because the M-One cannot play https, the
app runs a small http server (`StreamRelay`, random port): the amplifier fetches
`http://<phone>:<port>/r/<token>.mp3` and the app passes on the https download, including Range
requests. Only registered recordings are served. The app has to stay open while a recording plays;
the screen does not lock by itself during that time.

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

Debug builds accept `-demo YES` (an in-app simulated amplifier and music server, used by the UI
tests) and `-connect <ip>` (Edit Scheme → Run → Arguments), which connects straight to the player
at that address. The simulator shares the Mac's network, so it can reach the real M-One.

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

- **Finds the M-One** on the network, or by typed-in IP address
- **Volume** and **mute**: through a Harmony Hub (infrared) when one is set up, else the M-One's
  network volume (which the M-One ignores)
- **Power and all remote buttons** of the amplifier through the Harmony Hub
- **Radio**: built-in stations, worldwide search, own favorites ("Meine Sender")
- **Music library** from the Lyrion Music Server: artists, albums, songs, search; plays whole albums
- **Now playing** with play/pause (stop for radio), previous/next
- **Recent devices**, **auto-connect** to the last amplifier at launch
- **VoiceOver first**: volume adjustable by swiping, states and track changes spoken, Dynamic
  Type up to the largest sizes; German and English

---

## Troubleshooting

| Problem | Fix |
|---------|-----|
| App can't find device | Phone and M-One must be in the same subnet. Enter the IP manually (router's device list). |
| Radio station does not play | Only plain `http` streams work (see Protocol). |
| Album stops after two songs | The app was in the background; open it again to continue the queue. |

---

## Architecture

```
UPnPRenderer    — actor: device description, SOAP calls to RenderingControl/AVTransport, DIDL-Lite
HarmonyHub      — actor: Harmony Hub local WebSocket API (device list, button presses)
LyrionClient    — actor: Lyrion JSON-RPC (artists, albums, songs, search)
RadioDirectory  — built-in stations + radio-browser.info search
NetworkScanner  — unicast SSDP sweep for players, HTTP probe for music servers
DemoAmplifier   — DEBUG URLProtocol simulating player + server for UI tests
DeviceViewModel — @Published state, 2-second polling, play queue, connection-loss detection
DiscoveryViewModel — scan orchestration, saved players
Views           — SwiftUI, dark theme, orange accents
```

No external dependencies. Pure Swift + SwiftUI + Foundation + Network + Darwin.
