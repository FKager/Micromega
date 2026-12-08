import Foundation
import Network
import Darwin

/// Fallback scanner: probes every host on the local subnet for an FSAPI endpoint.
class NetworkScanner {

    static func scan(subnet: String? = nil, ports: [Int] = [80, 2244], pin: String = "1234") async -> [String] {
        let targetSubnet = subnet ?? (localSubnet() ?? "192.168.1")
        let targets = (1...254).flatMap { i in ports.map { ("\(targetSubnet).\(i)", $0) } }

        // Bounded concurrency: hundreds of simultaneous connects overwhelm the
        // network stack and cause spurious timeouts.
        return await withTaskGroup(of: String?.self) { group -> [String] in
            var found = Set<String>()
            var iterator = targets.makeIterator()
            func addNext() -> Bool {
                guard let (host, port) = iterator.next() else { return false }
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return await FSAPIClient.probeFriendlyName(host: host, port: port, pin: pin, timeout: 1.5) != nil ? host : nil
                }
                return true
            }
            for _ in 0..<64 { if !addNext() { break } }
            for await result in group {
                if let h = result { found.insert(h) }
                _ = addNext()
            }
            return Array(found)
        }
    }

    // Determine the local Wi-Fi subnet (e.g. "192.168.1")
    static func localSubnet() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var candidates: [(name: String, subnet: String)] = []
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = current {
            let flags = Int32(ifa.pointee.ifa_flags)
            let isUp       = flags & IFF_UP != 0
            let isLoopback = flags & IFF_LOOPBACK != 0
            if isUp && !isLoopback, let addr = ifa.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(MemoryLayout<sockaddr_in>.size),
                               &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: buf)
                    let parts = ip.components(separatedBy: ".")
                    if parts.count == 4,
                       ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                        candidates.append((String(cString: ifa.pointee.ifa_name), "\(parts[0]).\(parts[1]).\(parts[2])"))
                    }
                }
            }
            current = ifa.pointee.ifa_next
        }
        // Prefer Wi-Fi (en0), then other ethernet-like interfaces; avoid cellular (pdp_ip*).
        return candidates.first(where: { $0.name == "en0" })?.subnet
            ?? candidates.first(where: { $0.name.hasPrefix("en") })?.subnet
            ?? candidates.first(where: { !$0.name.hasPrefix("pdp_ip") && !$0.name.hasPrefix("utun") })?.subnet
    }
}
