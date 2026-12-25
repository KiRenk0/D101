import Foundation

public enum SheetCell: Equatable, Sendable {
    case empty
    case merged
    case text(String)
    case number(Double)
}

public struct SheetData: Equatable, Sendable {
    public let name: String
    public let rows: [[SheetCell]]

    public init(name: String, rows: [[SheetCell]]) {
        self.name = name
        self.rows = rows
    }

    public func toText() -> String {
        let lines = rows.compactMap { r -> String? in
            let parts = r.compactMap { c -> String? in
                switch c {
                case .empty, .merged: return nil
                case .text(let s): return s
                case .number(let n): return XlsxCard.show(n)
                }
            }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        return "# \(name)\n" + lines.joined(separator: "\n")
    }
}

public enum XlsxCard {
    private static let maxRows = 400
    private static let maxCols = 120
    private static let numericRx = Rx.make("[\(CocChars.wsClass)]*-?[0-9]+(\\.[0-9]+)?[\(CocChars.wsClass)]*")
    private static let refRx = Rx.make("([A-Z]{1,3})([0-9]{1,7})")

    public static func read(_ data: Data) throws -> [SheetData] {
        do {
            let files = try ZipUtil.unzip(data) {
                $0 == "xl/workbook.xml" || $0 == "xl/_rels/workbook.xml.rels" || $0 == "xl/sharedStrings.xml"
                    || ($0.hasPrefix("xl/") && $0.contains("sheet") && $0.hasSuffix(".xml"))
            }
            guard let wbXml = files["xl/workbook.xml"] else { throw CocError("缺少 xl/workbook.xml") }
            guard let relXml = files["xl/_rels/workbook.xml.rels"] else { throw CocError("缺少 xl/_rels/workbook.xml.rels") }

            var sheets: [(String, String)] = []
            try parseXml(wbXml, WorkbookHandler { name, rid in sheets.append((name, rid)) })

            var targets: [String: String] = [:]
            try parseXml(relXml, RelsHandler { id, target in targets[id] = target })

            var shared: [String] = []
            if let ssXml = files["xl/sharedStrings.xml"] {
                let h = SharedStringsHandler()
                try parseXml(ssXml, h)
                shared = h.list
            }

            var out: [SheetData] = []
            for (name, rid) in sheets {
                guard let target = targets[rid] else { continue }
                let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/\(target)"
                guard let xml = files[path] else { continue }
                let h = SheetHandler(shared: shared)
                try parseXml(xml, h)
                out.append(SheetData(name: name, rows: h.rows()))
            }
            return out
        } catch {
            throw CocError("无法读取这个表格。请确认它是 .xlsx 文件；旧版 .xls 请先用 Excel 或 WPS 另存为 .xlsx")
        }
    }

    private static func parseXml(_ data: Data, _ handler: XMLParserDelegate) throws {
        let prefix = String(data: data.prefix(2048), encoding: .utf8) ?? ""
        if prefix.range(of: "<!DOCTYPE", options: .caseInsensitive) != nil {
            throw CocError("不允许 DTD")
        }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = handler
        if !parser.parse() { throw CocError("XML 解析失败") }
    }

    private final class WorkbookHandler: NSObject, XMLParserDelegate {
        let onSheet: (String, String) -> Void
        init(_ onSheet: @escaping (String, String) -> Void) { self.onSheet = onSheet }
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes a: [String: String] = [:]) {
            guard XmlStreamParser.localName(elementName) == "sheet" else { return }
            let name = a["name"] ?? ""
            guard let rid = a.first(where: { $0.key.contains(":") && XmlStreamParser.localName($0.key) == "id" })?.value else { return }
            onSheet(name, rid)
        }
        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { Data() }
    }

