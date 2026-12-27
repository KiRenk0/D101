using System.Text.Json.Nodes;
using AiCoc.Core.Engine;

namespace AiCoc.App.Pages;

/// <summary>新建、导入和编辑地图。保存之前不影响正在玩的地图。</summary>
internal sealed class MapEditorPage : PageView
{
    private readonly HostTable _t;
    private readonly MapState? _old;
    private readonly MapCanvas _canvas = new() { ShowAll = true };
    private readonly Stack<BattleMap> _undo = [];
    private readonly Flow _bar = new() { Spacing = 6 };
    private readonly VStack _side = new() { Spacing = 12, Margin = new(16) };
    private readonly VStack _notes = new() { Spacing = 4 };
    private readonly TextBlock _hint = Ui.Muted("", 12);
    private readonly CancellationTokenSource _cts = new();
    private BattleMap _map;
    private byte[]? _image;
    private string _head = "";
    private Dictionary<string, string> _tiles = [];
    private bool _dirty, _picture, _saved;
    private string _tool = "wall";
    private (Cell Cell, string Side)? _edge;
    private Cell? _from;

    public override string Title => _old is null ? "新建地图" : $"编辑地图：{_map.Title}";
    public override bool Full => true;
    public override IEnumerable<UIElement> Actions => [Ui.Btn("保存并展开", Save, Look.Primary, Icon.Save24, "保存中…")];
    public override async Task<bool> CanLeave() => _saved || !_dirty || await Shell.Confirm("放弃对地图的修改？", ok: "放弃", danger: true);
    public override void Closed() => _cts.Cancel();
    public override void Refresh() { }

    public MapEditorPage(HostTable t, MapState? old)
    {
        (_t, _old) = (t, old);
        var (size, unit) = MapRules.Scale(t.System);
        _map = old?.Map ?? Blank(20, 15) with { Title = t.View.State.Scene?.Title is { Length: > 0 } s ? s : "新地图", CellSize = size, Unit = unit, Fog = FogMode.Sight };
        if (old is not null) (_head, _tiles) = (old.TileHead, old.Tiles);
        _canvas.Name("地图画布");
        _canvas.Grab = Grab;
        _canvas.Dragged += p => Drag(p);
        _canvas.Released += _ => Finish();
        BuildSide();
        ShowBar();
        Show();
        _bar.Margin = new(12, 8, 12, 6);
        _hint.Margin = new(12, 4, 12, 8);
        var left = new DockPanel();
        DockPanel.SetDock(_bar, Dock.Top);
        DockPanel.SetDock(_hint, Dock.Bottom);
        left.Children.Add(_bar);
        left.Children.Add(_hint);
        left.Children.Add(_canvas);
        var g = new Grid();
        g.ColumnDefinitions.Add(new());
        g.ColumnDefinitions.Add(new() { Width = new(320) });
        g.Children.Add(left);
        var side = new Border { Child = Ui.Scroll(_side), BorderThickness = new(1, 0, 0, 0) }.Res(Border.BackgroundProperty, "Panel").Res(Border.BorderBrushProperty, "Line");
        Grid.SetColumn(side, 1);
        g.Children.Add(side);
        Content = g;
    }

    private static BattleMap Blank(int w, int h) => new() { Width = w, Height = h, Rows = [.. Enumerable.Repeat(new string(BattleMap.Floor, w), h)] };

    private void Show() => _canvas.State = new() { Map = _map, Tokens = _old?.Tokens ?? [], TileHead = _head, Tiles = _tiles };

    private void Change(BattleMap next)
    {
        if (next == _map) return;
        _undo.Push(_map);
        _map = next;
        _dirty = true;
        Show();
        ShowBar();
    }

    // ---------- 右侧设置 ----------

