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

Apple Music: copy protected, so the M-One cannot fetch it over UPnP. The app browses with MusicKit
(library, recently played, catalog search) and plays through the system music player
(`SystemMusicPlayer`, keeps playing when the app is closed); the M-One is chosen as **AirPlay** output
with Apple's route picker. While Apple Music plays, the main screen's controls follow it; starting
radio or the music server pauses it. Needs the **MusicKit** app service on the App ID
(developer.apple.com → Identifiers → it.a11y.MicroController → App Services) and an Apple Music
subscription for the catalog.

The M-One speaks only the first AirPlay (it presents itself as an AirPort Express, `am=AirPort4,107`),
so iOS sends **all** sound there while it is the output, VoiceOver included and about two seconds
late; only AirPlay 2 receivers take music alone. iOS does not let apps change the output, so while
the output is AirPlay and Apple Music is not playing, the main screen shows "Back to iPhone": Apple's
AirPlay button, invisible, over a plain button, opening the output menu. Debug builds pretend an
AirPlay output with `-demoAirPlay YES`.

Radio: Austrian stations (all ORF stations plus private ones), then genres (classical, jazz,
pop, rock, …) with chosen stations and the most listened of radio-browser.info, plus
search in radio-browser.info.

Listen again: past programs of **Ö1** and **Radio Steiermark** (about 30 days) from the ORF audio
API, `https://audioapi.orf.at/<oe1|stm>/api/json/current/broadcasts/<yyyymmdd>` (list) and the
broadcast's `href` (detail with `streams[].loopStreamId`). Recordings are https only:
`https://loopstream01.apa.at/?channel=oe1&id=<id>` and
`https://loopstreamoe2st.apa.at/?channel=oe2st&id=<id>`. Because the M-One cannot play https, the
app runs a small http server (`StreamRelay`, random port): the amplifier fetches
`http://<phone>:<port>/r/<token>.mp3`. The loopstream servers reset a connection that stops reading
for about 30 seconds, so the app downloads each recording at full speed into a temporary file
(resuming after a reset) and serves the amplifier from it, Range requests included. A jump far
ahead restarts the download there; a few bytes far away (tags) are fetched directly. Only
registered recordings are served. The phone serves the recording, so the app must keep running:
while the relay passes one on (and ten minutes after, for pauses, seeking and the next part) it
plays silence mixed with other audio (background mode `audio`), so playback goes on with the screen
locked or another app in front, and the play queue still moves on. If the phone's output is AirPlay
(e.g. still the M-One after Apple Music) the silence would take over that device, so the app then
keeps the screen on instead and has to stay in front.

Pausing a recording: the M-One may drop its connection to the relay while paused, and its network
module can then hang for good (only unplugging helps) when "Play" makes it fetch again from a relay
that is gone or has moved to another port. So while a relayed recording is paused the app keeps
running (up to an hour, `BackgroundKeeper.setPaused`), and continuing after more than 30 seconds
loads the recording again at the relay's current address and jumps back to the paused position
(`DeviceViewModel.reconnect`). Settings → "Recording log" shows the M-One's requests to the relay,
connections, listener restarts and the app keeping itself running (`RelayLog`), to share when
playback stalls.

TV has its own tab (`TVView`): channels live, and programs to listen to again.

Live TV sound (`LiveTV`, `LiveHLSRelaySource`): **3sat** (ZDF live API, PTMD `…/live/ptmd/247onAir-204`,
geo "dach") and **ORF III** (ORF ON `…/livestreams` → `…/livestream/<id>`, the QXA source without DRM).
Both deliver packed AAC segments with separate tracks for TV sound and audio description. The relay
serves a live media playlist (marked `#live`) as an endless ADTS stream like internet radio: the
playlist is read again every half segment, the sound is kept in memory and trimmed, and each new
connection starts at the live edge. Not possible from Austria: ZDF, ZDFneo, ZDFinfo, phoenix, KiKA
and ARTE live are Germany only; ORF 1, ORF 2 and ORF SPORT+ live are DRM protected.

TV programs to listen to again: the sound of the programs of the last 30 days of
**3sat**, **ARTE**, **ZDF**, **ZDFneo**, **ZDFinfo**, **ORF 1**, **ORF 2** and **ORF III**, with the audio description where
there is one (switch on the day screen, on by default). Each channel is a `BroadcastArchive`.

