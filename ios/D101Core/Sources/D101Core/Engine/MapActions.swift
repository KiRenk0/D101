import Foundation

/// 地图与棋子，各规则通用。
public enum MapActions {
    static let lookTool: ToolDef? = {
        try? JsonCodec.decode(ToolDef.self, from: GameData.text("tool-look.json"))
    }()

    /// 其中 step_token 与 edit_map 不给模型看：玩家走自己的棋子、界面编辑地图。
    static let names: Set<String> = ["draw_map", "move_token", "map_area", "map_door", "reveal_map", "switch_map", "step_token", "edit_map", "look_map"]

    static func run(_ ctx: ActionContext, name: String, _ a: Args) async throws -> String {
        switch name {
        case "draw_map": return try await draw(ctx, a)
        case "move_token": return try await move(ctx, a)
        case "step_token": return try await step(ctx, a)
        case "map_area": return try area(ctx, a)
        case "map_door": return try await door(ctx, a)
        case "reveal_map": return try await reveal(ctx, a)
        case "switch_map": return try await switchMap(ctx, a)
        case "look_map":
            guard let look = ctx.lookMap else { throw CocError("现在不能看图") }
            return try await look(try a.str("question"))
        default: return try await edit(ctx, a)
        }
    }

    private static func board(_ s: GameState) throws -> MapState {
        guard let b = s.board else { throw CocError("还没有展开地图，请先用 draw_map 画一张") }
        return b
    }

    /// 坐标或棋子名字都可以。
    static func spot(_ s: MapState, _ text: String) throws -> Cell {
        if let t = find(s, text) { return t.at }
        let c = try Cell.parse(text)
        if c.x < s.map.width && c.y < s.map.height { return c }
        throw CocError("\(c) 超出了地图，右下角是 \(Cell(s.map.width - 1, s.map.height - 1))")
    }

    private static func find(_ s: MapState, _ text: String) -> MapToken? {
        let n = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = s.tokens.first(where: { $0.id == n || $0.name == n }) { return exact }
        let near = n.count > 1 ? s.tokens.filter { $0.name.contains(n) || n.contains($0.name) } : []
        return near.count == 1 ? near[0] : nil
    }

    static func tokenId(_ s: MapState, _ name: String) -> String {
        var id = name
        var n = 2
        while s.token(id) != nil {
            id = "\(name)#\(n)"
            n += 1
        }
        return id
    }

    /// - Parameter flat: 不挡路的东西，可以和别的棋子在同一格
    static func fits(_ s: MapState, _ g: MapGrid, _ at: Cell, _ size: Int, except: String? = nil, flat: Bool = false) -> Bool {
        MapGrid.footprint(at, size).allSatisfy { c in
            guard g.inside(c), g.at(c) != BattleMap.solid, g.at(c) != BattleMap.obstacle else { return false }
            return flat || !s.tokens.contains { $0.id != except && $0.prop?.block != .clear && $0.cells.contains(c) }
        }
    }

    /// 离 near 大约 distance 格、能走到又没被占的格子。
    private static func free(_ s: MapState, _ near: Cell, _ distance: Int = 0) -> Cell? {
        let g = s.grid()
        let all = (g.reach(near, MapGrid.anyBudget) + [near]).filter { fits(s, g, $0, 1) }
        return all.min { a, b in
            let da = abs(MapGrid.distance(near, a) - distance), db = abs(MapGrid.distance(near, b) - distance)
            if da != db { return da < db }
            return a.y != b.y ? a.y < b.y : a.x < b.x
        }
    }

