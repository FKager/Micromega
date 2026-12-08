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
    @Published var manualIP   = ""
    @Published var manualPort = "80"
    @Published var pin        = "1234"

    private var scanTask: Task<Void, Never>?

    var savedDevices: [Device] {
        get { UserDefaults.standard.savedDevices }
        set { UserDefaults.standard.savedDevices = newValue }
    }

    func startScan() {
        state = .scanning
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            guard let self else { return }

            var hostSet = Set<String>()

            // Phase 1: SSDP multicast (fast, works if device responds)
            let ssdpHosts = await SSDPDiscovery.search(timeout: 3.0)
            hostSet.formUnion(ssdpHosts)

            if Task.isCancelled { return }

            // Phase 2: IP scan fallback if SSDP finds nothing
            if hostSet.isEmpty {
                let scanned = await NetworkScanner.scan()
                hostSet.formUnion(scanned)
            }

            if Task.isCancelled { return }

            // Probe each host to get the friendly name and confirm port
            var devices: [Device] = []
            for host in hostSet {
                if Task.isCancelled { break }
                for port in [80, 2244] {
                    let probe = Device(host: host, port: port, pin: self.pin)
                    let c = FSAPIClient(device: probe)
                    if let v = try? await c.get(FSNode.friendlyName), let name = v.string {
                        var d = probe
                        d.name = name
                        devices.append(d)
                        break
                    }
                }
            }

            if Task.isCancelled { return }
            self.state = devices.isEmpty ? .error("No M-One devices found on the network") : .done(devices)
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        state = .idle
    }

    func buildManualDevice() -> Device? {
        let host = manualIP.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let port = Int(manualPort) else { return nil }
        return Device(host: host, port: port, pin: pin)
    }

    func saveDevice(_ device: Device) {
        var list = savedDevices
        list.removeAll { $0.host == device.host && $0.port == device.port }
        list.insert(device, at: 0)
        savedDevices = Array(list.prefix(5))
    }

    func removeDevice(_ device: Device) {
        savedDevices = savedDevices.filter { $0.id != device.id }
    }
}
