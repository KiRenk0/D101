import Foundation
import Darwin
import CommonCrypto

/// 纯 Swift + Darwin POSIX Socket 实现的局域网 RFC 6455 WebSocket 服务端。
/// 只负责收发文本帧，不理解游戏协议。回调均在后台线程触发，调用方自行切主线程。
public final class RoomServer: @unchecked Sendable {
    public static let maxClients = 16
    public static let maxMessage = 4 * 1024 * 1024
    private static let maxHeader = 8192
    private static let wsGuid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    private final class Client: @unchecked Sendable {
        let id: String
        let fd: Int32
        let writeLock = NSLock()
        let closedLock = NSLock()
        var closed = false

        init(id: String, fd: Int32) {
            self.id = id
            self.fd = fd
        }

        func isClosed() -> Bool {
            closedLock.withLock { closed }
        }

        func markClosed() -> Bool {
            closedLock.withLock {
                if closed { return false }
                closed = true
                return true
            }
        }
    }

    public let port: Int
    private let listenFd: Int32
    private let onConnect: @Sendable (String, String) -> Void
    private let onMessage: @Sendable (String, String) -> Void
    private let onDisconnect: @Sendable (String) -> Void
    private let clientsLock = NSLock()
    private var clients: [String: Client] = [:]
    private let stopLock = NSLock()
    private var stopped = false
    private let acceptQueue = DispatchQueue(label: "d101.room.accept", qos: .utility)

    public init(
        port: Int,
        onConnect: @escaping @Sendable (String, String) -> Void,
        onMessage: @escaping @Sendable (String, String) -> Void,
        onDisconnect: @escaping @Sendable (String) -> Void
    ) throws {
        self.onConnect = onConnect
        self.onMessage = onMessage
        self.onDisconnect = onDisconnect

        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else {
            throw CocError("无法创建监听套接字：\(String(cString: strerror(errno)))")
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(max(0, min(65535, port))).bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            let err = errno
            Darwin.close(fd)
            if err == EADDRINUSE {
                throw CocError("端口 \(port) 已被占用，请换一个")
            }
            throw CocError("无法打开房间：\(String(cString: strerror(err)))")
        }
        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw CocError("无法监听端口 \(port)：\(String(cString: strerror(err)))")
        }

