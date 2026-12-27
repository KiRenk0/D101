import Foundation

/// 格子坐标，从 0 起。给人和模型看时写作“C5”：列用字母，行从 1 起。
public struct Cell: Hashable, Sendable, CustomStringConvertible {
    public var x: Int
    public var y: Int

    public init(_ x: Int, _ y: Int) {
        self.x = x; self.y = y
    }

    private static func letter(_ n: Int) -> String {
        String(UnicodeScalar(UInt8(clamping: 65 + n)))
    }

    public var description: String {
        let head = x >= 26 ? Cell.letter(x / 26 - 1) : ""
        return "\(head)\(Cell.letter(x % 26))\(y + 1)"
    }

    public static func parse(_ text: String) throws -> Cell {
        let bad = CocError("“\(text)”不是格子坐标，写法例如 C5")
        var letters: [Int] = []
        var digits: [Int] = []
        for b in text.trimmingCharacters(in: .whitespacesAndNewlines).utf8 {
            let c = Int(b)
            if digits.isEmpty && c >= 65 && c <= 90 {
                letters.append(c - 64)
            } else if digits.isEmpty && c >= 97 && c <= 122 {
                letters.append(c - 96)
            } else if c >= 48 && c <= 57 {
                digits.append(c - 48)
            } else {
                throw bad
            }
        }
        guard (1...2).contains(letters.count), (1...2).contains(digits.count), digits[0] > 0 else { throw bad }
        return Cell(letters.reduce(0) { $0 * 26 + $1 } - 1, digits.reduce(0) { $0 * 10 + $1 } - 1)
    }
}

public enum EdgeKind: String, Codable, Equatable, Sendable {
    case wall, door, window
}

/// off 全部可见；manual 由 KP 揭开；sight 按角色视线自动探索
public enum FogMode: String, Codable, Equatable, Sendable {
    case off, manual, sight
}

/// 格子边的位置：side 为 n（上边）或 w（左边），下边和右边属于相邻的格子。
public struct EdgeKey: Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let side: String

    public init(_ x: Int, _ y: Int, _ side: String) {
        self.x = x; self.y = y; self.side = side
    }
}

/// 格子边上的墙、门或窗。secret 为暗门：玩家发现之前看起来是墙。
public struct MapEdge: Codable, Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var side: String
    public var kind: EdgeKind
    public var open: Bool
    public var secret: Bool

    public init(_ key: EdgeKey, _ kind: EdgeKind, open: Bool = false, secret: Bool = false) {
        x = key.x; y = key.y; side = key.side
        self.kind = kind; self.open = open; self.secret = secret
    }

    public var key: EdgeKey { EdgeKey(x, y, side) }

    enum CodingKeys: String, CodingKey { case x, y, side, kind, open, secret }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Int.self, forKey: .x)
        y = try c.decode(Int.self, forKey: .y)
        side = try c.decode(String.self, forKey: .side)
        kind = try c.decode(EdgeKind.self, forKey: .kind)
        open = try c.decodeIfPresent(Bool.self, forKey: .open) ?? false
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(side, forKey: .side)
        try c.encode(kind, forKey: .kind)
        if open { try c.encode(true, forKey: .open) }
        if secret { try c.encode(true, forKey: .secret) }
    }
}

/// 标注。secret 只有 KP 能看到。
public struct MapLabel: Codable, Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var text: String
    public var secret: Bool

    public init(x: Int, y: Int, text: String, secret: Bool = false) {
        self.x = x; self.y = y; self.text = text; self.secret = secret
    }

    enum CodingKeys: String, CodingKey { case x, y, text, secret }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Int.self, forKey: .x)
        y = try c.decode(Int.self, forKey: .y)
        text = try c.decode(String.self, forKey: .text)
        secret = try c.decodeIfPresent(Bool.self, forKey: .secret) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(text, forKey: .text)
        if secret { try c.encode(true, forKey: .secret) }
    }
}

public struct BattleMap: Codable, Equatable, Sendable {
    public static let maxSide = 60

    /// 地面、困难地形、挡路但不挡视线的障碍、实心；最后一个只出现在发给玩家的地图里，表示还没探索
    public static let floor = UInt8(ascii: ".")
    public static let rough = UInt8(ascii: "~")
    public static let obstacle = UInt8(ascii: "o")
    public static let solid = UInt8(ascii: "#")
    public static let unknown = UInt8(ascii: "?")

