using System.Text.Json.Nodes;
using System.Windows.Input;
using AiCoc.Core.Engine;

namespace AiCoc.App.Pages;

/// <summary>跑团页中间的地图。玩家和 KP 共用，能做什么按身份决定。</summary>
internal sealed class MapPane
{
    private readonly Table _t;
    private readonly HostTable? _host;
    private readonly MapCanvas _map = new() { MinHeight = 160 };
    private readonly Flow _tools = new() { Spacing = 6 }, _more = new() { Spacing = 6 };
    private readonly TextBlock _hint = Ui.Muted("", 12);
    private readonly Grid _empty = new();
    private string _mode = "move", _shape = "circle", _sig = "", _topSig = "";
    private int _length = 2;
    private bool _hide;
    private string? _drag;
    private Cell? _from, _last;

    public DockPanel View { get; }

    public MapPane(Table t)
    {
        (_t, _host) = (t, t as HostTable);
        _map.Name("地图");
        _map.Look = Look;
        _map.Grab = Grab;
        _map.Dragged += p => Move(MapCanvas.CellAt(p));
        _map.Released += p => Drop(MapCanvas.CellAt(p));
        _map.KeyDown += Key;
        var top = Ui.Col(6, _tools, _more);
        top.Margin = new(16, 8, 16, 6);
        _hint.Margin = new(16, 4, 16, 6);
        var body = new Grid();
        body.Children.Add(_map);
        body.Children.Add(_empty);
        View = new() { LastChildFill = true };
        DockPanel.SetDock(top, Dock.Top);
        DockPanel.SetDock(_hint, Dock.Bottom);
        View.Children.Add(top);
        View.Children.Add(_hint);
        View.Children.Add(body);
        t.Pointed += Pointed;
    }

    public void Closed() => _t.Pointed -= Pointed;
    private void Pointed(string name, string at) => _map.Dispatcher.BeginInvoke(() => _map.Ping(name, Cell.Parse(at)));

    private GameState State => _t.View.State;
    private MapState? Board => State.Board;
    private bool Mine(MapToken t) => _t.IsKp || (t.SeatId is { } id && _t.Mine.Contains(id));
    private MapToken? Selected => Board?.Tokens.Find(t => t.Id == _map.Selected);

    // ---------- 显示 ----------

    private TokenLook Look(MapToken t)
    {
        var s = State;
        var now = s.Combat is { } c ? c.Order[Math.Clamp(c.Turn, 0, c.Order.Count - 1)] : null;
        if (t.SeatId is { } id)
        {
            var card = s.Seats.Find(x => x.Id == id)?.Character;
            var st = s.Status.GetValueOrDefault(id);
            var left = card is null || Board is null || !_t.IsKp && !_t.Mine.Contains(id) || now?.SeatId != id ? null : MapRules.Left(t, card, Board.Map, s.Combat);
            return new("Accent", now?.SeatId == id, st is { Life: not LifeState.Ok }, card is null || st is null || card.Derived.HpMax <= 0 ? null : (double)st.Hp / card.Derived.HpMax,
                card?.Avatar is { } url ? Ui.DecodeDataUrl(url) : null, left is { } n ? $"还能走 {n} 格" : "");
        }
        if (t.Prop is not null) return new("Muted", false, false, null, null, MapRules.PropText(t));
        var foe = s.Combat?.Order.FirstOrDefault(x => x.SeatId is null && x.Name == t.Name);
        return new(foe is null ? "Muted" : "Danger", now is { SeatId: null } && now.Name == t.Name, foe?.Hp == 0 || foe?.Injury == "已倒下",
            _t.IsKp && foe is { Hp: { } hp, HpMax: > 0 and var max } ? (double)hp / max : null, null, foe?.Injury is { } i && i != "未受伤" ? i : "");
    }

