import Foundation

public enum BagKind: String, Codable, CaseIterable, Equatable, Sendable {
    case other, weapon, armor, consumable, tool, document, valuable
}

/// 背包里的一件（或一叠）物品。
public struct BagItem: Codable, Equatable, Identifiable, Sendable {
    /// 同一背包内唯一。由名称生成，如“绷带”“绷带#2”
    public var id: String
    public var name: String
    public var count: Int
    public var kind: BagKind
    public var note: String?
    /// 单件重量；为空时按物品表估计
    public var weight: Double?
    public var equipped: Bool
    public var container: Bool
    /// 容器能装的重量；为空表示不限
    public var capacity: Double?
    /// 所在容器的编号；容器本身不能再放进容器
    public var inside: String?

    public init(
        id: String = "", name: String = "", count: Int = 1, kind: BagKind = .other, note: String? = nil, weight: Double? = nil,
        equipped: Bool = false, container: Bool = false, capacity: Double? = nil, inside: String? = nil
    ) {
        self.id = id; self.name = name; self.count = count; self.kind = kind; self.note = note; self.weight = weight
        self.equipped = equipped; self.container = container; self.capacity = capacity; self.inside = inside
    }

    enum CodingKeys: String, CodingKey { case id, name, count, kind, note, weight, equipped, container, capacity, inside }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
        kind = try c.decodeIfPresent(BagKind.self, forKey: .kind) ?? .other
        note = try c.decodeIfPresent(String.self, forKey: .note)
        weight = try c.decodeIfPresent(Double.self, forKey: .weight)
        equipped = try c.decodeIfPresent(Bool.self, forKey: .equipped) ?? false
        container = try c.decodeIfPresent(Bool.self, forKey: .container) ?? false
        capacity = try c.decodeIfPresent(Double.self, forKey: .capacity)
        inside = try c.decodeIfPresent(String.self, forKey: .inside)
    }

    /// 默认值不写出，与另外两端一致。
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(count, forKey: .count)
        if kind != .other { try c.encode(kind, forKey: .kind) }
        try c.encodeIfPresent(note, forKey: .note)
        try c.encodeIfPresent(weight, forKey: .weight)
        if equipped { try c.encode(true, forKey: .equipped) }
        if container { try c.encode(true, forKey: .container) }
        try c.encodeIfPresent(capacity, forKey: .capacity)
        try c.encodeIfPresent(inside, forKey: .inside)
    }
}

public struct BagLoad: Codable, Equatable, Sendable {
    public let weight: Double
    /// 负重上限；为空表示不限
    public let limit: Double?
    public let unit: String
    public let over: Bool
}

/// 常见物品的分类与重量，只用来补全没有填写的内容。
public struct GearInfo: Codable, Equatable, Sendable {
    public let name: String
    public let kind: BagKind
    public let weight: Double?
}

/// 背包的全部计算。旧版只有一串文字（items），这里能从文字得到物品，也总能写回文字。
/// 只有文字表达不了的内容才另存 bag，因此旧存档的格式不变。
public enum Backpack {
    public static let maxEntries = 100
    public static let maxCount = 9999

    private static let gear: [String: [GearInfo]] = {
        do {
            return try JsonCodec.decode([String: [GearInfo]].self, from: GameData.text("items.json"))
        } catch {
            fatalError("读取内嵌 items.json 失败：\(error)")
        }
    }()
    private static let gearExactDnd: [String: GearInfo] = {
        var map: [String: GearInfo] = [:]
        for g in gear["dnd5e"] ?? [] where map[g.name] == nil { map[g.name] = g }
        return map
    }()
    private static let gearExactCommon: [String: GearInfo] = {
        var map: [String: GearInfo] = [:]
        for g in gear["common"] ?? [] where map[g.name] == nil { map[g.name] = g }
        return map
    }()
    private static let stackRx = Rx.make("(.*[^ \\t\\u3000])(?:[ \\t\\u3000]*×[ \\t\\u3000]*|[ \\t\\u3000]+[xX*][ \\t\\u3000]*)([1-9][0-9]{0,3})")
    private static let digitsRx = Rx.make("[0-9.]+")

    // MARK: - 文字与物品互换

