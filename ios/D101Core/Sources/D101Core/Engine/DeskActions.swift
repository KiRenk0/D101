import Foundation

/// 进度钟、抽表和线索墙，各规则通用。
enum DeskActions {
    /// 其中 wall 只给界面用，不给模型看。
    static let names: Set<String> = ["clock", "draw_table", "wall"]

    static let drawTool: ToolDef? = {
        try? JsonCodec.decode(ToolDef.self, from: GameData.text("tool-draw.json"))
    }()

    static func run(_ ctx: ActionContext, name: String, _ a: Args) async throws -> String {
        switch name {
        case "clock": return try await clock(ctx, a)
        case "draw_table": return try await draw(ctx, a)
        default: return try await wall(ctx, a)
        }
    }

    private static func fraction(_ c: GameClock) -> String { "\(c.filled)/\(c.size)\(c.full ? "，已满" : "")" }

    // MARK: - 进度钟

    private static func clock(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let action = try a.choice("action", fallback: "", "start", "advance", "edit", "remove")
        let title = try a.str("title").trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || title.count > 60 { throw CocError("进度钟的名字应为 1–60 字") }
        var text = ""
        try await ctx.update { s in
            let old = s.clocks.first { $0.value.id == title || $0.value.title == title }
            if action == "start" {
                if old != nil { throw CocError("已经有叫“\(title)”的进度钟，用 advance 推进") }
                if s.clocks.count >= 30 { throw CocError("进度钟太多了，先移除用不到的") }
                var made = GameClock(id: CocChars.newId(), title: title, size: try a.int("size", 2, 24, fallback: 6), filled: 0)
                made = made.adding(try a.int("by", 0, 24, fallback: 0))
                made.eachRound = try a.int("each_round", 0, 24, fallback: 0)
                made.eachScene = try a.int("each_scene", 0, 24, fallback: 0)
                made.eachDay = try a.int("each_day", 0, 24, fallback: 0)
                text = "进度钟“\(title)”开始，\(fraction(made))"
                let vis: Visibility = try a.bool("hidden") ? .kp : .public
                return [.clock(ClockBody(clock: made, note: text), vis: vis)]
            }
            guard let old else {
                let names = s.clocks.map(\.value.title).joined(separator: "、")
                throw CocError("没有叫“\(title)”的进度钟。现有：\(names.isEmpty ? "无" : names)")
            }
            let clock = old.value
            if action == "remove" {
                text = "进度钟“\(clock.title)”已移除"
                return [.clock(ClockBody(clock: clock, removed: true, note: text), vis: old.vis)]
            }
            var vis = old.vis
            if a.has("hidden") { vis = try a.bool("hidden") ? .kp : .public }
            var next = action == "advance" ? clock.adding(try a.int("by", -24, 24, fallback: 1)) : clock
            next.size = try a.int("size", 2, 24, fallback: next.size)
            next.eachRound = try a.int("each_round", 0, 24, fallback: next.eachRound)
            next.eachScene = try a.int("each_scene", 0, 24, fallback: next.eachScene)
            next.eachDay = try a.int("each_day", 0, 24, fallback: next.eachDay)
            next = next.adding(0)
            let verb = next.filled == clock.filled ? "现在" : (next.filled > clock.filled ? "推进到" : "退回到")
            text = "“\(clock.title)”\(verb) \(fraction(next))"
            if next == clock && vis == old.vis { return [] }
            // 由公开改为只给 KP：先让玩家那边的消失
            if old.vis == .public && vis == .kp {
                return [.clock(ClockBody(clock: clock, removed: true), vis: .public), .clock(ClockBody(clock: next), vis: .kp)]
            }
            let quiet = next.filled == clock.filled && vis == old.vis
            return [.clock(ClockBody(clock: next, note: quiet ? "" : text), vis: vis)]
        }
        return text
    }

    /// 战斗过了一轮，推进设为自动的钟。
    static func tick(_ s: GameState) -> [(event: GameEvent, note: String)] {
        s.clocks.filter { $0.value.eachRound > 0 && !$0.value.full }.map { p in
            let next = p.value.adding(p.value.eachRound)
            let note = "“\(next.title)”推进到 \(fraction(next))"
            return (GameEvent.clock(ClockBody(clock: next, note: note), vis: p.vis), note)
        }
    }

