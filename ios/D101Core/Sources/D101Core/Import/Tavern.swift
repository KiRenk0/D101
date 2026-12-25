import Foundation

public struct TavernCard: Codable, Equatable, Sendable {
    public let draft: CardDraft
    public let lore: [LoreEntry]
}

public enum Tavern {
    private static let charRx = Rx.make("\\{\\{char\\}\\}|<BOT>", options: [.caseInsensitive])
    private static let userRx = Rx.make("\\{\\{user\\}\\}|<USER>", options: [.caseInsensitive])

    public static func isPng(_ b: Data) -> Bool {
        let bytes = [UInt8](b.prefix(8))
        return bytes.count >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47
    }

    public static func readPng(_ data: Data) throws -> JsonValue {
        guard isPng(data) else { throw CocError("这不是 PNG 图片") }
        let bytes = [UInt8](data)
        var found: [String: String] = [:]
        var p = 8
        while p + 12 <= bytes.count {
            let len = Int(UInt32(bytes[p]) << 24 | UInt32(bytes[p + 1]) << 16 | UInt32(bytes[p + 2]) << 8 | UInt32(bytes[p + 3]))
            if len < 0 || p + 12 + len > bytes.count { break }
            let type = String(bytes: bytes[(p + 4)..<(p + 8)], encoding: .isoLatin1) ?? ""
            let body = String(bytes: bytes[(p + 8)..<(p + 8 + len)], encoding: .isoLatin1) ?? ""
            if type == "tEXt" || type == "iTXt" {
                if let zeroIdx = body.firstIndex(of: "\0") {
                    let key = String(body[..<zeroIdx]).lowercased()
                    if key == "chara" || key == "ccv3" {
                        var value = String(body[body.index(after: zeroIdx)...])
                        if type == "iTXt" && value.count > 2 {
                            if value.first == "\u{01}" {
                                throw CocError("这张角色卡使用了压缩数据，暂不支持；请在酒馆里导出为 JSON")
                            }
                            let rest = String(value.dropFirst(2))
                            if let z1 = rest.firstIndex(of: "\0") {
                                let afterLang = String(rest[rest.index(after: z1)...])
                                if let z2 = afterLang.firstIndex(of: "\0") {
                                    value = String(afterLang[afterLang.index(after: z2)...])
                                }
                            }
                        }
                        found[key] = value
                    }
                }
            }
            if type == "IEND" { break }
            p += 12 + len
        }
        guard let raw = found["ccv3"] ?? found["chara"] else {
            throw CocError("这张图片里没有角色卡数据")
        }
        guard let decoded = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines), options: .ignoreUnknownCharacters),
              let text = String(data: decoded, encoding: .utf8) else {
            throw CocError("图片里的角色卡数据已损坏")
        }
        do {
            return try JsonValue.parse(text)
        } catch {
            throw CocError("图片里的角色卡数据已损坏")
        }
    }

    private static func body(_ v: JsonValue) -> JsonValue {
        v["data"] ?? v
    }

    public static func isCard(_ v: JsonValue) -> Bool {
        let c = body(v)
        guard case .object(let obj) = c else { return false }
        guard obj["name"]?.stringValue != nil else { return false }
        return obj["description"] != nil || obj["personality"] != nil || obj["first_mes"] != nil
    }

    public static func parse(_ v: JsonValue) throws -> TavernCard {
        guard isCard(v) else { throw CocError("JSON 不是可识别的酒馆角色卡") }
        let c = body(v)
        let name = (c["name"]?.asString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        func text(_ key: String) -> String {
            var s = (c[key]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            s = Rx.replace(charRx, in: s, with: name)
            s = Rx.replace(userRx, in: s, with: "调查员")
            return s
        }
        var d = CardDraft(source: .tavern, name: name)
        d.backstory = [("", "description"), ("【性格】", "personality"), ("【处境】", "scenario")]
            .compactMap { title, key in
                let t = text(key)
                return t.isEmpty ? nil : (title + t)
            }
            .joined(separator: "\n\n")
        d.warnings.append("酒馆卡只有人设，没有 COC 数值；可以用“AI 补全数值”或手动填写")
        let lore: [LoreEntry]
        if let book = c["character_book"], Lorebook.isLorebook(book) {
            lore = (try? Lorebook.parse(book)) ?? []
        } else {
            lore = []
        }
        return TavernCard(draft: d, lore: lore)
    }
}
