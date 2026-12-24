using Wpf.Ui.Appearance;
using Wpf.Ui.Controls;

namespace AiCoc.App;

/// <summary>三套主题都建立在 Fluent 控件之上，只改变配色、标题字体和窗口材质。</summary>
public static class Theme
{
    private sealed record Palette(string Bg, string Panel, string Panel2, string Ink, string Muted, string Line, string? Accent, string Danger, string Good, string? Mark, string Head);


    private static readonly Palette ArchiveLight = new("#E6DAC0", "#F8F2E4", "#EDE2CA", "#2A2520", "#665943", "#CDBD98", "#1F4A52", "#9B2A1F", "#35603A", "#9B2A1F", "FangSong, STFangsong, Microsoft YaHei UI");
    private static readonly Palette ArchiveDark = new("#1B1713", "#2A241D", "#352D23", "#E6D9BD", "#B0A284", "#55483A", "#86B3B5", "#E58273", "#8FB887", "#E58273", ArchiveLight.Head);
    private static readonly Palette Mythos = new("#07100E", "#0F1C18", "#172822", "#CBDBD0", "#8CA699", "#2A463D", "#6FC29A", "#E07A6B", "#8ED08A", "#B8D46A", "KaiTi, STKaiti, Microsoft YaHei UI");
    private static readonly Palette PlainLight = new("#F3F3F3", "#FBFBFB", "#F0F0F0", "#1B1B1B", "#5D5D5D", "#E0E0E0", null, "#C42B1C", "#0F7B0F", null, "Segoe UI Variable Display, Segoe UI, Microsoft YaHei UI");
    private static readonly Palette PlainDark = new("#202020", "#2B2B2B", "#353535", "#FFFFFF", "#C5C5C5", "#404040", null, "#FF99A4", "#6CCB5F", null, PlainLight.Head);

    /// <summary>覆盖 Fluent 控件自身的画刷，让它们融入带色调的主题。</summary>
    private static readonly (string Key, Func<Palette, string> Color)[] Overrides =
    [
        ("TextFillColorPrimaryBrush", p => p.Ink), ("TextFillColorSecondaryBrush", p => p.Muted), ("TextFillColorTertiaryBrush", p => p.Muted),
        ("TextControlForeground", p => p.Ink), ("TextControlPlaceholderForeground", p => p.Muted), ("ButtonForeground", p => p.Ink),
        ("ApplicationBackgroundBrush", p => p.Bg), ("SolidBackgroundFillColorBaseBrush", p => p.Panel), ("SolidBackgroundFillColorTertiaryBrush", p => p.Panel),
        ("CardBackgroundFillColorDefaultBrush", p => p.Panel), ("CardBackgroundFillColorSecondaryBrush", p => p.Panel2), ("CardStrokeColorDefaultBrush", p => p.Line),
        ("CardBackground", p => p.Panel), ("CardBackgroundPointerOver", p => p.Panel2), ("CardBackgroundPressed", p => p.Panel2), ("CardBorderBrush", p => p.Line),
        ("ContentDialogBackground", p => p.Panel), ("ContentDialogTopOverlay", p => p.Panel), ("ContentDialogBorderBrush", p => p.Line), ("ContentDialogForeground", p => p.Ink),
        ("ComboBoxDropDownBackground", p => p.Panel), ("ComboBoxForeground", p => p.Ink), ("ComboBoxDropDownForeground", p => p.Ink), ("ContextMenuBackground", p => p.Panel), ("FlyoutBackground", p => p.Panel),
    ];

    /// <summary>控件库在切换主题时会把强调色固定成上一套的值，所以每次都由这里写明。</summary>
    private static readonly string[] AccentFills =
    [
        "ToggleButtonBackgroundChecked", "ToggleButtonBackgroundCheckedPointerOver", "ToggleButtonBackgroundCheckedPressed", "AccentButtonBackground", "AccentButtonBackgroundPointerOver", "AccentButtonBackgroundPressed",
        "ToggleSwitchFillOn", "ToggleSwitchFillOnPointerOver", "ToggleSwitchFillOnPressed", "ToggleSwitchStrokeOn", "ToggleSwitchStrokeOnPointerOver", "ToggleSwitchStrokeOnPressed",
        "CheckBoxCheckBackgroundFillChecked", "CheckBoxCheckBackgroundFillCheckedPointerOver", "CheckBoxCheckBackgroundFillCheckedPressed", "ComboBoxItemPillFillBrush", "ProgressRingForegroundThemeBrush",
        "NavigationViewSelectionIndicatorForeground", "TextControlFocusedBorderBrush",
    ];
    private static readonly string[] OnAccent =
    [
        "ToggleButtonForegroundChecked", "ToggleButtonForegroundCheckedPointerOver", "ToggleButtonForegroundCheckedPressed", "AccentButtonForeground", "AccentButtonForegroundPointerOver",
        "ToggleSwitchKnobFillOn", "ToggleSwitchKnobFillOnPointerOver", "ToggleSwitchKnobFillOnPressed", "CheckBoxCheckGlyphForeground",
    ];

