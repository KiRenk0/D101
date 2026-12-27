using AiCoc.Core.Data;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

/// <summary>跑团页中间的线索墙，全队共用。每个人只看到自己该看到的卡。</summary>
internal sealed class WallPane
{
    private readonly Table _t;
    private readonly WallCanvas _wall = new() { MinHeight = 160 };
    private readonly Flow _tools = new() { Spacing = 6 }, _more = new() { Spacing = 6 };
    private readonly Grid _empty = new();
    private readonly Dictionary<string, ImageSource?> _images = [];
    private string _mode = "move", _sig = "";
    private Point _grab;

    public DockPanel View { get; }

    public WallPane(Table t)
    {
        _t = t;
        _wall.Name("线索墙");
        _wall.Grab = Grab;
        _wall.Dragged += Drag;
        _wall.Released += Drop;
        var top = Ui.Col(6, _tools, _more);
        top.Margin = new(16, 8, 16, 6);
        var body = new Grid();
        body.Children.Add(_wall);
        body.Children.Add(_empty);
        View = new() { LastChildFill = true };
        DockPanel.SetDock(top, Dock.Top);
        View.Children.Add(top);
        View.Children.Add(body);
    }

    private GameState State => _t.Shared ? _t.PublicView().State : _t.View.State;
    private string Me => _t.IsKp ? Seat.KpId : _t.Mine.FirstOrDefault() ?? "";
    /// <summary>几名玩家共用屏幕时，私人内容不直接显示</summary>
    private bool Shared => !_t.IsKp && _t.Mine.Count > 1;
    private WallPin? Pin(string? id) => State.Pins.Find(p => p.Pin!.Id == id)?.Pin;
    private string Label(WallPin p) => p.Title.Length > 0 ? p.Title : p.Text.Length > 14 ? p.Text[..14] + "…" : p.Text;
    private Task Act(WallMsg m) => _t.Wall(Me, m);

    /// <summary>私密的卡由能看到它的那个本机座位来操作。</summary>
    private Task Act(WallMsg m, Core.Visibility vis) => _t.Wall(_t.IsKp ? Seat.KpId : _t.Mine.FirstOrDefault(vis.CanSee) ?? Me, m);

    public void Update()
    {
        var s = State;
        if (Pin(_wall.Selected) is null) _wall.Selected = null;
        var sig = $"{s.LastSeq}|{_t.IsKp}|{_t.IsSpectator}|{_mode}|{_wall.Selected}|{string.Join(',', _t.Mine)}";
        if (sig == _sig) return;
        _sig = sig;
        _wall.Show([.. s.Pins.Select(Card)], [.. s.Links.Select(l => l.Link!)]);
        _empty.Children.Clear();
        if (s.Pins.Count == 0)
        {
            var empty = Ui.Empty("线索墙还是空的。把线索、人物和便签钉上来，连上线，写下你们的推理。");
            empty.VerticalAlignment = VerticalAlignment.Center;
            empty.Margin = new(24);
            _empty.Children.Add(empty);
        }
        Tools(s);
    }

    private WallCard Card(WallEvent e)
    {
        var (p, s) = (e.Pin!, State);
        var hide = Shared && !e.Vis.IsPublic;
        var mark = e.Vis.IsPublic ? "" : e.Vis.IsKp ? "仅 KP" : $"仅 {string.Join('、', e.Vis.Seats.Select(id => s.Seats.Find(x => x.Id == id)?.DisplayName ?? id))}";
        var text = p.Kind switch
        {
            PinKind.Clue => s.Clues.Find(c => c.ClueId == p.Ref)?.Text ?? "",
            PinKind.Handout => s.Handouts.Find(h => h.HandoutId == p.Ref)?.Caption ?? "",
            _ => p.Text,
        };
        ImageSource? image = null;
        if (!hide && p.Kind == PinKind.Handout && s.Handouts.Find(h => h.HandoutId == p.Ref) is { } hand && !_images.TryGetValue(p.Ref!, out image)) _images[p.Ref!] = image = Ui.DecodeDataUrl(hand.Image);
        return new(p.Id, p.Kind, hide ? "私人内容" : p.Title, hide ? "私人内容，请在对话中由本人查看" : text, p.X, p.Y, image, mark);
    }

    // ---------- 工具 ----------

