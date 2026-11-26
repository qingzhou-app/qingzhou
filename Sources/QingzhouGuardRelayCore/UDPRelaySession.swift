import Darwin
import Foundation
import Network

/// Handles one RFC 1928 SOCKS5 `UDP ASSOCIATE` session.
///
/// - `localFD` listens on `127.0.0.1:localPort` for SOCKS5-framed UDP packets from xray.
/// - `upstreamFD` (and lazily `upstreamFD6` when IPv6 destinations appear) sends raw UDP payloads
///   bound to the physical egress interface (`IP_BOUND_IF` / `IPV6_BOUND_IF`), avoiding `utun` loops.
/// - Lifetime is strictly bound to the parent `ClientSession` TCP control connection.
final class UDPRelaySession: @unchecked Sendable {
    enum InitError: Error {
        case missingPhysicalInterface
        case socketCreationFailed(Int32)
        case interfaceBindFailed(String, Int32)
        case bindFailed(Int32)
        case getsocknameFailed(Int32)
    }

    private static let maxDatagramBytes = 65535
    private static let maxPendingDomainPackets = 64

    public let localPort: UInt16

    private let queue: DispatchQueue
    private let interface: NWInterface?
    private let requirePhysicalInterface: Bool
    private let dns: RelayDNS
    private let logger: RelayLogger?

    private let localFD: Int32
    private let upstreamFD: Int32
    private var upstreamFD6: Int32 = -1

    private var localSource: DispatchSourceRead?
    private var upstreamSource: DispatchSourceRead?
    private var upstream6Source: DispatchSourceRead?

    private var clientEndpoint: sockaddr_in?
    private var resolvedDomainIPv4: [String: in_addr] = [:]
    private var pendingByDomain: [String: [(port: UInt16, payload: Data)]] = [:]
    private var resolvingDomains: Set<String> = []
    private var closed = false

    init(
        interface: NWInterface?,
        requirePhysicalInterface: Bool,
        dns: RelayDNS,
        logger: RelayLogger? = nil
    ) throws {
        if requirePhysicalInterface && interface == nil {
            throw InitError.missingPhysicalInterface
        }

        self.interface = interface
        self.requirePhysicalInterface = requirePhysicalInterface
        self.dns = dns
        self.logger = logger
        self.queue = DispatchQueue(label: "com.sbraveyoung.qingzhou.relay.udp.\(UUID().uuidString)")

        let lfd = socket(AF_INET, SOCK_DGRAM, 0)
        guard lfd >= 0 else { throw InitError.socketCreationFailed(errno) }

        let ufd = socket(AF_INET, SOCK_DGRAM, 0)
        guard ufd >= 0 else {
            let err = errno
            Darwin.close(lfd)
            throw InitError.socketCreationFailed(err)
        }

        do {
            try Self.configureNonBlocking(lfd)
            try Self.configureNonBlocking(ufd)

            // Local relay socket listens strictly on 127.0.0.1:0.
            var laddr = sockaddr_in()
            laddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            laddr.sin_family = sa_family_t(AF_INET)
            laddr.sin_port = 0
            laddr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let lbind = withUnsafePointer(to: &laddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                    Darwin.bind(lfd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard lbind == 0 else { throw InitError.bindFailed(errno) }

            var boundAddr = sockaddr_in()
            var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let gsn = withUnsafeMutablePointer(to: &boundAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                    Darwin.getsockname(lfd, sap, &boundLen)
                }
            }
            guard gsn == 0 else { throw InitError.getsocknameFailed(errno) }
            let port = UInt16(bigEndian: boundAddr.sin_port)
            guard port > 0 else { throw InitError.getsocknameFailed(EINVAL) }

            // Upstream UDP socket binds to physical interface (when present) and 0.0.0.0:0.
            if let iface = interface {
                let idx = if_nametoindex(iface.name)
                guard idx > 0 else {
                    throw InitError.interfaceBindFailed(iface.name, errno)
                }
                var ifIndex = idx
                let r = setsockopt(ufd, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size))
                guard r == 0 else {
                    throw InitError.interfaceBindFailed(iface.name, errno)
                }
            }

            var uaddr = sockaddr_in()
            uaddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            uaddr.sin_family = sa_family_t(AF_INET)
            uaddr.sin_port = 0
            uaddr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
            let ubind = withUnsafePointer(to: &uaddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                    Darwin.bind(ufd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard ubind == 0 else { throw InitError.bindFailed(errno) }

            self.localFD = lfd
            self.upstreamFD = ufd
            self.localPort = port
        } catch {
            Darwin.close(lfd)
            Darwin.close(ufd)
            throw error
        }

        startReadSources()
    }

    deinit {
        // Fallback cleanup if closed was never called explicitly.
        if !closed {
            localSource?.cancel()
            upstreamSource?.cancel()
            upstream6Source?.cancel()
        }
    }

    func close() {
        queue.async { [self] in
            closeOnQueue()
        }
    }

    // MARK: - Setup & Teardown

    private static func configureNonBlocking(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw InitError.socketCreationFailed(errno)
        }
    }

    private func startReadSources() {
        let lSrc = DispatchSource.makeReadSource(fileDescriptor: localFD, queue: queue)
        let lfd = localFD
        lSrc.setEventHandler { [weak self] in
            self?.drainLocalOnQueue()
        }
        lSrc.setCancelHandler {
            Darwin.close(lfd)
        }
        self.localSource = lSrc

        let uSrc = DispatchSource.makeReadSource(fileDescriptor: upstreamFD, queue: queue)
        let ufd = upstreamFD
        uSrc.setEventHandler { [weak self] in
            self?.drainUpstreamIPv4OnQueue()
        }
        uSrc.setCancelHandler {
            Darwin.close(ufd)
        }
        self.upstreamSource = uSrc

        lSrc.resume()
        uSrc.resume()
    }

    private func closeOnQueue() {
        guard !closed else { return }
        closed = true
        pendingByDomain.removeAll()
        resolvingDomains.removeAll()
        localSource?.cancel()
        localSource = nil
        upstreamSource?.cancel()
        upstreamSource = nil
        upstream6Source?.cancel()
        upstream6Source = nil
        upstreamFD6 = -1
    }

    // MARK: - Local -> Upstream

    private func drainLocalOnQueue() {
        guard !closed else { return }
        var buf = [UInt8](repeating: 0, count: Self.maxDatagramBytes)
        while !closed {
            var src = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = buf.withUnsafeMutableBufferPointer { ptr in
                withUnsafeMutablePointer(to: &src) { sptr in
                    sptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.recvfrom(localFD, ptr.baseAddress, ptr.count, 0, sap, &srcLen)
                    }
                }
            }
            if n < 0 {
                if errno == EINTR { continue }
                break // EAGAIN / EWOULDBLOCK
            }
            guard n > 0 else { break }
            // Only accept packets from loopback 127.0.0.1.
            guard UInt32(bigEndian: src.sin_addr.s_addr) == INADDR_LOOPBACK else { continue }
            clientEndpoint = src

            let raw = Data(buf[0..<n])
            guard let parsed = SOCKS5UDPPacket.decode(raw) else { continue }
            forwardOutboundOnQueue(parsed)
        }
    }