    public static event Action? Changed;
    public static bool IsPlain { get; private set; }

    private static Color C(string hex) => (Color)ColorConverter.ConvertFromString(hex);
    private static SolidColorBrush Brush(Color c)
    {
        var b = new SolidColorBrush(c);
        b.Freeze();
        return b;
    }

    public static void Apply(Prefs prefs, FluentWindow? window)
    {
        var dark = prefs.Theme == ThemeName.Mythos || prefs.Mode == ThemeMode.Dark
            || (prefs.Mode == ThemeMode.Auto && ApplicationThemeManager.GetSystemTheme() is SystemTheme.Dark or SystemTheme.Glow or SystemTheme.CapturedMotion or SystemTheme.HCBlack);
        var p = prefs.Theme switch
        {
            ThemeName.Mythos => Mythos,
            ThemeName.Archive => dark ? ArchiveDark : ArchiveLight,
            _ => dark ? PlainDark : PlainLight,
        };
        IsPlain = prefs.Theme == ThemeName.Plain;
        var backdrop = IsPlain ? WindowBackdropType.Mica : WindowBackdropType.None;
        ApplicationThemeManager.Apply(dark ? ApplicationTheme.Dark : ApplicationTheme.Light, backdrop, false);
        if (p.Accent is null) ApplicationAccentColorManager.ApplySystemAccent();
        else ApplicationAccentColorManager.Apply(C(p.Accent), C(p.Accent), C(p.Accent), C(p.Accent));

        var r = Application.Current.Resources;
        foreach (var (key, color) in Overrides)
        {
            r.Remove(key);
            if (!IsPlain) r[key] = Brush(C(color(p)));
        }
        var accent = p.Accent is null ? ApplicationAccentColorManager.PrimaryAccent : C(p.Accent);
        foreach (var (key, c) in new[]
        {
            ("Bg", C(p.Bg)), ("Panel", C(p.Panel)), ("Panel2", C(p.Panel2)), ("Ink", C(p.Ink)), ("Muted", C(p.Muted)), ("Line", C(p.Line)), ("Accent", accent),
            ("Danger", C(p.Danger)), ("Good", C(p.Good)), ("Mark", p.Mark is null ? accent : C(p.Mark)),
            // 自己的发言：面板色混入少量强调色
            ("Mine", Color.FromRgb(Mix(C(p.Panel).R, accent.R), Mix(C(p.Panel).G, accent.G), Mix(C(p.Panel).B, accent.B))),
        }) r[$"Coc.{key}"] = Brush(c);
        r["ListBoxItemSelectedBackgroundThemeBrush"] = r["Coc.Mine"];
        r["ListBoxItemSelectedForegroundThemeBrush"] = r["Coc.Ink"];
        foreach (var key in AccentFills) r[key] = Brush(accent);
        var bright = accent.R * 0.299 + accent.G * 0.587 + accent.B * 0.114 > 140;
        foreach (var key in OnAccent) r[key] = bright ? Brushes.Black : Brushes.White;
        var body = FontList.Family(prefs.UiFont, FontList.Sans);
        r["Coc.Body"] = r["ContentControlThemeFontFamily"] = body;
        r["Coc.Head"] = FontList.Family(prefs.UiFont, p.Head);
        r["Coc.Num"] = FontList.Family(prefs.UiFont, "Cascadia Mono, Consolas, Microsoft YaHei UI");
        r["Coc.Story"] = prefs.TextFont.Length > 0 ? FontList.Family(prefs.TextFont, FontList.Sans) : body;
        if (window is not null)
        {
            window.WindowBackdropType = backdrop;
            if (IsPlain) window.Background = Brushes.Transparent;
            else window.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "Coc.Bg");
        }
        Changed?.Invoke();
    }

    private static byte Mix(byte a, byte b) => (byte)(a * 0.84 + b * 0.16);
}
