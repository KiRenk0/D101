using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

[JsonConverter(typeof(CamelEnum<PaceLength>))]
public enum PaceLength { Normal, Short, Long }

/// <summary>AI 队友的话多话少：只在被点名时开口、最多一人、最多两人。</summary>
[JsonConverter(typeof(CamelEnum<PaceMates>))]
public enum PaceMates { Normal, Quiet, Lively }

[JsonConverter(typeof(CamelEnum<PaceStop>))]
public enum PaceStop { Normal, Often, Rare }

/// <summary>开桌约定里的节奏。全部为默认值时不写进存档，也不改变提示词。</summary>
public sealed record Pace
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public PaceLength Length { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public PaceMates Mates { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public PaceStop Stop { get; init; }

    /// <summary>写给主持人的说明；没有特别约定时为空。</summary>
    public string ForKp()
    {
        var lines = new List<string>();
        if (Length == PaceLength.Short) lines.Add("- 叙述从简，每次大约 50–120 字。");
        if (Length == PaceLength.Long) lines.Add("- 叙述可以细一些，每次大约 200–500 字。");
        if (Stop == PaceStop.Often) lines.Add("- 多停下来：一出现需要玩家选择或反应的地方就停，不要连着推进。");
        if (Stop == PaceStop.Rare) lines.Add("- 过场可以连续推进；遇到危险、重要选择或有人要对玩家说话时仍要停下。");
        return lines.Count == 0 ? "" : $"# 节奏\n玩家事先约定的节奏，与前面的字数建议不同时以这里为准。\n{string.Join('\n', lines)}";
    }
}

/// <summary>谁该接话。只看文字，不请求模型。</summary>
public static partial class Banter
{
    /// <summary>AI 队友这时没有话要说时的回答</summary>
    public const string Silence = "【沉默】";

    [GeneratedRegex(@"[\s·・•.]+")] private static partial Regex Separator();
    [GeneratedRegex(@"^[\u4e00-\u9fff]{3,4}\z")] private static partial Regex Chinese();
    [GeneratedRegex("(?:你们|大家|各位)[^。！!\n]*[？?]")] private static partial Regex Everyone();

    /// <summary>可以用来叫这个人的称呼：全名、外文名的各部分、中文名去掉姓。</summary>
    public static List<string> Aliases(string name)
    {
        var full = name.Trim();
        var result = new List<string> { full };
        result.AddRange(Separator().Split(full));
        if (Chinese().IsMatch(full)) result.Add(full[^2..]);
        return [.. result.Where(x => x.Length >= 2).Distinct()];
    }

    /// <summary>这些话点到了哪些队友，按被提到的先后排列。问“大家”时是所有人。</summary>
    public static List<string> Called(IReadOnlyList<KeyValuePair<string, string>> mates, IEnumerable<string> said)
    {
        var text = string.Join('\n', said);
        if (Everyone().IsMatch(text)) return [.. mates.Select(m => m.Key)];
        return [.. mates
            .Select(m => (m.Key, At: Aliases(m.Value).Select(a => text.IndexOf(a, StringComparison.Ordinal)).Where(i => i >= 0).DefaultIfEmpty(-1).Min()))
            .Where(x => x.At >= 0).OrderBy(x => x.At).Select(x => x.Key)];
    }

    /// <summary>没人被点名时，最久没说话的先开口；同样久的按座位顺序。</summary>
    /// <param name="speakers">全部发言者，按先后排列</param>
    public static List<string> Waiting(IReadOnlyList<string> mates, IReadOnlyList<string> speakers, int count) =>
        [.. mates.OrderBy(m => speakers.ToList().LastIndexOf(m)).Take(count)];

    /// <summary>模型表示没有话要说。</summary>
    public static bool Silent(string text) => text.Trim().Trim('【', '】', '[', ']', '（', '）', '(', ')', '。', '.', '…') is "" or "沉默";

    /// <summary>已经几轮没有开口、而别人在说话的真人玩家。主持人会自然地给他们一个机会。</summary>
    public static List<string> Quiet(IReadOnlyList<string> speakers, IReadOnlyList<string> players, int rounds = 3)
    {
        var turn = 0;
        var last = players.ToDictionary(p => p, _ => 0);
        for (var i = 0; i < speakers.Count; i++)
        {
            if (speakers[i] != Seat.KpId)
            {
                if (last.ContainsKey(speakers[i])) last[speakers[i]] = turn;
            }
            else if (i > 0 && speakers[i - 1] != Seat.KpId) turn++;
        }
        return [.. players.Where(p => turn - last[p] >= rounds && players.Any(o => last[o] > last[p]))];
    }
}