    private func forwardOutboundOnQueue(_ packet: SOCKS5UDPPacket.Parsed) {
        switch packet.destination {
        case .ipv4(let addr, _):
            if addr.s_addr == 0 {
                logger?.log("丢弃目标为 0.0.0.0:\(packet.port) 的 UDP 包")
                return
            }
            sendUpstreamIPv4OnQueue(addr, port: packet.port, payload: packet.payload)

        case .domain(let host):
            if let cached = resolvedDomainIPv4[host] {
                sendUpstreamIPv4OnQueue(cached, port: packet.port, payload: packet.payload)
                return
            }
            var queueList = pendingByDomain[host] ?? []
            if queueList.count >= Self.maxPendingDomainPackets {
                queueList.removeFirst()
            }
            queueList.append((port: packet.port, payload: packet.payload))
            pendingByDomain[host] = queueList

            guard resolvingDomains.insert(host).inserted else { return }
            let iface = interface
            dns.resolveAsync(host, interface: iface, callbackQueue: queue) { [weak self] ip in
                guard let self, !self.closed else { return }
                self.resolvingDomains.remove(host)
                let pending = self.pendingByDomain.removeValue(forKey: host) ?? []
                guard let ip else {
                    self.logger?.log("DNS 解析失败（UDP）：\(host)")
                    return
                }
                var addr = in_addr()
                guard inet_pton(AF_INET, ip, &addr) == 1 else {
                    self.logger?.log("DNS 返回非 IPv4 地址（UDP）：\(host) → \(ip)")
                    return
                }
                self.resolvedDomainIPv4[host] = addr
                for item in pending {
                    self.sendUpstreamIPv4OnQueue(addr, port: item.port, payload: item.payload)
                }
            }

        case .ipv6(let addr, _):
            let isUnspecified = withUnsafeBytes(of: addr) { $0.allSatisfy { $0 == 0 } }
            if isUnspecified {
                logger?.log("丢弃目标为 [::]:\(packet.port) 的 UDP 包")
                return
            }
            sendUpstreamIPv6OnQueue(addr, port: packet.port, payload: packet.payload)
        }
    }

    private var sendErrorLogged = false

