import Foundation
import Darwin

public struct DiscoveredRoom: Equatable, Identifiable, Sendable {
    public let host: String
    public let port: Int
    public let title: String
    public let system: RuleSystem
    public let seated: Int
    public let open: Int
    public let seenAt: Int64
    public var id: String { "\(host):\(port)" }
}

private struct BeaconPacket: Codable {
    let app: String
    let v: Int
    let id: String?
    let title: String
    let system: String?
    let port: Int
    let seated: Int?
    let open: Int?
}

public enum Discovery {
    public static let defaultPort: UInt16 = 38918
    static let appTag = "d101"

    static func parseSystem(_ s: String?) -> RuleSystem {
        switch s {
        case "dnd5e": return .dnd5e
        case "cpred": return .cpred
        case "custom": return .custom
        default: return .coc7
        }
    }
}

/// 局域网房间 UDP 广播扫描器（端口 38918，不接收也不含房间码）。
public final class RoomScanner {
    private var fd: Int32 = -1
    private var running = false
    private let lock = NSLock()
    private var rooms: [String: DiscoveredRoom] = [:]
    private let port: UInt16
    private let timeoutMs: Int64
    private let onChanged: ([DiscoveredRoom]) -> Void
    private var listenThread: Thread?
    private var sweepTimer: Timer?

    public init(port: UInt16 = Discovery.defaultPort, timeoutMs: Int64 = 6000, onChanged: @escaping ([DiscoveredRoom]) -> Void) {
        self.port = port
        self.timeoutMs = timeoutMs
        self.onChanged = onChanged
    }

    public func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()

        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(sock)
            return
        }
        lock.lock()
        self.fd = sock
        lock.unlock()

        let thread = Thread { [weak self] in
            self?.listenLoop(sock)
        }
        thread.name = "D101RoomScanner"
        listenThread = thread
        thread.start()

        DispatchQueue.main.async { [weak self] in
            self?.sweepTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.sweep()
            }
        }
    }

    private func listenLoop(_ sock: Int32) {
        var buf = [UInt8](repeating: 0, count: 2048)
        while true {
            lock.lock()
            let active = running
            lock.unlock()
            if !active { break }

            var srcAddr = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &srcAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(sock, &buf, buf.count, 0, $0, &srcLen)
                }
            }
            if n <= 0 { continue }
            let data = Data(bytes: buf, count: n)
            guard let pkt = try? JsonCodec.decode(BeaconPacket.self, from: data),
                  pkt.app == Discovery.appTag,
                  pkt.v == roomProtocolVersion,
                  (1...65535).contains(pkt.port),
                  !pkt.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = srcAddr.sin_addr
            guard inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let host = String(cString: ipBuf)
            let title = String(pkt.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
            let room = DiscoveredRoom(
                host: host, port: pkt.port, title: title,
                system: Discovery.parseSystem(pkt.system),
                seated: max(0, pkt.seated ?? 0), open: max(0, pkt.open ?? 0),
                seenAt: Store.nowMs()
            )
            let key = (pkt.id?.isEmpty == false) ? "\(host):\(pkt.port):\(pkt.id!)" : room.id
            var snap: [DiscoveredRoom]?
            lock.lock()
            let old = rooms[key]
            rooms[key] = room
            if old == nil || old!.title != room.title || old!.system != room.system || old!.seated != room.seated || old!.open != room.open {
                snap = rooms.values.sorted { a, b in a.title != b.title ? a.title < b.title : a.host < b.host }
            }
            lock.unlock()
            if let snap {
                DispatchQueue.main.async { [weak self] in self?.onChanged(snap) }
            }
        }
    }

    private func sweep() {
        let now = Store.nowMs()
        var snap: [DiscoveredRoom]?
        lock.lock()
        let dead = rooms.filter { now - $0.value.seenAt > timeoutMs }.map(\.key)
        if !dead.isEmpty {
            for k in dead { rooms.removeValue(forKey: k) }
            snap = rooms.values.sorted { a, b in a.title != b.title ? a.title < b.title : a.host < b.host }
        }
        lock.unlock()
        if let snap {
            onChanged(snap)
        }
    }

    public func stop() {
        lock.lock()
        running = false
        let sock = fd
        fd = -1
        lock.unlock()
        if sock >= 0 { Darwin.close(sock) }
        DispatchQueue.main.async { [weak self] in
            self?.sweepTimer?.invalidate()
            self?.sweepTimer = nil
        }
    }

    deinit {
        stop()
    }
}
