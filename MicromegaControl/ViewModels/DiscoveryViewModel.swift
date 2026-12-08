import Foundation
import SwiftUI

@MainActor
class DiscoveryViewModel: ObservableObject {
    enum ScanState {
        case idle
        case scanning
        case done([Device])
        case error(String)
    }

    @Published var state: ScanState = .idle
    @Published var manualIP = ""
    @Published var isCheckingManual = false
    @Published var manualError: String?

    private var scanTask: Task<Void, Never>?

    var savedDevices: [Device] {
        get { UserDefaults.standard.savedDevices }
        set { UserDefaults.standard.savedDevices = newValue }
    }

    func startScan() {
        state = .scanning
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            // Look for a music server at the same time, if none is set yet.
            async let servers: Void = Self.findMusicServerIfNeeded()
            async let hubs: Void = Self.findHarmonyHubIfNeeded()
            let renderers = await NetworkScanner.findRenderers()
            _ = await (servers, hubs)
            guard let self, !Task.isCancelled else { return }
            let devices = renderers.map { r in
                // Keep the id of a known player so it stays one entry in "Recent".
                let known = self.savedDevices.first { $0.location == r.location }
                return Device(id: known?.id ?? UUID(), name: r.name, location: r.location)
            }
            self.state = devices.isEmpty ? .error(String(localized: "No amplifier found on this network.")) : .done(devices)
            AccessibilityNotification.Announcement(devices.isEmpty
                ? String(localized: "No amplifier found on this network.")
                : String(localized: "\(devices.count) amplifiers found")).post()
        }
    }

    private static func findMusicServerIfNeeded() async {
        guard MusicServerSetting.address.isEmpty else { return }
        if let first = await NetworkScanner.findMusicServers().first {
            MusicServerSetting.address = first
        }
    }

    private static func findHarmonyHubIfNeeded() async {
        guard HarmonySetting.host.isEmpty else { return }
        if let first = await NetworkScanner.findHarmonyHubs().first {
            HarmonySetting.host = first
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        state = .idle
    }

    /// Checks a typed-in address and returns the player found there.
    func checkManualAddress() async -> Device? {
        var host = manualIP.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["http://", "https://"] where host.lowercased().hasPrefix(prefix) {
            host = String(host.dropFirst(prefix.count))
        }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
        guard !host.isEmpty else { return nil }
        manualError = nil
        isCheckingManual = true
        defer { isCheckingManual = false }
        guard let r = await NetworkScanner.findRenderer(host: host) else {
            manualError = String(localized: "No network player answers at \(host).")
            AccessibilityNotification.Announcement(manualError!).post()
            return nil
        }
        return Device(name: r.name, location: r.location)
    }

    func updateDevice(_ device: Device) {
        var list = savedDevices
        guard let i = list.firstIndex(where: { $0.id == device.id }) else { return }
        list[i].name = device.name
        savedDevices = list
        objectWillChange.send()
    }

    func saveDevice(_ device: Device) {
        var list = savedDevices
        list.removeAll { $0.id == device.id || $0.location == device.location }
        list.insert(device, at: 0)
        savedDevices = Array(list.prefix(5))
        objectWillChange.send()
    }

    func removeDevice(_ device: Device) {
        savedDevices = savedDevices.filter { $0.id != device.id }
        objectWillChange.send()
    }
}

/// Address of the Lyrion Music Server, e.g. "192.168.31.80:9000".
enum MusicServerSetting {
    static let key = "musicServer"
    static var address: String {
        get { UserDefaults.standard.string(forKey: key) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}
