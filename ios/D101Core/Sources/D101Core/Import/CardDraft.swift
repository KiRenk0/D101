import Foundation

public struct CardDraft: Codable, Equatable, Sendable {
    public var source: CardSource
    public var name: String?
    public var playerName: String?
    public var occupation: String?
    public var age: Int?
    public var gender: String?
    public var residence: String?
    public var birthplace: String?
    public var attrs: [Attr: Int]
    public var luck: Int?
    public var hp: Int?
    public var hpMax: Int?
    public var mp: Int?
    public var mpMax: Int?
    public var san: Int?
    public var skills: [String: Int]
    public var weapons: [Weapon]
    public var items: [String]
    public var cash: String?
    public var backstory: String
    public var avatar: String?
    public var warnings: [String]

    public init(
        source: CardSource, name: String? = nil, playerName: String? = nil, occupation: String? = nil,
        age: Int? = nil, gender: String? = nil, residence: String? = nil, birthplace: String? = nil,
        attrs: [Attr: Int] = [:], luck: Int? = nil, hp: Int? = nil, hpMax: Int? = nil,
        mp: Int? = nil, mpMax: Int? = nil, san: Int? = nil, skills: [String: Int] = [:],
        weapons: [Weapon] = [], items: [String] = [], cash: String? = nil,
        backstory: String = "", avatar: String? = nil, warnings: [String] = []
    ) {
        self.source = source; self.name = name; self.playerName = playerName; self.occupation = occupation
        self.age = age; self.gender = gender; self.residence = residence; self.birthplace = birthplace
        self.attrs = attrs; self.luck = luck; self.hp = hp; self.hpMax = hpMax
        self.mp = mp; self.mpMax = mpMax; self.san = san; self.skills = skills
        self.weapons = weapons; self.items = items; self.cash = cash
        self.backstory = backstory; self.avatar = avatar; self.warnings = warnings
    }
}

struct DraftSlot: Hashable {
    let key: String
    let attr: Attr?
    let loose: Bool
}

public enum Drafts {
    private static var t: RuleTables { GameData.rules }
    private static let looseNameRx = Rx.make("灵感|知识|idea|know", options: [.caseInsensitive])

    public static func missingAttrs(_ d: CardDraft) -> [Attr] {
        Attr.allCases.filter { d.attrs[$0] == nil }
    }

    static func textField(_ label: String) -> String? {
        t.textFields[label.uppercased()] ?? t.textFields[label]
    }

    static func setText(_ d: inout CardDraft, field: String, value: String) {
        switch field {
        case "name": d.name = d.name ?? value
        case "playerName": d.playerName = d.playerName ?? value
        case "occupation": d.occupation = d.occupation ?? value
        case "gender": d.gender = d.gender ?? value
        case "residence": d.residence = d.residence ?? value
        case "birthplace": d.birthplace = d.birthplace ?? value
        default: break
        }
    }

    static func slotOf(_ label: String) -> DraftSlot? {
        let s = Skills.cleanLabel(label)
        if let v = t.vitals[s.uppercased()] {
            return DraftSlot(key: v, attr: nil, loose: false)
        }
        guard let a = Skills.attrOf(s) else { return nil }
        if a == "LUCK" { return DraftSlot(key: "luck", attr: nil, loose: false) }
        if a == "SAN" { return DraftSlot(key: "san", attr: nil, loose: false) }
        return DraftSlot(key: a, attr: Attr(rawValue: a), loose: Rx.matches(looseNameRx, s))
    }

    @discardableResult
    public static func put(_ d: inout CardDraft, label: String, value: Int, acceptUnknown: Bool = false) -> Bool {
        if let slot = slotOf(label) {
            if let attr = slot.attr {
                if !slot.loose || d.attrs[attr] == nil { d.attrs[attr] = value }
                return true
            }
            switch slot.key {
            case "hp": d.hp = value
            case "mp": d.mp = value
            case "san": d.san = value
            case "luck": d.luck = value
            case "age": d.age = value
            default: break
            }
            return true
        }
        let name = Skills.normalize(Skills.cleanLabel(label))
        if !Skills.isKnown(name) && !acceptUnknown { return false }
        d.skills[name] = value
        return true
    }

    public static func toCharacter(_ d: CardDraft) -> Character {
        func clamp(_ n: Int) -> Int { max(0, min(999, n)) }
        let attrs = Attrs.of { clamp(d.attrs[$0] ?? 50) }
        let skills = d.skills.mapValues(clamp).filter { $0.value != Skills.base($0.key, attrs: attrs) }
        let age = (d.age.flatMap { $0 >= 1 ? clamp($0) : nil }) ?? 25
        let rawName = (d.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var c = Character.create(name: String((rawName.isEmpty ? "未命名调查员" : rawName).prefix(60)), attrs: attrs, age: age, skills: skills)
        let hpMax = d.hpMax.map(clamp)
        let mpMax = d.mpMax.map(clamp)
        c.source = d.source
        c.playerName = CocChars.cut(d.playerName, 60)
        c.occupation = CocChars.cut(d.occupation, 60)
        c.gender = CocChars.cut(d.gender, 20)
        c.residence = CocChars.cut(d.residence, 100)
        c.birthplace = CocChars.cut(d.birthplace, 100)
        c.weapons = Array(d.weapons.prefix(30))
        c.items = d.items.prefix(100).map { String($0.prefix(200)) }
        c.cash = CocChars.cut(d.cash, 200)
        c.backstory = String(d.backstory.prefix(20000))
        c.avatar = d.avatar.flatMap { $0.isEmpty ? nil : $0 }
        c.luck = clamp(d.luck ?? c.luck)
        c.hpMax = hpMax
        c.mpMax = mpMax
        c.hp = clamp(d.hp ?? hpMax ?? c.hp)
        c.mp = clamp(d.mp ?? mpMax ?? c.mp)
        c.san = clamp(d.san ?? c.san)
        return c
    }

    public static func review(_ d: CardDraft) -> [String] {
        var out = d.warnings
        let missing = missingAttrs(d)
        if !missing.isEmpty {
            out.append("未识别到属性：\(missing.map { Rules.name($0) }.joined(separator: "、"))（暂按 50 处理）")
        }
        if d.luck == nil { out.append("未识别到幸运（暂按 50 处理）") }
        if d.name == nil || d.name!.isEmpty { out.append("未识别到姓名") }
        for a in Attr.allCases {
            guard let v = d.attrs[a] else { continue }
            if v >= 1 && v <= 18 {
                out.append("\(Rules.name(a))为 \(v)，可能是第六版数值（第七版需 ×5）")
            } else if v > 99 {
                out.append("\(Rules.name(a))为 \(v)，超出常人范围")
            }
        }
        if d.skills.isEmpty { out.append("未识别到技能") }
        return out
    }
}
