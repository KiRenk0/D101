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
    /// 朗读主持人和 AI 角色的话
    public var read: Bool
    /// 语速，-5 到 5
    public var readRate: Int
    /// 朗读和环境声的音量，0 到 100
    public var readVolume: Int
    public var soundVolume: Int
    /// 系统语音的编号；空表示自动选中文语音。各平台写法不同，找不到时自动选
    public var readVoice: String
    /// 减弱动效：掷骰直接显示结果
    public var calm: Bool

    public init(
        theme: ThemeName = .archive, mode: ThemeMode = .auto, scale: Double = 1.0,
        manualRoll: Bool = true, autoMates: Bool = true, models: [String: String] = [:],
        uiFont: String = "", textFont: String = "", autoUpdate: Bool = true,
        read: Bool = false, readRate: Int = 0, readVolume: Int = 80, soundVolume: Int = 40, readVoice: String = "", calm: Bool = false
    ) {
        self.theme = theme; self.mode = mode; self.scale = scale; self.manualRoll = manualRoll
        self.autoMates = autoMates; self.models = models; self.uiFont = uiFont
        self.textFont = textFont; self.autoUpdate = autoUpdate
        self.read = read; self.readRate = readRate; self.readVolume = readVolume
        self.soundVolume = soundVolume; self.readVoice = readVoice; self.calm = calm
    }

    enum CodingKeys: String, CodingKey {
        case theme, mode, scale, manualRoll, autoMates, models, uiFont, textFont, autoUpdate
        case read, readRate, readVolume, soundVolume, readVoice, calm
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
        read = try c.decodeIfPresent(Bool.self, forKey: .read) ?? false
        readRate = try c.decodeIfPresent(Int.self, forKey: .readRate) ?? 0
        readVolume = try c.decodeIfPresent(Int.self, forKey: .readVolume) ?? 80
        soundVolume = try c.decodeIfPresent(Int.self, forKey: .soundVolume) ?? 40
        readVoice = try c.decodeIfPresent(String.self, forKey: .readVoice) ?? ""
        calm = try c.decodeIfPresent(Bool.self, forKey: .calm) ?? false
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
    /// 只说给这些座位听
    public var whisper: [String]?
    /// 纸条选择时各座位的角色，防止座位换卡之后误发。
    public var whisperCards: [String: String]?

    public init(text: String, seat: String = "", mode: Channel? = nil, to: String = "public", npc: String = "", secret: Bool = false, room: String? = nil, whisper: [String]? = nil) {
        self.text = text; self.seat = seat; self.mode = mode; self.to = to
        self.npc = npc; self.secret = secret; self.room = room; self.whisper = whisper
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
    /// 各座位的表态：说完了、让过、还要补充
    var stances: [String: Stance] { get }
    /// 谁喊了“等等”；没有时为空
    var holder: String? { get }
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
    /// 表态；stance 为空表示收回
    func setStance(seatId: String, stance: Stance?) async throws
    /// 喊“等等”，或者收回后继续
    func hold(seatId: String, on: Bool) async throws
    /// 请主持人问问某人。不显示是谁提的
    func invite(seatId: String) async throws
    /// 回答主持人的裁定；helper 是想请谁帮忙，座位编号
    func answerRuling(seatId: String, rulingId: String, choice: RulingChoice, helper: String?) async throws
    /// 本机可以请求行动灵感
    var canPonder: Bool { get }
    /// 正在为本机的座位想，不占用整桌
    var pondering: Bool { get }
    /// 该座位当前可用的行动灵感。局面有新变化后自动作废
    func ideasFor(_ seatId: String) -> [String]
    func ponder(seatId: String) async throws
    func stopPondering()
    func clearIdeas()
    /// to 不为空时只说给这些座位听
    func say(seatId: String, channel: Channel, text: String, secret: Bool, to: [String]?) async throws
    /// 把只有自己这边知道的一条内容告诉大家
    func share(seatId: String, eventId: String) async throws
    /// 核对共同回忆，含义同 remember 动作
    func memory(seatId: String, _ m: MemoryMsg) async throws
    /// 在据点存取自己的物品
    func baseItem(seatId: String, _ m: BaseMsg) async throws
    /// 休整时找一名 AI 同伴聊天，不推进剧情
    func talk(seatId: String, mateId: String, text: String) async throws
    /// 谁都可以看的内容，给摊在桌上的公共屏幕用
    func publicView() -> TableView
    func check(seatId: String, skill: String, extra: CheckExtra?) async throws
    /// seatId 为谁掷的；空表示由本机第一个座位掷
    func roll(expr: String, seatId: String?) async throws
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
    /// 几个人共用这台设备，私密内容要由本人点开
    public var shared: Bool { !isKp && mine.count > 1 }
    public func say(seatId: String, channel: Channel, text: String, secret: Bool) async throws {
        try await say(seatId: seatId, channel: channel, text: text, secret: secret, to: nil)
    }
    public func roll(expr: String) async throws { try await roll(expr: expr, seatId: nil) }
    /// “上次讲到”按谁的视角。共用屏幕时只回顾大家都知道的。
    public var recapViewer: String {
        if isKp { return Seat.kp }
        return mine.count == 1 ? mine[0] : Seat.spectator
    }
    /// 不用再等的座位：说完了或让过
    public var readySeats: [String] { stances.filter { $0.value != .more }.map(\.key).sorted() }
    public func setReady(seatId: String, ready: Bool) async throws { try await setStance(seatId: seatId, stance: ready ? .done : nil) }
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
    private var viewDirty = true
    private var cachedViewSeq = -1
    private var cachedViewMine: [String] = []
    private var cachedViewFog = MapFogTracker()
    private var cachedPublicView: TableView?
    private var publicDirty = true
    private var cachedPublicSeq = -1
    private var cachedPublicFog = MapFogTracker()
    private var waiting: [(GateInfo, CheckedContinuation<Bool, Never>)] = []
    private var limits: [TurnRole: Limits] = [:]
    private var working = false
    private var retryAction: (() async throws -> Void)?
    private var lastModel: String?
    /// 每个座位各想各的，互不影响
    private var ponders: [String: Task<String, Error>] = [:]
    private var ideas: [String: (lastSeq: Int, items: [String])] = [:]
    /// 每名加入者这次开桌已经请求了几次
    private var asked: [String: Int] = [:]
    private var pendingUsage: [(String, LlmProfile, TokenUsage)] = []
    public private(set) var stances: [String: Stance] = [:]
    public private(set) var holder: String?
    private var invited = Set<String>()
    /// 正在推进剧情，可以被“等等”打断。助理答话等不算
    private var advancing = false
    /// 这一轮因“等等”而停下，还没接着讲
    private var cut = false
    /// 停稳后要做什么：回应刚插进来的话，或接着讲
    private var said: Channel?
    private var goOn = false
    /// 已经结算、还没来得及告诉主持人的事
    private var carry = ""
    /// 正在先结算的事，如照做后的掷骰
    private var settling: Task<String, Error>?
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
                guard let self else { return }
                self.draft = self.canShow(d) ? d : nil
                self.roomHost?.draftChanged(d)
                self.bump(logChanged: false)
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
            safety: game.limits,
            pace: game.pace,
            campaign: campaign,
            story: game.story
        ))
    }

    public static func open(services: Services, gameId: String) throws -> HostTable {
        guard let game = services.store.game(gameId) else { throw CocError("找不到这个存档") }
        let mod = game.moduleId.flatMap { services.store.book($0) }
        let books = game.bookIds.compactMap { services.store.book($0) }
        let camp = game.campaignId.flatMap { services.store.campaign($0) }
        var log = services.store.log(gameId)
        // 真人主持没有 AI 开场回合，需要在第一次操作前就接上战役。
        let humanKp = game.seats.first { $0.id == Seat.kp }?.control == .local
        if let camp, !log.isEmpty || humanKp {
            var state = GameLog.replay(base: game.seats, log: log)
            if let story = game.story { state.story = story }
            let missing = Memories.recall(state, camp) + Ledger.recall(state, camp)
            if !missing.isEmpty {
                // 这里不经过 Session，可见范围要自己收窄
                let scoped = missing.map { Party.scoped(state, $0, by: Seat.kp) }
                log += try services.store.append(gameId, items: scoped, by: Seat.kp)
            }
        }
        return HostTable(services: services, game: game, library: Library(module: mod, books: books, tables: (game.tableIds ?? []).compactMap { services.store.table($0) }), log: log, campaign: camp)
    }

    private func syncBeacon() {
        guard let beacon = roomBeacon, let host = roomHost, let server = roomServer else { return }
        beacon.update(BeaconInfo(title: game.title, system: game.system, port: server.port, seated: host.seatedCount, open: host.openSeats().count))
    }

    private func bump(logChanged: Bool) {
        if logChanged {
            viewDirty = true
            publicDirty = true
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
    /// 分头行动或私下说话时，本机看不到的草稿不显示；共用屏幕时只要有一人不该看就不显示。
    private func canShow(_ d: Draft?) -> Bool {
        guard let to = d?.to, !isKp else { return true }
        let here = mine
        return !here.isEmpty && here.allSatisfy { to.contains($0) }
    }

    private func inFocus(_ seatId: String) -> Bool { session.state.focusGroup?.seats.contains(seatId) ?? true }
    /// 这一轮要等的人；分头行动时只等镜头所在的那组
    public var readyTargets: [String] { present.filter { inFocus($0) } }
    /// 在座的真人玩家。掉线的不算，免得卡住整桌。
    private var present: [String] {
        session.state.investigators.filter { $0.control != .ai && ($0.control != .remote || roomOnline($0.id)) }.map(\.id)
    }
    public var busy: Bool { working || session.busy }
    public var offline: Bool { false }

    public var view: TableView {
        if !viewDirty, let cachedView { return cachedView }
        let v = makeView()
        cachedView = v
        viewDirty = false
        return v
    }

    private func makeView() -> TableView {
        let log = session.log
        let hereMine = mine
        if hereMine.contains(Seat.kp) {
            cachedViewMine = hereMine
            cachedViewSeq = log.last?.seq ?? 0
            return TableView(log: log, state: session.state)
        }
        let viewers = hereMine.isEmpty ? ["-"] : hereMine
        let viewer = hereMine.first ?? "viewer"
        let top = log.last?.seq ?? 0
        if let prev = cachedView, cachedViewMine == hereMine, cachedViewSeq >= 0, top >= cachedViewSeq, prev.state.firstId == log.first?.id {
            let start = GameLog.firstAfter(log, after: cachedViewSeq)
            var hasRetract = false
            var added: [GameEvent] = []
            if start < log.count {
                for i in start..<log.count {
                    let e = log[i]
                    if case .retract = e.kind { hasRetract = true; break }
                    if viewers.contains(where: { GameLog.isVisible(e, viewer: $0) }) {
                        var copy = e
                        if case .combat(var cb) = e.kind, let c = cb.combat {
                            cb.combat = c.publicFor(viewer)
                            copy.kind = .combat(cb)
                        }
                        added.append(copy)
                    }
                }
            }
            if !hasRetract {
                cachedViewFog.feed(log)
                let newMaps = cachedViewFog.after(cachedViewSeq)
                if !newMaps.isEmpty { added.append(contentsOf: newMaps) }
                if !added.isEmpty { added.sort { $0.seq < $1.seq } }
                let all = added.isEmpty ? prev.log : (prev.log + added)
                if let nextState = GameLog.advance(prev.state, added: added, lastSeq: all.last?.seq ?? 0, firstId: all.first?.id) {
                    cachedViewSeq = top
                    return TableView(log: all, state: nextState)
                }
            }
        }
        cachedViewFog = MapFogTracker()
        cachedViewFog.feed(log)
        var visible: [GameEvent] = []
        visible.reserveCapacity(log.count)
        for e in log where viewers.contains(where: { GameLog.isVisible(e, viewer: $0) }) {
            var copy = e
            if case .combat(var cb) = e.kind, let c = cb.combat {
                cb.combat = c.publicFor(viewer)
                copy.kind = .combat(cb)
            }
            visible.append(copy)
        }
        let maps = cachedViewFog.after(0)
        let all = maps.isEmpty ? visible : (visible + maps).sorted { $0.seq < $1.seq }
        cachedViewMine = hereMine
        cachedViewSeq = top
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

    private func clearStances() {
        if stances.isEmpty { return }
        stances.removeAll()
        roomHost?.readyChanged(stances)
    }

    /// 有人离开或掉线后，去掉他的表态和“等等”。
    private func pruneStances() {
        let valid = Set(readyTargets)
        let kept = stances.filter { valid.contains($0.key) }
        if kept.count != stances.count {
            stances = kept
            roomHost?.readyChanged(kept)
        }
        if let h = holder, !valid.contains(h) { setHolder(nil) }
    }

    public func setStance(seatId: String, stance: Stance?) async throws {
        if seatId == Seat.spectator || seatId == Seat.kp { throw CocError("不能为该座位切换准备状态") }
        if stances[seatId] != stance {
            stances[seatId] = stance
            roomHost?.readyChanged(stances)
            bump(logChanged: false)
        }
        if aiKp && !busy && !session.state.paused {
            let targets = readyTargets
            let ready = Set(readySeats)
            if targets.count >= 2 && targets.allSatisfy({ ready.contains($0) }) { try await run() }
        }
    }

    // MARK: - 插话

    private func setHolder(_ seatId: String?) {
        if holder == seatId { return }
        holder = seatId
        roomHost?.deskChanged(.held(seatId: seatId))
        bump(logChanged: false)
    }

    private func nameOf(_ seatId: String) -> String { session.state.seat(seatId)?.displayName ?? "" }

    /// AI 主持时在下一个还没结算的动作前停下；真人主持时只是举手示意。
    public func hold(seatId: String, on: Bool) async throws {
        if on {
            if !readyTargets.contains(seatId) { throw CocError("只有在座的真人玩家可以插话") }
            if let other = holder, other != seatId { throw CocError("\(nameOf(other))已经喊了“等等”，先听完再说") }
            setHolder(seatId)
            if aiKp && advancing { session.hold() }
            return
        }
        // KP 可以替人收回，免得有人离开后卡住
        guard let current = holder, current == seatId || seatId == Seat.kp else { return }
        setHolder(nil)
        if advancing {
            goOn = true
        } else if cut && aiKp && !busy && !session.state.paused {
            try await run(note: Self.goOnNote)
        }
    }

    public func invite(seatId: String) async throws {
        if !readyTargets.contains(seatId) { throw CocError("只能请主持人问在座的真人玩家") }
        invited.insert(seatId)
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
        aiKp && !busy && !session.state.paused && session.state.investigators.filter { $0.control != .ai && inFocus($0.id) }.count == 1
    }

    /// 目前能行动的 AI 调查员；分头行动时只算镜头所在的那组
    public var mates: [Seat] { allMates.filter { inFocus($0.id) } }
    private var allMates: [Seat] {
        let st = session.state
        return st.investigators.filter { seat in
            guard seat.control == .ai, let s = st.status[seat.id] else { return false }
            return s.life == .ok && s.sanity != .permanent
        }
    }

    /// 只请这一位行动，主持人等玩家说话再继续。
    public func mateTurn(seatId: String) async throws {
        try await work { [self] in try await self.session.playerTurn(seatId: seatId) }
    }

    public func currentCombatAiMate(_ s: GameState) -> Seat? {
        guard let c = s.combat, !c.order.isEmpty else { return nil }
        let idx = max(0, min(c.order.count - 1, c.turn))
        guard let sid = c.order[idx].seatId else { return nil }
        return mates.first(where: { $0.id == sid })
    }

    /// - Parameters:
    ///   - aside: 不推进剧情的事，暂停时也可以用
    ///   - keepReady: 不算新的一轮，保留各人的表态
    ///   - retry: 出错后点“重试”时做什么；空表示原样再做一遍
    private func work(aside: Bool = false, keepReady: Bool = false, retry: (() async throws -> Void)? = nil, _ body: @escaping () async throws -> Void) async throws {
        if busy { throw CocError("上一轮还在进行中") }
        if session.state.paused && !aside { throw CocError("现在是暂停状态，点“继续”后再往下玩") }
        if !keepReady { clearStances() }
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
        let again: () async throws -> Void
        if let retry {
            again = retry
        } else {
            again = { [weak self] in try await self?.work(aside: aside, keepReady: keepReady, body) }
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
                retryAction = again
            }
            throw e
        } catch let e as CocError {
            lastError = TurnError(message: e.message, model: lastModel)
            retryAction = again
            throw e
        }
    }

    private static let goOnNote = "刚才停了一下，现在从停下的地方接着讲。不要重复已经写过的内容，已经掷出的骰子照旧算数。"
    private var stopped: Bool { holder != nil || session.held }

    /// 全部发言者，按先后排列
    private func speakers(_ events: [GameEvent]) -> [String] {
        events.compactMap { e -> String? in
            if case .message = e.kind { return e.by }
            return nil
        }
    }

    /// 这一轮要提醒主持人的事：谁让过、该给谁机会。
    private func reminders() -> String {
        let players = readyTargets
        let passed = players.filter { stances[$0] == .pass }
        let quiet = players.count > 1 ? Banter.quiet(speakers(session.state.events), players: players) : []
        let ask = players.filter { !passed.contains($0) && (invited.contains($0) || quiet.contains($0)) }
        func names(_ ids: [String]) -> String { ids.map { nameOf($0) }.joined(separator: "、") }
        var out: [String] = []
        if let here = session.state.focusGroup, Party.stayed(session.state.events) >= 3, present.contains(where: { !here.seats.contains($0) }) {
            out.append("镜头在这一组停得有点久了，把眼前这一小段收住，然后用 split_party focus 切到另一组。")
        }
        if !passed.isEmpty { out.append("\(names(passed))这轮选择让过，不必追问，也不要替角色做决定。") }
        if !ask.isEmpty { out.append("找机会自然地让\(names(ask))参与进来，例如让某个人物看向或问到对应的角色。不要催促，也不要提到有人这样要求。") }
        return out.joined(separator: "\n")
    }

    /// AI KP 推进。有人喊“等等”时中途停下，插话的人说完后接着讲。
    /// - Parameter before: 先结算的事，结果附在给主持人的提醒里。出错重试时不会再做一遍
    private func run(ooc: Bool = false, note: String = "", onlyCalled: Bool = false, before: (() async throws -> String)? = nil) async throws {
        let told = ooc ? "" : [carry, note, reminders()].filter { !$0.isEmpty }.joined(separator: "\n")
        if !busy && !session.state.paused {
            invited.removeAll()
            cut = false
            said = nil
            goOn = false
            setHolder(nil)
        }
        try await go(Plan(ooc: ooc, note: told, onlyCalled: onlyCalled, before: before))
    }

    /// 一轮要做的事。重试时沿用同一份，已经结算过的不会再做。
    @MainActor
    private final class Plan {
        let ooc: Bool
        var note: String
        let onlyCalled: Bool
        var before: (() async throws -> String)?

        init(ooc: Bool, note: String, onlyCalled: Bool, before: (() async throws -> String)?) {
            self.ooc = ooc; self.note = note; self.onlyCalled = onlyCalled; self.before = before
        }
    }

    /// 重试也走这里，期间喊“等等”一样能接续。
    private func go(_ plan: Plan) async throws {
        try await work(retry: { [weak self] in try await self?.go(plan) }) { [self] in try await self.once(plan) }
        if let channel = said {
            try await interjected(channel)
        } else if goOn && cut {
            try await run(note: Self.goOnNote)
        }
    }

    private func once(_ plan: Plan) async throws {
        advancing = true
        // 上一轮停下的标记要清掉，否则接着讲时会直接返回
        session.held = false
        defer {
            advancing = false
            cut = stopped
        }
        do {
            try await settle(plan)
            if !stopped { try await round(ooc: plan.ooc, note: plan.note, onlyCalled: plan.onlyCalled) }
        } catch {
            // 出错或停止时也补上回忆，但不盖过原来的错误
            if !session.log.isEmpty { try? await session.recall() }
            throw error
        }
        // 新开的局这时才有了第一条记录
        if !session.log.isEmpty { try await session.recall() }
    }

    /// 先结算的事，如照做后的掷骰。
    private func settle(_ plan: Plan) async throws {
        if let before = plan.before {
            // 单独一个任务，等掷骰时按停止或安全牌也停得下来
            let job = Task<String, Error> { try await before() }
            settling = job
            defer { settling = nil }
            let result: String
            do {
                result = try await job.value
            } catch is CancellationError {
                throw LlmError.aborted()
            }
            plan.note = [result, plan.note].filter { !$0.isEmpty }.joined(separator: "\n")
            // 做完就清掉，重试时不会再掷一次骰子
            plan.before = nil
        }
        // 这时被“等等”打断，结果要留到接着讲的时候说
        if !plan.ooc { carry = stopped ? plan.note : "" }
    }

    /// 插话的人说完了，主持人从插话处接着处理。
    private func interjected(_ channel: Channel) async throws {
        let name = holder.map { nameOf($0) } ?? "有人"
        try await run(ooc: channel == .ooc, note: "刚才讲到一半时，\(name)插话了。已经写下的叙述和掷出的骰子都算数；还没写出来的打算作废，先从插话的内容接着处理。", onlyCalled: true)
    }

    /// 不在战斗中时，该开口的 AI 队友。被点名的一定回应；否则按约定最多请几位，可以沉默。
    private func mingle(_ events: [GameEvent], lastKp: Int, spoke: Set<String>, onlyCalled: Bool) async throws {
        let free = mates.filter { !spoke.contains($0.id) }
        // 私下告诉主持人或别人的话，队友听不到
        let heard = events.compactMap { e -> String? in
            guard case .message(let m) = e.kind, e.seq > lastKp, e.by != Seat.kp, free.allSatisfy({ e.vis.canSee($0.id) }) else { return nil }
            return m.text
        }
        let called = Banter.called(free.map { (id: $0.id, name: $0.displayName) }, said: heard)
        for id in called {
            try await session.playerTurn(seatId: id)
            if stopped { return }
        }
        if !called.isEmpty || onlyCalled { return }
        let count: Int
        switch game.pace?.mates ?? .normal {
        case .quiet: count = 0
        case .normal: count = 1
        case .lively: count = 2
        }
        for id in Banter.waiting(free.map(\.id), speakers: speakers(events), count: count) {
            try await session.playerTurn(seatId: id, mayPass: true)
            if stopped { return }
        }
    }

    /// 一轮：非战斗时先请该开口的队友说话，再由 KP 回应；战斗中严格按行动顺序。
    private func round(ooc: Bool, note: String, onlyCalled: Bool) async throws {
        var acted = Set<String>()
        if !ooc && services.prefs.autoMates {
            let events = session.state.events
            let msgs = events.compactMap { e -> (Int, String)? in
                if case .message = e.kind { return (e.seq, e.by) }
                return nil
            }
            let lastKp = msgs.last(where: { $0.1 == Seat.kp })?.0 ?? 0
            let spoke = Set(msgs.filter { $0.0 > lastKp }.map(\.1))
            if session.state.combat == nil {
                if lastKp > 0 && !spoke.isEmpty {
                    try await mingle(events, lastKp: lastKp, spoke: spoke, onlyCalled: onlyCalled)
                }
            } else if let first = currentCombatAiMate(session.state), !spoke.contains(first.id) {
                acted.insert(first.id)
                try await session.playerTurn(seatId: first.id)
            }
        }
        if stopped { return }
        let hint = ooc ? "请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" : nil
        if try await session.kpTurn(hint: hint, note: note) {
            noticeText = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"
        }
        // KP 可能刚刚开战。开战前说过话的队友，轮到时仍要行动。
        if stopped || ooc || session.state.combat == nil { return }
        let limit = mates.count
        for _ in 0..<limit {
            guard services.prefs.autoMates, let next = currentCombatAiMate(session.state) else { break }
            if !acted.insert(next.id).inserted { break }
            try await session.playerTurn(seatId: next.id)
            if stopped { return }
            if try await session.kpTurn() {
                noticeText = "这段叙述因为长度上限被截断，可以在设置里调大“最大输出”"
            }
            if stopped { return }
        }
        if session.hitCombatStepLimit { noticeText = "本次战斗结算已到工具调用步数上限。已完成的操作已保存，可点“KP 继续”接着结算。" }
    }

    public func say(seatId: String, channel: Channel, text: String, secret: Bool, to: [String]?) async throws {
        lastError = nil
        retryAction = nil
        try await session.say(seatId: seatId, channel: channel, text: text, secret: secret, to: to)
        if let to, !to.isEmpty {
            // 纸条不推进剧情；收到的 AI 队友私下回一句
            let answering = allMates.filter { to.contains($0.id) }.prefix(2).map(\.id)
            if answering.isEmpty || busy || session.state.paused { return }
            try await work(keepReady: true) { [self] in
                for id in answering {
                    try await self.session.playerTurn(seatId: id, replyTo: [seatId] + to.filter { $0 != id && $0 != seatId })
                }
            }
            return
        }
        if holder == seatId {
            // 还在停下的过程中：等掷骰等收尾后再接着讲
            if advancing {
                said = channel
                return
            }
            if cut && aiKp && !busy && !session.state.paused {
                try await interjected(channel)
                return
            }
            setHolder(nil)
        }
        // 镜头不在自己这边时，说的话先记下，等切过来再回应
        if autoRun && inFocus(seatId) { try await run(ooc: channel == .ooc) }
    }

    public func advance() async throws {
        if aiKp {
            try await run()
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

    /// - Parameter discard: 不保留写到一半的文字
    public func stop(discard: Bool = false) {
        guard session.busy || settling != nil else { return }
        session.stop(discard: discard)
        settling?.cancel()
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
        next.pace = updated.pace == Pace() ? nil : updated.pace
        next.guestIdeas = updated.guestIdeas == Game.defaultGuestIdeas ? nil : updated.guestIdeas.map { max(0, min(999, $0)) }
        try services.store.save(next)
        let mod = next.moduleId.flatMap { services.store.book($0) }
        let books = next.bookIds.compactMap { services.store.book($0) }
        let camp = next.campaignId.flatMap { services.store.campaign($0) }
        game = next
        library = Library(module: mod, books: books, tables: (next.tableIds ?? []).compactMap { services.store.table($0) })
        campaign = camp
        session.updateConfig(library: library, house: next.house, campaignContext: camp?.toContext() ?? "", safety: next.limits, pace: next.pace, campaign: camp)
        for seat in session.state.seats where seat.control == .remote { sendIdeas(seat.id) }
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
        if control == .local { try await session.recall() }
    }

    /// 入座或换卡后，补上这名角色该记得的事。
    private func seatDown(_ seat: Seat) async throws {
        try await session.setSeat(seat)
        try await session.recall()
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
        try await seatDown(Seat(id: id, name: label, control: control, character: character))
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
        try await seatDown(Seat(id: old.id, name: label, control: control, character: character))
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
            stop(discard: kind != .pause)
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

    /// 能投票的人是全体在座的真人玩家，分头行动时也一样。AI 队友和旁观者不投。
    public var ballots: Ballots? {
        guard let v = session.state.vote else { return nil }
        return Ballots(voteId: v.voteId, count: votesOf == v.voteId ? votes.count : 0, total: present.count)
    }

    public func castBy(voteId: String, seatId: String) -> Int? { own["\(voteId)|\(seatId)"] }

    public func startVote(title: String, options: [String]) async throws {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var list: [String] = []
        for o in options.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !o.isEmpty && !list.contains(o) { list.append(o) }
        guard (1...80).contains(t.count) else { throw CocError("请写明要投票决定什么（1–80 字）") }
        guard (2...8).contains(list.count), list.allSatisfy({ $0.count <= 40 }) else { throw CocError("需要 2–8 个不同的选项，每个最多 40 字") }
        if session.state.vote != nil { throw CocError("上一次投票还没有结束") }
        if present.isEmpty { throw CocError("没有可以投票的真人玩家") }
        try await session.vote(VoteBody(voteId: CocChars.newId(), title: t, options: list))
        ballotsChanged()
    }

    public func cast(seatId: String, voteId: String, option: Int) async throws {
        guard let v = session.state.vote, v.voteId == voteId else { throw CocError("这次投票已经结束") }
        let voters = present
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
        let voters = present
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
            ready: { [weak self] in self?.stances ?? [:] },
            onReady: { [weak self] seatId, stance in try await self?.setStance(seatId: seatId, stance: stance) },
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
                try await self.seatDown(updated)
            },
            act: { [weak self] seatId, msg in
                try await self?.guestAct(seatId: seatId, msg: msg)
            },
            changed: { [weak self] in
                guard let self else { return }
                let stale = self.joins.filter { self.roomHost?.isConnected($0.id) != true }
                for r in stale { r.reply(false) }
                self.pruneStances()
                self.roomRevision += 1
                self.bump(logChanged: false)
            },
            desk: { [weak self] seatId in
                guard let self else { return [] }
                var out: [HostMsg] = [.ideas(self.ideasOf(seatId))]
                if let t = self.timer, t.left > 0 { out.append(.timer(title: t.title, seconds: t.left)) }
                if let b = self.ballots { out.append(.ballots(b)) }
                if let h = self.holder { out.append(.held(seatId: h)) }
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
        if session.state.split != nil { throw CocError("分头行动时不能在共用的地图上指位置") }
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
        case .hold(let on):
            try await hold(seatId: seatId, on: on)
        case .invite(let target):
            try await invite(seatId: target)
        case .ruling(let rulingId, let choice, let helper):
            try await answerRuling(seatId: seatId, rulingId: rulingId, choice: choice, helper: helper)
        case .ponder(let off):
            if off { ponders[seatId]?.cancel() } else { try await ponderFor(seatId) }
        case .point(let at):
            try show(session.state.seat(seatId)?.displayName ?? "", at)
        case .say(let ch, let text, let secret, let to):
            try await say(seatId: seatId, channel: ch, text: text, secret: secret, to: to)
        case .share(let eventId):
            try await share(seatId: seatId, eventId: eventId)
        case .memory(let m):
            try await memory(seatId: seatId, m)
        case .base(let m):
            try await baseItem(seatId: seatId, m)
        case .talk(let mateId, let text):
            try await talk(seatId: seatId, mateId: mateId, text: text)
        case .check(let skill, let extra):
            try await check(seatId: seatId, skill: skill, extra: extra)
        case .roll(let expr):
            try await roll(expr: expr, seatId: seatId)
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
        pruneStances()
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
        let viewer = recapViewer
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

    // MARK: - 行动灵感
    public var canPonder: Bool { true }
    public var pondering: Bool { mine.contains { ponders[$0] != nil } }

    public func ideasFor(_ seatId: String) -> [String] {
        guard let x = ideas[seatId], x.lastSeq == session.state.lastSeq else { return [] }
        return x.items
    }

    public func clearIdeas() {
        for id in mine { ideas[id] = nil }
        bump(logChanged: false)
    }

    private func ideasLeft(_ seatId: String) -> Int { max(0, (game.guestIdeas ?? Game.defaultGuestIdeas) - (asked[seatId] ?? 0)) }
    private func ideasOf(_ seatId: String) -> IdeasInfo {
        IdeasInfo(items: ideasFor(seatId), pondering: ponders[seatId] != nil, left: ideasLeft(seatId))
    }
    private func sendIdeas(_ seatId: String) { roomHost?.toSeat(seatId, .ideas(ideasOf(seatId))) }

    /// 替加入者想，用房主的接口，次数由房主限制。
    private func ponderFor(_ seatId: String) async throws {
        if ideasLeft(seatId) == 0 { throw CocError(game.guestIdeas == 0 ? "房主没有开放行动灵感" : "这次开桌的行动灵感次数用完了") }
        asked[seatId, default: 0] += 1
        defer { sendIdeas(seatId) }
        do {
            try await ponder(seatId: seatId)
        } catch {
            // 没有得到结果，不算次数
            asked[seatId, default: 0] -= 1
            throw error
        }
    }

    /// 给真人玩家想几条可选的行动。只存在内存里，不写进记录，也不发给别人。
    public func ponder(seatId: String) async throws {
        if busy || ponders[seatId] != nil { throw CocError("请等这一轮结束再试") }
        let state = session.state
        guard seatId != Seat.kp, let seat = state.seat(seatId), seat.character != nil, seat.control != .ai else {
            throw CocError("只能为真人玩家的角色想点子")
        }
        let p = try services.profileFor(.player, game: game)
        let seq = state.lastSeq
        let limits = Limits(context: p.contextTokens, output: min(p.maxTokens, p.contextTokens / 3))
        let req = Prompts.ideas(seats: state.seats, log: session.log, seatId: seatId, limits: limits, system: game.system, shared: seat.control == .local && mine.count > 1, avoid: ideasFor(seatId), safety: game.limits)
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
        ponders[seatId] = task
        bump(logChanged: false)
        // 加入者那边先显示“正在想”
        if seat.control == .remote { sendIdeas(seatId) }
        defer {
            ponders[seatId] = nil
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
        ideas[seatId] = (lastSeq: seq, items: items)
    }

    public func stopPondering() {
        for id in mine { ponders[id]?.cancel() }
    }

    public func answerRuling(seatId: String, rulingId: String, choice: RulingChoice, helper: String?) async throws {
        if busy { throw CocError("请等这一轮结束再决定") }
        var args: [String: JsonValue] = ["seat": .string(seatId), "ruling": .string(rulingId), "choice": .string(choice.rawValue)]
        if let helper { args["helper"] = .string(helper) }
        // 放弃后由玩家重新说要做什么；真人 KP 自己接着讲
        if !aiKp || choice == .drop {
            try await session.act(name: "answer_ruling", args: args, by: seatId)
            return
        }
        let given = args
        try await run(onlyCalled: true, before: { [self] in
            try await self.session.act(name: "answer_ruling", args: given, by: seatId)
        })
    }

    /// 写一份结局回访草稿，由玩家核对后再存进战役。
    public func writeEnding() async throws -> String {
        let p = try services.profileFor(.summary, game: game)
        // 结局会带给所有同伴，所以只用大家都看得到的，已经兑现的后果也不单独交给模型
        let limits = Limits(context: p.contextTokens, output: min(p.maxTokens, p.contextTokens / 3))
        let res = try await services.chat(.summary, request: Prompts.ending(publicView().state, limits: limits, system: game.system), game: game)
        return res.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func extractCampaignFacts(existing: Campaign?) async throws -> CampaignDraft {
        let vis = publicView().state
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
        let all = services.store.log(game.id)
        var ids: [String: String] = [:]
        for e in all where e.seq <= upToSeq { ids[e.id] = CocChars.newId() }
        let sourceLog = all.filter { $0.seq <= upToSeq }.map { e -> GameEvent in
            var next = e
            next.meta.id = ids[e.id] ?? CocChars.newId()
            // 回忆要指向新存档里的那一条
            if case .memory(var b) = e.kind, let from = b.memory.eventId, let to = ids[from] {
                b.memory.eventId = to
                next.kind = .memory(b)
            }
            return next
        }
        let newTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "\(game.title)（分支）"
        var copy = game
        copy.id = CocChars.newId()
        copy.title = String(newTitle.prefix(60))
        copy.createdAt = Store.nowMs()
        copy.updatedAt = copy.createdAt
        // 各条分支算同一个故事，写进战役的内容不会互相混进来
        copy.story = game.story ?? all.first?.id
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

    public func roll(expr: String, seatId: String?) async throws {
        let who = seatId ?? (isKp ? Seat.kp : mine.first ?? Seat.kp)
        try await session.act(name: "roll_dice", args: ["expr": .string(expr), "label": .string("自由掷骰")], by: who)
    }

    public func share(seatId: String, eventId: String) async throws { try await session.share(seatId: seatId, eventId: eventId) }

    public func memory(seatId: String, _ m: MemoryMsg) async throws {
        try await session.act(name: MemoryActions.name, args: m.toArgs(seatId: seatId), by: seatId)
    }

    public func baseItem(seatId: String, _ m: BaseMsg) async throws {
        try await session.act(name: "base", args: m.toArgs(seatId: seatId), by: seatId)
    }

    public func talk(seatId: String, mateId: String, text: String) async throws {
        let s = session.state
        if s.combat != nil { throw CocError("战斗中没空聊天") }
        if busy { throw CocError("请等这一轮结束再聊") }
        guard let mate = allMates.first(where: { $0.id == mateId }) else { throw CocError("只能找目前能说话的 AI 同伴聊天") }
        if !s.together(seatId, mateId) { throw CocError("\(mate.displayName)不在这里") }
        try await session.say(seatId: seatId, channel: .say, text: text)
        let name = nameOf(seatId)
        try await work(keepReady: true) { [self] in try await self.session.playerTurn(seatId: mateId, talk: name) }
    }

    public func publicView() -> TableView {
        if !publicDirty, let cachedPublicView { return cachedPublicView }
        let log = session.log
        let top = log.last?.seq ?? 0
        if let prev = cachedPublicView, cachedPublicSeq >= 0, top >= cachedPublicSeq, prev.state.firstId == log.first?.id {
            let start = GameLog.firstAfter(log, after: cachedPublicSeq)
            var hasRetract = false
            if start < log.count {
                for i in start..<log.count {
                    if case .retract = log[i].kind { hasRetract = true; break }
                }
            }
            if !hasRetract {
                let added = Privacy.logForDevice(log, viewer: Seat.spectator, after: cachedPublicSeq, tracker: cachedPublicFog)
                let all = added.isEmpty ? prev.log : (prev.log + added)
                if let nextState = GameLog.advance(prev.state, added: added, lastSeq: all.last?.seq ?? 0, firstId: all.first?.id) {
                    let v = TableView(log: all, state: nextState)
                    cachedPublicSeq = top
                    cachedPublicView = v
                    publicDirty = false
                    return v
                }
            }
        }
        cachedPublicFog = MapFogTracker()
        let pubLog = Privacy.logForDevice(log, viewer: Seat.spectator, tracker: cachedPublicFog)
        let v = TableView(log: pubLog, state: GameLog.replay(base: game.seats.map { $0.publicFor(Seat.spectator) }, log: pubLog))
        cachedPublicSeq = top
        cachedPublicView = v
        publicDirty = false
        return v
    }

    public func push(checkId: String, how: String) async throws {
        try await session.push(checkId: checkId, how: how)
        let seat = session.state.events.reversed().compactMap { e -> String? in
            if case .check(let b) = e.kind, b.checkId == checkId { return b.seatId }
            return nil
        }.first
        if autoRun && seat.map({ inFocus($0) }) ?? true { try await run() }
    }

    public func close() {
        stop()
        for task in ponders.values { task.cancel() }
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
        if guest.seats != lastSeats {
            cachedView = nil
            lastSeats = guest.seats
        } else if logChanged {
            if let prev = cachedView, lastLogCount >= 0, guest.log.count > lastLogCount,
               (lastLogCount == 0 || (prev.log.count == lastLogCount && guest.log[lastLogCount - 1].seq == prev.log[lastLogCount - 1].seq && guest.log[0].id == prev.log[0].id)) {
                let added = Array(guest.log[lastLogCount..<guest.log.count])
                if let nextState = GameLog.advance(prev.state, added: added, lastSeq: guest.log.last?.seq ?? 0, firstId: guest.log.first?.id) {
                    cachedView = TableView(log: guest.log, state: nextState)
                } else {
                    cachedView = nil
                }
            } else {
                cachedView = nil
            }
        }
        lastLogCount = guest.log.count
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
    public var stances: [String: Stance] { guest.ready }
    public var holder: String? { guest.holder }
    public var readyTargets: [String] { view.state.here.filter { $0.control != .ai }.map(\.id) }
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

    public func setStance(seatId: String, stance: Stance?) async throws { try guest.setStance(stance) }
    public func hold(seatId: String, on: Bool) async throws { try guest.act(.hold(on: on)) }
    public func invite(seatId: String) async throws { try guest.act(.invite(seatId: seatId)) }
    public func answerRuling(seatId: String, rulingId: String, choice: RulingChoice, helper: String?) async throws {
        try guest.act(.ruling(rulingId: rulingId, choice: choice, helper: helper))
    }
    public var canPonder: Bool { !isSpectator && (guest.ideas.left > 0 || guest.ideas.pondering || !guest.ideas.items.isEmpty) }
    public var pondering: Bool { guest.ideas.pondering }
    public func ideasFor(_ seatId: String) -> [String] {
        seatId == guest.seatId && guest.ideasSeq == view.state.lastSeq ? guest.ideas.items : []
    }
    public func ponder(seatId: String) async throws { try guest.act(.ponder(off: false)) }
    public func stopPondering() { try? guest.act(.ponder(off: true)) }
    public func clearIdeas() { guest.dropIdeas() }
    public func say(seatId: String, channel: Channel, text: String, secret: Bool, to: [String]?) async throws {
        try guest.act(.say(channel: channel, text: text, secret: secret, to: to?.isEmpty == false ? to : nil))
    }
    public func share(seatId: String, eventId: String) async throws { try guest.act(.share(eventId: eventId)) }
    public func memory(seatId: String, _ m: MemoryMsg) async throws { try guest.act(.memory(m)) }
    public func baseItem(seatId: String, _ m: BaseMsg) async throws { try guest.act(.base(m)) }
    public func talk(seatId: String, mateId: String, text: String) async throws { try guest.act(.talk(seatId: mateId, text: text)) }
    public func publicView() -> TableView {
        let log = guest.log.filter { $0.vis == .public || $0.isRetract }
        return TableView(log: log, state: GameLog.replay(base: guest.seats.map { $0.publicFor(Seat.spectator) }, log: log))
    }
    public func check(seatId: String, skill: String, extra: CheckExtra?) async throws { try guest.act(.check(skill: skill, extra: extra)) }
    public func roll(expr: String, seatId: String?) async throws { try guest.act(.roll(expr: expr)) }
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