    private void BuildSide()
    {
        _side.Children.Clear();
        int w = _map.Width, h = _map.Height;
        var size = Ui.Number(w, v => w = v, 3, BattleMap.MaxSide, "列数");
        var rows = Ui.Number(h, v => h = v, 3, BattleMap.MaxSide, "行数");
        _side.With(
            Ui.Field("名称（玩家可见）", Ui.Input(_map.Title, v => (_map, _dirty) = (_map with { Title = v }, true), max: 60).Name("地图名称")),
            Ui.Panel("底图", null,
                Ui.Muted("导入图片后先核对列数和行数，让网格与图对齐，再让 AI 整理或手动画墙。", 12),
                Ui.Row(Ui.Btn("选择图片", Pick, icon: Icon.Image24), _tiles.Count > 0 ? Ui.Btn("去掉底图", () =>
                {
                    (_image, _head, _tiles, _picture, _dirty) = (null, "", [], true, true);
                    BuildSide();
                    Show();
                }) : null),
                _image is null ? null : Ui.Btn("让 AI 读图", Read, Look.Primary, Icon.Sparkle24, "正在看图…")),
            Ui.Panel("网格", null,
                Ui.Row(Ui.Field("列数", size), Ui.Field("行数", rows)),
                Ui.Btn("应用大小", () => Resize(w, h)),
                Ui.Row(Ui.Field("每格距离", Ui.Input(Backpack.Number(_map.CellSize), v =>
                {
                    if (double.TryParse(v, System.Globalization.CultureInfo.InvariantCulture, out var n) && n is > 0 and <= 1000) (_map, _dirty) = (_map with { CellSize = n }, true);
                }, max: 6).Name("每格距离")), Ui.Field("单位", Ui.Input(_map.Unit, v => (_map, _dirty) = (_map with { Unit = v }, true), max: 6)))),
            Ui.Field("迷雾", Ui.Select([new("Sight", "按角色视线自动探索"), new("Manual", "由主持人揭开"), new("Off", "全部可见")], _map.Fog.ToString(), v => (_map, _dirty) = (_map with { Fog = Enum.Parse<FogMode>(v) }, true))),
            _notes);
    }

    private void Resize(int w, int h)
    {
        if (w == _map.Width && h == _map.Height) return;
        // 保留左上角重叠的部分
        Change(_map with
        {
            Width = w, Height = h,
            Rows = [.. Enumerable.Range(0, h).Select(y => (y < _map.Height ? _map.Rows[y] : "").PadRight(w, BattleMap.Floor)[..w])],
            Edges = [.. _map.Edges.Where(e => e.X <= w && e.Y <= h)], Labels = [.. _map.Labels.Where(l => l.X < w && l.Y < h)],
            Areas = [.. _map.Areas.Where(a => BattleMap.Box(a).B is var b && b.X < w && b.Y < h)],
        });
        if (_image is not null) Cut();
        else (_head, _tiles, _picture) = ("", [], true);
        BuildSide();
        Show();
    }

    private void Cut() => ((_head, _tiles), _picture) = (MapImages.Cut(_image!, _map.Width, _map.Height), true);

    private void Pick()
    {
        if (Ui.PickFiles("选择地图图片", [".png", ".jpg", ".jpeg", ".webp", ".bmp"]) is not [var f]) return;
        Import(File.ReadAllBytes(f), Path.GetFileNameWithoutExtension(f));
    }

    /// <summary>换上底图，行数按图片比例推算。</summary>
    internal void Import(byte[] data, string name)
    {
        var (w, h) = MapImages.SizeOf(data);
        var columns = w >= h ? Math.Max(_map.Width, 20) : Math.Clamp(20 * w / h, 3, BattleMap.MaxSide);
        _image = data;
        _undo.Push(_map);
        _map = Blank(columns, Math.Clamp((int)Math.Round((double)columns * h / w), 3, BattleMap.MaxSide)) with { Id = _map.Id, Title = _old is null ? name[..Math.Min(60, name.Length)] : _map.Title, CellSize = _map.CellSize, Unit = _map.Unit, Fog = _map.Fog };
        _dirty = true;
        Cut();
        BuildSide();
        Show();
        ShowBar();
    }

    private async Task Read()
    {
        var picture = MapImages.WithGrid(_image!, _map.Width, _map.Height);
        var (draft, notes) = await _t.ReadMap(picture, _map.Width, _map.Height, _cts.Token);
        Change(_map with { Rows = draft.Rows, Edges = draft.Edges, Labels = draft.Labels, Areas = draft.Areas });
        _notes.Children.Clear();
        _notes.With(Ui.Note(Ui.Col(4, [Ui.Text("AI 整理好了草稿，请对照底图核对再保存", 13, true), Ui.Muted("墙、门和障碍画错的地方可以直接改，也可以撤销。", 12), .. notes.Take(8).Select(n => Ui.Muted($"· 已跳过：{n}", 12))])));
    }

