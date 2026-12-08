import Foundation
import Combine

enum PlayAction: Int {
    case play     = 1
    case pause    = 2
    case next     = 3
    case previous = 4
}

@MainActor
class DeviceViewModel: ObservableObject {
    let device: Device
    let client: FSAPIClient

    @Published var isConnected   = false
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
    @Published var errorMessage: String? = nil

    private var pollTask: Task<Void, Never>?

    init(device: Device) {
        self.device = device
        self.client = FSAPIClient(device: device)
    }

    // MARK: - Lifecycle

    func connect() async {
        do {
            try await client.createSession()
            isConnected = true
            await loadInitialState()
            startPolling()
        } catch {
            isConnected = false
            errorMessage = error.localizedDescription
        }
    }

    func disconnect() {
        pollTask?.cancel()
        client.invalidateSession()
        isConnected = false
    }

    // MARK: - State Loading

    private func loadInitialState() async {
        await withTaskGroup(of: Void.self) { g in
            g.addTask { await self.refreshPower() }
            g.addTask { await self.refreshVolumeSteps() }
            g.addTask { await self.refreshVolume() }
            g.addTask { await self.refreshMute() }
            g.addTask { await self.refreshMode() }
            g.addTask { await self.loadModes() }
            g.addTask { await self.refreshNowPlaying() }
            g.addTask { await self.loadFirmwareVersion() }
            g.addTask { await self.loadEQPresets() }
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.regularPoll()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func regularPoll() async {
        await withTaskGroup(of: Void.self) { g in
            g.addTask { await self.refreshPower() }
            g.addTask { await self.refreshVolume() }
            g.addTask { await self.refreshMute() }
            g.addTask { await self.refreshMode() }
            g.addTask { await self.refreshNowPlaying() }
        }
    }

    // MARK: - Refresh Helpers

    private func refreshPower() async {
        if let v = try? await client.get(FSNode.power) { isPoweredOn = (v.int ?? 0) == 1 }
    }
    private func refreshVolumeSteps() async {
        if let v = try? await client.get(FSNode.volumeSteps) { maxVolume = max(1, v.int ?? 32) }
    }
    private func refreshVolume() async {
        if let v = try? await client.get(FSNode.volume) { volume = v.int ?? 0 }
    }
    private func refreshMute() async {
        if let v = try? await client.get(FSNode.mute) { isMuted = (v.int ?? 0) == 1 }
    }
    private func refreshMode() async {
        if let v = try? await client.get(FSNode.mode) { currentMode = v.int ?? 0 }
    }
    private func loadModes() async {
        if let items = try? await client.list(FSNode.validModes) {
            modes = items.map { InputMode(id: $0.id, label: $0.label, isSelectable: $0.isSelectable) }
        }
    }
    private func loadFirmwareVersion() async {
        if let v = try? await client.get(FSNode.version) { firmwareVersion = v.string ?? "" }
    }
    private func loadEQPresets() async {
        if let items = try? await client.list(FSNode.eqPresets) { eqPresets = items }
        if let v = try? await client.get(FSNode.eqPreset) { eqPreset = v.int ?? 0 }
    }

    private func refreshNowPlaying() async {
        async let n = try? await client.get(FSNode.playInfoName)
        async let t = try? await client.get(FSNode.playInfoText)
        async let a = try? await client.get(FSNode.playInfoArtist)
        async let al = try? await client.get(FSNode.playInfoAlbum)
        async let g = try? await client.get(FSNode.playInfoGraphic)
        async let st = try? await client.get(FSNode.playStatus)

        let (name, text, artist, album, graphic, status) = await (n, t, a, al, g, st)
        nowPlayingName   = name?.string   ?? ""
        nowPlayingText   = text?.string   ?? ""
        nowPlayingArtist = artist?.string ?? ""
        nowPlayingAlbum  = album?.string  ?? ""
        nowPlayingArtwork = graphic?.string ?? ""
        playStatus       = status?.int ?? 0
    }

    // MARK: - Controls

    func togglePower() {
        Task {
            let new = isPoweredOn ? 0 : 1
            isPoweredOn = new == 1
            try? await client.set(FSNode.power, value: "\(new)")
        }
    }

    func setVolume(_ value: Int) {
        let clamped = max(0, min(value, maxVolume))
        volume = clamped
        Task { try? await client.set(FSNode.volume, value: "\(clamped)") }
    }

    func toggleMute() {
        Task {
            let new = isMuted ? 0 : 1
            isMuted = new == 1
            try? await client.set(FSNode.mute, value: "\(new)")
        }
    }

    func selectMode(_ id: Int) {
        Task {
            currentMode = id
            try? await client.set(FSNode.mode, value: "\(id)")
        }
    }

    func playControl(_ action: PlayAction) {
        Task { try? await client.set(FSNode.playControl, value: "\(action.rawValue)") }
    }

    func setEQPreset(_ preset: Int) {
        eqPreset = preset
        Task { try? await client.set(FSNode.eqPreset, value: "\(preset)") }
    }

    func setSleepTimer(minutes: Int) {
        Task { try? await client.set(FSNode.sleep, value: "\(minutes * 60)") }
    }

    // MARK: - Computed

    var currentModeName: String {
        modes.first(where: { $0.id == currentMode })?.label ?? "—"
    }

    var currentModeIcon: String {
        modes.first(where: { $0.id == currentMode })?.icon ?? "headphones"
    }

    var isPlaying: Bool { playStatus == 2 }
    var hasNowPlayingInfo: Bool { !nowPlayingName.isEmpty || !nowPlayingArtist.isEmpty }
}
