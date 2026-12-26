import AVFoundation
import UIKit

/// Keeps the app running while the amplifier plays an archive recording
/// through `StreamRelay`: the phone serves the recording, so iOS must not
/// suspend the app when the screen locks or another app comes to the front.
///
/// Only an app that plays audio may keep running in the background, so the
/// app plays silence, mixed with other audio, for as long as it is needed.
/// When the phone's output is AirPlay (e.g. still the M-One after Apple
/// Music), the silence would go to that device and could take it over, so
/// the app then only asks iOS for the usual few extra minutes and keeps the
/// screen from locking by itself.
@MainActor
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()

    /// True while the app keeps itself running for the amplifier.
    private(set) var isKeeping = false

    /// How long the app keeps running after the amplifier stopped fetching:
    /// covers seeking, pausing and the step to the next part of a program.
    var grace: Duration = .seconds(600)
    /// How long a paused program keeps the app running: the amplifier may
    /// drop its connection while paused and fetch again on continuing.
    var pauseHold: Duration = .seconds(3600)

    private var relayActive = false
    private var isHoldingForPause = false
    private var pauseTask: Task<Void, Never>?

    private var player: AVAudioPlayer?
    private var stopTask: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init)
            guard type == .ended else { return }
            // After a phone call: start the silence again.
            MainActor.assumeIsolated { BackgroundKeeper.shared.refreshAudio() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                                            queue: .main) { _ in
            MainActor.assumeIsolated { BackgroundKeeper.shared.refreshAudio() }
        })
    }

    /// The relay is passing on a recording (true) or has no connection left (false).
    func setRelayActive(_ active: Bool) {
        relayActive = active
        if active {
            keep()
        } else {
            scheduleStop()
        }
    }

    /// A program passed on by the relay is paused (true) or goes on or ends
    /// (false). While paused the app keeps running, up to `pauseHold`, so the
    /// relay is still there when the amplifier fetches again.
    func setPaused(_ paused: Bool) {
        pauseTask?.cancel()
        pauseTask = nil
        isHoldingForPause = paused
        if paused {
            RelayLog.shared.add("keeping the app running for the pause")
            keep()
            pauseTask = Task { [weak self, pauseHold] in
                try? await Task.sleep(for: pauseHold)
                guard !Task.isCancelled, let self else { return }
                RelayLog.shared.add("pause hold over")
                self.isHoldingForPause = false
                self.scheduleStop()
            }
        } else {
            scheduleStop()
        }
    }

    private func keep() {
        stopTask?.cancel()
        stopTask = nil
        guard !isKeeping else { return }
        RelayLog.shared.add("app keeps running (output \(Self.outputIsAirPlay ? "AirPlay: screen stays on" : "not AirPlay: silence"))")
        isKeeping = true
        beginBackgroundTask()
        refreshAudio()
    }

    /// Stops keeping after `grace`, once nothing needs the app any more.
    private func scheduleStop() {
        guard isKeeping, !relayActive, !isHoldingForPause, stopTask == nil else { return }
        stopTask = Task { [weak self, grace] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    private func stop() {
        RelayLog.shared.add("app stops keeping itself running")
        stopTask = nil
        isKeeping = false
        stopAudio()
        UIApplication.shared.isIdleTimerDisabled = false
        endBackgroundTask()
    }

    // MARK: - Silence

    private static var outputIsAirPlay: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    /// Plays silence while keeping and the output is not AirPlay; stops it otherwise.
    private func refreshAudio() {
        startAudioIfPossible()
        // Without silence the app is suspended in the background: keep the screen on.
        UIApplication.shared.isIdleTimerDisabled = isKeeping && player == nil
    }

    private func startAudioIfPossible() {
        guard isKeeping, !Self.outputIsAirPlay, !Self.isTesting else { return stopAudio() }
        if let player, player.isPlaying { return }
        stopAudio()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(data: Self.silence)
            player.numberOfLoops = -1
            guard player.play() else { return stopAudio() }
            self.player = player
        } catch {
            stopAudio()
        }
    }

    private func stopAudio() {
        guard let player else { return }
        player.stop()
        self.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Unit tests run the relay without a sound system to talk to.
    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// One second of silence as a WAV file: 8 kHz, mono, 16 bit.
    private static let silence: Data = {
        let rate: UInt32 = 8000, samples = rate
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); add(UInt32(36 + samples * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
        add(rate); add(rate * 2); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); add(UInt32(samples * 2))
        data.append(Data(count: Int(samples * 2)))
        return data
    }()

    // MARK: - Extra time without audio

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "StreamRelay") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
