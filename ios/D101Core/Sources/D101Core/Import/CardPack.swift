import Foundation

public enum CardPack {
    public static let format = "aicoc-card"
    public static let version = 1

    private struct Payload: Codable {
        let format: String
        let version: Int
        let character: Character
    }

    public static func matches(_ v: JsonValue) -> Bool {
        v["format"]?.stringValue == format
    }

    public static func write(_ c: Character) throws -> Data {
        var stripped = c
        stripped.settled = nil
        return try JsonCodec.encode(Payload(format: format, version: version, character: stripped), pretty: true)
    }

    public static func read(_ v: JsonValue) throws -> Character {
        guard matches(v) else { throw CocError("这不是单张角色卡文件") }
        guard let ver = v["version"]?.intValue, ver == version else {
            throw CocError("不支持这个版本的角色卡文件")
        }
        guard let obj = v["character"], case .object = obj else {
            throw CocError("角色卡文件里缺少角色数据")
        }
        do {
            var ch = try obj.decode(Character.self)
            ch.id = CocChars.newId()
            ch.settled = nil
            return try ch.validated()
        } catch let e as CocError {
            throw e
        } catch {
            throw CocError("角色卡数据已损坏")
        }
    }

    /// 导出为 COC7 常见的 .st 录入文字。
    public static func toSt(_ c: Character) throws -> String {
        guard c.system == .coc7 else {
            throw CocError("只有 COC7 角色卡支持导出 .st 文字")
        }
        var out = ".st "
        if (1...20).contains(c.name.count) && !c.name.contains(where: { $0.isASCII && $0.isNumber }) && !c.name.contains("--") {
            out += "\(c.name)--"
        }
        for k in Attr.allCases { out += "\(Rules.name(k))\(c.attrs[k])" }
        out += "幸运\(c.luck)生命\(c.hp)魔法\(c.mp)理智\(c.san)"
        for (name, value) in c.skills.sorted(by: { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }) {
            out += "\(name)\(value)"
        }
        return out
    }
}
