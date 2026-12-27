import Foundation

/// 先问清再掷骰的裁定，以及本桌的规矩。各规则通用。
enum RulingActions {
    static let maxHouseRules = 50
    /// 后两个只给界面用，不给模型看。
    static let names: Set<String> = ["offer_ruling", "answer_ruling", "house_rule"]

    private static let tools: [String: ToolDef] = {
        (try? JsonCodec.decode([String: ToolDef].self, from: GameData.text("tool-ruling.json"))) ?? [:]
    }()

    /// 每种规则的检定参数不同，各有一份。
    static func tool(_ s: RuleSystem) -> ToolDef? { tools[s.rawValue] }

    static func run(_ ctx: ActionContext, name: String, _ a: Args) async throws -> String {
        switch name {
        case "offer_ruling": return try await offer(ctx, a)
        case "answer_ruling": return try await answer(ctx, a)
        default: return try await houseRule(ctx, a)
        }
    }

    private static func limited(_ a: Args, _ key: String, _ max: Int, fallback: String? = nil) throws -> String {
        let t = try a.str(key, fallback: fallback).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > max { throw CocError("参数不正确：\(key) 最多 \(max) 字") }
        return t
    }

    // MARK: - 裁定

    /// 给玩家看的检定说明。目标值不写，暗骰只说由主持人掷。
    private static func checkText(_ ctx: ActionContext, _ seat: Seat, _ a: Args) throws -> String {
        let coc = ctx.system == .coc7
        var name = try a.str(coc ? "skill" : "name", fallback: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "" }
        guard let card = seat.character else { throw CocError("座位没有角色卡") }
        let st = ctx.state().status[seat.id] ?? Status.initial(card)
        var marks: [String] = []
        if coc {
            name = Sheet.resolve(card, raw: name, status: st).name
            let difficulty = try a.difficulty
            let bonus = try a.bonus
            if difficulty != .regular { marks.append(Rules.name(difficulty)) }
            if bonus != 0 { marks.append("\(bonus > 0 ? "奖励" : "惩罚")骰\(abs(bonus))") }
        } else {
            name = try RpgRules.resolve(card, name, status: st).name
            switch ctx.system {
            case .dnd5e:
                _ = try a.int("dc", 1, 40)
                let mode = try a.int("advantage", -1, 1, fallback: 0)
                if mode != 0 { marks.append(mode > 0 ? "优势" : "劣势") }
            case .cpred:
                _ = try a.int("dv", 1, 60)
                _ = try a.int("luck", 0, 10, fallback: 0)
            default:
                _ = try Dice.range(try RpgActions.freeRoll(ctx, a).dice)
            }
            _ = try a.int("modifier", -999, 999, fallback: 0)
        }
        if try a.bool("hidden") { return "由主持人暗中掷骰" }
        return marks.isEmpty ? name : "\(name)（\(marks.joined(separator: "，"))）"
    }