    public var id: String
    public var title: String
    public var width: Int
    public var height: Int
    /// 每格的距离
    public var cellSize: Double
    public var unit: String
    /// 每行一个字符串，每格一个字符
    public var rows: [String]
    public var edges: [MapEdge]
    public var labels: [MapLabel]
    /// 有名字的房间或区域
    public var areas: [PlanRoom]
    public var fog: FogMode
    /// 一片漆黑：只有光源照到的地方和身边一格看得清
    public var dark: Bool

    public init(
        id: String = "", title: String = "", width: Int = 0, height: Int = 0, cellSize: Double = 1, unit: String = "",
        rows: [String] = [], edges: [MapEdge] = [], labels: [MapLabel] = [], areas: [PlanRoom] = [], fog: FogMode = .off, dark: Bool = false
    ) {
        self.id = id; self.title = title; self.width = width; self.height = height
        self.cellSize = cellSize; self.unit = unit; self.rows = rows; self.edges = edges
        self.labels = labels; self.areas = areas; self.fog = fog; self.dark = dark
    }

    enum CodingKeys: String, CodingKey { case id, title, width, height, cellSize, unit, rows, edges, labels, areas, fog, dark }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        cellSize = try c.decodeIfPresent(Double.self, forKey: .cellSize) ?? 1
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        rows = try c.decodeIfPresent([String].self, forKey: .rows) ?? []
        edges = try c.decodeIfPresent([MapEdge].self, forKey: .edges) ?? []
        labels = try c.decodeIfPresent([MapLabel].self, forKey: .labels) ?? []
        areas = try c.decodeIfPresent([PlanRoom].self, forKey: .areas) ?? []
        fog = try c.decodeIfPresent(FogMode.self, forKey: .fog) ?? .off
        dark = try c.decodeIfPresent(Bool.self, forKey: .dark) ?? false
        // 尺寸与内容对不上时，后面按下标取格子会越界
        let sides = 0...BattleMap.maxSide
        guard sides.contains(width), sides.contains(height), rows.count == height, rows.allSatisfy({ $0.utf8.count == width }) else {
            throw DecodingError.dataCorruptedError(forKey: .rows, in: c, debugDescription: "地图的大小与内容不一致")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(cellSize, forKey: .cellSize)
        try c.encode(unit, forKey: .unit)
        try c.encode(rows, forKey: .rows)
        try c.encode(edges, forKey: .edges)
        try c.encode(labels, forKey: .labels)
        try c.encode(areas, forKey: .areas)
        if fog != .off { try c.encode(fog, forKey: .fog) }
        if dark { try c.encode(true, forKey: .dark) }
    }

    public static func blank(_ width: Int, _ height: Int) -> BattleMap {
        BattleMap(width: width, height: height, rows: Array(repeating: String(repeating: ".", count: width), count: height))
    }

    public static func corners(_ a: Cell, _ b: Cell) -> (Cell, Cell) {
        (Cell(min(a.x, b.x), min(a.y, b.y)), Cell(max(a.x, b.x), max(a.y, b.y)))
    }

    public static func box(_ r: PlanRoom) throws -> (Cell, Cell) {
        corners(try Cell.parse(r.from), try Cell.parse(r.to))
    }
}

/// 寻路结果。cost 按格计，困难地形每格算两格；cells 不含起点。
public struct MapPath: Equatable, Sendable {
    public let cost: Int
    public let cells: [Cell]
}

/// 地图上的全部计算，只用整数，保证各端结果相同。
public final class MapGrid {
    public static let anyBudget = 100_000
    private static let unit = 4096
    // 先直后斜，同样长的路优先走直线
    private static let steps: [(Int, Int)] = [(0, -1), (1, 0), (0, 1), (-1, 0), (1, -1), (1, 1), (-1, 1), (-1, -1)]

    public let width: Int
    public let height: Int
    private let ground: [UInt8]
    private var moveN: [Bool]
    private var moveW: [Bool]
    private var sightN: [Bool]
    private var sightW: [Bool]

    public init(_ map: BattleMap) {
        width = map.width
        height = map.height
        var cells: [UInt8] = []
        cells.reserveCapacity(map.width * map.height)
        for r in map.rows { cells.append(contentsOf: Array(r.utf8)) }
        ground = cells
        // 多一行一列，最外侧的下边和右边也有位置
        let size = (map.width + 1) * (map.height + 1)
        moveN = Array(repeating: false, count: size)
        moveW = moveN
        sightN = moveN
        sightW = moveN
        for e in map.edges {
            if e.x < 0 || e.y < 0 || e.x > width || e.y > height { continue }
            if e.kind == .door && e.open { continue }
            let i = e.y * (width + 1) + e.x
            let blind = e.kind != .window
            if e.side == "n" {
                moveN[i] = true
                if blind { sightN[i] = true }
            } else {
                moveW[i] = true
                if blind { sightW[i] = true }
            }
        }
    }

