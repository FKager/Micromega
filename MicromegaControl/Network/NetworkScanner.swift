import Foundation
import Darwin

/// Finds network players and music servers on the local subnet.
///
/// Players: a UPnP search (SSDP M-SEARCH) is sent to every address of the
/// subnet one by one. Multicast would need a restricted iOS entitlement and
/// often does not cross Wi-Fi repeaters; plain unicast UDP does both.
/// Music servers: an HTTP probe of the Lyrion port 9000.
enum NetworkScanner {

    struct Renderer: Hashable { let name: String; let location: URL }

    // MARK: - Players

    static func findRenderers(subnet: String? = nil, timeout: TimeInterval = 3) async -> [Renderer] {
        let prefix = subnet ?? localSubnet() ?? "192.168.1"
        let hosts = (1...254).map { "\(prefix).\($0)" }
        let locations = await Task.detached { ssdpUnicast(hosts: hosts, timeout: timeout) }.value
        return await withTaskGroup(of: Renderer?.self) { group in
            for location in locations {
                group.addTask {
                    let renderer = UPnPRenderer(location: location)
                    guard (try? await renderer.load()) != nil else { return nil }
                    let name = await renderer.friendlyName
                    return Renderer(name: name.isEmpty ? location.host ?? "" : name, location: location)
                }
            }
            var out: [Renderer] = []
            for await r in group { if let r { out.append(r) } }
            return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// Finds the player at one address, e.g. typed in by hand.
    static func findRenderer(host: String) async -> Renderer? {
        let found = await Task.detached { ssdpUnicast(hosts: [host], timeout: 2) }.value
        // Fallback: description paths of common network modules.
        let guesses = ["/amr.xml", "/description.xml", "/DeviceDescription.xml"]
            .compactMap { URL(string: "http://\(host):49152\($0)") }
        for location in found + guesses {
            let renderer = UPnPRenderer(location: location)
            if (try? await renderer.load()) != nil {
                let name = await renderer.friendlyName
                return Renderer(name: name.isEmpty ? host : name, location: location)
            }
        }
        return nil
    }

    /// Sends M-SEARCH to each host and collects the LOCATION headers of
    /// media renderers. Blocking; run off the main actor.
    private static func ssdpUnicast(hosts: [String], timeout: TimeInterval) -> [URL] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let message = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\n"
            + "MX: 1\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        let bytes = Array(message.utf8)
        for host in hosts {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(1900).bigEndian
            guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { continue }
            _ = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            usleep(2_000)   // be gentle with small routers
        }

        var found = Set<URL>()
        let end = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < end {
            let n = recv(fd, &buffer, buffer.count, 0)
            guard n > 0 else { continue }
            let text = String(decoding: buffer[0..<n], as: UTF8.self)
            for line in text.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("location:") {
                let value = line.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)
                if let url = URL(string: value) { found.insert(url) }
            }
        }
        return Array(found)
    }

    // MARK: - Music servers

    /// Returns "host:9000" of every Lyrion Music Server on the subnet.
    static func findMusicServers(subnet: String? = nil) async -> [String] {
        let prefix = subnet ?? localSubnet() ?? "192.168.1"
        let hosts = (1...254).map { "\(prefix).\($0)" }
        return await withTaskGroup(of: String?.self) { group in
            var found: [String] = []
            var iterator = hosts.makeIterator()
            func addNext() -> Bool {
                guard let host = iterator.next() else { return false }
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return (try? await LyrionClient(host: host).serverStatus()) != nil ? "\(host):9000" : nil
                }
                return true
            }
            // Bounded concurrency: hundreds of simultaneous connects cause spurious timeouts.
            for _ in 0..<48 { if !addNext() { break } }
            for await result in group {
                if let r = result { found.append(r) }
                _ = addNext()
            }
            return found.sorted()
        }
    }

    // MARK: - Harmony Hub

    /// Returns the addresses of all Harmony Hubs on the subnet (HTTP port 8088).
    static func findHarmonyHubs(subnet: String? = nil) async -> [String] {
        let prefix = subnet ?? localSubnet() ?? "192.168.1"
        let hosts = (1...254).map { "\(prefix).\($0)" }
        return await withTaskGroup(of: String?.self) { group in
            var found: [String] = []
            var iterator = hosts.makeIterator()
            func addNext() -> Bool {
                guard let host = iterator.next() else { return false }
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return (try? await HarmonyHub(host: host).provision()) != nil ? host : nil
                }
                return true
            }
            for _ in 0..<48 { if !addNext() { break } }
            for await result in group {
                if let r = result { found.append(r) }
                _ = addNext()
            }
            return found.sorted()
        }
    }

    // MARK: - Subnet

    /// The local Wi-Fi subnet, e.g. "192.168.1".
    static func localSubnet() -> String? {
        guard let ip = localAddress() else { return nil }
        return ip.components(separatedBy: ".").prefix(3).joined(separator: ".")
    }

    /// This phone's private IPv4 address on the Wi-Fi, e.g. "192.168.1.23".
    static func localAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var candidates: [(name: String, ip: String)] = []
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = current {
            let flags = Int32(ifa.pointee.ifa_flags)
            if flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let addr = ifa.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(MemoryLayout<sockaddr_in>.size),
                               &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: buf)
                    if ip.components(separatedBy: ".").count == 4,
                       ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                        candidates.append((String(cString: ifa.pointee.ifa_name), ip))
                    }
                }
            }
            current = ifa.pointee.ifa_next
        }
        // Prefer Wi-Fi (en0), then other ethernet-like interfaces; avoid cellular and VPN.
        return candidates.first(where: { $0.name == "en0" })?.ip
            ?? candidates.first(where: { $0.name.hasPrefix("en") })?.ip
            ?? candidates.first(where: { !$0.name.hasPrefix("pdp_ip") && !$0.name.hasPrefix("utun") })?.ip
    }
}
