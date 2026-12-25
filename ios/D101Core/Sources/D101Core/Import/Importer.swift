import Foundation

public struct CardImport: Equatable, Sendable {
    public let draft: CardDraft
    public let text: String
    public let lore: [LoreEntry]
    public let needsAi: Bool
    public let direct: Character?

    public init(draft: CardDraft, text: String, lore: [LoreEntry], needsAi: Bool, direct: Character? = nil) {
        self.draft = draft; self.text = text; self.lore = lore; self.needsAi = needsAi; self.direct = direct
    }
}

public final class Importer {
    public static let maxFile = 60 * 1024 * 1024
    private static let oldFormats: [String: String] = ["xls": ".xlsx", "et": ".xlsx", "doc": ".docx", "wps": ".docx"]
    private let pdf: (Data, (Int, Int) -> Void) throws -> [String]

    public init(pdf: @escaping (Data, (Int, Int) -> Void) throws -> [String] = Documents.readPdfPages) {
        self.pdf = pdf
    }

    private func ext(_ name: String) -> String {
        (name as NSString).pathExtension.lowercased()
    }

    private func guardFile(_ name: String, _ data: Data) throws {
        let e = ext(name)
        if let replacement = Self.oldFormats[e] {
            throw CocError("不支持旧格式 .\(e)，请先用 Office 或 WPS 另存为 \(replacement)")
        }
        if data.count > Self.maxFile { throw CocError("文件超过 60 MB，请先拆分") }
        if data.isEmpty { throw CocError("文件是空的") }
    }

    private func documentText(_ name: String, _ data: Data, onProgress: (Int, Int) -> Void = { _, _ in }) throws -> String {
        let text: String
        switch ext(name) {
        case "pdf": text = try pdfText(pdf(data, onProgress))
        case "docx": text = try Documents.readDocx(data)
        default: text = Documents.tidy(Documents.decode(data))
        }
        if text.isEmpty { throw CocError("文件里没有可用的文字") }
        return text
    }

    private func pdfText(_ pages: [String]) throws -> String {
        let text = Documents.joinPdfLines(pages.joined(separator: "\n\n"))
        let nonWs = text.filter { !CocChars.isWhitespace($0) }.count
        if nonWs < pages.count * 15 {
            throw CocError("这个 PDF 几乎没有可提取的文字，可能是扫描图片。目前不支持图片识字，请先用其他工具转成文字版")
        }
        return text
    }

    private func readJson(_ data: Data) throws -> JsonValue {
        do {
            return try JsonValue.parse(Documents.decode(data))
        } catch {
            throw CocError("JSON 文件格式不正确")
        }
    }

    public func card(name: String, data: Data) throws -> CardImport {
        try guardFile(name, data)
        let e = ext(name)
        if e == "xlsx" || e == "xlsm" {
            let sheets = try XlsxCard.read(data)
            let d = XlsxCard.parse(sheets)
            return CardImport(draft: d, text: sheets.map { $0.toText() }.joined(separator: "\n\n"), lore: [], needsAi: d.attrs.count < 8)
        }
        if Tavern.isPng(data) || e == "json" {
            let isPng = Tavern.isPng(data)
            let raw = isPng ? try Tavern.readPng(data) : try readJson(data)
            if !isPng && CardPack.matches(raw) {
                let c = try CardPack.read(raw)
                return CardImport(draft: CardDraft(source: c.source, name: c.name), text: "姓名：\(c.name)\n\(c.backstory)", lore: [], needsAi: false, direct: c)
            }
            let t = try Tavern.parse(raw)
            return CardImport(draft: t.draft, text: "姓名：\(t.draft.name ?? "")\n\(t.draft.backstory)", lore: t.lore, needsAi: true)
        }
        let text = try documentText(name, data)
        var d = TextCard.parse(text)
        if e == "pdf" || e == "docx" { d.source = .document }
        return CardImport(draft: d, text: text, lore: [], needsAi: d.attrs.count < 8)
    }

    public func book(name: String, data: Data, role: BookRole, onProgress: (Int, Int) -> Void = { _, _ in }) throws -> Book {
        try guardFile(name, data)
        let fallbackTitle = String(((name as NSString).deletingPathExtension).prefix(100))
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var b = Book(id: CocChars.newId(), role: role, title: fallbackTitle, createdAt: nowMs)
        let isPng = Tavern.isPng(data)
        if !isPng && ext(name) != "json" {
            b.text = try documentText(name, data, onProgress: onProgress)
            return b
        }
        let v = isPng ? try Tavern.readPng(data) : try readJson(data)
        if RulePack.matches(v) { return try RulePack.read(v, fallbackTitle: b.title) }
        if Lorebook.isLorebook(v) {
            b.kind = .lorebook
            b.entries = try Lorebook.parse(v)
            let ln = String((v.first("name")?.asString ?? "").prefix(100))
            if !ln.isEmpty { b.title = ln }
            return b
        }
        if !Tavern.isCard(v) {
            b.text = (try? JsonCodec.encodeString(v, pretty: true)) ?? ""
            return b
        }
        let lore = try Tavern.parse(v).lore
        if lore.isEmpty { throw CocError("这是酒馆角色卡，且没有内嵌世界书；请到角色卡页面导入") }
        b.kind = .lorebook
        b.entries = lore
        return b
    }
}