        var local = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        self.listenFd = fd
        self.port = ok == 0 ? Int(UInt16(bigEndian: local.sin_port)) : port

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    public func send(clientId: String, data: String) {
        guard let client = clientsLock.withLock({ clients[clientId] }), !client.isClosed() else { return }
        let payload = Array(data.utf8)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            if !self.writeFrame(client: client, opcode: 0x1, payload: payload) {
                self.closeClient(client)
            }
        }
    }

    /// 排空写锁后发送关闭帧并断开连接。
    public func kick(clientId: String) {
        guard let client = clientsLock.withLock({ clients[clientId] }) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = self?.writeFrame(client: client, opcode: 0x8, payload: [0x03, 0xE8])
            self?.closeClient(client)
        }
    }

    public func close() {
        let shouldStop = stopLock.withLock {
            if stopped { return false }
            stopped = true
            return true
        }
        guard shouldStop else { return }
        Darwin.shutdown(listenFd, SHUT_RDWR)
        Darwin.close(listenFd)
        let list = clientsLock.withLock {
            let vals = Array(clients.values)
            clients.removeAll()
            return vals
        }
        for c in list {
            if c.markClosed() {
                Darwin.shutdown(c.fd, SHUT_RDWR)
                Darwin.close(c.fd)
            }
        }
    }

    deinit {
        close()
    }

    private func isStopped() -> Bool {
        stopLock.withLock { stopped }
    }

    private func closeClient(_ client: Client) {
        guard client.markClosed() else { return }
        Darwin.shutdown(client.fd, SHUT_RDWR)
        Darwin.close(client.fd)
    }

    private func acceptLoop() {
        while !isStopped() {
            var cliAddr = sockaddr_in()
            var cliLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let fd = withUnsafeMutablePointer(to: &cliAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFd, $0, &cliLen)
                }
            }
            if fd < 0 {
                if errno == EINTR && !isStopped() { continue }
                break
            }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = cliAddr.sin_addr
            let address: String
            if inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                address = String(cString: ipBuf)
            } else {
                address = ""
            }
            let thread = Thread { [weak self] in
                self?.serve(fd: fd, address: address)
            }
            thread.name = "d101-room-ws"
            thread.start()
        }
    }

    private func serve(fd: Int32, address: String) {
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))

        // 握手阶段设 10s 读取超时
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        guard handshake(fd: fd) else {
            Darwin.close(fd)
            return
        }

        // 进入长连接阶段取消读取超时
        var zero = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &zero, socklen_t(MemoryLayout<timeval>.size))

        let client = Client(id: CocChars.newId(), fd: fd)
        let accepted = clientsLock.withLock { () -> Bool in
            if isStopped() || clients.count >= Self.maxClients { return false }
            clients[client.id] = client
            return true
        }
        guard accepted else {
            Darwin.close(fd)
            return
        }

        onConnect(client.id, address)
        receiveLoop(client: client)

        closeClient(client)
        let removed = clientsLock.withLock {
            clients.removeValue(forKey: client.id) != nil
        }
        if removed {
            onDisconnect(client.id)
        }
    }

    private func handshake(fd: Int32) -> Bool {
        var header: [UInt8] = []
        header.reserveCapacity(512)
        var byte: UInt8 = 0
        while header.count < 4
                || header[header.count - 4] != 0x0D
                || header[header.count - 3] != 0x0A
                || header[header.count - 2] != 0x0D
                || header[header.count - 1] != 0x0A {
            if header.count >= Self.maxHeader { return false }
            let n = Darwin.recv(fd, &byte, 1, 0)
            if n <= 0 { return false }
            header.append(byte)
        }
        let raw = String(decoding: header, as: UTF8.self)
        let lines = raw.components(separatedBy: "\r\n")
        guard let first = lines.first, first.hasPrefix("GET ") else { return false }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let idx = line.firstIndex(of: ":") else { continue }
            let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            if headers[k] == nil { headers[k] = v }
        }
        guard let key = headers["sec-websocket-key"], !key.isEmpty,
              let upgrade = headers["upgrade"], upgrade.lowercased() == "websocket" else {
            let reply = "HTTP/1.1 426 Upgrade Required\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = writeAll(fd: fd, bytes: Array(reply.utf8))
            return false
        }
        let accept = Self.wsAccept(key)
        let res = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        return writeAll(fd: fd, bytes: Array(res.utf8))
    }

    private static func wsAccept(_ key: String) -> String {
        let input = Array((key + wsGuid).utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        _ = input.withUnsafeBytes { buf in
            CC_SHA1(buf.baseAddress, CC_LONG(input.count), &digest)
        }
        return Data(digest).base64EncodedString()
    }

    private func receiveLoop(client: Client) {
        var fragType: UInt8 = 0
        var hasFrag = false
        var buffer: [UInt8] = []

        while !isStopped() && !client.isClosed() {
            var head = [UInt8](repeating: 0, count: 2)
            guard readFully(fd: client.fd, into: &head, count: 2) else { return }
            let b0 = head[0]
            let b1 = head[1]
            let fin = (b0 & 0x80) != 0
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            guard masked else { return }

            var length = UInt64(b1 & 0x7F)
            if length == 126 {
                var ext = [UInt8](repeating: 0, count: 2)
                guard readFully(fd: client.fd, into: &ext, count: 2) else { return }
                length = (UInt64(ext[0]) << 8) | UInt64(ext[1])
            } else if length == 127 {
                var ext = [UInt8](repeating: 0, count: 8)
                guard readFully(fd: client.fd, into: &ext, count: 8) else { return }
                length = 0
                for b in ext { length = (length << 8) | UInt64(b) }
            }
            if length > UInt64(Self.maxMessage) { return }

            var mask = [UInt8](repeating: 0, count: 4)
            guard readFully(fd: client.fd, into: &mask, count: 4) else { return }

            var payload = [UInt8](repeating: 0, count: Int(length))
            if !payload.isEmpty {
                guard readFully(fd: client.fd, into: &payload, count: payload.count) else { return }
                for i in 0..<payload.count { payload[i] ^= mask[i & 3] }
            }

            switch opcode {
            case 0x8: // Close
                _ = writeFrame(client: client, opcode: 0x8, payload: [0x03, 0xE8])
                return
            case 0x9: // Ping -> Pong
                _ = writeFrame(client: client, opcode: 0xA, payload: payload)
            case 0xA: // Pong
                break
            case 0x1, 0x2:
                fragType = opcode
                hasFrag = true
                buffer = payload
                if fin {
                    if fragType == 0x1 {
                        let text = String(decoding: buffer, as: UTF8.self)
                        onMessage(client.id, text)
                    }
                    hasFrag = false
                    buffer.removeAll(keepingCapacity: false)
                }
            case 0x0:
                guard hasFrag else { continue }
                if buffer.count + payload.count > Self.maxMessage { return }
                buffer.append(contentsOf: payload)
                if fin {
                    if fragType == 0x1 {
                        let text = String(decoding: buffer, as: UTF8.self)
                        onMessage(client.id, text)
                    }
                    hasFrag = false
                    buffer.removeAll(keepingCapacity: false)
                }
            default:
                break
            }
        }
    }

    private func readFully(fd: Int32, into buf: inout [UInt8], count: Int) -> Bool {
        var off = 0
        return buf.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return count == 0 }
            while off < count {
                let n = Darwin.recv(fd, base.advanced(by: off), count - off, 0)
                if n > 0 {
                    off += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private func writeFrame(client: Client, opcode: UInt8, payload: [UInt8]) -> Bool {
        guard !client.isClosed() else { return false }
        var frame: [UInt8] = []
        frame.reserveCapacity(10 + payload.count)
        frame.append(0x80 | (opcode & 0x0F))
        let len = payload.count
        if len < 126 {
            frame.append(UInt8(len))
        } else if len <= 65535 {
            frame.append(126)
            frame.append(UInt8((len >> 8) & 0xFF))
            frame.append(UInt8(len & 0xFF))
        } else {
            frame.append(127)
            let u = UInt64(len)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((u >> shift) & 0xFF))
            }
        }
        frame.append(contentsOf: payload)
        return client.writeLock.withLock {
            guard !client.isClosed() else { return false }
            return writeAll(fd: client.fd, bytes: frame)
        }
    }

    private func writeAll(fd: Int32, bytes: [UInt8]) -> Bool {
        var off = 0
        let total = bytes.count
        return bytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return total == 0 }
            while off < total {
                let n = Darwin.send(fd, base.advanced(by: off), total - off, 0)
                if n > 0 {
                    off += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    /// 返回本机可供加入的 IPv4 地址：家用网段（192.168.*）在前，Tailscale（100.64-127.*）其次，虚拟网卡最后。
    public static func localAddresses() -> [String] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        let virtualTags = ["vmware", "virtualbox", "vethernet", "wsl", "docker", "bridge", "awdl", "llw", "utun", "tun", "tap", "pdp_ip", "anpi"]
        var found: [(Int, String)] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            defer { ptr = cur.pointee.ifa_next }
            let flags = Int32(cur.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let ipBytes = withUnsafeBytes(of: &sin.sin_addr.s_addr) { Array($0) }
            guard ipBytes.count == 4 else { continue }
            let b0 = Int(ipBytes[0]), b1 = Int(ipBytes[1])
            if b0 == 127 || (b0 == 169 && b1 == 254) { continue }
            var hostBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &sin.sin_addr, &hostBuf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let host = String(cString: hostBuf)
            let name = String(cString: cur.pointee.ifa_name).lowercased()
            let score: Int
            if b0 == 100 && (64...127).contains(b1) {
                score = 1 // Tailscale
            } else if virtualTags.contains(where: { name.contains($0) }) {
                score = 3
            } else if b0 == 192 && b1 == 168 {
                score = 0
            } else {
                score = 2
            }
            found.append((score, host))
        }
        var seen = Set<String>()
        return found.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert($0).inserted }
    }
}
