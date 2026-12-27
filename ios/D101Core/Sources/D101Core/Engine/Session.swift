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
        safety: String = ""
    ) {
        self.seats = seats; self.log = log; self.library = library; self.house = house
        self.append = append; self.chat = chat; self.limits = limits; self.gates = gates
        self.rng = rng; self.onChanged = onChanged; self.onDraft = onDraft
        self.picture = picture
        self.safety = safety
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
    private var safetyText: String

    public private(set) var log: [GameEvent]
    private var cached: GameState?
    private var activeTask: Task<Any, Error>?
    private var turnStarted: Int64 = 0

    public init(options: SessionOptions) {
        self.o = options
        self.library = options.library
        self.house = options.house
        self.campaignContext = options.campaignContext
        self.safetyText = options.safety
        self.log = options.log
    }

    public var state: GameState {
        if let cached { return cached }
        let s = GameLog.replay(base: o.seats, log: log)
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

    private func tools() -> [ToolDef] { Actions.toolsFor(o.system, rules: !library.rules.isEmpty, picture: o.picture != nil && state.board?.tiles.isEmpty == false, tables: !library.tables.isEmpty) }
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
        let items = try build(state)
        guard !items.isEmpty else { return }
        let appended = try await o.append(items, by)
        log.append(contentsOf: appended)
        cached = nil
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

    public func updateConfig(library: Library, house: String, campaignContext: String = "", safety: String = "") {
        safetyText = safety
        self.library = library
        self.house = house
        self.campaignContext = campaignContext
        o.onChanged()
    }

    // MARK: - 真人操作

    public func say(seatId: String, channel: Channel, text: String, secret: Bool = false) async throws {
        guard state.seat(seatId) != nil else { throw CocError("座位不存在") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let seat = state.seat(seatId)!
        let vis: Visibility = !secret ? .public : (seatId == Seat.kp ? .kp : .seats([seatId]))
        try await emit([.message(channel, speaker: seat.displayName, text: trimmed, vis: vis)], by: seatId)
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

    private func stream(role: TurnRole, request: ChatRequest, seatId: String, isPrivate: Bool = false, step: Int = 0, keep: @escaping (String) async throws -> Void) async throws -> ChatResult {
        var accumulated = ""
        var started = false
        do {
            let res = try await o.chat(role, request) { [weak self] chunk in
                guard let self else { return }
                if !started {
                    started = true
                    self.setProgress("正在输出", step: step)
                }
                accumulated += chunk
                self.o.onDraft(Draft(seatId: seatId, text: accumulated, isPrivate: isPrivate))
            }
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

    private func answer(_ call: ToolCall, allowed: [ToolDef], allTools: [ToolDef]) async -> ChatMessage {
        do {
            if let err = call.error { throw CocError(err) }
            if allowed.count != allTools.count && !allowed.contains(where: { $0.name == call.name }) {
                throw CocError("助理不能使用这个工具")
            }
            let out = try await Actions.run(context(), name: call.name, args: call.args, fromModel: true)
            return .tool(callId: call.id, name: call.name, content: out, isError: false)
        } catch let e as CocError {
            return .tool(callId: call.id, name: call.name, content: e.message, isError: true)
        } catch {
            return .tool(callId: call.id, name: call.name, content: error.localizedDescription, isError: true)
        }
    }

    @discardableResult
    public func kpTurn(hint: String? = nil, allowTools: Bool = true) async throws -> Bool {
        try await runTurn { [self] in
            self.hitCombatStepLimit = false
            try await self.summarizeIfNeeded()
            let request = Prompts.kp(self.state, lib: self.library, house: self.house, limits: self.o.limits(.kp), hint: hint, system: self.o.system, campaignContext: self.campaignContext, safety: self.safetyText)
            let activeTools = allowTools ? self.tools() : []
            var added: [ChatMessage] = []
            var spoke = false
            var truncated = false
            for step in 0..<Self.maxSteps {
                try Task.checkCancellation()
                self.setProgress("等待模型响应", step: step + 1)
                let req = ChatRequest(system: request.system, messages: request.messages + added, tools: activeTools)
                let r = try await self.stream(role: .kp, request: req, seatId: Seat.kp, step: step + 1) { t in
                    try await self.narrate(t)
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
                    self.setProgress(self.toolLabel(call.name), step: step + 1)
                    added.append(await self.answer(call, allowed: activeTools, allTools: activeTools))
                }
                self.hitCombatStepLimit = step + 1 == Self.maxSteps && self.state.combat != nil
            }
            if spoke || self.hitCombatStepLimit { return truncated }
            throw LlmError(.protocol, "模型没有输出叙述内容，可以重试或换一个模型")
        }
    }

    public func playerTurn(seatId: String) async throws {
        try await runTurn { [self] in
            let seat = try Actions.findSeat(self.state, name: seatId)
            guard let st = self.state.status[seat.id], st.life == .ok, st.sanity != .permanent else {
                throw CocError("\(seat.displayName)目前无法行动")
            }
            let prefixRx = Rx.make("\\A\(NSRegularExpression.escapedPattern(for: seat.displayName))[\(CocChars.wsClass)]*[:：][\(CocChars.wsClass)]*")
            func save(_ t: String) async throws {
                let clean = Rx.replace(prefixRx, in: t.trimmingCharacters(in: .whitespacesAndNewlines), with: "")
                try await self.say(seatId: seat.id, channel: .action, text: clean)
            }
            self.setProgress("等待 \(seat.displayName) 行动")
            let req = Prompts.player(seats: self.o.seats, log: self.log, seatId: seat.id, limits: self.o.limits(.player), system: self.o.system, campaignContext: self.campaignContext, safety: self.safetyText)
            let r = try await self.stream(role: .player, request: req, seatId: seat.id) { t in
                try await save(t)
            }
            if r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LlmError(.protocol, "模型没有输出内容，可以重试")
            }
            try await save(r.text)
        }
    }

    public func ask(_ question: String) async throws {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        try await runTurn { [self] in
            let request = Prompts.assistant(self.state, lib: self.library, house: self.house, limits: self.o.limits(.kp), question: q, system: self.o.system, campaignContext: self.campaignContext, safety: self.safetyText)
            let allTools = self.tools()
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
                    added.append(await self.answer(call, allowed: lookups, allTools: allTools))
                }
            }
            throw LlmError(.protocol, "助理查阅次数过多仍没有答复，请换个问法")
        }
    }

    private func summarizeIfNeeded() async throws {
        let s = state
        let budget = Prompts.historyBudget(s, lib: library, house: house, limits: o.limits(.kp), system: o.system, campaignContext: campaignContext, safety: safetyText)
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
