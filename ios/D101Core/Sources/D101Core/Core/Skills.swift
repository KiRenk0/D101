import Foundation

public enum Skills {
    public static let credit = "信用评级"
    public static let mythos = "克苏鲁神话"
    public static let brawl = "格斗:斗殴"

    private static var t: RuleTables { GameData.rules }
    public static let all: [String] = Array(t.skills.keys)

    private static let spacesRx = Rx.make("[\(CocChars.wsClass)]+")
    private static let marksRx = Rx.make("[★☆●○*Ω]")
    private static let bracketRx = Rx.make("[（(【\\[]([^）)】\\]]*)[）)】\\]]?\\z")
    private static let zhEnRx = Rx.make("([\\u4e00-\\u9fff]+)[(/]?([A-Za-z]{2,4})\\)?")
    private static let enZhRx = Rx.make("([A-Za-z]{2,4})[(/]?([\\u4e00-\\u9fff]+)\\)?")

    /// 统一技能名写法：全半角、括号专精、常见别名。
    public static func normalize(_ raw: String) -> String {
        var s = Dice.halfWidth(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        s = Rx.replace(spacesRx, in: s, with: "")
        s = Rx.replace(marksRx, in: s, with: "")
        if let m = Rx.firstMatch(bracketRx, s), let r = Rx.range(m, in: s) {
            let inner = Rx.group(m, 1, in: s) ?? ""
            s = String(s[..<r.lowerBound]) + (inner.isEmpty ? "" : ":\(inner)")
        }
        while s.hasSuffix(":") { s.removeLast() }
        if s.lowercased() == "cm" { s = "CM" }
        if let mapped = t.aliases[s] { return mapped }
        guard let idx = s.firstIndex(of: ":") else { return s }
        let group = String(s[..<idx])
        let rest = String(s[s.index(after: idx)...])
        let full = "\(t.groupAliases[group] ?? group):\(rest)"
        return t.aliases[full] ?? full
    }

    public static func base(_ name: String, attrs: Attrs) -> Int {
        if let b = t.skills[name] {
            if let s = b.stringValue {
                return s == "EDU" ? attrs.EDU : attrs.DEX / 2
            }
            return b.intValue ?? 0
        }
        if let sb = t.specialBase[name] { return sb }
        let group = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
        return t.skillGroups[group] ?? 0
    }

    public static func isKnown(_ name: String) -> Bool {
        if t.skills[name] != nil || t.specialBase[name] != nil { return true }
        guard name.contains(":") else { return false }
        let group = String(name.prefix(while: { $0 != ":" }))
        return t.skillGroups[group] != nil
    }

    /// 返回属性代码、LUCK、SAN，或 nil。
    public static func attrOf(_ name: String) -> String? {
        t.attrAliases[name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()]
    }

    /// 去掉空白、冒号和中英并列写法，返回标签本身，如“力量 STR：”→“力量”。
    public static func cleanLabel(_ raw: String) -> String {
        var s = Rx.replace(spacesRx, in: Dice.halfWidth(raw), with: "")
        while s.hasSuffix(":") || s.hasSuffix("=") { s.removeLast() }
        let pair: (String, String)?
        if let m = Rx.firstMatch(zhEnRx, s), Rx.range(m, in: s) == (s.startIndex..<s.endIndex),
           let zh = Rx.group(m, 1, in: s), let en = Rx.group(m, 2, in: s) {
            pair = (zh, en)
        } else if let m = Rx.firstMatch(enZhRx, s), Rx.range(m, in: s) == (s.startIndex..<s.endIndex),
                  let en = Rx.group(m, 1, in: s), let zh = Rx.group(m, 2, in: s) {
            pair = (zh, en)
        } else {
            return s
        }
        guard let (zh, en) = pair else { return s }
        if let a = attrOf(zh), a == attrOf(en) { return zh }
        if let v = t.vitals[zh], v == t.vitals[en.uppercased()] { return zh }
        return s
    }
}
