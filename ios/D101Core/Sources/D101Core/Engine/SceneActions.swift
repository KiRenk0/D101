import Foundation

/// 能动手的物件、光、声响和互相配合。各规则通用，没有地图时也能用。
enum SceneActions {
    static let names: Set<String> = ["prop", "set_light", "noise", "assist"]

    static let tools: [ToolDef] = {
        (try? JsonCodec.decode([ToolDef].self, from: GameData.text("tool-scene.json"))) ?? []
    }()

    static func run(_ ctx: ActionContext, name: String, _ a: Args) async throws -> String {
        switch name {
        case "prop": return try await prop(ctx, a)
        case "set_light": return try await setLight(ctx, a)
        case "noise": return try await noise(ctx, a)
        default: return try await assist(ctx, a)
        }
    }

    // MARK: - 物件

    private static func prop(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let name = try MemoryActions.limited(a, "name", 60)
        if name.isEmpty { throw CocError("请写明是什么东西") }
        let remove = try a.bool("remove")
        let hidden: Bool? = try a.has("hidden") ? a.bool("hidden") : nil
        var text = ""
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            // 分头行动时不动全队共用的地图，改记成场景里的
            if game.split == nil, let old = game.board {
                // 人物拿起或放下光源
                if let person = old.tokens.first(where: { $0.prop == nil && ($0.id == name || $0.name == name) }) {
                    let made = try carry(old, person, a)
                    text = made.text
                    return [made.event]
                }
                let token = old.tokens.first { $0.prop != nil && ($0.id == name || $0.name == name) }
                if remove, let token {
                    text = "\(token.name)已经不在了"
                    var s = old
                    s.tokens.removeAll { $0.id == token.id }
                    return [s.look().since(old, note: seen(old, token) ? text : nil, detail: "移除 \(token.name)")]
                }
                if !remove && (token != nil || a.has("at")) {
                    let made = try place(old, token, name: name, hidden: hidden, a)
                    text = made.text
                    return [made.event]
                }
            }
            let spot = game.sceneNow?.title ?? ""
            let was = game.props.first { $0.value.id == name || ($0.value.name == name && $0.value.place == spot) }
            if remove {
                guard let was else { throw CocError("这里没有记过“\(name)”") }
                text = "\(was.value.name)已经不在了"
                return [.prop(PropBody(prop: was.value, removed: true), vis: was.vis)]
            }
            if was == nil && game.props.count >= 100 { throw CocError("记下的物件太多了，先移除用不到的") }
            let made = SceneProp(
                id: was?.value.id ?? CocChars.newId(), name: was?.value.name ?? name, place: spot,
                state: try MemoryActions.limited(a, "state", 40, fallback: was?.value.state ?? "")
            )
            text = made.line
            let before: Visibility = was?.vis ?? .public
            var vis = before
            if let hidden { vis = hidden ? .kp : .public }
            // 只改了玩家能不能看到时也要写下来
            if let was, was.value == made, (vis == .kp) == (before == .kp) { return [] }
            // 由看得见改为藏起来：先让玩家那边的消失
            if let was, was.vis != .kp, vis == .kp { return [.prop(PropBody(prop: was.value, removed: true), vis: was.vis), .prop(PropBody(prop: made), vis: vis)] }
            return [.prop(PropBody(prop: made), vis: vis)]
        }
        return text
    }

    private static func carry(_ old: MapState, _ person: MapToken, _ a: Args) throws -> (event: GameEvent, text: String) {
        if !a.has("light") { throw CocError("“\(person.name)”是人物，不是物件；只能用 light 说明拿着多亮的光源") }
        let held = try a.int("light", 0, 60)
        let text = held > 0 ? "\(person.name)拿着光源，照亮 \(held) 格" : "\(person.name)没有光源了"
        var next = person
        next.light = held > 0 ? held : nil
        return (MapActions.with(old, next).look().since(old, detail: text), text)
    }

    /// 放到地图上，或修改已经在地图上的。
    private static func place(_ old: MapState, _ token: MapToken?, name: String, hidden: Bool?, _ a: Args) throws -> (event: GameEvent, text: String) {
        var t = token ?? MapToken(id: MapActions.tokenId(old, name), name: name)
        let was = t.prop ?? MapProp()
        let block = PropBlock(rawValue: try a.choice("blocks", fallback: was.block.rawValue, "none", "move", "sight")) ?? .clear
        let state = try MemoryActions.limited(a, "state", 40, fallback: was.state)
        t.prop = MapProp(block: block, state: state)
        if let light = try a.optInt("light", 0, 60) { t.light = light > 0 ? light : nil }
        if let hidden { t.hidden = hidden }
        let at = try a.has("at") ? MapActions.spot(old, a.str("at")) : t.at
        if !MapActions.fits(old, MapGrid(old.map), at, t.side, except: t.id, flat: block == .clear) {
            throw CocError("\(name)不能放在 \(at)：那里有墙、障碍或别的棋子")
        }
        t.x = at.x
        t.y = at.y
        var s = old
        if token == nil { s.tokens.append(t) } else { s = MapActions.with(s, t) }
        s = s.look()
        let about = MapRules.propText(t)
        let text = "\(t.name)在 \(at)\(about.isEmpty ? "" : "（\(about)）")"
        let from = token?.at
        // 玩家看得见时才写进公开的记录；刚藏起来的也不写
        var note: String?
        if !t.hidden && (seen(s, t) || (token.map { seen(old, $0) } ?? false)) {
            let moved = from != nil && from != at
            note = "\(t.name)\(!state.isEmpty ? "：\(state)" : (moved ? "被挪动了" : ""))"
        }
        let detail: String
        if let from { detail = from == at ? text : "\(text)（原在 \(from)）" } else { detail = "放置 \(text)" }
        return (s.since(old, note: note, detail: detail), text)
    }

    /// 玩家眼下看得见这枚棋子
    private static func seen(_ s: MapState, _ t: MapToken) -> Bool { !t.hidden && t.cells.contains { s.isVisible($0) } }

    // MARK: - 光与声

    private static func setLight(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let dark = try a.bool("dark")
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            if game.split != nil { throw CocError("分头行动时不能改动共用的地图，请用文字描述明暗") }
            guard let old = game.board else { throw CocError("没有展开地图时，直接用文字描述明暗即可") }
            if old.map.dark == dark { return [] }
            var s = old
            s.map.dark = dark
            return [s.look().since(old, note: dark ? "四周暗了下来" : "四周亮了起来")]
        }
        return dark ? "已经变暗：只有光源照到的地方和身边一格看得清" : "已经变亮"
    }

    /// 一声响动谁听得到。只告诉主持人，由主持人决定反应。
    private static func noise(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let what = try MemoryActions.limited(a, "what", 100)
        let reach: Int
        switch try a.choice("loud", fallback: "normal", "quiet", "normal", "loud") {
        case "quiet": reach = 3
        case "loud": reach = 30
        default: reach = 10
        }
        let alarm = try a.str("alarm", fallback: "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 先核对声源，免得坐标写错后重试时把警戒推进两次。
        let game = ctx.state()
        let board = game.split == nil && a.has("at") ? game.board : nil
        let origin = try board.map { try MapActions.spot($0, a.str("at")) }
        var told = ""
        if !alarm.isEmpty {
            let by = try a.int("by", 1, 24, fallback: 1)
            let step = Args(["action": .string("advance"), "title": .string(alarm), "by": .number(Double(by))])
            let moved = try await DeskActions.run(ctx, name: "clock", step)
            told = "\n\(moved)"
        }
        guard let s = board, let from = origin else {
            return "\(what)：没有用到地图，请按距离和遮挡判断谁听得到\(told)"
        }
        let grid = s.grid()
        var near: [(token: MapToken, far: Int, order: Int)] = []
        for (i, t) in s.tokens.enumerated() where t.prop == nil && t.seatId == nil {
            // 隔着墙的声音按两倍距离算
            let clear = t.cells.contains { grid.inside($0) && grid.sees(from, $0) }
            let far = MapGrid.distance(from, t.at, 1, t.side) * (clear ? 1 : 2)
            if far <= reach { near.append((token: t, far: far, order: i)) }
        }
        near.sort { x, y in x.far != y.far ? x.far < y.far : x.order < y.order }
        if near.isEmpty { return "\(what)：附近没有人听得到\(told)" }
        let list = near.map { x -> String in
            let far = MapRules.length(s.map, MapGrid.distance(from, x.token.at, 1, x.token.side))
            return "\(x.token.name)\(x.token.hidden ? "（隐藏）" : "")，距离 \(far)"
        }
        return "\(what)：听得到的有 \(list.joined(separator: "、"))\(told)"
    }

    // MARK: - 配合

    private static func assist(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let helper = try Actions.findSeat(ctx.state(), name: try a.str("helper"))
        let target = try Actions.findSeat(ctx.state(), name: try a.str("target"))
        if helper.id == target.id { throw CocError("不能自己帮自己") }
        let kind = BoostKind(rawValue: try a.choice("kind", fallback: "help", "help", "distract", "cover")) ?? .help
        let how = try MemoryActions.limited(a, "how", 100)
        if how.isEmpty { throw CocError("请写明怎么帮") }
        let made = BoostBody(seatId: target.id, from: helper.id, kind: kind, how: how)
        try await ctx.update { (s: GameState) throws -> [GameEvent] in
            if s.status[helper.id]?.life != .ok { throw CocError("\(helper.displayName)现在帮不上忙") }
            if !s.together(helper.id, target.id) { throw CocError("\(helper.displayName)不在\(target.displayName)身边") }
            if let had = s.boosts.first(where: { $0.value.id == made.id }) {
                throw CocError("\(target.displayName)已经有人\(BoostBody.name(had.value.kind))了，先用掉再说")
            }
            return [.boost(made)]
        }
        return made.text(ctx.system) { $0 == helper.id ? helper.displayName : target.displayName }
    }

    /// 取出可以用在这次检定上的配合，写成“已经用掉”的事件。
    static func boost(_ ctx: ActionContext, _ seat: Seat, cover: Bool = false) -> GameEvent? {
        let key = BoostBody.key(seat.id, cover: cover)
        guard let had = ctx.state().boosts.first(where: { $0.value.id == key }) else { return nil }
        var spent = had.value
        spent.used = true
        return .boost(spent, vis: had.vis)
    }
}