    /// 换了场景，推进没人去管的事。
    static func tickScene(_ s: GameState) -> [(event: GameEvent, note: String)] {
        s.clocks.filter { $0.value.eachScene > 0 && !$0.value.full }.map { p in
            let next = p.value.adding(p.value.eachScene)
            let note = "“\(next.title)”推进到 \(fraction(next))"
            return (GameEvent.clock(ClockBody(clock: next, note: note), vis: p.vis), note)
        }
    }

    /// 故事里过了几天。
    static func tickDays(_ s: GameState, _ days: Int) -> [(event: GameEvent, note: String)] {
        s.clocks.filter { $0.value.eachDay > 0 && !$0.value.full }.map { p in
            let next = p.value.adding(min(1000, p.value.eachDay * days))
            let note = "“\(next.title)”推进到 \(fraction(next))"
            return (GameEvent.clock(ClockBody(clock: next, note: note), vis: p.vis), note)
        }
    }

    // MARK: - 随机表与牌堆

    private static func findTable(_ all: [RandomTable], _ name: String) throws -> RandomTable {
        if let exact = all.first(where: { $0.id == name || $0.title == name }) { return exact }
        let near = name.count > 1 ? all.filter { $0.title.contains(name) || name.contains($0.title) } : []
        if near.count == 1 { return near[0] }
        let names = all.map(\.title).joined(separator: "、")
        throw CocError("桌上没有叫“\(name)”的随机表或牌堆。现有：\(names.isEmpty ? "无" : names)")
    }

    private static func draw(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let table = try findTable(ctx.tables, try a.str("table").trimmingCharacters(in: .whitespacesAndNewlines))
        let count = try a.int("count", 0, 10, fallback: 1)
        let vis: Visibility = try a.bool("hidden") ? .kp : .public
        let wantsShuffle = try a.bool("shuffle")
        let shuffle = wantsShuffle && table.deck
        if count == 0 && !shuffle { throw CocError("参数不正确：count 须在 1–10 之间") }
        var made: [DrawBody] = []
        try await ctx.update { s in
            var out: [DrawBody] = []
            var drawn = Desk.drawn(s.events, table.id)
            if shuffle {
                drawn = []
                out.append(DrawBody(tableId: table.id, title: table.title, left: table.cards, shuffled: true))
            }
            for _ in 0..<count {
                let d = try table.draw(drawn, rng: ctx.rng)
                if d.shuffled { drawn = [] }
                drawn.append(d.text)
                out.append(d)
            }
            made = out
            return out.map { GameEvent.draw($0, vis: vis) }
        }
        let tail = made.last?.left.map { "\n还剩 \($0) 张" } ?? ""
        return made.map { Desk.text($0) }.joined(separator: "\n") + tail
    }

    // MARK: - 线索墙

    private static func limited(_ a: Args, _ key: String, _ old: String, _ max: Int) throws -> String {
        let t = try a.str(key, fallback: old).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > max { throw CocError("最多 \(max) 字") }
        return t
    }

    /// 线索或手书的标题与可见范围；这个座位看不到时为空。
    private static func source(_ s: GameState, _ seat: String, _ kind: PinKind, _ id: String?) -> (title: String, vis: Visibility)? {
        guard let id else { return nil }
        switch kind {
        case .clue:
            for e in s.clues where e.vis.canSee(seat) {
                if case .clue(let c) = e.kind, c.clueId == id { return (c.title, e.vis) }
            }
            return nil
        case .handout:
            guard let h = s.handoutList.first(where: { $0.body.handoutId == id && $0.event.vis.canSee(seat) }) else { return nil }
            return (h.body.title, h.event.vis)
        default:
            return nil
        }
    }

    /// 看不见的卡等于不存在，不能借报错探出来。
    private static func card(_ s: GameState, _ seat: String, _ id: String) throws -> Posted<WallPin> {
        guard let p = s.pins.first(where: { $0.value.id == id && $0.vis.canSee(seat) }) else { throw CocError("这张卡已经不在墙上了") }
        return p
    }

    private static func wall(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let action = try a.choice("action", fallback: "", "pin", "move", "edit", "remove", "link")
        let seat = try a.str("seat")
        try await ctx.update { s in
            switch action {
            case "pin": return try pin(s, a, seat)
            case "move": return try move(s, a, seat)
            case "edit": return try edit(s, a, seat)
            case "remove":
                let id = try a.str("id")
                let link = s.links.first { $0.value.id == id && $0.vis.canSee(seat) }
                let vis = try link?.vis ?? card(s, seat, id).vis
                return [.wall(WallBody(removed: id), vis: vis)]
            default: return try link(s, a, seat)
            }
        }
        return ""
    }