    private static func offer(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str(ctx.system == .coc7 ? "investigator" : "character"))
        if seat.control == .ai { throw CocError("\(seat.displayName)由 AI 扮演，不用征求同意，直接裁定") }
        let goal = try limited(a, "goal", 200)
        if goal.isEmpty { throw CocError("请写明玩家想达到什么") }
        let risk = try limited(a, "risk", 300, fallback: "")
        let fail = try limited(a, "fail", 500, fallback: "")
        // 名称、难度有误时现在就报错，不要等玩家答应了才发现
        let check = try checkText(ctx, seat, a)
        if check.isEmpty && risk.isEmpty { throw CocError("既不用掷骰也没有代价时，直接叙述结果即可") }
        var roll: [String: JsonValue]?
        if !check.isEmpty {
            let spoken: Set<String> = ["investigator", "character", "goal", "risk", "fail", "reason"]
            roll = a.o.filter { !spoken.contains($0.key) }
        }
        let id = CocChars.newId()
        try await ctx.emit([
            .ruling(RulingBody(rulingId: id, seatId: seat.id, goal: goal, check: check, risk: risk)),
            .rulingNote(RulingNoteBody(rulingId: id, roll: roll, fail: fail)),
        ])
        return "已经向\(seat.displayName)说明，等待决定"
    }

    private struct Answered {
        let ruling: RulingBody
        let note: RulingNoteBody?
        let seat: Seat
        let helper: Seat?
    }

    private static func answer(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let id = try a.str("ruling")
        guard let choice = RulingChoice(rawValue: try a.str("choice").lowercased()) else { throw CocError("没有这个选择") }
        var made: Answered?
        try await ctx.update { s in
            guard let ruling = s.rulings.first(where: { $0.body.rulingId == id })?.body else { throw CocError("这次裁定已经过去了") }
            let seat = try Actions.findSeat(s, name: ruling.seatId)
            let by = try a.str("seat")
            if by != seat.id && by != Seat.kp { throw CocError("由\(seat.displayName)的玩家决定") }
            var helper: Seat?
            if choice == .help {
                let found = try Actions.findSeat(s, name: try a.str("helper"))
                if found.id == seat.id { throw CocError("请选择另一个人帮忙") }
                if !s.together(seat.id, found.id) { throw CocError("\(found.displayName)不在这里，会合后才能帮忙") }
                helper = found
            }
            made = Answered(ruling: ruling, note: s.rulingNotes[id], seat: seat, helper: helper)
            return [.rulingAnswer(RulingAnswerBody(rulingId: id, seatId: seat.id, choice: choice, helper: helper?.id))]
        }
        guard let done = made else { throw CocError("这次裁定已经过去了") }
        let me = done.seat.displayName
        let goal = done.ruling.goal
        switch choice {
        case .drop:
            return "\(me)决定不这样做。"
        case .help:
            return "\(me)想请\(done.helper?.displayName ?? "")帮忙：\(goal)。合适就按规则给予加成，再用 offer_ruling 重新说明；不合适就说明原因。"
        case .`do`:
            let known = done.note?.fail ?? ""
            let fail = known.isEmpty ? "" : "\n事先定好的失败后果（失败时才用，不要照念）：\(known)"
            guard var args = done.note?.roll else {
                let risk = done.ruling.risk.isEmpty ? "" : "代价：\(done.ruling.risk)"
                return "\(me)接受代价照做：\(goal)。不用掷骰，直接叙述结果。\(risk)\(fail)"
            }
            args[ctx.system == .coc7 ? "investigator" : "character"] = .string(done.seat.id)
            args["reason"] = .string(goal)
            let result = try await Actions.runRules(ctx, "request_check", Args(args))
            return "\(me)决定照做，结果如下，请直接叙述，不要再要求同一次检定。\n\(result)\(fail)"
        }
    }

    // MARK: - 桌规

    private static func houseRule(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let remove = try a.bool("remove")
        let id = try a.str("id", fallback: "")
        let text = remove ? "" : try limited(a, "text", 300)
        if !remove && text.isEmpty { throw CocError("请先写下这条规矩") }
        try await ctx.update { s in
            let old = id.isEmpty ? nil : s.houseRules.first { $0.ruleId == id }
            if !id.isEmpty && old == nil { throw CocError("这条规矩已经删掉了") }
            if remove {
                guard var gone = old else { throw CocError("请指定要删掉哪一条") }
                gone.removed = true
                return [.houseRule(gone)]
            }
            if old?.text == text { return [] }
            if s.houseRules.contains(where: { $0.text == text }) { throw CocError("已经有同样的规矩了") }
            if old == nil && s.houseRules.count >= maxHouseRules { throw CocError("最多记 \(maxHouseRules) 条，先删掉用不到的") }
            return [.houseRule(HouseRuleBody(ruleId: old?.ruleId ?? CocChars.newId(), text: text))]
        }
        return remove ? "已删掉" : "已记下：\(text)"
    }
}
