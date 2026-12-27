import Foundation

/// 各规则的格子大小、移动力，以及写给模型看的地图文字。
public enum MapRules {
    /// 新地图每格的距离
    public static func scale(_ s: RuleSystem) -> (size: Double, unit: String) {
        switch s {
        case .dnd5e: return (5, "尺")
        case .cpred: return (2, "米")
        case .coc7: return (2, "码")
        case .custom: return (1, "格")
        }
    }

    /// 角色一轮能移动的距离；通用规则没有规定时为空，表示不限制。
    public static func speed(_ c: Character) -> Double? {
        switch c.system {
        case .coc7:
            return Double(c.derived.mov * 5)
        case .dnd5e:
            let origin = RpgSystem.of(c.system).origins.first { $0.name == c.rpg?.origin }
            if let v = origin?.speed, v > 0 { return Double(v) }
            return 30
        case .cpred:
            return c.rpg?.stats["移动"].map { Double($0 * 2) }
        case .custom:
            return nil
        }
    }

    /// 棋子在当前回合的标记，换了回合移动力就重新计算。不在战斗中时为空。
    public static func turnOf(_ c: Combat?) -> String? {
        c.map { "\($0.round)-\($0.turn)" }
    }

    /// 还能走几格；为空表示不限。
    public static func left(_ t: MapToken, _ c: Character?, _ map: BattleMap, _ combat: Combat?) -> Int? {
        guard let turn = turnOf(combat) else { return nil }
        guard let speed = t.speed ?? c.flatMap({ MapRules.speed($0) }) else { return nil }
        let all = Int((speed / map.cellSize + 1e-9).rounded(.down))
        return max(0, all - (t.turn == turn ? t.moved : 0))
    }

    public static func length(_ m: BattleMap, _ cells: Int) -> String {
        if m.unit == "格" || m.unit.isEmpty { return "\(cells) 格" }
        return "\(cells) 格（\(Backpack.number(Double(cells) * m.cellSize)) \(m.unit)）"
    }

    /// 当前地图的文字说明。传入玩家视角的地图时，自然只含玩家知道的内容。
    public static func describe(_ s: MapState, kp: Bool) -> String {
        let m = s.map
        let grid = s.grid()
        let people = s.tokens.filter { $0.prop == nil }
        let props = s.tokens.filter { $0.prop != nil }
        let unit = m.unit.isEmpty ? "格" : m.unit
        var lines = ["地图《\(m.title)》：\(m.width)×\(m.height) 格，每格 \(Backpack.number(m.cellSize)) \(unit)，左上角 A1，右下角 \(Cell(m.width - 1, m.height - 1))"]
        if !m.areas.isEmpty {
            lines.append("区域：" + m.areas.map { "\($0.name) \($0.from)–\($0.to)" }.joined(separator: "；"))
        }
        if m.dark { lines.append("一片漆黑，只有光源照到的地方和身边一格看得清") }
        if !people.isEmpty {
            let list = people.prefix(30).map { t -> String in
                let size = t.side > 1 ? "（占 \(t.side)×\(t.side)）" : ""
                let light = t.light.map { $0 > 0 ? "（光照 \($0) 格）" : "" } ?? ""
                return "\(t.name) \(t.at)\(size)\(light)\(kp && t.hidden ? "（隐藏）" : "")"
            }
            lines.append("棋子：" + list.joined(separator: "；"))
        }
        if !props.isEmpty {
            let list = props.prefix(30).map { t -> String in
                let about = propText(t)
                return "\(t.name) \(t.at)\(about.isEmpty ? "" : "（\(about)）")\(kp && t.hidden ? "（玩家还没发现）" : "")"
            }
            lines.append("物件：" + list.joined(separator: "；"))
        }
        // 只列角色与其他棋子的距离，全部两两列出太长。排序要稳定，各端才一致
        var pairs: [(order: Int, far: Int, a: MapToken, b: MapToken)] = []
        for a in people where a.seatId != nil {
            for b in people where b.seatId == nil {
                pairs.append((pairs.count, MapGrid.distance(a.at, b.at, a.side, b.side), a, b))
            }
        }
        pairs.sort { x, y in x.far != y.far ? x.far < y.far : x.order < y.order }
        if !pairs.isEmpty {
            let list = pairs.prefix(12).map { p in "\(p.a.name)–\(p.b.name) \(length(m, p.far))\(sees(grid, p.a, p.b) ? "" : "，视线被挡")" }
            lines.append("距离：" + list.joined(separator: "；"))
        }
        let doors = m.edges.filter { $0.kind == .door }.prefix(20).map { e -> String in
            let side = e.side == "n" ? "上边" : "左边"
            return "\(Cell(e.x, e.y)) \(side)\(e.open ? "开着" : "关着")\(kp && e.secret ? "，暗门" : "")"
        }
        if !doors.isEmpty { lines.append("门：" + doors.joined(separator: "；")) }
        if !m.labels.isEmpty {
            let list = m.labels.prefix(30).map { l in "\(Cell(l.x, l.y)) \(l.text)\(kp && l.secret ? "（仅KP）" : "")" }
            lines.append("标注：" + list.joined(separator: "；"))
        }
        return lines.joined(separator: "\n")
    }

    /// 物件的状态、挡不挡路和光照
    public static func propText(_ t: MapToken) -> String {
        var out: [String] = []
        if let p = t.prop {
            if !p.state.isEmpty { out.append(p.state) }
            switch p.block {
            case .clear: break
            case .move: out.append("挡路")
            case .sight: out.append("挡住路和视线")
            }
        }
        if let n = t.light, n > 0 { out.append("照亮 \(n) 格") }
        return out.joined(separator: "，")
    }

    public static func sees(_ grid: MapGrid, _ a: MapToken, _ b: MapToken) -> Bool {
        let there = b.cells.filter { grid.inside($0) }
        return a.cells.filter { grid.inside($0) }.contains { x in there.contains { grid.sees(x, $0) } }
    }

    /// 检查长度与取值。来自文件、模型或界面的地图必须先过这里。
    public static func checked(_ m: BattleMap) throws -> BattleMap {
        func need(_ ok: Bool, _ what: String) throws {
            if !ok { throw CocError("地图的\(what)不合要求") }
        }
        let sides = 3...BattleMap.maxSide
        try need(sides.contains(m.width) && sides.contains(m.height), "大小")
        let title = m.title.trimmingCharacters(in: .whitespacesAndNewlines).count
        try need((1...60).contains(title) && m.unit.count <= 6 && m.cellSize > 0 && m.cellSize <= 1000, "名称或比例")
        let marks: Set<UInt8> = [BattleMap.floor, BattleMap.rough, BattleMap.obstacle, BattleMap.solid]
        let ground = m.rows.count == m.height && m.rows.allSatisfy { r in r.utf8.count == m.width && r.utf8.allSatisfy { marks.contains($0) } }
        try need(ground, "地形")
        let edges = m.edges.count <= 8000 && m.edges.allSatisfy { e in
            (0...m.width).contains(e.x) && (0...m.height).contains(e.y) && (e.side == "n" || e.side == "w")
        }
        try need(edges, "墙和门")
        let labels = m.labels.count <= 200 && m.labels.allSatisfy { l in
            (0..<m.width).contains(l.x) && (0..<m.height).contains(l.y) && (1...80).contains(l.text.count)
        }
        try need(labels, "标注")
        try need(m.areas.count <= 100 && m.areas.allSatisfy { $0.name.count <= 60 }, "区域")
        return m
    }
}
