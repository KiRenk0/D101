import Foundation

public struct TokenInfo: Codable, Equatable, Sendable {
    public var name: String
    public var seatId: String

    public init(name: String, seatId: String) {
        self.name = name
        self.seatId = seatId
    }
}

/// 房间码和已入座玩家的凭证，按存档保存，重连时免审批。
public struct RoomSave: Codable, Equatable, Sendable {
    public var code: String
    public var tokens: [String: TokenInfo]

    public init(code: String, tokens: [String: TokenInfo] = [:]) {
        self.code = code
        self.tokens = tokens
    }
}

public struct RoomHostOptions {
    public var save: RoomSave
    public let saveChanged: (RoomSave) -> Void
    public let send: (String, String) -> Void
    public let kick: (String) -> Void
    public let title: () -> String
    public let system: RuleSystem
    public let check: () -> CheckExtra?
    public let baseSeats: () -> [Seat]
    public let seats: () -> [Seat]
    public let log: () -> [GameEvent]
    public let busy: () -> Bool
    public let ready: () -> [String: Stance]
    public let onReady: (String, Stance?) async throws -> Void
    public let approve: (String, String, String) async -> Bool
    public let assign: (String, String, Character?) async throws -> Void
    public let act: (String, GuestMsg) async throws -> Void
    public let changed: () -> Void
    /// 新入座的人需要补发的倒计时、投票人数等，参数为座位编号
    public let desk: (String) -> [HostMsg]

    public init(
        save: RoomSave,
        saveChanged: @escaping (RoomSave) -> Void,
        send: @escaping (String, String) -> Void,
        kick: @escaping (String) -> Void,
        title: @escaping () -> String,
        system: RuleSystem = .coc7,
        check: @escaping () -> CheckExtra? = { nil },
        baseSeats: @escaping () -> [Seat],
        seats: @escaping () -> [Seat],
        log: @escaping () -> [GameEvent],
        busy: @escaping () -> Bool,
        ready: @escaping () -> [String: Stance] = { [:] },
        onReady: @escaping (String, Stance?) async throws -> Void = { _, _ in },
        approve: @escaping (String, String, String) async -> Bool,
        assign: @escaping (String, String, Character?) async throws -> Void,
        act: @escaping (String, GuestMsg) async throws -> Void,
        changed: @escaping () -> Void = {},
        desk: @escaping (String) -> [HostMsg] = { _ in [] }
    ) {
        self.save = save
        self.saveChanged = saveChanged
        self.send = send
        self.kick = kick
        self.title = title
        self.system = system
        self.check = check
        self.baseSeats = baseSeats
        self.seats = seats
        self.log = log
        self.busy = busy
        self.ready = ready
        self.onReady = onReady
        self.approve = approve
        self.assign = assign
        self.act = act
        self.changed = changed
        self.desk = desk
    }
}

/// 房主一侧的逻辑：鉴权、入座、旁观、准备、按可见范围分发。所有方法在 MainActor 上调用。
@MainActor
public final class RoomHost {
    private enum Stage {
        case fresh, waiting, lobby, seated
    }

    private final class Client {
        let address: String
        var name = ""
        var stage: Stage = .fresh
        var token = ""
        var seatId = ""
        var sent = 0

        init(address: String) {
            self.address = address
        }
    }

    private struct Gate {
        let info: GateInfo
        let done: (Bool) -> Void
    }

    private var opts: RoomHostOptions
    private var clients: [String: Client] = [:]
    private var gates: [String: Gate] = [:]
    private var wrong: [String: Int] = [:]
    private let fog = MapFogTracker()

    public init(options: RoomHostOptions) {
        self.opts = options
    }

    public var roomCode: String { opts.save.code }
    public var seatedCount: Int {
        clients.values.filter { $0.stage == .seated && $0.seatId != Seat.spectator }.count
    }
    public var spectatorCount: Int {
        clients.values.filter { $0.stage == .seated && $0.seatId == Seat.spectator }.count
    }

    public func isConnected(_ clientId: String) -> Bool { clients[clientId] != nil }

    public func online(_ seatId: String) -> Bool {
        seatId != Seat.spectator && clients.values.contains { $0.stage == .seated && $0.seatId == seatId }
    }

    public func taken(_ seatId: String) -> Bool {
        opts.save.tokens.values.contains { $0.seatId == seatId }
    }

    private func send(_ id: String, _ msg: HostMsg) {
        if let raw = try? JsonCodec.encodeString(msg) {
            opts.send(id, raw)
        }
    }