    private func inside(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height }
    public func inside(_ c: Cell) -> Bool { inside(c.x, c.y) }
    private func at(_ x: Int, _ y: Int) -> UInt8 { ground[y * width + x] }
    public func at(_ c: Cell) -> UInt8 { at(c.x, c.y) }

    private func passable(_ c: Cell) -> Bool {
        guard inside(c) else { return false }
        let g = at(c)
        return g != BattleMap.solid && g != BattleMap.obstacle && g != BattleMap.unknown
    }

    /// 相邻两格之间的边是否挡住。只用于上下左右。
    private func shut(_ sight: Bool, _ x: Int, _ y: Int, _ dx: Int, _ dy: Int) -> Bool {
        if dx != 0 {
            let i = y * (width + 1) + (dx > 0 ? x + 1 : x)
            return sight ? sightW[i] : moveW[i]
        }
        let i = (dy > 0 ? y + 1 : y) * (width + 1) + x
        return sight ? sightN[i] : moveN[i]
    }

    // MARK: - 距离

    /// 两个棋子之间最近的格数，斜走算一格。大体型以左上角为准。
    public static func distance(_ a: Cell, _ b: Cell, _ sizeA: Int = 1, _ sizeB: Int = 1) -> Int {
        func gap(_ a: Int, _ sa: Int, _ b: Int, _ sb: Int) -> Int {
            max(0, max(b - (a + sa - 1), a - (b + sb - 1)))
        }
        return max(gap(a.x, sizeA, b.x, sizeB), gap(a.y, sizeA, b.y, sizeB))
    }

    public static func footprint(_ at: Cell, _ size: Int) -> [Cell] {
        if size == 1 { return [at] }
        var out: [Cell] = []
        for y in 0..<size {
            for x in 0..<size { out.append(Cell(at.x + x, at.y + y)) }
        }
        return out
    }

    // MARK: - 移动

    private func step(_ c: Cell, _ dx: Int, _ dy: Int, _ blocked: Set<Cell>) -> Bool {
        let to = Cell(c.x + dx, c.y + dy)
        if !passable(to) || blocked.contains(to) { return false }
        if dx == 0 || dy == 0 { return !shut(false, c.x, c.y, dx, dy) }
        // 斜走不能擦过墙角
        func corner(_ x: Int, _ y: Int) -> Bool {
            guard inside(x, y) else { return false }
            let g = at(x, y)
            return g != BattleMap.solid && g != BattleMap.unknown
        }
        if !corner(c.x + dx, c.y) || !corner(c.x, c.y + dy) { return false }
        if shut(false, c.x, c.y, dx, 0) || shut(false, c.x, c.y, 0, dy) { return false }
        return !shut(false, c.x + dx, c.y, 0, dy) && !shut(false, c.x, c.y + dy, dx, 0)
    }