    /// “绷带×3”读作 3 份绷带；没写数量时 count 为空。
    public static func parse(_ text: String) -> (name: String, count: Int?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = Rx.fullMatch(stackRx, t), let name = Rx.group(m, 1, in: t), let num = Rx.group(m, 2, in: t),
              !Rx.matches(digitsRx, name) else { return (t, nil) }
        return (name, Int(num))
    }

    public static func format(_ x: BagItem) -> String { x.count == 1 ? x.name : "\(x.name)×\(x.count)" }
    public static func names(_ list: [BagItem]) -> String { list.map(format).joined(separator: "、") }

    private static func unique(_ used: [BagItem], _ name: String) -> String {
        let ids = Set(used.map(\.id))
        if !ids.contains(name) { return name }
        var n = 2
        while ids.contains("\(name)#\(n)") { n += 1 }
        return "\(name)#\(n)"
    }

    private static func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// 以文字为准，沿用 bag 里同名物品的详细信息。旧版软件只会改文字，靠这里对齐。
    public static func of(_ items: [String], _ bag: [BagItem]?) -> [BagItem] {
        if let bag, !bag.isEmpty, bag.map(format) == items { return bag }
        var left = bag ?? []
        // 先认出原有的物品，新物品的编号才不会与它们冲突
        var known = [BagItem?](repeating: nil, count: items.count)
        for i in items.indices {
            if let j = left.firstIndex(where: { format($0) == items[i] }) { known[i] = left.remove(at: j) }
        }
        for i in items.indices where known[i] == nil {
            let p = parse(items[i])
            if let j = left.firstIndex(where: { $0.name == p.name }) {
                var near = left.remove(at: j)
                near.count = p.count ?? 1
                known[i] = near
            }
        }
        var result: [BagItem] = []
        result.reserveCapacity(items.count)
        var usedIds = Set<String>(minimumCapacity: items.count * 2)
        for k in known { if let k { usedIds.insert(k.id) } }
        for i in items.indices where !blank(items[i]) {
            if let x = known[i] {
                result.append(x)
            } else {
                let p = parse(items[i])
                var id = p.name
                if !usedIds.insert(id).inserted {
                    var n = 2
                    while !usedIds.insert("\(p.name)#\(n)").inserted { n += 1 }
                    id = "\(p.name)#\(n)"
                }
                result.append(BagItem(id: id, name: p.name, count: p.count ?? 1))
            }
        }
        return tidy(result)
    }

    /// 写回存档格式。文字足以还原时不另存 bag。
    public static func write(_ list: [BagItem]) -> (items: [String], bag: [BagItem]?) {
        let items = list.map(format)
        return (items, of(items, nil) == list ? nil : list)
    }

    /// 容器不在了，里面的东西就放回外面。
    private static func tidy(_ list: [BagItem]) -> [BagItem] {
        let boxes = Set(list.filter(\.container).map(\.id))
        return list.map { x in
            guard let box = x.inside, x.container || !boxes.contains(box) else { return x }
            var y = x
            y.inside = nil
            return y
        }
    }

    // MARK: - 增减

    public static func find(_ list: [BagItem], _ text: String) throws -> BagItem {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = parse(t).name
        if let x = list.first(where: { $0.id == t }) { return x }
        if let x = list.first(where: { format($0) == t }) { return x }
        if let x = list.first(where: { $0.name == name }) { return x }
        let near = name.isEmpty ? [] : list.filter { $0.name.contains(name) || name.contains($0.name) }
        if near.count == 1 { return near[0] }
        throw CocError("没有“\(t)”。现有物品：\(list.isEmpty ? "无" : names(list))")
    }

    /// 取出若干件。整件取走容器时连同里面的东西一起取走。
    public static func take(_ list: [BagItem], id: String, count: Int? = nil) throws -> (left: [BagItem], taken: [BagItem]) {
        guard let item = list.first(where: { $0.id == id }) else { throw CocError("这件物品已经不在背包里了") }
        let n = count ?? item.count
        if n < 1 { throw CocError("数量至少为 1") }
        if n > item.count { throw CocError("\(item.name)只有 \(item.count) 件") }
        var taken = item
        taken.count = n
        taken.inside = nil
        taken.equipped = false
        if n < item.count {
            let left = list.map { x -> BagItem in
                guard x.id == id else { return x }
                var y = x
                y.count = item.count - n
                return y
            }
            return (left, [taken])
        }
        let inner = item.container ? list.filter { $0.inside == id } : []
        let gone = Set(inner.map(\.id)).union([id])
        return (list.filter { !gone.contains($0.id) }, [taken] + inner)
    }

