import Foundation

public enum TextCard {
    private static let namePat = "[A-Za-z\\u4e00-\\u9fff][A-Za-z\\u4e00-\\u9fff:()/·\\x26]*?"
    private static let stRx = Rx.make("(?:\\A|\\n)[\(CocChars.wsClass)]*[.。/][\(CocChars.wsClass)]*(?:st|dst|人物卡录入)[\(CocChars.wsClass)]*", options: [.caseInsensitive])
    private static let namedRx = Rx.make("(?:\\A|\\n)[\(CocChars.wsClass)]*([^\\n0-9]{1,20}?)--(?=[^\(CocChars.wsClass)])")
    private static let lineHeadRx = Rx.make("\\A[\(CocChars.wsClass)#*\\-【\\[]+")
    private static let titleTailRx = Rx.make("\\A[\(CocChars.wsClass)*】\\]:]+")
    private static let dataRx = Rx.make("\(namePat)[\(CocChars.wsClass)]*[:=]?[\(CocChars.wsClass)]*[0-9]{1,3}(?![0-9])")
    private static let dataWordRx = Rx.make("力量|体质|敏捷|技能|STR|CON|DEX", options: [.caseInsensitive])
    private static let headingRx = Rx.make("\\A[\(CocChars.wsClass)]*#")
    private static let pairRx = Rx.make("([A-Za-z\\u4e00-\\u9fff]{2,5})[\(CocChars.wsClass)]*[:=][\(CocChars.wsClass)]*([^\(CocChars.wsClass),;|，；、。]+)")
    private static let digitsRx = Rx.make("[0-9]+")
    private static let diceExprRx = Rx.make("[0-9]*[\(CocChars.wsClass)]*[dD][\(CocChars.wsClass)]*[0-9]+")
    private static let valueRx = Rx.make("(\(namePat))[\(CocChars.wsClass)]*[:=]?[\(CocChars.wsClass)]*([0-9]{1,3})(?![0-9])")
    private static let hpMaxRx = Rx.make("(?:HP|生命值?|体力值?)[\(CocChars.wsClass)]*[:=]?[\(CocChars.wsClass)]*[0-9]+[\(CocChars.wsClass)]*/[\(CocChars.wsClass)]*([0-9]{1,6})", options: [.caseInsensitive])
    private static let mpMaxRx = Rx.make("(?:MP|魔法值?)[\(CocChars.wsClass)]*[:=]?[\(CocChars.wsClass)]*[0-9]+[\(CocChars.wsClass)]*/[\(CocChars.wsClass)]*([0-9]{1,6})", options: [.caseInsensitive])

    public static func parse(_ input: String) -> CardDraft {
        var d = CardDraft(source: .text)
        var text = Dice.halfWidth(input).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")

        let hasSt = Rx.firstMatch(stRx, text)
        if let m = hasSt, let r = Rx.range(m, in: text) {
            text.replaceSubrange(r, with: "\n")
            if let nm = Rx.firstMatch(namedRx, text), let nr = Rx.range(nm, in: text),
               let who = Rx.group(nm, 1, in: text) {
                d.name = who.trimmingCharacters(in: .whitespacesAndNewlines)
                text.replaceSubrange(nr, with: "\n")
            }
        }

        var story: [String] = []
        var rest: [String] = []
        var inStory = false
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let head = Rx.replace(lineHeadRx, in: line, with: "")
            if let title = GameData.rules.storyFields.first(where: { head.hasPrefix($0) }) {
                inStory = true
                let tail = String(head.dropFirst(title.count))
                let cleaned = Rx.replace(titleTailRx, in: tail, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                story.append("【\(title)】\(cleaned)")
                continue
            }
            if inStory {
                if !(Rx.contains(dataRx, line) && Rx.contains(dataWordRx, line)) && !Rx.contains(headingRx, line) {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { story.append(trimmed) }
                    continue
                }
                inStory = false
            }
            var left = line
            for m in Rx.allMatches(pairRx, line) {
                guard let key = Rx.group(m, 1, in: line),
                      let val = Rx.group(m, 2, in: line),
                      let whole = Rx.group(m, 0, in: line),
                      let field = Drafts.textField(key),
                      !Rx.matches(digitsRx, val) else { continue }
                var v = val
                while v.hasSuffix("*") { v.removeLast() }
                Drafts.setText(&d, field: field, value: v)
                if let r = left.range(of: whole) {
                    left.replaceSubrange(r, with: " ")
                }
            }
            rest.append(left)
        }
        d.backstory = story.joined(separator: "\n")

        var unknown: [String] = []
        var unknownSet = Set<String>()
        let body = Rx.replace(diceExprRx, in: rest.joined(separator: "\n"), with: " ")
        for m in Rx.allMatches(valueRx, body) {
            guard let name = Rx.group(m, 1, in: body),
                  let numStr = Rx.group(m, 2, in: body),
                  let num = Int(numStr) else { continue }
            if !Drafts.put(&d, label: name, value: num, acceptUnknown: hasSt != nil) {
                if unknownSet.insert(name).inserted { unknown.append(name) }
            }
        }
        if let m = Rx.firstMatch(hpMaxRx, body), let s = Rx.group(m, 1, in: body), let v = Int(s) {
            d.hpMax = v
        }
        if let m = Rx.firstMatch(mpMaxRx, body), let s = Rx.group(m, 1, in: body), let v = Int(s) {
            d.mpMax = v
        }
        if !unknown.isEmpty {
            d.warnings.append("有些名称不认识，已忽略：\(unknown.prefix(12).joined(separator: "、"))")
        }
        return d
    }
}
