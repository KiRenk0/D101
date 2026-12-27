import Foundation

/// 时间、赶路、休整和据点，各规则通用。
enum JourneyActions {
    static let names: Set<String> = ["pass_time", "region", "travel", "downtime", "base"]

    static let tools: [ToolDef] = {
        (try? JsonCodec.decode([ToolDef].self, from: GameData.text("tool-journey.json"))) ?? []
    }()

    static func run(_ ctx: ActionContext, name: String, _ a: Args) async throws -> String {
        switch name {
        case "pass_time": return try await passTime(ctx, a)
        case "region": return try await region(ctx, a)
        case "travel": return try await travel(ctx, a)
        case "downtime": return try await downtime(ctx, a)
        default: return try await base(ctx, a)
        }
    }

    // MARK: - 时间

    /// 时间往前走，连带推进按天计的进度钟；COC7 跨天时重置当天的理智损失。
    private static func elapse(_ system: RuleSystem, _ s: GameState, _ hours: Int) throws -> (events: [GameEvent], text: String) {
        let to = s.hours + hours
        if to > Journey.maxHours { throw CocError("时间过得太久了") }
        let days = Journey.day(to) - Journey.day(s.hours)
        // 原因可能只有一组人知道，公开的记录里只写过了多久
        let note = "过了 \(Journey.span(hours))，现在是\(Journey.clock(to))"
        var events: [GameEvent] = [.time(TimeBody(hours: to, note: note))]
        var text = note
        if days > 0 {
            for t in DeskActions.tickDays(s, days) {
                events.append(t.event)
                text += "。\(t.note)"
            }
            if system == .coc7 {
                for seat in s.investigators {
                    guard let st = s.status[seat.id] else { continue }
                    events.append(.status(seatId: seat.id, set: StatusPatch(dayStartSan: st.san, sanLostToday: 0), note: ""))
                }
            }
        }
        return (events, text)
    }

    /// 写完之后，看看有没有到期的事。
    private static func dueText(_ s: GameState) -> String {
        let due = s.consequences.map(\.value).filter { Ledger.due(s, $0) }.map { "\n- \($0.id.prefix(8)) \(Ledger.line($0))" }
        let late = s.memories.map(\.value).filter { Memories.late($0, s.hours) }.map { "\n- \($0.id.prefix(8)) \(Memories.line($0))" }
        let first = due.isEmpty ? "" : "\n可以兑现的后果：\(due.joined())"
        let second = late.isEmpty ? "" : "\n已经过了期限：\(late.joined())"
        return first + second
    }

    private static func passTime(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let hours = try a.int("hours", 0, 24 * 365, fallback: 0)
        let days = try a.int("days", 0, 365, fallback: 0)
        let all = hours + days * Journey.dayHours
        if all == 0 { throw CocError("请写明过了几小时或几天") }
        if ctx.state().combat != nil { throw CocError("战斗中按轮计算，结束后再推进时间") }
        var text = ""
        try await ctx.update { (s: GameState) throws -> [GameEvent] in
            let made = try elapse(ctx.system, s, all)
            text = made.text
            return made.events
        }
        return text + dueText(ctx.state())
    }

    // MARK: - 路线图

    private static func findPlace(_ s: GameState, _ text: String) throws -> Posted<RegionPlace> {
        let n = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = s.places.first(where: { $0.value.id == n }) ?? s.places.first(where: { $0.value.name == n }) { return found }
        let all = s.places.map(\.value.name).joined(separator: "、")
        throw CocError("路线图上没有“\(text)”。已有：\(all.isEmpty ? "无" : all)")
    }

    private static func region(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let action = try a.choice("action", fallback: "place", "place", "route", "remove", "here")
        var text = ""
        try await ctx.update { (s: GameState) throws -> [GameEvent] in
            let made: (events: [GameEvent], text: String)
            switch action {
            case "place": made = try place(s, a)
            case "route": made = try route(s, a, tables: ctx.tables)
            case "remove": made = try remove(s, a)
            default:
                let at = try findPlace(s, try a.str("name")).value
                let note = "大家在\(at.name)"
                made = (s.hereId == at.id ? [] : arrival(s, at.id, note: note), note)
            }
            text = made.text
            return made.events
        }
        return text
    }

