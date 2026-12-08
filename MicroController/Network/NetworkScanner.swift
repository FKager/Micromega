import Foundation
import Network
import Darwin

/// Fallback scanner: probes every host on the local subnet for an FSAPI endpoint.
class NetworkScanner {

    static func scan(subnet: String? = nil, ports: [Int] = [80, 2244]) async -> [String] {
        let targetSubnet = subnet ?? (localSubnet() ?? "192.168.1")

        return await withTaskGroup(of: String?.self) { group -> [String] in
            for i in 1...254 {
                let host = "\(targetSubnet).\(i)"
                for port in ports {
                    group.addTask {
                        await isFSAPIDevice(host: host, port: port) ? host : nil
                    }
                }
            }
            var found = Set<String>()
            for await result in group {
                if let h = result { found.insert(h) }
            }
            return Array(found)
        }
    }

    // Try fetching a known FSAPI node to confirm the device is an M-One
    private static func isFSAPIDevice(host: String, port: Int) async -> Bool {
        guard let url = URL(string: "http://\(host):\(port)/fsapi/GET/netRemote.sys.info.friendlyName?pin=1234&sid=1234567890") else {
            return false
        }
        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.httpMethod = "GET"
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
            let body = String(data: data, encoding: .utf8) ?? ""
            return body.contains("<fsapiResponse>")
        } catch {
            return false
        }
    }

    // Determine the local Wi-Fi subnet (e.g. "192.168.1")
    static func localSubnet() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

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
                        return "\(parts[0]).\(parts[1]).\(parts[2])"
                    }
                }
            }
            current = ifa.pointee.ifa_next
        }
        return nil
    }
}
