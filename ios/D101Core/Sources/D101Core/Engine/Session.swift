import Foundation

public enum TurnRole: String, Equatable, Sendable {
    case kp
    case player
    case summary
    /// 读图；没有单独设置时用 KP 的模型
    case vision
}

public struct TurnProgress: Codable, Equatable, Sendable {
    public let phase: String
    public let step: Int
    public let startedAt: Int64

    public init(phase: String, step: Int = 0, startedAt: Int64 = 0) {
        self.phase = phase; self.step = step; self.startedAt = startedAt
    }
}

public final class SessionOptions {
    public let seats: [Seat]
    public let log: [GameEvent]
    public let library: Library
    public let house: String
    public let append: ([GameEvent], String) async throws -> [GameEvent]
    public let chat: (TurnRole, ChatRequest, @escaping (String) -> Void) async throws -> ChatResult
    public let limits: (TurnRole) -> Limits
    public let gates: Gates?
    public let rng: Rng
    public let onChanged: () -> Void
    public let onDraft: (Draft?) -> Void
    public let onProgress: (TurnProgress?) -> Void
    public let system: RuleSystem
    public let campaignContext: String
    /// 把当前地图画成带坐标的图片（data: URL）。由界面提供，没有底图或做不到时返回空
    public let picture: ((MapState) async -> String?)?
    /// 安全边界的说明，见 Desk.limits
    public let safety: String
    public let pace: Pace?
    /// 战役里带来的回忆、后果和口碑从这里取
    public let campaign: Campaign?
    /// 分支存档沿用的故事标记
    public let story: String?

    public init(
        seats: [Seat], log: [GameEvent], library: Library, house: String,
        append: @escaping ([GameEvent], String) async throws -> [GameEvent],
        chat: @escaping (TurnRole, ChatRequest, @escaping (String) -> Void) async throws -> ChatResult,
        limits: @escaping (TurnRole) -> Limits,
        gates: Gates? = nil,
        rng: @escaping Rng = Dice.crypto,
        onChanged: @escaping () -> Void = {},
        onDraft: @escaping (Draft?) -> Void = { _ in },
        onProgress: @escaping (TurnProgress?) -> Void = { _ in },
        system: RuleSystem = .coc7,
        campaignContext: String = "",
        picture: ((MapState) async -> String?)? = nil,
        safety: String = "",
        pace: Pace? = nil,
        campaign: Campaign? = nil,
        story: String? = nil
    ) {
        self.seats = seats; self.log = log; self.library = library; self.house = house
        self.append = append; self.chat = chat; self.limits = limits; self.gates = gates
        self.rng = rng; self.onChanged = onChanged; self.onDraft = onDraft
        self.picture = picture
        self.safety = safety
        self.pace = pace
        self.campaign = campaign
        self.story = story
        self.onProgress = onProgress; self.system = system; self.campaignContext = campaignContext
    }
}

@MainActor
public final class Session {
    private static let maxSteps = 12
    // 最后一步仍在调用工具，主持人还没有机会说明结果。
    private(set) var hitCombatStepLimit = false
    private let o: SessionOptions
    private var library: Library
    private var house: String
    private var campaignContext: String
    private var campaign: Campaign?
    private var safetyText: String
    private var pace: Pace
    /// 写给主持人的约定：安全边界和节奏
    private var agreed: String { [safetyText, pace.forKp()].filter { !$0.isEmpty }.joined(separator: "\n\n") }

    public private(set) var log: [GameEvent]
    private var cached: GameState?
    private var activeTask: Task<Any, Error>?
    private var turnStarted: Int64 = 0

    public init(options: SessionOptions) {
        self.o = options
        self.library = options.library
        self.house = options.house
        self.campaignContext = options.campaignContext
        self.campaign = options.campaign
        self.safetyText = options.safety
        self.pace = options.pace ?? Pace()
        self.log = options.log
    }

    public var state: GameState {
        if let cached { return cached }
        var s = GameLog.replay(base: o.seats, log: log)
        if let story = o.story { s.story = story }
        cached = s
        return s
    }

