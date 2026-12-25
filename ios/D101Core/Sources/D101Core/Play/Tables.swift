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
    private var pendingUsage: [(String, LlmProfile, TokenUsage)] = []
    private var readySet: [String] = []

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
            campaignContext: campaign?.toContext() ?? ""
        ))
    }

    public static func open(services: Services, gameId: String) throws -> HostTable {
        guard let game = services.store.game(gameId) else { throw CocError("找不到这个存档") }
        let mod = game.moduleId.flatMap { services.store.book($0) }
        let books = game.bookIds.compactMap { services.store.book($0) }
        let camp = game.campaignId.flatMap { services.store.campaign($0) }
        return HostTable(services: services, game: game, library: Library(module: mod, books: books), log: services.store.log(gameId), campaign: camp)
    }

    private func bump(logChanged: Bool) {
        if logChanged { cachedView = nil }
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
        return TableView(log: visible, state: GameLog.replay(base: game.seats, log: visible))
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
        bump(logChanged: false)
        if aiKp && !busy {
            let targets = readyTargets
            if targets.count >= 2 && targets.allSatisfy({ readySet.contains($0) }) {
                try await runTurnLoop()
            }
        }
    }

    // MARK: - Gates
    private func gate(seat: Seat, kind: GateKind, text: String, cost: Int? = nil) async -> Bool {
        if seat.control != .local || !services.prefs.manualRoll { return kind == .roll }
        let info = GateInfo(id: CocChars.newId(), seatId: seat.id, kind: kind, text: text, cost: cost)
        return await withCheckedContinuation { cont in
            waiting.append((info, cont))
            bump(logChanged: false)
        }
    }

    public func confirmRoll(seat: Seat, what: String) async throws {
        _ = await gate(seat: seat, kind: .roll, text: what)
    }

    public func offerLuck(seat: Seat, result: CheckResult, cost: Int) async throws -> Bool {
        await gate(seat: seat, kind: .luck, text: "掷出 \(result.roll.value)，差 \(cost) 点", cost: cost)
    }

    public func answer(gateId: String, ok: Boolean) {
        if let idx = waiting.firstIndex(where: { $0.0.id == gateId }) {
            let entry = waiting.remove(at: idx)
            entry.1.resume(returning: ok)
            bump(logChanged: false)
        }
    }

    // MARK: - 回合控制
    private var aiKp: Bool { session.state.seat(Seat.kp)?.control == .ai }
    private var autoRun: Bool {
        aiKp && !busy && session.state.investigators.filter { $0.control != .ai }.count == 1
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

    private func work(_ body: @escaping () async throws -> Void) async throws {
        if busy { throw CocError("上一轮还在进行中") }
        readySet.removeAll()
        working = true
        lastError = nil
        retryAction = nil
        lastModel = nil
        bump(logChanged: false)
        defer {
            flushUsage()
            progress = nil
            working = false
            bump(logChanged: false)
        }
        do {
            for r in [TurnRole.kp, .player, .summary] {
                let p = try services.profileFor(r, game: game)
                limits[r] = Limits(context: p.contextTokens, output: min(p.maxTokens, p.contextTokens / 3))
            }
            try await body()
        } catch let e as LlmError {
            if e.kind != .aborted {
                lastError = TurnError(message: e.message, model: lastModel)
                retryAction = { [weak self] in try await self?.work(body) }
            }
            throw e
        } catch let e as CocError {
            lastError = TurnError(message: e.message, model: lastModel)
            retryAction = { [weak self] in try await self?.work(body) }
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
        try await work { [self] in try await self.session.ask(question) }
    }

    public func stop() { session.stop() }

    public var canRewrite: Bool {
        guard !busy, aiKp, let last = session.state.events.last else { return false }
        if case .message(let m) = last.kind { return last.by == Seat.kp && m.channel != .ooc }
        return false
    }

    public func rewrite() async throws {
        if busy { throw CocError("上一轮还在进行中") }
        let events = session.state.events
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
        let lastNonKp = events.last(where: { $0.by != Seat.kp })?.seq ?? 0
        if let first = events.first(where: {
            if case .seat = $0.kind { return false }
            return $0.seq > lastNonKp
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
        try services.store.save(next)
        let mod = next.moduleId.flatMap { services.store.book($0) }
        let books = next.bookIds.compactMap { services.store.book($0) }
        let camp = next.campaignId.flatMap { services.store.campaign($0) }
        game = next
        library = Library(module: mod, books: books)
        campaign = camp
        session.updateConfig(library: library, house: next.house, campaignContext: camp?.toContext() ?? "")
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
        if control != .remote && character == null { throw CocError("请先选择角色卡") }
        if let ch = character, ch.system != game.system { throw CocError("这一局用的是\(RpgSystem.label(game.system))，请换一张对应的角色卡") }
        if let ch = character, seats.contains(where: { $0.character?.name == ch.name }) { throw CocError("已经有名叫“\(ch.name)”的角色了，请换一张卡或改名") }
        let id = nextSeatId()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? (control == .ai ? "AI" : (control == .remote ? "空位 \(id.dropFirst())" : "玩家")) : trimmed
        try await session.setSeat(Seat(id: id, name: label, control: control, character: character))
    }

    public func removeSeat(_ seatId: String) async throws {
        if seatId == Seat.kp { throw CocError("不能移除 KP 座位") }
        guard let old = session.state.seats.first(where: { $0.id == seatId }) else { throw CocError("找不到这个座位") }
        try await session.setSeat(old, removed: true)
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
    }
}

/// 加入别人的局域网房间。
@MainActor
public final class GuestTable: ObservableObject, GameTable {
    @Published public private(set) var version: Int = 0
    @Published public var noticeText: String?

    public let guest: RoomGuest
    private let services: Services
    private let roomKey: String
    private var cachedView: TableView?
    private var lastLogCount = -1
    private var lastSeats: [Seat] = []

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
    public func answer(gateId: String, ok: Bool) { try? guest.answer(id: gateId, ok: ok) }
    public func close() { guest.close() }
}
