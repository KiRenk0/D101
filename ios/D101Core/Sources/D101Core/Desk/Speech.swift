import Foundation

/// 要朗读的一段话。
public struct SpeechLine: Codable, Equatable, Sendable {
    /// kp、座位编号，或 npc:名字；同一角色的嗓音始终相同
    public var role: String
    public var text: String

    public init(role: String, text: String) {
        self.role = role; self.text = text
    }
}

/// 朗读什么、用什么嗓音。播放由各端的系统语音负责。
public enum Speech {
    private static let pitches = [-6, -4, -2, 2, 4, 6]
    private static let breakRx = Rx.make("\\r\\n|[\\r\\f\\u0085\\u2028\\u2029]")
    private static let linkRx = Rx.make("\\[([^\\]\\n]*)\\]\\([^)\\n]*\\)")
    private static let markRx = Rx.make("[*_`#>~|]+")
    private static let spaceRx = Rx.make("[ \\t]+")
    private static let sentenceRx = Rx.make("[^。！？!?；;…\\n]+[。！？!?；;…]*[”’」』）)]*|[。！？!?；;…]+")

    /// 公用扬声器只读所有人都看得到的内容。私密内容、暗骰和场外发言不读；真人玩家自己说的话也不用再读一遍。
    public static func of(_ e: GameEvent, seats: [Seat]) -> SpeechLine? {
        guard e.vis == .public else { return nil }
        let role: String
        let text: String
        switch e.kind {
        case .message(let m):
            switch m.channel {
            case .narration: role = Seat.kp
            case .npc: role = "npc:\(m.speaker)"
            case .say, .action:
                guard seats.first(where: { $0.id == e.by })?.control == .ai else { return nil }
                role = e.by
            case .ooc: return nil
            }
            text = m.text
        case .scene(let s):
            role = Seat.kp
            text = "\(s.title)。\(s.description)"
        default:
            return nil
        }
        let said = clean(text)
        return said.isEmpty ? nil : SpeechLine(role: role, text: said)
    }

    /// 去掉排版符号，换行当作停顿。
    public static func clean(_ text: String) -> String {
        let lines = Rx.replace(breakRx, in: text, with: "\n")
        let words = Rx.replace(markRx, in: Rx.replace(linkRx, in: lines, with: "$1"), with: "")
        return Rx.replace(spaceRx, in: words, with: " ")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// 按句子分段，每段不太长，打断时停得快。长度按 UTF-16 码元算，与另外两端一致。
    public static func split(_ text: String, max: Int = 120) -> [String] {
        let limit = Swift.max(2, max)
        let source = text as NSString
        var parts: [String] = []
        var now: [UInt16] = []
        for m in sentenceRx.matches(in: text, options: [], range: NSRange(location: 0, length: source.length)) {
            let one = Array(source.substring(with: m.range).trimmingCharacters(in: .whitespacesAndNewlines).utf16)
            if one.isEmpty { continue }
            if !now.isEmpty && now.count + one.count > limit {
                parts.append(String(decoding: now, as: UTF16.self))
                now = []
            }
            now += one
            while now.count > limit {
                // 不把一个字切成两半
                let cut = UTF16.isTrailSurrogate(now[limit]) ? limit - 1 : limit
                parts.append(String(decoding: now[..<cut], as: UTF16.self))
                now = Array(now[cut...])
            }
        }
        if !now.isEmpty { parts.append(String(decoding: now, as: UTF16.self)) }
        return parts
    }

    /// 音高，-10 到 10。主持人用原声，其他角色按名字固定一个，各设备相同。
    public static func pitch(_ role: String) -> Int {
        if role == Seat.kp { return 0 }
        var hash: UInt32 = 2_166_136_261
        for unit in role.utf16 { hash = (hash ^ UInt32(unit)) &* 16_777_619 }
        return pitches[Int(hash % UInt32(pitches.count))]
    }
}
