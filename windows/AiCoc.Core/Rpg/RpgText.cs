using System.Text.RegularExpressions;
using AiCoc.Core.Import;

namespace AiCoc.Core;

/// <param name="Warnings">需要用户核对的事项</param>
/// <param name="NeedsAi">识别不足，建议用 AI 整理</param>
public sealed record RpgImport(Character Character, List<string> Warnings, bool NeedsAi);

/// <summary>从文字里读出 COC 以外规则的角色卡，如“力量 16（+3）”“察觉 +5”“生命 12/12”。</summary>
public static class RpgText
{
    private const RegexOptions I = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private const string Word = @"(?:[A-Za-z]+(?: [A-Za-z]+)+|[A-Za-z\u4e00-\u9fff][A-Za-z\u4e00-\u9fff:]*)";
    private static readonly Regex Field = new(@"(姓名|名字|角色名|种族|文化背景|出身|职业|性别|年龄|玩家)\s*[:=]\s*([^\s,;|，；、。]+)");
    private static readonly Regex Pair = new($@"({Word})\s*[:=]?\s*([+\-]?[0-9]{{1,4}})(?![0-9dD])(?:\s*/\s*([0-9]{{1,4}}))?");
    private static readonly Regex DiceExpr = new(@"[0-9]*\s*[dD]\s*[0-9]+(?:\s*[+\-]\s*[0-9]+)?");

    private static string? Vital(string name) => name.ToUpperInvariant() switch
    {
        "HP" or "生命" or "生命值" or "体力" => "hp", "AC" or "护甲等级" or "防御等级" => "armor", "SP" or "护甲" or "护甲值" or "躯干护甲" => "armor",
        "头部护甲" or "头盔" => "head", "等级" or "LV" or "LEVEL" or "职业等级" => "level", "年龄" => "age", "人性" => "humanity", _ => null,
    };

    /// <summary>按出现的属性名猜测是哪套规则，拿不准时当作 COC。</summary>
    public static RuleSystem Guess(string text)
    {
        bool Has(string pattern) => Regex.IsMatch(text, pattern, I);
        if (Has(@"共情|\bEMP\b") && Has(@"反应|\bREF\b")) return RuleSystem.Cpred;
        return Has(@"感知|\bWIS\b") && Has(@"魅力|\bCHA\b") && !Has(@"体型|教育|\bSIZ\b|\bEDU\b") ? RuleSystem.Dnd5e : RuleSystem.Coc7;
    }

