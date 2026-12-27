using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core;

/// <summary>随机表的一行或牌堆里的一种牌。牌堆里 From–To 的个数就是张数。</summary>
public sealed record TableRow(int From, int To, string Text);

/// <summary>随机表或牌堆，存在资料库里。内容只给房主和 KP 看，玩家只看到抽出的结果。</summary>
public sealed partial record RandomTable
{
    public const int MaxRows = 1000;

    public required string Id { get; init; }
    public string Title { get; init; } = "";
    /// <summary>牌堆：抽出的不放回，抽完再洗</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool Deck { get; init; }
    /// <summary>掷什么骰子，牌堆不用</summary>
    public string Dice { get; init; } = "";
    public List<TableRow> Rows { get; init; } = [];
    public long CreatedAt { get; init; }

    [GeneratedRegex(@"^([0-9]{1,3})(?:\s*[-–—~～至]\s*([0-9]{1,3}))?(\s*[:：.、,，|)）]\s*|\s+)(\S.*)$")] private static partial Regex Numbered();
    [GeneratedRegex(@"^(\S.*?)\s*[×xX*]\s*([0-9]{1,3})$")] private static partial Regex Copies();
    [GeneratedRegex(@"^(?:骰子|dice)\s*[:：]\s*(.+)$", RegexOptions.IgnoreCase)] private static partial Regex Header();

    /// <summary>
    /// 从文字读出各行。写了编号（“1-3：雨”）时按编号，否则逐行依次编号，行尾“×3”表示占三份。
    /// 第一行可以写“骰子：2D6”。编号不连续或与骰子对不上时抛出。
    /// </summary>
    public static RandomTable Parse(string text, bool deck, string id = "", string title = "")
    {
        var lines = text.ReplaceLineEndings("\n").Split('\n').Select(l => l.Trim()).Where(l => l.Length > 0).ToList();
        var dice = "";
        if (lines.Count > 0 && Header().Match(lines[0]) is { Success: true } h)
        {
            dice = Core.Dice.Normalize(h.Groups[1].Value);
            lines.RemoveAt(0);
        }
        if (lines.Count == 0) throw new CocException("还没有内容，每行写一条");
        if (lines.Count > MaxRows) throw new CocException($"最多 {MaxRows} 行");
        var hits = lines.Select(l => Numbered().Match(l)).ToList();
        var rows = hits.All(m => m.Success) ? hits.Select(m =>
        {
            int from = Number(m.Groups[1].Value), to = m.Groups[2].Success ? Number(m.Groups[2].Value) : from;
            return new TableRow(from, to, Unquote(m.Groups[4].Value));
        }).ToList() : [];
        var gap = Enumerable.Range(0, rows.Count).FirstOrDefault(i => rows[i].To < rows[i].From || (i > 0 && rows[i].From != rows[i - 1].To + 1), -1);
        // 只用空格隔开时，“3 个哥布林”也会被当成编号，编号不连续就按普通文字处理
        if (gap >= 0 && hits.Any(m => m.Groups[3].Value.Trim().Length == 0)) rows = [];
        else if (gap >= 0) throw new CocException($"第 {gap + 1} 行的编号接不上前一行");
        if (rows.Count == 0)
        {
            var next = 1;
            foreach (var l in lines)
            {
                var m = Copies().Match(l);
                var n = m.Success ? Math.Max(1, int.Parse(m.Groups[2].Value)) : 1;
                rows.Add(new(next, next + n - 1, Unquote(m.Success ? m.Groups[1].Value : l)));
                next += n;
            }
        }
        if (deck) dice = "";
        else if (dice.Length == 0) dice = Guess(rows[0].From, rows[^1].To);
        return new RandomTable { Id = id, Title = title, Deck = deck, Dice = dice, Rows = rows }.Checked();
    }

    /// <summary>百分骰的 00 是 100。</summary>
    private static int Number(string s) => s == "00" ? 100 : int.Parse(s);
    private static string Unquote(string s) => s.Length > 1 && s[0] == '"' && s[^1] == '"' ? s[1..^1].Replace("\"\"", "\"") : s;

    /// <summary>1–20 是 1D20，2–12 是 2D6。</summary>
    private static string Guess(int from, int to) => from > 0 && to % from == 0 ? $"{from}D{to / from}" : throw new CocException($"编号从 {from} 到 {to}，看不出用什么骰子。请在第一行写明，例如“骰子：2D6”");

    /// <summary>检查长度与取值。来自文件或备份的必须先过这里。</summary>
    public RandomTable Checked()
    {
        if (Rows.Count is 0 or > MaxRows || Rows.Any(r => r.Text.Trim().Length is 0 or > 500 || r.To < r.From)) throw new CocException("每行应为 1–500 字");
        for (var i = 1; i < Rows.Count; i++)
            if (Rows[i].From != Rows[i - 1].To + 1) throw new CocException($"第 {i + 1} 行的编号接不上前一行");
        if (Rows[^1].To - Rows[0].From >= MaxRows) throw new CocException($"总数不能超过 {MaxRows}");
        if (Deck) return this;
        var range = Core.Dice.Range(Dice);
        return range.Min == Rows[0].From && range.Max == Rows[^1].To ? this : throw new CocException($"{Dice} 会掷出 {range.Min}–{range.Max}，编号却是 {Rows[0].From}–{Rows[^1].To}");
    }

    /// <summary>写回可以编辑的文字。</summary>
    public string ToText()
    {
        if (Deck) return string.Join('\n', Rows.Select(r => r.To > r.From ? $"{r.Text}×{r.To - r.From + 1}" : r.Text));
        var plain = Rows[0].From > 0 && Rows[^1].To % Rows[0].From == 0 && Dice == $"{Rows[0].From}D{Rows[^1].To / Rows[0].From}";
        return (plain ? "" : $"骰子：{Dice}\n") + string.Join('\n', Rows.Select(r => r.To > r.From ? $"{r.From}-{r.To}：{r.Text}" : $"{r.From}：{r.Text}"));
    }

    [JsonIgnore] public int Cards => Rows[^1].To - Rows[0].From + 1;

    /// <summary>牌堆里还没抽出的牌。drawn 为上次洗牌后抽出的；改过牌堆后，已经没有的牌不影响其余。</summary>
    public List<string> Left(IEnumerable<string> drawn)
    {
        var cards = Rows.SelectMany(r => Enumerable.Repeat(r.Text, r.To - r.From + 1)).ToList();
        foreach (var d in drawn) cards.Remove(d);
        return cards;
    }

    /// <summary>抽一次。结果只由骰子决定。</summary>
    public DrawEvent Draw(IReadOnlyList<string> drawn, Rng rng)
    {
        if (!Deck)
        {
            var roll = Core.Dice.Roll(Dice, rng);
            return new(Id, Title) { Text = Rows.First(r => roll.Total >= r.From && roll.Total <= r.To).Text, Roll = roll };
        }
        var left = Left(drawn);
        var shuffled = left.Count == 0;
        if (shuffled) left = Left([]);
        var i = rng(left.Count) - 1;
        return new(Id, Title) { Text = left[i], Left = left.Count - 1, Shuffled = shuffled };
    }
}
