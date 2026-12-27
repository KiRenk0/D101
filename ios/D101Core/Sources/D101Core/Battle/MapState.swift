import Foundation

/// 棋子。生命、状态和轮到谁从战斗与角色状态里取，这里不另存。敌人按名字对应战斗序列。
public struct MapToken: Codable, Equatable, Identifiable, Sendable {
    /// 角色为座位编号，其余由名字生成
    public var id: String
    public var name: String
    public var x: Int
    public var y: Int
    public var size: Int?
    public var seatId: String?
    /// 玩家看不到
    public var hidden: Bool
    /// 视野格数；为空表示不限
    public var sight: Int?
    /// 每轮移动距离，为空时按规则计算
    public var speed: Double?
    /// turn 那一回合里已经走了几格
    public var moved: Int
    public var turn: String?
    /// 不为空时是一件东西，不是人物
    public var prop: MapProp?
    /// 带着光源，照亮几格远
    public var light: Int?

    public init(id: String, name: String, x: Int = 0, y: Int = 0, size: Int? = nil, seatId: String? = nil, hidden: Bool = false) {
        self.id = id; self.name = name; self.x = x; self.y = y
        self.size = size; self.seatId = seatId; self.hidden = hidden
        moved = 0
    }

    public var at: Cell { Cell(x, y) }
    public var side: Int { size ?? 1 }
    public var cells: [Cell] { MapGrid.footprint(at, side) }

    enum CodingKeys: String, CodingKey { case id, name, x, y, size, seatId, hidden, sight, speed, moved, turn, prop, light }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        x = try c.decodeIfPresent(Int.self, forKey: .x) ?? 0
        y = try c.decodeIfPresent(Int.self, forKey: .y) ?? 0
        size = try c.decodeIfPresent(Int.self, forKey: .size)
        seatId = try c.decodeIfPresent(String.self, forKey: .seatId)
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        sight = try c.decodeIfPresent(Int.self, forKey: .sight)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed)
        moved = try c.decodeIfPresent(Int.self, forKey: .moved) ?? 0
        turn = try c.decodeIfPresent(String.self, forKey: .turn)
        prop = try c.decodeIfPresent(MapProp.self, forKey: .prop)
        light = try c.decodeIfPresent(Int.self, forKey: .light)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(seatId, forKey: .seatId)
        if hidden { try c.encode(true, forKey: .hidden) }
        try c.encodeIfPresent(sight, forKey: .sight)
        try c.encodeIfPresent(speed, forKey: .speed)
        if moved != 0 { try c.encode(moved, forKey: .moved) }
        try c.encodeIfPresent(turn, forKey: .turn)
        try c.encodeIfPresent(prop, forKey: .prop)
        try c.encodeIfPresent(light, forKey: .light)
    }
}

/// 地图的变化，只写有改动的部分。原始事件只有 KP 能看到；发给玩家的由 MapFog 另行生成，类型相同、内容经过过滤。
public struct MapBody: Codable, Equatable, Sendable {
    /// 空串表示收起地图
    public var mapId: String
    public var map: BattleMap?
    /// 全部棋子
    public var tokens: [MapToken]?
    /// 已探索和正看得见的格子，见 CellSet。空串表示全部
    public var explored: String?
    public var visible: String?
    /// 各小图相同的开头。与原来不同时，旧的小图全部作废
    public var tileHead: String?
    /// 底图按格切开的小图，键为格子坐标，值为去掉相同开头后的 base64
    public var tiles: [String: String]?
    /// 切换到这张地图
    public var active = false
    /// 可以公开显示的说明
    public var note: String?
    /// 只给 KP 和 AI 主持看的说明，如谁走到了哪里
    public var detail: String?

    public init(mapId: String) {
        self.mapId = mapId
    }

