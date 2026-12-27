import Foundation
import Combine

public enum GuestStatus: Equatable, Sendable {
    case connecting
    case waiting
    case lobby
    case playing
    case offline
    case denied
}

public struct JoinInfo: Codable, Equatable, Sendable {
    public var host: String
    public var port: Int
    public var code: String
    public var name: String
    public var token: String?

    public init(host: String, port: Int, code: String, name: String, token: String? = nil) {
        self.host = host; self.port = port; self.code = code; self.name = name; self.token = token
    }
}

/// 局域网加入者客户端（使用系统 `URLSessionWebSocketTask`，支持自动重连）。
@MainActor
public final class RoomGuest: ObservableObject {
    @Published public private(set) var status: GuestStatus = .connecting
    @Published public private(set) var reason: String = ""
    @Published public private(set) var title: String = ""
    @Published public private(set) var system: RuleSystem = .coc7
    @Published public private(set) var check: CheckExtra?
    @Published public private(set) var openSeats: [OpenSeat] = []
    @Published public private(set) var seatId: String = ""
    @Published public private(set) var seats: [Seat] = []
    @Published public private(set) var log: [GameEvent] = []
    @Published public private(set) var draft: Draft?
    @Published public private(set) var busy: Bool = false
    @Published public private(set) var ready: [String: Stance] = [:]
    /// 谁喊了“等等”
    @Published public private(set) var holder: String?
    @Published public private(set) var ideas = IdeasInfo()
    /// 收到灵感时的局面；之后有新内容就不再适用
    public private(set) var ideasSeq = 0
    @Published public private(set) var gates: [GateInfo] = []
    @Published public private(set) var ballots: Ballots?

    public private(set) var token: String?
    public let info: JoinInfo
    public var onFailed: ((String) -> Void)?
    public var onToken: ((String) -> Void)?
    public var onChanged: (() -> Void)?
    /// 有人在地图上指了某个格子：名字和坐标
    public var onPoint: ((String, String) -> Void)?
    /// 倒计时：标题和剩余秒数，0 表示停止
    public var onTimer: ((String, Int) -> Void)?

    private var ws: URLSessionWebSocketTask?
    private var session: URLSession?
    private var runTask: Task<Void, Never>?
    private let retryMs: UInt64

    public init(info: JoinInfo, retryMs: Int = 1000) {
        self.info = info
        self.token = info.token
        self.retryMs = UInt64(max(200, retryMs))
        start()
    }

    private func start() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.connectionProxyDictionary = [:] // 局域网直连，不走系统代理
        let s = URLSession(configuration: cfg)
        self.session = s

        runTask = Task { [weak self] in
            var tries = 0
            while !Task.isCancelled {
                guard let self else { return }
                let host = self.info.host.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: "ws://\(host):\(self.info.port)") else {
                    self.status = .denied
                    self.reason = "房间地址不正确"
                    self.onChanged?()
                    return
                }
                let task = s.webSocketTask(with: url)
                // 默认只收 1 MB，带图片手书或地图底图的消息会超过
                task.maximumMessageSize = 32 * 1024 * 1024
                self.ws = task
                task.resume()
                let lastSeq = self.log.last?.seq ?? 0
                self.send(.join(v: roomProtocolVersion, code: self.info.code, name: self.info.name, token: self.token, lastSeq: lastSeq))

                // 启动 ping 保活
                let pingTask = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 15_000_000_000)
                        task.sendPing { _ in }
                    }
                }

                do {
                    while !Task.isCancelled {
                        let message = try await task.receive()
                        tries = 0
                        switch message {
                        case .string(let text):
                            let decoded = try JsonCodec.decode(HostMsg.self, from: text)
                            self.receive(decoded)
                        case .data(let data):
                            let decoded = try JsonCodec.decode(HostMsg.self, from: data)
                            self.receive(decoded)
                        @unknown default:
                            break
                        }
                        if self.status == .denied { break }
                    }
                } catch {
                    // 连接断开或消息解析异常，准备重连
                }
                pingTask.cancel()
                task.cancel(with: .normalClosure, reason: nil)
                self.ws = nil
                self.draft = nil
                self.busy = false
                self.ready = [:]
                self.holder = nil
                self.ideas.pondering = false
                self.gates = []
                if self.status == .denied || Task.isCancelled {
                    self.onChanged?()
                    return
                }
                self.status = .offline
                self.onChanged?()
                let shift = min(4, tries)
                tries += 1
                let delayMs = min(UInt64(10_000), self.retryMs << UInt64(shift))
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
        }
    }

    private func receive(_ m: HostMsg) {
        switch m {
        case .wait:
            status = .waiting
        case .denied(let r):
            status = .denied
            reason = r
        case .lobby(let t, let open, let sys):
            status = .lobby
            title = t
            openSeats = open
            system = sys
        case .welcome(let t, let sid, let tok, let allSeats, let from, let events, let isBusy, let sys, let chk, let rdy):
            status = .playing
            title = t
            seatId = sid
            seats = allSeats
            busy = isBusy
            system = sys
            check = chk
            ready = rdy
            log = log.filter { $0.seq <= from } + events
            if tok != token {
                token = tok
                onToken?(tok)
            }
        case .events(let list):
            let last = log.last?.seq ?? 0
            log.append(contentsOf: list.filter { $0.seq > last })
        case .draft(let d):
            draft = d
        case .busy(let b):
            busy = b
        case .ready(let r):
            ready = r
        case .held(let who):
            holder = who
        case .ideas(let i):
            ideas = i
            ideasSeq = log.last?.seq ?? 0
        case .gate(let g):
            gates = gates.filter { $0.id != g.id } + [g]
        case .gateDone(let id):
            gates = gates.filter { $0.id != id }
        case .error(let text):
            onFailed?(text)
        case .point(let name, let at):
            onPoint?(name, at)
        case .timer(let title, let seconds):
            onTimer?(title, seconds)
        case .ballots(let b):
            ballots = b
        }
        onChanged?()
    }

    private func send(_ msg: GuestMsg) {
        guard let ws, let text = try? JsonCodec.encodeString(msg) else { return }
        ws.send(.string(text)) { _ in }
    }

    public func act(_ msg: GuestMsg) throws {
        guard status == .playing else {
            throw CocError("与房主的连接已断开，正在重连")
        }
        send(msg)
    }

    public func sit(seatId: String, character: Character?) {
        var ch = character
        ch?.settled = nil
        send(.seat(seatId: seatId, character: ch))
    }

    public func spectate() {
        send(.spectate)
    }

    /// - Parameter stance: 空表示收回
    public func setStance(_ stance: Stance?) throws {
        try act(.ready(stance))
    }

    public func dropIdeas() {
        ideas.items = []
        onChanged?()
    }

    public func answer(id: String, ok: Bool) throws {
        try act(.gate(id: id, ok: ok))
        gates = gates.filter { $0.id != id }
        onChanged?()
    }

    public func close() {
        runTask?.cancel()
        runTask = nil
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        session?.invalidateAndCancel()
        session = nil
    }
}
