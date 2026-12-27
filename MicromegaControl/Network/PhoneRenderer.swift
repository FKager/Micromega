import AVFoundation
import MediaPlayer
import UIKit

/// Plays on this iPhone instead of the amplifier: radio, archives, TV sound
/// (HLS directly, no relay needed), saved programs and the music library.
/// Plays on in the background and with the screen locked, shows in the
/// lock screen's Now Playing and answers its buttons and those of headphones.
@MainActor
final class PhoneRenderer: MediaRenderer {
    static let shared = PhoneRenderer()

    /// The buttons of the lock screen, Control Center and headphones.
    enum Command { case play, pause, toggle, next, previous, skip(Double), seek(Double) }
    var onCommand: ((Command) -> Void)?
    /// An item could not be played (e.g. the server refused it).
    var onFailure: ((String) -> Void)?

    private let player = AVQueuePlayer()
    /// What each queued player item plays.
    private var items: [ObjectIdentifier: PlayItem] = [:]
    /// The item to play again after a stop.
    private var current: PlayItem?
    private var stopped = true
    private var reportedFailure: ObjectIdentifier?
    private var artworkTask: Task<Void, Never>?
    /// Watches each queued item: a failed one leaves the queue without a word.
    private var statusObservers: [ObjectIdentifier: NSKeyValueObservation] = [:]

    private init() {
        player.actionAtItemEnd = .advance
        let stored = UserDefaults.standard.object(forKey: "phoneVolume") as? Int ?? 100
        player.volume = Float(stored) / 100
        setUpCommands()
    }

    // MARK: - MediaRenderer

    func volume() async throws -> Int { Int((player.volume * 100).rounded()) }

    func setVolume(_ value: Int) async throws {
        let value = min(100, max(0, value))
        player.volume = Float(value) / 100
        UserDefaults.standard.set(value, forKey: "phoneVolume")
    }

    func isMuted() async throws -> Bool { player.isMuted }
    func setMuted(_ muted: Bool) async throws { player.isMuted = muted }

    func transportState() async throws -> TransportState {
        guard let item = player.currentItem else { return .stopped }
        if item.status == .failed {
            let id = ObjectIdentifier(item)
            if reportedFailure != id {
                reportedFailure = id
                onFailure?(item.error?.localizedDescription ?? String(localized: "The iPhone cannot play this."))
            }
            stopped = true
            player.removeAllItems()
            updateNowPlaying()
            return .stopped
        }
        switch player.timeControlStatus {
        case .playing: return .playing
        case .waitingToPlayAtSpecifiedRate: return .transitioning
        default: return stopped ? .stopped : .paused
        }
    }

    func trackInfo() async throws -> TrackInfo {
        guard let item = player.currentItem, let playing = items[ObjectIdentifier(item)] else { return TrackInfo() }
        let position = item.currentTime().seconds
        let length = item.duration.seconds
        updateNowPlaying()
        return TrackInfo(title: playing.title, artist: playing.artist, album: playing.album,
                         artworkURL: playing.artworkURL, uri: playing.url.absoluteString,
                         position: position.isFinite ? position : 0,
                         duration: length.isFinite && length > 0 ? length : playing.duration)
    }

    func load(_ item: PlayItem) async throws {
        player.removeAllItems()
        items = [:]
        statusObservers = [:]
        current = item
        player.insert(playerItem(for: item), after: nil)
        stopped = false
        updateNowPlaying(loadArtwork: true)
    }

    func loadNext(_ item: PlayItem?) async throws {
        // Keep the playing item, drop what was preloaded after it.
        for queued in player.items().dropFirst() {
            player.remove(queued)
            items[ObjectIdentifier(queued)] = nil
            statusObservers[ObjectIdentifier(queued)] = nil
        }
        guard let item, let playing = player.currentItem else { return }
        player.insert(playerItem(for: item), after: playing)
    }

    func play() async throws {
        try activateSession()
        if player.currentItem == nil, let current {
            // After a stop: play the item again (live streams from the live edge).
            player.insert(playerItem(for: current), after: nil)
        }
        stopped = false
        player.play()
        updateNowPlaying(loadArtwork: true)
    }

    func pause() async throws {
        player.pause()
        updateNowPlaying()
    }

