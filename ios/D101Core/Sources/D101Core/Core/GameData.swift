import Foundation

public struct SkillChoice: Codable, Equatable, Sendable {
    public let pick: Int
    public let from: [String]
}

public struct Occupation: Codable, Equatable, Sendable {
    public let name: String
    public let credit: [Int]
    public let edu: Int
    public let plus: [Attr]?
    public let skills: [String]
    public let choices: [SkillChoice]?
    public let free: Int
}

public struct PointBuyRule: Codable, Equatable, Sendable {
    public let total: Int
    public let min: Int
    public let max: Int
}

public struct MadnessSymptom: Codable, Equatable, Sendable {
    public let name: String
    public let desc: String
}

public struct RuleTables: Codable, Equatable, Sendable {
    public let attrNames: [String: String]
    public let attrDice: [String: String]
    public let levelNames: [String: String]
    public let difficultyNames: [String: String]
    public let skills: [String: JsonValue]
    public let skillGroups: [String: Int]
    public let specialBase: [String: Int]
    public let aliases: [String: String]
    public let groupAliases: [String: String]
    public let attrAliases: [String: String]
    public let occupations: [Occupation]
    public let pointBuy: PointBuyRule
    public let quickArray: [Int]
    public let textFields: [String: String]
    public let storyFields: [String]
    public let vitals: [String: String]
    public let madnessSymptoms: [MadnessSymptom]

    enum CodingKeys: String, CodingKey {
        case attrNames, attrDice, levelNames, difficultyNames, skills, skillGroups, specialBase
        case aliases, groupAliases, attrAliases, occupations, pointBuy, quickArray
        case textFields, storyFields, vitals, madnessSymptoms
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attrNames = try c.decode([String: String].self, forKey: .attrNames)
        attrDice = try c.decode([String: String].self, forKey: .attrDice)
        levelNames = try c.decode([String: String].self, forKey: .levelNames)
        difficultyNames = try c.decode([String: String].self, forKey: .difficultyNames)
        skills = try c.decode([String: JsonValue].self, forKey: .skills)
        skillGroups = try c.decode([String: Int].self, forKey: .skillGroups)
        specialBase = try c.decode([String: Int].self, forKey: .specialBase)
        aliases = try c.decode([String: String].self, forKey: .aliases)
        groupAliases = try c.decode([String: String].self, forKey: .groupAliases)
        attrAliases = try c.decode([String: String].self, forKey: .attrAliases)
        occupations = try c.decode([Occupation].self, forKey: .occupations)
        pointBuy = try c.decode(PointBuyRule.self, forKey: .pointBuy)
        quickArray = try c.decode([Int].self, forKey: .quickArray)
        textFields = try c.decode([String: String].self, forKey: .textFields)
        storyFields = try c.decode([String].self, forKey: .storyFields)
        vitals = try c.decode([String: String].self, forKey: .vitals)
        madnessSymptoms = try c.decodeIfPresent([MadnessSymptom].self, forKey: .madnessSymptoms) ?? []
    }
}

/// 随程序内嵌的规则表与提示词，来源为仓库根 shared/data。
public enum GameData {
    public static let rules: RuleTables = {
        do {
            return try JsonCodec.decode(RuleTables.self, from: text("rules.json"))
        } catch {
            fatalError("读取内嵌 rules.json 失败：\(error)")
        }
    }()

    public static func data(_ name: String) -> Data {
        if let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "data"),
           let d = try? Data(contentsOf: url) {
            return d
        }
        // 备用：无子目录的平铺查找
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        if let url = Bundle.module.url(forResource: base, withExtension: ext.isEmpty ? nil : ext),
           let d = try? Data(contentsOf: url) {
            return d
        }
        // 备用：环境变量或相对路径读取 shared/data（测试时可用）
        if let root = ProcessInfo.processInfo.environment["AICOC_REPO_ROOT"] {
            let p = URL(fileURLWithPath: root).appendingPathComponent("shared/data").appendingPathComponent(name)
            if let d = try? Data(contentsOf: p) {
                return d
            }
        }
        fatalError("缺少内嵌数据 \(name)")
    }

    public static func text(_ name: String) -> String {
        String(data: data(name), encoding: .utf8) ?? ""
    }
}
