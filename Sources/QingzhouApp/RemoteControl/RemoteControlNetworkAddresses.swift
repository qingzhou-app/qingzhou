import Darwin
import Foundation

/// 本机接口地址发现与分类（区分物理局域网 IPv4 与 Tailscale CGNAT `100.64.0.0/10`）。
public enum RemoteControlNetworkAddresses {
    public struct Snapshot: Sendable, Equatable {
        public let lanIPv4: String?
        public let tailscaleIPv4: String?

        public init(lanIPv4: String? = nil, tailscaleIPv4: String? = nil) {
            self.lanIPv4 = lanIPv4
            self.tailscaleIPv4 = tailscaleIPv4
        }
    }

    public struct LANInterfaceSubnet: Sendable, Equatable {
        public let ipv4: String
        public let netmask: String

        public init(ipv4: String, netmask: String) {
            self.ipv4 = ipv4
            self.netmask = netmask
        }
    }

    private static let qingzhouTUNHostOrder: UInt32 = 0x0A00_0A01 // 10.0.10.1
    private static let ignoredInterfacePrefixes = ["lo", "awdl", "llw"]

    public static func current() -> Snapshot {
        var firstAddress: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstAddress) == 0, let head = firstAddress else {
            return Snapshot(lanIPv4: nil, tailscaleIPv4: nil)
        }
        defer { freeifaddrs(head) }

        var interfaces: [(name: String, ipv4: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }

            let flags = Int32(ifa.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback,
                  let addr = ifa.pointee.ifa_addr,
                  let ipv4 = extractIPv4String(from: addr) else {
                continue
            }

            let name = String(cString: ifa.pointee.ifa_name)
            interfaces.append((name: name, ipv4: ipv4))
        }

        return classify(interfaces: interfaces)
    }

    /// 返回当前活跃物理网卡（`en*`）的局域网 IPv4 及子网掩码列表，用于同网段单播回退校验。
    public static func currentLANSubnets() -> [LANInterfaceSubnet] {
        var firstAddress: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstAddress) == 0, let head = firstAddress else {
            return []
        }
        defer { freeifaddrs(head) }

        var subnets: [LANInterfaceSubnet] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }

            let flags = Int32(ifa.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback,
                  let addrPtr = ifa.pointee.ifa_addr,
                  let maskPtr = ifa.pointee.ifa_netmask,
                  let ipv4 = extractIPv4String(from: addrPtr),
                  let netmask = extractIPv4String(from: maskPtr) else {
                continue
            }

            let iface = String(cString: ifa.pointee.ifa_name).lowercased()
            guard iface.hasPrefix("en"),
                  !isIgnoredInterface(iface),
                  let addr = ipv4HostOrder(ipv4),
                  !isIgnoredIPv4(addr),
                  !isTailscaleCGNATHostOrder(addr) else {
                continue
            }

            let entry = LANInterfaceSubnet(ipv4: ipv4, netmask: netmask)
            if !subnets.contains(entry) {
                subnets.append(entry)
            }
        }
        return subnets
    }

    /// 判断目标局域网 IPv4 是否与本机任一活跃物理网卡处于同一子网（拒绝回环、链路本地、Tailscale CGNAT 及过宽/非连续掩码）。
    public static func isSameLANSubnet(targetIPv4: String, localSubnets: [LANInterfaceSubnet]) -> Bool {
        guard let targetAddr = ipv4HostOrder(targetIPv4),
              !isIgnoredIPv4(targetAddr),
              !isTailscaleCGNATHostOrder(targetAddr) else {
            return false
        }
        for subnet in localSubnets {
            guard let localAddr = ipv4HostOrder(subnet.ipv4),
                  !isIgnoredIPv4(localAddr),
                  !isTailscaleCGNATHostOrder(localAddr),
                  let mask = ipv4HostOrder(subnet.netmask),
                  isValidLANNetmask(mask) else {
                continue
            }
            if (targetAddr & mask) == (localAddr & mask) {
                return true
            }
        }
        return false
    }

    private static func isValidLANNetmask(_ mask: UInt32) -> Bool {
        guard mask >= 0xFF00_0000, mask != 0xFFFF_FFFF else { return false } // 至少 /8 且非 /32
        let inverted = ~mask
        return (inverted & (inverted &+ 1)) == 0
    }

    private static func extractIPv4String(from sockaddrPtr: UnsafeMutablePointer<sockaddr>) -> String? {
        guard sockaddrPtr.pointee.sa_family == sa_family_t(AF_INET),
              Int(sockaddrPtr.pointee.sa_len) >= MemoryLayout<sockaddr_in>.size else {
            return nil
        }
        var sin = sockaddr_in()
        memcpy(&sin, sockaddrPtr, MemoryLayout<sockaddr_in>.size)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &sin.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return nil
        }
        let ipv4 = buffer.withUnsafeBufferPointer { ptr -> String in
            guard let base = ptr.baseAddress else { return "" }
            return String(cString: base)
        }
        return ipv4.isEmpty ? nil : ipv4
    }

    public static func classify(interfaces: [(name: String, ipv4: String)]) -> Snapshot {
        var tailscaleIPv4: String?
        var en0LANIPv4: String?
        var fallbackLANIPv4: String?

        for entry in interfaces {
            let iface = entry.name.lowercased()
            let ip = entry.ipv4
            guard let addr = ipv4HostOrder(ip) else { continue }
            guard !isIgnoredInterface(iface), !isIgnoredIPv4(addr) else { continue }

            if iface.hasPrefix("utun") {
                if isTailscaleCGNATHostOrder(addr), tailscaleIPv4 == nil {
                    tailscaleIPv4 = ip
                }
            } else if iface.hasPrefix("en") {
                if iface == "en0" {
                    if en0LANIPv4 == nil {
                        en0LANIPv4 = ip
                    }
                } else if fallbackLANIPv4 == nil {
                    fallbackLANIPv4 = ip
                }
            }
        }

        return Snapshot(
            lanIPv4: en0LANIPv4 ?? fallbackLANIPv4,
            tailscaleIPv4: tailscaleIPv4
        )
    }

    public static func isTailscaleCGNATIPv4(_ ip: String) -> Bool {
        guard let addr = ipv4HostOrder(ip) else { return false }
        return isTailscaleCGNATHostOrder(addr)
    }

    private static func isTailscaleCGNATHostOrder(_ addr: UInt32) -> Bool {
        (addr & 0xFFC0_0000) == 0x6440_0000
    }

    private static func isIgnoredInterface(_ lowercasedName: String) -> Bool {
        ignoredInterfacePrefixes.contains { lowercasedName.hasPrefix($0) }
    }

    private static func isIgnoredIPv4(_ addr: UInt32) -> Bool {
        if addr == 0 { return true }
        if addr == qingzhouTUNHostOrder { return true }
        if (addr & 0xFF00_0000) == 0x7F00_0000 { return true } // 127.0.0.0/8 loopback
        if (addr & 0xFFFF_0000) == 0xA9FE_0000 { return true } // 169.254.0.0/16 link-local
        if addr >= 0xE000_0000 { return true }                 // 224.0.0.0/4 multicast/reserved
        return false
    }

    private static func ipv4HostOrder(_ ip: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, ip, &addr) == 1 else {
            return nil
        }
        return UInt32(bigEndian: addr.s_addr)
    }
}
