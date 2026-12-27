import Foundation
import Combine

public enum ThemeName: String, Codable, CaseIterable, Equatable, Sendable {
    case archive
    case mythos
    case plain

    public var label: String {
        switch self {
        case .archive: return "羊皮纸"
        case .mythos: return "墨水"
        case .plain: return "暗夜"
        }
    }
}

public enum ThemeMode: String, Codable, CaseIterable, Equatable, Sendable {
    case auto
    case light
    case dark

    public var label: String {
        switch self {
        case .auto: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

public struct Prefs: Codable, Equatable, Sendable {
    public var theme: ThemeName
    public var mode: ThemeMode
    public var scale: Double
    public var manualRoll: Bool
    public var autoMates: Bool
    public var models: [String: String]
    public var uiFont: String
    public var textFont: String
    public var autoUpdate: Bool

    public init(
        theme: ThemeName = .archive, mode: ThemeMode = .auto, scale: Double = 1.0,
        manualRoll: Bool = true, autoMates: Bool = true, models: [String: String] = [:],
        uiFont: String = "", textFont: String = "", autoUpdate: Bool = true
    ) {
        self.theme = theme; self.mode = mode; self.scale = scale; self.manualRoll = manualRoll
        self.autoMates = autoMates; self.models = models; self.uiFont = uiFont
        self.textFont = textFont; self.autoUpdate = autoUpdate
    }

    enum CodingKeys: String, CodingKey {
        case theme, mode, scale, manualRoll, autoMates, models, uiFont, textFont, autoUpdate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = try c.decodeIfPresent(ThemeName.self, forKey: .theme) ?? .archive
        mode = try c.decodeIfPresent(ThemeMode.self, forKey: .mode) ?? .auto
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0
        manualRoll = try c.decodeIfPresent(Bool.self, forKey: .manualRoll) ?? true
        autoMates = try c.decodeIfPresent(Bool.self, forKey: .autoMates) ?? true
        models = try c.decodeIfPresent([String: String].self, forKey: .models) ?? [:]
        uiFont = try c.decodeIfPresent(String.self, forKey: .uiFont) ?? ""
        textFont = try c.decodeIfPresent(String.self, forKey: .textFont) ?? ""
        autoUpdate = try c.decodeIfPresent(Bool.self, forKey: .autoUpdate) ?? true
    }
}

public struct Unsent: Codable, Equatable, Sendable {
    public var text: String
    public var seat: String
    public var mode: Channel?
    public var to: String
    public var npc: String
    public var secret: Bool
    public var room: String?

    public init(text: String, seat: String = "", mode: Channel? = nil, to: String = "public", npc: String = "", secret: Bool = false, room: String? = nil) {
        self.text = text; self.seat = seat; self.mode = mode; self.to = to
        self.npc = npc; self.secret = secret; self.room = room
    }
}

public struct TurnError: Equatable, Sendable {
    public let message: String
    public let model: String?
    public init(message: String, model: String? = nil) {
        self.message = message; self.model = model
    }
}

public struct RecapCache: Codable, Equatable, Sendable {
    public var lastSeq: Int
    public var text: String
    public var createdAt: Int64

    public init(lastSeq: Int, text: String, createdAt: Int64) {
        self.lastSeq = lastSeq; self.text = text; self.createdAt = createdAt
    }
}

public struct JoinRequest: Identifiable {
    public let id: String
    public let name: String
    public let address: String
    public let reply: (Bool) -> Void

    public init(id: String, name: String, address: String, reply: @escaping (Bool) -> Void) {
        self.id = id; self.name = name; self.address = address; self.reply = reply
    }
}

public struct TableView {
    public let log: [GameEvent]
    public let state: GameState
}

/// 界面共用的服务：存储、密钥、模型与偏好。
@MainActor
public final class Services: ObservableObject {
    public let store: Store
    public let secrets: SecretStore
    public let llm: LlmClient
    @Published public private(set) var prefs: Prefs
    /// 把地图画成带坐标的图片，由界面提供
    public var drawPicture: ((MapState) async -> String?)?

    public init(store: Store, secrets: SecretStore, llm: LlmClient) {
        self.store = store
        self.secrets = secrets
        self.llm = llm
        self.prefs = store.setting("prefs", as: Prefs.self) ?? Prefs()
    }

    public func setPrefs(_ p: Prefs) {
        prefs = p
        store.setSetting("prefs", p)
    }

    public func profileFor(_ role: TurnRole, game: Game? = nil) throws -> LlmProfile {
        let id = game?.models[role.rawValue] ?? prefs.models[role.rawValue] ?? game?.models[TurnRole.kp.rawValue] ?? prefs.models[TurnRole.kp.rawValue]
        if let id, let p = store.profile(id) { return p }
        if let first = store.profiles().first { return first }
        throw CocError("还没有配置模型。请先到“设置”里添加一个 LLM 接口")
    }

    public func fallbackProfile(primary: LlmProfile, game: Game? = nil) -> LlmProfile? {
        let id = game?.models["fallback"] ?? prefs.models["fallback"]
        guard let id, !id.isEmpty, id != primary.id else { return nil }
        return store.profile(id)
    }

    public func chat(_ role: TurnRole, request: ChatRequest, game: Game? = nil, onText: @escaping (String) -> Void = { _ in }) async throws -> ChatResult {
        try await chatTracked(role, request: request, game: game, onText: onText, onThinking: {}, onFallback: { _, _, _ in }, onUsed: { _, _ in })
    }

    public func chatTracked(
        _ role: TurnRole,
        request: ChatRequest,
        game: Game?,
        onText: @escaping (String) -> Void,
        onThinking: @escaping () -> Void,
        onFallback: (LlmProfile, LlmProfile, LlmError) -> Void,
        onUsed: (LlmProfile, TokenUsage?) -> Void
    ) async throws -> ChatResult {
        let primary = try profileFor(role, game: game)
        let fallback = fallbackProfile(primary: primary, game: game)
        var emitted = false
        do {
            let res = try await llm.chat(profile: primary, request: request, onThinking: onThinking) { chunk in
                emitted = true
                onText(chunk)
            }
            onUsed(primary, res.usage)
            return res
        } catch let e as LlmError {
            let retryable = e.kind == .rate || e.kind == .server || e.kind == .network
            guard !emitted, let fallback, retryable else { throw e }
            onFallback(primary, fallback, e)
            let res = try await llm.chat(profile: fallback, request: request, onThinking: onThinking, onText: onText)
            onUsed(fallback, res.usage)
            return res
        }
    }
}

/// 有人在地图上指了某个格子。id 每次不同，连续指同一格也能分辨。
public struct MapPoint: Equatable, Sendable {
    public let id: Int
    public let name: String
    public let cell: Cell
}

/// 现实时间的倒计时。endsAt 按本机时间计（毫秒）；开机计时在手机休眠时会停，不能用。
public struct Countdown: Equatable, Sendable {
    public let title: String
    public let total: Int
    public let endsAt: Int64

    init(title: String, seconds: Int) {
        self.title = title
        total = seconds
        endsAt = Store.nowMs() + Int64(seconds) * 1000
    }

    /// 剩余秒数
    public var left: Int { Int(max(0, (endsAt - Store.nowMs() + 999) / 1000)) }
}

/// 跑团界面统一抽象（不区分本机主持与加入房间）。
@MainActor
public protocol GameTable: AnyObject {
    var version: Int { get }
    var draft: Draft? { get }
    var progress: TurnProgress? { get }
    var lastError: TurnError? { get }
    var gates: [GateInfo] { get }
    var title: String { get }
    var system: RuleSystem { get }
    var defaultCheck: CheckExtra? { get }
    var mine: [String] { get }
    var isSpectator: Bool { get }
    var readySeats: [String] { get }
    var readyTargets: [String] { get }
    var busy: Bool { get }
    var offline: Bool { get }
    var isKp: Bool { get }
    var settleKey: String { get }
    var view: TableView { get }
    var unsent: Unsent? { get set }
    var notes: String { get set }
    var worldNotes: WorldNotes { get set }
    var noticeText: String? { get set }

    func pinnedSkills(characterId: String) -> [String]
    func togglePin(characterId: String, skill: String)
    func setReady(seatId: String, ready: Bool) async throws
    func say(seatId: String, channel: Channel, text: String, secret: Bool) async throws
    func check(seatId: String, skill: String, extra: CheckExtra?) async throws
    func roll(expr: String) async throws
    func push(checkId: String, how: String) async throws
    func advance() async throws
    /// 整理物品，含义同 move_item 动作。add、discard 和改名改数量只有房主能用。
    func item(seatId: String, _ m: ItemMsg) async throws
    /// 移动自己的棋子
    func stepToken(seatId: String, to: String) async throws
    /// 在地图上指一下某个格子，只显示几秒，不写进记录
    func point(at: String) throws
    /// 有人刚指过的格子
    var pointed: MapPoint? { get }
    /// 改动线索墙
    func wall(seatId: String, _ m: WallMsg) async throws
    /// 按安全牌：立刻停止生成，记录里不写是谁
    func safety(_ kind: SafetyKind) async throws
    /// 投票，结束前可以改投
    func cast(seatId: String, voteId: String, option: Int) async throws
    /// 本机座位投过什么，只在本机显示
    func castBy(voteId: String, seatId: String) -> Int?
    /// 这次投票已投几人、共几人；没有投票时为空
    var ballots: Ballots? { get }
    /// 现实时间的倒计时；没有时为空
    var timer: Countdown? { get }
    func answer(gateId: String, ok: Bool)
    func close()
}

extension GameTable {
    public var isKp: Bool { mine.contains(Seat.kp) }
    public var settleKey: String { view.log.first?.id ?? "" }
}

/// 本机主持的一局（AI 或真人 KP）。
@MainActor
public final class HostTable: ObservableObject, GameTable, Gates {
    @Published public private(set) var version: Int = 0
    @Published public private(set) var draft: Draft?
    @Published public private(set) var progress: TurnProgress?
    @Published public private(set) var lastError: TurnError?
    @Published public var noticeText: String?
    @Published public private(set) var pointed: MapPoint?
    @Published public private(set) var joins: [JoinRequest] = []
    @Published public private(set) var timer: Countdown?
    @Published public private(set) var roomRevision: Int = 0

    public private(set) var game: Game
    public private(set) var library: Library
    public private(set) var session: Session!

    private let services: Services
    private var campaign: Campaign?
    private var cachedView: TableView?
    private var waiting: [(GateInfo, CheckedContinuation<Bool, Never>)] = []
    private var limits: [TurnRole: Limits] = [:]
    private var working = false
    private var retryAction: (() async throws -> Void)?
    private var lastModel: String?
    private var ponderTask: Task<String, Error>?
    private var ideasNow: (seatId: String, lastSeq: Int, items: [String])?
    private var pendingUsage: [(String, LlmProfile, TokenUsage)] = []
    private var readySet: [String] = []
    /// 选票只在内存里，结束前谁也看不到
    private var votes: [String: Int] = [:]
    private var votesOf = ""
    private var own: [String: Int] = [:]
    private var roomServer: RoomServer?
    private var roomHost: RoomHost?
    private var roomBeacon: RoomBeacon?
    private var roomSave: RoomSave?
    public var onRemoteGate: ((GateInfo) -> Void)?
    public var onTurnFinished: ((String) -> Void)?

    public init(services: Services, game: Game, library: Library, log: [GameEvent], campaign: Campaign? = nil, rng: @escaping Rng = Dice.crypto) {
        self.services = services
        self.game = game
        self.library = library
        self.campaign = campaign

        self.session = Session(options: SessionOptions(
            seats: game.seats,
            log: log,
            library: library,
            house: game.house,
            append: { [weak self] items, by in
                guard let self else { return [] }
                return try self.services.store.append(self.game.id, items: items, by: by)
            },
            chat: { [weak self] role, req, onText in
                guard let self else { throw LlmError.aborted() }
                self.lastModel = (try? self.services.profileFor(role, game: self.game).name)
                return try await self.services.chatTracked(
                    role, request: req, game: self.game, onText: onText,
                    onThinking: { [weak self] in self?.setThinking() },
                    onFallback: { [weak self] from, to, _ in
                        self?.lastModel = to.name
                        self?.noticeText = "主接口“\(from.name)”暂时不可用，已自动切换到备用接口“\(to.name)”"
                    },
                    onUsed: { [weak self] profile, tokens in
                        self?.recordCall(role: role, profile: profile, tokens: tokens)
                    }
                )
            },
            limits: { [weak self] role in self?.limits[role] ?? Limits(context: 32000, output: 4000) },
            gates: self,
            rng: rng,
            onChanged: { [weak self] in self?.bump(logChanged: true) },
            onDraft: { [weak self] d in
                self?.draft = d
                self?.roomHost?.draftChanged(d)
                self?.bump(logChanged: false)
            },
            onProgress: { [weak self] p in
                guard let self else { return }
                if p == nil || self.session.busy {
                    self.progress = p
                    self.bump(logChanged: false)
                }
            },
            system: game.system,
            campaignContext: campaign?.toContext() ?? "",
            picture: { [weak self] s in await self?.services.drawPicture?(s) },
            safety: game.limits
        ))
    }

    public static func open(services: Services, gameId: String) throws -> HostTable {
        guard let game = services.store.game(gameId) else { throw CocError("找不到这个存档") }
        let mod = game.moduleId.flatMap { services.store.book($0) }
        let books = game.bookIds.compactMap { services.store.book($0) }
        let camp = game.campaignId.flatMap { services.store.campaign($0) }
        return HostTable(services: services, game: game, library: Library(module: mod, books: books, tables: (game.tableIds ?? []).compactMap { services.store.table($0) }), log: services.store.log(gameId), campaign: camp)
    }

    private func syncBeacon() {
        guard let beacon = roomBeacon, let host = roomHost, let server = roomServer else { return }
        beacon.update(BeaconInfo(title: game.title, system: game.system, port: server.port, seated: host.seatedCount, open: host.openSeats().count))
    }

    private func bump(logChanged: Bool) {
        if logChanged {
            cachedView = nil
            roomHost?.sync()
        }
        syncBeacon()
        version += 1
    }

    private func setThinking() {
        guard session.busy else { return }
        progress = TurnProgress(phase: "思考中", step: progress?.step ?? 0, startedAt: progress?.startedAt ?? Store.nowMs())
        bump(logChanged: false)
    }

    private func recordCall(role: TurnRole, profile: LlmProfile, tokens: TokenUsage?) {
        lastModel = profile.name
        guard let tokens, !tokens.isEmpty else { return }
        pendingUsage.append((role.rawValue, profile, tokens))
    }

    private func flushUsage() {
        guard !pendingUsage.isEmpty else { return }
        let batch = pendingUsage
        pendingUsage.removeAll()
        let now = Store.nowMs()
        var u = services.store.setting("usage:\(game.id)", as: GameUsage.self) ?? GameUsage()
        var grouped: [String: (String, LlmProfile, TokenUsage)] = [:]
        for (rk, p, tok) in batch {
            let key = "\(rk)|\(p.id)"
            if let old = grouped[key] {
                grouped[key] = (rk, p, old.2.add(tok))
            } else {
                grouped[key] = (rk, p, tok)
            }
        }
        for (_, item) in grouped {
            u = u.adding(TurnUsage(ts: now, role: item.0, profileName: item.1.name, model: item.1.model, tokens: item.2, cost: item.1.estimateCost(item.2), currency: item.1.priceUnit.isEmpty ? "¥" : item.1.priceUnit))
        }
        services.store.setSetting("usage:\(game.id)", u)
    }

    public var usage: GameUsage {
        services.store.setting("usage:\(game.id)", as: GameUsage.self) ?? GameUsage()
    }

    public func clearUsage() {
        services.store.setSetting("usage:\(game.id)", nil as GameUsage?)
        bump(logChanged: false)
    }

    public func dismissError() {
        lastError = nil
        retryAction = nil
        bump(logChanged: false)
    }

    public func retry() async throws {
        try await retryAction?()
    }

    public var title: String { game.title }
    public var system: RuleSystem { game.system }
    public var defaultCheck: CheckExtra? {
        guard system == .custom, let chk = library.check else { return nil }
        return CheckExtra(dice: chk.dice, low: chk.low)
    }
    public var gates: [GateInfo] { waiting.map(\.0) }
    public var mine: [String] { session.state.seats.filter { $0.control == .local }.map(\.id) }
    public var isSpectator: Bool { false }
    public var readySeats: [String] { readySet }
    public var readyTargets: [String] {
        session.state.investigators.filter { $0.control != .ai }.map(\.id)
    }
    public var busy: Bool { working || session.busy }
    public var offline: Bool { false }

    public var view: TableView {
        if let cachedView { return cachedView }
        let v = makeView()
        cachedView = v
        return v
    }

    private func makeView() -> TableView {
        let log = session.log
        if mine.contains(Seat.kp) { return TableView(log: log, state: session.state) }
        let viewers = mine.isEmpty ? ["-"] : mine
        var seen = Set<Int>()
        for id in viewers {
            for e in GameLog.visible(log, viewer: id) { seen.insert(e.seq) }
        }
        let viewer = mine.first ?? "viewer"
        let visible = log.filter { seen.contains($0.seq) }.map { e -> GameEvent in
            var copy = e
            if case .combat(var cb) = e.kind, let c = cb.combat {
                cb.combat = c.publicFor(viewer)
                copy.kind = .combat(cb)
            }
            return copy
        }
        let maps = MapFog.party(log)
        let all = maps.isEmpty ? visible : (visible + maps).sorted { $0.seq < $1.seq }
        return TableView(log: all, state: GameLog.replay(base: game.seats, log: all))
    }

    public var unsent: Unsent? {
        get { services.store.setting("unsent:\(game.id)", as: Unsent.self) }
        set { services.store.setSetting("unsent:\(game.id)", newValue) }
    }

    public var notes: String {
        get { services.store.setting("notes:\(game.id)", as: String.self) ?? "" }
        set { services.store.setSetting("notes:\(game.id)", newValue.isEmpty ? nil : newValue) }
    }

    public var worldNotes: WorldNotes {
        get { services.store.setting("world:\(game.id)", as: WorldNotes.self) ?? WorldNotes() }
        set {
            services.store.setSetting("world:\(game.id)", (newValue.npcs.isEmpty && newValue.places.isEmpty) ? nil : newValue)
            bump(logChanged: false)
        }
    }

    public func pinnedSkills(characterId: String) -> [String] {
        services.store.setting("pins:\(characterId)", as: [String].self) ?? []
    }

    public func togglePin(characterId: String, skill: String) {
        var list = pinnedSkills(characterId: characterId)
        if let idx = list.firstIndex(of: skill) {
            list.remove(at: idx)
        } else {
            if list.count >= 8 { list.removeFirst() }
            list.append(skill)
        }
        services.store.setSetting("pins:\(characterId)", list.isEmpty ? nil : list)
        bump(logChanged: false)
    }

    public func setReady(seatId: String, ready: Bool) async throws {
        if seatId == Seat.spectator || seatId == Seat.kp { throw CocError("不能为该座位切换准备状态") }
        if ready {
            if !readySet.contains(seatId) { readySet.append(seatId) }
        } else {
            readySet.removeAll { $0 == seatId }
        }
        roomHost?.readyChanged(readySet)
        bump(logChanged: false)
        if aiKp && !busy && !session.state.paused {
            let targets = readyTargets
            if targets.count >= 2 && targets.allSatisfy({ readySet.contains($0) }) {
                try await runTurnLoop()
            }
        }
    }

    // MARK: - Gates
    private func gate(seat: Seat, kind: GateKind, text: String, cost: Int? = nil) async -> Bool {
        if seat.control == .remote {
            let info = GateInfo(id: CocChars.newId(), seatId: seat.id, kind: kind, text: text, cost: cost)
            return await roomHost?.ask(info) ?? (kind == .roll)
        }
        if seat.control != .local || !services.prefs.manualRoll { return kind == .roll }
        let info = GateInfo(id: CocChars.newId(), seatId: seat.id, kind: kind, text: text, cost: cost)
        onRemoteGate?(info)
        return await withCheckedContinuation { cont in
            waiting.append((info, cont))
            bump(logChanged: false)
        }
    }

    public func confirmRoll(seat: Seat, what: String) async throws {
        _ = await gate(seat: seat, kind: .roll, text: what)
        // 等的时候按了停止，就不再掷
        try Task.checkCancellation()
    }

    public func offerLuck(seat: Seat, result: CheckResult, cost: Int) async throws -> Bool {
        let ok = await gate(seat: seat, kind: .luck, text: "掷出 \(result.roll.value)，差 \(cost) 点", cost: cost)
        try Task.checkCancellation()
        return ok
    }

    public func answer(gateId: String, ok: Bool) {
        if let idx = waiting.firstIndex(where: { $0.0.id == gateId }) {
            let entry = waiting.remove(at: idx)
            entry.1.resume(returning: ok)
            bump(logChanged: false)
        }
    }

    // MARK: - 回合控制
    private var aiKp: Bool { session.state.seat(Seat.kp)?.control == .ai }
    private var autoRun: Bool {
        aiKp && !busy && !session.state.paused && session.state.investigators.filter { $0.control != .ai }.count == 1
    }

    public var mates: [Seat] {
        let st = session.state
        return st.investigators.filter { seat in
            guard seat.control == .ai, let s = st.status[seat.id] else { return false }
            return s.life == .ok && s.sanity != .permanent
        }
    }

    public func currentCombatAiMate(_ s: GameState) -> Seat? {
        guard let c = s.combat, !c.order.isEmpty else { return nil }
        let idx = max(0, min(c.order.count - 1, c.turn))
        guard let sid = c.order[idx].seatId else { return nil }
        return mates.first(where: { $0.id == sid })
    }

    /// - Parameter aside: 不推进剧情的事，暂停时也可以用
    private func work(aside: Bool = false, _ body: @escaping () async throws -> Void) async throws {
        if busy { throw CocError("上一轮还在进行中") }
        if session.state.paused && !aside { throw CocError("现在是暂停状态，点“继续”后再往下玩") }
        readySet.removeAll()
        roomHost?.readyChanged([])
        working = true
        lastError = nil
        retryAction = nil
        lastModel = nil
        roomHost?.busyChanged(true)
        bump(logChanged: false)
        defer {
            flushUsage()
            progress = nil
            working = false
            roomHost?.busyChanged(false)
            bump(logChanged: false)
            onTurnFinished?(game.title)
        }
        do {
            for r in [TurnRole.kp, .player, .summary, .vision] {
                let p = try services.profileFor(r, game: game)
                limits[r] = Limits(context: p.contextTokens, output: min(p.maxTokens, p.contextTokens / 3))
            }
            try await body()
        } catch let e as LlmError {
            if e.kind != .aborted {
                lastError = TurnError(message: e.message, model: lastModel)
                retryAction = { [weak self] in try await self?.work(aside: aside, body) }
            }
            throw e
        } catch let e as CocError {
            lastError = TurnError(message: e.message, model: lastModel)
            retryAction = { [weak self] in try await self?.work(aside: aside, body) }
            throw e
        }
    }

    private func runTurnLoop(ooc: Bool = false) async throws {
        try await work { [self] in
            if ooc || self.session.state.combat == nil {
                let msgs = self.session.state.events.compactMap { e -> (Int, String)? in
                    if case .message = e.kind { return (e.seq, e.by) }
                    return nil
                }
                let lastKp = msgs.last(where: { $0.1 == Seat.kp })?.0 ?? 0
                let spoke = Set(msgs.filter { $0.0 > lastKp }.map(\.1))
                if !ooc && lastKp > 0 && !spoke.isEmpty && self.services.prefs.autoMates {
                    for m in self.mates where !spoke.contains(m.id) {
                        try await self.session.playerTurn(seatId: m.id)
                    }
                }
                let hint = ooc ? "请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" : nil
                if try await self.session.kpTurn(hint: hint) {
                    self.noticeText = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"
                }
                return
            }
            var acted = Set<String>()
            let msgs0 = self.session.state.events.compactMap { e -> (Int, String)? in
                if case .message = e.kind { return (e.seq, e.by) }
                return nil
            }
            let lastKp0 = msgs0.last(where: { $0.1 == Seat.kp })?.0 ?? 0
            let spoke0 = Set(msgs0.filter { $0.0 > lastKp0 }.map(\.1))
            if self.services.prefs.autoMates, let first = self.currentCombatAiMate(self.session.state), !spoke0.contains(first.id) {
                acted.insert(first.id)
                try await self.session.playerTurn(seatId: first.id)
            }
            if try await self.session.kpTurn() {
                self.noticeText = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"
            }
            let limit = self.mates.count
            for _ in 0..<limit {
                guard self.services.prefs.autoMates, let next = self.currentCombatAiMate(self.session.state) else { break }
                if !acted.insert(next.id).inserted { break }
                try await self.session.playerTurn(seatId: next.id)
                if try await self.session.kpTurn() {
                    self.noticeText = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"
                }
            }
        }
    }

    public func say(seatId: String, channel: Channel, text: String, secret: Bool) async throws {
        lastError = nil
        retryAction = nil
        try await session.say(seatId: seatId, channel: channel, text: text, secret: secret)
        if autoRun { try await runTurnLoop(ooc: channel == .ooc) }
    }

    public func advance() async throws {
        if aiKp {
            try await runTurnLoop()
            return
        }
        try await work { [self] in
            if let c = self.session.state.combat, !c.order.isEmpty {
                let cur = c.order[max(0, min(c.order.count - 1, c.turn))]
                guard let mate = self.currentCombatAiMate(self.session.state) else {
                    throw CocError("当前战斗轮到 \(cur.name)，不是 AI 队友的回合")
                }
                try await self.session.playerTurn(seatId: mate.id)
                return
            }
            for m in self.mates {
                try await self.session.playerTurn(seatId: m.id)
            }
        }
    }

    public func ask(_ question: String) async throws {
        try await work(aside: true) { [self] in try await self.session.ask(question) }
    }

    public func stop() {
        guard session.busy else { return }
        session.stop()
        // 正在等掷骰确认时也要停得下来
        let pending = waiting
        waiting.removeAll()
        for (_, cont) in pending { cont.resume(returning: false) }
        roomHost?.releaseGates()
    }

    public var canRewrite: Bool {
        guard !busy, aiKp, let last = session.state.events.last(where: { !Desk.aside($0) }) else { return false }
        if case .message(let m) = last.kind { return last.by == Seat.kp && m.channel != .ooc }
        return false
    }

    public func rewrite() async throws {
        if busy { throw CocError("上一轮还在进行中") }
        // 贴便签、投票这类事不打断叙述
        let events = session.state.events.filter { !Desk.aside($0) }
        var i = events.count - 1
        while i >= 0 {
            if case .message(let m) = events[i].kind, events[i].by == Seat.kp && m.channel != .ooc {
                i -= 1
            } else {
                break
            }
        }
        if i == events.count - 1 { throw CocError("当前没有可以重写的叙述") }
        try await session.retractFrom(seq: events[i + 1].seq)
        try await work { [self] in
            if try await self.session.kpTurn(hint: "请根据以上已经发生的结果，换一种写法重新叙述这一段。不要重复之前已经写过的段落，也不要要求新的检定、掷骰或改动数值。", allowTools: false) {
                self.noticeText = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"
            }
        }
    }

    public func regenerate() async throws {
        if busy { throw CocError("上一轮还在进行中") }
        let events = session.state.events
        // 整理物品不算发言，否则会找不到要重来的内容
        let lastNonKp = events.last(where: { e in
            if case .message = e.kind { return e.by != Seat.kp }
            return false
        })?.seq ?? 0
        if let first = events.first(where: {
            if case .seat = $0.kind { return false }
            return $0.seq > lastNonKp && !Desk.aside($0)
        }) {
            try await session.retractFrom(seq: first.seq)
        }
        try await work { [self] in
            if try await self.session.kpTurn() {
                self.noticeText = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"
            }
        }
    }

    public func updateGame(_ updated: Game) throws {
        let t = updated.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { throw CocError("请填写存档名称") }
        var next = game
        next.title = String(t.prefix(60))
        next.moduleId = updated.moduleId
        next.bookIds = updated.bookIds
        next.models = updated.models
        next.house = updated.house
        next.campaignId = updated.campaignId
        next.tableIds = (updated.tableIds?.isEmpty == false) ? updated.tableIds : nil
        func limit(_ s: String?) -> String? {
            let t = String((s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
            return t.isEmpty ? nil : t
        }
        next.lines = limit(updated.lines)
        next.veils = limit(updated.veils)
        try services.store.save(next)
        let mod = next.moduleId.flatMap { services.store.book($0) }
        let books = next.bookIds.compactMap { services.store.book($0) }
        let camp = next.campaignId.flatMap { services.store.campaign($0) }
        game = next
        library = Library(module: mod, books: books, tables: (next.tableIds ?? []).compactMap { services.store.table($0) })
        campaign = camp
        session.updateConfig(library: library, house: next.house, campaignContext: camp?.toContext() ?? "", safety: next.limits)
        lastError = nil
        bump(logChanged: true)
    }

    // MARK: - 座位管理
    private func nextSeatId() -> String {
        var ids = game.seats.map(\.id)
        for e in session.log {
            if case .seat(let sb) = e.kind { ids.append(sb.seat.id) }
        }
        let maxNum = ids.compactMap { $0.hasPrefix("p") ? Int($0.dropFirst()) : nil }.max() ?? 0
        return "p\(maxNum + 1)"
    }

    public func setKpControl(_ control: Control) async throws {
        if control == .remote { throw CocError("KP 座位不能设为局域网玩家") }
        var kp = session.state.seat(Seat.kp) ?? Seat(id: Seat.kp, name: "KP")
        kp.control = control
        try await session.setSeat(kp)
    }

    public func addSeat(control: Control, name: String, character: Character?) async throws {
        let seats = session.state.seats
        if seats.filter({ $0.id != Seat.kp }).count >= 8 { throw CocError("最多只能有 8 个角色座位") }
        if control != .remote && character == nil { throw CocError("请先选择角色卡") }
        if let ch = character, ch.system != game.system { throw CocError("这一局用的是\(RpgSystem.label(game.system))，请换一张对应的角色卡") }
        if let ch = character, seats.contains(where: { $0.character?.name == ch.name }) { throw CocError("已经有名叫“\(ch.name)”的角色了，请换一张卡或改名") }
        let id = nextSeatId()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? (control == .ai ? "AI" : (control == .remote ? "空位 \(id.dropFirst())" : "玩家")) : trimmed
        try await session.setSeat(Seat(id: id, name: label, control: control, character: character))
    }

    public func updateSeat(seatId: String, control: Control, name: String, character: Character?) async throws {
        if seatId == Seat.kp { throw CocError("请用 KP 切换功能修改主持方式") }
        let seats = session.state.seats
        guard let old = seats.first(where: { $0.id == seatId }) else { throw CocError("找不到这个座位") }
        if control != .remote && character == nil { throw CocError("请先选择角色卡") }
        if let ch = character, ch.system != game.system { throw CocError("这一局用的是\(RpgSystem.label(game.system))，请换一张对应的角色卡") }
        if let ch = character, seats.contains(where: { $0.id != seatId && $0.character?.name == ch.name }) { throw CocError("已经有名叫“\(ch.name)”的角色了，请换一张卡或改名") }
        if old.control == .remote && control != .remote { roomHost?.release(seatId: seatId) }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? (control == .ai ? "AI" : old.name) : trimmed
        try await session.setSeat(Seat(id: old.id, name: label, control: control, character: character))
    }

    public func addRemoteSeat() async throws {
        try await addSeat(control: .remote, name: "", character: nil)
    }

    public func removeSeat(_ seatId: String) async throws {
        if seatId == Seat.kp { throw CocError("不能移除 KP 座位") }
        guard let old = session.state.seats.first(where: { $0.id == seatId }) else { throw CocError("找不到这个座位") }
        roomHost?.release(seatId: seatId)
        try await session.setSeat(old, removed: true)
    }

    // MARK: - 桌面工具
    public func wall(seatId: String, _ m: WallMsg) async throws {
        try await session.act(name: "wall", args: m.toArgs(seatId: seatId), by: seatId)
    }

    public func safety(_ kind: SafetyKind) async throws {
        if kind == .resume {
            try await session.safety(kind)
            return
        }
        while busy {
            // 可能正好在两段生成之间，所以一直请求到真的停下
            stop()
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        try await session.safety(kind)
        // AI 主持时直接换方向，不用再有人开口
        if kind == .pause || !aiKp || busy || session.state.paused { return }
        let hint = kind == .skip
            ? "有人按了“跳过”。不要描述被跳过的内容，直接从之后的场景接着讲。"
            : "有人按了“淡化”。用一两句话把当前内容带过，然后接着往下讲。"
        try await work { [self] in
            if try await self.session.kpTurn(hint: hint) {
                self.noticeText = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"
            }
        }
    }

    public func startTimer(title: String, seconds: Int) throws {
        let t = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard (1...86_400).contains(seconds) else { throw CocError("倒计时应在 1 秒到 24 小时之间") }
        let made = Countdown(title: t.isEmpty ? "倒计时" : t, seconds: seconds)
        timer = made
        roomHost?.deskChanged(.timer(title: made.title, seconds: seconds))
        bump(logChanged: false)
    }

    public func stopTimer() {
        timer = nil
        roomHost?.deskChanged(.timer(title: "", seconds: 0))
        bump(logChanged: false)
    }

    /// 能投票的人就是 readyTargets：真人玩家。AI 队友和旁观者不投。
    public var ballots: Ballots? {
        guard let v = session.state.vote else { return nil }
        return Ballots(voteId: v.voteId, count: votesOf == v.voteId ? votes.count : 0, total: readyTargets.count)
    }

    public func castBy(voteId: String, seatId: String) -> Int? { own["\(voteId)|\(seatId)"] }

    public func startVote(title: String, options: [String]) async throws {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var list: [String] = []
        for o in options.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !o.isEmpty && !list.contains(o) { list.append(o) }
        guard (1...80).contains(t.count) else { throw CocError("请写明要投票决定什么（1–80 字）") }
        guard (2...8).contains(list.count), list.allSatisfy({ $0.count <= 40 }) else { throw CocError("需要 2–8 个不同的选项，每个最多 40 字") }
        if session.state.vote != nil { throw CocError("上一次投票还没有结束") }
        if readyTargets.isEmpty { throw CocError("没有可以投票的真人玩家") }
        try await session.vote(VoteBody(voteId: CocChars.newId(), title: t, options: list))
        ballotsChanged()
    }

    public func cast(seatId: String, voteId: String, option: Int) async throws {
        guard let v = session.state.vote, v.voteId == voteId else { throw CocError("这次投票已经结束") }
        let voters = readyTargets
        guard voters.contains(seatId) else { throw CocError("只有真人玩家可以投票") }
        guard v.options.indices.contains(option) else { throw CocError("没有这个选项") }
        // 重开软件后内存里没有选票，需要大家重新投
        if votesOf != voteId { votes.removeAll() }
        votesOf = voteId
        votes[seatId] = option
        if mine.contains(seatId) { own["\(voteId)|\(seatId)"] = option }
        ballotsChanged()
        // 人到齐就公布，不用再点一次
        if voters.allSatisfy({ votes[$0] != nil }) { try await endVote() }
    }

    /// - Parameter cancel: 作废，不公布票数
    public func endVote(cancel: Bool = false) async throws {
        guard var v = session.state.vote else { return }
        let all = votesOf == v.voteId ? votes : [:]
        let voters = readyTargets
        if cancel { v.cancelled = true } else {
            // 中途离场的人不计票
            v.counts = v.options.indices.map { i in all.filter { $0.value == i && voters.contains($0.key) }.count }
        }
        try await session.vote(v)
        votes.removeAll()
    }

    private func ballotsChanged() {
        if let b = ballots { roomHost?.deskChanged(.ballots(b)) }
        bump(logChanged: false)
    }

    // MARK: - 局域网房主
    public var roomOpen: Bool { roomServer != nil }
    public var roomPort: Int { roomServer?.port ?? 38917 }
    public var roomCode: String { roomSave?.code ?? "" }
    public var seatedCount: Int { roomHost?.seatedCount ?? 0 }
    public var spectatorCount: Int { roomHost?.spectatorCount ?? 0 }

    public func roomOnline(_ seatId: String) -> Bool { roomHost?.online(seatId) ?? false }
    public func roomTaken(_ seatId: String) -> Bool { roomHost?.taken(seatId) ?? false }
    public func releaseRoomSeat(_ seatId: String) {
        roomHost?.release(seatId: seatId)
        roomRevision += 1
    }

    public func openRoom(port: Int = 38917, discoveryPort: UInt16 = Discovery.defaultPort, beaconTargets: [String] = []) throws {
        if roomServer != nil { return }
        let key = "room:\(game.id)"
        let randomCode = String(format: "%06d", Int.random(in: 0..<1_000_000))
        let save = services.store.setting(key, as: RoomSave.self) ?? RoomSave(code: randomCode)
        let server = try RoomServer(
            port: port,
            onConnect: { [weak self] id, addr in
                Task { @MainActor in self?.roomHost?.connect(id: id, address: addr) }
            },
            onMessage: { [weak self] id, data in
                Task { @MainActor in await self?.roomHost?.message(id: id, raw: data) }
            },
            onDisconnect: { [weak self] id in
                Task { @MainActor in self?.roomHost?.disconnect(id: id) }
            }
        )
        services.store.setSetting(key, save)
        self.roomServer = server
        self.roomSave = save
        let host = RoomHost(options: RoomHostOptions(
            save: save,
            saveChanged: { [weak self] updated in
                self?.roomSave = updated
                self?.services.store.setSetting(key, updated)
            },
            send: { [weak server] id, data in server?.send(clientId: id, data: data) },
            kick: { [weak server] id in server?.kick(clientId: id) },
            title: { [weak self] in self?.game.title ?? "" },
            system: game.system,
            check: { [weak self] in self?.defaultCheck },
            baseSeats: { [weak self] in self?.game.seats ?? [] },
            seats: { [weak self] in self?.session.state.seats ?? [] },
            log: { [weak self] in self?.session.log ?? [] },
            busy: { [weak self] in self?.busy ?? false },
            ready: { [weak self] in self?.readySeats ?? [] },
            onReady: { [weak self] seatId, ready in try await self?.setReady(seatId: seatId, ready: ready) },
            approve: { [weak self] id, name, address in
                guard let self else { return false }
                return await withCheckedContinuation { cont in
                    var done = false
                    let req = JoinRequest(id: id, name: name, address: address) { [weak self] ok in
                        guard !done else { return }
                        done = true
                        self?.joins.removeAll { $0.id == id }
                        self?.roomRevision += 1
                        self?.bump(logChanged: false)
                        cont.resume(returning: ok)
                    }
                    self.joins.append(req)
                    self.roomRevision += 1
                    self.bump(logChanged: false)
                }
            },
            assign: { [weak self] seatId, name, character in
                guard let self else { return }
                let seats = self.session.state.seats
                if let ch = character, ch.system != self.game.system {
                    throw CocError("这一局用的是\(RpgSystem.label(self.game.system))，请换一张对应的角色卡")
                }
                if let ch = character, seats.contains(where: { $0.id != seatId && $0.character?.name == ch.name }) {
                    throw CocError("已经有名叫“\(ch.name)”的角色了，请换一张卡或改名")
                }
                guard let seat = seats.first(where: { $0.id == seatId }) else {
                    throw CocError("找不到这个座位")
                }
                var updated = seat
                updated.name = name
                if let character { updated.character = character }
                try await self.session.setSeat(updated)
            },
            act: { [weak self] seatId, msg in
                try await self?.guestAct(seatId: seatId, msg: msg)
            },
            changed: { [weak self] in
                guard let self else { return }
                let stale = self.joins.filter { self.roomHost?.isConnected($0.id) != true }
                for r in stale { r.reply(false) }
                let validIds = Set(self.readyTargets)
                let pruned = self.readySet.filter { validIds.contains($0) }
                if pruned.count != self.readySet.count {
                    self.readySet = pruned
                    self.roomHost?.readyChanged(pruned)
                }
                self.roomRevision += 1
                self.bump(logChanged: false)
            },
            desk: { [weak self] in
                guard let self else { return [] }
                var out: [HostMsg] = []
                if let t = self.timer, t.left > 0 { out.append(.timer(title: t.title, seconds: t.left)) }
                if let b = self.ballots { out.append(.ballots(b)) }
                return out
            }
        ))
        self.roomHost = host
        let beacon = RoomBeacon(
            port: discoveryPort,
            extraTargets: beaconTargets,
            initial: BeaconInfo(title: game.title, system: game.system, port: server.port, seated: host.seatedCount, open: host.openSeats().count)
        )
        beacon.start()
        self.roomBeacon = beacon
        roomRevision += 1
        bump(logChanged: false)
    }

    public func item(seatId: String, _ m: ItemMsg) async throws {
        try await session.act(name: "move_item", args: m.toArgs(seatId: seatId), by: seatId)
    }

    public func stepToken(seatId: String, to: String) async throws {
        try await session.act(name: "step_token", args: ["character": .string(seatId), "to": .string(to)], by: seatId)
    }

    public func point(at: String) throws {
        let name = isKp ? "KP" : session.state.seats.first { mine.contains($0.id) }?.displayName
        try show(name ?? title, at)
    }

    private func show(_ name: String, _ at: String) throws {
        pointed = MapPoint(id: (pointed?.id ?? 0) + 1, name: name, cell: try Cell.parse(at))
        roomHost?.point(name: name, at: at)
    }

    /// 让模型把地图图片整理成格子，结果由用户核对后再保存。
    /// - Parameter picture: 已经叠好坐标网格的图片
    /// - Returns: 草稿，以及跳过了哪些写错的内容
    public func readMap(picture: String, width: Int, height: Int) async throws -> (BattleMap, [String]) {
        defer { flushUsage() }
        do {
            let res = try await services.chatTracked(
                .vision, request: Prompts.readMap(picture: picture, width: width, height: height), game: game,
                onText: { _ in }, onThinking: {}, onFallback: { _, _, _ in },
                onUsed: { profile, tokens in
                    if let tokens, !tokens.isEmpty { self.pendingUsage.append((TurnRole.vision.rawValue, profile, tokens)) }
                }
            )
            return try Prompts.parseMap(res.text, width: width, height: height)
        } catch let e as LlmError where e.kind == .request {
            throw CocError("\(e.message)\n如果这个模型不支持图片，请在“本局设置”里另选一个读图模型，或手动画墙和标注。")
        }
    }

    private func guestAct(seatId: String, msg: GuestMsg) async throws {
        switch msg {
        case .item(let m):
            var next = m
            if var d = m.detail {
                guard let cur = session.state.status[seatId]?.held.first(where: { $0.id == m.item }) else { throw CocError("这件物品已经不在背包里了") }
                d.name = cur.name
                d.count = cur.count
                next.detail = d
            }
            try await item(seatId: seatId, next)
        case .token(let to):
            try await stepToken(seatId: seatId, to: to)
        case .wall(let m):
            try await wall(seatId: seatId, m)
        case .safety(let kind):
            // 座位编号到此为止，不再往下传
            try await safety(kind)
        case .ballot(let voteId, let option):
            try await cast(seatId: seatId, voteId: voteId, option: option)
        case .point(let at):
            try show(session.state.seat(seatId)?.displayName ?? "", at)
        case .say(let ch, let text, let secret):
            try await say(seatId: seatId, channel: ch, text: text, secret: secret)
        case .check(let skill, let extra):
            try await check(seatId: seatId, skill: skill, extra: extra)
        case .roll(let expr):
            try await roll(expr: expr)
        case .advance:
            if aiKp { try await advance() }
            else { throw CocError("由 KP 决定何时推进") }
        case .push(let checkId, let how):
            let ok = session.state.events.contains { e in
                if case .check(let c) = e.kind {
                    if case .kp = e.vis { return false }
                    return c.checkId == checkId && c.seatId == seatId
                }
                return false
            }
            if !ok { throw CocError("只能对自己的检定孤注一掷") }
            try await push(checkId: checkId, how: how)
        default:
            break
        }
    }

    public func closeRoom() {
        roomBeacon?.stop()
        roomBeacon = nil
        let srv = roomServer
        roomServer = nil
        roomHost = nil
        roomSave = nil
        let pendingJoins = joins
        joins.removeAll()
        for j in pendingJoins { j.reply(false) }
        srv?.close()
        roomRevision += 1
        bump(logChanged: false)
    }

    // MARK: - 手动修正 / 撤回编辑 / 回顾 / 战役 / 手书
    public func manualPatch(seatId: String, patch: StatusPatch, note: String) async throws {
        try await session.emitManualPatch(seatId: seatId, patch: patch, note: note)
    }

    public func retractLastMessage(by seatId: String) async throws -> String? {
        if busy { throw CocError("上一轮还在进行中") }
        guard let target = session.state.events.reversed().first(where: { e in
            if case .message = e.kind { return e.by == seatId }
            return false
        }), case .message(let m) = target.kind else { return nil }
        try await session.retractFrom(seq: target.seq)
        return m.text
    }

    public func generateRecap(forceRefresh: Bool = false) async throws -> String {
        let viewer = isKp ? Seat.kp : (mine.first ?? "viewer")
        let key = "recap:\(game.id):\(viewer)"
        let lastSeq = view.state.lastSeq
        if !forceRefresh, let cached = services.store.setting(key, as: RecapCache.self),
           cached.lastSeq == lastSeq, !cached.text.isEmpty {
            return cached.text
        }
        if services.store.profiles().isEmpty {
            return Prompts.localRecap(seats: session.state.seats, log: session.log, viewer: viewer)
        }
        let p = try services.profileFor(.summary, game: game)
        let req = Prompts.recap(seats: session.state.seats, log: session.log, viewer: viewer, limits: Limits(context: p.contextTokens, output: min(p.maxTokens, p.contextTokens / 3)), system: game.system)
        let res = try await services.chat(.summary, request: req, game: game)
        let text = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return Prompts.localRecap(seats: session.state.seats, log: session.log, viewer: viewer) }
        services.store.setSetting(key, RecapCache(lastSeq: lastSeq, text: text, createdAt: Store.nowMs()))
        return text
    }

    /// 正在想“行动灵感”，不占用整桌，期间可以照常发言。
    public var pondering: Bool { ponderTask != nil }

    /// 该座位当前可用的行动灵感。局面有新变化后自动作废。
    public func ideasFor(_ seatId: String) -> [String] {
        guard let x = ideasNow, x.seatId == seatId, x.lastSeq == session.state.lastSeq else { return [] }
        return x.items
    }

    public func clearIdeas() {
        ideasNow = nil
        bump(logChanged: false)
    }

    /// 给真人玩家想几条可选的行动。只存在内存里，不写进记录，也不发给别人。
    public func ponder(seatId: String) async throws {
        if busy || pondering { throw CocError("请等这一轮结束再试") }
        let state = session.state
        guard seatId != Seat.kp, mine.contains(seatId), state.seat(seatId)?.character != nil else {
            throw CocError("只能为本机操作的角色想点子")
        }
        let p = try services.profileFor(.player, game: game)
        let seq = state.lastSeq
        let limits = Limits(context: p.contextTokens, output: min(p.maxTokens, p.contextTokens / 3))
        let req = Prompts.ideas(seats: state.seats, log: session.log, seatId: seatId, limits: limits, system: game.system, shared: mine.count > 1, avoid: ideasFor(seatId), safety: game.limits)
        let task = Task { @MainActor () throws -> String in
            var used: [(LlmProfile, TokenUsage)] = []
            let res = try await self.services.chatTracked(
                .player, request: req, game: self.game, onText: { _ in }, onThinking: {},
                onFallback: { _, _, _ in },
                onUsed: { profile, tokens in
                    if let tokens, !tokens.isEmpty { used.append((profile, tokens)) }
                }
            )
            for (profile, tokens) in used { self.pendingUsage.append((TurnRole.player.rawValue, profile, tokens)) }
            return res.text
        }
        ponderTask = task
        bump(logChanged: false)
        defer {
            ponderTask = nil
            flushUsage()
            bump(logChanged: false)
        }
        let text: String
        do {
            text = try await task.value
        } catch {
            // 用户点了取消或离开了这一局
            if task.isCancelled { return }
            throw error
        }
        // 想的时候局面已经变了，这一批就不再适用
        if task.isCancelled || session.state.lastSeq != seq { return }
        let items = Prompts.parseIdeas(text)
        if items.isEmpty { throw CocError("模型没有给出可用的建议，可以再试一次") }
        ideasNow = (seatId, seq, items)
    }

    public func stopPondering() { ponderTask?.cancel() }

    public func extractCampaignFacts(existing: Campaign?) async throws -> CampaignDraft {
        let vis = view.state
        if services.store.profiles().isEmpty {
            let clues = vis.clueList.map { "\($0.title)：\($0.text)" }
            let places = WorldDirectory.build(visibleState: vis).filter { $0.kind == "place" }.map(\.name)
            let facts = places.isEmpty ? [] : ["曾到访：\(places.joined(separator: "、"))"]
            func dedup(_ xs: [String]) -> [String] {
                var seen = Set<String>(); return xs.filter { seen.insert($0).inserted }
            }
            return CampaignDraft(
                facts: dedup((existing?.facts ?? []) + facts),
                relations: existing?.relations ?? [],
                openClues: dedup((existing?.openClues ?? []) + clues)
            )
        }
        let res = try await services.chat(.summary, request: Prompts.campaignFacts(visibleState: vis, existing: existing, system: game.system), game: game)
        return Campaign.parseDraft(res.text)
    }

    public func sendHandout(title: String, caption: String, imageData: Data, mime: String, vis: Visibility = .public) async throws {
        guard !imageData.isEmpty else { throw CocError("图片为空") }
        let safeMime = mime.lowercased().hasPrefix("image/") ? mime.lowercased() : "image/jpeg"
        let dataUrl = "data:\(safeMime);base64,\(imageData.base64EncodedString())"
        if dataUrl.count > 1_600_000 {
            throw CocError("图片太大，请压缩或换一张更小的图片（建议 1 MB 以内）")
        }
        try await session.sendHandout(title: title, caption: caption, image: dataUrl, vis: vis)
    }

    public func branch(upToSeq: Int, title: String? = nil) throws -> Game {
        let sourceLog = services.store.log(game.id).filter { $0.seq <= upToSeq }
        let newTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "\(game.title)（分支）"
        var copy = game
        copy.id = CocChars.newId()
        copy.title = String(newTitle.prefix(60))
        copy.createdAt = Store.nowMs()
        copy.updatedAt = copy.createdAt
        try services.store.save(copy)
        try services.store.addRaw(copy.id, sourceLog)
        return copy
    }

    // MARK: - 主动检定 / 掷骰 / 孤注一掷
    public func check(seatId: String, skill: String, extra: CheckExtra?) async throws {
        let coc = system == .coc7
        var args: [String: JsonValue] = [
            coc ? "investigator" : "character": .string(seatId),
            coc ? "skill" : "name": .string(skill),
            "reason": .string("主动检定"),
        ]
        if !coc, let extra {
            if extra.advantage != 0 { args["advantage"] = .number(Double(extra.advantage)) }
            if extra.luck > 0 { args["luck"] = .number(Double(extra.luck)) }
            if let d = extra.dice, !d.isEmpty {
                args["dice"] = .string(d)
                args["compare"] = .string(extra.low ? "at_most" : "at_least")
            }
        }
        try await session.act(name: "request_check", args: args)
    }

    public func roll(expr: String) async throws {
        try await session.act(name: "roll_dice", args: ["expr": .string(expr), "label": .string("自由掷骰")])
    }

    public func push(checkId: String, how: String) async throws {
        try await session.push(checkId: checkId, how: how)
        if autoRun { try await runTurnLoop() }
    }

    public func close() {
        stop()
        stopPondering()
        closeRoom()
    }
}

/// 加入别人的局域网房间。
@MainActor
public final class GuestTable: ObservableObject, GameTable {
    @Published public private(set) var version: Int = 0
    @Published public var noticeText: String?
    @Published public private(set) var pointed: MapPoint?

    public let guest: RoomGuest
    private let services: Services
    private let roomKey: String
    private var cachedView: TableView?
    private var lastLogCount = -1
    private var lastSeats: [Seat] = []
    private var own: [String: Int] = [:]
    @Published public private(set) var timer: Countdown?

    public init(services: Services, info: JoinInfo, retryMs: Int = 1000) {
        self.services = services
        self.roomKey = "\(info.host):\(info.port)/\(info.code)"
        self.guest = RoomGuest(info: info, retryMs: retryMs)
        self.guest.onFailed = { [weak self] msg in self?.noticeText = msg }
        self.guest.onToken = { [weak self] tok in
            var saved = info
            saved.token = tok
            self?.services.store.setSetting("lastRoom", saved)
        }
        self.guest.onChanged = { [weak self] in self?.refresh() }
        self.guest.onPoint = { [weak self] name, at in
            guard let self, let cell = try? Cell.parse(at) else { return }
            self.pointed = MapPoint(id: (self.pointed?.id ?? 0) + 1, name: name, cell: cell)
        }
        self.guest.onTimer = { [weak self] title, seconds in
            self?.timer = seconds > 0 ? Countdown(title: title, seconds: seconds) : nil
        }
    }

    private func refresh() {
        let logChanged = guest.log.count != lastLogCount || guest.seats != lastSeats
        lastLogCount = guest.log.count
        lastSeats = guest.seats
        if logChanged { cachedView = nil }
        version += 1
    }

    public var draft: Draft? { guest.draft }
    public var progress: TurnProgress? { nil }
    public var lastError: TurnError? { nil }
    public var gates: [GateInfo] { guest.gates }
    public var title: String { guest.title }
    public var system: RuleSystem { guest.system }
    public var defaultCheck: CheckExtra? { guest.check }
    public var isSpectator: Bool { guest.seatId == Seat.spectator }
    public var mine: [String] { isSpectator ? [] : [guest.seatId] }
    public var readySeats: [String] { guest.ready }
    public var readyTargets: [String] { view.state.investigators.filter { $0.control != .ai }.map(\.id) }
    public var busy: Bool { guest.busy }
    public var offline: Bool { guest.status == .offline }

    public var view: TableView {
        if let cachedView { return cachedView }
        let v = TableView(log: guest.log, state: GameLog.replay(base: guest.seats, log: guest.log))
        cachedView = v
        return v
    }

    public var unsent: Unsent? {
        get { services.store.setting("unsent:guest", as: Unsent.self).flatMap { $0.room == roomKey ? $0 : nil } }
        set {
            guard var v = newValue else {
                services.store.setSetting("unsent:guest", nil as Unsent?)
                return
            }
            v.room = roomKey
            services.store.setSetting("unsent:guest", v)
        }
    }

    public var notes: String {
        get { services.store.setting("notes:guest:\(roomKey)", as: String.self) ?? "" }
        set { services.store.setSetting("notes:guest:\(roomKey)", newValue.isEmpty ? nil : newValue) }
    }

    public var worldNotes: WorldNotes {
        get { services.store.setting("world:guest:\(roomKey)", as: WorldNotes.self) ?? WorldNotes() }
        set {
            services.store.setSetting("world:guest:\(roomKey)", (newValue.npcs.isEmpty && newValue.places.isEmpty) ? nil : newValue)
            version += 1
        }
    }

    public func pinnedSkills(characterId: String) -> [String] {
        services.store.setting("pins:\(characterId)", as: [String].self) ?? []
    }

    public func togglePin(characterId: String, skill: String) {
        var list = pinnedSkills(characterId: characterId)
        if let idx = list.firstIndex(of: skill) { list.remove(at: idx) }
        else { if list.count >= 8 { list.removeFirst() }; list.append(skill) }
        services.store.setSetting("pins:\(characterId)", list.isEmpty ? nil : list)
        version += 1
    }

    public func setReady(seatId: String, ready: Bool) async throws { try guest.setReady(ready) }
    public func say(seatId: String, channel: Channel, text: String, secret: Bool) async throws { try guest.act(.say(channel: channel, text: text, secret: secret)) }
    public func check(seatId: String, skill: String, extra: CheckExtra?) async throws { try guest.act(.check(skill: skill, extra: extra)) }
    public func roll(expr: String) async throws { try guest.act(.roll(expr: expr)) }
    public func push(checkId: String, how: String) async throws { try guest.act(.push(checkId: checkId, how: how)) }
    public func advance() async throws { try guest.act(.advance) }
    public func item(seatId: String, _ m: ItemMsg) async throws { try guest.act(.item(m)) }
    public func stepToken(seatId: String, to: String) async throws { try guest.act(.token(to: to)) }
    public func point(at: String) throws { try guest.act(.point(at: at)) }
    public func wall(seatId: String, _ m: WallMsg) async throws { try guest.act(.wall(m)) }
    public func safety(_ kind: SafetyKind) async throws { try guest.act(.safety(kind)) }
    public func cast(seatId: String, voteId: String, option: Int) async throws {
        try guest.act(.ballot(voteId: voteId, option: option))
        own["\(voteId)|\(seatId)"] = option
        version += 1
    }
    public func castBy(voteId: String, seatId: String) -> Int? { own["\(voteId)|\(seatId)"] }
    public var ballots: Ballots? { guest.ballots.flatMap { $0.voteId == view.state.vote?.voteId ? $0 : nil } }
    public func answer(gateId: String, ok: Bool) { try? guest.answer(id: gateId, ok: ok) }
    public func close() { guest.close() }
}
