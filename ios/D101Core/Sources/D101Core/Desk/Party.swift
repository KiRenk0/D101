import Foundation

/// 分头行动时的一组人。名字所有人都看得到。
public struct PartyGroup: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var seats: [String]

    public init(id: String, title: String, seats: [String]) {
        self.id = id; self.title = title; self.seats = seats
    }
}

/// 队伍怎样分组、镜头在哪一组。groups 为空表示会合。
public struct SplitBody: Codable, Equatable, Sendable {
    public var groups: [PartyGroup]
    /// 镜头所在那组的编号
    public var focus: String
    public var note: String

    public init(groups: [PartyGroup], focus: String, note: String = "") {
        self.groups = groups; self.focus = focus; self.note = note
    }

    enum CodingKeys: String, CodingKey { case groups, focus, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try c.decode([PartyGroup].self, forKey: .groups)
        focus = try c.decode(String.self, forKey: .focus)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// 分头行动时谁能看到什么。所有写入都经过这里，不靠主持人自己记得保密。
public enum Party {
    /// 这件事发生在谁那里；空表示不随分组变化，如场外发言、投票和安全牌。
    private static func place(_ e: GameEvent, by: String) -> String? {
        switch e.kind {
        case .message(let m): return m.channel == .ooc ? nil : by
        case .check(let b): return b.seatId ?? by
        case .test(let b): return b.seatId ?? by
        case .san(let b): return b.seatId
        case .status(let b): return b.seatId
        case .ruling(let b): return b.seatId
        case .rulingAnswer(let b): return b.seatId
        case .boost(let b): return b.seatId
        case .downtime(let b): return b.seatId
        case .roll, .draw, .clue, .handout, .scene, .combat, .standing, .prop: return by
        case .stash, .map, .clock, .wall, .safety, .vote, .rulingNote, .houseRule, .split, .memory, .consequence, .time, .place, .route, .travel, .base, .summary, .assistant, .seat, .retract: return nil
        }
    }

    /// 公开的剧情内容收窄到发生地那一组；场外发言、投票、安全牌等不变。
    /// - Parameter by: 写入者；KP 写的算在镜头所在的那组
    public static func scoped(_ s: GameState, _ e: GameEvent, by: String) -> GameEvent {
        guard s.split != nil, e.vis == .public, let seat = place(e, by: by) else { return e }
        let seats: [String]
        if seat == Seat.kp {
            guard let here = s.focusGroup else { return e }
            seats = here.seats
        } else {
            seats = s.groupOf(seat)?.seats ?? [seat]
        }
        var next = e
        next.meta.vis = .seats(seats)
        return next
    }

    /// 镜头切到现在这组之后，主持人已经讲了几轮。
    public static func stayed(_ live: [GameEvent]) -> Int {
        var turns = 0
        var last = ""
        for e in live {
            if case .split = e.kind {
                turns = 0
                last = ""
            }
            guard case .message(let m) = e.kind, m.channel != .ooc else { continue }
            if e.by == Seat.kp && last != Seat.kp { turns += 1 }
            last = e.by
        }
        return turns
    }

    public static func describe(_ b: SplitBody, who: (String) -> String) -> String {
        b.groups.map { g in "\(g.title)（\(g.seats.map { who($0) }.joined(separator: "、"))）" }.joined(separator: "；")
    }
}
