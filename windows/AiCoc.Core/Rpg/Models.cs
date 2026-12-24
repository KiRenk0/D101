using System.Text.Json.Serialization;

namespace AiCoc.Core;

/// <summary>Coc7 用原有的角色卡字段；其余规则用 Character.Rpg</summary>
[JsonConverter(typeof(CamelEnum<RuleSystem>))]
public enum RuleSystem { Coc7, Dnd5e, Cpred, Custom }

[JsonConverter(typeof(CamelEnum<RestKind>))]
public enum RestKind { None, Short, Long }

/// <summary>法术位、职业资源、人性等有上限的数值</summary>
public sealed record RpgResource(string Name, int Cur, int Max, RestKind Rest = RestKind.None);

/// <summary>非 COC 规则的角色数据。属性与技能直接以中文名为键。</summary>
public sealed record RpgSheet
{
    public string Origin { get; init; } = "";
    public int Level { get; init; } = 1;
    public Dictionary<string, int> Stats { get; init; } = [];
    /// <summary>D&amp;D：1 熟练、2 专精；赛博朋克：技能等级；通用：数值</summary>
    public Dictionary<string, int> Skills { get; init; } = [];
    /// <summary>D&amp;D 熟练的豁免</summary>
    public List<string> Saves { get; init; } = [];
    /// <summary>D&amp;D：护甲等级；赛博朋克：躯干护甲值</summary>
    public int Armor { get; init; }
    public int HeadArmor { get; init; }
    public List<RpgResource> Resources { get; init; } = [];
    /// <summary>法术、专长、义体、职业能力等自由文字</summary>
    public string Features { get; init; } = "";

    internal bool Valid()
    {
        static bool Text(string s, int max) => s.Length <= max;
        static bool Num(int v) => v is >= -999 and <= 999;
        static bool Map(Dictionary<string, int> m) => m.Count <= 300 && m.All(x => x.Key.Length is > 0 and <= 60 && Num(x.Value));
        return Text(Origin, 60) && Level is >= 0 and <= 99 && Map(Stats) && Map(Skills) && Saves.Count <= 30 && Saves.All(x => Text(x, 30)) && Num(Armor) && Num(HeadArmor)
            && Resources.Count <= 50 && Resources.All(x => x.Name.Length is > 0 and <= 40 && x.Cur is >= 0 and <= 9999 && x.Max is >= 0 and <= 9999) && Text(Features, 20000);
    }
}

/// <summary>局内状态中 COC 没有的部分</summary>
public sealed record RpgState
{
    public Dictionary<string, int> Resources { get; init; } = [];
    public int TempHp { get; init; }
    /// <summary>D&amp;D 为死亡豁免失败次数；赛博朋克为死亡豁免累计减值</summary>
    public int DeathFails { get; init; }
    public int DeathSuccesses { get; init; }
    /// <summary>赛博朋克护甲被打掉的点数</summary>
    public int ArmorLost { get; init; }
    public int HeadArmorLost { get; init; }
}

[JsonConverter(typeof(CamelEnum<Compare>))]
public enum Compare { Ge, Gt, Le, Lt }

[JsonConverter(typeof(CamelEnum<Outcome>))]
public enum Outcome { None, Fumble, Fail, Success, Critical }

/// <param name="Dice">检定骰，如 1D20</param>
/// <param name="Rolls">依次掷出的点数。优势劣势为两颗；赛博朋克掷出 10 或 1 时有第二颗</param>
/// <param name="Kept">计入总值的骰点</param>
/// <param name="Parts">加值的来源，如“敏捷+3 熟练+2”</param>
/// <param name="Mode">1 优势，-1 劣势</param>
public sealed record TestResult(string Dice, int[] Rolls, int Kept, int Modifier, string Parts, int Total, int? Target, Compare Compare, Outcome Outcome, int Mode = 0)
{
    [JsonIgnore] public bool Success => Outcome is Outcome.Success or Outcome.Critical;
}

