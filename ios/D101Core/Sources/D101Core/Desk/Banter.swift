import Foundation

public enum PaceLength: String, Codable, CaseIterable, Equatable, Sendable {
    case normal, short, long
}

/// AI 队友的话多话少：最多一人、只在被点名时开口、最多两人。
public enum PaceMates: String, Codable, CaseIterable, Equatable, Sendable {
    case normal, quiet, lively
}

public enum PaceStop: String, Codable, CaseIterable, Equatable, Sendable {
    case normal, often, rare
}

/// 开桌约定里的节奏。全部为默认值时不写进存档，也不改变提示词。
public struct Pace: Codable, Equatable, Sendable {
    public var length: PaceLength
    public var mates: PaceMates
    public var stop: PaceStop

    public init(length: PaceLength = .normal, mates: PaceMates = .normal, stop: PaceStop = .normal) {
        self.length = length; self.mates = mates; self.stop = stop
    }

    enum CodingKeys: String, CodingKey { case length, mates, stop }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        length = try c.decodeIfPresent(PaceLength.self, forKey: .length) ?? .normal
        mates = try c.decodeIfPresent(PaceMates.self, forKey: .mates) ?? .normal
        stop = try c.decodeIfPresent(PaceStop.self, forKey: .stop) ?? .normal
    }

    /// 默认值不写出，与另外两端一致。
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if length != .normal { try c.encode(length, forKey: .length) }
        if mates != .normal { try c.encode(mates, forKey: .mates) }
        if stop != .normal { try c.encode(stop, forKey: .stop) }
    }

    /// 写给主持人的说明；没有特别约定时为空。
    public func forKp() -> String {
        var lines: [String] = []
        if length == .short { lines.append("- 叙述从简，每次大约 50–120 字。") }
        if length == .long { lines.append("- 叙述可以细一些，每次大约 200–500 字。") }
        if stop == .often { lines.append("- 多停下来：一出现需要玩家选择或反应的地方就停，不要连着推进。") }
        if stop == .rare { lines.append("- 过场可以连续推进；遇到危险、重要选择或有人要对玩家说话时仍要停下。") }
        if lines.isEmpty { return "" }
        return "# 节奏\n玩家事先约定的节奏，与前面的字数建议不同时以这里为准。\n\(lines.joined(separator: "\n"))"
    }
}

/// 谁该接话。只看文字，不请求模型。
public enum Banter {
    /// AI 队友这时没有话要说时的回答
    public static let silence = "【沉默】"

    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·・•."))
    private static let brackets = CharacterSet(charactersIn: "【】[]（）()。.…")
    private static let everyoneRx = Rx.make("(?:你们|大家|各位)[^。！!\\n]*[？?]")

    /// 可以用来叫这个人的称呼：全名、外文名的各部分、中文名去掉姓。
    public static func aliases(_ name: String) -> [String] {
        let full = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = [full] + full.components(separatedBy: separators)
        let scalars = full.unicodeScalars
        if (3...4).contains(scalars.count) && scalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) {
            all.append(String(full.suffix(2)))
        }
        var seen = Set<String>()
        return all.filter { $0.utf16.count >= 2 && seen.insert($0).inserted }
    }

    /// 这些话点到了哪些队友，按被提到的先后排列。问“大家”时是所有人。
    public static func called(_ mates: [(id: String, name: String)], said: [String]) -> [String] {
        let text = said.joined(separator: "\n")
        if Rx.contains(everyoneRx, text) { return mates.map { $0.id } }
        var found: [(at: Int, order: Int, id: String)] = []
        for (order, mate) in mates.enumerated() {
            let spots = aliases(mate.name).compactMap { alias -> Int? in
                text.range(of: alias, options: .literal)?.lowerBound.utf16Offset(in: text)
            }
            if let at = spots.min() { found.append((at: at, order: order, id: mate.id)) }
        }
        return found.sorted { ($0.at, $0.order) < ($1.at, $1.order) }.map { $0.id }
    }

    /// 没人被点名时，最久没说话的先开口；同样久的按座位顺序。
    /// - Parameter speakers: 全部发言者，按先后排列
    public static func waiting(_ mates: [String], speakers: [String], count: Int) -> [String] {
        let ranked = mates.enumerated().map { order, id in
            (last: speakers.lastIndex(of: id) ?? -1, order: order, id: id)
        }
        return ranked.sorted { ($0.last, $0.order) < ($1.last, $1.order) }.prefix(max(0, count)).map { $0.id }
    }

    /// 模型表示没有话要说。
    public static func silent(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: brackets)
        return t.isEmpty || t == "沉默"
    }

    /// 已经几轮没有开口、而别人在说话的真人玩家。主持人会自然地给他们一个机会。
    public static func quiet(_ speakers: [String], players: [String], rounds: Int = 3) -> [String] {
        var turn = 0
        var last: [String: Int] = [:]
        for p in players { last[p] = 0 }
        for (i, who) in speakers.enumerated() {
            if who != Seat.kp {
                if last[who] != nil { last[who] = turn }
            } else if i > 0 && speakers[i - 1] != Seat.kp {
                turn += 1
            }
        }
        let latest = last.values.max() ?? 0
        return players.filter { p in
            let mine = last[p] ?? 0
            return turn - mine >= rounds && latest > mine
        }
    }
}