    private void Tools(GameState s)
    {
        _tools.Children.Clear();
        _more.Children.Clear();
        void Add(UIElement e) => _tools.Children.Add(e);
        if (!_t.IsSpectator)
        {
            Add(Ui.Segments([new("move", "移动"), new("link", "连线")], _mode, m =>
            {
                _mode = m;
                Update();
            }));
            Add(Ui.Btn("写便签", () => Write(null), icon: Icon.Note24));
            var pinned = s.Pins.Select(p => p.Pin!.Ref).OfType<string>().ToHashSet();
            List<Option> sources =
            [
                new("", "钉上…"),
                // 共用屏幕时，私人的线索和手书不列出标题
                .. s.Clues.Where(c => !pinned.Contains(c.ClueId) && (!_t.Shared || c.Vis.IsPublic)).Select(c => new Option($"Clue:{c.ClueId}", $"线索 · {c.Title}")),
                .. s.Handouts.Where(h => !pinned.Contains(h.HandoutId) && (!_t.Shared || h.Vis.IsPublic)).Select(h => new Option($"Handout:{h.HandoutId}", $"手书 · {h.Title}")),
                .. WorldDirectory.Build(s, _t.WorldNotes).Where(w => !w.Custom && s.Pins.All(p => p.Pin!.Title != w.Name)).Take(60)
                    .Select(w => new Option($"{(w.Kind == "npc" ? "Person" : "Place")}:{w.Name}", $"{(w.Kind == "npc" ? "人物" : "地点")} · {w.Name}")),
            ];
            if (sources.Count > 1) Add(Ui.Select(sources, "", v => _ = Ui.Attempt(() => PinUp(v))).Name("钉上线索墙"));
        }
        Add(Ui.IconBtn(Icon.ZoomIn24, "放大", () => Zoom(1.3)));
        Add(Ui.IconBtn(Icon.ZoomOut24, "缩小", () => Zoom(1 / 1.3)));
        Add(Ui.IconBtn(Icon.ZoomFit24, "显示全部", () =>
        {
            _wall.Fit();
            return Task.CompletedTask;
        }));
        if (s.Pins.Count == 0 || _t.IsSpectator) return;
        // 除了在画布上点选，也可以从列表里选；读屏和键盘用这一行
        _more.With(Ui.Select([new("", "选择卡片"), .. s.Pins.Select(p => new Option(p.Pin!.Id, $"{WallCanvas.KindName(p.Pin.Kind)} · {Label(p.Pin)}"))], _wall.Selected ?? "", id =>
        {
            _wall.Selected = id.Length > 0 ? id : null;
            Update();
        }).Name("选择卡片"));
        if (s.Pins.Find(p => p.Pin!.Id == _wall.Selected) is not { } sel) return;
        var pin = sel.Pin!;
        if (pin.Kind is not (PinKind.Clue or PinKind.Handout)) _more.With(Ui.Btn("编辑", () => Write(sel)));
        _more.With(Ui.Btn("拿下来", () => Act(new("remove") { Id = pin.Id }, sel.Vis)));
        var linked = s.Links.Where(l => l.Link!.From == pin.Id || l.Link.To == pin.Id).ToList();
        var others = s.Pins.Where(p => p.Pin!.Id != pin.Id && linked.All(l => l.Link!.From != p.Pin.Id && l.Link.To != p.Pin.Id)).ToList();
        if (others.Count > 0)
            _more.With(Ui.Select([new("", "连到…"), .. others.Select(p => new Option(p.Pin!.Id, Label(p.Pin)))], "", id => _ = Ui.Attempt(() => Link(pin.Id, id))).Name("连到"));
        foreach (var l in linked)
        {
            var other = Pin(l.Link!.From == pin.Id ? l.Link.To : l.Link.From);
            _more.With(Ui.Btn($"与“{(other is null ? "" : Label(other))}”的连线", () => EditLink(l)));
        }
    }

    private Task Zoom(double by)
    {
        _wall.Zoom(by);
        return Task.CompletedTask;
    }

    /// <summary>从左上角起找一块没被占的位置。</summary>
    private (int X, int Y) Spot()
    {
        for (var i = 0; ; i++)
        {
            var (x, y) = (i % 6 * 220 + 20, i / 6 * 150 + 20);
            if (y > Desk.WallHeight - 150) return (20, 20);
            var r = new Rect(x, y, WallCanvas.CardWidth, WallCanvas.CardHeight);
            if (!State.Pins.Any(p => r.IntersectsWith(new(p.Pin!.X, p.Pin.Y, WallCanvas.CardWidth, WallCanvas.CardHeight)))) return (x, y);
        }
    }

