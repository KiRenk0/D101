import Foundation

/// 随机表的一行或牌堆里的一种牌。牌堆里 from–to 的个数就是张数。
public struct RandomRow: Codable, Equatable, Sendable {
    public var from: Int
    public var to: Int
    public var text: String

    public init(from: Int, to: Int, text: String) {
        self.from = from; self.to = to; self.text = text
    }
}

/// 随机表或牌堆，存在资料库里。内容只给房主和 KP 看，玩家只看到抽出的结果。
public struct RandomTable: Codable, Equatable, Sendable, Identifiable {
    public static let maxRows = 1000

    public var id: String
    public var title: String
    /// 牌堆：抽出的不放回，抽完再洗
    public var deck: Bool
    /// 掷什么骰子，牌堆不用
    public var dice: String
    public var rows: [RandomRow]
    public var createdAt: Int64

    public init(id: String, title: String = "", deck: Bool = false, dice: String = "", rows: [RandomRow] = [], createdAt: Int64 = 0) {
        self.id = id; self.title = title; self.deck = deck; self.dice = dice; self.rows = rows; self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey { case id, title, deck, dice, rows, createdAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        deck = try c.decodeIfPresent(Bool.self, forKey: .deck) ?? false
        dice = try c.decodeIfPresent(String.self, forKey: .dice) ?? ""
        rows = try c.decodeIfPresent([RandomRow].self, forKey: .rows) ?? []
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
    }

    /// 检查长度与取值。来自文件或备份的必须先过这里。
    @discardableResult
    public func checked() throws -> RandomTable {
        guard let head = rows.first, let tail = rows.last, rows.count <= Self.maxRows,
              rows.allSatisfy({ (1...500).contains($0.text.trimmingCharacters(in: .whitespacesAndNewlines).count) && $0.to >= $0.from }) else {
            throw CocError("每行应为 1–500 字")
        }
        for i in rows.indices.dropFirst() where rows[i].from != rows[i - 1].to + 1 {
            throw CocError("第 \(i + 1) 行的编号接不上前一行")
        }
        if tail.to - head.from >= Self.maxRows { throw CocError("总数不能超过 \(Self.maxRows)") }
        if deck { return self }
        let range = try Dice.range(dice)
        if range.min == head.from && range.max == tail.to { return self }
        throw CocError("\(dice) 会掷出 \(range.min)–\(range.max)，编号却是 \(head.from)–\(tail.to)")
    }

    /// 写回可以编辑的文字。
    public func toText() -> String {
        if deck {
            return rows.map { $0.to > $0.from ? "\($0.text)×\($0.to - $0.from + 1)" : $0.text }.joined(separator: "\n")
        }
        let first = rows.first?.from ?? 0
        let last = rows.last?.to ?? 0
        let plain = first > 0 && last % first == 0 && dice == "\(first)D\(last / first)"
        let body = rows.map { $0.to > $0.from ? "\($0.from)-\($0.to)：\($0.text)" : "\($0.from)：\($0.text)" }.joined(separator: "\n")
        return plain ? body : "骰子：\(dice)\n\(body)"
    }

    /// 牌堆的总张数
    public var cards: Int { (rows.last?.to ?? 0) - (rows.first?.from ?? 1) + 1 }

    /// 牌堆里还没抽出的牌。drawn 为上次洗牌后抽出的；改过牌堆后，已经没有的牌不影响其余。
    public func left(_ drawn: [String]) -> [String] {
        var all = rows.flatMap { r in Array(repeating: r.text, count: r.to - r.from + 1) }
        for d in drawn {
            if let i = all.firstIndex(of: d) { all.remove(at: i) }
        }
        return all
    }

    /// 抽一次。结果只由骰子决定。
    public func draw(_ drawn: [String], rng: Rng) throws -> DrawBody {
        if !deck {
            let roll = try Dice.roll(dice, rng: rng)
            guard let row = rows.first(where: { $0.from <= roll.total && roll.total <= $0.to }) else { throw CocError("随机表的编号与骰子对不上") }
            return DrawBody(tableId: id, title: title, text: row.text, roll: roll)
        }
        let now = left(drawn)
        let from = now.isEmpty ? left([]) : now
        return DrawBody(tableId: id, title: title, text: from[rng(from.count) - 1], left: from.count - 1, shuffled: now.isEmpty)
    }

    // MARK: - 读取文字

    private static let ws = "[\(CocChars.wsClass)]"
    private static let numbered = Rx.make("([0-9]{1,3})(?:\(ws)*[-–—~～至]\(ws)*([0-9]{1,3}))?(\(ws)*[:：.、,，|)）]\(ws)*|\(ws)+)([^\(CocChars.wsClass)].*)")
    private static let copies = Rx.make("([^\(CocChars.wsClass)].*?)\(ws)*[×xX*]\(ws)*([0-9]{1,3})")
    private static let header = Rx.make("(?:骰子|dice)\(ws)*[:：]\(ws)*(.+)", options: [.caseInsensitive])

    /// 从文字读出各行。写了编号（“1-3：雨”）时按编号，否则逐行依次编号，行尾“×3”表示占三份。
    /// 第一行可以写“骰子：2D6”。编号不连续或与骰子对不上时抛出。
    public static func parse(_ text: String, deck: Bool, id: String = "", title: String = "") throws -> RandomTable {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var dice = ""
        if let head = lines.first, let m = Rx.fullMatch(header, head) {
            dice = Dice.normalize(Rx.group(m, 1, in: head) ?? "")
            lines.removeFirst()
        }
        if lines.isEmpty { throw CocError("还没有内容，每行写一条") }
        if lines.count > maxRows { throw CocError("最多 \(maxRows) 行") }

        var rows: [RandomRow] = []
        var loose = false
        for l in lines {
            guard let m = Rx.fullMatch(numbered, l), let from = Rx.group(m, 1, in: l), let mark = Rx.group(m, 3, in: l), let body = Rx.group(m, 4, in: l) else {
                rows = []
                break
            }
            rows.append(RandomRow(from: number(from), to: number(Rx.group(m, 2, in: l) ?? from), text: unquote(body)))
            if mark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { loose = true }
        }
        let gap = rows.indices.first { i in rows[i].to < rows[i].from || (i > 0 && rows[i].from != rows[i - 1].to + 1) }
        if let gap {
            // 只用空格隔开时，“3 个哥布林”也会被当成编号，编号不连续就按普通文字处理
            if !loose { throw CocError("第 \(gap + 1) 行的编号接不上前一行") }
            rows = []
        }
        if rows.isEmpty {
            var next = 1
            for l in lines {
                var body = l
                var n = 1
                if let m = Rx.fullMatch(copies, l), let part = Rx.group(m, 1, in: l), let times = Rx.group(m, 2, in: l) {
                    body = part
                    n = max(1, Int(times) ?? 1)
                }
                rows.append(RandomRow(from: next, to: next + n - 1, text: unquote(body)))
                next += n
            }
        }
        if deck { dice = "" } else if dice.isEmpty { dice = try guess(rows.first?.from ?? 0, rows.last?.to ?? 0) }
        return try RandomTable(id: id, title: title, deck: deck, dice: dice, rows: rows).checked()
    }

    /// 随程序附带的牌堆和随机表。
    public static func samples() throws -> [RandomTable] {
        try JsonCodec.decode([RandomTable].self, from: GameData.text("tables.json")).map { try $0.checked() }
    }

    /// 百分骰的 00 是 100。
    private static func number(_ s: String) -> Int { s == "00" ? 100 : (Int(s) ?? 0) }

    private static func unquote(_ s: String) -> String {
        guard s.count > 1, s.hasPrefix("\""), s.hasSuffix("\"") else { return s }
        return String(s.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
    }

    /// 1–20 是 1D20，2–12 是 2D6。
    private static func guess(_ from: Int, _ to: Int) throws -> String {
        if from > 0 && to % from == 0 { return "\(from)D\(to / from)" }
        throw CocError("编号从 \(from) 到 \(to)，看不出用什么骰子。请在第一行写明，例如“骰子：2D6”")
    }
}