    public void Update()
    {
        var b = Board;
        _map.ShowAll = _t.IsKp;
        _map.State = b;
        var combat = State.Combat;
        var combatSig = combat is null ? "" : $"{combat.Round}:{combat.Turn}:{string.Join(',', combat.Order.Select(o => $"{o.Name}:{o.Hp}:{o.Injury}"))}";
        var topSig = $"{b?.Map.Id}|{b?.Tokens.Count}|{string.Join(',', b?.Tokens.Select(t => $"{t.Id}:{t.X},{t.Y}:{t.Hidden}:{t.Moved}") ?? [])}|{combatSig}|{_map.Selected}|{_map.Highlight?.Color}:{_map.Highlight?.Cells.Count}|{_map.Route?.Text}|{_map.Box?.A}:{_map.Box?.B}|{_t.IsKp}";
        if (topSig != _topSig)
        {
            _topSig = topSig;
            _map.DrawTop();
        }
        var sig = $"{b?.Map.Id}|{b?.Map.Title}|{b?.Map.Fog}|{_t.IsKp}|{_t.Busy}|{_mode}|{_shape}|{_length}|{_hide}|{_map.Selected}|{Selected?.Hidden}|{b?.Map.Dark}|{State.Maps.Count}|{string.Join(',', b?.Tokens.Select(t => t.Name) ?? [])}|{_t.IsSpectator}";
        if (sig == _sig) return;
        _sig = sig;
        _empty.Children.Clear();
        _map.Visibility = b is null ? Visibility.Collapsed : Visibility.Visible;
        if (b is null)
        {
            var empty = Ui.Empty(_host is null ? "房主还没有展开地图。" : "还没有地图。可以导入图片或新建一张；AI 主持时，战斗和潜入场面它也会自己画。");
            empty.VerticalAlignment = VerticalAlignment.Center;
            empty.Margin = new(24);
            _empty.Children.Add(empty);
        }
        Tools(b);
        Hint(null);
    }

    private void Tools(MapState? b)
    {
        _tools.Children.Clear();
        _more.Children.Clear();
        void Add(UIElement e) => _tools.Children.Add(e);
        if (b is not null)
        {
            Option[] modes = [new("move", "移动"), new("measure", "测距"), new("area", "范围"), new("point", "指一下"), .. _t.IsKp && b.Map.Fog != FogMode.Off ? [new Option("fog", "迷雾")] : Array.Empty<Option>()];
            if (_t.IsSpectator) modes = [new("measure", "测距")];
            if (modes.All(m => m.Value != _mode)) _mode = modes[0].Value;
            Add(Ui.Segments(modes, _mode, m =>
            {
                _mode = m;
                Clear();
                Update();
            }));
            Add(Ui.IconBtn(Icon.ZoomIn24, "放大", () => Zoom(1.3)));
            Add(Ui.IconBtn(Icon.ZoomOut24, "缩小", () => Zoom(1 / 1.3)));
            Add(Ui.IconBtn(Icon.ZoomFit24, "显示整张地图", () =>
            {
                _map.Fit();
                return Task.CompletedTask;
            }));
        }
        if (_host is { } h)
        {
            if (h.Session.State.Maps.Count > (b is null ? 0 : 1) || b is not null)
                Add(Ui.Select([new("", b is null ? "选择地图" : "收起地图"), .. h.Session.State.Maps.Values.Select(m => new Option(m.Map.Id, m.Map.Title))], b?.Map.Id ?? "", id => _ = Ui.Attempt(() => h.Session.Act("switch_map", new() { ["title"] = id }))).Name("当前地图"));
            Task New()
            {
                Shell.Current.Open(new MapEditorPage(h, null));
                return Task.CompletedTask;
            }
            Add((b is null ? Ui.Btn("新建地图", New, icon: Icon.Add24) : Ui.IconBtn(Icon.Add24, "新建地图", New)).Enabled(!_t.Busy));
            if (b is not null) Add(Ui.IconBtn(Icon.Edit24, "编辑地图", async () =>
            {
                if (!_t.IsKp && !await Shell.Current.Confirm("可能包含剧透", "编辑时会看到整张地图，包括没探索的区域、暗门和隐藏的敌人。确定要打开吗？", "仍要打开")) return;
                Shell.Current.Open(new MapEditorPage(h, h.Session.State.Board));
            }).Enabled(!_t.Busy));
        }
        if (b is null) return;

        if (_mode == "area")
        {
            _more.With(Ui.Segments([new("circle", "圆形"), new("square", "方形"), new("cone", "锥形"), new("line", "直线")], _shape, v =>
            {
                _shape = v;
                Clear();
                Update();
            }), Ui.Muted($"{(_shape is "circle" or "square" ? "半径" : "长度")}（格）"), Ui.Number(_length, v => _length = v, 0, 60, "范围格数"));
        }
        if (_mode == "fog")
            _more.With(Ui.Segments([new("0", "揭开"), new("1", "遮住")], _hide ? "1" : "0", v => _hide = v == "1"), Ui.Muted("在地图上拖出一块区域", 12));
        if (_mode != "move") return;
        // 除了拖动，也可以选棋子再填坐标；读屏和键盘用这一行
        var mine = b.Tokens.Where(Mine).ToList();
        if (mine.Count > 0)
        {
            if (Selected is null || !Mine(Selected)) _map.Selected = mine[0].Id;
            var to = Ui.Input("", _ => { }, "格子，如 C5", 4).Name("目标格子");
            to.Width = 110;
            _more.With(Ui.Select(mine.Select(t => new Option(t.Id, $"{t.Name} {t.At}")), _map.Selected ?? "", id =>
            {
                _map.Selected = id;
                Update();
            }).Name("选择棋子"), to, Ui.Btn("移动棋子", () => Go(_map.Selected!, Cell.Parse(to.Text))));
        }
        if (!_t.IsKp || _host is not { } host) return;
        _more.With(Ui.Btn("放置棋子", () => Place(host), icon: Icon.Add24), Ui.Btn("放置物件", () => PlayDialogs.EditProp(host, null, onMap: true), icon: Icon.Box24),
            Ui.Btn(b.Map.Dark ? "恢复明亮" : "全图变暗", () => host.Session.Act("set_light", new() { ["dark"] = !b.Map.Dark }), icon: b.Map.Dark ? Icon.WeatherSunny24 : Icon.WeatherMoon24));
        if (Selected is not { } sel) return;
        if (sel.Prop is not null) _more.With(Ui.Btn("修改物件", () => PlayDialogs.EditProp(host, sel, onMap: true)));
        if (sel.SeatId is null) _more.With(Ui.Btn(sel.Hidden ? "现身" : "隐藏", () => Token(host, sel.Id, "hidden", !sel.Hidden)));
        _more.With(Ui.Btn("移除棋子", () => Token(host, sel.Id, "remove", true)));
    }