    // ---------- 画图 ----------

    private static readonly Option[] ToolList =
    [
        new("wall", "墙"), new("door", "门"), new("window", "窗"), new("erase", "擦掉墙"), new("solid", "实心"), new("obstacle", "障碍"), new("rough", "难走"), new("floor", "地面"), new("room", "房间"), new("label", "标注"),
    ];

    private void ShowBar()
    {
        _bar.Children.Clear();
        _bar.With(Ui.Segments(ToolList, _tool, v =>
        {
            _tool = v;
            ShowBar();
        }), Ui.Btn("撤销", () =>
        {
            var last = _undo.Pop();
            // 大小变过时底图也要重新切
            var resized = last.Width != _map.Width || last.Height != _map.Height;
            _map = last;
            if (resized && _image is not null) Cut();
            else if (resized && _old is not null && last.Width == _old.Map.Width && last.Height == _old.Map.Height) (_head, _tiles) = (_old.TileHead, _old.Tiles);
            BuildSide();
            Show();
            ShowBar();
        }, icon: Icon.ArrowUndo24).Enabled(_undo.Count > 0), Ui.IconBtn(Icon.ZoomFit24, "显示整张地图", () =>
        {
            _canvas.Fit();
            return Task.CompletedTask;
        }));
        _hint.Text = _tool switch
        {
            "wall" or "window" => "点格子的边，或沿着边拖动，连续画出来",
            "door" => "点格子的边开一扇门；再点一次变成暗门，第三次打开",
            "erase" => "点或拖过格子的边，擦掉墙和门",
            "room" => "拖出一个矩形，四周自动砌墙并命名",
            "label" => "点一个格子写标注，点已有的可以修改或删除",
            _ => "拖出一块区域，填上这种地形",
        };
    }

    private static bool Edges(string tool) => tool is "wall" or "door" or "window" or "erase";

    /// <summary>离这一点最近的格子边。</summary>
    private static (Cell Cell, string Side) Near(Point p)
    {
        var c = MapCanvas.CellAt(p);
        double x = p.X - c.X, y = p.Y - c.Y;
        return new[] { (D: y, C: c, S: "n"), (D: x, C: c, S: "w"), (D: 1 - y, C: new Cell(c.X, c.Y + 1), S: "n"), (D: 1 - x, C: new Cell(c.X + 1, c.Y), S: "w") }.MinBy(e => e.D) is var best ? (best.C, best.S) : default;
    }

    private bool Grab(Point p)
    {
        var c = MapCanvas.CellAt(p);
        if (c.X < 0 || c.Y < 0 || c.X >= _map.Width || c.Y >= _map.Height) return false;
        (_from, _edge) = (c, null);
        if (Edges(_tool)) Paint(p);
        else if (_tool == "label") _ = Ui.Attempt(() => Label(c));
        else
        {
            _canvas.Box = (c, c);
            _canvas.DrawTop();
        }
        return true;
    }

    private void Drag(Point p)
    {
        if (Edges(_tool))
        {
            if (_tool != "door") Paint(p);
            return;
        }
        if (_from is not { } from || _tool == "label") return;
        var c = MapCanvas.CellAt(p);
        _canvas.Box = (from, new(Math.Clamp(c.X, 0, _map.Width - 1), Math.Clamp(c.Y, 0, _map.Height - 1)));
        _canvas.DrawTop();
    }

    private void Finish()
    {
        var box = _canvas.Box;
        (_canvas.Box, _from, _edge) = (null, null, null);
        _canvas.DrawTop();
        if (box is not { } b) return;
        Cell p = new(Math.Min(b.A.X, b.B.X), Math.Min(b.A.Y, b.B.Y)), q = new(Math.Max(b.A.X, b.B.X), Math.Max(b.A.Y, b.B.Y));
        if (_tool == "room")
        {
            _ = Ui.Attempt(() => Room(p, q));
            return;
        }
        var mark = _tool switch { "solid" => BattleMap.Solid, "obstacle" => BattleMap.Obstacle, "rough" => BattleMap.Rough, _ => BattleMap.Floor };
        Change(_map with { Rows = Fill(p, q, mark) });
    }