    private static func place(_ s: GameState, _ a: Args) throws -> (events: [GameEvent], text: String) {
        let name = try MemoryActions.limited(a, "name", 40)
        if name.isEmpty { throw CocError("请写明地点的名字") }
        let id = try a.str("id", fallback: "")
        let old = s.places.first { $0.value.id == id } ?? s.places.first { $0.value.name == name }
        if old == nil && s.places.count >= Ledger.maxCount { throw CocError("地点太多了，先移除用不到的") }
        var made = old?.value ?? RegionPlace(id: CocChars.newId(), name: name, game: s.story)
        made.name = name
        made.note = try MemoryActions.limited(a, "note", 200, fallback: old?.value.note ?? "")
        made.hidden = try a.bool("hidden", fallback: old?.value.hidden ?? false)
        var events: [GameEvent] = []
        // 由知道改为不知道：先让玩家那边的消失，连同通往那里的路
        if let old, old.vis != .kp, made.hidden {
            if s.hereId == old.value.id { throw CocError("大家正在这里，不能藏起来") }
            events.append(.place(PlaceBody(item: old.value, removed: true), vis: old.vis))
            for r in s.routes where r.vis != .kp && r.value.other(made.id) != nil {
                var way = r.value
                way.hidden = true
                events += conceal(r, way)
            }
        }
        events.append(.place(PlaceBody(item: made), vis: made.hidden ? .kp : .public))
        // 第一个地点就是大家现在所在的地方
        if s.hereId == nil && !made.hidden && s.split == nil { events.append(.travel(TravelBody(placeId: made.id))) }
        return (events, "已记下地点：\(made.name)")
    }

    /// 把玩家看得到的路改成只有 KP 知道。
    private static func conceal(_ old: Posted<RegionRoute>, _ next: RegionRoute) -> [GameEvent] {
        [.route(RouteBody(item: old.value, removed: true), vis: old.vis), .route(RouteBody(item: next), vis: .kp)]
    }

    private static func route(_ s: GameState, _ a: Args, tables: [RandomTable]) throws -> (events: [GameEvent], text: String) {
        let from = try findPlace(s, try a.str("name")).value
        let to = try findPlace(s, try a.str("to")).value
        if from.id == to.id { throw CocError("起点和终点不能是同一处") }
        let was = s.routes.first { $0.value.joins(from.id, to.id) }
        let table = try MemoryActions.limited(a, "table", 60, fallback: was?.value.table ?? "")
        if !table.isEmpty && !tables.contains(where: { $0.title == table || $0.id == table }) { throw CocError("桌上没有叫“\(table)”的随机表") }
        var way = was?.value ?? RegionRoute(id: CocChars.newId(), from: from.id, to: to.id, hours: 1, risk: 0, game: s.story)
        way.hours = try a.int("hours", 1, 24 * 60, fallback: was?.value.hours)
        way.risk = try a.int("risk", 0, 3, fallback: was?.value.risk ?? 0)
        way.table = table.isEmpty ? nil : table
        // 通往玩家不知道的地方，这条路也不能露出来
        let asked = try a.bool("hidden", fallback: was?.value.hidden ?? false)
        way.hidden = from.hidden || to.hidden || asked
        let text = "\(from.name)到\(to.name)：\(Journey.span(way.hours))，\(Journey.risk(way.risk))"
        if let was, was.vis != .kp, way.hidden { return (conceal(was, way), text) }
        return ([.route(RouteBody(item: way), vis: way.hidden ? .kp : .public)], text)
    }

    private static func remove(_ s: GameState, _ a: Args) throws -> (events: [GameEvent], text: String) {
        let gone = try findPlace(s, try a.str("name"))
        if a.has("to") {
            let to = try findPlace(s, try a.str("to")).value
            guard let r = s.routes.first(where: { $0.value.joins(gone.value.id, to.id) }) else { throw CocError("这两地之间没有路") }
            return ([.route(RouteBody(item: r.value, removed: true), vis: r.vis)], "已移除\(gone.value.name)到\(to.name)的路")
        }
        if s.hereId == gone.value.id { throw CocError("大家正在这里，不能移除") }
        var events: [GameEvent] = []
        for r in s.routes where r.value.other(gone.value.id) != nil {
            events.append(.route(RouteBody(item: r.value, removed: true), vis: r.vis))
        }
        events.append(.place(PlaceBody(item: gone.value, removed: true), vis: gone.vis))
        return (events, "已移除\(gone.value.name)")
    }

    // MARK: - 赶路

    /// 抵达时才公开新地点和实际走过的路，其他路线仍然保密。
    private static func arrival(_ s: GameState, _ id: String, route: RegionRoute? = nil, note: String) -> [GameEvent] {
        var events: [GameEvent] = []
        if var place = s.places.first(where: { $0.value.id == id })?.value, place.hidden {
            place.hidden = false
            events.append(.place(PlaceBody(item: place), vis: .public))
        }
        if var way = route, way.hidden {
            way.hidden = false
            events.append(.route(RouteBody(item: way), vis: .public))
        }
        events.append(.travel(TravelBody(placeId: id, note: note)))
        return events
    }

