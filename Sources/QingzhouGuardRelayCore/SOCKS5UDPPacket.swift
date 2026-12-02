import Darwin
import Foundation

/// RFC 1928 Section 7 SOCKS5 UDP datagram header encoder and decoder.
///
/// Format:
/// ```text
/// +----+------+------+----------+----------+----------+
/// |RSV | FRAG | ATYP | DST.ADDR | DST.PORT |   DATA   |
/// +----+------+------+----------+----------+----------+
/// | 2  |  1   |  1   | Variable |    2     | Variable |
/// +----+------+------+----------+----------+----------+
/// ```
enum SOCKS5UDPPacket {
    enum Destination: Equatable, Sendable {
        case ipv4(in_addr)
        case domain(String)
        case ipv6(in6_addr)

        var formattedHost: String {
            switch self {
            case .ipv4(let addr): return SOCKS5UDPPacket.formatIPv4(addr)
            case .domain(let host): return host
            case .ipv6(let addr): return SOCKS5UDPPacket.formatIPv6(addr)
            }
        }

        static func == (lhs: Destination, rhs: Destination) -> Bool {
            switch (lhs, rhs) {
            case (.ipv4(let a), .ipv4(let b)):
                return a.s_addr == b.s_addr
            case (.domain(let a), .domain(let b)):
                return a == b
            case (.ipv6(let a), .ipv6(let b)):
                return withUnsafeBytes(of: a) { ab in
                    withUnsafeBytes(of: b) { bb in
                        ab.count == bb.count && memcmp(ab.baseAddress, bb.baseAddress, ab.count) == 0
                    }
                }
            default:
                return false
            }
        }
    }

    struct Parsed: Sendable {
        let destination: Destination
        let port: UInt16
        let payload: Data
    }

    /// Decodes a SOCKS5 UDP datagram. Returns `nil` for malformed headers,
    /// non-zero `FRAG` (fragmentation unsupported), unsupported `ATYP`, or `port == 0`.
    static func decode(_ data: Data) -> Parsed? {
        guard data.count >= 4 else { return nil }
        let start = data.startIndex
        // RSV (2 bytes) must be 0x0000; FRAG (1 byte) must be 0x00.
        guard data[start] == 0x00, data[start + 1] == 0x00, data[start + 2] == 0x00 else {
            return nil
        }
        let atyp = data[start + 3]
        switch atyp {
        case 0x01:
            guard data.count >= 10 else { return nil }
            var addr = in_addr()
            withUnsafeMutableBytes(of: &addr) { dst in
                for i in 0..<4 { dst[i] = data[start + 4 + i] }
            }
            let port = UInt16(data[start + 8]) << 8 | UInt16(data[start + 9])
            guard port > 0 else { return nil }
            let payload = data[(start + 10)...]
            return Parsed(destination: .ipv4(addr), port: port, payload: Data(payload))

        case 0x03:
            guard data.count >= 5 else { return nil }
            let len = Int(data[start + 4])
            guard len > 0, data.count >= 5 + len + 2 else { return nil }
            let hostData = data[(start + 5)..<(start + 5 + len)]
            guard let host = String(data: hostData, encoding: .utf8), !host.isEmpty else {
                return nil
            }
            let portIdx = start + 5 + len
            let port = UInt16(data[portIdx]) << 8 | UInt16(data[portIdx + 1])
            guard port > 0 else { return nil }
            let payload = data[(portIdx + 2)...]
            return Parsed(destination: .domain(host), port: port, payload: Data(payload))

        case 0x04:
            guard data.count >= 22 else { return nil }
            var addr = in6_addr()
            withUnsafeMutableBytes(of: &addr) { dst in
                for i in 0..<16 { dst[i] = data[start + 4 + i] }
            }
            let port = UInt16(data[start + 20]) << 8 | UInt16(data[start + 21])
            guard port > 0 else { return nil }
            let payload = data[(start + 22)...]
            return Parsed(destination: .ipv6(addr), port: port, payload: Data(payload))

        default:
            return nil
        }
    }

    static func encodeIPv4(_ addr: in_addr, port: UInt16, payload: Data) -> Data {
        var out = Data(capacity: 10 + payload.count)
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        var a = addr
        withUnsafeBytes(of: &a) { out.append(contentsOf: $0) }
        out.append(UInt8(port >> 8))
        out.append(UInt8(port & 0xFF))
        out.append(payload)
        return out
    }

    static func encodeIPv6(_ addr: in6_addr, port: UInt16, payload: Data) -> Data {
        var out = Data(capacity: 22 + payload.count)
        out.append(contentsOf: [0x00, 0x00, 0x00, 0x04])
        var a = addr
        withUnsafeBytes(of: &a) { out.append(contentsOf: $0) }
        out.append(UInt8(port >> 8))
        out.append(UInt8(port & 0xFF))
        out.append(payload)
        return out
    }

    private static func formatIPv4(_ addr: in_addr) -> String {
        var a = addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
        let nul = buf.firstIndex(of: 0) ?? buf.count
        return String(decoding: buf[0..<nul].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func formatIPv6(_ addr: in6_addr) -> String {
        var a = addr
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(AF_INET6, &a, &buf, socklen_t(INET6_ADDRSTRLEN))
        let nul = buf.firstIndex(of: 0) ?? buf.count
        return String(decoding: buf[0..<nul].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
