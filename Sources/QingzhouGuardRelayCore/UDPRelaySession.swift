import Darwin
import Foundation
import Network

/// Handles one RFC 1928 SOCKS5 `UDP ASSOCIATE` session.
///
/// - `localFD` listens on `127.0.0.1:localPort` for SOCKS5-framed UDP packets from xray.
/// - Each upstream destination gets a per-endpoint `connect()`ed UDP socket bound to the physical
///   egress interface (`IP_BOUND_IF` / `IPV6_BOUND_IF`), avoiding `utun` loops and giving XNU's `pf`
///   (`pf_socket_lookup` for `pass out quick user root`) an exact 4-tuple PCB instead of an
///   unconnected `0.0.0.0:0` wildcard socket.
/// - Lifetime is strictly bound to the parent `ClientSession` TCP control connection.
final class UDPRelaySession: @unchecked Sendable {
    enum InitError: Error {
        case missingPhysicalInterface
        case socketCreationFailed(Int32)
        case interfaceBindFailed(String, Int32)
        case bindFailed(Int32)
        case getsocknameFailed(Int32)
    }

    private enum EndpointKey: Hashable {
        case ipv4(UInt32, UInt16)
        case ipv6(Data, UInt16)
    }

    private final class UpstreamFlow {
        let fd: Int32
        let source: DispatchSourceRead
        var lastUsedSeq: UInt64

        init(fd: Int32, source: DispatchSourceRead, lastUsedSeq: UInt64) {
            self.fd = fd
            self.source = source
            self.lastUsedSeq = lastUsedSeq
        }
    }

    private static let maxDatagramBytes = 65535
    private static let maxPendingDomainPackets = 64
    private static let maxUpstreamFlows = 64
    private static let maxDomainCacheEntries = 256
    private static let domainCacheTTLNs: UInt64 = 60 * 1_000_000_000
    private static let preferredSocketBufferBytes: Int32 = 1_048_576
    private static let fallbackSocketBufferBytes: Int32 = 262_144

    public let localPort: UInt16

    private let queue: DispatchQueue
    private let egressProvider: @Sendable () -> NWInterface?
    private let requirePhysicalInterface: Bool
    private let dns: RelayDNS
    private let logger: RelayLogger?

    private let localFD: Int32
    private var localSource: DispatchSourceRead?
    private var localReadBuf = [UInt8](repeating: 0, count: UDPRelaySession.maxDatagramBytes)
    private var upstreamReadBuf = [UInt8](repeating: 0, count: UDPRelaySession.maxDatagramBytes)

    private var clientEndpoint: sockaddr_in?
    private var resolvedDomainIPv4: [String: (addr: in_addr, expiresAtNs: UInt64)] = [:]
    private var pendingByDomain: [String: [(port: UInt16, payload: Data)]] = [:]
    private var resolvingDomains: Set<String> = []
    private var upstreamFlows: [EndpointKey: UpstreamFlow] = [:]
    private var flowUseSeq: UInt64 = 0
    private var sendErrorLogged = false
    private var closed = false

    init(
        egressProvider: @escaping @Sendable () -> NWInterface?,
        requirePhysicalInterface: Bool,
        dns: RelayDNS,
        logger: RelayLogger? = nil
    ) throws {
        let initialInterface = egressProvider()
        if requirePhysicalInterface && initialInterface == nil {
            throw InitError.missingPhysicalInterface
        }

        self.egressProvider = egressProvider
        self.requirePhysicalInterface = requirePhysicalInterface
        self.dns = dns
        self.logger = logger
        self.queue = DispatchQueue(label: "com.sbraveyoung.qingzhou.relay.udp.\(UUID().uuidString)")

        let lfd = socket(AF_INET, SOCK_DGRAM, 0)
        guard lfd >= 0 else { throw InitError.socketCreationFailed(errno) }

        do {
            try Self.configureNonBlocking(lfd)
            Self.configureSocketBuffers(lfd)

            if let iface = initialInterface {
                let idx = if_nametoindex(iface.name)
                guard idx > 0 else {
                    throw InitError.interfaceBindFailed(iface.name, errno)
                }
            }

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

            self.localFD = lfd
            self.localPort = port
        } catch {
            Darwin.close(lfd)
            throw error
        }

        startLocalReadSource()
    }

