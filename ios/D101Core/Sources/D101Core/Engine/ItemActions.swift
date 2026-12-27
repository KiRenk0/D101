import Foundation

/// 物品的增减、转交和整理，各规则通用。
enum ItemActions {
    /// 按物品名增减，返回新的补丁和说明。找不到要移除的物品时抛出。
    static func change(_ st: Status, _ set: StatusPatch, add: [String], del: [String]) throws -> (StatusPatch, [String]) {
        if add.isEmpty && del.isEmpty { return (set, []) }
        let r = try Backpack.remove(st.held, del)
        let list = try Backpack.add(r.list, add)
        var notes: [String] = []
        if !add.isEmpty { notes.append("获得：\(add.joined(separator: "、"))") }
        if !r.removed.isEmpty { notes.append("失去：\(r.removed.joined(separator: "、"))") }
        return (set.carrying(st, list), notes)
    }

    /// 不在跑团时整理角色卡上的物品，规则与局内相同。
    static func onCard(_ card: Character, _ m: ItemMsg) async throws -> Character {
        let id = "card"
        let seat = Seat(id: id, name: card.name, character: card)
        var log: [GameEvent] = []
        let ctx = ActionContext(
            state: { GameLog.replay(base: [seat], log: log) },
            emit: { log.append(contentsOf: $0) },
            system: card.system
        )
        _ = try await move(ctx, Args(m.toArgs(seatId: id)))
        guard let s = GameLog.replay(base: [seat], log: log).status[id] else { return card }
        var next = card
        next.items = s.items
        next.bag = s.bag
        return next
    }