    /// 从起点出发的最短路。goal 为空时走遍 budget 以内的格子。
    private func walk(_ start: Cell, _ size: Int, _ blocked: Set<Cell>, _ budget: Int, _ goal: Cell?) -> (cost: [Cell: Int], from: [Cell: Cell]) {
        guard inside(start), width > 0, height > 0 else { return ([:], [:]) }
        let total = width * height
        var best = [Int](repeating: Int.max, count: total)
        var fromIdx = [Int](repeating: -1, count: total)
        var done = [Bool](repeating: false, count: total)
        var blockedMask: [Bool]? = nil
        if !blocked.isEmpty {
            var mask = [Bool](repeating: false, count: total)
            for c in blocked where inside(c) { mask[c.y * width + c.x] = true }
            blockedMask = mask
        }
        let startIdx = start.y * width + start.x
        let goalIdx = goal.map { $0.y * width + $0.x } ?? -1
        best[startIdx] = 0

        func stepFast(_ cx: Int, _ cy: Int, _ dx: Int, _ dy: Int) -> Bool {
            let tx = cx + dx, ty = cy + dy
            guard inside(tx, ty) else { return false }
            let g = at(tx, ty)
            if g == BattleMap.solid || g == BattleMap.obstacle || g == BattleMap.unknown { return false }
            if let mask = blockedMask, mask[ty * width + tx] { return false }
            if dx == 0 || dy == 0 { return !shut(false, cx, cy, dx, dy) }
            let hc = at(tx, cy), vc = at(cx, ty)
            if hc == BattleMap.solid || hc == BattleMap.unknown || vc == BattleMap.solid || vc == BattleMap.unknown { return false }
            if shut(false, cx, cy, dx, 0) || shut(false, cx, cy, 0, dy) { return false }
            return !shut(false, tx, cy, 0, dy) && !shut(false, cx, ty, dx, 0)
        }

        let span = (width + 1) * (height + 1)
        var queue = MinHeap()
        queue.push(0, startIdx)
        while let idx = queue.pop() {
            if done[idx] { continue }
            done[idx] = true
            let here = best[idx]
            if idx == goalIdx { break }
            let cx = idx % width, cy = idx / width
            for (dx, dy) in MapGrid.steps {
                let ok: Bool
                if size == 1 {
                    ok = stepFast(cx, cy, dx, dy)
                } else {
                    var allOk = true
                    for oy in 0..<size where allOk {
                        for ox in 0..<size where !stepFast(cx + ox, cy + oy, dx, dy) { allOk = false; break }
                    }
                    ok = allOk
                }
                if !ok { continue }
                let tx = cx + dx, ty = cy + dy
                let toIdx = ty * width + tx
                if done[toIdx] { continue }
                var rough = false
                if size == 1 {
                    rough = at(tx, ty) == BattleMap.rough
                } else {
                    for oy in 0..<size where !rough {
                        for ox in 0..<size where inside(tx + ox, ty + oy) && at(tx + ox, ty + oy) == BattleMap.rough { rough = true; break }
                    }
                }
                // 低位记斜走次数，同样长时少走斜线
                let cost = here + (rough ? 2 : 1) * MapGrid.unit + (dx != 0 && dy != 0 ? 1 : 0)
                if cost / MapGrid.unit > budget || cost >= best[toIdx] { continue }
                best[toIdx] = cost
                fromIdx[toIdx] = idx
                queue.push(cost * span + toIdx, toIdx)
            }
        }
        var costMap: [Cell: Int] = [:]
        var fromMap: [Cell: Cell] = [:]
        for i in 0..<total where done[i] {
            let c = Cell(i % width, i / width)
            costMap[c] = best[i] / MapGrid.unit
            if fromIdx[i] >= 0 {
                fromMap[c] = Cell(fromIdx[i] % width, fromIdx[i] / width)
            }
        }
        return (costMap, fromMap)
    }

    /// 走不到时为空。
    /// - Parameters:
    ///   - blocked: 不能穿过的格子，如敌人所在处
    ///   - occupied: 可以穿过、但不能停下的格子，如队友所在处
    public func path(_ start: Cell, _ goal: Cell, size: Int = 1, blocked: Set<Cell> = [], occupied: Set<Cell> = []) -> MapPath? {
        for c in MapGrid.footprint(goal, size) {
            if !passable(c) || occupied.contains(c) { return nil }
        }
        let r = walk(start, size, blocked, MapGrid.anyBudget, goal)
        guard let total = r.cost[goal] else { return nil }
        var cells: [Cell] = []
        var c = goal
        while c != start {
            cells.append(c)
            guard let prev = r.from[c] else { return nil }
            c = prev
        }
        return MapPath(cost: total, cells: Array(cells.reversed()))
    }

    /// 移动力以内能停下的格子，不含起点，按行列排序。
    public func reach(_ start: Cell, _ budget: Int, size: Int = 1, blocked: Set<Cell> = [], occupied: Set<Cell> = []) -> [Cell] {
        let all = walk(start, size, blocked, budget, nil).cost.keys.filter { c in
            c != start && !MapGrid.footprint(c, size).contains { occupied.contains($0) }
        }
        return all.sorted { a, b in a.y != b.y ? a.y < b.y : a.x < b.x }
    }

    // MARK: - 视线

    /// 两格中心的连线是否畅通。正好经过格角时，两侧有一侧通就算看得见。来回结果相同。
    public func sees(_ a: Cell, _ b: Cell) -> Bool {
        let nx = abs(b.x - a.x), ny = abs(b.y - a.y)
        let sx = (b.x - a.x).signum(), sy = (b.y - a.y).signum()
        var ix = 0, iy = 0, x = a.x, y = a.y
        func clear(_ x: Int, _ y: Int) -> Bool { (x == b.x && y == b.y) || at(x, y) != BattleMap.solid }
        while ix < nx || iy < ny {
            let side = (1 + 2 * ix) * ny - (1 + 2 * iy) * nx
            if side == 0 {
                let one = !shut(true, x, y, sx, 0) && clear(x + sx, y) && !shut(true, x + sx, y, 0, sy)
                let two = !shut(true, x, y, 0, sy) && clear(x, y + sy) && !shut(true, x, y + sy, sx, 0)
                if !one && !two { return false }
                x += sx; y += sy; ix += 1; iy += 1
            } else if side < 0 {
                if shut(true, x, y, sx, 0) { return false }
                x += sx; ix += 1
            } else {
                if shut(true, x, y, 0, sy) { return false }
                y += sy; iy += 1
            }
            if !clear(x, y) { return false }
        }
        return true
    }