    private static func stacks(_ a: BagItem, _ b: BagItem) -> Bool {
        if a.container || b.container { return false }
        var x = a
        x.id = b.id
        x.count = b.count
        return x == b
    }

    /// 放入物品：能叠放的合成一叠，编号重复时另起一个。
    public static func put(_ list: [BagItem], _ added: [BagItem]) throws -> [BagItem] {
        let result = pack(list, added)
        if let x = result.first(where: { $0.count > maxCount }) { throw CocError("\(x.name)最多放 \(maxCount) 件") }
        if result.count > maxEntries { throw CocError("物品最多 \(maxEntries) 种，请先整理") }
        return result
    }

    /// - Parameter split: 一叠放不下时另起一叠，不超过单叠上限
    private static func pack(_ list: [BagItem], _ added: [BagItem], split: Bool = false) -> [BagItem] {
        var result = list
        var renamed: [String: String] = [:]
        for raw in added {
            var x = raw
            if let box = raw.inside { x.inside = renamed[box] ?? box }
            if let i = result.firstIndex(where: { stacks(x, $0) && !(split && $0.count + x.count > maxCount) }) {
                result[i].count += x.count
                continue
            }
            let id = x.id.isEmpty || result.contains(where: { $0.id == x.id }) ? unique(result, x.name) : x.id
            renamed[x.id] = id
            x.id = id
            result.append(x)
        }
        return result
    }

    public static func add(_ list: [BagItem], _ texts: [String]) throws -> [BagItem] {
        var result = list
        for t in texts where !blank(t) {
            let p = parse(t)
            if p.name.count > 200 { throw CocError("物品名称不能超过 200 字") }
            let n = p.count ?? 1
            // 已有同名物品时加在它上面，说明和重量随之沿用
            if let i = result.firstIndex(where: { $0.name == p.name && !$0.container && !$0.equipped }), result[i].count + n <= maxCount {
                result[i].count += n
            } else {
                result = try put(result, [BagItem(name: p.name, count: n)])
            }
        }
        return result
    }

    /// 没写数量时移除全部同名物品，与旧版一致。
    public static func remove(_ list: [BagItem], _ texts: [String]) throws -> (list: [BagItem], removed: [String]) {
        var result = list
        var removed: [String] = []
        for t in texts where !blank(t) {
            var found = try find(result, t)
            let name = found.name
            let has = result.filter { $0.name == name }.reduce(0) { $0 + $1.count }
            var left = parse(t).count ?? has
            if left > has { throw CocError("\(name)只有 \(has) 件") }
            found.count = left
            removed.append(format(found))
            while left > 0, let x = result.first(where: { $0.name == name }) {
                let by = min(left, x.count)
                let r = try take(result, id: x.id, count: by)
                result = r.left
                removed += r.taken.dropFirst().map(format)
                left -= by
            }
        }
        return (result, removed)
    }

    /// 放进容器；box 为空表示取出来。
    public static func store(_ system: RuleSystem, _ list: [BagItem], id: String, box: String?, count: Int? = nil) throws -> [BagItem] {
        guard let item = list.first(where: { $0.id == id }) else { throw CocError("这件物品已经不在背包里了") }
        if item.inside == box { return list }
        if let box {
            guard let into = list.first(where: { $0.id == box }), into.container else { throw CocError("只能放进容器") }
            if item.container { throw CocError("容器不能放进另一个容器") }
            if let max = into.capacity {
                var sum = weightOf(system, item) * Double(count ?? item.count)
                for x in list where x.inside == box { sum += weightOf(system, x) * Double(x.count) }
                if round2(sum) > max { throw CocError("\(into.name)装不下，最多 \(number(max)) \(unit(system))") }
            }
        }
        let r = try take(list, id: id, count: count)
        var moved = r.taken[0]
        moved.inside = box
        return try put(r.left, [moved])
    }

    // MARK: - 重量与分类

    private static func round2(_ v: Double) -> Double { (v * 100 + 0.5).rounded(.down) / 100 }

