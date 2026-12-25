using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace AiCoc.Core;

/// <summary>可以直接显示给用户的错误。</summary>
public class CocException(string message) : Exception(message);

/// <summary>枚举写成小驼峰字符串，与存档和联机格式一致。</summary>
public sealed class CamelEnum<T>() : JsonStringEnumConverter<T>(JsonNamingPolicy.CamelCase, false) where T : struct, Enum;

public static class Json
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        // 事件的 type 字段不一定排在最前
        AllowOutOfOrderMetadataProperties = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static string Write<T>(T value) => JsonSerializer.Serialize(value, Options);
    public static T Read<T>(string json) => JsonSerializer.Deserialize<T>(json, Options) ?? throw new JsonException("内容为空");
}

public sealed record Occupation
{
    public required string Name { get; init; }
    public required int[] Credit { get; init; }
    /// <summary>职业点 = 教育×Edu + Plus 中最高属性×2</summary>
    public required int Edu { get; init; }
    public Attr[]? Plus { get; init; }
    /// <summary>固定本职技能；“技艺:*”表示任一专精</summary>
    public required string[] Skills { get; init; }
    public SkillChoice[]? Choices { get; init; }
    public required int Free { get; init; }
}

public sealed record SkillChoice(int Pick, string[] From);
public sealed record PointBuyRule(int Total, int Min, int Max);
public sealed record MadnessSymptom(string Name, string Desc);

public sealed record RuleTables
{
    public required Dictionary<Attr, string> AttrNames { get; init; }
    public required Dictionary<string, string> AttrDice { get; init; }
    public required Dictionary<Level, string> LevelNames { get; init; }
    public required Dictionary<Difficulty, string> DifficultyNames { get; init; }
    /// <summary>值为数字，或 "DEX/2"、"EDU"</summary>
    public required Dictionary<string, JsonElement> Skills { get; init; }
    public required Dictionary<string, int> SkillGroups { get; init; }
    public required Dictionary<string, int> SpecialBase { get; init; }
    public required Dictionary<string, string> Aliases { get; init; }
    public required Dictionary<string, string> GroupAliases { get; init; }
    public required Dictionary<string, string> AttrAliases { get; init; }
    public required Occupation[] Occupations { get; init; }
    public required PointBuyRule PointBuy { get; init; }
    public required int[] QuickArray { get; init; }
    public required Dictionary<string, string> TextFields { get; init; }
    public required string[] StoryFields { get; init; }
    public required Dictionary<string, string> Vitals { get; init; }
    public MadnessSymptom[] MadnessSymptoms { get; init; } = [];
}

/// <summary>随程序内嵌的规则表。来源是 shared/data，两端共用。</summary>
public static class GameData
{
    public static readonly RuleTables Rules = Json.Read<RuleTables>(Text("rules.json"));

    public static string Text(string name)
    {
        using var s = typeof(GameData).Assembly.GetManifestResourceStream(name) ?? throw new InvalidOperationException($"缺少内嵌数据 {name}");
        using var r = new StreamReader(s);
        return r.ReadToEnd();
    }
}
