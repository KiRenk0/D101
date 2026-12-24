using System.Text.RegularExpressions;

namespace AiCoc.Core.Import;

/// <summary>解析“.st 力量50敏捷60”以及“力量：50”这类文字卡。</summary>
public static class TextCard
{
    private const RegexOptions I = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private const string Name = @"[A-Za-z一-鿿][A-Za-z一-鿿:()/&·]*?";

    private static readonly Regex St = new(@"(?:^|\n)\s*[.。/]\s*(?:st|dst|人物卡录入)\s*", I);
    private static readonly Regex Named = new(@"(?:^|\n)\s*([^\n0-9]{1,20}?)--(?=\S)");
    private static readonly Regex LineHead = new(@"^[\s#*\-【\[]+");
    private static readonly Regex TitleTail = new(@"^[\s*】\]:]+");
    private static readonly Regex Data = new($@"{Name}\s*[:=]?\s*[0-9]{{1,3}}(?![0-9])");
    private static readonly Regex DataWord = new("(力量|体质|敏捷|技能|STR|CON|DEX)", I);
    private static readonly Regex Heading = new(@"^\s*#");
    private static readonly Regex Pair = new(@"([A-Za-z一-鿿]{2,5})\s*[:=]\s*([^\s,;|，；、。]+)");
    private static readonly Regex Digits = new(@"^[0-9]+\z");
    private static readonly Regex DiceExpr = new(@"[0-9]*\s*[dD]\s*[0-9]+");
    private static readonly Regex Value = new($@"({Name})\s*[:=]?\s*([0-9]{{1,3}})(?![0-9])");
    private static readonly Regex HpMax = new(@"(?:HP|生命值?|体力值?)\s*[:=]?\s*[0-9]+\s*/\s*([0-9]{1,6})", I);
    private static readonly Regex MpMax = new(@"(?:MP|魔法值?)\s*[:=]?\s*[0-9]+\s*/\s*([0-9]{1,6})", I);

    public static CardDraft Parse(string input)
    {
        var d = new CardDraft { Source = CardSource.Text };
        var text = Dice.HalfWidth(input).Replace("\r\n", "\n").Replace('\r', '\n');

        // .st 名字--力量50…
        var st = St.Match(text);
        if (st.Success)
        {
            text = $"{text[..st.Index]}\n{text[(st.Index + st.Length)..]}";
            var named = Named.Match(text);
            if (named.Success)
            {
                d.Name = named.Groups[1].Value.Trim();
                text = $"{text[..named.Index]}\n{text[(named.Index + named.Length)..]}";
            }
        }

        // 文字字段与背景段落
        var story = new List<string>();
        var rest = new List<string>();
        var inStory = false;
        foreach (var line in text.Split('\n'))
        {
            var head = LineHead.Replace(line, "");
            var title = Array.Find(GameData.Rules.StoryFields, f => head.StartsWith(f, StringComparison.Ordinal));
            if (title is not null)
            {
                inStory = true;
                story.Add($"【{title}】{TitleTail.Replace(head[title.Length..], "").Trim()}");
                continue;
            }
            if (inStory)
            {
                if (!(Data.IsMatch(line) && DataWord.IsMatch(line)) && !Heading.IsMatch(line))
                {
                    if (line.Trim().Length > 0) story.Add(line.Trim());
                    continue;
                }
                inStory = false;
            }
            var left = line;
            foreach (Match m in Pair.Matches(line))
            {
                var value = m.Groups[2].Value;
                if (Drafts.TextField(m.Groups[1].Value) is not { } field || Digits.IsMatch(value)) continue;
                Drafts.SetText(d, field, value.TrimEnd('*'));
                var at = left.IndexOf(m.Value, StringComparison.Ordinal);
                if (at >= 0) left = $"{left[..at]} {left[(at + m.Length)..]}";
            }
            rest.Add(left);
        }
        d.Backstory = string.Join('\n', story);

        var unknown = new List<string>();
        // 伤害表达式里的 D6、DB 不是技能
        var body = DiceExpr.Replace(string.Join('\n', rest), " ");
        foreach (Match m in Value.Matches(body))
        {
            var name = m.Groups[1].Value;
            if (!Drafts.Put(d, name, int.Parse(m.Groups[2].Value), st.Success) && !unknown.Contains(name)) unknown.Add(name);
        }
        // “HP 11/12”：后一个数是上限
        if (HpMax.Match(body) is { Success: true } hp) d.HpMax = int.Parse(hp.Groups[1].Value);
        if (MpMax.Match(body) is { Success: true } mp) d.MpMax = int.Parse(mp.Groups[1].Value);
        if (unknown.Count > 0) d.Warnings.Add($"有些名称不认识，已忽略：{string.Join('、', unknown.Take(12))}");
        return d;
    }
}
