import Foundation

/// 房间或走廊，两个对角格之间的矩形。
public struct PlanRoom: Codable, Equatable, Sendable {
    public var name: String
    public var from: String
    public var to: String

    public init(name: String, from: String, to: String) {
        self.name = name; self.from = from; self.to = to
    }
}

/// 模型或人用房间、门和标注描述的地图，由程序检查并画成格子。
public struct MapPlan {
    struct Door {
        var at: String
        var side: String
        var kind: EdgeKind
        var open: Bool
        var secret: Bool
    }
    struct Wall {
        var from: String
        var to: String
        var side: String
    }
    struct Terrain {
        var kind: String
        var from: String
        var to: String
    }
    struct Label {
        var at: String
        var text: String
        var secret: Bool
    }

    public var title: String
    public var width: Int
    public var height: Int
    var rooms: [PlanRoom]
    var doors: [Door]
    var walls: [Wall]
    var terrain: [Terrain]
    var labels: [Label]

    /// 读模型写的内容：数字可以带引号，漏写和 null 按空处理，由后面的检查说明缺了什么。
    init(_ v: JsonValue) throws {
        let o = try Loose(v)
        title = try o.text("title")
        width = try o.int("width")
        height = try o.int("height")
        rooms = try o.list("rooms").map { PlanRoom(name: try $0.text("name"), from: try $0.text("from"), to: try $0.text("to")) }
        doors = try o.list("doors").map { d in
            let kind = try d.text("kind").lowercased()
            guard let k = kind.isEmpty ? EdgeKind.door : EdgeKind(rawValue: kind) else { throw Loose.Wrong() }
            return Door(at: try d.text("at"), side: try d.text("side"), kind: k, open: try d.flag("open"), secret: try d.flag("secret"))
        }
        walls = try o.list("walls").map { Wall(from: try $0.text("from"), to: try $0.text("to"), side: try $0.text("side")) }
        terrain = try o.list("terrain").map { Terrain(kind: try $0.text("kind"), from: try $0.text("from"), to: try $0.text("to")) }
        labels = try o.list("labels").map { Label(at: try $0.text("at"), text: try $0.text("text"), secret: try $0.flag("secret")) }
    }

    private func at(_ text: String) throws -> Cell {
        let c = try Cell.parse(text)
        if c.x < width && c.y < height { return c }
        throw CocError("\(c) 超出了地图，右下角是 \(Cell(width - 1, height - 1))")
    }

    private func box(_ from: String, _ to: String) throws -> (Cell, Cell) {
        BattleMap.corners(try at(from), try at(to))
    }

    /// 换成只用上边和左边的写法
    static func edge(_ c: Cell, _ side: String) throws -> EdgeKey {
        switch side {
        case "n", "w": return EdgeKey(c.x, c.y, side)
        case "s": return EdgeKey(c.x, c.y + 1, "n")
        case "e": return EdgeKey(c.x + 1, c.y, "w")
        default: throw CocError("“\(side)”不是方向，只能是 n、e、s、w")
        }
    }

    /// 画成地图。有房间时，房间以外都是实心；没有房间就是一片空地。
    /// 越界、房间重叠、门不在墙上、房间走不到时抛出，说明怎样改。
    public func build() throws -> BattleMap { try make(draft: false).0 }

    /// 按草稿处理：有问题的内容逐项跳过并记下来，也不要求房间连通。
    public func draft() throws -> (BattleMap, [String]) { try make(draft: true) }