    private static func travel(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let s = ctx.state()
        if s.combat != nil { throw CocError("请先结束战斗再赶路") }
        if s.split != nil { throw CocError("分头行动时请用文字交代各自去哪，会合后再一起赶路") }
        let to = try findPlace(s, try a.str("to")).value
        guard let from = s.hereId else { throw CocError("还没有说明大家现在在哪，请先用 region here") }
        if from == to.id { throw CocError("大家已经在\(to.name)了") }
        guard let way = Journey.way(s.routes.map(\.value), from: from, to: to.id) else {
            throw CocError("没有通往\(to.name)的路，请先用 region route 补上")
        }
        var lines: [String] = []
        for step in way {
            let name = s.places.first { $0.value.id == step.to }?.value.name ?? ""
            let roll = try Dice.roll("1D6", rng: ctx.rng).total
            let met = roll <= step.route.risk
            var text = ""
            try await ctx.update { (now: GameState) throws -> [GameEvent] in
                let made = try elapse(ctx.system, now, step.route.hours)
                text = made.text
                // 走到一半遇上事情时，先停在路上
                return met ? made.events : made.events + arrival(now, step.to, route: step.route, note: "到了\(name)")
            }
            lines.append(text)
            if !met {
                lines.append("到了\(name)")
                continue
            }
            let what: String
            if let table = step.route.table, ctx.tables.contains(where: { $0.title == table || $0.id == table }) {
                what = try await DeskActions.run(ctx, name: "draw_table", Args(["table": .string(table), "hidden": .bool(true)]))
            } else {
                let pick = try Dice.roll("1D8", rng: ctx.rng).total
                what = Journey.encounters[pick - 1]
            }
            lines.append("快到\(name)的路上有遭遇（风险 \(step.route.risk)，掷出 \(roll)）：\(what)。请先演完这一段，再用 region here 写明到了\(name)；后面还有路要走时重新 travel")
            break
        }
        return lines.joined(separator: "\n") + dueText(ctx.state())
    }

    // MARK: - 休整