- **ARTE** (`ArteArchive`): day `https://api.arte.tv/api/emac/v4/de/web/pages/TV_GUIDE/?day=<date>`
  (VOD programs, `upcomingDate` = broadcast time); program
  `https://api.arte.tv/api/player/v2/config/de/<programId>`, one HLS master per version ("VA" German,
  "AUD" audio description, "STA" subtitles). Programs for Germany and France only answer
  `ERROR_GEOLOCATION` (about one in ten from Austria). CMAF: fMP4 with byte ranges.
- **ZDF** (`ZDFArchive`): token `https://zdf-prod-futura.zdf.de/mediathekV2/token` (`Api-Auth`), day
  `…/mediathekV2/broadcast-missed/<date>` (channels "ZDF", "ZDFneo", "ZDFinfo"), `geoLocation` none/dach/de: programs not for
  the phone's region are left out (from Austria about one in five is Germany only); document →
  `streamApiUrlAndroid` → PTMD → HLS as for 3sat.
- **ORF ON** (`ORFOnArchive`): day `https://api-tvthek.orf.at/api/v4.3/schedule/<date>` (Basic auth with
  the ORF ON apps' public credentials, `main_channel_id` 1180/1181/3026625); programs with
  `is_drm_protected` are left out (one in about a hundred); `episode/<id>` → `sources.hls` (or the
  segments' as parts) → tracks "Deutsch" / "Deutsch Audiodeskription (AD)", packed AAC segments.
- **3sat** (`DreiSatArchive`): day: the schedule page `https://www.3sat.de/programm?airtimeDate=<date>`,
  articles marked `is-video` (the search API `api.3sat.de/search/documents` answers empty); program:
  the page's `data-zdfplayer-jsb` gives the content address and an API token (`Api-Auth: Bearer …`);
  content → `ptmd-template` (player `android_native_6`) → PTMD → HLS master
  (`h264_aac_ts_http_m3u8_http`), MPEG-TS.

From the HLS master the app takes the audio track "Audiodeskription" or the regular German one
(`HLSAudio.pick`), else the smallest variant (sound muxed with video). The M-One cannot play HLS, so
`StreamRelay` serves an `.m3u8` as one ADTS AAC file (`HLSRelaySource`): it fetches the segments
(MPEG-TS, packed `.aac` or fMP4 with byte ranges, all read by `HLSAudio`) about two minutes ahead,
converts them and announces a length estimated from the first segment, so the amplifier can jump: a
Range far ahead starts at the segment of that time, at the next frame. Encrypted (DRM) playlists
are refused. Live check of all four sources: `TEST_RUNNER_LIVE=1 xcodebuild test …
-only-testing:MicromegaControlTests/TVArchiveLiveTests` (from Austria).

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
- **Tabs** (standard `TabView`): Jetzt läuft (player), Radio, TV, Musiksammlung, Apple Music. Each
  tab keeps its own navigation, so choosing something to play switches to the player and the
  section tab still shows the list it came from (this replaced the "Back" button of the sheets)
- **Volume** (0–100, steps of 2) over UPnP; mute is a VoiceOver action of the volume (no button),
  and tapping "STUMM" ends it. Note: the M-One stores this network volume but does not change its
  loudness
- **Radio**: Austrian stations, genres, worldwide search, own favorites ("Meine Sender")
- **Music library** from the Lyrion Music Server: artists, albums, genres (with shuffle play), songs, search; plays whole albums
- **UPnP/DLNA media servers** (Twonky, MiniDLNA/ReadyMedia, Plex, Synology, FRITZ!Box, Gerbera …) in the
  Musiksammlung tab, below Lyrion (or alone when no Lyrion server is set): `MediaServerDirectory` finds
  them, `ContentDirectory` browses them (SOAP `Browse`, DIDL-Lite in `DIDLBrowse`, pages of 500 with
  "Show more"), `MediaServerFolderView` shows folders, then songs (track numbers on albums); a song
  plays its folder from there, directly from the server (plain http, no relay), on the M-One or the
  iPhone. Of several `res` the first in a format both play (FLAC, MP3, AAC/M4A, WAV, AIFF) is taken.
  Photo and video folders at the top are hidden. Finding servers: a search sent to every address of
  the subnet (as for the M-One), the SSDP multicast group (only works with the restricted entitlement
  `com.apple.developer.networking.multicast`, which the app does not have yet: without it the send
  fails quietly; the simulator has no such limit), then the description addresses of common servers
  (`MediaServer.knownDescriptions`, 1.2 s each, 320 at a time, about 10 s). Twonky, for one, only
  answers multicast. Found servers are kept and checked first at the next launch; "Add server by
  address" takes an address with or without port or a description URL. Live test:
  `TEST_RUNNER_LIVE=1 … -only-testing:MicromegaControlTests/MediaServerLiveTests`
- **Now playing** with play/pause (stop for radio), previous/next
- **Magic Tap** (VoiceOver, double tap with two fingers) plays and pauses from every tab and the
  settings, whether the M-One, the iPhone or Apple Music plays; live radio stops and starts again
- **Play on the M-One or on this iPhone** ("Wiedergabe auf", a menu on the player tab): `DeviceViewModel` drives a
  `MediaRenderer`, the amplifier (`UPnPRenderer`) or the phone (`PhoneRenderer`, an `AVQueuePlayer`).
  The iPhone plays everything directly (HLS TV sound, https archives, saved files, no relay), in
  the background, with lock screen Now Playing and headphone buttons. Switching while something
  plays goes on at the other place, recordings at the same position. Note: Info.plist has only
  `NSAllowsArbitraryLoads`: next to `NSAllowsLocalNetworking` iOS ignores it and the player refuses
  http radio streams (-1022)
- **Saving programs** of Ö1 and Radio Steiermark: swipe left on a program (or VoiceOver action
  "Save") in the archive. `SavedRecordings` downloads every part in a background URL session (goes
  on while the app is suspended) into the app's Documents folder, which the Files app shows under
  "On My iPhone › Micromega Control"; an index in Application Support keeps title, station and
  date. "Saved programs" in the Radio tab (shown once something is saved) plays them on the
  M-One through `StreamRelay` (`LocalFileSource`), shares or deletes them. Kept beyond the
  archive's 30 days
- **Saving to iCloud Drive** (Settings → "Sendungen in iCloud Drive sichern"): new saves go to the
  app's iCloud container `iCloud.it.a11y.MicroController` (`Documents`, shown in iCloud Drive as
  "Micromega Control", `NSUbiquitousContainers`). Files from other devices, also ones not
  downloaded yet (`.name.mp3.icloud`), show in "Saved programs" and are fetched before playing.
  Needs the iCloud capability with that container on the app ID and a renewed App Store profile:
  `asc web auth login`, `asc web icloud-containers create`, capability ICLOUD, then
  `asc profiles` (see the release script)
- **Recent devices**, **auto-connect** to the last amplifier at launch
- **VoiceOver first**: volume adjustable by swiping, states and track changes spoken, Dynamic
  Type up to the largest sizes; German and English

---

## Troubleshooting

| Problem | Fix |
|---------|-----|
| App can't find device | Phone and M-One must be in the same subnet. Enter the IP manually (router's device list). |
| Radio station does not play | Only plain `http` streams work (see Protocol). |
| "Music server is busy" / library slow | Lyrion answers slowly while it scans (the app waits 30 s and retries a failed connection once). In Lyrion: Settings → Advanced → Rescan: no scheduled full rescan, use "Look for new and changed media files"; Performance: turn off artwork pre-caching; keep the server machine from sleeping. |
| Album stops after two songs | The app was in the background; open it again to continue the queue. |

---

## Architecture

```
UPnPRenderer    — actor: device description, SOAP calls to RenderingControl/AVTransport, DIDL-Lite
LyrionClient    — actor: Lyrion JSON-RPC (artists, albums, genres, songs, search)
RadioDirectory  — built-in stations + radio-browser.info search
NetworkScanner  — unicast SSDP sweep for players, HTTP probe for music servers
StreamRelay     — local http server passing https archive recordings to the M-One
BackgroundKeeper — keeps the app running (silent audio) while the relay is in use
DemoAmplifier   — DEBUG URLProtocol simulating player + server for UI tests
DeviceViewModel — @Published state, 2-second polling, play queue, connection-loss detection
DiscoveryViewModel — scan orchestration, saved players
Views           — SwiftUI, dark theme, orange accents
```

No external dependencies. Pure Swift + SwiftUI + Foundation + Network + Darwin.