/// <summary>非 COC 规则的检定</summary>
public sealed record TestEvent(string CheckId, string? SeatId, string Name, string SkillName, TestResult Result) : GameEvent
{
    public int? LuckSpent { get; init; }
    public string? Reason { get; init; }
}

// ---------- 规则表 ----------

public sealed record RpgSkill(string Stat, int Cost = 1);

public sealed record ClassResource
{
    public required string Name { get; init; }
    public RestKind Rest { get; init; }
    /// <summary>[等级, 数量]，取不超过当前等级的最后一项</summary>
    public int[][]? Steps { get; init; }
    public int From { get; init; } = 1;
    public int PerLevel { get; init; }
    /// <summary>数量等于该属性的调整值，至少 1</summary>
    public string? Stat { get; init; }
}

public sealed record RpgClass
{
    public required string Name { get; init; }
    /// <summary>赛博朋克的职业能力名</summary>
    public string Ability { get; init; } = "";
    public string Note { get; init; } = "";
    public int Hd { get; init; } = 8;
    public string[] Saves { get; init; } = [];
    /// <summary>属性的推荐优先顺序</summary>
    public string[] Order { get; init; } = [];
    public int Pick { get; init; }
    public string[] Skills { get; init; } = [];
    public string[] Weapons { get; init; } = [];
    public string Armor { get; init; } = "无甲";
    public bool Shield { get; init; }
    /// <summary>full、half 或 pact</summary>
    public string? Caster { get; init; }
    public string? CastStat { get; init; }
    public string? Unarmored { get; init; }
    public ClassResource[] Resources { get; init; } = [];
    public int[] Asi { get; init; } = [4, 8, 12, 16, 19];
}

public sealed record RpgOrigin
{
    public required string Name { get; init; }
    public Dictionary<string, int> Bonus { get; init; } = [];
    /// <summary>另有几项属性各 +1，由程序加在优先属性上</summary>
    public int Free { get; init; }
    public int FreeSkills { get; init; }
    public string[] Skills { get; init; } = [];
    public int Speed { get; init; }
    public int HpPerLevel { get; init; }
    public string Note { get; init; } = "";
}

public sealed record RpgWeapon(string Name, string Skill, string Damage, string Range);
/// <param name="Cap">敏捷加值上限；为空表示不限</param>
public sealed record RpgArmor(string Name, int Value, int? Cap = null);

public sealed record RpgSystem
{
    public required string Name { get; init; }
    public required string Short { get; init; }
    public required string Gm { get; init; }
    public required string Pc { get; init; }
    public required string LevelName { get; init; }
    public required string ClassName { get; init; }
    public required string OriginName { get; init; }
    public required string[] Stats { get; init; }
    public required Dictionary<string, RpgSkill> Skills { get; init; }
    public required Dictionary<string, string> Aliases { get; init; }
    public required RpgClass[] Classes { get; init; }
    public required RpgOrigin[] Origins { get; init; }
    public required RpgWeapon[] Weapons { get; init; }
    public required RpgArmor[] Armors { get; init; }
    public int[] Scores { get; init; } = [];
    public int[][] Slots { get; init; } = [];
    public string[] Required { get; init; } = [];
    public int StatPoints { get; init; }
    public int StatMin { get; init; }
    public int StatMax { get; init; }
    public int SkillPoints { get; init; }
    public int SkillMax { get; init; }

    public RpgClass? Class(string name) => Array.Find(Classes, x => x.Name == name.Trim());

    private static readonly Dictionary<RuleSystem, RpgSystem> All = Json.Read<Dictionary<RuleSystem, RpgSystem>>(GameData.Text("systems.json"));
    /// <summary>COC 不在此表，规则见 Rules</summary>
    public static RpgSystem Of(RuleSystem s) => All[s];
    public static string Label(RuleSystem s) => s == RuleSystem.Coc7 ? "克苏鲁的呼唤 第七版" : Of(s).Name;
    public static string ShortLabel(RuleSystem s) => s == RuleSystem.Coc7 ? "COC7" : Of(s).Short;
    public static string PcOf(RuleSystem s) => s == RuleSystem.Coc7 ? "调查员" : Of(s).Pc;
}
