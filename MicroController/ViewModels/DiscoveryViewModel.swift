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

            // Phase 2: IP scan fallback if SSDP finds nothing. On iOS, sending
            // multicast needs a restricted entitlement, so this is the common path.
            if hostSet.isEmpty {
                let scanned = await NetworkScanner.scan(pin: self.pin)
                hostSet.formUnion(scanned)
            }

            if Task.isCancelled { return }

            // Probe each host in parallel to get the friendly name and confirm the port.
            let pin = self.pin
            let devices: [Device] = await withTaskGroup(of: Device?.self) { group in
                for host in hostSet {
                    group.addTask {
                        for port in [80, 2244] {
                            if let name = await FSAPIClient.probeFriendlyName(host: host, port: port, pin: pin) {
                                return Device(name: name.isEmpty ? "Micromega M-One" : name,
                                              host: host, port: port, pin: pin)
                            }
                        }
                        return nil
                    }
                }
                var out: [Device] = []
                for await d in group { if let d { out.append(d) } }
                return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }

            if Task.isCancelled { return }
            self.state = devices.isEmpty ? .error(String(localized: "No amplifier found on this network.")) : .done(devices)
            AccessibilityNotification.Announcement(devices.isEmpty
                ? String(localized: "No amplifier found on this network.")
                : String(localized: "\(devices.count) amplifiers found")).post()
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        state = .idle
    }

    func buildManualDevice() -> Device? {
        var host = manualIP.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["http://", "https://"] where host.lowercased().hasPrefix(prefix) {
            host = String(host.dropFirst(prefix.count))
        }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var port = Int(manualPort.trimmingCharacters(in: .whitespaces)) ?? 80
        // Allow "host:port" in the address field.
        if let colon = host.lastIndex(of: ":"), let p = Int(host[host.index(after: colon)...]) {
            port = p
            host = String(host[..<colon])
        }
        guard !host.isEmpty, (1...65535).contains(port) else { return nil }
        let d = Device(host: host, port: port, pin: pin.isEmpty ? "1234" : pin)
        return d.baseURL == nil ? nil : d
    }

    func updateDevice(_ device: Device) {
        var list = savedDevices
        guard let i = list.firstIndex(where: { $0.host == device.host && $0.port == device.port }) else { return }
        list[i].name = device.name
        savedDevices = list
        objectWillChange.send()
    }

    func saveDevice(_ device: Device) {
        var list = savedDevices
        list.removeAll { $0.host == device.host && $0.port == device.port }
        list.insert(device, at: 0)
        savedDevices = Array(list.prefix(5))
        objectWillChange.send()
    }

    func removeDevice(_ device: Device) {
        savedDevices = savedDevices.filter { $0.id != device.id }
        objectWillChange.send()
    }
}
