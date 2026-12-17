import Darwin
import Foundation
import os.log
import XrayCore

extension PacketTunnelProvider {
    // MARK: - socketpair TUN bridge (iOS 26 必备)

    /// 建一对 AF_UNIX SOCK_DGRAM socket fd。SOCK_DGRAM 保消息边界 —— 每次 write 一个 packet，
    /// 对端每次 read 拿到完整一个 packet，不用自己做 length-prefix 之类的 framing。
    func makeSocketPair() -> (swift: Int32, xray: Int32)? {
        var fds: [Int32] = [-1, -1]
        let r = fds.withUnsafeMutableBufferPointer { bp -> Int32 in
            socketpair(AF_UNIX, SOCK_DGRAM, 0, bp.baseAddress)
        }
        guard r == 0 else { return nil }

        // 默认 socketpair buffer 比较小（几 KB），跑流量时容易 drop。设到 256 KB 给点余量，
        // 又不至于在 NE 50 MB 内存限制下吃太多。
        var size: Int32 = 256 * 1024
        let sz = socklen_t(MemoryLayout<Int32>.size)
        for fd in fds {
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, sz)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, sz)
        }
        return (swift: fds[0], xray: fds[1])
    }

    /// packetFlow → swiftFd 方向。Apple 的 readPackets handler 每次给一批 packet：
    /// 用栈上 2-element iovec + writev 加 4 字节大端 protocol family 头（零堆拷贝），handler 末尾重新 arm。
    func startReadPacketsToFd(swiftFd: Int32) {
        self.packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            var batchUp = 0
            for i in 0..<packets.count {
                let proto = UInt32(truncating: protocols[i])
                var protoBE = proto.bigEndian
                withUnsafeMutableBytes(of: &protoBE) { protoPtr in
                    packets[i].withUnsafeBytes { pktPtr in
                        var iovs = (
                            iovec(iov_base: protoPtr.baseAddress, iov_len: protoPtr.count),
                            iovec(iov_base: UnsafeMutableRawPointer(mutating: pktPtr.baseAddress), iov_len: pktPtr.count)
                        )
                        let iovCount: Int32 = pktPtr.isEmpty ? 1 : 2
                        var written: Int = -1
                        withUnsafeMutablePointer(to: &iovs) { tuplePtr in
                            tuplePtr.withMemoryRebound(to: iovec.self, capacity: 2) { iovPtr in
                                repeat {
                                    written = writev(swiftFd, iovPtr, iovCount)
                                } while written < 0 && errno == EINTR
                            }
                        }
                        if written > 0 {
                            batchUp += packets[i].count
                        }
                    }
                }
            }
            let total = Int64(batchUp)   // 固化成 let，withLock 闭包不能捕获可变的 batchUp
            self.byteCounters.withLock { $0.up += total }
            if !packets.isEmpty {
                let isFirst = self.bridgeState.withLock { state -> Bool in
                    guard !state.loggedFirstApple else { return false }
                    state.loggedFirstApple = true
                    return true
                }
                if isFirst {
                    os_log("✅ first Apple→Xray batch: %d packets, first %d bytes, proto=%d",
                           log: self.log, type: .default,
                           packets.count, packets[0].count, Int(truncating: protocols[0]))
                }
            }
            // 仅当仍是**当前**那对 socketpair 时才重挂 —— 原地重配换了新 fd 后，
            // 上一代 readPackets 的残留回调不会误挂到旧 fd（否则会出现两条 readPackets 链）。
            let shouldRearm = self.bridgeState.withLock { $0.active && $0.pair?.swift == swiftFd }
            if shouldRearm {
                self.startReadPacketsToFd(swiftFd: swiftFd)
            }
        }
    }

    /// swiftFd → packetFlow 方向。在 bridgeQueue 上跑阻塞 read 循环，
    /// 把 xray 写来的 utun 帧（4 字节大端 protocol + IP packet）拆开后调 writePackets。
    func runFdToWritePacketsLoop(swiftFd: Int32) {
        var buf = [UInt8](repeating: 0, count: 65536)
        while bridgeState.withLock({ $0.active }) {
            let n = buf.withUnsafeMutableBufferPointer { bp -> Int in
                read(swiftFd, bp.baseAddress, bp.count)
            }
            if n < 0 && errno == EINTR {
                continue
            }
            if n <= 0 {
                os_log("Xray→Apple loop exit: read=%d errno=%d",
                       log: log, type: .default, Int32(n), errno)
                break
            }
            if n < 5 {
                continue
            }
            // ⚠️ 必须显式 autoreleasepool：本循环在 GCD 队列上永不返回，队列只在
            // block 结束时才 drain 池 —— writePackets 每个包桥接出的 NSData/NSNumber
            // 会全部滞留（实测 macOS 扩展 footprint 堆到 ≈ 会话总流量；iOS 同源代码
            // 会顶穿 NE 50MB jetsam 线）。NE 长驻循环里凡碰 ObjC 桥接 API
            //（packetFlow 读写）都要套这一层。
            autoreleasepool {
                let proto: UInt32 =
                    (UInt32(buf[0]) << 24) |
                    (UInt32(buf[1]) << 16) |
                    (UInt32(buf[2]) << 8) |
                     UInt32(buf[3])
                let packetLen = Int(n) - 4
                let packet = Data(buf[4..<Int(n)])
                self.byteCounters.withLock { $0.down += Int64(packetLen) }

                // 仅当是 IPv4 或 IPv6 UDP 源端口 53（DNS 响应）时才进入 FakeDNS 解析。
                let isDNSResponse: Bool = {
                    guard packetLen >= 28 else { return false }
                    let version = buf[4] >> 4
                    if version == 4 {
                        let ihl = Int(buf[4] & 0x0F) * 4
                        guard ihl >= 20, buf[4 + 9] == 17, packetLen >= ihl + 8 else { return false }
                        let srcPort = (Int(buf[4 + ihl]) << 8) | Int(buf[4 + ihl + 1])
                        return srcPort == 53
                    } else if version == 6 {
                        guard packetLen >= 48, buf[4 + 6] == 17 else { return false }
                        let srcPort = (Int(buf[4 + 40]) << 8) | Int(buf[4 + 41])
                        return srcPort == 53
                    }
                    return false
                }()
                if isDNSResponse {
                    self.captureFakeDNS(packet)
                }

                let isFirst = self.bridgeState.withLock { state -> Bool in
                    guard !state.loggedFirstXray else { return false }
                    state.loggedFirstXray = true
                    return true
                }
                if isFirst {
                    os_log("✅ first Xray→Apple packet: total=%d proto=%d ip_first_byte=0x%02x",
                           log: log, type: .default,
                           Int32(n), proto, buf[4])
                }

                self.packetFlow.writePackets([packet], withProtocols: [NSNumber(value: proto)])
            }
        }
    }

    func tearDownBridge(closeXrayFd: Bool = false) {
        let oldStatsTimer = timerHandles.withLock { handles -> DispatchSourceTimer? in
            let taken = handles.statsTimer
            handles.statsTimer = nil
            return taken
        }
        oldStatsTimer?.cancel()
        stopPathMonitoring()
        let pair = bridgeState.withLock { state -> (swift: Int32, xray: Int32)? in
            state.active = false
            let taken = state.pair
            state.pair = nil
            return taken
        }
        if let pair {
            _ = shutdown(pair.swift, SHUT_RDWR)
            close(pair.swift)
            if closeXrayFd, !XrayCore.isRunning {
                close(pair.xray)
                XrayCore.clearPendingTunFd()
            }
        }
    }
}