    private static func pin(_ s: GameState, _ a: Args, _ seat: String) throws -> [GameEvent] {
        if s.pins.count >= Desk.maxPins { throw CocError("墙上最多 \(Desk.maxPins) 张卡") }
        guard let kind = PinKind(rawValue: try a.str("kind").lowercased()) else { throw CocError("没有这种卡片") }
        let x = try a.int("x", 0, Desk.wallWidth, fallback: 0)
        let y = try a.int("y", 0, Desk.wallHeight, fallback: 0)
        if kind.linked {
            let id = try a.str("ref")
            guard let from = source(s, seat, kind, id) else { throw CocError("找不到这条线索或手书") }
            // 线索刚公开时，墙上可能还有只给别人看的那张：沿用它的编号，不重复钉
            let had = s.pins.first { $0.value.ref == id && $0.value.kind == kind }
            if let had, had.vis.canSee(seat) { throw CocError("“\(from.title)”已经在墙上了") }
            let made = WallPin(id: had?.value.id ?? CocChars.newId(), kind: kind, title: from.title, x: x, y: y, ref: id)
            return [.wall(WallBody(pin: made), vis: from.vis)]
        }
        let made = WallPin(id: CocChars.newId(), kind: kind, title: try limited(a, "title", "", 80), x: x, y: y, text: try limited(a, "text", "", 500))
        if made.title.isEmpty && made.text.isEmpty { throw CocError("请先写点内容") }
        let secret = try a.bool("secret")
        let vis: Visibility = !secret ? .public : (seat == Seat.kp ? .kp : .seats([seat]))
        return [.wall(WallBody(pin: made), vis: vis)]
    }

    private static func move(_ s: GameState, _ a: Args, _ seat: String) throws -> [GameEvent] {
        let old = try card(s, seat, try a.str("id"))
        var pin = old.value
        pin.x = try a.int("x", 0, Desk.wallWidth, fallback: pin.x)
        pin.y = try a.int("y", 0, Desk.wallHeight, fallback: pin.y)
        // 线索后来可能公开了，趁移动按最新的范围发出
        let vis = source(s, seat, pin.kind, pin.ref)?.vis ?? old.vis
        if pin == old.value && vis == old.vis { return [] }
        return [.wall(WallBody(pin: pin), vis: vis)]
    }

    private static func edit(_ s: GameState, _ a: Args, _ seat: String) throws -> [GameEvent] {
        let id = try a.str("id")
        if let l = s.links.first(where: { $0.value.id == id && $0.vis.canSee(seat) }) {
            var next = l.value
            next.text = try limited(a, "text", next.text, 200)
            return [.wall(WallBody(link: next), vis: l.vis)]
        }
        let old = try card(s, seat, id)
        if old.value.kind.linked { throw CocError("线索和手书的内容不能在墙上修改") }
        var next = old.value
        next.title = try limited(a, "title", next.title, 80)
        next.text = try limited(a, "text", next.text, 500)
        if next.title.isEmpty && next.text.isEmpty { throw CocError("请先写点内容") }
        return next == old.value ? [] : [.wall(WallBody(pin: next), vis: old.vis)]
    }

    private static func link(_ s: GameState, _ a: Args, _ seat: String) throws -> [GameEvent] {
        let from = try card(s, seat, try a.str("from"))
        let to = try card(s, seat, try a.str("to"))
        let (p, q) = (from.value.id, to.value.id)
        if p == q { throw CocError("不能和自己相连") }
        if s.links.contains(where: { $0.vis.canSee(seat) && $0.value.touches(p) && $0.value.touches(q) }) { throw CocError("这两张已经连好了") }
        if s.links.count >= Desk.maxPins * 2 { throw CocError("连线太多了") }
        guard let vis = Desk.meet(from.vis, to.vis) else { throw CocError("这两条线索分别只给了不同的玩家，连起来会泄露给对方") }
        let made = WallLink(id: CocChars.newId(), from: p, to: q, text: try limited(a, "text", "", 200))
        return [.wall(WallBody(link: made), vis: vis)]
    }
}
