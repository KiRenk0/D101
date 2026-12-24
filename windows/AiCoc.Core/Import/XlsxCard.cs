using System.Globalization;
using System.IO.Compression;
using System.Text.RegularExpressions;
using System.Xml;
using System.Xml.Linq;

namespace AiCoc.Core.Import;

/// <summary>单元格为 string、double、null（空），或 <see cref="Merged"/>（合并区域中非左上角的格子，查找时跳过）。</summary>
public sealed record SheetData(string Name, List<List<object?>> Rows)
{
    public static readonly object Merged = new();

    public string ToText() => $"# {Name}\n" + string.Join('\n', Rows
        .Select(r => string.Join(' ', r.Where(c => c is not null && c != Merged).Select(XlsxCard.Show)))
        .Where(x => x.Length > 0));
}

public static class XlsxCard
{
    private const int MaxRows = 400, MaxCols = 120;

    // ---------- 读取文件 ----------

    private static readonly Regex Numeric = new(@"^\s*-?[0-9]+(\.[0-9]+)?\s*\z");
    private static readonly Regex Ref = new("^([A-Z]{1,3})([0-9]{1,7})$");

    public static List<SheetData> Read(byte[] data)
    {
        try
        {
            using var zip = new ZipArchive(new MemoryStream(data), ZipArchiveMode.Read);
            var book = Load(zip, "xl/workbook.xml") ?? throw new InvalidDataException();
            var rels = (Load(zip, "xl/_rels/workbook.xml.rels") ?? throw new InvalidDataException()).Descendants()
                .Where(e => e.Name.LocalName == "Relationship")
                .ToDictionary(e => (string)e.Attribute("Id")!, e => (string)e.Attribute("Target")!);
            var shared = Load(zip, "xl/sharedStrings.xml")?.Root!.Elements().Where(e => e.Name.LocalName == "si").Select(RichText).ToArray() ?? [];
            var sheets = new List<SheetData>();
            foreach (var s in book.Descendants().Where(e => e.Name.LocalName == "sheet"))
            {
                var rid = s.Attributes().FirstOrDefault(a => a.Name.LocalName == "id" && a.Name.NamespaceName.Length > 0)?.Value;
                if (rid is null || !rels.TryGetValue(rid, out var target)) continue;
                var path = target.StartsWith('/') ? target[1..] : $"xl/{target}";
                if (Load(zip, path) is { } sheet) sheets.Add(new((string?)s.Attribute("name") ?? "", Rows(sheet, shared)));
            }
            return sheets;
        }
        catch (Exception e) when (e is InvalidDataException or XmlException or ArgumentException or FormatException or NullReferenceException)
        {
            throw new CocException("无法读取这个表格。请确认它是 .xlsx 文件；旧版 .xls 请先用 Excel 或 WPS 另存为 .xlsx");
        }
    }

