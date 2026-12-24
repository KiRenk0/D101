namespace AiCoc.App;

/// <summary>可供选择的一种字体。Name 写入设置，Label 是系统语言下的名称。</summary>
public sealed class FontChoice(string name, string label, bool chinese)
{
    public string Name { get; } = name;
    public string Label { get; } = label;
    public bool Chinese { get; } = chinese;

    private FontFamily? _family;
    /// <summary>列表滚动到时才加载，用来预览。</summary>
    public FontFamily Family => _family ??= FontList.Family(Name, "");
    public string Note => Name.Length > 0 && !Chinese ? "不含简体中文，中文仍用默认字体" : "";
    public override string ToString() => Label;
}

/// <summary>系统里已安装的字体。逐个检查字形较慢，所以在后台只做一次。</summary>
public static class FontList
{
    public const string Sans = "Segoe UI Variable Text, Segoe UI, Microsoft YaHei UI";

    private static Task<List<FontChoice>>? _all;
    public static Task<List<FontChoice>> All => _all ??= Task.Run(Load);

    /// <summary>选中的字体缺字或已被卸载时，依次使用后面的字体。</summary>
    public static FontFamily Family(string name, string fallback) =>
        new(string.Join(", ", new[] { name.Replace(",", ",,"), fallback.Length > 0 ? fallback : Sans }.Where(x => x.Length > 0)));

    public static string LabelOf(string name) => Label(new FontFamily(name.Replace(",", ",,")), name);

    private static string Label(FontFamily f, string name)
    {
        try
        {
            var names = f.FamilyNames;
            foreach (var lang in new[] { "zh-cn", "zh-hans", "zh-tw", "zh-hk" })
                if (names.TryGetValue(System.Windows.Markup.XmlLanguage.GetLanguage(lang), out var s) && s.Length > 0) return s;
        }
        catch (Exception e) when (e is IOException or ArgumentException or NotSupportedException or UnauthorizedAccessException) { }
        return name;
    }

    private static List<FontChoice> Load()
    {
        var all = new List<FontChoice>();
        foreach (var f in Fonts.SystemFontFamilies)
            try
            {
                // 符号字体没有普通文字，选了以后界面无法辨认
                var glyphs = f.GetTypefaces().Select(t => t.TryGetGlyphTypeface(out var g) ? g : null).FirstOrDefault(g => g is not null);
                if (glyphs is null || glyphs.Symbol || !"Aa0".All(c => glyphs.CharacterToGlyphMap.ContainsKey(c))) continue;
                all.Add(new(f.Source, Label(f, f.Source), "团说骰".All(c => glyphs.CharacterToGlyphMap.ContainsKey(c))));
            }
            catch (Exception e) when (e is IOException or ArgumentException or NotSupportedException or UnauthorizedAccessException or InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        var order = StringComparer.Create(System.Globalization.CultureInfo.GetCultureInfo("zh-CN"), true);
        return [.. all.DistinctBy(x => x.Name).OrderByDescending(x => x.Chinese).ThenBy(x => x.Label, order)];
    }
}