    public static func number(_ v: Double) -> String {
        var s = String(format: "%.2f", round2(v))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    public static func unit(_ s: RuleSystem) -> String { s == .dnd5e ? "磅" : "千克" }

    /// 物品表里名称相同的一项；没有时取名称包含的最长一项。
    public static func known(_ system: RuleSystem, _ name: String) -> GearInfo? {
        let exact = system == .dnd5e ? gearExactDnd : gearExactCommon
        if let hit = exact[name] { return hit }
        var best: GearInfo?
        for g in gear[system == .dnd5e ? "dnd5e" : "common"] ?? [] {
            if name.contains(g.name) && g.name.count > (best?.name.count ?? 0) { best = g }
        }
        return best
    }

    public static func kindOf(_ system: RuleSystem, _ x: BagItem) -> BagKind {
        x.kind != .other ? x.kind : (known(system, x.name)?.kind ?? .other)
    }

    public static func weightOf(_ system: RuleSystem, _ x: BagItem) -> Double {
        x.weight ?? known(system, x.name)?.weight ?? 0
    }

    /// 总重与上限。角色卡武器栏里的武器按名称计入；只有 D&D 自带上限，其他规则由用户填写。
    public static func load(_ c: Character, _ list: [BagItem]) -> BagLoad {
        var sum = 0.0
        for x in list { sum += weightOf(c.system, x) * Double(x.count) }
        for w in c.weapons { sum += known(c.system, w.name)?.weight ?? 0 }
        let total = round2(sum)
        var limit = c.carryMax
        if limit == nil, c.system == .dnd5e, let str = c.rpg?.stats["力量"] { limit = Double(str * 15) }
        return BagLoad(weight: total, limit: limit, unit: unit(c.system), over: limit.map { total > $0 } ?? false)
    }

    /// 给模型看的一行：装备中的和容器里的都写明。
    public static func describe(_ list: [BagItem]) -> String {
        list.filter { $0.inside == nil }.map { x in
            let inner = x.container ? names(list.filter { $0.inside == x.id }) : ""
            return format(x) + (x.equipped ? "（装备中）" : "") + (inner.isEmpty ? "" : "〔内有 \(inner)〕")
        }.joined(separator: "、")
    }

    // MARK: - 结团

    /// 把 before 到 now 的变化加到 latest 上。数量按名称合计，说明等只在 latest 没改过时更新。
    public static func merge(_ latest: [BagItem], before: [BagItem], now: [BagItem]) -> [BagItem] {
        if latest == before { return now }
        func sum(_ list: [BagItem], _ name: String) -> Int { list.filter { $0.name == name }.reduce(0) { $0 + $1.count } }
        var result = latest
        var seen = Set<String>()
        for name in (before + now).map(\.name) where seen.insert(name).inserted {
            let delta = sum(now, name) - sum(before, name)
            var left = -delta
            while left > 0, let i = result.firstIndex(where: { $0.name == name }) {
                let by = min(left, result[i].count)
                // 只去掉它本身，容器里的东西由各自的变化决定
                if by == result[i].count { result.remove(at: i) } else { result[i].count -= by }
                left -= by
            }
            if delta > 0, var gained = now.first(where: { $0.name == name }) {
                gained.count = delta
                gained.inside = nil
                gained.equipped = false
                // 结团不受上限限制，免得丢东西
                result = pack(result, [gained], split: true)
            }
        }
        for n in now {
            guard let b = before.first(where: { $0.id == n.id && $0.name == n.name }) else { continue }
            var same = n
            same.count = b.count
            if same == b { continue }
            if let i = result.firstIndex(where: { r in
                var y = r
                y.count = b.count
                return y == b
            }) {
                var next = n
                next.count = result[i].count
                result[i] = next
            }
        }
        return tidy(result)
    }

    // MARK: - 校验

    /// 来自文件或网络的背包必须先过这里。
    public static func valid(_ list: [BagItem]) -> Bool {
        list.count <= maxEntries && Set(list.map(\.id)).count == list.count && list.allSatisfy { valid($0) }
    }

    public static func valid(_ x: BagItem) -> Bool {
        func amount(_ v: Double?) -> Bool { v.map { (0...9999).contains($0) } ?? true }
        guard (1...210).contains(x.id.count), !blank(x.name), x.name.count <= 200, (1...maxCount).contains(x.count) else { return false }
        return (x.note?.count ?? 0) <= 500 && amount(x.weight) && amount(x.capacity) && (x.inside?.count ?? 0) <= 210
    }
}
