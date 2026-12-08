import Foundation
import Combine
import SwiftUI

enum PlayAction: Int {
    case play     = 1
    case pause    = 2
    case next     = 3
    case previous = 4
}

@MainActor
final class DeviceViewModel: ObservableObject {
    enum ConnectionState: Equatable {
        case connecting
        case connected
        case lost          // was connected, polling currently failing
        case failed(String)
    }

    @Published private(set) var device: Device
    let client: FSAPIClient

    @Published var connection: ConnectionState = .connecting
    @Published var isPoweredOn   = false
    @Published var volume: Int   = 0
    @Published var maxVolume: Int = 32
    @Published var isMuted       = false
    @Published var currentMode   = 0
    @Published var modes: [InputMode] = []
    @Published var nowPlayingName    = ""
    @Published var nowPlayingText    = ""
    @Published var nowPlayingArtist  = ""
    @Published var nowPlayingAlbum   = ""
    @Published var nowPlayingArtwork = ""
    @Published var playStatus: Int   = 0
    @Published var eqPreset: Int     = 0
    @Published var eqPresets: [FSListItem] = []
    @Published var firmwareVersion   = ""
    @Published var sleepRemaining    = 0   // seconds
    @Published var errorMessage: String? = nil

    /// Called when the device reports its real name so it can be persisted.
    var onDeviceUpdated: ((Device) -> Void)?

    private var pollTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    /// Ignore polled values for a node shortly after the user changed it, so the
    /// UI does not snap back to a stale value that was in flight.
    private var userEditedAt: [String: Date] = [:]
    private let editHold: TimeInterval = 2.5
    private var volumeSendTask: Task<Void, Never>?

    init(device: Device) {
        self.device = device
        self.client = FSAPIClient(device: device)
    }

    var isConnected: Bool { connection == .connected || connection == .lost }

    // MARK: - Lifecycle

    func connect() async {
        connection = .connecting
        do {
            try await client.createSession()
            connection = .connected
            consecutiveFailures = 0
            await loadInitialState()
            startPolling()
        } catch {
            connection = .failed(error.localizedDescription)
        }
    }

