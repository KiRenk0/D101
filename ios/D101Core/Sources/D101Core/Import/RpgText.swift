import Foundation

public struct RpgImport: Codable, Equatable, Sendable {
    public let character: Character
    public let warnings: [String]
    public let needsAi: Bool
}

public enum RpgText {
    private static let wordPat = "(?:[A-Za-z]+(?: [A-Za-z]+)+|[A-Za-z\\u4e00-\\u9fff][A-Za-z\\u4e00-\\u9fff:]*)"
    private static let fieldRx = Rx.make("(姓名|名字|角色名|种族|文化背景|出身|职业|性别|年龄|玩家)[\(CocChars.wsClass)]*[:=][\(CocChars.wsClass)]*([^\(CocChars.wsClass),;|，；、。]+)")
    private static let pairRx = Rx.make("(\(wordPat))[\(CocChars.wsClass)]*[:=]?[\(CocChars.wsClass)]*([+\\-]?[0-9]{1,4})(?![0-9dD])(?:[\(CocChars.wsClass)]*/[\(CocChars.wsClass)]*([0-9]{1,4}))?")
    private static let diceExprRx = Rx.make("[0-9]*[\(CocChars.wsClass)]*[dD][\(CocChars.wsClass)]*[0-9]+(?:[\(CocChars.wsClass)]*[+\\-][\(CocChars.wsClass)]*[0-9]+)?")
    private static let jobLevelRx = Rx.make("(.+?)([0-9]{1,2})级?")

    private static func vital(_ name: String) -> String? {
        switch name.uppercased() {
        case "HP", "生命", "生命值", "体力": return "hp"
        case "AC", "护甲等级", "防御等级", "SP", "护甲", "护甲值", "躯干护甲": return "armor"
        case "头部护甲", "头盔": return "head"
        case "等级", "LV", "LEVEL", "职业等级": return "level"
        case "年龄": return "age"
        case "人性": return "humanity"
        default: return nil
        }
    }

    private static func word(_ s: String) -> String { "(?<![\\p{L}\\p{N}_])\(s)(?![\\p{L}\\p{N}_])" }
    private static func either(_ zh: String, _ codes: String...) -> NSRegularExpression {
        Rx.make("\(zh)|\(codes.map(word).joined(separator: "|"))", options: [.caseInsensitive])
    }

    private static let empathyRx = either("共情", "EMP")
    private static let reflexRx = either("反应", "REF")
    private static let wisdomRx = either("感知", "WIS")
    private static let charismaRx = either("魅力", "CHA")
    private static let cocOnlyRx = either("体型|教育", "SIZ", "EDU")

    public static func guess(_ text: String) -> RuleSystem {
        if Rx.contains(empathyRx, text) && Rx.contains(reflexRx, text) { return .cpred }
        if Rx.contains(wisdomRx, text) && Rx.contains(charismaRx, text) && !Rx.contains(cocOnlyRx, text) { return .dnd5e }
        return .coc7
    }