    deinit {
        // Fallback cleanup if closed was never called explicitly.
        if !closed {
            localSource?.cancel()
            for flow in upstreamFlows.values {
                flow.source.cancel()
            }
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

    private static func configureSocketBuffers(_ fd: Int32) {
        let sz = socklen_t(MemoryLayout<Int32>.size)
        for opt in [SO_RCVBUF, SO_SNDBUF] {
            var preferred = preferredSocketBufferBytes
            if setsockopt(fd, SOL_SOCKET, opt, &preferred, sz) != 0 {
                var fallback = fallbackSocketBufferBytes
                _ = setsockopt(fd, SOL_SOCKET, opt, &fallback, sz)
            }
        }
    }

    private func startLocalReadSource() {
        let lSrc = DispatchSource.makeReadSource(fileDescriptor: localFD, queue: queue)
        let lfd = localFD
        lSrc.setEventHandler { [weak self] in
            self?.drainLocalOnQueue()
        }
        lSrc.setCancelHandler {
            Darwin.close(lfd)
        }
        self.localSource = lSrc
        lSrc.resume()
    }

    private func closeOnQueue() {
        guard !closed else { return }
        closed = true
        pendingByDomain.removeAll()
        resolvingDomains.removeAll()
        localSource?.cancel()
        localSource = nil
        for flow in upstreamFlows.values {
            flow.source.cancel()
        }
        upstreamFlows.removeAll()
    }

    // MARK: - Local -> Upstream

    private func drainLocalOnQueue() {
        guard !closed else { return }
        while !closed {
            var src = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = localReadBuf.withUnsafeMutableBufferPointer { ptr in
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
            // Only accept packets from loopback 127.0.0.1, pinning to the first valid client endpoint.
            guard UInt32(bigEndian: src.sin_addr.s_addr) == INADDR_LOOPBACK else { continue }
            if let pinned = clientEndpoint {
                guard pinned.sin_addr.s_addr == src.sin_addr.s_addr,
                      pinned.sin_port == src.sin_port else { continue }
            } else {
                clientEndpoint = src
            }

            let raw = Data(localReadBuf[0..<n])
            guard let parsed = SOCKS5UDPPacket.decode(raw) else { continue }
            forwardOutboundOnQueue(parsed)
        }
    }

    private func forwardOutboundOnQueue(_ packet: SOCKS5UDPPacket.Parsed) {
        switch packet.destination {
        case .ipv4(let addr):
            if addr.s_addr == 0 {
                logger?.log("丢弃目标为 0.0.0.0:\(packet.port) 的 UDP 包")
                return
            }
            sendUpstreamOnQueue(for: .ipv4(addr.s_addr, packet.port), payload: packet.payload)

        case .domain(let host):
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if let entry = resolvedDomainIPv4[host] {
                if nowNs <= entry.expiresAtNs {
                    sendUpstreamOnQueue(for: .ipv4(entry.addr.s_addr, packet.port), payload: packet.payload)
                    return
                }
                resolvedDomainIPv4.removeValue(forKey: host)
            }
            var queueList = pendingByDomain[host] ?? []
            if queueList.count >= Self.maxPendingDomainPackets {
                queueList.removeFirst()
            }
            queueList.append((port: packet.port, payload: packet.payload))
            pendingByDomain[host] = queueList

            guard resolvingDomains.insert(host).inserted else { return }
            let iface = egressProvider()
            if requirePhysicalInterface && iface == nil {
                resolvingDomains.remove(host)
                pendingByDomain.removeValue(forKey: host)
                logger?.log("无物理出口接口，放弃 UDP 域名解析：\(host)")
                return
            }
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
                let currentNs = DispatchTime.now().uptimeNanoseconds
                self.cacheResolvedDomainOnQueue(host: host, addr: addr, nowNs: currentNs)
                for item in pending {
                    self.sendUpstreamOnQueue(for: .ipv4(addr.s_addr, item.port), payload: item.payload)
                }
            }

        case .ipv6(let addr):
            let addrBytes = withUnsafeBytes(of: addr) { Data($0) }
            if addrBytes.allSatisfy({ $0 == 0 }) {
                logger?.log("丢弃目标为 [::]:\(packet.port) 的 UDP 包")
                return
            }
            sendUpstreamOnQueue(for: .ipv6(addrBytes, packet.port), payload: packet.payload)
        }
    }

    private func cacheResolvedDomainOnQueue(host: String, addr: in_addr, nowNs: UInt64) {
        if resolvedDomainIPv4.count >= Self.maxDomainCacheEntries, resolvedDomainIPv4[host] == nil {
            resolvedDomainIPv4 = resolvedDomainIPv4.filter { $0.value.expiresAtNs >= nowNs }
            if resolvedDomainIPv4.count >= Self.maxDomainCacheEntries,
               let oldest = resolvedDomainIPv4.min(by: { $0.value.expiresAtNs < $1.value.expiresAtNs })?.key {
                resolvedDomainIPv4.removeValue(forKey: oldest)
            }
        }
        resolvedDomainIPv4[host] = (addr: addr, expiresAtNs: nowNs &+ Self.domainCacheTTLNs)
    }

    private func nextFlowSequence() -> UInt64 {
        flowUseSeq &+= 1
        return flowUseSeq
    }

    private func logUpstreamSendErrorOnce(_ err: Int32) {
        guard !sendErrorLogged else { return }
        sendErrorLogged = true
        logger?.log("UDP 上游发送失败：errno=\(err) (\(String(cString: strerror(err))))")
    }

    private func ensureUpstreamFlowOnQueue(for key: EndpointKey) -> UpstreamFlow? {
        if let existing = upstreamFlows[key] {
            existing.lastUsedSeq = nextFlowSequence()
            return existing
        }
        if upstreamFlows.count >= Self.maxUpstreamFlows,
           let oldestKey = upstreamFlows.min(by: { $0.value.lastUsedSeq < $1.value.lastUsedSeq })?.key,
           let evicted = upstreamFlows.removeValue(forKey: oldestKey) {
            evicted.source.cancel()
        }

        let family: Int32
        switch key {
        case .ipv4: family = AF_INET
        case .ipv6: family = AF_INET6
        }

        let fd = socket(family, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            logUpstreamSendErrorOnce(errno)
            return nil
        }

        do {
            try Self.configureNonBlocking(fd)
            Self.configureSocketBuffers(fd)
            let iface = egressProvider()
            if requirePhysicalInterface && iface == nil {
                Darwin.close(fd)
                return nil
            }
            if let iface {
                let idx = if_nametoindex(iface.name)
                guard idx > 0 else {
                    logUpstreamSendErrorOnce(errno)
                    Darwin.close(fd)
                    return nil
                }
                var ifIndex = idx
                let (level, opt) = family == AF_INET
                    ? (IPPROTO_IP, IP_BOUND_IF)
                    : (IPPROTO_IPV6, IPV6_BOUND_IF)
                if setsockopt(fd, level, opt, &ifIndex, socklen_t(MemoryLayout<UInt32>.size)) != 0 {
                    logUpstreamSendErrorOnce(errno)
                    Darwin.close(fd)
                    return nil
                }
            }

            let connRC: Int32
            switch key {
            case .ipv4(let rawAddr, let port):
                var dst = sockaddr_in()
                dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                dst.sin_family = sa_family_t(AF_INET)
                dst.sin_port = port.bigEndian
                dst.sin_addr = in_addr(s_addr: rawAddr)
                connRC = withUnsafePointer(to: &dst) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.connect(fd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            case .ipv6(let addrBytes, let port):
                var dst = sockaddr_in6()
                dst.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                dst.sin6_family = sa_family_t(AF_INET6)
                dst.sin6_port = port.bigEndian
                _ = withUnsafeMutableBytes(of: &dst.sin6_addr) { target in
                    addrBytes.copyBytes(to: target)
                }
                connRC = withUnsafePointer(to: &dst) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.connect(fd, sap, socklen_t(MemoryLayout<sockaddr_in6>.size))
                    }
                }
            }
            guard connRC == 0 else {
                logUpstreamSendErrorOnce(errno)
                Darwin.close(fd)
                return nil
            }

            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self] in
                self?.drainUpstreamFlowOnQueue(for: key)
            }
            src.setCancelHandler {
                Darwin.close(fd)
            }
            let flow = UpstreamFlow(fd: fd, source: src, lastUsedSeq: nextFlowSequence())
            upstreamFlows[key] = flow
            src.resume()
            return flow
        } catch {
            Darwin.close(fd)
            return nil
        }
    }

    private func sendUpstreamOnQueue(for key: EndpointKey, payload: Data) {
        guard !closed, let flow = ensureUpstreamFlowOnQueue(for: key) else { return }
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let sent = Darwin.send(flow.fd, base, raw.count, 0)
            if sent < 0, errno != EAGAIN && errno != EWOULDBLOCK {
                logUpstreamSendErrorOnce(errno)
            }
        }
    }

    // MARK: - Upstream -> Local

    private func drainUpstreamFlowOnQueue(for key: EndpointKey) {
        guard !closed, let flow = upstreamFlows[key] else { return }
        while !closed && upstreamFlows[key] === flow {
            let n = upstreamReadBuf.withUnsafeMutableBufferPointer { ptr in
                Darwin.recv(flow.fd, ptr.baseAddress, ptr.count, 0)
            }
            if n < 0 {
                if errno == EINTR || errno == ECONNREFUSED || errno == EHOSTUNREACH || errno == ENETUNREACH {
                    continue
                }
                break
            }
            guard n > 0, var client = clientEndpoint else { continue }
            flow.lastUsedSeq = nextFlowSequence()
            let payload = Data(upstreamReadBuf[0..<n])
            let wrapped: Data
            switch key {
            case .ipv4(let rawAddr, let port):
                wrapped = SOCKS5UDPPacket.encodeIPv4(in_addr(s_addr: rawAddr), port: port, payload: payload)
            case .ipv6(let addrBytes, let port):
                var addr = in6_addr()
                _ = withUnsafeMutableBytes(of: &addr) { dst in
                    addrBytes.copyBytes(to: dst)
                }
                wrapped = SOCKS5UDPPacket.encodeIPv6(addr, port: port, payload: payload)
            }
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