    private func make(draft: Bool) throws -> (BattleMap, [String]) {
        let sides = 3...BattleMap.maxSide
        guard sides.contains(width), sides.contains(height) else { throw CocError("地图的宽和高应在 3–\(BattleMap.maxSide) 格之间") }
        var skipped: [String] = []
        var cells = Array(repeating: rooms.isEmpty ? BattleMap.floor : BattleMap.solid, count: width * height)
        var owner = Array(repeating: -1, count: width * height)
        var edges: [EdgeKey: MapEdge] = [:]

        func attempt(_ run: () throws -> Void) throws {
            do {
                try run()
            } catch let e as CocError {
                if !draft { throw e }
                skipped.append(e.message)
            }
        }
        func wall(_ e: EdgeKey) { edges[e] = MapEdge(e, .wall) }

        for r in rooms.indices {
            try attempt {
                let (a, b) = try box(rooms[r].from, rooms[r].to)
                for y in a.y...b.y {
                    for x in a.x...b.x {
                        let i = y * width + x
                        let c = Cell(x, y)
                        if owner[i] >= 0 { throw CocError("“\(rooms[r].name)”和“\(rooms[owner[i]].name)”在 \(c) 重叠了，请让房间互不相交") }
                        owner[i] = r
                        cells[i] = BattleMap.floor
                        if x == a.x { wall(EdgeKey(x, y, "w")) }
                        if x == b.x { wall(EdgeKey(x + 1, y, "w")) }
                        if y == a.y { wall(EdgeKey(x, y, "n")) }
                        if y == b.y { wall(EdgeKey(x, y + 1, "n")) }
                    }
                }
            }
        }
        for w in walls {
            try attempt {
                let (a, b) = try box(w.from, w.to)
                if a.x != b.x && a.y != b.y { throw CocError("墙 \(w.from)–\(w.to) 必须在同一行或同一列") }
                for y in a.y...b.y {
                    for x in a.x...b.x { wall(try MapPlan.edge(Cell(x, y), w.side)) }
                }
            }
        }
        for t in terrain {
            try attempt {
                let mark: UInt8
                switch t.kind {
                case "floor": mark = BattleMap.floor
                case "rough": mark = BattleMap.rough
                case "obstacle": mark = BattleMap.obstacle
                case "solid": mark = BattleMap.solid
                default: throw CocError("“\(t.kind)”不是地形，只能是 floor、rough、obstacle、solid")
                }
                let (a, b) = try box(t.from, t.to)
                for y in a.y...b.y {
                    for x in a.x...b.x { cells[y * width + x] = mark }
                }
            }
        }
        for d in doors {
            try attempt {
                let e = try MapPlan.edge(try at(d.at), d.side)
                if edges[e] == nil { throw CocError("\(d.at) 的 \(d.side) 边没有墙，门窗要开在墙上") }
                edges[e] = MapEdge(e, d.kind, open: d.kind == .door && d.open, secret: d.secret)
            }
        }
        var marks: [MapLabel] = []
        for l in labels {
            try attempt {
                let c = try at(l.at)
                let length = l.text.trimmingCharacters(in: .whitespacesAndNewlines).count
                if length < 1 || length > 80 { throw CocError("\(c) 的标注应为 1–80 字") }
                marks.append(MapLabel(x: c.x, y: c.y, text: l.text, secret: l.secret))
            }
        }
        let rows = (0..<height).map { y in String(decoding: cells[(y * width)..<((y + 1) * width)], as: UTF8.self) }
        let sorted = edges.values.sorted { a, b in
            if a.y != b.y { return a.y < b.y }
            if a.x != b.x { return a.x < b.x }
            return a.side < b.side
        }
        var map = BattleMap(title: title, width: width, height: height, rows: rows, edges: sorted, labels: marks)
        if !draft { try connected(map, owner) }
        map.areas = rooms.indices.filter { !rooms[$0].name.isEmpty && owner.contains($0) }.map { rooms[$0] }
        return (map, skipped)
    }

    /// 门全部打开后，每个房间都要能从第一个房间走到。
    private func connected(_ map: BattleMap, _ owner: [Int]) throws {
        if rooms.count < 2 { return }
        var open = map
        for i in open.edges.indices where open.edges[i].kind == .door { open.edges[i].open = true }
        let grid = MapGrid(open)
        let room = owner.indices.filter { owner[$0] == 0 }.map { Cell($0 % width, $0 / width) }
        guard let first = room.first(where: { grid.at($0) == BattleMap.floor || grid.at($0) == BattleMap.rough }) else { throw CocError("“\(rooms[0].name)”里没有可以站立的格子") }
        var seen: Set<Int> = [0]
        for c in grid.reach(first, MapGrid.anyBudget) { seen.insert(owner[c.y * width + c.x]) }
        let lost = rooms.indices.filter { !seen.contains($0) }.map { rooms[$0].name }
        if !lost.isEmpty { throw CocError("从“\(rooms[0].name)”走不到：\(lost.joined(separator: "、"))。请用门把相邻的房间连起来") }
    }
}

/// 宽松地读取模型写的 JSON 对象。
struct Loose {
    /// 类型不对，例如该写列表的地方写了文字
    struct Wrong: Error {}

    private let o: [String: JsonValue]

    init(_ v: JsonValue) throws {
        guard case .object(let o) = v else { throw Wrong() }
        self.o = o
    }

    func text(_ key: String) throws -> String {
        guard let v = o[key], !v.isNull else { return "" }
        guard case .string(let s) = v else { throw Wrong() }
        return s
    }

    func int(_ key: String) throws -> Int {
        guard let v = o[key], !v.isNull else { return 0 }
        let n: Double?
        switch v {
        case .number(let d): n = d
        case .string(let s): n = Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default: n = nil
        }
        guard let n, abs(n) < 1_000_000, n.rounded() == n else { throw Wrong() }
        return Int(n)
    }

    func flag(_ key: String) throws -> Bool {
        guard let v = o[key], !v.isNull else { return false }
        guard case .bool(let b) = v else { throw Wrong() }
        return b
    }

    func list(_ key: String) throws -> [Loose] {
        guard let v = o[key], !v.isNull else { return [] }
        guard case .array(let a) = v else { throw Wrong() }
        return try a.map { try Loose($0) }
    }
}