    private List<string> Fill(Cell p, Cell q, char mark) =>
        [.. _map.Rows.Select((r, y) => y < p.Y || y > q.Y ? r : string.Concat(r.Select((c, x) => x >= p.X && x <= q.X ? mark : c)))];

    private void Paint(Point p)
    {
        var e = Near(p);
        if (e == _edge || e.Cell.X > _map.Width || e.Cell.Y > _map.Height) return;
        _edge = e;
        var old = _map.Edges.Find(x => x.X == e.Cell.X && x.Y == e.Cell.Y && x.Side == e.Side);
        MapEdge Make(EdgeKind k) => new(e.Cell.X, e.Cell.Y, e.Side, k);
        var next = _tool switch
        {
            "erase" => null,
            "window" => Make(EdgeKind.Window),
            "door" => old is not { Kind: EdgeKind.Door } ? Make(EdgeKind.Door) : old is { Secret: false, Open: false } ? Make(EdgeKind.Door) with { Secret = true } : old.Secret ? Make(EdgeKind.Door) with { Open = true } : Make(EdgeKind.Door),
            _ => Make(EdgeKind.Wall),
        };
        if (next == old) return;
        Change(_map with { Edges = [.. _map.Edges.Where(x => x != old), .. next is null ? Array.Empty<MapEdge>() : [next]] });
    }

    private async Task Room(Cell p, Cell q)
    {
        var name = "";
        await Shell.Dialog("画一个房间", Ui.Field("名称（可以不填）", Ui.Input("", v => name = v, "玩家全部探索后能看到", 60).Name("房间名称")), "画出来", () =>
        {
            var walls = new List<MapEdge>();
            for (var x = p.X; x <= q.X; x++) walls.AddRange([new(x, p.Y, "n", EdgeKind.Wall), new(x, q.Y + 1, "n", EdgeKind.Wall)]);
            for (var y = p.Y; y <= q.Y; y++) walls.AddRange([new(p.X, y, "w", EdgeKind.Wall), new(q.X + 1, y, "w", EdgeKind.Wall)]);
            // 与相邻房间共用的边上已有的门窗保留
            Change(_map with
            {
                Rows = Fill(p, q, BattleMap.Floor), Edges = [.. _map.Edges, .. walls.Where(w => !_map.Edges.Any(e => e.X == w.X && e.Y == w.Y && e.Side == w.Side))],
                Areas = name.Trim().Length > 0 ? [.. _map.Areas, new(name.Trim(), p.ToString(), q.ToString())] : _map.Areas,
            });
            return Task.CompletedTask;
        }, 400, "取消");
    }

    private async Task Label(Cell c)
    {
        var old = _map.Labels.Find(l => l.X == c.X && l.Y == c.Y);
        var text = old?.Text ?? "";
        var secret = old?.Secret ?? false;
        await Shell.Dialog($"{c} 的标注", Ui.Col(12, Ui.Field("文字", Ui.Input(text, v => text = v, "留空表示删除", 80).Name("标注文字")), Ui.Check("只有主持人能看到", secret, v => secret = v)), "确定", () =>
        {
            var rest = _map.Labels.Where(l => l != old);
            Change(_map with { Labels = text.Trim().Length > 0 ? [.. rest, new(c.X, c.Y, text.Trim()) { Secret = secret }] : [.. rest] });
            return Task.CompletedTask;
        }, 400, "取消");
    }

    private async Task Save()
    {
        var args = new JsonObject { ["map"] = JsonNode.Parse(Json.Write(_map with { Title = _map.Title.Trim() })) };
        if (_picture) (args["tiles"], args["tile_head"]) = (JsonNode.Parse(Json.Write(_tiles)), _head);
        await _t.Session.Act("edit_map", args);
        _saved = true;
        Shell.Toast("地图已展开");
        await Shell.Back();
    }
}