    private static func downtime(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str("character"))
        guard let card = seat.character else { throw CocError("座位没有角色卡") }
        let action = try a.choice("action", fallback: "rest", "rest", "work", "drop")
        let days = action == "drop" ? 0 : try a.int("days", 1, 365)
        let me = seat.displayName
        var text = ""
        try await ctx.update { (s: GameState) throws -> [GameEvent] in
            if s.combat != nil { throw CocError("请先结束战斗再安排休整") }
            guard let st = s.status[seat.id] else { throw CocError("\(me)已经离场") }
            let spent = s.spent[seat.id] ?? 0
            let name = action == "rest" ? "" : try MemoryActions.limited(a, "project", 60)
            let old = name.isEmpty ? nil : s.projects.first { $0.who == card.id && ($0.id == name || $0.name == name) }
            if action == "drop" {
                guard var gone = old else { throw CocError("没有这件事") }
                gone.need = 0
                text = "\(me)不再继续\(gone.name)"
                return [.downtime(DowntimeBody(seatId: seat.id, until: spent, item: gone, note: text))]
            }
            let free = Journey.freeDays(s, seat.id)
            // 同一段时间只能用一次，重复结算也不会多拿
            if days > free { throw CocError("\(me)只有 \(free) 天空闲。先用 pass_time 让时间过去，再安排这几天做什么") }
            let until = spent + days * Journey.dayHours
            if action == "rest" {
                let made = try recover(ctx, card, st, days)
                text = "\(me)：\(made.note)"
                return [.downtime(DowntimeBody(seatId: seat.id, until: until)), .status(seatId: seat.id, set: made.set, note: made.note)]
            }
            if name.isEmpty { throw CocError("请写明在做什么") }
            if old == nil && s.projects.count >= Ledger.maxCount { throw CocError("进行中的事太多了") }
            var made: Project
            if let old {
                made = old
            } else {
                made = Project(id: CocChars.newId(), who: card.id, name: name, need: try a.int("need", 1, 3650), game: s.story)
            }
            made.skill = try skill(ctx, card, st, try MemoryActions.limited(a, "skill", 40, fallback: old?.skill ?? ""))
            if made.finished { throw CocError("\(made.name)已经完成了") }
            made.done = min(made.need, made.done + days)
            text = "\(me)：\(made.name) \(made.done)/\(made.need) 天\(made.finished ? "，完成了" : "")"
            var events: [GameEvent] = [.downtime(DowntimeBody(seatId: seat.id, until: until, item: made, note: text))]
            if made.finished, let done = made.skill, !st.ticked.contains(done) {
                events.append(.status(seatId: seat.id, set: StatusPatch(ticked: st.ticked + [done]), note: "\(done)可以做成长检定"))
                text += "，结团时\(done)可以做成长检定"
            }
            return events
        }
        return text
    }

    /// 训练的技能，换成标准写法；没有填时为空。
    private static func skill(_ ctx: ActionContext, _ card: Character, _ st: Status, _ raw: String) throws -> String? {
        if raw.isEmpty { return nil }
        if ctx.system != .coc7 { throw CocError("只有 COC7 会给技能加成长标记，其他规则练成后请手动处理") }
        let v = Sheet.resolve(card, raw: raw, status: st)
        if v.kind != .skill { throw CocError("只能训练技能") }
        if Actions.noTick.contains(v.name) { throw CocError("\(v.name)不能靠训练提高") }
        return v.name
    }

    private static func recover(_ ctx: ActionContext, _ card: Character, _ st: Status, _ days: Int) throws -> (set: StatusPatch, note: String) {
        if ctx.system == .coc7 { return try Journey.heal(card, st, days: days, rng: ctx.rng) }
        if ctx.system != .cpred {
            let full = try RpgRules.rest(card, st, kind: "long", rng: ctx.rng)
            return (full.set, full.note)
        }
        var now = st
        for _ in 0..<days { now = try RpgRules.rest(card, now, kind: "day", rng: ctx.rng).set.applyTo(now) }
        if now.hp == st.hp { return (StatusPatch(), try RpgRules.rest(card, st, kind: "day", rng: ctx.rng).note) }
        return (StatusPatch.shown(now), "休养 \(days) 天，生命 \(st.hp) → \(now.hp)")
    }

    // MARK: - 据点

    private static func base(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let action = try a.choice("action", fallback: "set", "set", "remove", "store", "take", "guest", "leave")
        var text = ""
        try await ctx.update { (s: GameState) throws -> [GameEvent] in
            let only: String? = s.bases.count == 1 ? s.bases[0].value.name : nil
            let name = try MemoryActions.limited(a, "name", 40, fallback: only)
            let old = (s.bases.first { $0.value.id == name } ?? s.bases.first { $0.value.name == name })?.value
            if action == "set" {
                if name.isEmpty { throw CocError("请给据点起个名字") }
                if old == nil && s.bases.count >= 5 { throw CocError("最多 5 处据点") }
                let spot = try a.str("place", fallback: "").trimmingCharacters(in: .whitespacesAndNewlines)
                var made = old ?? HomeBase(id: CocChars.newId(), name: name, place: s.hereId ?? "", game: s.story)
                if a.has("place") { made.place = spot.isEmpty ? "" : try findPlace(s, spot).value.id }
                made.note = try MemoryActions.limited(a, "note", 300, fallback: old?.note ?? "")
                text = "据点\(old == nil ? "" : "已更新")：\(made.name)"
                return [.base(BaseBody(item: made, note: text))]
            }
            guard var home = old else { throw CocError("没有叫“\(name)”的据点") }
            switch action {
            case "remove":
                if !home.items.isEmpty { throw CocError("里面还放着东西，请先取走") }
                text = "不再使用据点：\(home.name)"
                return [.base(BaseBody(item: home, removed: true, note: text))]

            case "guest", "leave":
                let come = action == "guest"
                let who = try MemoryActions.limited(a, "who", 40)
                if who.isEmpty { throw CocError("请写明是谁") }
                if home.people.contains(who) == come { throw CocError(come ? "\(who)已经在这里了" : "\(who)不在这里") }
                if come && home.people.count >= 30 { throw CocError("住不下了") }
                if come { home.people.append(who) } else { home.people.removeAll { $0 == who } }
                text = come ? "\(who)住进了\(home.name)" : "\(who)离开了\(home.name)"
                return [.base(BaseBody(item: home, note: text))]

            default:
                // 人得在那里，才能存取东西
                let seat = try Actions.findSeat(s, name: try a.str("character"))
                if s.split != nil { throw CocError("分头行动时不能动据点里的东西，会合后再整理") }
                if !home.place.isEmpty && s.hereId != home.place { throw CocError("大家不在\(home.name)，到了那里才能存取东西") }
                guard let st = s.status[seat.id] else { throw CocError("\(seat.displayName)已经离场") }
                let count = try a.optInt("count", 1, Backpack.maxCount)
                let item = try a.str("item")
                let store = action == "store"
                let from = store ? st.held : home.items
                let moved = try Backpack.take(from, id: try Backpack.find(from, item).id, count: count)
                let into = try Backpack.put(store ? home.items : st.held, moved.taken)
                let mine = store ? moved.left : into
                home.items = store ? into : moved.left
                let what = Backpack.names(moved.taken)
                text = store ? "\(seat.displayName)把\(what)放进了\(home.name)" : "\(seat.displayName)从\(home.name)取走了\(what)"
                return [.status(seatId: seat.id, set: StatusPatch().carrying(st, mine), note: ""), .base(BaseBody(item: home, note: text))]
            }
        }
        return text
    }
}