    private final class RelsHandler: NSObject, XMLParserDelegate {
        let onRel: (String, String) -> Void
        init(_ onRel: @escaping (String, String) -> Void) { self.onRel = onRel }
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes a: [String: String] = [:]) {
            guard XmlStreamParser.localName(elementName) == "Relationship" else { return }
            onRel(a["Id"] ?? "", a["Target"] ?? "")
        }
        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { Data() }
    }

    private final class SharedStringsHandler: NSObject, XMLParserDelegate {
        var list: [String] = []
        var item = ""
        var text = ""
        var phonetic = false
        var inText = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes a: [String: String] = [:]) {
            switch XmlStreamParser.localName(elementName) {
            case "si": item = ""
            case "rPh": phonetic = true
            case "t": text = ""; inText = true
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { text.append(string) }
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            switch XmlStreamParser.localName(elementName) {
            case "si": list.append(item)
            case "rPh": phonetic = false
            case "t":
                if !phonetic { item.append(text) }
                inText = false
            default: break
            }
        }
        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { Data() }
    }

    private final class SheetHandler: NSObject, XMLParserDelegate {
        let shared: [String]
        var cells: [Int: SheetCell] = [:]
        var maxRow = 0
        var maxCol = 0
        var at: (Int, Int)?
        var type = ""
        var value: String?
        var inline = ""
        var text = ""
        var phonetic = false
        var inVal = false

        init(shared: [String]) { self.shared = shared }

        private func address(_ s: String?) -> (Int, Int)? {
            guard let s, let m = Rx.firstMatch(XlsxCard.refRx, s), Rx.range(m, in: s) == (s.startIndex..<s.endIndex),
                  let colStr = Rx.group(m, 1, in: s), let rowStr = Rx.group(m, 2, in: s), let row = Int(rowStr) else { return nil }
            var col = 0
            for ch in colStr.utf8 { col = col * 26 + Int(ch - 64) }
            return (row, col)
        }

        private func put(_ r: Int, _ c: Int, _ v: SheetCell) {
            if r > XlsxCard.maxRows || c > XlsxCard.maxCols { return }
            cells[r * 1000 + c] = v
            maxRow = max(maxRow, r)
            maxCol = max(maxCol, c)
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes a: [String: String] = [:]) {
            switch XmlStreamParser.localName(elementName) {
            case "c":
                at = address(a["r"])
                type = a["t"] ?? ""
                value = nil
                inline = ""
            case "rPh": phonetic = true
            case "v", "t": text = ""; inVal = true
            case "mergeCell":
                let parts = (a["ref"] ?? "").split(separator: ":").map { address(String($0)) }
                guard parts.count == 2, let from = parts[0], let to = parts[1] else { return }
                for r in from.0...min(to.0, XlsxCard.maxRows) {
                    for c in from.1...min(to.1, XlsxCard.maxCols) {
                        if r != from.0 || c != from.1 { put(r, c, .merged) }
                    }
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inVal { text.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            switch XmlStreamParser.localName(elementName) {
            case "v": value = text; inVal = false
            case "rPh": phonetic = false
            case "t":
                if !phonetic { inline.append(text) }
                inVal = false
            case "c":
                if let (r, c) = at { put(r, c, cellValue()) }
            default: break
            }
        }

        private func plain(_ s: String) -> SheetCell {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return .empty }
            if Rx.matches(XlsxCard.numericRx, s), let d = Double(trimmed) { return .number(d) }
            return .text(trimmed)
        }

        private func cellValue() -> SheetCell {
            switch type {
            case "s":
                guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let idx = Int(v), idx >= 0, idx < shared.count else { return .empty }
                return plain(shared[idx])
            case "inlineStr": return plain(inline)
            case "str": return plain(value ?? "")
            case "b", "e", "d": return .empty
            default:
                guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), let d = Double(v) else { return .empty }
                return .number(d)
            }
        }

        func rows() -> [[SheetCell]] {
            guard maxRow > 0 && maxCol > 0 else { return [] }
            return (1...maxRow).map { r in
                (1...maxCol).map { c in cells[r * 1000 + c] ?? .empty }
            }
        }

        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { Data() }
    }

    static func show(_ n: Double) -> String {
        if n.rounded(.towardZero) == n && abs(n) < 1e15 {
            return String(Int64(n))
        }
        return String(n)
    }

    static func show(_ c: SheetCell?) -> String {
        guard let c else { return "" }
        switch c {
        case .number(let n): return show(n)
        case .text(let s): return s
        case .empty, .merged: return ""
        }
    }

    // MARK: - 识别角色卡

    private static let nameHeadRx = Rx.make("技能|技能名|技能名称|名称")
    private static let totalHeadRx = Rx.make("成功率|总值|总计|合计|成功|普通|技能值|数值|常规")
    private static let partHeadRx = Rx.make("初始|初始值|基础|基础值|成长|职业|职业点|职业点数|兴趣|兴趣点|兴趣点数")
    private static let groupTailRx = Rx.make("[①-⑳0-9:]+\\z")
    private static let onlyMarkRx = Rx.make("[☆★○●√✓]")
    private static let onlyDigitsRx = Rx.make("[0-9]+")
    private static let weaponHeadRx = Rx.make("武器|武器名|武器名称")
    private static let damageHeadRx = Rx.make("伤害|武器伤害")
    private static let weaponColsRx: [NSRegularExpression] = [
        Rx.make("技能|使用技能|类型|武器类型"),
        Rx.make("射程|基础射程"),
        Rx.make("次数|每轮|攻击次数|每回合"),
        Rx.make("装弹量|弹药|装弹"),
        Rx.make("故障|故障值"),
    ]

    private static func label(_ c: SheetCell?) -> String {
        if case .text(let s) = c { return Skills.cleanLabel(s) }
        return ""
    }

    private static func roundInt(_ v: Double) -> Int { Int(floor(v + 0.5)) }

    private static func right(_ row: [SheetCell], _ c: Int, _ reach: Int) -> (SheetCell, Int)? {
        var blanks = 0
        var i = c + 1
        while i < row.count && blanks < reach {
            switch row[i] {
            case .empty: blanks += 1
            case .merged: break
            default: return (row[i], i)
            }
            i += 1
        }
        return nil
    }

    private static func numberNear(_ rows: [[SheetCell]], _ r: Int, _ c: Int, _ same: (String) -> Bool) -> Double? {
        var at = right(rows[r], c, 4)
        if let (cell, col) = at, case .text(let s) = cell, same(s) {
            at = right(rows[r], col, 4)
        }
        if let (cell, _) = at, case .number(let n) = cell { return n }
        let limit = min(rows.count, r + 4)
        if r + 1 < limit {
            for i in (r + 1)..<limit {
                guard c < rows[i].count else { continue }
                switch rows[i][c] {
                case .number(let n): return n
                case .text(let s):
                    if !same(s) { return nil }
                    if let (rc, _) = right(rows[i], c, 4), case .number(let n) = rc { return n }
                default: break
                }
            }
        }
        return nil
    }

    private static func groupOf(_ s: String) -> String? {
        let stripped = Rx.replace(groupTailRx, in: s, with: "")
        let g = String(Skills.normalize(stripped + ":x").prefix(while: { $0 != ":" }))
        return GameData.rules.skillGroups[g] != nil ? g : nil
    }

    private static func readSkillTables(_ rows: [[SheetCell]], _ d: inout CardDraft) -> Bool {
        var found = false
        for (r, row) in rows.enumerated() {
            let starts = row.indices.filter { Rx.matches(nameHeadRx, label(row[$0])) }
            for (k, start) in starts.enumerated() {
                let end = k + 1 < starts.count ? starts[k + 1] : row.count
                var total = -1
                var parts: [Int] = []
                if start + 1 < end {
                    for c in (start + 1)..<end {
                        let h1 = label(row[c])
                        let h2 = (r + 1 < rows.count && c < rows[r + 1].count) ? label(rows[r + 1][c]) : ""
                        let hs = [h1, h2]
                        if total < 0 && hs.contains(where: { Rx.matches(totalHeadRx, $0) }) { total = c }
                        if hs.contains(where: { Rx.matches(partHeadRx, $0) }) { parts.append(c) }
                    }
                }
                if total < 0 && parts.isEmpty { continue }
                let firstNumber = (parts + (total < 0 ? [Int.max] : [total])).min()!
                var blank = 0
                var i = r + 1
                while i < rows.count && blank < 6 {
                    let line = rows[i]
                    i += 1
                    let lo = min(start, line.count)
                    let hi = min(firstNumber, line.count)
                    let texts: [String] = lo < hi ? line[lo..<hi].compactMap { if case .text(let s) = $0 { return s }; return nil } : []
                    if texts.isEmpty { blank += 1; continue }
                    let raw = Skills.cleanLabel(texts[0])
                    if Rx.matches(nameHeadRx, raw) { break }
                    blank = 0
                    let value: Double
                    if total >= 0 && total < line.count, case .number(let n) = line[total] {
                        value = n
                    } else {
                        let nums = parts.compactMap { idx -> Double? in
                            guard idx >= 0 && idx < line.count, case .number(let n) = line[idx] else { return nil }
                            return n
                        }
                        if nums.isEmpty { continue }
                        value = nums.reduce(0, +)
                    }
                    if value < 0 || value > 200 { continue }
                    let adjVal = (value > 0 && value < 1) ? value * 100 : value
                    let spec: String
                    if texts.count > 1 && !Rx.matches(onlyMarkRx, texts[1]) {
                        spec = Skills.cleanLabel(texts[1])
                    } else {
                        spec = ""
                    }
                    let group = groupOf(raw)
                    let nameInput: String
                    if group == nil || raw.contains("(") {
                        nameInput = raw
                    } else if !spec.isEmpty {
                        nameInput = "\(group!):\(spec)"
                    } else if group == "格斗" {
                        nameInput = Skills.brawl
                    } else {
                        nameInput = ""
                    }
                    let name = Skills.normalize(nameInput)
                    if name.isEmpty || (!Skills.isKnown(name) && total < 0) { continue }
                    d.skills[name] = roundInt(adjVal)
                    found = true
                }
            }
        }
        return found
    }

    private static func guessSkills(_ rows: [[SheetCell]], _ d: inout CardDraft) {
        for row in rows {
            for i in row.indices {
                let lbl = label(row[i])
                let name = Skills.normalize(lbl)
                if name.isEmpty || !Skills.isKnown(name) || Drafts.slotOf(lbl) != nil { continue }
                var cur = right(row, i, 3)
                var maxVal: Double?
                while let (cell, col) = cur {
                    guard case .number(let n) = cell else { break }
                    maxVal = max(maxVal ?? n, n)
                    cur = right(row, col, 1)
                }
                if let mv = maxVal, mv >= 0 && mv <= 200 {
                    d.skills[name] = roundInt(mv)
                }
            }
        }
    }

    private static func readWeapons(_ rows: [[SheetCell]], _ d: inout CardDraft) {
        for (r, row) in rows.enumerated() {
            guard let nameCol = row.firstIndex(where: { Rx.matches(weaponHeadRx, label($0)) }) else { continue }
            func col(_ rx: NSRegularExpression) -> Int {
                row.indices.first(where: { $0 != nameCol && Rx.matches(rx, label(row[$0])) }) ?? -1
            }
            let dmg = col(damageHeadRx)
            if dmg < 0 { continue }
            let cols = weaponColsRx.map(col)
            let limit = min(rows.count, r + 12)
            if r + 1 < limit {
                for i in (r + 1)..<limit {
                    func text(_ c: Int, _ maxLen: Int) -> String {
                        guard c >= 0 && c < rows[i].count else { return "" }
                        return String(show(rows[i][c]).prefix(maxLen))
                    }
                    let name = text(nameCol, 60)
                    let damage = text(dmg, 60)
                    if name.isEmpty || damage.isEmpty || Rx.matches(onlyDigitsRx, name) { continue }
                    let sk = Skills.normalize(text(cols[0], 40))
                    let atk = text(cols[2], 20)
                    d.weapons.append(Weapon(
                        name: name, skill: sk.isEmpty ? Skills.brawl : sk, damage: damage,
                        range: text(cols[1], 30), attacks: atk.isEmpty ? "1" : atk,
                        ammo: text(cols[3], 20), malfunction: text(cols[4], 10)
                    ))
                }
            }
        }
    }

    public static func parse(_ sheets: [SheetData]) -> CardDraft {
        let drafts = sheets.map { parseSheet($0.rows) }.sorted {
            Drafts.missingAttrs($0).count < Drafts.missingAttrs($1).count
        }
        guard var best = drafts.first else { return CardDraft(source: .xlsx) }
        let missing = Drafts.missingAttrs(best).count
        if missing > 4 {
            var d = missing == 8 ? CardDraft(source: .xlsx) : best
            d.warnings.append("表格里没有找到 COC 角色卡的属性栏，请确认文件是否正确，或改用 AI 整理")
            return d
        }
        for x in drafts.dropFirst() where Drafts.missingAttrs(x).count > 4 {
            if best.backstory.isEmpty { best.backstory = x.backstory }
            if best.weapons.isEmpty { best.weapons = x.weapons }
        }
        return best
    }

    private static func parseSheet(_ rows: [[SheetCell]]) -> CardDraft {
        var d = CardDraft(source: .xlsx)
        var seen = Set<DraftSlot>()
        var story: [String] = []
        let titles = GameData.rules.storyFields
        for (r, row) in rows.enumerated() {
            for (c, cell) in row.enumerated() {
                let s = label(cell)
                if s.isEmpty { continue }
                if let slot = Drafts.slotOf(s) {
                    if seen.contains(slot) { continue }
                    if let n = numberNear(rows, r, c, { Drafts.slotOf($0)?.key == slot.key }), n > 0 && n < 1000 {
                        seen.insert(slot)
                        Drafts.put(&d, label: s, value: roundInt(n))
                    }
                    continue
                }
                if let field = Drafts.textField(s) {
                    if let (vCell, _) = right(row, c, 3), case .text(let v) = vCell,
                       Drafts.slotOf(v) == nil && GameData.rules.textFields[Skills.cleanLabel(v)] == nil {
                        Drafts.setText(&d, field: field, value: v)
                    }
                    continue
                }
                if titles.contains(s) {
                    let bodyCell: SheetCell? = right(row, c, 3)?.0 ?? ((r + 1 < rows.count && c < rows[r + 1].count) ? rows[r + 1][c] : nil)
                    if let bodyCell, case .text(let body) = bodyCell, !titles.contains(Skills.cleanLabel(body)) {
                        story.append("【\(s)】\(body)")
                    }
                }
            }
        }
        d.backstory = story.joined(separator: "\n")
        if !readSkillTables(rows, &d) {
            guessSkills(rows, &d)
            if !d.skills.isEmpty {
                d.warnings.append("没有找到标准的技能表头，技能值是按位置推测的，请逐项核对")
            }
        }
        readWeapons(rows, &d)
        return d
    }
}