    private func sendtoUpstreamOnQueue(
        fd: Int32,
        addrPointer: UnsafePointer<sockaddr>,
        addrLength: socklen_t,
        payload: Data
    ) {
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let sent = Darwin.sendto(fd, base, raw.count, 0, addrPointer, addrLength)
            if sent < 0, errno != EAGAIN && errno != EWOULDBLOCK && !sendErrorLogged {
                sendErrorLogged = true
                logger?.log("UDP 上游发送失败：errno=\(errno) (\(String(cString: strerror(errno))))")
            }
        }
    }

    private func sendUpstreamIPv4OnQueue(_ ip: in_addr, port: UInt16, payload: Data) {
        guard !closed else { return }
        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = port.bigEndian
        dst.sin_addr = ip
        withUnsafePointer(to: &dst) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                sendtoUpstreamOnQueue(
                    fd: upstreamFD,
                    addrPointer: sap,
                    addrLength: socklen_t(MemoryLayout<sockaddr_in>.size),
                    payload: payload
                )
            }
        }
    }

    private func ensureUpstreamIPv6OnQueue() -> Int32? {
        if upstreamFD6 >= 0 { return upstreamFD6 }
        let fd = socket(AF_INET6, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        do {
            try Self.configureNonBlocking(fd)
            if let iface = interface {
                let idx = if_nametoindex(iface.name)
                guard idx > 0 else {
                    Darwin.close(fd)
                    return nil
                }
                var ifIndex = idx
                let r = setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size))
                guard r == 0 else {
                    Darwin.close(fd)
                    return nil
                }
            }
            var uaddr = sockaddr_in6()
            uaddr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            uaddr.sin6_family = sa_family_t(AF_INET6)
            uaddr.sin6_port = 0
            uaddr.sin6_addr = in6addr_any
            let ubind = withUnsafePointer(to: &uaddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                    Darwin.bind(fd, sap, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
            guard ubind == 0 else {
                Darwin.close(fd)
                return nil
            }
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self] in
                self?.drainUpstreamIPv6OnQueue()
            }
            src.setCancelHandler {
                Darwin.close(fd)
            }
            self.upstreamFD6 = fd
            self.upstream6Source = src
            src.resume()
            return fd
        } catch {
            Darwin.close(fd)
            return nil
        }
    }

    private func sendUpstreamIPv6OnQueue(_ ip: in6_addr, port: UInt16, payload: Data) {
        guard !closed, let fd = ensureUpstreamIPv6OnQueue() else { return }
        var dst = sockaddr_in6()
        dst.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        dst.sin6_family = sa_family_t(AF_INET6)
        dst.sin6_port = port.bigEndian
        dst.sin6_addr = ip
        withUnsafePointer(to: &dst) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                sendtoUpstreamOnQueue(
                    fd: fd,
                    addrPointer: sap,
                    addrLength: socklen_t(MemoryLayout<sockaddr_in6>.size),
                    payload: payload
                )
            }
        }
    }

    // MARK: - Upstream -> Local

    private func drainUpstreamIPv4OnQueue() {
        guard !closed else { return }
        var buf = [UInt8](repeating: 0, count: Self.maxDatagramBytes)
        while !closed {
            var src = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = buf.withUnsafeMutableBufferPointer { ptr in
                withUnsafeMutablePointer(to: &src) { sptr in
                    sptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.recvfrom(upstreamFD, ptr.baseAddress, ptr.count, 0, sap, &srcLen)
                    }
                }
            }
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            guard n > 0, var client = clientEndpoint else { continue }
            let port = UInt16(bigEndian: src.sin_port)
            let wrapped = SOCKS5UDPPacket.encodeIPv4(src.sin_addr, port: port, payload: Data(buf[0..<n]))
            wrapped.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = withUnsafePointer(to: &client) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.sendto(localFD, base, raw.count, 0, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    private func drainUpstreamIPv6OnQueue() {
        guard !closed, upstreamFD6 >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: Self.maxDatagramBytes)
        while !closed && upstreamFD6 >= 0 {
            var src = sockaddr_in6()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
            let n = buf.withUnsafeMutableBufferPointer { ptr in
                withUnsafeMutablePointer(to: &src) { sptr in
                    sptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.recvfrom(upstreamFD6, ptr.baseAddress, ptr.count, 0, sap, &srcLen)
                    }
                }
            }
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            guard n > 0, var client = clientEndpoint else { continue }
            let port = UInt16(bigEndian: src.sin6_port)
            let wrapped = SOCKS5UDPPacket.encodeIPv6(src.sin6_addr, port: port, payload: Data(buf[0..<n]))
            wrapped.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = withUnsafePointer(to: &client) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.sendto(localFD, base, raw.count, 0, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }
}
