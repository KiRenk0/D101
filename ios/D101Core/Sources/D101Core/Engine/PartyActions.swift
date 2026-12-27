import Foundation

/// 分头行动：分组、切换镜头、会合。各规则通用。
enum PartyActions {
    static let name = "split_party"

    static let tool: ToolDef? = {
        try? JsonCodec.decode(ToolDef.self, from: GameData.text("tool-split.json"))
    }()

    static func run(_ ctx: ActionContext, _ a: Args, fromModel: Bool) async throws -> String {
        let action = try a.choice("action", fallback: "", "split", "focus", "join")
        if action == "join" { return try await join(ctx) }
        var text = ""
        try await ctx.update { s in
            func who(_ id: String) -> String { s.seat(id)?.displayName ?? id }
            func human(_ g: PartyGroup) -> Bool { g.seats.contains { s.seat($0)?.control != .ai } }
            let groups: [PartyGroup]
            if action == "split" {
                groups = try divide(s, a)
            } else {
                guard let now = s.split else { throw CocError("现在没有分头行动，请先用 split 分组") }
                if s.combat != nil { throw CocError("请先结束这边的战斗，再切换镜头") }
                groups = now.groups
            }
            let to = try a.str("to", fallback: "").trimmingCharacters(in: .whitespacesAndNewlines)
            let focus: PartyGroup
            if !to.isEmpty {
                focus = try pick(s, groups, to)
            } else if action == "focus" {
                throw CocError("请写明镜头切到哪一组")
            } else {
                focus = groups.first(where: human) ?? groups[0]
            }
            if fromModel && !human(focus) && groups.contains(where: human) {
                throw CocError("“\(focus.title)”里没有真人玩家，不用单独切过去，会合时再交代")
            }
            var made = SplitBody(groups: groups, focus: focus.id)
            made.note = action == "split" ? "分头行动：\(Party.describe(made, who: who))" : "镜头切到\(focus.title)"
            text = "\(made.note)。镜头在\(focus.title)（\(focus.seats.map(who).joined(separator: "、"))），接下来写的只有这一组看得到"
            return action == "focus" && s.split?.focus == focus.id ? [] : [.split(made)]
        }
        return text
    }

    /// 读取并检查分组：每名角色都要分到且只分到一组。
    private static func divide(_ s: GameState, _ a: Args) throws -> [PartyGroup] {
        if s.combat != nil { throw CocError("请先结束战斗，再分头行动") }
        var groups: [PartyGroup] = []
        for (i, g) in try a.objects("groups").enumerated() {
            var seats: [String] = []
            for name in try g.list("members") {
                let id = try Actions.findSeat(s, name: name).id
                if !seats.contains(id) { seats.append(id) }
            }
            groups.append(PartyGroup(id: "g\(i + 1)", title: try g.str("title").trimmingCharacters(in: .whitespacesAndNewlines), seats: seats))
        }
        if !(2...4).contains(groups.count) || groups.contains(where: { $0.seats.isEmpty }) { throw CocError("请分成 2–4 组，每组至少一人") }
        if groups.contains(where: { $0.title.isEmpty || $0.title.count > 30 }) || Set(groups.map(\.title)).count < groups.count {
            throw CocError("每组要有不同的名字，最多 30 字")
        }
        let all = groups.flatMap(\.seats)
        if Set(all).count < all.count { throw CocError("同一名角色不能同时在两组") }
        let left = s.investigators.filter { !all.contains($0.id) }.map(\.displayName)
        if !left.isEmpty { throw CocError("还没有分组：\(left.joined(separator: "、"))") }
        return groups
    }

    /// 按编号、组名或其中一名角色找到那一组。
    private static func pick(_ s: GameState, _ groups: [PartyGroup], _ to: String) throws -> PartyGroup {
        if let exact = groups.first(where: { $0.id == to || $0.title == to }) { return exact }
        let seat = try Actions.findSeat(s, name: to)
        guard let found = groups.first(where: { $0.seats.contains(seat.id) }) else { throw CocError("没有叫“\(to)”的组") }
        return found
    }

    private static func join(_ ctx: ActionContext) async throws -> String {
        try await ctx.update { s in
            if s.split == nil { throw CocError("现在没有分头行动") }
            if s.combat != nil { throw CocError("请先结束这边的战斗，再会合") }
            return [.split(SplitBody(groups: [], focus: "", note: "大家会合了"))]
        }
        // 分开期间各组的伤势等没有告诉对方，现在补上
        try await ctx.update { s in
            s.investigators.compactMap { seat -> GameEvent? in
                guard let st = s.status[seat.id] else { return nil }
                return .status(seatId: seat.id, set: StatusPatch.shown(st), note: "")
            }
        }
        return "已经会合，之后的内容所有人都能看到。请用 set_scene 说明会合的地点。各组经历过什么由玩家自己决定要不要说，不要替玩家讲出来"
    }
}
