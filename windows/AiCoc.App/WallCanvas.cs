using System.Windows.Media.Imaging;

namespace AiCoc.App;

/// <summary>线索墙上一张卡的样子。Mark 为只给部分人看时的提示。</summary>
internal sealed record WallCard(string Id, PinKind Kind, string Title, string Text, int X, int Y, ImageSource? Image, string Mark);

/// <summary>线索墙画布：连线在下，卡片在上。</summary>
internal sealed class WallCanvas : ZoomCanvas
{
    public const double CardWidth = 190, CardHeight = 120;

    private List<WallCard> _cards = [];
    private List<WallLink> _links = [];

    public string? Selected { get; set; }
    /// <summary>正在拖动的卡和它的临时位置</summary>
    public (string Id, Point At)? Moving { get; set; }
    /// <summary>正在拉出的连线</summary>
    public (string From, Point To)? Linking { get; set; }

    protected override double MaxFit => 1.1;
    protected override Rect? Extent
    {
        get
        {
            if (_cards.Count == 0) return null;
            var r = _cards.Select(c => new Rect(c.X, c.Y, CardWidth, CardHeight)).Aggregate(Rect.Union);
            r.Inflate(30, 30);
            return r;
        }
    }

    public void Show(List<WallCard> cards, List<WallLink> links)
    {
        var more = cards.Count > _cards.Count;
        (_cards, _links) = (cards, links);
        DrawBase();
        DrawTop();
        // 新钉的卡要看得见；用户自己缩放过之后不再打断
        if (more) Refit();
    }

    public WallCard? At(Point p) => _cards.FindLast(c => new Rect(c.X, c.Y, CardWidth, CardHeight).Contains(p));
    /// <summary>卡片中心在画布上的位置，界面测试用。</summary>
    public Point ToScreen(string id) => ToOuter(Center(id) ?? default);

    private Point Corner(WallCard c) => Moving is { } m && m.Id == c.Id ? m.At : new(c.X, c.Y);
    private Point? Center(string id) => _cards.Find(c => c.Id == id) is { } c && Corner(c) is var p ? new(p.X + CardWidth / 2, p.Y + CardHeight / 2) : null;

    /// <summary>连线随卡片移动，所以都画在上层；底层留空。</summary>
    protected override void DrawBase() => Base.RenderOpen().Close();

    public override void DrawTop()
    {
        using var dc = Top.RenderOpen();
        var pen = new Pen(Res("Danger"), 2.5);
        foreach (var l in _links)
        {
            if (Center(l.From) is not { } a || Center(l.To) is not { } b) continue;
            dc.DrawLine(pen, a, b);
        }
        if (Linking is { } k && Center(k.From) is { } from) dc.DrawLine(new Pen(Res("Danger"), 2.5) { DashStyle = DashStyles.Dash }, from, k.To);
        foreach (var c in _cards) Card(dc, c);
        // 推理写在卡片之上，两张卡靠得近时也看得见
        foreach (var l in _links)
            if (l.Text.Length > 0 && Center(l.From) is { } a && Center(l.To) is { } b) Sign(dc, l.Text.Length > 24 ? l.Text[..24] + "…" : l.Text, new((a.X + b.X) / 2, (a.Y + b.Y) / 2), "Danger", 12);
    }

    private static string Color(PinKind k) => k switch { PinKind.Clue => "Mark", PinKind.Handout => "Accent", PinKind.Person => "Good", PinKind.Place => "Muted", _ => "Line" };
    public static string KindName(PinKind k) => k switch { PinKind.Clue => "线索", PinKind.Handout => "手书", PinKind.Person => "人物", PinKind.Place => "地点", _ => "便签" };

    private void Card(DrawingContext dc, WallCard c)
    {
        var p = Corner(c);
        var r = new Rect(p.X, p.Y, CardWidth, CardHeight);
        dc.DrawRoundedRectangle(Res(c.Kind == PinKind.Note ? "Mine" : "Panel"), new Pen(Res(Selected == c.Id ? "Accent" : "Line"), Selected == c.Id ? 3 : 1), r, 6, 6);
        dc.DrawRoundedRectangle(Res(Color(c.Kind)), null, new(r.X, r.Y, 5, r.Height), 2, 2);
        var y = r.Y + 7;
        double Write(string text, double size, string color, bool bold, double height)
        {
            var f = MapImages.Text(text, size, Res(color), bold);
            (f.MaxTextWidth, f.MaxTextHeight, f.Trimming) = (r.Width - 22, Math.Max(size * 1.5, height), TextTrimming.CharacterEllipsis);
            dc.DrawText(f, new(r.X + 13, y));
            return f.Height;
        }
        y += Write(c.Mark.Length > 0 ? $"{KindName(c.Kind)} · {c.Mark}" : KindName(c.Kind), 10.5, "Muted", false, 16) + 1;
        if (c.Title.Length > 0) y += Write(c.Title, 13.5, "Ink", true, 38) + 2;
        var room = r.Bottom - 8 - y;
        if (c.Image is BitmapSource img)
        {
            var k = Math.Min((r.Width - 22) / img.PixelWidth, room / img.PixelHeight);
            dc.DrawImage(img, new(r.X + 13, y, img.PixelWidth * k, img.PixelHeight * k));
        }
        else if (c.Text.Length > 0 && room > 14) Write(c.Text, 12, "Ink", false, room);
    }
}