    private func deny(_ id: String, _ reason: String) {
        send(id, .denied(reason: reason))
        clients.removeValue(forKey: id)
        opts.kick(id)
        opts.changed()
    }

    public func openSeats() -> [OpenSeat] {
        opts.seats()
            .filter { $0.control == .remote && $0.id != Seat.kp && !taken($0.id) }
            .map { s in
                OpenSeat(
                    id: s.id,
                    name: s.name,
                    character: s.character.map { SeatCard(name: $0.name, occupation: $0.occupation) }
                )
            }
    }

    public func connect(id: String, address: String) {
        if (wrong[address] ?? 0) >= 8 {
            opts.kick(id)
        } else {
            clients[id] = Client(address: address)
        }
    }

    public func disconnect(id: String) {
        guard let c = clients.removeValue(forKey: id) else { return }
        // 掉线的玩家不能卡住整桌，等待中的掷骰按默认处理
        if c.stage == .seated && c.seatId != Seat.spectator && !online(c.seatId) {
            let pending = gates.values.filter { $0.info.seatId == c.seatId }
            for g in pending {
                g.done(g.info.kind == .roll)
            }
        }
        opts.changed()
    }

    private func validate(_ m: GuestMsg) throws {
        func need(_ ok: Bool) throws {
            if !ok { throw CocError("房主无法识别这次操作") }
        }
        func filled(_ s: String?, _ maxLen: Int) -> Bool {
            guard let s else { return false }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && s.count <= maxLen
        }
        switch m {
        case .join(let v, let code, let name, _, let lastSeq):
            try need(v == roomProtocolVersion && code.count <= 20 && filled(name, 40) && lastSeq >= 0)
        case .seat(let seatId, let ch):
            try need(filled(seatId, 80))
            if let ch { _ = try ch.validated() }
        case .say(let ch, let text, _, let to):
            try need(to.map { $0.count <= 8 && $0.allSatisfy { filled($0, 80) } } ?? true)
            try need((ch == .say || ch == .action || ch == .ooc) && filled(text, 4000))
        case .check(let skill, let extra):
            let extraOk = extra == nil || (
                (-1...1).contains(extra!.advantage) &&
                (0...10).contains(extra!.luck) &&
                (extra!.dice == nil || extra!.dice!.count <= 40)
            )
            try need(filled(skill, 40) && extraOk)
        case .roll(let expr):
            try need(filled(expr, 100))
        case .push(let checkId, let how):
            try need(filled(checkId, 80) && how.count <= 4000)
        case .item(let i):
            let sizes = filled(i.item, 210) && (i.to?.count ?? 0) <= 80 && (i.container?.count ?? 0) <= 210
            let counts = i.count.map { (1...Backpack.maxCount).contains($0) } ?? true
            let detail = (i.action == "edit") == (i.detail != nil) && (i.detail.map { Backpack.valid($0) } ?? true)
            try need(ItemMsg.allowed.contains(i.action) && sizes && counts && detail)
        case .token(let to):
            _ = try Cell.parse(to)
        case .point(let at):
            _ = try Cell.parse(at)
        case .wall(let w):
            let short = [w.id, w.ref, w.title, w.from, w.to].allSatisfy { ($0?.count ?? 0) <= 80 }
            try need(w.action.count <= 20 && short && (w.text?.count ?? 0) <= 500)
        case .invite(let seatId):
            try need(filled(seatId, 80))
        case .ruling(let rulingId, _, let helper):
            try need(filled(rulingId, 80) && (helper?.count ?? 0) <= 80)
        case .share(let eventId):
            try need(filled(eventId, 80))
        case .talk(let seatId, let text):
            try need(filled(seatId, 80) && filled(text, 2000))
        case .memory(let m):
            let sizes = filled(m.action, 20) && (m.id?.count ?? 0) <= 80 && (m.text?.count ?? 0) <= Memories.maxText && (m.due?.count ?? 0) <= Memories.maxDue
            let people = m.present.map { $0.count <= 8 && $0.allSatisfy { filled($0, 80) } } ?? true
            let days = m.dueDays.map { (1...3650).contains($0) } ?? true
            try need(sizes && people && days)
        case .base(let m):
            let count = m.count.map { (1...Backpack.maxCount).contains($0) } ?? true
            try need((m.action == "store" || m.action == "take") && filled(m.base, 80) && filled(m.item, 210) && count)
        case .gate, .advance, .spectate, .ready, .hold, .ponder, .safety, .ballot:
            break
        }
    }

