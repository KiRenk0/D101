import Foundation

public struct Allocation: Codable, Equatable, Sendable {
    public var occupation: [String: Int]
    public var interest: [String: Int]
    public var occupationOrder: [String]
    public var interestOrder: [String]

    public init(occupation: [String: Int] = [:], interest: [String: Int] = [:], occupationOrder: [String] = [], interestOrder: [String] = []) {
        self.occupation = occupation
        self.interest = interest
        self.occupationOrder = occupationOrder
        self.interestOrder = interestOrder
    }

    public static func == (lhs: Allocation, rhs: Allocation) -> Bool {
        lhs.occupation == rhs.occupation && lhs.interest == rhs.interest
    }

    enum CodingKeys: String, CodingKey { case occupation, interest }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        occupation = try c.decodeIfPresent([String: Int].self, forKey: .occupation) ?? [:]
        interest = try c.decodeIfPresent([String: Int].self, forKey: .interest) ?? [:]
        occupationOrder = []
        interestOrder = []
    }
}

public struct AllocationCheck: Codable, Equatable, Sendable {
    public let errors: [String]
    public let occupationLeft: Int
    public let interestLeft: Int
}

public enum Chargen {
    public static let skillCap = 90
    private static var t: RuleTables { GameData.rules }

    public static func find(_ name: String) -> Occupation? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.occupations.first { $0.name == trimmed }
    }

    public static func occupationPoints(_ o: Occupation, attrs a: Attrs) -> Int {
        let bonus = o.plus?.map { a[$0] * 2 }.max() ?? 0
        return a.EDU * o.edu + bonus
    }

    public static func interestPoints(_ a: Attrs) -> Int { a.INT * 2 }

    // MARK: - 属性

    public static func rollAttrs(rng: Rng = Dice.crypto) -> Attrs {
        Attrs.of { attr in
            let expr = t.attrDice[attr.rawValue] ?? "3D6*5"
            return (try? Dice.roll(expr, rng: rng).total) ?? 50
        }
    }

    public static func rollLuck(age: Int, rng: Rng = Dice.crypto) throws -> Int {
        let expr = t.attrDice["LUCK"] ?? "3D6*5"
        func once() throws -> Int { try Dice.roll(expr, rng: rng).total }
        return try Rules.ageRule(age).luckTwice ? max(once(), once()) : once()
    }

    public static func checkPointBuy(_ a: Attrs) -> [String] {
        let r = t.pointBuy
        let sum = Attr.allCases.reduce(0) { $0 + a[$1] }
        var errors = Attr.allCases
            .filter { a[$0] < r.min || a[$0] > r.max }
            .map { "\(Rules.name($0))须在 \(r.min)–\(r.max) 之间" }
        if sum != r.total {
            errors.append("属性合计须为 \(r.total)，当前 \(sum)")
        }
        return errors
    }

    public static func autoAgeSplit(_ a: Attrs, age: Int) throws -> [Attr: Int]? {
        let rule = try Rules.ageRule(age)
        var split: [Attr: Int] = [:]
        func left(_ k: Attr) -> Int { a[k] - (split[k] ?? 0) }
        for _ in 0..<rule.deduct {
            guard var top = rule.deductFrom.first else { return nil }
            for k in rule.deductFrom.dropFirst() {
                if left(k) > left(top) { top = k }
            }
            if left(top) <= 1 { return nil }
            split[top, default: 0] += 1
        }
        return split
    }

    // MARK: - 技能分配

    private static func matches(_ pattern: String, _ skill: String) -> Bool {
        if pattern == "*" { return true }
        if pattern.hasSuffix(":*") { return skill.hasPrefix(String(pattern.dropLast(1))) }
        return pattern == skill
    }

    private static func slotsOf(_ o: Occupation) -> [[String]] {
        var slots: [[String]] = o.skills.map { [$0] }
        for c in o.choices ?? [] {
            for _ in 0..<c.pick { slots.append(c.from) }
        }
        for _ in 0..<o.free { slots.append(["*"]) }
        return slots
    }

    public static func unmatchedSkills(_ o: Occupation, _ skills: [String]) -> [String] {
        let slots = slotsOf(o)
        var owner = [String?](repeating: nil, count: slots.count)
        func place(_ skill: String, _ tried: inout Set<Int>) -> Bool {
            for i in slots.indices {
                if tried.contains(i) || !slots[i].contains(where: { matches($0, skill) }) { continue }
                tried.insert(i)
                if let old = owner[i] {
                    if place(old, &tried) {
                        owner[i] = skill
                        return true
                    }
                } else {
                    owner[i] = skill
                    return true
                }
            }
            return false
        }
        return skills.filter { skill in
            var tried = Set<Int>()
            return !place(skill, &tried)
        }
    }

    public static func describe(_ o: Occupation) -> String {
        func show(_ s: String) -> String { s.replacingOccurrences(of: ":*", with: "（任一专精）") }
        var parts = o.skills.map(show)
        for c in o.choices ?? [] {
            parts.append("从[\(c.from.map(show).joined(separator: "、"))]选 \(c.pick) 项")
        }
        if o.free > 0 { parts.append("任意自选 \(o.free) 项") }
        return parts.joined(separator: "；")
    }

    public static func skillValues(_ a: Attrs, _ x: Allocation) -> [String: Int] {
        var values: [String: Int] = [:]
        for (k, v) in orderedEntries(x.occupation, order: x.occupationOrder) + orderedEntries(x.interest, order: x.interestOrder) where v != 0 {
            values[k] = (values[k] ?? Skills.base(k, attrs: a)) + v
        }
        return values
    }

    public static func check(_ a: Attrs, occupation o: Occupation, allocation x: Allocation, cap: Int = skillCap) -> AllocationCheck {
        var errors: [String] = []
        var seen = Set<String>()
        func addErr(_ msg: String) {
            if seen.insert(msg).inserted { errors.append(msg) }
        }
        let allEntries = orderedEntries(x.occupation, order: x.occupationOrder) + orderedEntries(x.interest, order: x.interestOrder)
        for (k, v) in allEntries {
            if v < 0 { addErr("\(k)的点数须为非负整数") }
            if k == Skills.mythos {
                addErr("车卡时不能给克苏鲁神话加点")
            } else if !Skills.isKnown(k) {
                addErr("没有“\(k)”这个技能")
            }
        }
        let occKeys = orderedEntries(x.occupation, order: x.occupationOrder)
            .filter { $0.0 != Skills.credit && $0.1 > 0 }.map(\.0)
        let bad = unmatchedSkills(o, occKeys)
        if !bad.isEmpty {
            addErr("职业点不能用于：\(bad.joined(separator: "、"))（\(o.name)的本职技能为：\(describe(o))）")
        }
        var values: [String: Int] = [:]
        var valOrder: [String] = []
        for (k, v) in allEntries where v != 0 {
            if values[k] == nil { valOrder.append(k) }
            values[k] = (values[k] ?? Skills.base(k, attrs: a)) + v
        }
        for k in valOrder where k != Skills.credit {
            let v = values[k]!
            let maxAllowed = max(cap, Skills.base(k, attrs: a))
            if v > maxAllowed { addErr("\(k)为 \(v)，超过上限 \(cap)") }
        }
        let credit = values[Skills.credit] ?? 0
        if credit < o.credit[0] || credit > o.credit[1] {
            addErr("信用评级须在 \(o.credit[0])–\(o.credit[1]) 之间，当前 \(credit)")
        }
        let op = occupationPoints(o, attrs: a)
        let ip = interestPoints(a)
        let ol = op - x.occupation.values.reduce(0, +)
        let il = ip - x.interest.values.reduce(0, +)
        if ol < 0 { addErr("职业点超支 \(-ol) 点（上限 \(op)）") }
        if il < 0 { addErr("兴趣点超支 \(-il) 点（上限 \(ip)）") }
        return AllocationCheck(errors: errors, occupationLeft: ol, interestLeft: il)
    }

    public static func fit(_ a: Attrs, occupation o: Occupation, allocation x: Allocation, cap: Int = skillCap) -> Allocation {
        func clean(_ r: [String: Int], _ order: [String]) -> [(String, Int)] {
            orderedEntries(r, order: order)
                .filter { $0.0 != Skills.credit && $0.0 != Skills.mythos && Skills.isKnown($0.0) && $0.1 > 0 }
                .enumerated()
                .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
                .map(\.element)
        }
        var room: [String: Int] = [:]
        func spread(_ want: [(String, Int)], _ points: Int) -> ([String: Int], [String]) {
            var budget = points
            var result: [String: Int] = [:]
            var resOrder: [String] = []
            func give(_ k: String, _ n: Int) {
                let space = room[k] ?? max(0, cap - Skills.base(k, attrs: a))
                let g = min(n, min(space, budget))
                if g <= 0 { return }
                if result[k] == nil { resOrder.append(k) }
                result[k, default: 0] += g
                room[k] = space - g
                budget -= g
            }
            let totalWant = max(Int64(1), want.reduce(Int64(0)) { $0 + Int64($1.1) })
            let scale = min(1.0, Double(budget) / Double(totalWant))
            for (k, v) in want { give(k, Int(floor(Double(v) * scale))) }
            var moved = true
            while budget > 0 && moved {
                let before = budget
                for (k, _) in want { give(k, 5) }
                moved = budget < before
            }
            return (result, resOrder)
        }
        let wanted = clean(x.occupation, x.occupationOrder)
        let bad = Set(unmatchedSkills(o, wanted.map(\.0)))
        let filteredOcc = wanted.filter { !bad.contains($0.0) }
        let occ = filteredOcc.isEmpty ? o.skills.filter { !$0.hasSuffix(":*") }.map { ($0, 1) } : filteredOcc
        let rawCredit = (x.occupation[Skills.credit] ?? 0) + (x.interest[Skills.credit] ?? 0)
        let credit = max(o.credit[0], min(o.credit[1], rawCredit))
        var (occupation, occOrder) = spread(occ, occupationPoints(o, attrs: a) - credit)
        if credit > 0 {
            if occupation[Skills.credit] == nil { occOrder.append(Skills.credit) }
            occupation[Skills.credit] = credit
        }
        let cleanedInterest = clean(x.interest, x.interestOrder)
        let hobby = cleanedInterest.isEmpty ? [("聆听", 1), ("侦查", 1), ("闪避", 1)] : cleanedInterest
        let (interest, intOrder) = spread(hobby, interestPoints(a))
        return Allocation(occupation: occupation, interest: interest, occupationOrder: occOrder, interestOrder: intOrder)
    }
}
