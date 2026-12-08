import Foundation
import Darwin

/// Sends an SSDP M-SEARCH multicast and returns the IP addresses of discovered
/// Frontier Silicon (FSAPI) devices, which is what the Micromega M-One uses.
class SSDPDiscovery {

    static func search(timeout: TimeInterval = 4.0) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let results = performSearch(timeout: timeout)
                continuation.resume(returning: results)
            }
        }
    }

    private static func performSearch(timeout: TimeInterval) -> [String] {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return [] }
        defer { Darwin.close(sock) }

        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))

        var tv = timeval(tv_sec: __darwin_time_t(timeout), tv_usec: 0)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout.size(ofValue: tv)))

        // M-SEARCH targeting Frontier Silicon devices specifically, plus a broad search fallback
        let messages: [String] = [
            "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 3\r\nST: urn:schemas-frontier-silicon-com:fs_reference:fsapi:1\r\n\r\n",
            "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 3\r\nST: ssdp:all\r\n\r\n"
        ]

        var dest = sockaddr_in()
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = CFSwapInt16HostToBig(1900)
        inet_pton(AF_INET, "239.255.255.250", &dest.sin_addr)

        for message in messages {
            message.withCString { cStr in
                withUnsafePointer(to: &dest) { destPtr in
                    destPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = sendto(sock, cStr, strlen(cStr), 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var found = Set<String>()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let n = recv(sock, &buffer, buffer.count - 1, 0)
            if n <= 0 { break }
            guard let raw = String(bytes: buffer.prefix(Int(n)), encoding: .utf8) else { continue }

            let headers = parseHeaders(raw)
            let st  = (headers["st"]  ?? "").lowercased()
            let usn = (headers["usn"] ?? "").lowercased()
            let isFrontierSilicon = st.contains("frontier-silicon") || usn.contains("frontier-silicon")

            if let location = headers["location"] {
                if isFrontierSilicon {
                    if let url = URL(string: location), let host = url.host {
                        found.insert(host)
                    }
                } else if st.contains("ssdp:all") || st == "" {
                    // Broad search: include anything, we'll verify via FSAPI later
                    if let url = URL(string: location), let host = url.host {
                        found.insert(host)
                    }
                }
            }

            // Also parse the sender IP from the response in case Location header is missing
            if isFrontierSilicon, let src = headers["_sender"] {
                found.insert(src)
            }
        }

        return Array(found)
    }

    private static func parseHeaders(_ response: String) -> [String: String] {
        var headers: [String: String] = [:]
        let lines = response.components(separatedBy: "\r\n")
        for line in lines.dropFirst() {
            if let colonIdx = line.firstIndex(of: ":") {
                let key   = String(line[line.startIndex..<colonIdx]).lowercased().trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        return headers
    }
}