    private static XDocument? Load(ZipArchive zip, string path)
    {
        if (zip.GetEntry(path) is not { } entry) return null;
        using var stream = entry.Open();
        using var reader = XmlReader.Create(stream, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null });
        return XDocument.Load(reader, LoadOptions.PreserveWhitespace);
    }

    /// <summary>拼接富文本，跳过注音。</summary>
    private static string RichText(XElement e) => string.Concat(e.Descendants()
        .Where(x => x.Name.LocalName == "t" && !x.Ancestors().Any(a => a.Name.LocalName == "rPh"))
        .Select(x => x.Value));

    private static (int Row, int Col)? Address(string? s)
    {
        var m = Ref.Match(s ?? "");
        if (!m.Success) return null;
        return (int.Parse(m.Groups[2].Value), m.Groups[1].Value.Aggregate(0, (n, c) => n * 26 + c - 'A' + 1));
    }

    private static List<List<object?>> Rows(XDocument sheet, string[] shared)
    {
        var cells = new Dictionary<(int, int), object?>();
        int maxRow = 0, maxCol = 0;
        void Put(int r, int c, object? v)
        {
            if (r > MaxRows || c > MaxCols) return;
            cells[(r, c)] = v;
            maxRow = Math.Max(maxRow, r);
            maxCol = Math.Max(maxCol, c);
        }
        foreach (var e in sheet.Descendants().Where(e => e.Name.LocalName == "c"))
            if (Address((string?)e.Attribute("r")) is var (r, c)) Put(r, c, Value(e, shared));
        foreach (var e in sheet.Descendants().Where(e => e.Name.LocalName == "mergeCell"))
        {
            var parts = ((string?)e.Attribute("ref") ?? "").Split(':');
            if (parts.Length != 2 || Address(parts[0]) is not var (r1, c1) || Address(parts[1]) is not var (r2, c2)) continue;
            for (var r = r1; r <= Math.Min(r2, MaxRows); r++)
                for (var c = c1; c <= Math.Min(c2, MaxCols); c++)
                    if (r != r1 || c != c1) Put(r, c, SheetData.Merged);
        }
        return [.. Enumerable.Range(1, maxRow).Select(r => Enumerable.Range(1, maxCol).Select(c => cells.GetValueOrDefault((r, c))).ToList())];
    }

    /// <summary>公式取缓存值；错误值、布尔值视为空。</summary>
    private static object? Value(XElement cell, string[] shared)
    {
        var v = cell.Elements().FirstOrDefault(e => e.Name.LocalName == "v")?.Value;
        switch ((string?)cell.Attribute("t"))
        {
            case "s": return int.TryParse(v, out var i) && i >= 0 && i < shared.Length ? Plain(shared[i]) : null;
            case "inlineStr": return Plain(RichText(cell));
            case "str": return Plain(v ?? "");
            case "b" or "e" or "d": return null;
            default: return double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var n) ? n : null;
        }
    }

    private static object? Plain(string s) =>
        Numeric.IsMatch(s) ? double.Parse(s, CultureInfo.InvariantCulture) : s.Trim() is { Length: > 0 } t ? t : null;

    internal static string Show(object? c) => c is double n ? n.ToString(CultureInfo.InvariantCulture) : c as string ?? "";

    // ---------- 识别角色卡 ----------

    private static readonly Regex NameHead = new("^(技能|技能名|技能名称|名称)$");
    private static readonly Regex TotalHead = new("^(成功率|总值|总计|合计|成功|普通|技能值|数值|常规)$");
    private static readonly Regex PartHead = new("^(初始|初始值|基础|基础值|成长|职业|职业点|职业点数|兴趣|兴趣点|兴趣点数)$");
    private static readonly Regex GroupTail = new("[①-⑳0-9:]+$");
    private static readonly Regex OnlyMark = new("^[☆★○●√✓]$");
    private static readonly Regex OnlyDigits = new(@"^[0-9]+\z");
    private static readonly Regex WeaponHead = new("^(武器|武器名|武器名称)$");
    private static readonly Regex DamageHead = new("^(伤害|武器伤害)$");
    private static readonly Regex[] WeaponCols =
    [
        new("^(技能|使用技能|类型|武器类型)$"), new("^(射程|基础射程)$"), new("^(次数|每轮|攻击次数|每回合)$"), new("^(装弹量|弹药|装弹)$"), new("^(故障|故障值)$"),
    ];

    private static object? At(List<object?> row, int c) => c >= 0 && c < row.Count ? row[c] : null;
    private static string Label(object? c) => c is string s ? Skills.CleanLabel(s) : "";
    private static int Round(double v) => (int)Math.Floor(v + 0.5);

    /// <summary>右侧第一个有内容的格子，跳过空白和合并格。</summary>
    private static (object Value, int Col)? Right(List<object?> row, int c, int reach)
    {
        var blanks = 0;
        for (var i = c + 1; i < row.Count && blanks < reach; i++)
        {
            if (row[i] is not { } v) blanks++;
            else if (v != SheetData.Merged) return (v, i);
        }
        return null;
    }

    private static double? NumberNear(List<List<object?>> rows, int r, int c, Func<string, bool> same)
    {
        // 右侧：允许先经过同一属性的另一种写法（力量 | STR | 50）
        var at = Right(rows[r], c, 4);
        if (at is { Value: string s } && same(s)) at = Right(rows[r], at.Value.Col, 4);
        if (at is { Value: double n }) return n;
        for (var i = r + 1; i < Math.Min(rows.Count, r + 4); i++)
        {
            switch (At(rows[i], c))
            {
                case double v: return v;
                case string t:
                    if (!same(t)) return null;
                    if (Right(rows[i], c, 4) is { Value: double w }) return w;
                    break;
            }
        }
        return null;
    }

    private static string? GroupOf(string s)
    {
        var g = Skills.Normalize(GroupTail.Replace(s, "") + ":x").Split(':')[0];
        return GameData.Rules.SkillGroups.ContainsKey(g) ? g : null;
    }

    private static bool ReadSkillTables(List<List<object?>> rows, CardDraft d)
    {
        var found = false;
        for (var r = 0; r < rows.Count; r++)
        {
            var row = rows[r];
            var starts = Enumerable.Range(0, row.Count).Where(i => NameHead.IsMatch(Label(row[i]))).ToArray();
            for (var k = 0; k < starts.Length; k++)
            {
                var start = starts[k];
                var end = k + 1 < starts.Length ? starts[k + 1] : row.Count;
                var total = -1;
                var parts = new List<int>();
                for (var c = start + 1; c < end; c++)
                {
                    // 表头常占两行
                    string[] h = [Label(row[c]), r + 1 < rows.Count ? Label(At(rows[r + 1], c)) : ""];
                    if (total < 0 && h.Any(TotalHead.IsMatch)) total = c;
                    if (h.Any(PartHead.IsMatch)) parts.Add(c);
                }
                if (total < 0 && parts.Count == 0) continue;
                var firstNumber = parts.Append(total < 0 ? int.MaxValue : total).Min();
                var blank = 0;
                for (var i = r + 1; i < rows.Count && blank < 6; i++)
                {
                    var line = rows[i];
                    var texts = line.Skip(start).Take(firstNumber - start).OfType<string>().ToArray();
                    if (texts.Length == 0)
                    {
                        blank++;
                        continue;
                    }
                    var raw = Skills.CleanLabel(texts[0]);
                    if (NameHead.IsMatch(raw)) break;
                    blank = 0;
                    var value = At(line, total) as double?;
                    if (value is null)
                    {
                        var nums = parts.Select(c => At(line, c)).OfType<double>().ToArray();
                        if (nums.Length > 0) value = nums.Sum();
                    }
                    if (value is not (>= 0 and <= 200)) continue;
                    if (value is > 0 and < 1) value *= 100;
                    var spec = texts.Length > 1 && !OnlyMark.IsMatch(texts[1]) ? Skills.CleanLabel(texts[1]) : "";
                    var name = Skills.Normalize(GroupOf(raw) is { } g && !raw.Contains('(')
                        ? spec.Length > 0 ? $"{g}:{spec}" : g == "格斗" ? Skills.Brawl : ""
                        : raw);
                    if (name.Length == 0 || (!Skills.IsKnown(name) && total < 0)) continue;
                    d.Skills[name] = Round(value.Value);
                    found = true;
                }
            }
        }
        return found;
    }

    /// <summary>没有标准表头时的退路：已知技能名右侧连续数字取最大（总值总是最大）。</summary>
    private static void GuessSkills(List<List<object?>> rows, CardDraft d)
    {
        foreach (var row in rows)
            for (var i = 0; i < row.Count; i++)
            {
                var label = Label(row[i]);
                var name = Skills.Normalize(label);
                if (name.Length == 0 || !Skills.IsKnown(name) || Drafts.SlotOf(label) is not null) continue;
                double? max = null;
                for (var at = Right(row, i, 3); at is { Value: double n } x; at = Right(row, x.Col, 1)) max = Math.Max(max ?? n, n);
                if (max is >= 0 and <= 200) d.Skills[name] = Round(max.Value);
            }
    }

    private static void ReadWeapons(List<List<object?>> rows, CardDraft d)
    {
        for (var r = 0; r < rows.Count; r++)
        {
            var row = rows[r];
            var nameCol = row.FindIndex(c => WeaponHead.IsMatch(Label(c)));
            if (nameCol < 0) continue;
            int Col(Regex re) => Enumerable.Range(0, row.Count).Where(i => i != nameCol && re.IsMatch(Label(row[i]))).DefaultIfEmpty(-1).First();
            var dmg = Col(DamageHead);
            if (dmg < 0) continue;
            var cols = WeaponCols.Select(Col).ToArray();
            for (var i = r + 1; i < Math.Min(rows.Count, r + 12); i++)
            {
                var line = rows[i];
                string Text(int c, int max) => Drafts.Cut(Show(At(line, c)), max);
                string name = Text(nameCol, 60), damage = Text(dmg, 60);
                if (name.Length == 0 || damage.Length == 0 || OnlyDigits.IsMatch(name)) continue;
                var skill = Skills.Normalize(Text(cols[0], 40));
                var attacks = Text(cols[2], 20);
                d.Weapons.Add(new()
                {
                    Name = name, Damage = damage, Skill = skill.Length > 0 ? skill : Skills.Brawl, Range = Text(cols[1], 30),
                    Attacks = attacks.Length > 0 ? attacks : "1", Ammo = Text(cols[3], 20), Malfunction = Text(cols[4], 10),
                });
            }
        }
    }

    public static CardDraft Parse(IEnumerable<SheetData> sheets)
    {
        // 半自动卡常带说明页和职业表，只用识别到最多属性的那一页取主数据
        var drafts = sheets.Select(s => ParseSheet(s.Rows)).OrderBy(d => Drafts.MissingAttrs(d).Count).ToList();
        var best = drafts.FirstOrDefault() ?? new CardDraft { Source = CardSource.Xlsx };
        var missing = Drafts.MissingAttrs(best).Count;
        if (missing > 4)
        {
            if (missing == 8) best = new CardDraft { Source = CardSource.Xlsx };
            best.Warnings.Add("表格里没有找到 COC 角色卡的属性栏，请确认文件是否正确，或改用 AI 整理");
            return best;
        }
        foreach (var x in drafts.Skip(1).Where(x => Drafts.MissingAttrs(x).Count > 4))
        {
            if (best.Backstory.Length == 0) best.Backstory = x.Backstory;
            if (best.Weapons.Count == 0) best.Weapons = x.Weapons;
        }
        return best;
    }

    private static CardDraft ParseSheet(List<List<object?>> rows)
    {
        var d = new CardDraft { Source = CardSource.Xlsx };
        var seen = new HashSet<Slot>();
        var story = new List<string>();
        var titles = GameData.Rules.StoryFields;
        for (var r = 0; r < rows.Count; r++)
            for (var c = 0; c < rows[r].Count; c++)
            {
                var s = Label(rows[r][c]);
                if (s.Length == 0) continue;
                if (Drafts.SlotOf(s) is { } slot)
                {
                    if (seen.Contains(slot)) continue;
                    if (NumberNear(rows, r, c, x => Drafts.SlotOf(x)?.Key == slot.Key) is > 0 and < 1000 and var n)
                    {
                        seen.Add(slot);
                        Drafts.Put(d, s, Round(n));
                    }
                    continue;
                }
                if (Drafts.TextField(s) is { } field)
                {
                    if (Right(rows[r], c, 3) is { Value: string v } && Drafts.SlotOf(v) is null && !GameData.Rules.TextFields.ContainsKey(Skills.CleanLabel(v))) Drafts.SetText(d, field, v);
                    continue;
                }
                if (!titles.Contains(s)) continue;
                var body = Right(rows[r], c, 3)?.Value ?? (r + 1 < rows.Count ? At(rows[r + 1], c) : null);
                if (body is string t && !titles.Contains(Skills.CleanLabel(t))) story.Add($"【{s}】{t}");
            }
        d.Backstory = string.Join('\n', story);
        if (!ReadSkillTables(rows, d))
        {
            GuessSkills(rows, d);
            if (d.Skills.Count > 0) d.Warnings.Add("没有找到标准的技能表头，技能值是按位置推测的，请逐项核对");
        }
        ReadWeapons(rows, d);
        return d;
    }
}