    public var busy: Bool { activeTask != nil }

    /// 停止时连同写到一半的文字一起丢掉
    private var discarding = false

    /// - Parameter discard: 不保留写到一半的文字
    public func stop(discard: Bool = false) {
        if discard { discarding = true }
        activeTask?.cancel()
    }

    /// 只包住模型输出；工具执行和掷骰等待不受它影响
    private var writingText: Task<ChatResult, Error>?
    private var holding = false
    /// 上一轮是因为有人喊“等等”而停下的
    public internal(set) var held = false

    /// 在下一个还没结算的动作之前停下。已经开始的工具会做完，所以掷出的骰子不会作废。
    public func hold() {
        guard activeTask != nil else { return }
        holding = true
        writingText?.cancel()
    }

    private func tools() -> [ToolDef] {
        let now = state
        return Actions.toolsFor(o.system, rules: !library.rules.isEmpty,
                                picture: o.picture != nil && now.board?.tiles.isEmpty == false,
                                tables: !library.tables.isEmpty, now: now)
    }
    private func lookupTools() -> [ToolDef] { tools().filter { $0.name.hasPrefix("lookup_") } }

    // 写入排队进行：等待存储期间别的操作可能插进来，不排队会按旧状态计算
    private var writing = false
    private var writers: [CheckedContinuation<Void, Never>] = []

    private func beginWrite() async {
        if !writing {
            writing = true
            return
        }
        await withCheckedContinuation { writers.append($0) }
    }

    private func endWrite() {
        if writers.isEmpty { writing = false } else { writers.removeFirst().resume() }
    }

    private func emit(_ items: [GameEvent], by: String = Seat.kp) async throws {
        try await update(by: by) { _ in items }
    }

    /// 排到时才按最新状态生成事件，中间不会插入别的写入。
    private func update(by: String = Seat.kp, _ build: @escaping (GameState) throws -> [GameEvent]) async throws {
        await beginWrite()
        defer { endWrite() }
        let s = state
        var items = try build(s)
        guard !items.isEmpty else { return }
        // 分头行动时统一在这里收窄可见范围，任何写入都绕不过去
        if s.split != nil { items = items.map { Party.scoped(s, $0, by: by) } }
        let appended = try await o.append(items, by)
        log.append(contentsOf: appended)
        if let prev = cached, let next = GameLog.advance(prev, added: appended, lastSeq: log.last?.seq ?? 0, firstId: log.first?.id) {
            cached = next
        } else {
            cached = nil
        }
        o.onChanged()
    }

    private func context(by: String = Seat.kp) -> ActionContext {
        ActionContext(
            state: { [unowned self] in self.state },
            emit: { [unowned self] items in try await self.emit(items, by: by) },
            rng: o.rng,
            gates: o.gates,
            lookupModule: { [unowned self] q in self.library.searchModule(q, limit: 5) },
            lookupLore: { [unowned self] q in self.library.searchLore(q, limit: 5) },
            system: o.system,
            lookupRules: { [unowned self] q in self.library.searchRules(q, limit: 5) },
            check: library.check,
            update: { [unowned self] build in try await self.update(by: by, build) },
            lookMap: { [unowned self] question in try await self.lookMap(question) },
            tables: library.tables
        )
    }

    public func updateConfig(library: Library, house: String, campaignContext: String = "", safety: String = "", pace: Pace? = nil, campaign: Campaign? = nil) {
        self.campaign = campaign
        safetyText = safety
        self.pace = pace ?? Pace()
        self.library = library
        self.house = house
        self.campaignContext = campaignContext
        o.onChanged()
    }

    // MARK: - 真人操作

