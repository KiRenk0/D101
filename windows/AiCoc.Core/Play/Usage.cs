using System.Text.Json.Serialization;
using AiCoc.Core.Llm;

namespace AiCoc.Core.Play;

/// <summary>单轮（或一次模型切换）累计的 token 用量与估算费用。</summary>
public sealed record TurnUsage(long Ts, string Role, string ProfileName, string Model, TokenUsage Tokens, double? Cost = null, string Currency = "¥");

/// <summary>一局游戏的累计用量，保存在 settings 的 usage:&lt;gameId&gt; 中。</summary>
public sealed record GameUsage
{
    public const int MaxTurns = 500;

    public List<TurnUsage> Turns { get; init; } = [];
    public TokenUsage Archived { get; init; } = TokenUsage.Zero;
    public Dictionary<string, double> ArchivedCosts { get; init; } = [];

    [JsonIgnore]
    public TokenUsage TotalTokens => Turns.Aggregate(Archived, (acc, t) => acc.Add(t.Tokens));

    [JsonIgnore]
    public Dictionary<string, double> TotalCosts
    {
        get
        {
            var result = new Dictionary<string, double>(ArchivedCosts);
            foreach (var t in Turns)
            {
                if (t.Cost is not { } c) continue;
                var cur = t.Currency.Length > 0 ? t.Currency : "¥";
                result[cur] = result.GetValueOrDefault(cur) + c;
            }
            return result;
        }
    }

    [JsonIgnore] public TurnUsage? LastTurn => Turns.Count > 0 ? Turns[^1] : null;

    public GameUsage Add(TurnUsage turn)
    {
        if (turn.Tokens.Empty) return this;
        var list = new List<TurnUsage>(Turns) { turn };
        var arch = Archived;
        var archCosts = new Dictionary<string, double>(ArchivedCosts);
        while (list.Count > MaxTurns)
        {
            var old = list[0];
            list.RemoveAt(0);
            arch = arch.Add(old.Tokens);
            if (old.Cost is { } c)
            {
                var cur = old.Currency.Length > 0 ? old.Currency : "¥";
                archCosts[cur] = archCosts.GetValueOrDefault(cur) + c;
            }
        }
        return new() { Turns = list, Archived = arch, ArchivedCosts = archCosts };
    }

    public static string FormatCost(double cost, string currency = "¥") => $"{currency}{(cost < 0.01 ? cost.ToString("0.0000") : cost.ToString("0.00"))}";
    public static string FormatCosts(IReadOnlyDictionary<string, double> costs) =>
        costs.Count == 0 ? "未设置单价" : string.Join(" + ", costs.Select(x => FormatCost(x.Value, x.Key)));
}