    public func message(id: String, raw: String) async {
        guard let c = clients[id] else { return }
        let msg: GuestMsg
        do {
            msg = try JsonCodec.decode(GuestMsg.self, from: raw)
            try validate(msg)
        } catch let e as CocError {
            if c.stage == .fresh { deny(id, "两端软件版本不一致，请都更新到最新版") }
            else { send(id, .error(text: e.message)) }
            return
        } catch {
            if c.stage == .fresh { deny(id, "两端软件版本不一致，请都更新到最新版") }
            else { send(id, .error(text: "房主无法识别这次操作")) }
            return
        }

        do {
            switch msg {
            case .join(let v, let code, let name, let token, let lastSeq) where c.stage == .fresh:
                _ = v
                await join(id: id, c: c, code: code, name: name, token: token, lastSeq: lastSeq)
            case .seat(let seatId, let ch) where c.stage == .lobby:
                try await sit(id: id, c: c, seatId: seatId, character: ch)
            case .spectate where c.stage == .lobby:
                spectate(id: id, c: c)
            case .gate(let gateId, let ok) where c.stage == .seated:
                if c.seatId == Seat.spectator {
                    send(id, .error(text: "旁观者只能观看，不能操作"))
                } else if let g = gates[gateId], g.info.seatId == c.seatId {
                    g.done(ok)
                }
            case .ready(let r) where c.stage == .seated:
                if c.seatId == Seat.spectator {
                    send(id, .error(text: "旁观者只能观看，不能操作"))
                } else {
                    try await opts.onReady(c.seatId, r)
                }
            case .safety(let kind) where c.stage == .seated:
                // 安全牌人人可按，包括旁观者；“继续”留给在座的人
                if c.seatId == Seat.spectator && kind == .resume {
                    send(id, .error(text: "由在座的玩家决定何时继续"))
                } else {
                    try await opts.act(c.seatId, msg)
                }
            case .say, .check, .roll, .push, .advance, .hold, .invite, .ruling, .ponder, .share, .memory, .talk, .base, .item, .token, .point, .wall, .ballot:
                guard c.stage == .seated else { return }
                if c.seatId == Seat.spectator {
                    send(id, .error(text: "旁观者只能观看，不能操作"))
                } else {
                    try await opts.act(c.seatId, msg)
                }
            default:
                break
            }
        } catch is CancellationError {
            return
        } catch let e as LlmError {
            if clients[id] != nil && e.kind != .aborted { send(id, .error(text: e.message)) }
        } catch let e as CocError {
            if clients[id] != nil { send(id, .error(text: e.message)) }
        } catch {
            if clients[id] != nil { send(id, .error(text: error.localizedDescription)) }
        }
    }

    private func join(id: String, c: Client, code: String, name: String, token: String?, lastSeq: Int) async {
        if code != opts.save.code {
            wrong[c.address, default: 0] += 1
            deny(id, "房间码不正确")
            return
        }
        c.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let token, let known = opts.save.tokens[token] {
            let dupes = clients.filter { $0.key != id && $0.value.token == token }.map(\.key)
            for d in dupes { deny(d, "你在另一处重新加入了") }
            c.token = token
            welcome(id: id, c: c, seatId: known.seatId, lastSeq: lastSeq)
            return
        }
        c.stage = .waiting
        send(id, .wait)
        opts.changed()
        let ok = await opts.approve(id, c.name, c.address)
        guard clients[id] != nil else { return }
        if !ok {
            deny(id, "房主没有同意加入")
            return
        }
        c.stage = .lobby
        send(id, .lobby(title: opts.title(), seats: openSeats(), system: opts.system))
        opts.changed()
    }

    private func sit(id: String, c: Client, seatId: String, character: Character?) async throws {
        guard let open = openSeats().first(where: { $0.id == seatId }) else {
            send(id, .lobby(title: opts.title(), seats: openSeats(), system: opts.system))
            throw CocError("这个座位已经有人了")
        }
        if open.character == nil && character == nil {
            throw CocError("请选择一张角色卡")
        }
        let token = CocChars.newId()
        opts.save.tokens[token] = TokenInfo(name: c.name, seatId: seatId)
        do {
            try await opts.assign(seatId, c.name, open.character == nil ? character : nil)
        } catch {
            opts.save.tokens.removeValue(forKey: token)
            throw error
        }
        opts.saveChanged(opts.save)
        if clients[id] != nil {
            c.token = token
            welcome(id: id, c: c, seatId: seatId, lastSeq: 0)
        }
        for (oid, oc) in clients where oc.stage == .lobby {
            send(oid, .lobby(title: opts.title(), seats: openSeats(), system: opts.system))
        }
    }