    private func all() -> [Cell] {
        var out: [Cell] = []
        out.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width { out.append(Cell(x, y)) }
        }
        return out
    }

    /// 从 at 看得见的格子，range 为视野格数，空表示不限。
    public func view(_ at: Cell, size: Int = 1, range: Int? = nil) -> [Cell] {
        let minX = range.map { max(0, at.x - $0) } ?? 0
        let maxX = range.map { min(width - 1, at.x + size - 1 + $0) } ?? (width - 1)
        let minY = range.map { max(0, at.y - $0) } ?? 0
        let maxY = range.map { min(height - 1, at.y + size - 1 + $0) } ?? (height - 1)
        guard minX <= maxX, minY <= maxY else { return [] }
        let eyes = MapGrid.footprint(at, size).filter { inside($0) }
        guard !eyes.isEmpty else { return [] }
        var out: [Cell] = []
        for y in minY...maxY {
            for x in minX...maxX {
                let c = Cell(x, y)
                if let range, MapGrid.distance(at, c, size) > range { continue }
                if eyes.contains(where: { sees($0, c) }) { out.append(c) }
            }
        }
        return out
    }

    // MARK: - 范围

    /// 法术、爆炸等影响到的格子；被墙挡住的部分不算。
    /// - Parameters:
    ///   - shape: circle 圆形、square 方形、cone 锥形、line 直线
    ///   - length: 半径或长度，按格计
    ///   - toward: 锥形和直线的方向
    public func area(_ shape: String, _ origin: Cell, _ length: Int, toward: Cell? = nil) throws -> [Cell] {
        if !inside(origin) { throw CocError("\(origin) 不在地图里") }
        if length < 0 { throw CocError("范围不能是负数") }
        var ux = 0, uy = 0
        if shape == "cone" || shape == "line" {
            guard let toward, toward != origin else { throw CocError("锥形和直线需要指明朝向哪一格") }
            ux = toward.x - origin.x
            uy = toward.y - origin.y
        } else if shape != "circle" && shape != "square" {
            throw CocError("范围形状只能是 circle、square、cone 或 line")
        }
        let reach = (2 * length + 1) * (2 * length + 1)
        let minX = max(0, origin.x - length), maxX = min(width - 1, origin.x + length)
        let minY = max(0, origin.y - length), maxY = min(height - 1, origin.y + length)
        guard minX <= maxX, minY <= maxY else { return [] }
        var out: [Cell] = []
        for y in minY...maxY {
            for x in minX...maxX {
                let dx = x - origin.x, dy = y - origin.y
                let near = 4 * (dx * dx + dy * dy) <= reach
                let along = dx * ux + dy * uy
                let off = abs(dx * uy - dy * ux)
                let hit: Bool
                switch shape {
                case "circle": hit = near
                case "square": hit = true
                // 锥形的宽度等于所在处到顶点的距离
                case "cone": hit = near && along > 0 && 2 * off <= along
                default: hit = near && along > 0 && 4 * off * off <= ux * ux + uy * uy
                }
                let c = Cell(x, y)
                if hit && sees(origin, c) { out.append(c) }
            }
        }
        return out
    }
}

/// 按数值从小到大取出的队列。
private struct MinHeap {
    private var items: [(Int, Int)] = []

    mutating func push(_ key: Int, _ idx: Int) {
        items.append((key, idx))
        var i = items.count - 1
        while i > 0 {
            let up = (i - 1) / 2
            if items[up].0 <= items[i].0 { break }
            items.swapAt(up, i)
            i = up
        }
    }

    mutating func pop() -> Int? {
        guard let top = items.first else { return nil }
        let last = items.removeLast()
        if items.isEmpty { return top.1 }
        items[0] = last
        var i = 0
        while true {
            var next = i
            let left = 2 * i + 1, right = left + 1
            if left < items.count && items[left].0 < items[next].0 { next = left }
            if right < items.count && items[right].0 < items[next].0 { next = right }
            if next == i { break }
            items.swapAt(i, next)
            i = next
        }
        return top.1
    }
}