    /// - Parameters:
    ///   - secret: 只让 KP 知道；自己仍能看到
    ///   - to: 只说给这些座位听；KP 总能看到
    public func say(seatId: String, channel: Channel, text: String, secret: Bool = false, to: [String]? = nil) async throws {
        guard state.seat(seatId) != nil else { throw CocError("座位不存在") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let seat = state.seat(seatId)!
        var vis: Visibility = !secret ? .public : (seatId == Seat.kp ? .kp : .seats([seatId]))
        if let to, !to.isEmpty {
            if to.contains(where: { $0 == Seat.kp || state.seat($0)?.character == nil }) { throw CocError("找不到要告诉的人") }
            vis = .seats(Self.unique([seatId] + to))
        }
        try await emit([.message(channel, speaker: seat.displayName, text: trimmed, vis: vis)], by: seatId)
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// 把只有自己这边知道的一条内容告诉大家。分头行动时只告诉身边的人。
    public func share(seatId: String, eventId: String) async throws {
        try await update(by: seatId) { s in
            guard let e = s.events.first(where: { $0.id == eventId && $0.vis.canSee(seatId) }) else { throw CocError("找不到这条内容") }
            if e.vis == .public { throw CocError("大家已经知道了") }
            guard let teller = s.seat(seatId) else { throw CocError("座位不存在") }
            switch e.kind {
            case .clue, .handout:
                // 沿用原来的编号，原先看得到的人仍然看得到
                var open = e
                open.meta.vis = .public
                var made = Party.scoped(s, open, by: seatId)
                if case .seats(let near) = made.vis {
                    var before: [String] = []
                    if case .seats(let list) = e.vis { before = list }
                    made.meta.vis = .seats(Self.unique(near + before))
                }
                return [made]
            case .message(let m) where m.channel != .ooc:
                let source = m.channel == .narration || e.by == seatId ? "" : "\(m.speaker)说，"
                return [.message(.action, speaker: teller.displayName, text: "把这件事告诉了大家：\(source)\(CocChars.cut(m.text, 1500))")]
            default:
                throw CocError("只能转述见闻、线索和手书")
            }
        }
    }

    public func narrate(_ text: String, vis: Visibility = .public) async throws {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { try await emit([.message(.narration, speaker: "KP", text: t, vis: vis)]) }
    }

    public func npc(name: String, text: String, vis: Visibility = .public) async throws {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { try await emit([.message(.npc, speaker: n.isEmpty ? "NPC" : n, text: t, vis: vis)]) }
    }

    /// - Parameter by: 发起者座位；玩家整理自己的物品时为他的座位
    @discardableResult
    public func act(name: String, args: [String: JsonValue], by: String = Seat.kp) async throws -> String {
        try await Actions.run(context(by: by), name: name, args: args)
    }

    @discardableResult
    public func push(checkId: String, how: String) async throws -> String {
        let seatId = state.events.reversed().compactMap { e -> String? in
            if case .check(let b) = e.kind, b.checkId == checkId { return b.seatId }
            return nil
        }.first
        if let seatId, !how.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try await say(seatId: seatId, channel: .action, text: "（孤注一掷）\(how.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return try await Actions.push(context(), checkId: checkId)
    }

    public func retractFrom(seq: Int) async throws {
        if busy { throw CocError("请先停止正在进行的生成") }
        await beginWrite()
        defer { endWrite() }
        // 线索墙、投票和安全牌不随剧情撤回，按原来的发起者重新写入
        let kept = Desk.kept(state.events, from: seq)
        let first = try await o.append([.retract(fromSeq: seq)], Seat.kp)
        log.append(contentsOf: first)
        cached = nil
        for e in kept {
            let again = try await o.append([e], e.by)
            log.append(contentsOf: again)
        }
        cached = nil
        o.onChanged()
    }

    /// 安全牌。不记发起者。
    public func safety(_ kind: SafetyKind) async throws {
        try await update(by: Desk.anyone) { s in
            let same = (kind == .pause && s.paused) || (kind == .resume && !s.paused)
            return same ? [] : [.safety(kind)]
        }
    }

    /// 投票的开始和结束由房主写入，票数在外面算好。
    public func vote(_ body: VoteBody) async throws {
        try await emit([.vote(body)])
    }

    public func setSeat(_ seat: Seat, removed: Bool = false) async throws {
        if busy { throw CocError("请先停止正在进行的生成") }
        try await emit([.seat(seat, removed: removed)])
    }

    public func correctStatus(seatId: String, target: Status, reason: String = "") async throws {
        if busy { throw CocError("请先停止正在进行的生成") }
        let seat = try Actions.findSeat(state, name: seatId)
        guard let ch = seat.character, let before = state.status[seat.id] else { throw CocError("找不到角色状态") }
        guard let (patch, note) = Status.diff(ch, before: before, after: target, reason: reason) else { return }
        try await emit([.status(seatId: seat.id, set: patch, note: note)])
    }

    public func emitManualPatch(seatId: String, patch: StatusPatch, note: String) async throws {
        if busy { throw CocError("请先停止正在进行的生成") }
        let seat = try Actions.findSeat(state, name: seatId)
        let label = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullNote = label.isEmpty ? "手动修正" : "手动修正：\(label)"
        try await emit([.status(seatId: seat.id, set: patch, note: fullNote)])
    }

    public func setSummary(_ text: String) async throws {
        if busy { throw CocError("请先停止正在进行的生成") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cur = state.summary
        if cur == nil && trimmed.isEmpty { return }
        try await emit([.summary(upToSeq: trimmed.isEmpty ? 0 : (cur?.upToSeq ?? 0), text: trimmed)])
    }

    public func sendHandout(title: String, caption: String, image: String, vis: Visibility = .public) async throws {
        if busy { throw CocError("请先停止正在进行的生成") }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.count > 80 { throw CocError("请填写手书标题（1–80 字）") }
        let cap = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if cap.count > 1000 { throw CocError("手书说明不能超过 1000 字") }
        if !image.lowercased().hasPrefix("data:image/") || image.count > 1_600_000 {
            throw CocError("手书图片格式不正确或体积过大")
        }
        try await emit([.handout(handoutId: CocChars.newId(), title: t, caption: cap, image: image, vis: vis)])
    }

    /// 把战役里的回忆、后果和口碑写进这一局，并补给刚入座的人。
    public func recall() async throws {
        let from = campaign
        try await update { s in Memories.recall(s, from) + Ledger.recall(s, from) }
    }

    // MARK: - AI 回合

    public func reportThinking(_ phase: String = "思考中", step: Int = 0) {
        setProgress(phase, step: step)
    }

    private func setProgress(_ phase: String, step: Int = 0) {
        o.onProgress(TurnProgress(phase: phase, step: step, startedAt: turnStarted))
    }

    /// 带着问题看一次底图。结果只交给 KP，不写进记录。
    private func lookMap(_ question: String) async throws -> String {
        guard let board = state.board, !board.tiles.isEmpty, let picture = await o.picture?(board) else {
            throw CocError("当前地图没有底图可看，请以地图文字说明为准")
        }
        let r = try await o.chat(.vision, Prompts.lookMap(board, picture: picture, question: question)) { _ in }
        let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw CocError("读图模型没有回答，请以地图文字说明为准") }
        return text
    }

    private func toolLabel(_ name: String) -> String {
        switch name {
        case "lookup_module": return "查模组"
        case "lookup_lore": return "查资料"
        case "lookup_rules": return "查规则书"
        case "request_check", "opposed_check", "npc_check": return "处理检定"
        case "san_check": return "理智检定"
        case "attack": return "计算攻击"
        case "npc_attack", "apply_damage": return "计算伤害"
        case "roll_dice": return "掷骰"
        case "combat": return "更新战斗"
        case "give_clue": return "记录线索"
        case "move_item": return "整理物品"
        case "clock": return "推进进度钟"
        case "draw_table": return "抽表"
        case "offer_ruling": return "说明风险"
        case "split_party": return "切换镜头"
        case "remember": return "记下往事"
        case "consequence": return "记下后果"
        case "standing": return "更新口碑"
        case "prop", "set_light", "noise": return "摆弄场景"
        case "assist": return "互相配合"
        case "pass_time", "travel", "region": return "推进行程"
        case "downtime", "base": return "安排休整"
        case "look_map": return "看地图"
        case "draw_map": return "画地图"
        case "move_token", "map_area", "map_door", "reveal_map", "switch_map": return "更新地图"
        case "set_scene": return "切换场景"
        default: return "执行工具"
        }
    }

    private func runTurn<T>(_ body: @escaping () async throws -> T) async throws -> T {
        if activeTask != nil { throw CocError("上一轮还在进行中") }
        turnStarted = Store.nowMs()
        discarding = false
        holding = false
        held = false
        let task = Task<Any, Error> {
            try await body()
        }
        activeTask = task
        defer {
            activeTask = nil
            o.onProgress(nil)
            o.onDraft(nil)
            o.onChanged()
        }
        do {
            return try await task.value as! T
        } catch is CancellationError {
            throw LlmError.aborted()
        }
    }

    /// 流式请求一次；中途停止时保留已经写出的文字。
    /// - Parameter to: 只有这些座位能看到草稿；空表示公开
    private func stream(role: TurnRole, request: ChatRequest, seatId: String, isPrivate: Bool = false, step: Int = 0, mayPass: Bool = false, to: [String]? = nil, keep: @escaping (String) async throws -> Void) async throws -> ChatResult {
        var accumulated = ""
        var started = false
        let onText: (String) -> Void = { [weak self] chunk in
            guard let self else { return }
            if !started {
                started = true
                self.setProgress("正在输出", step: step)
            }
            accumulated += chunk
            // “沉默”不是角色说的话，不显示出来
            if mayPass {
                let said = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
                if said.isEmpty || Banter.silence.hasPrefix(said) { return }
            }
            self.o.onDraft(Draft(seatId: seatId, text: accumulated, isPrivate: isPrivate, to: to))
        }
        // 单独一个任务，“等等”只取消它；整轮停止时再一并取消
        let chat = o.chat
        let output = Task<ChatResult, Error> { try await chat(role, request, onText) }
        writingText = output
        defer { writingText = nil }
        do {
            let res = try await withTaskCancellationHandler {
                try await output.value
            } onCancel: {
                output.cancel()
            }
            if output.isCancelled { throw CancellationError() }
            try Task.checkCancellation()
            if res.stop == .refusal {
                throw LlmError(.request, "模型拒绝了这次内容。可以换个描述方式，或在设置里换一个模型")
            }
            return res
        } catch let e as LlmError where e.kind == .aborted {
            if !discarding && !accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await keep(accumulated)
            }
            throw e
        } catch is CancellationError {
            if !discarding && !accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await keep(accumulated)
            }
            throw LlmError.aborted()
        }
    }

    /// 输出是被“等等”打断的，而不是整轮停止。要在这一轮的任务里调用。
    private func interrupted(_ e: Error) -> Bool {
        guard holding, !Task.isCancelled else { return false }
        return e is CancellationError || (e as? LlmError)?.kind == .aborted
    }

    private func answer(_ call: ToolCall, allowed: [ToolDef]) async -> ChatMessage {
        do {
            if let err = call.error { throw CocError(err) }
            guard allowed.contains(where: { $0.name == call.name }) else {
                throw CocError("这一步没有提供这个工具，请根据当前局面选择")
            }
            let out = try await Actions.run(context(), name: call.name, args: call.args, fromModel: true)
            return .tool(callId: call.id, name: call.name, content: out, isError: false)
        } catch let e as CocError {
            return .tool(callId: call.id, name: call.name, content: e.message, isError: true)
        } catch {
            return .tool(callId: call.id, name: call.name, content: error.localizedDescription, isError: true)
        }
    }

    /// AI KP 推进一轮，直到把行动权交回玩家。返回叙述是否被长度上限截断。
    /// - Parameter note: 附在要求后面的提醒，如谁插了话
    @discardableResult
    public func kpTurn(hint: String? = nil, allowTools: Bool = true, note: String = "") async throws -> Bool {
        try await runTurn { [self] in
            self.hitCombatStepLimit = false
            try await self.summarizeIfNeeded()
            let request = Prompts.kp(self.state, lib: self.library, house: self.house, limits: self.o.limits(.kp), hint: hint, system: self.o.system, campaignContext: self.campaignContext, safety: self.agreed, note: note, campaign: self.campaign)
            let from = self.state.lastSeq
            var added: [ChatMessage] = []
            var spoke = false
            var truncated = false
            for step in 0..<Self.maxSteps {
                try Task.checkCancellation()
                if self.holding {
                    self.held = true
                    return truncated
                }
                self.setProgress("等待模型响应", step: step + 1)
                // 上一步可能刚画了地图、推进了时间。这一步按最新局面重新选工具。
                let activeTools = allowTools ? self.tools() : []
                let req = ChatRequest(system: request.system, messages: request.messages + added, tools: activeTools)
                let r: ChatResult
                do {
                    r = try await self.stream(role: .kp, request: req, seatId: Seat.kp, step: step + 1, to: self.state.focusGroup?.seats) { t in
                        try await self.narrate(t)
                    }
                } catch {
                    guard self.interrupted(error) else { throw error }
                    self.held = true
                    return false
                }
                if !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try await self.narrate(r.text)
                    spoke = true
                }
                self.o.onDraft(nil)
                truncated = (r.stop == .length)
                if !allowTools || r.toolCalls.isEmpty { break }
                added.append(.assistant(content: r.text, toolCalls: r.toolCalls, native: r.native))
                for call in r.toolCalls {
                    try Task.checkCancellation()
                    if self.holding {
                        self.held = true
                        return truncated
                    }
                    self.setProgress(self.toolLabel(call.name), step: step + 1)
                    added.append(await self.answer(call, allowed: activeTools))
                    // 已经问了玩家，后面的事等玩家决定再说
                    if self.state.rulings.contains(where: { $0.seq > from }) { return truncated }
                }
                self.hitCombatStepLimit = step + 1 == Self.maxSteps && self.state.combat != nil
            }
            if spoke || self.hitCombatStepLimit { return truncated }
            throw LlmError(.protocol, "模型没有输出叙述内容，可以重试或换一个模型")
        }
    }

