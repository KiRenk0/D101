import Foundation

public struct SearchHit: Equatable, Identifiable, Sendable {
    public let seq: Int
    public let eventId: String
    public let kind: String
    public let preview: String
    public var id: String { eventId }
}

public enum Transcript {
    private static let emphasisRx = Rx.make("(\\*\\*[^*\\n]+\\*\\*|\\*[^*\\n]+\\*)")

    private static func who(_ seats: [Seat], _ id: String) -> String {
        seats.first(where: { $0.id == id })?.displayName ?? id
    }

    private static func quoted(_ s: String) -> String {
        let trimSet = CharacterSet(charactersIn: "“”\"「」")
        return "“\(s.trimmingCharacters(in: trimSet))”"
    }

    private static func nowText() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: Date())
    }

    public static func plain(_ ev: GameEvent, seats: [Seat]) -> String {
        switch ev.kind {
        case .message(let m):
            switch m.channel {
            case .narration: return m.text
            case .npc, .say: return "\(m.speaker)：\(quoted(m.text))"
            case .ooc: return "\(m.speaker)（场外）：\(m.text)"
            case .action: return "\(m.speaker)：\(m.text)"
            }
        case .roll(let r):
            return "\(r.label)：\(r.result.expr) = \(r.result.total)"
        case .check(let c):
            let pushed = c.pushed ? "孤注一掷 " : ""
            let luck = (c.luckSpent ?? 0) > 0 ? "（花费 \(c.luckSpent!) 点幸运）" : ""
            return "\(c.name) \(pushed)\(c.skillName)：\(Prompts.describeCheck(c.result))\(luck)"
        case .test(let t):
            let reason = (t.reason?.isEmpty == false) ? "（\(t.reason!)）" : ""
            return "\(t.name) \(t.skillName)\(reason)：\(RpgRules.describe(t.result))"
        case .san(let sn):
            let reason = sn.reason.isEmpty ? "" : "（\(sn.reason)）"
            return "\(who(seats, sn.seatId)) 理智检定：掷出 \(sn.result.roll.value) / \(sn.result.before)，损失 \(sn.result.loss) 点\(reason)"
        case .status(let st):
            return st.note.isEmpty ? "" : "\(who(seats, st.seatId))：\(st.note)"
        case .stash(let b):
            return b.note.isEmpty ? "" : "公共物品：\(b.note)"
        case .map(let b):
            return b.note ?? ""
        case .clock(let b):
            return b.note
        case .draw(let b):
            return Desk.text(b)
        case .safety(let k):
            return "安全牌：\(Desk.name(k))"
        case .vote(let b):
            return Desk.text(b)
        case .ruling(let b):
            let check = b.check.isEmpty ? "" : "\n检定：\(b.check)"
            let risk = b.risk.isEmpty ? "" : "\n可能的代价：\(b.risk)"
            return "\(who(seats, b.seatId))的打算：\(b.goal)\(check)\(risk)"
        case .rulingNote(let b):
            return b.fail.isEmpty ? "" : "失败的后果：\(b.fail)"
        case .rulingAnswer(let b):
            return "\(who(seats, b.seatId))\(Rulings.text(b, who: { who(seats, $0) }))"
        case .split(let b):
            return b.note
        case .memory(let b):
            return b.removed ? "" : "记住了：\(b.memory.text)"
        case .consequence(let b):
            return b.removed ? "" : "\(b.item.done ? "已兑现" : "后果")：\(Ledger.line(b.item))"
        case .standing(let b):
            return b.note
        case .time(let b):
            return b.note
        case .travel(let b):
            return b.note
        case .downtime(let b):
            return b.note
        case .base(let b):
            return b.note
        case .prop(let b):
            return b.text
        case .boost(let b):
            return b.text(seats.first { $0.character != nil }?.character?.system ?? .coc7) { who(seats, $0) }
        case .houseRule(let b):
            return b.removed ? "不再使用的桌规：\(b.text)" : "桌规：\(b.text)"
        case .clue(let cl):
            return "线索 · \(cl.title)\n\(cl.text)"
        case .handout(let ho):
            return ho.caption.isEmpty ? "手书 · \(ho.title)" : "手书 · \(ho.title)\n\(ho.caption)"
        case .scene(let sc):
            let time = (sc.time?.isEmpty == false) ? "（\(sc.time!)）" : ""
            return "\(sc.title)\(time)\(sc.description.isEmpty ? "" : "\n\(sc.description)")"
        case .combat(let cb):
            if let note = cb.note, !note.isEmpty { return note }
            if let c = cb.combat, c.order.indices.contains(c.turn) {
                return "战斗第 \(c.round) 轮，轮到 \(c.order[c.turn].name)"
            }
            return "战斗结束"
        default:
            return ""
        }
    }

    public static func search(_ log: [GameEvent], seats: [Seat], query: String, limit: Int = 60) -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return [] }
        var hits: [SearchHit] = []
        for ev in GameLog.live(log).reversed() {
            if ev.isSummary || ev.isAssistant { continue }
            if case .seat = ev.kind { continue }
            if case .retract = ev.kind { continue }
            let text = plain(ev, seats: seats)
            guard let range = text.range(of: q, options: .caseInsensitive) else { continue }
            let kindLabel: String
            switch ev.kind {
            case .message: kindLabel = "对话"
            case .clue: kindLabel = "线索"
            case .handout: kindLabel = "手书"
            case .scene: kindLabel = "场景"
            case .check, .test, .roll, .san: kindLabel = "检定"
            case .status: kindLabel = "状态"
            case .combat: kindLabel = "战斗"
            case .stash: kindLabel = "物品"
            case .map: kindLabel = "地图"
            case .clock: kindLabel = "进度钟"
            case .draw: kindLabel = "抽取"
            case .vote: kindLabel = "投票"
            default: kindLabel = "记录"
            }
            let start = text.index(range.lowerBound, offsetBy: -20, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
            let snippet = String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
            hits.append(SearchHit(seq: ev.seq, eventId: ev.id, kind: kindLabel, preview: snippet))
            if hits.count >= limit { break }
        }
        return hits
    }

    private static func visLabel(_ ev: GameEvent, seats: [Seat]) -> String {
        if ev.isMap { return "" }
        switch ev.vis {
        case .public: return ""
        case .kp: return "仅 KP 可见"
        case .seats(let list): return "仅 \(list.map { who(seats, $0) }.joined(separator: "、")) 可见"
        }
    }

    private static func filter(_ log: [GameEvent], includePrivate: Bool) -> [GameEvent] {
        let live = GameLog.live(log)
        var luckSpentIds = Set<String>()
        for e in live {
            if case .check(let c) = e.kind, (c.luckSpent ?? 0) > 0 {
                luckSpentIds.insert(c.checkId)
            }
        }
        return live.filter { e in
            if e.isSummary || e.isAssistant { return false }
            if case .seat = e.kind { return false }
            // 地图事件只给 KP，但“展开地图”这样的说明是公开的
            if case .map(let b) = e.kind { return b.note != nil }
            if !includePrivate && e.vis != .public { return false }
            if case .status(let st) = e.kind, st.note.isEmpty { return false }
            if case .wall = e.kind { return false }
            if case .clock(let b) = e.kind, b.note.isEmpty { return false }
            if case .rulingNote(let b) = e.kind, b.fail.isEmpty { return false }
            if case .memory = e.kind { return false }
            if case .consequence = e.kind { return false }
            if case .standing(let b) = e.kind, b.note.isEmpty { return false }
            switch e.kind {
            case .place, .route: return false
            case .time(let b): if b.note.isEmpty { return false }
            case .travel(let b): if b.note.isEmpty { return false }
            case .downtime(let b): if b.note.isEmpty { return false }
            case .base(let b): if b.note.isEmpty { return false }
            default: break
            }
            if case .check(let c) = e.kind, (c.luckSpent ?? 0) <= 0, luckSpentIds.contains(c.checkId) { return false }
            return true
        }
    }

    public static func toMarkdown(title: String, system: RuleSystem, seats: [Seat], log: [GameEvent], includePrivate: Bool = false) -> String {
        var out = "# \(title)\n\n规则：\(RpgSystem.label(system))　导出时间：\(nowText())\n"
        if includePrivate { out += "范围：含私密内容\n" }
        out += "\n"
        for ev in filter(log, includePrivate: includePrivate) {
            let vis = visLabel(ev, seats: seats)
            let tag = vis.isEmpty ? "" : " *（\(vis)）*"
            switch ev.kind {
            case .scene(let sc):
                let time = (sc.time?.isEmpty == false) ? "（\(sc.time!)）" : ""
                out += "---\n\n## \(sc.title)\(time)\(tag)\n\n"
                if !sc.description.isEmpty { out += "\(sc.description)\n\n" }
            case .message(let m):
                switch m.channel {
                case .narration: out += "\(m.text)\(tag)\n\n"
                case .npc: out += "> **\(m.speaker)**：\(quoted(m.text))\(tag)\n\n"
                case .say: out += "**\(m.speaker)**：\(quoted(m.text))\(tag)\n\n"
                case .ooc: out += "*（场外）\(m.speaker)：\(m.text)*\(tag)\n\n"
                case .action: out += "**\(m.speaker)**：\(m.text)\(tag)\n\n"
                }
            case .clue(let cl):
                out += "> **线索：\(cl.title)**\(tag)\n> \(cl.text.replacingOccurrences(of: "\n", with: "\n> "))\n\n"
            case .handout(let ho):
                out += "> **手书：\(ho.title)**\(tag)\n"
                if !ho.caption.isEmpty { out += "> \(ho.caption.replacingOccurrences(of: "\n", with: "\n> "))\n" }
                out += "\n"
            default:
                let p = plain(ev, seats: seats)
                if !p.isEmpty { out += "`\(p)`\(tag)\n\n" }
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func richHtml(_ text: String) -> String {
        let matches = Rx.allMatches(emphasisRx, text)
        var out = ""
        var pos = text.startIndex
        for m in matches {
            guard let r = Rx.range(m, in: text) else { continue }
            out += esc(String(text[pos..<r.lowerBound]))
            let part = String(text[r])
            if part.count > 4 && part.hasPrefix("**") {
                out += "<strong>\(esc(String(part.dropFirst(2).dropLast(2))))</strong>"
            } else {
                out += "<em>\(esc(String(part.dropFirst().dropLast())))</em>"
            }
            pos = r.upperBound
        }
        out += esc(String(text[pos...]))
        return out.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "<br>")
    }

    public static func toHtml(title: String, system: RuleSystem, seats: [Seat], log: [GameEvent], includePrivate: Bool = false) -> String {
        let escTitle = esc(title)
        var body = ""
        for ev in filter(log, includePrivate: includePrivate) {
            let vis = visLabel(ev, seats: seats)
            let badge = vis.isEmpty ? "" : " <span class=\"vis\">\(esc(vis))</span>"
            switch ev.kind {
            case .scene(let sc):
                let time = (sc.time?.isEmpty == false) ? "（\(esc(sc.time!))）" : ""
                body += "<section class=\"scene\"><h2>\(esc(sc.title))\(time)\(badge)</h2>"
                if !sc.description.isEmpty { body += "<p>\(richHtml(sc.description))</p>" }
                body += "</section>\n"
            case .message(let m):
                switch m.channel {
                case .narration: body += "<p class=\"narration\">\(richHtml(m.text))\(badge)</p>\n"
                case .npc: body += "<div class=\"npc\"><strong>\(esc(m.speaker))</strong>：\(richHtml(quoted(m.text)))\(badge)</div>\n"
                case .say: body += "<p class=\"say\"><strong>\(esc(m.speaker))</strong>：\(richHtml(quoted(m.text)))\(badge)</p>\n"
                case .action: body += "<p class=\"action\"><strong>\(esc(m.speaker))</strong>：\(richHtml(m.text))\(badge)</p>\n"
                case .ooc: body += "<p class=\"ooc\">（场外）\(esc(m.speaker))：\(richHtml(m.text))\(badge)</p>\n"
                }
            case .clue(let cl):
                body += "<div class=\"clue\"><h3>线索：\(esc(cl.title))\(badge)</h3><p>\(richHtml(cl.text))</p></div>\n"
            case .handout(let ho):
                body += "<div class=\"clue\"><h3>手书：\(esc(ho.title))\(badge)</h3>"
                if ho.image.lowercased().hasPrefix("data:image/") {
                    body += "<img src=\"\(esc(ho.image))\" alt=\"\(esc(ho.title))\">"
                }
                if !ho.caption.isEmpty { body += "<p>\(richHtml(ho.caption))</p>" }
                body += "</div>\n"
            default:
                let p = plain(ev, seats: seats)
                if !p.isEmpty { body += "<p class=\"roll\">\(esc(p))\(badge)</p>\n" }
            }
        }
        return """
<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>\(escTitle) - D101 跑团记录</title>
<style>
body{max-width:760px;margin:0 auto;padding:24px 18px;font-family:-apple-system,"PingFang SC",sans-serif;line-height:1.75;background:#f7f2e7;color:#2c251d}
h1{margin:0 0 6px;font-size:24px}.meta{color:#6e6253;font-size:13px;margin-bottom:24px}
.scene{border-top:1px solid #d5c8b0;padding-top:16px;margin-top:24px}.scene h2{font-size:18px;margin:0 0 6px}
.npc,.clue{background:#efe6d5;border-left:3px solid #9c7a38;padding:10px 14px;border-radius:6px;margin:12px 0}
.clue img{max-width:100%;border-radius:4px;margin:8px 0}.roll{font-size:13px;color:#5a4f42;background:#ece4d4;padding:6px 10px;border-radius:6px}
.ooc{color:#6e6253;font-style:italic}.vis{font-size:11px;color:#8c5a2b;background:#f3e1c9;padding:1px 6px;border-radius:4px}
</style></head><body>
<h1>\(escTitle)</h1>
<div class="meta">规则：\(esc(RpgSystem.label(system)))　导出时间：\(esc(nowText()))\(includePrivate ? "　含私密内容" : "")</div>
\(body)
</body></html>
"""
    }
}
