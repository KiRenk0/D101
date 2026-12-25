import Foundation

public struct WorldItem: Equatable, Identifiable, Sendable {
    public let name: String
    public let kind: String // "npc" 或 "place"
    public let firstSeq: Int
    public let lastSeq: Int
    public let count: Int
    public let summary: String
    public let note: String
    public let custom: Bool
    public var id: String { "\(kind):\(name)" }
}

public enum WorldDirectory {
    private struct Seen {
        var first: Int
        var last: Int
        var count: Int
        var summary: String
    }

    public static func build(visibleState: GameState, notes: WorldNotes? = nil) -> [WorldItem] {
        let npcNoteMap = notes?.npcs ?? [:]
        let placeNoteMap = notes?.places ?? [:]
        let pcNames = Set(visibleState.seats.filter { $0.id != Seat.kp }.map { $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })

        var places: [String: Seen] = [:]
        var npcs: [String: Seen] = [:]

        func touch(_ map: inout [String: Seen], _ rawName: String, seq: Int, summary: String = "") {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { return }
            if var cur = map[name] {
                cur.first = min(cur.first, seq)
                cur.last = max(cur.last, seq)
                cur.count += 1
                if !summary.isEmpty { cur.summary = summary }
                map[name] = cur
            } else {
                map[name] = Seen(first: seq, last: seq, count: 1, summary: summary)
            }
        }

        for ev in visibleState.events {
            switch ev.kind {
            case .scene(let sc):
                var sum = [sc.time ?? "", sc.description].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " · ")
                if sum.count > 80 { sum = String(sum.prefix(80)) + "…" }
                touch(&places, sc.title, seq: ev.seq, summary: sum)
            case .message(let m):
                if m.channel == .npc && !pcNames.contains(m.speaker.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    touch(&npcs, m.speaker, seq: ev.seq, summary: "曾在对话中出现")
                }
            case .check(let c):
                if c.seatId == nil && !pcNames.contains(c.name.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    touch(&npcs, c.name, seq: ev.seq, summary: "\(c.skillName)检定")
                }
            case .test(let t):
                if t.seatId == nil && !pcNames.contains(t.name.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    touch(&npcs, t.name, seq: ev.seq, summary: "\(t.skillName)检定")
                }
            case .combat(let cb):
                for x in cb.combat?.order ?? [] {
                    if x.seatId == nil && !pcNames.contains(x.name.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        let inj: String
                        if let i = x.injury, !i.isEmpty {
                            inj = i
                        } else if let hp = x.hp, let hpMax = x.hpMax, hpMax > 0 {
                            inj = Rules.enemyInjury(hp: hp, hpMax: hpMax)
                        } else {
                            inj = "参与战斗"
                        }
                        touch(&npcs, x.name, seq: ev.seq, summary: inj)
                    }
                }
            default:
                break
            }
        }

        var out: [WorldItem] = []
        for (name, info) in npcs.sorted(by: { $0.value.last > $1.value.last }) {
            out.append(WorldItem(name: name, kind: "npc", firstSeq: info.first, lastSeq: info.last, count: info.count, summary: info.summary, note: npcNoteMap[name] ?? "", custom: false))
        }
        for (name, note) in npcNoteMap.sorted(by: { $0.key < $1.key }) where npcs[name] == nil {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                out.append(WorldItem(name: trimmed, kind: "npc", firstSeq: 0, lastSeq: 0, count: 0, summary: "手动记录", note: note, custom: true))
            }
        }
        for (name, info) in places.sorted(by: { $0.value.last > $1.value.last }) {
            out.append(WorldItem(name: name, kind: "place", firstSeq: info.first, lastSeq: info.last, count: info.count, summary: info.summary, note: placeNoteMap[name] ?? "", custom: false))
        }
        for (name, note) in placeNoteMap.sorted(by: { $0.key < $1.key }) where places[name] == nil {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                out.append(WorldItem(name: trimmed, kind: "place", firstSeq: 0, lastSeq: 0, count: 0, summary: "手动记录", note: note, custom: true))
            }
        }
        return out
    }
}
