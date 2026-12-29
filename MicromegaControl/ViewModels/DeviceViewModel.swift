import Foundation
import MusicKit
import SwiftUI

@MainActor
final class DeviceViewModel: ObservableObject {
    enum ConnectionState: Equatable {
        case connecting
        case connected
        case lost          // was connected, polling currently failing
        case failed(String)
    }

    @Published private(set) var device: Device
    /// The amplifier's network player.
    let amplifier: UPnPRenderer

    /// Where radio, archives, TV and the music library play.
    enum Destination: String { case amplifier, phone }
    @Published private(set) var destination: Destination =
        Destination(rawValue: UserDefaults.standard.string(forKey: "playDestination") ?? "") ?? .amplifier

    /// What playback commands go to.
    var renderer: any MediaRenderer { destination == .phone ? PhoneRenderer.shared : amplifier }

    @Published var connection: ConnectionState = .connecting
    @Published var volume = 0
    let maxVolume = 100
    let volumeStep = 2
    @Published var isMuted = false
    @Published var transport: TransportState = .stopped
    @Published var track = TrackInfo()
    @Published private(set) var queue: [PlayItem] = []
    @Published private(set) var queueIndex = 0
    /// The queue as chosen, before relay addresses: to play it again elsewhere.
    private var chosenItems: [PlayItem] = []
    @Published var errorMessage: String?

    /// What the playback controls act on: the amplifier's own network player
    /// (radio, music server, ORF archive) or Apple Music, which the phone
    /// plays and sends to the amplifier over AirPlay.
    enum Source { case amplifier, appleMusic }
    @Published private(set) var source: Source = .amplifier
    @Published private(set) var appleMusicArtwork: Artwork?

    /// Called when the device reports its real name so it can be persisted.
    var onDeviceUpdated: ((Device) -> Void)?

    private var pollTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    /// Ignore polled values shortly after the user changed them, so the UI
    /// does not snap back to a stale value that was in flight.
    private var userEditedAt: [String: Date] = [:]
    private let editHold: TimeInterval = 2.5
    private var volumeSendTask: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    /// Set when this app stops or pauses playback, so a stop is not mistaken
    /// for the end of a song.
    private var userStopped = false
    /// Paused or stopped when the destination changed: "Play" starts this
    /// item of `chosenItems` at the new place, at this position.
    private var restartAfterSwitch: (index: Int, position: Double)?
    /// When a program passed on by the relay was paused.
    private var pausedAt: Date?
    /// A pause longer than this continues from a fresh connection (`reconnect`).
    static let reconnectAfterPause: TimeInterval = 30
    private var lastPolledState: TransportState = .stopped
    private var lastPolledTrack = TrackInfo()

    init(device: Device) {
        self.device = device
        self.amplifier = UPnPRenderer(location: device.location)
        let phone = PhoneRenderer.shared
        phone.onCommand = { [weak self] command in self?.handle(command) }
        phone.onFailure = { [weak self] message in
            self?.errorMessage = String(localized: "The iPhone cannot play this: \(message)")
        }
    }

    // MARK: - Destination

    /// Plays on the amplifier or on this iPhone from now on. What plays goes
    /// on at the new place, recordings at the same position.
    func setDestination(_ new: Destination) {
        guard new != destination else { return }
        let old = renderer
        let wasPlaying = isPlaying && source == .amplifier && currentItem != nil
        let position = track.position
        let items = chosenItems, index = queueIndex
        destination = new
        UserDefaults.standard.set(new.rawValue, forKey: "playDestination")
        endPause()
        announce(new == .phone ? String(localized: "Plays on this iPhone")
                               : String(localized: "Plays on \(device.name)"))
        Task {
            try? await old.stop()
            await poll()
            guard wasPlaying, items.indices.contains(index) else {
                transport = .stopped
                // Paused: the queue belongs to the old place; Play starts it here.
                if source == .amplifier, items.indices.contains(index) {
                    restartAfterSwitch = (index, items[index].isRadio ? 0 : position)
                }
                return
            }
            await playNow(items, startAt: index)
            if !items[index].isRadio, position > 3 {
                try? await Task.sleep(for: .seconds(1))
                try? await renderer.seek(to: position)
                track.position = position
                markEdited("position")
            }
        }
    }