    func stop() async throws {
        // Play again starts what was playing, not the first of the queue.
        if let item = player.currentItem, let playing = items[ObjectIdentifier(item)] { current = playing }
        player.pause()
        player.removeAllItems()
        items = [:]
        statusObservers = [:]
        stopped = true
        updateNowPlaying()
    }

    func seek(to seconds: Double) async throws {
        await player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
        updateNowPlaying()
    }

    /// For tests and the log: the player's state.
    var debugDescription: String {
        let item = player.currentItem
        return "items=\(player.items().count) status=\(item?.status.rawValue ?? -1) "
            + "control=\(player.timeControlStatus.rawValue) reason=\(player.reasonForWaitingToPlay?.rawValue ?? "-") "
            + "error=\(item?.error?.localizedDescription ?? "-")"
    }

    // MARK: - Items

    private func playerItem(for item: PlayItem) -> AVPlayerItem {
        // Live TV is marked "#live" for the relay; the player needs no mark.
        var components = URLComponents(url: item.url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        let url = components?.url ?? item.url
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPUserAgentKey": "MicromegaControl/1.1"])
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = item.isRadio ? 10 : 0
        let id = ObjectIdentifier(playerItem)
        items[id] = item
        statusObservers[id] = playerItem.observe(\.status) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let message = observed.error?.localizedDescription
            Task { @MainActor in self?.failed(id, message: message) }
        }
        return playerItem
    }

    private func failed(_ id: ObjectIdentifier, message: String?) {
        guard items[id] != nil, reportedFailure != id else { return }
        reportedFailure = id
        RelayLog.shared.add("iPhone cannot play \(items[id]?.url.host ?? ""): \(message ?? "-")")
        onFailure?(message ?? String(localized: "The iPhone cannot play this."))
        if player.items().isEmpty {
            stopped = true
            updateNowPlaying()
        }
    }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
    }

    // MARK: - Lock screen

    private var artwork: (url: URL, image: MPMediaItemArtwork)?

    private func updateNowPlaying(loadArtwork: Bool = false) {
        let center = MPNowPlayingInfoCenter.default()
        guard !stopped, let item = player.currentItem, let playing = items[ObjectIdentifier(item)] else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: playing.title,
            MPMediaItemPropertyArtist: playing.artist,
            MPNowPlayingInfoPropertyIsLiveStream: playing.isRadio,
            MPNowPlayingInfoPropertyPlaybackRate: player.rate,
        ]
        if !playing.album.isEmpty { info[MPMediaItemPropertyAlbumTitle] = playing.album }
        if !playing.isRadio {
            let length = item.duration.seconds
            info[MPMediaItemPropertyPlaybackDuration] = length.isFinite && length > 0 ? length : playing.duration
            let position = item.currentTime().seconds
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position.isFinite ? position : 0
        }
        if let artwork, artwork.url == playing.artworkURL { info[MPMediaItemPropertyArtwork] = artwork.image }
        center.nowPlayingInfo = info
        center.playbackState = player.timeControlStatus == .paused ? .paused : .playing
        let commands = MPRemoteCommandCenter.shared()
        commands.skipForwardCommand.isEnabled = !playing.isRadio
        commands.skipBackwardCommand.isEnabled = !playing.isRadio
        commands.changePlaybackPositionCommand.isEnabled = !playing.isRadio
        if loadArtwork, let url = playing.artworkURL, artwork?.url != url { fetchArtwork(url) }
    }

    private func fetchArtwork(_ url: URL) {
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data),
                  !Task.isCancelled else { return }
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self?.artwork = (url, art)
            self?.updateNowPlaying()
        }
    }

    private func setUpCommands() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping (MPRemoteCommandEvent) -> Command?) {
            command.addTarget { [weak self] event in
                guard let action = action(event) else { return .commandFailed }
                MainActor.assumeIsolated { self?.onCommand?(action) }
                return .success
            }
        }
        on(center.playCommand) { _ in .play }
        on(center.pauseCommand) { _ in .pause }
        on(center.togglePlayPauseCommand) { _ in .toggle }
        on(center.nextTrackCommand) { _ in .next }
        on(center.previousTrackCommand) { _ in .previous }
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.preferredIntervals = [15]
        on(center.skipForwardCommand) { _ in .skip(15) }
        on(center.skipBackwardCommand) { _ in .skip(-15) }
        on(center.changePlaybackPositionCommand) { event in
            (event as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) }
        }
    }
}