    /// 没有棋子的角色放在队友旁边；还没有队友时放在入口或第一个区域。
    private static func placeParty(_ start: MapState, _ game: GameState) -> MapState {
        var s = start
        for seat in game.investigators {
            if s.token(seat.id) != nil || game.status[seat.id]?.life == .dead { continue }
            let m = s.map
            var anchor = s.tokens.first(where: { $0.seatId != nil })?.at
            if anchor == nil, let l = m.labels.first(where: { $0.text.contains("入口") }) { anchor = Cell(l.x, l.y) }
            if anchor == nil, let a = m.areas.first { anchor = (try? BattleMap.box(a))?.0 }
            if anchor == nil {
                let g = MapGrid(m)
                anchor = (0..<(m.width * m.height)).map { Cell($0 % m.width, $0 / m.width) }.first { fits(s, g, $0, 1) }
            }
            guard let near = anchor, let at = free(s, near) else { continue }
            s.tokens.append(MapToken(id: seat.id, name: seat.displayName, x: at.x, y: at.y, seatId: seat.id))
        }
        return s
    }

    /// 开战时为还没有棋子的角色和敌人安排位置。没有展开地图时返回空。
    static func placeFighters(_ game: GameState, _ combat: Combat) -> (event: GameEvent, text: String)? {
        // 分头行动时不动全队共用的地图
        guard game.split == nil, let old = game.board else { return nil }
        var s = placeParty(old, game)
        var placed: [String] = []
        for x in combat.order where x.seatId == nil && find(s, x.name) == nil {
            guard let lead = s.tokens.first(where: { $0.seatId != nil }), let at = free(s, lead.at, 6) else { continue }
            s.tokens.append(MapToken(id: tokenId(s, x.name), name: x.name, x: at.x, y: at.y))
            placed.append("\(x.name) \(at)")
        }
        if s == old { return nil }
        let text = placed.isEmpty ? "" : "。棋子暂放在：\(placed.joined(separator: "、"))，位置不对请用 move_token 调整"
        return (s.look().since(old), text)
    }

    /// 攻击结果后面附上距离和遮挡，命中与否仍按规则判定。
    static func hint(_ game: GameState, _ who: String, _ target: String) -> String {
        guard let s = game.board, let a = find(s, who), let b = find(s, target), a.id != b.id else { return "" }
        let far = MapRules.length(s.map, MapGrid.distance(a.at, b.at, a.side, b.side))
        return "\n地图：\(a.name)与\(b.name)相距 \(far)\(MapRules.sees(s.grid(), a, b) ? "" : "，视线被挡住，请判断是否合理")"
    }