    /// 让一名 AI 调查员行动。
    /// - Parameters:
    ///   - mayPass: 没有话要说时可以沉默
    ///   - replyTo: 私下回答这些座位
    ///   - talk: 谁在休整时来聊天
    /// - Returns: 是否说了话。被“等等”打断时丢掉说到一半的话。
    @discardableResult
    public func playerTurn(seatId: String, mayPass: Bool = false, replyTo: [String]? = nil, talk: String = "") async throws -> Bool {
        try await runTurn { [self] in
            let seat = try Actions.findSeat(self.state, name: seatId)
            guard let st = self.state.status[seat.id], st.life == .ok, st.sanity != .permanent else {
                throw CocError("\(seat.displayName)目前无法行动")
            }
            let prefixRx = Rx.make("\\A\(NSRegularExpression.escapedPattern(for: seat.displayName))[\(CocChars.wsClass)]*[:：][\(CocChars.wsClass)]*")
            func save(_ t: String) async throws {
                let clean = Rx.replace(prefixRx, in: t.trimmingCharacters(in: .whitespacesAndNewlines), with: "")
                try await self.say(seatId: seat.id, channel: .action, text: clean, to: replyTo)
            }
            // 这一轮的任务还没开始跑就有人喊了“等等”
            if self.holding {
                self.held = true
                return false
            }
            let whisper = (replyTo ?? []).map { self.state.seat($0)?.displayName ?? "" }.joined(separator: "、")
            let readers = replyTo.map { [seat.id] + $0 } ?? self.state.groupOf(seat.id)?.seats
            self.setProgress("等待 \(seat.displayName) 行动")
            let req = Prompts.player(seats: self.o.seats, log: self.log, seatId: seat.id, limits: self.o.limits(.player), system: self.o.system, campaignContext: self.campaignContext, safety: self.safetyText, mayPass: mayPass, whisper: whisper, talk: talk)
            let r: ChatResult
            do {
                r = try await self.stream(role: .player, request: req, seatId: seat.id, mayPass: mayPass, to: readers) { t in
                    // 停在“【沉”这样的半句时也不算说了话
                    let half = mayPass && Banter.silence.hasPrefix(t.trimmingCharacters(in: .whitespacesAndNewlines))
                    if self.holding || half { return }
                    try await save(t)
                }
            } catch {
                guard self.interrupted(error) else { throw error }
                self.held = true
                return false
            }
            if mayPass && Banter.silent(r.text) { return false }
            if r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LlmError(.protocol, "模型没有输出内容，可以重试")
            }
            try await save(r.text)
            return true
        }
    }

    public func ask(_ question: String) async throws {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        try await runTurn { [self] in
            let request = Prompts.assistant(self.state, lib: self.library, house: self.house, limits: self.o.limits(.kp), question: q, system: self.o.system, campaignContext: self.campaignContext, safety: self.safetyText, campaign: self.campaign)
            let lookups = self.lookupTools()
            try await self.emit([.assistant(role: "user", text: q)])
            func save(_ t: String) async throws {
                try await self.emit([.assistant(role: "assistant", text: t.trimmingCharacters(in: .whitespacesAndNewlines))])
            }
            var added: [ChatMessage] = []
            for step in 0..<5 {
                try Task.checkCancellation()
                self.setProgress("助理思考中", step: step + 1)
                let req = ChatRequest(system: request.system, messages: request.messages + added, tools: lookups)
                let r = try await self.stream(role: .kp, request: req, seatId: Seat.kp, isPrivate: true, step: step + 1) { t in
                    try await save(t)
                }
                if r.toolCalls.isEmpty {
                    if r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw LlmError(.protocol, "模型没有输出内容，可以重试")
                    }
                    try await save(r.text)
                    return
                }
                added.append(.assistant(content: r.text, toolCalls: r.toolCalls, native: r.native))
                for call in r.toolCalls {
                    try Task.checkCancellation()
                    self.setProgress(self.toolLabel(call.name), step: step + 1)
                    added.append(await self.answer(call, allowed: lookups))
                }
            }
            throw LlmError(.protocol, "助理查阅次数过多仍没有答复，请换个问法")
        }
    }

    private func summarizeIfNeeded() async throws {
        let s = state
        let budget = Prompts.historyBudget(s, lib: library, house: house, limits: o.limits(.kp), system: o.system, campaignContext: campaignContext, safety: agreed, campaign: campaign)
        let pending = Prompts.unsummarized(s)
        let sizes = pending.map { Retrieval.estimateTokens(Prompts.eventText($0, seats: s.seats)) + 4 }
        if Double(sizes.reduce(0, +)) <= Double(budget) * 0.8 { return }
        var keep = 0
        var cut = pending.count
        while cut > 0 && Double(keep + sizes[cut - 1]) <= Double(budget) * 0.4 {
            cut -= 1
            keep += sizes[cut]
        }
        cut = min(cut, max(0, pending.count - 1))
        guard cut > 0 else { return }
        setProgress("整理前情摘要")
        let lim = o.limits(.summary)
        let room = max(1500, lim.context - lim.output - 2500)
        var from = 0
        while from < cut {
            var to = from
            var used = 0
            while to < cut && (to == from || used + sizes[to] <= room) {
                used += sizes[to]
                to += 1
            }
            let r = try await o.chat(.summary, Prompts.summarize(state, events: Array(pending[from..<to]), system: o.system)) { _ in }
            if r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || r.stop == .refusal {
                throw LlmError(.protocol, "生成前情摘要失败，请重试或更换摘要模型")
            }
            try await emit([.summary(upToSeq: pending[to - 1].seq, text: r.text.trimmingCharacters(in: .whitespacesAndNewlines))])
            from = to
        }
    }
}