    enum CodingKeys: String, CodingKey { case mapId, map, tokens, explored, visible, tileHead, tiles, active, note, detail }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mapId = try c.decode(String.self, forKey: .mapId)
        map = try c.decodeIfPresent(BattleMap.self, forKey: .map)
        tokens = try c.decodeIfPresent([MapToken].self, forKey: .tokens)
        explored = try c.decodeIfPresent(String.self, forKey: .explored)
        visible = try c.decodeIfPresent(String.self, forKey: .visible)
        tileHead = try c.decodeIfPresent(String.self, forKey: .tileHead)
        tiles = try c.decodeIfPresent([String: String].self, forKey: .tiles)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        note = try c.decodeIfPresent(String.self, forKey: .note)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mapId, forKey: .mapId)
        try c.encodeIfPresent(map, forKey: .map)
        try c.encodeIfPresent(tokens, forKey: .tokens)
        try c.encodeIfPresent(explored, forKey: .explored)
        try c.encodeIfPresent(visible, forKey: .visible)
        try c.encodeIfPresent(tileHead, forKey: .tileHead)
        try c.encodeIfPresent(tiles, forKey: .tiles)
        if active { try c.encode(true, forKey: .active) }
        try c.encodeIfPresent(note, forKey: .note)
        try c.encodeIfPresent(detail, forKey: .detail)
    }
}

/// 一组格子写成文字：每行每四格一个十六进制字符。空串表示全部。
public enum CellSet {
    private static let digits = Array("0123456789abcdef".utf8)