    public static RpgImport Parse(RuleSystem system, string input, CardSource source = CardSource.Text)
    {
        var def = RpgSystem.Of(system);
        var text = Dice.HalfWidth(input).Replace("\r\n", "\n").Replace('\r', '\n');
        var card = RpgChargen.Blank(system) with { Source = source, Backstory = Drafts.Cut(input.Trim(), 20000) };
        var r = card.Rpg!;
        string Get(string[] keys)
        {
            foreach (Match m in Field.Matches(text))
                if (keys.Contains(m.Groups[1].Value)) return m.Groups[2].Value;
            return "";
        }
        var name = Get(["姓名", "名字", "角色名"]);
        var job = Get(["职业"]);
        if (job.Length == 0) job = def.Classes.FirstOrDefault(c => text.Contains(c.Name, StringComparison.Ordinal))?.Name ?? "";
        // “战士3”这样的写法
        var level = 0;
        if (Regex.Match(job, @"^(.+?)([0-9]{1,2})级?$") is { Success: true } jm) (job, level) = (jm.Groups[1].Value, int.Parse(jm.Groups[2].Value));
        var origin = Get(["种族", "文化背景", "出身"]);

        var stats = new Dictionary<string, int>();
        var raw = new List<(string Name, int Value, bool Signed)>();
        int? hp = null, max = null, armor = null, head = null, age = null, humanity = null;
        foreach (Match m in Pair.Matches(DiceExpr.Replace(text, " ")))
        {
            var n = m.Groups[1].Value.Trim();
            var v = int.Parse(m.Groups[2].Value);
            switch (Vital(n))
            {
                case "hp": (hp, max) = (v, m.Groups[3].Success ? int.Parse(m.Groups[3].Value) : max); continue;
                case "armor": armor = v; continue;
                case "head": head = v; continue;
                case "level": level = v; continue;
                case "age": age = v; continue;
                case "humanity": humanity = v; continue;
            }
            var key = RpgRules.Canonical(system, n);
            if (def.Stats.Contains(key)) stats.TryAdd(key, v);
            else raw.Add((key, v, m.Groups[2].Value[0] is '+' or '-'));
        }

        level = Math.Clamp(level == 0 ? system == RuleSystem.Cpred ? 4 : 1 : level, 1, 99);
        var skills = new Dictionary<string, int>();
        var saves = new List<string>();
        foreach (var (k, v, signed) in raw)
        {
            if (system == RuleSystem.Custom) skills.TryAdd(Drafts.Cut(k, 60), Math.Clamp(v, -999, 999));
            else if (system == RuleSystem.Cpred)
            {
                // 超过 10 的是“属性 + 等级”的总值
                if (def.Skills.GetValueOrDefault(k.Split(':')[0]) is { } known) skills.TryAdd(Drafts.Cut(k, 60), Math.Clamp(v > 10 ? v - stats.GetValueOrDefault(known.Stat, 5) : v, 0, 10));
            }
            else
            {
                // 卡上写的是最终加值，倒推是否熟练
                var save = k.EndsWith("豁免", StringComparison.Ordinal);
                var stat = save ? RpgRules.Canonical(system, k[..^2]) : def.Skills.GetValueOrDefault(k)?.Stat;
                if (stat is null || !def.Stats.Contains(stat) || !signed) continue;
                var over = v - RpgRules.Mod(stats.GetValueOrDefault(stat, 10));
                var prof = RpgRules.Proficiency(level);
                if (over < prof) continue;
                if (save) saves.Add(stat);
                else skills[k] = over >= prof * 2 ? 2 : 1;
            }
        }

        var warnings = new List<string>();
        var missing = def.Stats.Where(k => !stats.ContainsKey(k)).ToList();
        if (missing.Count > 0) warnings.Add($"未识别到属性：{string.Join('、', missing)}（暂按 {(system == RuleSystem.Dnd5e ? 10 : 5)} 处理）");
        if (hp is null) warnings.Add("未识别到生命值");
        if (name.Length == 0) warnings.Add("未识别到姓名");
        if (skills.Count == 0) warnings.Add("未识别到技能");
        foreach (var (k, v) in stats)
            if (system == RuleSystem.Dnd5e ? v is < 1 or > 30 : v is < 0 or > 20) warnings.Add($"{k}为 {v}，超出常见范围");

        foreach (var (k, v) in stats) r.Stats[k] = Math.Clamp(v, -999, 999);
        var cls = def.Class(job);
        var hpMax = Math.Clamp(max ?? hp ?? (system == RuleSystem.Cpred ? 10 + 5 * ((r.Stats["体格"] + r.Stats["意志"] + 1) / 2) : 10), 1, 999);
        var resources = new List<RpgResource>();
        if (system == RuleSystem.Dnd5e && cls is not null) resources = RpgChargen.ClassResources(def, cls, Math.Min(level, 20), r.Stats);
        if (system == RuleSystem.Cpred)
        {
            var full = Math.Clamp(r.Stats["共情"] * 10, 0, 999);
            resources.Add(new(RpgRules.Humanity, Math.Clamp(humanity ?? full, 0, full), full));
        }
        card = card with
        {
            Name = name.Length > 0 ? Drafts.Cut(name, 60) : card.Name, Occupation = Drafts.Cut(job, 60), Gender = Drafts.Cut(Get(["性别"]), 20), PlayerName = Drafts.Cut(Get(["玩家"]), 60),
            Age = Math.Clamp(age ?? 25, 1, 999), HpMax = hpMax, Hp = Math.Clamp(hp ?? hpMax, 0, hpMax), Luck = system == RuleSystem.Cpred ? Math.Clamp(r.Stats["幸运"], 0, 999) : 0,
            Rpg = r with
            {
                Origin = Drafts.Cut(origin, 60), Level = level, Skills = skills, Saves = [.. saves.Distinct()], Resources = resources,
                Armor = Math.Clamp(armor ?? r.Armor, 0, 999), HeadArmor = Math.Clamp(head ?? (system == RuleSystem.Cpred ? armor ?? 0 : 0), 0, 999),
            },
        };
        return new(card, warnings, system == RuleSystem.Custom ? skills.Count == 0 : missing.Count > 0);
    }

    /// <summary>读取任意支持的文件。酒馆卡保留名字、头像与背景。</summary>
    public static RpgImport From(RuleSystem system, CardImport file)
    {
        var x = Parse(system, file.Text, file.Draft.Source);
        if (file.Draft.Source != CardSource.Tavern) return x;
        return x with
        {
            Character = x.Character with { Name = string.IsNullOrWhiteSpace(file.Draft.Name) ? x.Character.Name : Drafts.Cut(file.Draft.Name.Trim(), 60), Avatar = string.IsNullOrEmpty(file.Draft.Avatar) ? null : file.Draft.Avatar, Backstory = Drafts.Cut(file.Draft.Backstory, 20000) },
            NeedsAi = true,
        };
    }
}