    private Task Zoom(double by)
    {
        _map.Zoom(by);
        return Task.CompletedTask;
    }

    private static Task Token(HostTable h, string id, string key, bool on) => h.Session.Act("move_token", new() { ["token"] = id, [key] = on });

    private static async Task Place(HostTable h)
    {
        string name = "", at = "";
        var size = 1;
        var hidden = false;
        var foes = h.Session.State.Combat?.Order.Where(x => x.SeatId is null).Select(x => x.Name).Distinct().ToList() ?? [];
        await Shell.Current.Dialog("放置棋子", Ui.Col(12,
            Ui.Field("名字", Ui.Input("", v => name = v, foes.Count > 0 ? $"战斗中的敌人：{string.Join('、', foes)}" : "例如：食尸鬼", 60), "与战斗序列里的名字相同时，会显示伤势和轮次"),
            Ui.Fields(Ui.Field("格子", Ui.Input("", v => at = v, "例如 C5", 4)), Ui.Field("占几格宽", Ui.Number(1, v => size = v, 1, 4, "占几格宽"))),
            Ui.Check("先隐藏，玩家看不到", hidden, v => hidden = v)), "放置",
            async () => await h.Session.Act("move_token", new() { ["token"] = name, ["to"] = at, ["size"] = size, ["hidden"] = hidden }), 440, "取消");
    }

    private void Hint(string? text) => _hint.Text = text ?? _mode switch
    {
        _ when Board is null => "",
        "move" => _t.IsKp ? "拖动棋子移动，方向键走一格；拖空白处平移，滚轮缩放" : "拖动自己的棋子移动，方向键走一格；拖空白处平移，滚轮缩放",
        "measure" => "从一格拖到另一格，查看距离和视线",
        "area" => _shape is "circle" or "square" ? "点一下中心，查看范围里有谁" : "从起点拖向目标，查看范围里有谁",
        "point" => "点一个格子，所有人都会看到几秒",
        _ => "",
    };

    private void Clear()
    {
        (_map.Route, _map.Highlight, _map.Box, _drag, _from, _last) = (null, null, null, null, null, null);
        _map.DrawTop();
    }

    // ---------- 操作 ----------