    private func spectate(id: String, c: Client) {
        let token = CocChars.newId()
        opts.save.tokens[token] = TokenInfo(name: c.name, seatId: Seat.spectator)
        opts.saveChanged(opts.save)
        c.token = token
        welcome(id: id, c: c, seatId: Seat.spectator, lastSeq: 0)
    }

    private func welcome(id: String, c: Client, seatId: String, lastSeq: Int) {
        let log = opts.log()
        let top = log.last?.seq ?? 0
        let from = lastSeq <= top ? lastSeq : 0
        c.stage = .seated
        c.seatId = seatId
        c.sent = top
        let pubSeats = opts.baseSeats().map { $0.publicFor(seatId) }
        send(
            id,
            .welcome(
                title: opts.title(),
                seatId: seatId,
                token: c.token,
                seats: pubSeats,
                from: from,
                events: Privacy.logForDevice(log, viewer: seatId, after: from, tracker: fog),
                busy: opts.busy(),
                system: opts.system,
                check: opts.check(),
                ready: opts.ready()
            )
        )
        if seatId != Seat.spectator {
            for g in gates.values where g.info.seatId == seatId {
                send(id, .gate(g.info))
            }
        }
        for m in opts.desk(seatId) { send(id, m) }
        opts.changed()
    }

    /// 日志有新内容时调用，把各人可见的部分发出去。
    public func sync() {
        let log = opts.log()
        let top = log.last?.seq ?? 0
        guard clients.values.contains(where: { $0.stage == .seated && $0.sent < top }) else { return }
        fog.feed(log)
        for (id, c) in clients where c.stage == .seated && c.sent < top {
            let events = Privacy.logForDevice(log, viewer: c.seatId, after: c.sent, tracker: fog)
            c.sent = top
            if !events.isEmpty { send(id, .events(events)) }
        }
    }

    private func broadcast(_ msg: HostMsg) {
        guard let raw = try? JsonCodec.encodeString(msg) else { return }
        for (id, c) in clients where c.stage == .seated {
            opts.send(id, raw)
        }
    }

    public func draftChanged(_ d: Draft?) {
        guard let d else {
            broadcast(.draft(nil))
            return
        }
        if d.isPrivate { return }
        guard let to = d.to else {
            broadcast(.draft(d))
            return
        }
        // 分头行动或私下说话时，只发给看得到的座位
        let plain = Draft(seatId: d.seatId, text: d.text)
        guard let raw = try? JsonCodec.encodeString(HostMsg.draft(plain)) else { return }
        let targetSeats = Set(to)
        for (id, c) in clients where c.stage == .seated && targetSeats.contains(c.seatId) {
            opts.send(id, raw)
        }
    }

    public func deskChanged(_ msg: HostMsg) { broadcast(msg) }

    /// 停止生成时，把还在等确认的掷骰一并放行。
    public func releaseGates() {
        for g in Array(gates.values) { g.done(false) }
    }

    public func point(name: String, at: String) {
        broadcast(.point(name: name, at: at))
    }

    public func busyChanged(_ busy: Bool) {
        broadcast(.busy(busy))
    }

    public func readyChanged(_ ready: [String: Stance]) {
        broadcast(.ready(ready))
    }

    public func toSeat(_ seatId: String, _ msg: HostMsg) {
        for (id, c) in clients where c.stage == .seated && c.seatId == seatId {
            send(id, msg)
        }
    }

    /// 请远程玩家确认掷骰或花费幸运；不在线时直接取默认值。
    public func ask(_ info: GateInfo) async -> Bool {
        if !online(info.seatId) { return info.kind == .roll }
        return await withCheckedContinuation { cont in
            var resumed = false
            gates[info.id] = Gate(info: info) { [weak self] ok in
                guard !resumed else { return }
                resumed = true
                self?.gates.removeValue(forKey: info.id)
                self?.toSeat(info.seatId, .gateDone(id: info.id))
                cont.resume(returning: ok)
            }
            toSeat(info.seatId, .gate(info))
        }
    }

    /// 收回座位，原来的人需要重新加入。
    public func release(seatId: String) {
        let deadTokens = opts.save.tokens.filter { $0.value.seatId == seatId }.map(\.key)
        for t in deadTokens { opts.save.tokens.removeValue(forKey: t) }
        opts.saveChanged(opts.save)
        let targets = clients.filter { $0.value.seatId == seatId }.map(\.key)
        for id in targets { deny(id, "房主收回了你的座位") }
        opts.changed()
    }
}
