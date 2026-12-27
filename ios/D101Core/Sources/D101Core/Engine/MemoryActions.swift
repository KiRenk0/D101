import Foundation

/// 共同回忆。主持人可以记下和了结，修改和删除由真人来做。
enum MemoryActions {
    static let name = "remember"

    static let tool: ToolDef? = {
        try? JsonCodec.decode(ToolDef.self, from: GameData.text("tool-remember.json"))
    }()

    static func limited(_ a: Args, _ key: String, _ max: Int, fallback: String? = nil) throws -> String {
        let t = try a.str(key, fallback: fallback).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > max { throw CocError("参数不正确：\(key) 最多 \(max) 字") }
        return t
    }

    /// 模型用提示词里的短编号。
    static func sameId(_ full: String, _ id: String) -> Bool { full == id || (id.count >= 4 && full.hasPrefix(id)) }

    static func run(_ ctx: ActionContext, _ a: Args, fromModel: Bool) async throws -> String {
        let action = try a.choice("action", fallback: "add", "add", "close", "reopen", "edit", "remove")
        if fromModel && action != "add" && action != "close" { throw CocError("回忆由真人核对和修改，你只能 add 或 close") }
        let by = try a.str("seat", fallback: Seat.kp)
        var text = ""
        try await ctx.update { s in
            if action == "add" {
                let made = try add(s, a, by)
                text = "已记下：\(Memories.line(made))"
                return [Memories.stamp(s, made)]
            }
            let id = try a.str("id").trimmingCharacters(in: .whitespacesAndNewlines)
            let found = s.memories.filter { $0.vis.canSee(by) && sameId($0.value.id, id) }
            guard found.count == 1, let old = found.first else { throw CocError("找不到这条回忆") }
            var m = old.value
            switch action {
            case "remove":
                text = "已删掉"
                return [.memory(MemoryBody(memory: m, removed: true), vis: old.vis)]
            case "close", "reopen":
                let close = action == "close"
                if !close && m.kind == .quest { try oneQuest(s, except: m.id) }
                text = close ? "已了结：\(m.text)" : "重新开始：\(m.text)"
                if m.closed == close { return [] }
                m.closed = close
                return [.memory(MemoryBody(memory: m), vis: old.vis)]
            default:
                let next = try edit(s, a, by, m)
                text = "已改为：\(Memories.line(next))"
                let changed = Memories.stamp(s, next)
                // 有人不再算在场：先让那边消失
                let lost = old.vis.list.contains { !changed.vis.list.contains($0) }
                return lost ? [.memory(MemoryBody(memory: m, removed: true), vis: old.vis), changed] : [changed]
            }
        }
        return text
    }

    private static func words(_ a: Args, _ old: String? = nil) throws -> String {
        let t = try limited(a, "text", Memories.maxText, fallback: old)
        if t.isEmpty { throw CocError("请写下要记住什么") }
        return t
    }

    private static func readKind(_ a: Args, _ old: MemoryKind? = nil) throws -> MemoryKind {
        guard let k = MemoryKind(rawValue: try a.str("kind", fallback: old?.rawValue).lowercased()) else { throw CocError("没有这种回忆") }
        return k
    }

    /// 从现在起几天之内；没有填时为空。
    private static func readDueAt(_ s: GameState, _ a: Args) throws -> Int? {
        guard a.has("due_days") else { return nil }
        return s.hours + (try a.int("due_days", 1, 3650)) * Journey.dayHours
    }

    /// 期限的写法。只填了天数时按天数写。
    private static func readDue(_ a: Args, at: Int?, old: Memory? = nil) throws -> String? {
        func automatic(_ hours: Int) -> String { "第 \(Journey.day(hours)) 天" }
        let t = try limited(a, "due", Memories.maxDue, fallback: at == nil ? (old?.due ?? "") : "")
        // 编辑表单会把旧的自动期限原样传回。改天数时重算，手写的期限照旧。
        if let at, let previous = old?.dueAt, t == automatic(previous) { return automatic(at) }
        if !t.isEmpty { return t }
        return at.map(automatic)
    }

    /// 写明了谁在场时取出这些座位；没写时为空。
    private static func present(_ s: GameState, _ a: Args) throws -> [Seat]? {
        guard a.has("present") else { return nil }
        var out: [Seat] = []
        for name in try a.list("present") {
            let seat = try Actions.findSeat(s, name: name)
            if !out.contains(where: { $0.id == seat.id }) { out.append(seat) }
        }
        return out
    }

    /// 同时只推进一件，免得每个人都抢着说自己的事。
    private static func oneQuest(_ s: GameState, except: String) throws {
        if let open = s.memories.first(where: { $0.value.kind == .quest && !$0.value.closed && $0.value.id != except }) {
            throw CocError("还有一件心事没有了结：\(open.value.text)。先把它演完再开始下一件")
        }
    }

    private static func add(_ s: GameState, _ a: Args, _ by: String) throws -> Memory {
        let kind = try readKind(a)
        if kind == .quest { try oneQuest(s, except: "") }
        if s.memories.count >= Memories.maxCount { throw CocError("最多记 \(Memories.maxCount) 条，先删掉不重要的") }
        let who = try present(s, a) ?? s.here
        guard let first = who.first else { throw CocError("至少要有一个人在场") }
        if by != Seat.kp && !who.contains(where: { $0.id == by }) { throw CocError("只能记下自己在场的事") }
        let said = try words(a)
        if s.memories.contains(where: { $0.value.text == said && $0.vis.canSee(by) }) { throw CocError("已经记过了") }
        let source = s.events.last { e in
            if case .message = e.kind { return e.vis.canSee(first.id) }
            return false
        }
        let at = try readDueAt(s, a)
        return Memory(
            id: CocChars.newId(), kind: kind, text: said, who: who.compactMap { $0.character?.id }, names: who.map(\.displayName),
            due: try readDue(a, at: at), dueAt: at, game: s.story, eventId: source?.id
        )
    }

    private static func edit(_ s: GameState, _ a: Args, _ by: String, _ m: Memory) throws -> Memory {
        var next = m
        next.kind = try readKind(a, m.kind)
        next.text = try words(a, m.text)
        let at = try readDueAt(s, a)
        next.due = try readDue(a, at: at, old: m)
        // 清空期限时，时间也一并清掉
        next.dueAt = next.due == nil ? nil : (at ?? m.dueAt)
        if next.kind == .quest && !next.closed { try oneQuest(s, except: m.id) }
        guard let people = try present(s, a) else { return next }
        if people.isEmpty || (by != Seat.kp && !people.contains(where: { $0.id == by })) { throw CocError("只能记下自己在场的事") }
        // 不在这一局的人照旧保留
        let here = Set(s.investigators.compactMap { $0.character?.id })
        let away = m.who.indices.filter { !here.contains(m.who[$0]) }
        next.who = away.map { m.who[$0] } + people.compactMap { $0.character?.id }
        next.names = away.filter { m.names.indices.contains($0) }.map { m.names[$0] } + people.map(\.displayName)
        return next
    }
}