    private static func draw(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let plan: MapPlan
        do {
            plan = try MapPlan(.object(a.o))
        } catch is Loose.Wrong {
            throw CocError("地图的写法不正确：房间写作 {\"name\":\"前厅\",\"from\":\"A1\",\"to\":\"D4\"}，门写作 {\"at\":\"D2\",\"side\":\"e\"}")
        }
        let scale = MapRules.scale(ctx.system)
        var made = try plan.build()
        made.id = CocChars.newId()
        made.title = plan.title.trimmingCharacters(in: .whitespacesAndNewlines)
        made.cellSize = try a.number("cell_size", fallback: nil) ?? scale.size
        made.unit = try a.str("unit", fallback: scale.unit)
        made.fog = FogMode(rawValue: try a.choice("fog", fallback: "sight", "sight", "manual", "off")) ?? .sight
        let map = try MapRules.checked(made)
        let placed: [(name: String, at: String, hidden: Bool, size: Int)] = try a.objects("tokens").map { t in
            (try t.str("name").trimmingCharacters(in: .whitespacesAndNewlines), try t.str("at"), try t.bool("hidden"), try t.int("size", 1, 4, fallback: 1))
        }
        var text = ""
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            var s = MapState(map: map, explored: map.fog == .off ? "" : CellSet.encode(map.width, map.height) { _ in false })
            let g = MapGrid(map)
            for t in placed {
                let at = try spot(s, t.at)
                if !fits(s, g, at, t.size) { throw CocError("\(t.name)不能放在 \(at)：那里有墙、障碍或别的棋子") }
                let seat = game.investigators.first { $0.displayName == t.name || $0.id == t.name }
                s.tokens.append(MapToken(
                    id: seat?.id ?? tokenId(s, t.name), name: seat?.displayName ?? t.name, x: at.x, y: at.y,
                    size: t.size > 1 ? t.size : nil, seatId: seat?.id, hidden: seat == nil && t.hidden
                ))
            }
            s = placeParty(s, game).look()
            text = MapRules.describe(s, kp: true)
            return [s.since(nil, note: "展开地图《\(map.title)》", active: true)]
        }
        return "地图已画好。\n\(text)"
    }

    /// 沿路走过去，返回新的棋子和路线；走不到时抛出。界面拖动时也用它预览。
    public static func planMove(_ game: GameState, _ s: MapState, _ t: MapToken, to: Cell, player: Bool) throws -> (token: MapToken, path: MapPath) {
        // 玩家只能按自己知道的情况走，隐藏的敌人不会因此露馅
        let seen = player ? s.publicView() : s
        let foes = Set((game.combat?.order ?? []).filter { $0.seatId == nil && $0.hp != 0 }.map(\.name))
        var blocked: Set<Cell> = []
        var occupied: Set<Cell> = []
        // 挡路的物件已经算进网格，不挡路的可以直接走过去
        for x in seen.tokens where x.id != t.id && x.prop == nil {
            let foe = t.seatId == nil ? x.seatId != nil : foes.contains(x.name)
            if foe { blocked.formUnion(x.cells) } else { occupied.formUnion(x.cells) }
        }
        guard let path = seen.grid(except: t.id).path(t.at, to, size: t.side, blocked: blocked, occupied: occupied) else {
            throw CocError("\(t.name)走不到 \(to)：中间有墙、关着的门、障碍或别的棋子")
        }
        let turn = MapRules.turnOf(game.combat)
        var moved = t
        moved.x = to.x
        moved.y = to.y
        moved.moved = turn == nil ? 0 : (t.turn == turn ? t.moved : 0) + path.cost
        moved.turn = turn
        return (moved, path)
    }

    static func with(_ s: MapState, _ t: MapToken) -> MapState {
        var next = s
        next.tokens = s.tokens.map { $0.id == t.id ? t : $0 }
        return next
    }

    private static func card(_ game: GameState, _ t: MapToken) -> Character? {
        t.seatId.flatMap { game.seat($0)?.character }
    }

    /// KP 放置、移动、隐藏或移除棋子。
    private static func move(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let name = try a.str("token").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.count > 60 { throw CocError("棋子的名字应为 1–60 字") }
        let to = try a.str("to", fallback: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let force = try a.bool("force")
        let remove = try a.bool("remove")
        let size = try a.optInt("size", 1, 4)
        let sight = try a.optInt("sight", 0, 60)
        let hidden: Bool? = try a.has("hidden") ? a.bool("hidden") : nil
        var text = ""
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            let old = try board(game)
            let found = find(old, name)
            if remove {
                guard let found else { throw CocError("地图上没有“\(name)”") }
                var s = old
                s.tokens.removeAll { $0.id == found.id }
                text = "已移除\(found.name)的棋子"
                return [s.look().since(old, detail: "移除 \(found.name)")]
            }
            var s = old
            var t: MapToken
            if let found {
                t = found
            } else {
                if to.isEmpty { throw CocError("地图上没有“\(name)”，要放置请用 to 指明格子") }
                let seat = game.investigators.first { $0.displayName == name || $0.id == name }
                t = MapToken(id: seat?.id ?? tokenId(s, name), name: seat?.displayName ?? name, seatId: seat?.id)
                s.tokens.append(t)
            }
            let side = size ?? t.side
            t.size = side > 1 ? side : nil
            if let hidden { t.hidden = t.seatId == nil && hidden }
            if let sight { t.sight = sight }
            t.speed = try a.number("speed", fallback: t.speed)
            var path: MapPath?
            if !to.isEmpty {
                let at = try spot(old, to)
                if !fits(s, MapGrid(s.map), at, t.side, except: t.id) { throw CocError("\(t.name)不能放在 \(at)：那里有墙、障碍或别的棋子") }
                // 战斗中按规则走过去；平时或 force 时直接放下
                if let found, at != found.at, game.combat != nil, !force {
                    let left = MapRules.left(t, card(game, t), s.map, game.combat)
                    let plan = try planMove(game, s, t, to: at, player: false)
                    if let left, left < plan.path.cost {
                        throw CocError("\(t.name)这一轮还能走 \(left) 格，到 \(at) 需要 \(plan.path.cost) 格。换近一些的格子；疾跑或有特殊能力时加上 force")
                    }
                    t = plan.token
                    path = plan.path
                } else {
                    t.x = at.x
                    t.y = at.y
                }
            }
            s = with(s, t).look(walker: path == nil || t.seatId == nil ? nil : t, via: path?.cells ?? [])
            let cost = path.map { "，走了 \(MapRules.length(s.map, $0.cost))" } ?? ""
            text = "\(t.name)在 \(t.at)\(cost)\(t.hidden ? "（隐藏，玩家看不到）" : "")"
            let detail: String
            if let found {
                detail = found.at == t.at ? "调整 \(t.name)" : "\(t.name) \(found.at) → \(t.at)\(cost)"
            } else {
                detail = "放置 \(t.name) \(t.at)"
            }
            return [s.since(old, detail: detail)]
        }
        return text
    }

    /// 玩家移动自己的棋子。
    private static func step(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let seat = try Actions.findSeat(ctx.state(), name: try a.str("character"))
        let to = try a.str("to")
        let me = seat.displayName
        var text = ""
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            let old = try board(game)
            guard let t = old.token(seat.id) else { throw CocError("你的棋子不在这张地图上") }
            if game.status[seat.id]?.life != .ok { throw CocError("\(me)现在无法移动") }
            if let c = game.combat, c.order.indices.contains(c.turn), c.order[c.turn].seatId != seat.id {
                throw CocError("现在轮到 \(c.order[c.turn].name)，还不能移动")
            }
            let at = try Cell.parse(to)
            if at == t.at { return [] }
            if at.x >= old.map.width || at.y >= old.map.height || !old.isExplored(at) { throw CocError("那里还没有探索过") }
            let left = MapRules.left(t, card(game, t), old.map, game.combat)
            let plan = try planMove(game, old, t, to: at, player: true)
            // 黑暗里看不见的东西也挡得住人
            var solid: Set<Cell> = []
            for x in old.tokens {
                if let block = x.prop?.block, block != .clear { solid.formUnion(x.cells) }
            }
            if plan.path.cells.contains(where: { c in MapGrid.footprint(c, t.side).contains { solid.contains($0) } }) {
                throw CocError("走不过去，中间有东西挡着")
            }
            if let left, left < plan.path.cost {
                throw CocError("这一轮还能走 \(left) 格，到 \(at) 需要 \(plan.path.cost) 格。想疾跑请告诉主持人")
            }
            text = "\(me)移动到 \(at)"
            let next = with(old, plan.token).look(walker: plan.token, via: plan.path.cells)
            return [next.since(old, detail: "\(me) \(t.at) → \(at)，走了 \(MapRules.length(old.map, plan.path.cost))")]
        }
        return text
    }

    private static func area(_ ctx: ActionContext, _ a: Args) throws -> String {
        let s = try board(ctx.state())
        guard let length = try a.number("length", fallback: nil) else { throw CocError("参数不正确：length 不能为空") }
        let size = (length / s.map.cellSize + 1e-9).rounded(.down)
        if abs(size) > 1000 { throw CocError("参数不正确：length 太大") }
        let toward: Cell? = try a.has("toward") ? spot(s, a.str("toward")) : nil
        let cells = Set(try s.grid().area(try a.str("shape", fallback: "circle"), try spot(s, try a.str("origin")), Int(size), toward: toward))
        let hit = s.tokens.filter { t in t.cells.contains { cells.contains($0) } }.map { "\($0.name)\($0.hidden ? "（隐藏）" : "")" }
        return "范围共 \(cells.count) 格，其中有：\(hit.isEmpty ? "没有棋子" : hit.joined(separator: "、"))"
    }

    private static func door(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let at = try a.str("at")
        let side = try a.choice("side", fallback: "", "n", "e", "s", "w")
        let show = try a.bool("reveal")
        let open: Bool? = try a.has("open") ? a.bool("open") : nil
        var text = ""
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            let old = try board(game)
            let c = try spot(old, at)
            let key = try MapPlan.edge(c, side)
            guard let i = old.map.edges.firstIndex(where: { $0.key == key && $0.kind == .door }) else { throw CocError("\(c) 的 \(side) 边没有门") }
            var s = old
            if let open { s.map.edges[i].open = open }
            if show || open == true { s.map.edges[i].secret = false }
            let now = s.map.edges[i]
            text = "\(c) 的门\(now.open ? "开着" : "关着")\(now.secret ? "，玩家还没发现" : "")"
            return s == old ? [] : [s.look().since(old, detail: text)]
        }
        return text
    }

    private static func reveal(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let hide = try a.bool("hide")
        let first = try a.str("from")
        let second = try a.str("to", fallback: first)
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            let old = try board(game)
            if old.map.fog == .off { throw CocError("这张地图没有迷雾") }
            let from = try spot(old, first), to = try spot(old, second)
            let (p, q) = BattleMap.corners(from, to)
            var s = old
            s.explored = CellSet.encode(old.map.width, old.map.height) { c in
                (p.x...q.x).contains(c.x) && (p.y...q.y).contains(c.y) ? !hide : old.isExplored(c)
            }
            s = s.look()
            return s == old ? [] : [s.since(old, detail: "\(hide ? "遮住" : "揭开") \(from)–\(to)")]
        }
        return hide ? "已遮住" : "已揭开，玩家可以看到这片区域"
    }

    private static func switchMap(_ ctx: ActionContext, _ a: Args) async throws -> String {
        let title = try a.str("title", fallback: "").trimmingCharacters(in: .whitespacesAndNewlines)
        var text = ""
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            if title.isEmpty {
                text = "已收起地图"
                if game.activeMap.isEmpty { return [] }
                var b = MapBody(mapId: "")
                b.note = "收起地图"
                return [.map(b)]
            }
            guard let old = game.maps.last(where: { $0.map.id == title || $0.map.title == title }) else {
                let all = game.maps.map(\.map.title).joined(separator: "、")
                throw CocError("没有叫“\(title)”的地图。已有：\(all.isEmpty ? "无" : all)")
            }
            text = "已切换到地图《\(old.map.title)》"
            return [placeParty(old, game).look().since(old, note: "展开地图《\(old.map.title)》", active: true)]
        }
        return text
    }

    /// 界面保存编辑后的地图或导入的底图。棋子站不下时留在原处。
    private static func edit(_ ctx: ActionContext, _ a: Args) async throws -> String {
        var given: BattleMap
        var tiles: [String: String]?
        do {
            given = try (a.o["map"] ?? .null).decode(BattleMap.self)
            if let v = a.o["tiles"], !v.isNull { tiles = try v.decode([String: String].self) }
        } catch {
            throw CocError("地图数据不正确")
        }
        given = try MapRules.checked(given)
        if given.id.isEmpty { given.id = CocChars.newId() }
        let map = given, pictures = tiles
        let head = try a.str("tile_head", fallback: "")
        try await ctx.update { (game: GameState) throws -> [GameEvent] in
            let old = game.maps.first { $0.map.id == map.id }
            let resized = old == nil || old?.map.width != map.width || old?.map.height != map.height
            var s = old ?? MapState()
            s.map = map
            if resized { s.explored = map.fog == .off ? "" : CellSet.encode(map.width, map.height) { _ in false } }
            // 从“无迷雾”改成有迷雾时，已经看过的不再遮住
            if s.explored.isEmpty && map.fog != .off { s.explored = CellSet.encode(map.width, map.height) { _ in true } }
            if let pictures {
                s.tileHead = head
                s.tiles = pictures
            }
            if resized { s.tokens.removeAll { $0.x + $0.side > map.width || $0.y + $0.side > map.height } }
            let show = old == nil || game.activeMap != map.id
            if show { s = placeParty(s, game) }
            return [s.look().since(old, note: show ? "展开地图《\(map.title)》" : nil, detail: "修改地图", active: show)]
        }
        return "地图已保存"
    }
}