    /// 使用、丢弃、转交、存取公共物品、装备和放进容器。
    /// 全部在写入时按最新状态计算，几个人同时操作也不会多出或丢失物品。
    static func move(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let who = try Actions.findSeat(ctx.state(), name: try a.str(a.has("character") ? "character" : "investigator"))
        let action = try a.choice("action", fallback: "", "use", "drop", "give", "stash", "take", "equip", "unequip", "store", "add", "edit", "discard")
        let text = try a.str("item")
        let count = try a.optInt("count", 1, Backpack.maxCount)
        let to: Seat? = try action == "give" ? Actions.findSeat(ctx.state(), name: a.str("to")) : nil
        if let to, to.id == who.id { throw CocError("不能转交给自己") }
        let secret = try a.bool("secret")
        let box = try a.str("container", fallback: "")
        let me = who.displayName
        var result = ""

        try await ctx.update { (s: GameState) throws -> [GameEvent] in
            guard let st = s.status[who.id] else { throw CocError("\(me)已经离场") }
            let held = st.held
            // 公共物品的清单人人看得到，分头时改动会让另一组知道这边的事
            if s.split != nil && ["stash", "take", "discard"].contains(action) { throw CocError("分头行动时不能动公共物品，会合后再整理") }
            func mine(_ list: [BagItem], _ note: String, vis: Visibility = .public) -> GameEvent {
                GameEvent.status(seatId: who.id, set: StatusPatch().carrying(st, list), note: note, vis: vis)
            }
            switch action {
            case "use":
                let x = try Backpack.find(held, text)
                if Backpack.kindOf(ctx.system, x) != .consumable {
                    result = "\(me)使用了\(x.name)"
                    return [GameEvent.status(seatId: who.id, set: StatusPatch(), note: "使用 \(x.name)")]
                }
                let r = try Backpack.take(held, id: x.id, count: count ?? 1)
                let left = x.count - r.taken[0].count
                let used = Backpack.names(r.taken)
                result = "\(me)使用了\(used)，\(left > 0 ? "还剩 \(left)" : "已经用完")"
                return [mine(r.left, "使用 \(used)（\(left > 0 ? "剩 \(left)" : "已用完")）")]

            case "drop":
                let r = try Backpack.take(held, id: try Backpack.find(held, text).id, count: count)
                result = "\(me)丢下了\(Backpack.names(r.taken))"
                return [mine(r.left, "丢弃 \(Backpack.names(r.taken))")]

            case "give":
                guard let to, let other = s.status[to.id] else { throw CocError("对方已经离场") }
                if !s.together(who.id, to.id) { throw CocError("\(to.displayName)不在这里，会合后才能转交") }
                let r = try Backpack.take(held, id: try Backpack.find(held, text).id, count: count)
                let theirs = try Backpack.put(other.held, r.taken)
                let vis: Visibility = secret ? .seats([who.id, to.id]) : .public
                result = "\(me)把\(Backpack.names(r.taken))交给了\(to.displayName)"
                return [
                    mine(r.left, "把 \(Backpack.names(r.taken)) 交给\(to.displayName)", vis: vis),
                    GameEvent.status(seatId: to.id, set: StatusPatch().carrying(other, theirs), note: "", vis: vis),
                ]

            case "stash":
                let r = try Backpack.take(held, id: try Backpack.find(held, text).id, count: count)
                let stash = try Backpack.put(s.stash, r.taken)
                result = "\(me)把\(Backpack.names(r.taken))放进了公共物品"
                return [mine(r.left, ""), GameEvent.stash(items: stash, note: "\(me)放入 \(Backpack.names(r.taken))")]

            case "take":
                let r = try Backpack.take(s.stash, id: try Backpack.find(s.stash, text).id, count: count)
                let next = try Backpack.put(held, r.taken)
                result = "\(me)从公共物品里取走了\(Backpack.names(r.taken))"
                return [mine(next, ""), GameEvent.stash(items: r.left, note: "\(me)取走 \(Backpack.names(r.taken))")]

            case "discard":
                let r = try Backpack.take(s.stash, id: try Backpack.find(s.stash, text).id, count: count)
                result = "公共物品里的\(Backpack.names(r.taken))已移除"
                return [GameEvent.stash(items: r.left, note: "移除 \(Backpack.names(r.taken))")]

            case "equip", "unequip":
                let on = action == "equip"
                let x = try Backpack.find(held, text)
                result = "\(me)\(on ? "装备了" : "收起了")\(x.name)"
                if x.equipped == on { return [] }
                let list = held.map { y -> BagItem in
                    guard y.id == x.id else { return y }
                    var z = y
                    z.equipped = on
                    // 装备中的东西总是拿在外面
                    if on { z.inside = nil }
                    return z
                }
                return [mine(list, "\(on ? "装备" : "收起") \(x.name)")]

            case "store":
                let x = try Backpack.find(held, text)
                let into: BagItem? = try box.isEmpty ? nil : Backpack.find(held, box)
                result = into.map { "\(me)把\(x.name)放进了\($0.name)" } ?? "\(me)取出了\(x.name)"
                return [mine(try Backpack.store(ctx.system, held, id: x.id, box: into?.id, count: count), "")]

            case "add":
                let label = (count ?? 1) > 1 ? "\(text)×\(count!)" : text
                result = "\(me)获得\(text)"
                return [mine(try Backpack.add(held, [count.map { "\(text)×\($0)" } ?? text]), "获得：\(label)")]

            default:
                guard let x = held.first(where: { $0.id == text }) else { throw CocError("这件物品已经不在背包里了") }
                guard let kind = BagKind(rawValue: try a.str("kind", fallback: x.kind.rawValue).lowercased()) else { throw CocError("没有这种物品分类") }
                let note = try a.str("note", fallback: x.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var next = x
                next.name = try a.str("name", fallback: x.name).trimmingCharacters(in: .whitespacesAndNewlines)
                next.count = count ?? x.count
                next.kind = kind
                next.note = note.isEmpty ? nil : note
                next.weight = try a.number("weight", fallback: x.weight)
                next.capacity = try a.number("capacity", fallback: x.capacity)
                next.container = try a.bool("is_container", fallback: x.container)
                if next.container { next.inside = nil }
                if !Backpack.valid(next) { throw CocError("物品的名称、数量、重量或说明不合要求") }
                result = "已修改\(next.name)"
                let edited = next
                let list = held.map { y -> BagItem in
                    if y.id == x.id { return edited }
                    guard !edited.container, y.inside == x.id else { return y }
                    var z = y
                    z.inside = nil
                    return z
                }
                let changed = x.name != edited.name || x.count != edited.count
                return [mine(list, changed ? "（手动修正）\(Backpack.format(x)) 改为 \(Backpack.format(edited))" : "")]
            }
        }
        return result
    }
}