    private Task PinUp(string source)
    {
        if (source.Length == 0) return Task.CompletedTask;
        var i = source.IndexOf(':');
        var (kind, value, (x, y)) = (Enum.Parse<PinKind>(source[..i]), source[(i + 1)..], Spot());
        var m = new WallMsg("pin") { Kind = kind, X = x, Y = y };
        if (kind is PinKind.Person or PinKind.Place) return Act(m with { Title = value });
        var vis = kind == PinKind.Clue ? State.Clues.Find(c => c.ClueId == value)?.Vis : State.Handouts.Find(h => h.HandoutId == value)?.Vis;
        return Act(m with { Ref = value }, vis ?? Core.Visibility.Public);
    }

    private async Task Write(WallEvent? old)
    {
        var (title, text, secret) = (old?.Pin!.Title ?? "", old?.Pin!.Text ?? "", false);
        await Shell.Current.Dialog(old is null ? "写便签" : "编辑", Ui.Col(12,
            Ui.Field("标题（可以不填）", Ui.Input(title, v => title = v, max: 80).Name("便签标题")),
            Ui.Field("内容", Ui.Input(text, v => text = v, "例如：管家说他整晚没出门，可鞋上有新泥", 500, true).Name("便签内容")),
            old is null ? Ui.Check(_t.IsKp ? "只有我能看到" : "只有我和 KP 能看到", false, v => secret = v) : null), old is null ? "钉上去" : "保存", () =>
        {
            if (old is not null) return Act(new("edit") { Id = old.Pin!.Id, Title = title, Text = text }, old.Vis);
            var (x, y) = Spot();
            return Act(new("pin") { Kind = PinKind.Note, Title = title, Text = text, X = x, Y = y, Secret = secret });
        }, 460, "取消");
    }

    private async Task Link(string from, string to)
    {
        if (to.Length == 0) return;
        var text = "";
        await Shell.Current.Dialog("连线", Ui.Field("你们的推理（可以不填）", Ui.Input("", v => text = v, "例如：笔迹相同", 200).Name("推理")), "连起来", () =>
        {
            // 一端是私密的，就由看得见两端的座位来连
            var vis = State.Pins.Where(p => p.Pin!.Id == from || p.Pin.Id == to).Select(p => p.Vis).ToList();
            var seat = _t.IsKp ? Seat.KpId : _t.Mine.FirstOrDefault(id => vis.All(v => v.CanSee(id))) ?? Me;
            return _t.Wall(seat, new("link") { From = from, To = to, Text = text });
        }, 420, "取消");
    }

    private async Task EditLink(WallEvent l)
    {
        var text = l.Link!.Text;
        Action close = () => { };
        await Shell.Current.Dialog("连线", Ui.Col(12, Ui.Field("你们的推理", Ui.Input(text, v => text = v, max: 200).Name("推理")), Ui.Row(Ui.Btn("去掉这条线", async () =>
        {
            await Act(new("remove") { Id = l.Link.Id }, l.Vis);
            close();
        }, Look.Danger))), "保存", () => Act(new("edit") { Id = l.Link.Id, Text = text }, l.Vis), 420, "取消", c => close = c);
    }

    // ---------- 拖动 ----------

    private bool Grab(Point p)
    {
        var c = _wall.At(p);
        _wall.Selected = c?.Id;
        Update();
        if (c is null || _t.IsSpectator) return false;
        _grab = new(p.X - c.X, p.Y - c.Y);
        if (_mode == "link") _wall.Linking = (c.Id, p);
        else _wall.Moving = (c.Id, new(c.X, c.Y));
        return true;
    }

    private void Drag(Point p)
    {
        if (_wall.Moving is { } m) _wall.Moving = (m.Id, new(Math.Clamp(p.X - _grab.X, 0, Desk.WallWidth), Math.Clamp(p.Y - _grab.Y, 0, Desk.WallHeight)));
        if (_wall.Linking is { } l) _wall.Linking = (l.From, p);
        _wall.DrawTop();
    }

    private void Drop(Point p)
    {
        var (moving, linking) = (_wall.Moving, _wall.Linking);
        (_wall.Moving, _wall.Linking) = (null, null);
        if (linking is { } l && _wall.At(p) is { } to && to.Id != l.From) _ = Ui.Attempt(() => Link(l.From, to.Id));
        else if (moving is { } m && State.Pins.Find(x => x.Pin!.Id == m.Id) is { } e && ((int)m.At.X, (int)m.At.Y) != (e.Pin!.X, e.Pin.Y))
            _ = Ui.Attempt(() => Act(new("move") { Id = m.Id, X = (int)m.At.X, Y = (int)m.At.Y }, e.Vis));
        _wall.DrawTop();
    }
}