    public static func encode(_ width: Int, _ height: Int, _ has: (Cell) -> Bool) -> String {
        var out: [UInt8] = []
        for y in 0..<height {
            for x in stride(from: 0, to: width, by: 4) {
                var v = 0
                for i in 0..<4 {
                    v *= 2
                    if x + i < width && has(Cell(x + i, y)) { v += 1 }
                }
                out.append(digits[v])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func hexVal(_ b: UInt8) -> Int {
        if b >= 48 && b <= 57 { return Int(b - 48) }
        if b >= 97 && b <= 102 { return Int(b - 87) }
        if b >= 65 && b <= 70 { return Int(b - 55) }
        return -1
    }

    public static func flags(_ set: String, _ width: Int, _ height: Int) -> [Bool] {
        if set.isEmpty { return Array(repeating: true, count: width * height) }
        let span = (width + 3) / 4
        var out = Array(repeating: false, count: width * height)
        var s = set
        s.withUTF8 { buf in
            for y in 0..<height {
                let rowOff = y * span
                let outOff = y * width
                for x in 0..<width {
                    let i = rowOff + (x >> 2)
                    guard i < buf.count else { continue }
                    let v = hexVal(buf[i])
                    if v >= 0 { out[outOff + x] = ((v >> (3 - (x & 3))) & 1) == 1 }
                }
            }
        }
        return out
    }

    public static func has(_ set: String, _ width: Int, _ c: Cell) -> Bool {
        if set.isEmpty { return true }
        let i = c.y * ((width + 3) >> 2) + (c.x >> 2)
        guard i >= 0 else { return false }
        var s = set
        return s.withUTF8 { buf in
            guard i < buf.count else { return false }
            let v = hexVal(buf[i])
            return v >= 0 && ((v >> (3 - (c.x & 3))) & 1) == 1
        }
    }
}

/// 一张地图现在的样子，由 MapBody 依次推出。
public struct MapState: Equatable, Sendable {
    public var map: BattleMap
    public var tokens: [MapToken]
    public var explored: String
    public var visible: String
    public var tileHead: String
    public var tiles: [String: String]

    public init(map: BattleMap = BattleMap(), tokens: [MapToken] = [], explored: String = "", visible: String = "", tileHead: String = "", tiles: [String: String] = [:]) {
        self.map = map; self.tokens = tokens; self.explored = explored; self.visible = visible
        self.tileHead = tileHead; self.tiles = tiles
    }

    public func isExplored(_ c: Cell) -> Bool { CellSet.has(explored, map.width, c) }
    public func isVisible(_ c: Cell) -> Bool { CellSet.has(visible, map.width, c) }
    public func token(_ id: String) -> MapToken? { tokens.first { $0.id == id } }

    /// 算上物件的网格：挡路的当作障碍，挡视线的当作实心。寻路、视线和范围都用它。
    /// - Parameter except: 正在移动的那件东西自己不算
    public func grid(except: String? = nil) -> MapGrid {
        var rows: [[UInt8]] = []
        for t in tokens where t.id != except {
            guard let block = t.prop?.block, block != .clear else { continue }
            if rows.isEmpty { rows = map.rows.map { Array($0.utf8) } }
            let mark = block == .sight ? BattleMap.solid : BattleMap.obstacle
            for c in t.cells where c.x >= 0 && c.y >= 0 && c.x < map.width && c.y < map.height {
                let old = rows[c.y][c.x]
                if old != BattleMap.solid && old != BattleMap.unknown { rows[c.y][c.x] = mark }
            }
        }
        if rows.isEmpty { return MapGrid(map) }
        var filled = map
        filled.rows = rows.map { String(decoding: $0, as: UTF8.self) }
        return MapGrid(filled)
    }

    public static func apply(_ old: MapState?, _ e: MapBody) -> MapState {
        var s = old ?? MapState()
        let fresh = e.tileHead != nil && e.tileHead != s.tileHead
        if let v = e.map { s.map = v }
        if let v = e.tokens { s.tokens = v }
        if let v = e.explored { s.explored = v }
        if let v = e.visible { s.visible = v }
        if let v = e.tileHead { s.tileHead = v }
        if fresh { s.tiles = [:] }
        if let more = e.tiles { s.tiles.merge(more) { _, new in new } }
        return s
    }

    /// 按迷雾方式重新计算已探索和看得见的格子。via 为刚走过的格子，沿途看到的也算探索过。
    public func look(walker: MapToken? = nil, via: [Cell] = []) -> MapState {
        var next = self
        switch map.fog {
        case .off:
            next.explored = ""
            next.visible = ""
        case .manual:
            next.visible = explored
        case .sight:
            let grid = self.grid()
            var lit: Set<Cell> = []
            if map.dark {
                for t in tokens {
                    if let n = t.light, n > 0 { lit.formUnion(grid.view(t.at, size: t.side, range: n)) }
                }
            }
            let shining = lit
            /// 站在 at 时看得见的格子。走动的人带着光源时，沿途照亮的也算
            func eyes(_ t: MapToken, _ at: Cell) -> [Cell] {
                let all = grid.view(at, size: t.side, range: t.sight)
                if !map.dark { return all }
                var own: Set<Cell> = []
                if let n = t.light, n > 0, at != t.at { own = Set(grid.view(at, size: t.side, range: n)) }
                return all.filter { shining.contains($0) || own.contains($0) || MapGrid.distance(at, $0, t.side) <= 1 }
            }
            var now: Set<Cell> = []
            for t in tokens where t.seatId != nil { now.formUnion(eyes(t, t.at)) }
            var seen = now
            if let w = walker {
                for c in via { seen.formUnion(eyes(w, c)) }
            }
            let known = CellSet.flags(explored, map.width, map.height)
            next.visible = CellSet.encode(map.width, map.height) { now.contains($0) }
            next.explored = CellSet.encode(map.width, map.height) { seen.contains($0) || known[$0.y * map.width + $0.x] }
        }
        return next
    }

    /// 从 old 变到这里的事件，只写有改动的部分。
    func since(_ old: MapState?, note: String? = nil, detail: String? = nil, active: Bool = false) -> GameEvent {
        var b = MapBody(mapId: map.id)
        if old?.map != map { b.map = map }
        if old?.tokens != tokens { b.tokens = tokens }
        if old?.explored != explored { b.explored = explored }
        if old?.visible != visible { b.visible = visible }
        if tileHead != (old?.tileHead ?? "") { b.tileHead = tileHead }
        if !tiles.isEmpty && old?.tiles != tiles { b.tiles = tiles }
        b.active = active
        b.note = note
        b.detail = detail
        return .map(b)
    }

    /// 玩家能知道的部分：没探索的格子、暗门、秘密标注和看不见的棋子都去掉。不含小图。
    public func publicView() -> MapState {
        let w = map.width, h = map.height
        let flags = CellSet.flags(explored, w, h)
        let visFlags = CellSet.flags(visible, w, h)
        func known(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && flags[y * w + x] }
        func seeCell(_ c: Cell) -> Bool { c.x >= 0 && c.y >= 0 && c.x < w && c.y < h && visFlags[c.y * w + c.x] }
        var next = self
        next.tiles = [:]
        next.map.rows = map.rows.enumerated().map { y, r in
            var line = Array(r.utf8)
            for x in line.indices where !known(x, y) { line[x] = BattleMap.unknown }
            return String(decoding: line, as: UTF8.self)
        }
        next.map.edges = map.edges.filter { e in
            known(e.x, e.y) || (e.side == "n" ? known(e.x, e.y - 1) : known(e.x - 1, e.y))
        }.map { e in e.secret ? MapEdge(e.key, .wall) : e }
        next.map.labels = map.labels.filter { !$0.secret && known($0.x, $0.y) }
        next.map.areas = map.areas.filter { a in
            guard let (p, q) = try? BattleMap.box(a) else { return false }
            for y in p.y...q.y {
                for x in p.x...q.x where !known(x, y) { return false }
            }
            return true
        }
        next.tokens = tokens.filter { t in !t.hidden && (t.seatId != nil || t.cells.contains { seeCell($0) }) }.map { t in
            if t.seatId != nil { return t }
            var shown = t
            shown.sight = nil
            shown.speed = nil
            shown.moved = 0
            shown.turn = nil
            return shown
        }
        return next
    }
}

/// 增量追踪 MapFog.party 状态，避免每次同步从头重放地图。
public final class MapFogTracker {
    private struct Past {
        var seq: Int
        var active: String
        var maps: [String: MapState]
    }

    private var past = [Past(seq: 0, active: "", maps: [:])]
    private var partyEvents: [GameEvent] = []
    private var processed = 0

    public init() {}

    public func feed(_ log: [GameEvent]) {
        if log.count < processed {
            past = [Past(seq: 0, active: "", maps: [:])]
            partyEvents.removeAll(keepingCapacity: true)
            processed = 0
        }
        for i in processed..<log.count {
            let e = log[i]
            if case .retract(let fromSeq) = e.kind {
                while past.count > 1 && past[past.count - 1].seq >= fromSeq { past.removeLast() }
                continue
            }
            guard case .map(let b) = e.kind else { continue }
            let top = past[past.count - 1]
            let old = top.maps[b.mapId]
            var next = Past(seq: e.seq, active: b.mapId.isEmpty ? "" : (b.active ? b.mapId : top.active), maps: top.maps)
            if !b.mapId.isEmpty { next.maps[b.mapId] = MapState.apply(old, b) }
            past.append(next)
            if let shown = MapFog.show(e, b, old, next.maps[b.mapId], top.active) {
                partyEvents.append(shown)
            }
        }
        processed = log.count
    }

    public func after(_ after: Int) -> [GameEvent] {
        guard !partyEvents.isEmpty else { return [] }
        var start = 0
        if after > 0 {
            var lo = 0, hi = partyEvents.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if partyEvents[mid].seq <= after { lo = mid + 1 } else { hi = mid }
            }
            start = lo
        }
        return start >= partyEvents.count ? [] : Array(partyEvents[start..<partyEvents.count])
    }
}

/// 把只给 KP 的地图事件换成玩家能看的版本。全队共享视野，所以每名玩家看到的相同。
public enum MapFog {
    /// 按完整日志（含已撤回的和撤回本身）推算，只返回序号大于 after 的。
    public static func party(_ log: [GameEvent], after: Int = 0) -> [GameEvent] {
        let tracker = MapFogTracker()
        tracker.feed(log)
        return tracker.after(after)
    }

    fileprivate static func show(_ e: GameEvent, _ b: MapBody, _ old: MapState?, _ next: MapState?, _ active: String) -> GameEvent? {
        var out = e
        out.meta.vis = .public
        guard let next, !b.mapId.isEmpty else {
            if active.isEmpty { return nil }
            var body = b
            body.detail = nil
            out.kind = .map(body)
            return out
        }
        let now = next.publicView()
        // 只有新探索的和换过图的格子才带小图
        var had: MapState?
        if let old, old.tileHead == next.tileHead, old.map.id == next.map.id { had = old }
        var tiles: [String: String] = [:]
        for (key, value) in next.tiles {
            guard let c = try? Cell.parse(key), next.isExplored(c) else { continue }
            if let had, had.isExplored(c), had.tiles[key] == value { continue }
            tiles[key] = value
        }
        if tiles.isEmpty && !b.active && b.note == nil && old?.publicView() == now { return nil }
        var body = MapBody(mapId: b.mapId)
        body.map = now.map
        body.tokens = now.tokens
        body.explored = now.explored
        body.visible = now.visible
        if !now.tileHead.isEmpty || !(old?.tileHead ?? "").isEmpty { body.tileHead = now.tileHead }
        if !tiles.isEmpty { body.tiles = tiles }
        body.active = b.active
        body.note = b.note
        out.kind = .map(body)
        return out
    }

    /// 玩家眼里当前展开的地图；没有时为空。
    public static func board(_ log: [GameEvent]) -> MapState? {
        GameLog.replay(base: [], log: log).board?.publicView()
    }
}
