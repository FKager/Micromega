import AVFoundation
import MusicKit

/// Apple Music through the system music player (the Music app's player), so
/// music keeps playing when this app is closed. Apple Music is copy protected
/// and only reaches the M-One over AirPlay: the phone plays, the amplifier is
/// chosen as AirPlay output.
@MainActor
enum AppleMusic {
    static var player: SystemMusicPlayer { SystemMusicPlayer.shared }

    /// Plays an album, playlist, station or recently played item from its start.
    static func play(_ item: some PlayableMusicItem) async throws {
        player.queue = [item]
        try await player.play()
    }

    /// Plays a list of songs or tracks starting with `start`.
    static func play<Item: PlayableMusicItem>(_ items: MusicItemCollection<Item>, startingAt start: Item) async throws {
        player.queue = SystemMusicPlayer.Queue(for: items, startingAt: start)
        try await player.play()
    }

    static func play<Item: PlayableMusicItem>(_ items: [Item], startingAt start: Item) async throws {
        player.queue = SystemMusicPlayer.Queue(for: items, startingAt: start)
        try await player.play()
    }

    /// Name of the current audio output, and whether it is AirPlay.
    static var output: (name: String, isAirPlay: Bool) {
        let port = AVAudioSession.sharedInstance().currentRoute.outputs.first
        return (port?.portName ?? "", port?.portType == .airPlay)
    }
}