    func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        Task { await client.invalidateSession() }
    }

    /// Pause polling while the app is in the background.
    func setActive(_ active: Bool) {
        guard isConnected else { return }
        if active { startPolling() } else { pollTask?.cancel(); pollTask = nil }
    }

    // MARK: - State Loading

    private func loadInitialState() async {
        async let a = refreshPower()
        async let b: Void = refreshVolumeSteps()
        async let c: Void = loadModes()
        async let d: Void = loadDeviceInfo()
        async let e: Void = loadEQPresets()
        _ = await (a, b, c, d, e)
        await regularPoll()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.regularPoll()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func regularPoll() async {
        let ok = await refreshPower()
        guard !Task.isCancelled else { return }
        if ok {
            consecutiveFailures = 0
            if connection == .lost {
                connection = .connected
                announce(String(localized: "Connection restored"))
                if modes.isEmpty { await loadModes() }
            }
        } else {
            consecutiveFailures += 1
            if consecutiveFailures >= 2, connection != .lost {
                connection = .lost
                announce(String(localized: "Connection to the amplifier lost"))
            }
            return
        }
        async let v: Void = refreshVolume()
        async let m: Void = refreshMute()
        async let md: Void = refreshMode()
        async let np: Void = refreshNowPlaying()
        async let sl: Void = refreshSleep()
        _ = await (v, m, md, np, sl)
    }

    // MARK: - Refresh Helpers

    private func held(_ node: String) -> Bool {
        guard let t = userEditedAt[node] else { return false }
        return Date().timeIntervalSince(t) < editHold
    }

    private func markEdited(_ node: String) { userEditedAt[node] = Date() }

    /// Returns whether the device answered (used as the connectivity heartbeat).
    @discardableResult
    private func refreshPower() async -> Bool {
        do {
            let v = try await client.get(FSNode.power)
            if !held(FSNode.power) { isPoweredOn = (v.int ?? 0) == 1 }
            return true
        } catch FSAPIError.nodeNotFound {
            return true
        } catch {
            return false
        }
    }
    private func refreshVolumeSteps() async {
        // volumeSteps is the number of steps, so the max value is steps - 1.
        if let v = try? await client.get(FSNode.volumeSteps), let steps = v.int, steps > 1 {
            maxVolume = steps - 1
        }
    }
    private func refreshVolume() async {
        if let v = try? await client.get(FSNode.volume), !held(FSNode.volume) { volume = v.int ?? 0 }
    }
    private func refreshMute() async {
        if let v = try? await client.get(FSNode.mute), !held(FSNode.mute) { isMuted = (v.int ?? 0) == 1 }
    }
    private func refreshMode() async {
        if let v = try? await client.get(FSNode.mode), !held(FSNode.mode) { currentMode = v.int ?? 0 }
    }
    private func refreshSleep() async {
        if let v = try? await client.get(FSNode.sleep) { sleepRemaining = v.int ?? 0 }
    }
    private func loadModes() async {
        if let items = try? await client.list(FSNode.validModes) {
            modes = items.map { InputMode(id: $0.id, label: $0.label, isSelectable: $0.isSelectable) }
        }
    }
    private func loadDeviceInfo() async {
        if let v = try? await client.get(FSNode.version) { firmwareVersion = v.string ?? "" }
        if let v = try? await client.get(FSNode.friendlyName), let name = v.string, !name.isEmpty, name != device.name {
            device.name = name
            onDeviceUpdated?(device)
        }
    }
    private func loadEQPresets() async {
        if let items = try? await client.list(FSNode.eqPresets) { eqPresets = items }
        if let v = try? await client.get(FSNode.eqPreset) { eqPreset = v.int ?? 0 }
    }

    private func refreshNowPlaying() async {
        async let n = try? client.get(FSNode.playInfoName)
        async let t = try? client.get(FSNode.playInfoText)
        async let a = try? client.get(FSNode.playInfoArtist)
        async let al = try? client.get(FSNode.playInfoAlbum)
        async let g = try? client.get(FSNode.playInfoGraphic)
        async let st = try? client.get(FSNode.playStatus)

        let (name, text, artist, album, graphic, status) = await (n, t, a, al, g, st)
        nowPlayingName    = name?.string   ?? ""
        nowPlayingText    = text?.string   ?? ""
        nowPlayingArtist  = artist?.string ?? ""
        nowPlayingAlbum   = album?.string  ?? ""
        nowPlayingArtwork = graphic?.string ?? ""
        playStatus        = status?.int ?? 0
    }

    // MARK: - Controls

    private func send(_ node: String, _ value: Int, revert: (() -> Void)? = nil) {
        markEdited(node)
        Task {
            do {
                try await client.set(node, value: "\(value)")
                markEdited(node)
            } catch {
                revert?()
                errorMessage = error.localizedDescription
            }
        }
    }

    func togglePower() {
        let old = isPoweredOn
        isPoweredOn.toggle()
        send(FSNode.power, isPoweredOn ? 1 : 0) { [weak self] in self?.isPoweredOn = old }
    }

    /// Updates the UI immediately and sends the newest value to the device,
    /// coalescing rapid changes (slider drags, repeated taps).
    func setVolume(_ value: Int) {
        let clamped = max(0, min(value, maxVolume))
        volume = clamped
        markEdited(FSNode.volume)
        volumeSendTask?.cancel()
        volumeSendTask = Task {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            try? await client.set(FSNode.volume, value: "\(clamped)")
            markEdited(FSNode.volume)
        }
    }

    func toggleMute() {
        let old = isMuted
        isMuted.toggle()
        send(FSNode.mute, isMuted ? 1 : 0) { [weak self] in self?.isMuted = old }
    }

    func selectMode(_ id: Int) {
        let old = currentMode
        currentMode = id
        nowPlayingName = ""; nowPlayingArtist = ""; nowPlayingAlbum = ""
        nowPlayingText = ""; nowPlayingArtwork = ""
        send(FSNode.mode, id) { [weak self] in self?.currentMode = old }
    }

    func playControl(_ action: PlayAction) {
        Task {
            do { try await client.set(FSNode.playControl, value: "\(action.rawValue)") }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func setEQPreset(_ preset: Int) {
        let old = eqPreset
        eqPreset = preset
        send(FSNode.eqPreset, preset) { [weak self] in self?.eqPreset = old }
    }

    func setSleepTimer(minutes: Int) {
        sleepRemaining = minutes * 60
        send(FSNode.sleep, minutes * 60)
    }

    private func announce(_ text: String) {
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(message).post()
    }

    // MARK: - Computed

    /// Spoken summary of what is playing, e.g. "So What, Miles Davis, Kind of Blue".
    var nowPlayingSummary: String {
        [nowPlayingName, nowPlayingArtist.isEmpty ? nowPlayingText : nowPlayingArtist, nowPlayingAlbum]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    var volumeDescription: String {
        isMuted ? String(localized: "Muted, \(volume) of \(maxVolume)")
                : String(localized: "\(volume) of \(maxVolume)")
    }

    var currentModeName: String {
        modes.first(where: { $0.id == currentMode })?.label ?? "—"
    }

    var currentModeIcon: String {
        modes.first(where: { $0.id == currentMode })?.icon ?? "hifispeaker"
    }

    var isPlaying: Bool { playStatus == 2 }
    var hasNowPlayingInfo: Bool { !nowPlayingName.isEmpty || !nowPlayingArtist.isEmpty }
}
