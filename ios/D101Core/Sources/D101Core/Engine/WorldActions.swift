import Foundation

/// 长期后果和势力口碑，各规则通用。
enum WorldActions {
    static let names: Set<String> = ["consequence", "standing"]

    static let tools: [ToolDef] = {
        (try? JsonCodec.decode([ToolDef].self, from: GameData.text("tool-world.json"))) ?? []
    }()

    static func run(_ ctx: ActionContext, name: String, _ a: Args, fromModel: Bool) async throws -> String {
        if name == "consequence" { return try await consequence(ctx, a) }
        return try await standing(ctx, a, fromModel: fromModel)
    }

    // MARK: - 后果

    private static func consequence(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let action = try a.choice("action", fallback: "add", "add", "edit", "done", "cancel")
        var text = ""
        try await ctx.update { s in
            if action == "add" {
                if s.consequences.filter({ !$0.value.done }).count >= Ledger.maxCount { throw CocError("还没兑现的后果太多了，先兑现或取消几条") }
                let made = try write(s, a, nil)
                text = "已记下：\(Ledger.line(made))"
                return [.consequence(ConsequenceBody(item: made))]
            }
            let id = try a.str("id").trimmingCharacters(in: .whitespacesAndNewlines)
            let found = s.consequences.filter { MemoryActions.sameId($0.value.id, id) }
            guard found.count == 1, var item = found.first?.value else { throw CocError("找不到这条后果") }
            switch action {
            case "cancel":
                text = "已取消：\(item.effect)"
                return [.consequence(ConsequenceBody(item: item, removed: true))]
            case "done":
                text = "已兑现：\(item.effect)"
                item.done = true
                return [.consequence(ConsequenceBody(item: item))]
            default:
                let made = try write(s, a, item)
                text = "已记下：\(Ledger.line(made))"
                return [.consequence(ConsequenceBody(item: made))]
            }
        }
        return text
    }

    private static func write(_ s: GameState, _ a: Args, _ was: Consequence?) throws -> Consequence {
        let cause = try MemoryActions.limited(a, "cause", 200, fallback: was?.cause)
        let effect = try MemoryActions.limited(a, "effect", 300, fallback: was?.effect)
        if cause.isEmpty || effect.isEmpty { throw CocError("请写明起因和之后会怎样") }
        let before: String
        switch was?.when ?? .later {
        case .later: before = "later"
        case .scene: before = "scene"
        case .nextGame: before = "next_game"
        case .day: before = "day"
        }
        let when: ConsequenceWhen
        switch try a.choice("when", fallback: before, "later", "scene", "next_game", "day") {
        case "scene": when = .scene
        case "next_game": when = .nextGame
        case "day": when = .day
        default: when = .later
        }
        let at = when == .scene ? try MemoryActions.limited(a, "at", 60, fallback: was?.at ?? "") : ""
        if when == .scene && at.isEmpty { throw CocError("请写明到哪个地点时兑现") }
        var day: Int?
        if when == .day {
            day = was?.day
            if day == nil || a.has("after_days") { day = Journey.day(s.hours) + (try a.int("after_days", 1, 3650)) }
        }
        return Consequence(
            id: was?.id ?? CocChars.newId(), cause: cause, effect: effect,
            knows: try MemoryActions.limited(a, "knows", 200, fallback: was?.knows ?? ""),
            when: when, at: at.isEmpty ? nil : at, day: day, done: was?.done ?? false, game: was == nil ? s.story : was?.game
        )
    }

    // MARK: - 口碑

    private static func standing(_ ctx: ActionContext, _ a: Args, fromModel: Bool) async throws -> String {
        let name = try MemoryActions.limited(a, "who", 60)
        if name.isEmpty { throw CocError("请写明是谁的态度") }
        let remove = try a.bool("remove")
        if remove && fromModel { throw CocError("口碑由真人删除，你只能改变态度") }
        var text = ""
        try await ctx.update { s in
            let place = try MemoryActions.limited(a, "place", 60, fallback: "")
            let old = s.standings.first { $0.value.id == name }
                ?? s.standings.first { $0.value.name == name && (place.isEmpty || $0.value.place == place) }
            if remove {
                guard let old else { throw CocError("找不到这条口碑") }
                text = "已删掉"
                return [.standing(StandingBody(item: old.value, removed: true), vis: old.vis)]
            }
            // 没听说过这件事的人，态度不会凭空改变
            let heard = try MemoryActions.limited(a, "heard", 100)
            let reason = try MemoryActions.limited(a, "reason", 200)
            let change = try a.int("change", -2, 2)
            if heard.isEmpty { throw CocError("请写明对方是怎么知道这件事的；还不知道时先用 consequence 记下") }
            if reason.isEmpty { throw CocError("请写明原因") }
            if old == nil && s.standings.count >= Ledger.maxCount { throw CocError("口碑条目太多了，先删掉用不到的") }
            var next = old?.value ?? Standing(id: CocChars.newId(), name: name, level: 0, place: place, game: s.story)
            let wasShown = next.shown
            next.level = max(-3, min(3, next.level + change))
            if try a.bool("shown") { next.shown = true }
            if !place.isEmpty { next.place = place }
            // 由隐藏转为公开时，不把此前的保密原因随公开事件发出去
            if !wasShown && next.shown { next.reasons = [] }
            next.reasons = Array((next.reasons + ["\(reason)（\(heard)）"]).suffix(Ledger.keepReasons))
            text = "\(next.name)对你们的态度：\(Ledger.attitude(next.level))"
            return [.standing(StandingBody(item: next, note: next.shown ? text : ""), vis: next.shown ? .public : .kp)]
        }
        return text
    }

    // MARK: - 换场景

    /// 切换场景，推进没人管的事，并提醒可以兑现的后果。
    static func setScene(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let title = try a.str("title")
        let desc = try a.str("description", fallback: "")
        let time = try a.str("time", fallback: "")
        // 开场不算换场景
        let opening = ctx.state().sceneNow == nil
        try await ctx.emit([.scene(title: title, description: desc, time: time.isEmpty ? nil : time)])
        let ticks = opening ? [] : DeskActions.tickScene(ctx.state())
        if !ticks.isEmpty { try await ctx.emit(ticks.map(\.event)) }
        let now = ctx.state()
        let due = now.consequences.map(\.value).filter { Ledger.due(now, $0) }.map { "\n- \($0.id.prefix(8)) \(Ledger.line($0))" }
        let moved = ticks.map { "。\($0.note)" }.joined()
        return "场景已切换为“\(title)”\(moved)\(due.isEmpty ? "" : "\n可以兑现的后果：\(due.joined())")"
    }
}