    /// The lock screen's and headphones' buttons while the iPhone plays.
    private func handle(_ command: PhoneRenderer.Command) {
        guard destination == .phone, source == .amplifier else { return }
        switch command {
        case .play: resume()
        case .pause: pause()
        case .toggle: togglePlayPause()
        case .next: next()
        case .previous: previous()
        case .skip(let seconds): skip(by: seconds)
        case .seek(let seconds): seek(to: seconds)
        }
    }

    var isConnected: Bool { connection == .connected || connection == .lost }

    // MARK: - Lifecycle

    func connect() async {
        connection = .connecting
        do {
            try await amplifier.load()
            let name = await amplifier.friendlyName
            if !name.isEmpty, name != device.name {
                device.name = name
                onDeviceUpdated?(device)
            }
            connection = .connected
            consecutiveFailures = 0
            await poll()
            startPolling()
        } catch {
            connection = .failed(error.localizedDescription)
        }
    }

    func disconnect() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Pause polling while the app is in the background, unless it keeps
    /// running for an archive recording: polling starts the next part.
    func setActive(_ active: Bool) {
        guard isConnected else { return }
        // Playing on the iPhone: it runs in the background anyway, and polling moves the queue on.
        let phonePlays = destination == .phone && isPlaying
        if active { startPolling() } else if !BackgroundKeeper.shared.isKeeping && !phonePlays {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { break }
                await self.poll()
            }
        }
    }

    // MARK: - Polling

    private func held(_ key: String) -> Bool {
        guard let t = userEditedAt[key] else { return false }
        return Date().timeIntervalSince(t) < editHold
    }

    private func markEdited(_ key: String) { userEditedAt[key] = Date() }

    private func poll() async {
        // The transport state doubles as the connectivity heartbeat.
        guard let state = try? await renderer.transportState() else {
            consecutiveFailures += 1
            if consecutiveFailures >= 2, connection != .lost {
                connection = .lost
                announce(String(localized: "Connection to the amplifier lost"))
            }
            return
        }
        consecutiveFailures = 0
        if connection == .lost {
            connection = .connected
            announce(String(localized: "Connection restored"))
        }
        if source == .appleMusic {
            refreshAppleMusic()
            async let v = try? renderer.volume()
            async let m = try? renderer.isMuted()
            let (vol, mute) = await (v, m)
            if let vol, !held("volume") { volume = vol }
            if let mute, !held("mute") { isMuted = mute }
            return
        }
        if !held("transport") { transport = state }

        async let v = try? renderer.volume()
        async let m = try? renderer.isMuted()
        async let t = try? renderer.trackInfo()
        let (vol, mute, info) = await (v, m, t)
        if let vol, !held("volume") { volume = vol }
        if let mute, !held("mute") { isMuted = mute }
        if var info {
            if held("position") { info.position = track.position }
            track = info
        }

        await followQueue(state: state, info: info ?? track)
        lastPolledState = state
        lastPolledTrack = info ?? track
    }

    /// Keeps the play queue in step with the amplifier: notices when it moved
    /// on to the preloaded next song, and starts the next song itself when the
    /// amplifier stopped at the end of one.
    private func followQueue(state: TransportState, info: TrackInfo) async {
        guard !queue.isEmpty, queueIndex < queue.count else { return }
        let next = queueIndex + 1
        if next < queue.count, info.uri == queue[next].url.absoluteString {
            queueIndex = next
            try? await renderer.loadNext(queueIndex + 1 < queue.count ? queue[queueIndex + 1] : nil)
            return
        }
        let endedByItself = state == .stopped && lastPolledState == .playing && !userStopped
            && !queue[queueIndex].isRadio
            && (lastPolledTrack.uri.isEmpty || lastPolledTrack.uri == queue[queueIndex].url.absoluteString)
        if endedByItself, next < queue.count {
            queueIndex = next
            await startCurrent()
        }
    }

    // MARK: - Playback

    var currentItem: PlayItem? { queue.indices.contains(queueIndex) ? queue[queueIndex] : nil }
    var hasNext: Bool { source == .appleMusic || queueIndex + 1 < queue.count }
    var hasPrevious: Bool { queueIndex > 0 }
    /// "Previous" restarts or goes back: for songs and recordings, not live radio.
    var canGoBack: Bool { source == .appleMusic || (currentItem != nil && currentItem?.isRadio != true) }
    /// Live radio has no previous or next title.
    var isLiveRadio: Bool { source == .amplifier && currentItem?.isRadio == true }
    var isPlaying: Bool { transport == .playing || transport == .transitioning }
    var canPlay: Bool { currentItem != nil || !track.uri.isEmpty }

    /// Plays a list of songs (or one station) starting at `index`.
    func play(_ items: [PlayItem], startAt index: Int = 0) {
        guard items.indices.contains(index) else { return }
        leaveAppleMusic()
        Task {
            await playNow(items, startAt: index)
            announce(String(localized: "Playing \(items[index].title)"))
        }
    }

    private func playNow(_ items: [PlayItem], startAt index: Int) async {
        restartAfterSwitch = nil
        chosenItems = items
        // https recordings and TV sound reach the amplifier through the app;
        // the iPhone plays them directly.
        if destination == .amplifier, items.contains(where: { StreamRelay.needsRelay($0.url) }) {
            do {
                queue = try await StreamRelay.shared.prepare(items)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        } else {
            queue = items
        }
        queueIndex = index
        await startCurrent()
    }

    private func startCurrent() async {
        guard let item = currentItem else { return }
        endPause()
        userStopped = false
        transport = .transitioning
        markEdited("transport")
        track = TrackInfo(title: item.title, artist: item.artist, album: item.album,
                          artworkURL: item.artworkURL, uri: item.url.absoluteString, duration: item.duration)
        do {
            try await renderer.load(item)
            try await renderer.play()
            if hasNext { try? await renderer.loadNext(queue[queueIndex + 1]) }
        } catch {
            transport = .stopped
            errorMessage = error.localizedDescription
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    /// VoiceOver's Magic Tap (double tap with two fingers): play or pause from
    /// anywhere in the app. Says so when there is nothing to play.
    func magicTap() {
        if canPlay { togglePlayPause() } else { announce(String(localized: "Nothing playing")) }
    }

    func pause() {
        if source == .appleMusic {
            AppleMusic.player.pause()
            transport = .paused
            markEdited("transport")
            return
        }
        userStopped = true
        transport = currentItem?.isRadio == true ? .stopped : .paused
        markEdited("transport")
        if let item = currentItem, !item.isRadio, StreamRelay.shared.serves(item.url) {
            pausedAt = Date()
            BackgroundKeeper.shared.setPaused(true)
            RelayLog.shared.add("paused at \(Int(track.position)) s")
        }
        Task {
            do {
                // Live radio cannot be paused on most renderers: stop it instead.
                if currentItem?.isRadio == true { try await renderer.stop() } else { try await renderer.pause() }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func resume() {
        if source == .appleMusic {
            transport = .playing
            markEdited("transport")
            Task { do { try await AppleMusic.player.play() } catch { errorMessage = error.localizedDescription } }
            return
        }
        if let restart = restartAfterSwitch {
            let items = chosenItems
            Task {
                await playNow(items, startAt: restart.index)
                guard restart.position > 3 else { return }
                try? await Task.sleep(for: .seconds(1))
                try? await renderer.seek(to: restart.position)
                track.position = restart.position
                markEdited("position")
            }
            return
        }
        userStopped = false
        transport = .playing
        markEdited("transport")
        let pause = pausedAt.map { Date().timeIntervalSince($0) }
        endPause()
        if let pause, pause > Self.reconnectAfterPause {
            Task { await reconnect(after: pause) }
            return
        }
        Task {
            do { try await renderer.play() } catch { errorMessage = error.localizedDescription }
        }
    }

    private func endPause() {
        guard pausedAt != nil else { return }
        pausedAt = nil
        BackgroundKeeper.shared.setPaused(false)
    }

    /// Continues a program passed on by the relay after a longer pause: the
    /// M-One may have dropped its connection meanwhile, and its firmware can
    /// hang for good when a "Play" makes it fetch again from a relay that has
    /// moved (another port after iOS suspended the app). So it gets the
    /// program again, at the relay's current address, and jumps back to where
    /// it was paused.
    private func reconnect(after pause: TimeInterval) async {
        guard let item = currentItem else { return }
        let position = track.position
        RelayLog.shared.add("continuing after \(Int(pause)) s pause: loading again at \(Int(position)) s")
        do {
            if let fresh = try await StreamRelay.shared.currentURL(for: item.url), fresh != item.url {
                RelayLog.shared.add("relay moved: \(item.url.port.map(String.init) ?? "?") -> \(fresh.port.map(String.init) ?? "?")")
                queue[queueIndex].url = fresh
            }
            try await renderer.load(queue[queueIndex])
            try await renderer.play()
            if hasNext { try? await renderer.loadNext(queue[queueIndex + 1]) }
            guard position > 3 else { return }
            track.position = position
            markEdited("position")
            // The M-One takes a moment before it accepts a jump in the new recording.
            for attempt in 1...5 {
                try? await Task.sleep(for: .seconds(1))
                do {
                    try await renderer.seek(to: position)
                    markEdited("position")
                    return
                } catch {
                    RelayLog.shared.add("jump back, attempt \(attempt): \(error.localizedDescription)")
                }
            }
            errorMessage = String(localized: "The amplifier cannot jump within this recording.")
        } catch {
            transport = .stopped
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        if source == .appleMusic { pause(); return }
        endPause()
        userStopped = true
        transport = .stopped
        markEdited("transport")
        Task { try? await renderer.stop() }
    }

    func next() {
        if source == .appleMusic {
            Task {
                try? await AppleMusic.player.skipToNextEntry()
                refreshAppleMusic()
            }
            return
        }
        guard hasNext else { return }
        queueIndex += 1
        Task { await startCurrent() }
    }

    /// Restarts the song when more than five seconds have played, else goes back one.
    func previous() {
        if source == .appleMusic {
            Task {
                if AppleMusic.player.playbackTime > 5 {
                    AppleMusic.player.restartCurrentEntry()
                } else {
                    try? await AppleMusic.player.skipToPreviousEntry()
                }
                refreshAppleMusic()
            }
            return
        }
        if track.position > 5 || !hasPrevious {
            Task { await startCurrent() }
        } else {
            queueIndex -= 1
            Task { await startCurrent() }
        }
    }

    // MARK: - Seeking

    /// Length of what is playing: from the amplifier, else from the archive or library.
    var duration: Double { track.duration > 0 ? track.duration : (currentItem?.duration ?? 0) }

    /// Recordings and songs can jump; live radio cannot.
    var canSeek: Bool { (source == .appleMusic || currentItem.map { !$0.isRadio } == true) && duration > 0 }

    func skip(by seconds: Double) { seek(to: track.position + seconds) }

    /// Moves the position at once and sends it to the amplifier, coalescing
    /// quick repeated taps into one jump.
    func seek(to seconds: Double) {
        guard canSeek else { return }
        let target = max(0, min(seconds, duration - 1))
        track.position = target
        markEdited("position")
        seekTask?.cancel()
        if source == .appleMusic {
            AppleMusic.player.playbackTime = target
            return
        }
        seekTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do {
                try await renderer.seek(to: target)
            } catch {
                errorMessage = String(localized: "The amplifier cannot jump within this recording.")
            }
            markEdited("position")
        }
    }

    /// "12:05 of 1:25:00".
    var positionDescription: String {
        String(localized: "\(Self.clock(track.position)) of \(Self.clock(duration))")
    }

    /// 725 -> "12:05", 3725 -> "1:02:05".
    nonisolated static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // MARK: - Apple Music

    /// Called once Apple Music plays: the amplifier's own player stops, and
    /// the controls follow Apple Music.
    func startedAppleMusic() async {
        source = .appleMusic
        restartAfterSwitch = nil
        queue = []
        queueIndex = 0
        userStopped = true
        try? await renderer.stop()
        refreshAppleMusic()
        if !track.title.isEmpty { announce(String(localized: "Playing \(track.title)")) }
    }

    /// Back to the amplifier's own player: Apple Music pauses so AirPlay
    /// does not keep the amplifier busy.
    private func leaveAppleMusic() {
        guard source == .appleMusic else { return }
        AppleMusic.player.pause()
        source = .amplifier
        appleMusicArtwork = nil
        let output = AppleMusic.output
        if output.isAirPlay {
            announce(String(localized: "Sound still goes to \(output.name) over AirPlay. Below the controls is a button to switch back to iPhone."))
        }
    }

    private func refreshAppleMusic() {
        let player = AppleMusic.player
        if !held("transport") {
            switch player.state.playbackStatus {
            case .playing, .seekingForward, .seekingBackward: transport = .playing
            case .paused, .interrupted: transport = .paused
            default: transport = .stopped
            }
        }
        guard let entry = player.queue.currentEntry else { return }
        var info = TrackInfo(title: entry.title, artist: entry.subtitle ?? "", uri: entry.id)
        if case .song(let song) = entry.item {
            info.album = song.albumTitle ?? ""
            info.duration = song.duration ?? 0
        }
        info.position = held("position") ? track.position : player.playbackTime
        track = info
        appleMusicArtwork = entry.artwork
    }

    // MARK: - Volume

    /// Updates the UI immediately and sends the newest value to the device,
    /// coalescing rapid changes (slider drags, repeated taps).
    func setVolume(_ value: Int) {
        let clamped = max(0, min(value, maxVolume))
        volume = clamped
        markEdited("volume")
        volumeSendTask?.cancel()
        volumeSendTask = Task {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            do { try await renderer.setVolume(clamped) } catch { errorMessage = error.localizedDescription }
            markEdited("volume")
        }
    }

    func toggleMute() {
        let old = isMuted
        isMuted.toggle()
        markEdited("mute")
        let muted = isMuted
        Task {
            do { try await renderer.setMuted(muted); markEdited("mute") } catch {
                isMuted = old
                errorMessage = error.localizedDescription
            }
        }
    }

    private func announce(_ text: String) {
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(message).post()
    }

    // MARK: - Display

    /// Title shown and spoken for what is playing. For radio the amplifier
    /// usually reports the station name or the current song as title.
    var displayTitle: String {
        if let item = currentItem, item.isRadio {
            return track.title.isEmpty || track.title == item.title ? item.title : track.title
        }
        return track.title.isEmpty ? (currentItem?.title ?? "") : track.title
    }

    var displaySubtitle: String {
        if let item = currentItem, item.isRadio {
            return displayTitle == item.title ? item.artist : item.title
        }
        return track.artist.isEmpty ? (currentItem?.artist ?? "") : track.artist
    }

    var displayAlbum: String {
        if currentItem?.isRadio == true { return "" }
        return track.album.isEmpty ? (currentItem?.album ?? "") : track.album
    }

    var artworkURL: URL? { track.artworkURL ?? currentItem?.artworkURL }

    /// Spoken summary of what is playing, e.g. "So What, Miles Davis, Kind of Blue".
    var nowPlayingSummary: String {
        [displayTitle, displaySubtitle, displayAlbum].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var transportDescription: String {
        switch transport {
        case .playing: return String(localized: "Playing")
        case .paused: return String(localized: "Paused")
        case .transitioning: return String(localized: "Loading")
        case .stopped, .noMedia, .unknown: return String(localized: "Stopped")
        }
    }

    var volumeDescription: String {
        isMuted ? String(localized: "Muted, \(volume) of \(maxVolume)")
                : String(localized: "\(volume) of \(maxVolume)")
    }

    /// "Song 2 of 9" for albums, empty for radio and single songs.
    var queuePosition: String {
        guard source == .amplifier, queue.count > 1 else { return "" }
        return String(localized: "Song \(queueIndex + 1) of \(queue.count)")
    }
}