    private bool Grab(Point p)
    {
        if (Board is not { } b) return false;
        var c = MapCanvas.CellAt(p);
        if (c.X < 0 || c.Y < 0 || c.X >= b.Map.Width || c.Y >= b.Map.Height) return false;
        (_from, _last) = (c, null);
        if (_mode == "point")
        {
            _ = Ui.Attempt(() =>
            {
                _t.Point(c.ToString());
                return Task.CompletedTask;
            });
            return true;
        }
        if (_mode != "move")
        {
            Move(c);
            return true;
        }
        if (b.Tokens.FindLast(t => t.Cells.Contains(c)) is not { } token) return false;
        _map.Selected = token.Id;
        _drag = Mine(token) && !_t.IsSpectator ? token.Id : null;
        Update();
        return _drag is not null;
    }

    private void Move(Cell c)
    {
        if (Board is not { } b || _from is not { } from || c == _last) return;
        _last = c;
        if (c.X < 0 || c.Y < 0 || c.X >= b.Map.Width || c.Y >= b.Map.Height) return;
        switch (_mode)
        {
            case "move" when _drag is { } id && b.Token(id) is { } t:
                if (c == t.At) _map.Route = null;
                else
                    try
                    {
                        var (_, path) = Core.Engine.Actions.PlanMove(State, b, t, c, !_t.IsKp);
                        var left = MapRules.Left(t, State.Seats.Find(x => x.Id == t.SeatId)?.Character, b.Map, State.Combat);
                        _map.Route = (t.At, path.Cells, $"{MapRules.Length(b.Map, path.Cost)}{(left is { } n ? $"，剩 {Math.Max(0, n - path.Cost)} 格" : "")}", left is null || path.Cost <= left);
                    }
                    catch (CocException)
                    {
                        _map.Route = (t.At, [c], _t.IsKp ? "走不到，松手直接放下" : "走不到", _t.IsKp);
                    }
                break;
            case "measure":
                var sees = b.Grid().Sees(from, c);
                _map.Route = (from, [c], MapRules.Length(b.Map, MapGrid.Distance(from, c)) + (sees ? "" : "，视线被挡"), sees);
                break;
            case "area":
                try
                {
                    var cells = b.Grid().Area(_shape, _shape is "circle" or "square" ? c : from, _length, c).ToHashSet();
                    _map.Highlight = (cells, "Danger");
                    var hit = b.Tokens.Where(t => t.Cells.Any(cells.Contains)).Select(t => t.Name).ToList();
                    Hint($"范围共 {cells.Count} 格：{(hit.Count > 0 ? string.Join('、', hit) : "没有棋子")}");
                }
                catch (CocException)
                {
                    _map.Highlight = null;
                }
                break;
            case "fog": _map.Box = (from, c); break;
        }
        _map.DrawTop();
    }

    private void Drop(Cell c)
    {
        var (from, id, last) = (_from, _drag, _last);
        if (_mode == "fog" && from is { } a && last is { } z && _host is { } h)
            _ = Ui.Attempt(() => h.Session.Act("reveal_map", new() { ["from"] = a.ToString(), ["to"] = z.ToString(), ["hide"] = _hide }));
        // 测距和范围的结果留在图上，下次操作时再清掉
        if (_mode is "measure" or "area") return;
        Clear();
        if (_mode == "move" && id is not null && Board?.Token(id) is { } t && last is not null && t.At != c) _ = Ui.Attempt(() => Go(id, c));
    }

    private Task Go(string id, Cell to)
    {
        if (!_t.IsKp || _host is not { } h) return _t.StepToken(id, to.ToString());
        // KP 拖到走不到的地方时直接放下；只是移动力不够则提示
        var force = false;
        if (Board is { } b && b.Token(id) is { } t && State.Combat is not null)
            try
            {
                Core.Engine.Actions.PlanMove(State, b, t, to, false);
            }
            catch (CocException)
            {
                force = true;
            }
        return h.Session.Act("move_token", new() { ["token"] = id, ["to"] = to.ToString(), ["force"] = force || Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) });
    }

    private void Key(object _, KeyEventArgs e)
    {
        var (dx, dy) = e.Key switch { System.Windows.Input.Key.Left => (-1, 0), System.Windows.Input.Key.Right => (1, 0), System.Windows.Input.Key.Up => (0, -1), System.Windows.Input.Key.Down => (0, 1), _ => (0, 0) };
        if ((dx, dy) == (0, 0) || _mode != "move" || Selected is not { } t || !Mine(t)) return;
        e.Handled = true;
        var to = new Cell(t.X + dx, t.Y + dy);
        if (Board is { } b && to.X >= 0 && to.Y >= 0 && to.X < b.Map.Width && to.Y < b.Map.Height) _ = Ui.Attempt(() => Go(t.Id, to));
    }
}