    public static func parse(_ system: RuleSystem, _ input: String, source: CardSource = .text) -> RpgImport {
        let def = RpgSystem.of(system)
        let dnd = system == .dnd5e
        let cp = system == .cpred
        let text = Dice.halfWidth(input).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let fields = Rx.allMatches(fieldRx, text)
        func get(_ keys: String...) -> String {
            for m in fields {
                if let k = Rx.group(m, 1, in: text), keys.contains(k), let v = Rx.group(m, 2, in: text) {
                    return v
                }
            }
            return ""
        }
        let name = get("姓名", "名字", "角色名")
        var job = get("职业")
        if job.isEmpty { job = def.classes.first(where: { text.contains($0.name) })?.name ?? "" }
        var level = 0
        if let m = Rx.firstMatch(jobLevelRx, job), Rx.range(m, in: job) == (job.startIndex..<job.endIndex),
           let jName = Rx.group(m, 1, in: job), let lvStr = Rx.group(m, 2, in: job), let lv = Int(lvStr) {
            job = jName
            level = lv
        }

        var stats: [String: Int] = [:]
        var raw: [(String, Int, Bool)] = []
        var vitals: [String: Int] = [:]
        var maxHpVal: Int?
        let cleaned = Rx.replace(diceExprRx, in: text, with: " ")
        for m in Rx.allMatches(pairRx, cleaned) {
            guard let label = Rx.group(m, 1, in: cleaned),
                  let numStr = Rx.group(m, 2, in: cleaned),
                  let v = Int(numStr) else { continue }
            let topStr = Rx.group(m, 3, in: cleaned) ?? ""
            if let kind = vital(label.trimmingCharacters(in: .whitespacesAndNewlines)) {
                vitals[kind] = v
                if kind == "hp" && !topStr.isEmpty, let t = Int(topStr) { maxHpVal = t }
                continue
            }
            let key = RpgRules.canonical(system, label.trimmingCharacters(in: .whitespacesAndNewlines))
            if !def.stats.contains(key) {
                raw.append((key, v, numStr.hasPrefix("+") || numStr.hasPrefix("-")))
            } else if stats[key] == nil {
                stats[key] = v
            }
        }
        if let lv = vitals["level"] { level = lv }
        level = max(1, min(99, level == 0 ? (cp ? 4 : 1) : level))

        var skills: [String: Int] = [:]
        var saves: [String] = []
        var saveSet = Set<String>()
        for (k, v, signed) in raw {
            if system == .custom {
                let kk = String(k.prefix(60))
                if skills[kk] == nil { skills[kk] = max(-999, min(999, v)) }
            } else if cp {
                let group = String(k.prefix(while: { $0 != ":" }))
                if let sk = def.skills[group] {
                    let kk = String(k.prefix(60))
                    if skills[kk] == nil {
                        let lvl = v > 10 ? v - (stats[sk.stat] ?? 5) : v
                        skills[kk] = max(0, min(10, lvl))
                    }
                }
            } else {
                let isSave = k.hasSuffix("豁免")
                let stat: String? = isSave ? RpgRules.canonical(system, String(k.dropLast(2))) : def.skills[k]?.stat
                guard let st = stat, def.stats.contains(st), signed else { continue }
                let over = v - RpgRules.mod(stats[st] ?? 10)
                let prof = RpgRules.proficiency(level)
                if over < prof { continue }
                if isSave {
                    if saveSet.insert(st).inserted { saves.append(st) }
                } else {
                    skills[k] = over >= prof * 2 ? 2 : 1
                }
            }
        }

        let missing = def.stats.filter { stats[$0] == nil }
        var warnings: [String] = []
        if !missing.isEmpty {
            warnings.append("未识别到属性：\(missing.joined(separator: "、"))（暂按 \(dnd ? 10 : 5) 处理）")
        }
        if vitals["hp"] == nil { warnings.append("未识别到生命值") }
        if name.isEmpty { warnings.append("未识别到姓名") }
        if skills.isEmpty { warnings.append("未识别到技能") }
        for (k, v) in stats.sorted(by: { $0.key < $1.key }) {
            let range = dnd ? 1...30 : 0...20
            if !range.contains(v) { warnings.append("\(k)为 \(v)，超出常见范围") }
        }

        let blank = RpgChargen.blank(system)
        var allStats = blank.rpg!.stats
        for (k, v) in stats { allStats[k] = max(-999, min(999, v)) }
        let hpOpt = vitals["hp"]
        let defaultHp = cp ? (10 + 5 * (((allStats["体格"] ?? 0) + (allStats["意志"] ?? 0) + 1) / 2)) : 10
        let hpMax = max(1, min(999, maxHpVal ?? hpOpt ?? defaultHp))
        let cls = def.job(job)
        let resources: [RpgResource]
        if dnd, let cls {
            resources = RpgChargen.classResources(def, cls, min(level, 20), allStats)
        } else if cp {
            let maxHum = max(0, min(999, (allStats["共情"] ?? 0) * 10))
            let curHum = max(0, min(maxHum, vitals["humanity"] ?? maxHum))
            resources = [RpgResource(name: RpgRules.humanity, cur: curHum, max: maxHum)]
        } else {
            resources = []
        }
        let armor = vitals["armor"]
        var card = blank
        card.source = source
        card.backstory = String(input.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20000))
        let cleanName = String(name.prefix(60))
        card.name = cleanName.isEmpty ? blank.name : cleanName
        card.occupation = String(job.prefix(60))
        card.gender = String(get("性别").prefix(20))
        card.playerName = String(get("玩家").prefix(60))
        card.age = max(1, min(999, vitals["age"] ?? 25))
        card.hpMax = hpMax
        card.hp = max(0, min(hpMax, hpOpt ?? hpMax))
        card.luck = cp ? max(0, min(999, allStats["幸运"] ?? 0)) : 0
        card.rpg = RpgSheet(
            origin: String(get("种族", "文化背景", "出身").prefix(60)),
            level: level,
            stats: allStats,
            skills: skills,
            saves: saves,
            armor: max(0, min(999, armor ?? blank.rpg!.armor)),
            headArmor: max(0, min(999, vitals["head"] ?? (cp ? (armor ?? 0) : 0))),
            resources: resources
        )
        return RpgImport(character: card, warnings: warnings, needsAi: system == .custom ? skills.isEmpty : !missing.isEmpty)
    }

    public static func from(_ system: RuleSystem, file: CardImport) -> RpgImport {
        let x = parse(system, file.text, source: file.draft.source)
        guard file.draft.source == .tavern else { return x }
        var c = x.character
        let n = String((file.draft.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        if !n.isEmpty { c.name = n }
        c.avatar = file.draft.avatar.flatMap { $0.isEmpty ? nil : $0 }
        c.backstory = String(file.draft.backstory.prefix(20000))
        return RpgImport(character: c, warnings: x.warnings, needsAi: true)
    }
}
