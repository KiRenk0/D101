using System.Text.Json;
using System.Text.Json.Serialization;

namespace AiCoc.Core.Engine;

/// <summary>地图与棋子，各规则通用。</summary>
public static partial class Actions
{
    internal static readonly JsonSerializerOptions Loose = new(Json.Options) { NumberHandling = JsonNumberHandling.AllowReadingFromString, PropertyNameCaseInsensitive = true, RespectNullableAnnotations = true };

    /// <summary>不给模型看的动作：玩家走自己的棋子、界面编辑地图。</summary>
    private static readonly HashSet<string> MapActions = ["draw_map", "move_token", "map_area", "map_door", "reveal_map", "switch_map", "step_token", "edit_map", "look_map"];

    private static Task<string> RunMap(ActionContext ctx, string name, Args a) => name switch
    {
        "draw_map" => DrawMap(ctx, a),
        "move_token" => MoveToken(ctx, a),
        "step_token" => StepToken(ctx, a),
        "map_area" => Task.FromResult(MapArea(ctx, a)),
        "map_door" => MapDoor(ctx, a),
        "reveal_map" => RevealMap(ctx, a),
        "switch_map" => SwitchMap(ctx, a),
        "look_map" => ctx.LookMap is { } look ? look(a.Str("question")) : throw new CocException("现在不能看图"),
        _ => EditMap(ctx, a),
    };

    private static MapState Board(GameState s) => s.Board ?? throw new CocException("还没有展开地图，请先用 draw_map 画一张");

    /// <summary>坐标或棋子名字都可以。</summary>
    private static Cell Spot(MapState s, string text)
    {
        if (FindToken(s, text) is { } t) return t.At;
        var c = Cell.Parse(text);
        return c.X < s.Map.Width && c.Y < s.Map.Height ? c : throw new CocException($"{c} 超出了地图，右下角是 {new Cell(s.Map.Width - 1, s.Map.Height - 1)}");
    }

    private static MapToken? FindToken(MapState s, string text)
    {
        var n = text.Trim();
        if (s.Tokens.Find(t => t.Id == n || t.Name == n) is { } exact) return exact;
        var near = n.Length > 1 ? s.Tokens.Where(t => t.Name.Contains(n) || n.Contains(t.Name)).ToList() : [];
        return near.Count == 1 ? near[0] : null;
    }

    private static string TokenId(MapState s, string name)
    {
        var (id, n) = (name, 2);
        while (s.Tokens.Any(t => t.Id == id)) id = $"{name}#{n++}";
        return id;
    }

    /// <param name="flat">不挡路的东西，可以和别的棋子在同一格</param>
    private static bool Fits(MapState s, MapGrid g, Cell at, int size, string? self = null, bool flat = false) =>
        MapGrid.Footprint(at, size).All(c => g.Inside(c) && g.At(c) is not (BattleMap.Solid or BattleMap.Obstacle) && (flat || !s.Tokens.Any(t => t.Id != self && t.Prop is not { Block: PropBlock.None } && t.Cells.Contains(c))));

    /// <summary>离 near 大约 distance 格、能走到又没被占的格子。</summary>
    private static Cell? Free(MapState s, Cell near, int distance = 0)
    {
        var g = s.Grid();
        var all = g.Reach(near, 100_000).Append(near).Where(c => Fits(s, g, c, 1)).ToList();
        if (all.Count == 0) return null;
        return all.OrderBy(c => Math.Abs(MapGrid.Distance(near, c) - distance)).ThenBy(c => c.Y).ThenBy(c => c.X).First();
    }

    /// <summary>没有棋子的角色放在队友旁边；还没有队友时放在入口或第一个区域。</summary>
    private static MapState PlaceParty(MapState s, GameState game)
    {
        foreach (var seat in Investigators(game))
        {
            if (s.Token(seat.Id) is not null || game.Status[seat.Id].Life == LifeState.Dead) continue;
            var m = s.Map;
            Cell? anchor = s.Tokens.Find(t => t.SeatId is not null)?.At ?? (m.Labels.Find(l => l.Text.Contains("入口")) is { } l ? new Cell(l.X, l.Y) : default(Cell?))
                ?? (m.Areas.Count > 0 ? BattleMap.Box(m.Areas[0]).A : default(Cell?));
            var g = new MapGrid(m);
            anchor ??= Enumerable.Range(0, m.Width * m.Height).Select(i => new Cell(i % m.Width, i / m.Width)).Cast<Cell?>().FirstOrDefault(c => Fits(s, g, c!.Value, 1));
            if (anchor is null || Free(s, anchor.Value) is not { } at) continue;
            s = s with { Tokens = [.. s.Tokens, new() { Id = seat.Id, Name = seat.DisplayName, SeatId = seat.Id, X = at.X, Y = at.Y }] };
        }
        return s;
    }

    /// <summary>开战时为还没有棋子的角色和敌人安排位置。没有展开地图时返回空。</summary>
    private static (MapEvent Event, string Text)? PlaceFighters(GameState game, Combat combat)
    {
        // 分头行动时不动全队共用的地图
        if (game.Split is not null || game.Board is not { } old) return null;
        var s = PlaceParty(old, game);
        var placed = new List<string>();
        foreach (var x in combat.Order.Where(x => x.SeatId is null))
        {
            if (FindToken(s, x.Name) is not null || s.Tokens.Find(t => t.SeatId is not null) is not { } lead || Free(s, lead.At, 6) is not { } at) continue;
            s = s with { Tokens = [.. s.Tokens, new() { Id = TokenId(s, x.Name), Name = x.Name, X = at.X, Y = at.Y }] };
            placed.Add($"{x.Name} {at}");
        }
        if (s == old) return null;
        return (s.Look().Since(old), placed.Count > 0 ? $"。棋子暂放在：{string.Join('、', placed)}，位置不对请用 move_token 调整" : "");
    }

    /// <summary>攻击结果后面附上距离和遮挡，命中与否仍按规则判定。</summary>
    private static string MapHint(GameState game, string who, string target)
    {
        if (game.Board is not { } s || FindToken(s, who) is not { } a || FindToken(s, target) is not { } b || a == b) return "";
        return $"\n地图：{a.Name}与{b.Name}相距 {MapRules.Length(s.Map, MapGrid.Distance(a.At, b.At, a.Side, b.Side))}{(MapRules.Sees(s.Grid(), a, b) ? "" : "，视线被挡住，请判断是否合理")}";
    }

    private static async Task<string> DrawMap(ActionContext ctx, Args a)
    {
        MapPlan plan;
        try
        {
            plan = a.Raw.Deserialize<MapPlan>(Loose)!;
        }
        catch (Exception e) when (e is JsonException or NotSupportedException)
        {
            throw new CocException("地图的写法不正确：房间写作 {\"name\":\"前厅\",\"from\":\"A1\",\"to\":\"D4\"}，门写作 {\"at\":\"D2\",\"side\":\"e\"}");
        }
        var (size, unit) = MapRules.Scale(ctx.System);
        var map = MapRules.Checked(plan.Build() with
        {
            Id = NewId(), Title = plan.Title.Trim(), CellSize = a.Number("cell_size", null) ?? size, Unit = a.Str("unit", unit),
            Fog = a.Choice("fog", "sight", "sight", "manual", "off") switch { "manual" => FogMode.Manual, "off" => FogMode.Off, _ => FogMode.Sight },
        });
        var placed = a.Objects("tokens").Select(t => (Name: t.Str("name").Trim(), At: t.Str("at"), Hidden: t.Bool("hidden"), Size: t.Int("size", 1, 4, 1))).ToList();
        var text = "";
        await ctx.Update(game =>
        {
            var s = new MapState { Map = map, Explored = map.Fog == FogMode.Off ? "" : CellSet.Encode(map.Width, map.Height, _ => false) };
            var g = new MapGrid(map);
            foreach (var t in placed)
            {
                var at = Spot(s, t.At);
                if (!Fits(s, g, at, t.Size)) throw new CocException($"{t.Name}不能放在 {at}：那里有墙、障碍或别的棋子");
                var seat = Investigators(game).FirstOrDefault(x => x.DisplayName == t.Name || x.Id == t.Name);
                s = s with { Tokens = [.. s.Tokens, new() { Id = seat?.Id ?? TokenId(s, t.Name), Name = seat?.DisplayName ?? t.Name, SeatId = seat?.Id, X = at.X, Y = at.Y, Size = t.Size > 1 ? t.Size : null, Hidden = seat is null && t.Hidden }] };
            }
            s = PlaceParty(s, game).Look();
            text = MapRules.Describe(s, true);
            return [s.Since(null, $"展开地图《{map.Title}》") with { Active = true }];
        });
        return $"地图已画好。\n{text}";
    }

    /// <summary>沿路走过去，返回新的棋子和路线；走不到时抛出。界面拖动时也用它预览。</summary>
    public static (MapToken Token, MapPath Path) PlanMove(GameState game, MapState s, MapToken t, Cell to, bool player)
    {
        // 玩家只能按自己知道的情况走，隐藏的敌人不会因此露馅
        var seen = player ? s.Public() : s;
        var foes = (game.Combat?.Order ?? []).Where(x => x.SeatId is null && x.Hp is not 0).Select(x => x.Name).ToHashSet();
        // 挡路的物件已经算进网格，不挡路的可以直接走过去
        var others = seen.Tokens.Where(x => x.Id != t.Id && x.Prop is null).ToList();
        bool Foe(MapToken x) => t.SeatId is null ? x.SeatId is not null : foes.Contains(x.Name);
        var path = seen.Grid(t.Id).Path(t.At, to, t.Side, others.Where(Foe).SelectMany(x => x.Cells).ToHashSet(), others.Where(x => !Foe(x)).SelectMany(x => x.Cells).ToHashSet())
            ?? throw new CocException($"{t.Name}走不到 {to}：中间有墙、关着的门、障碍或别的棋子");
        var turn = MapRules.TurnOf(game.Combat);
        return (t with { X = to.X, Y = to.Y, Moved = turn is null ? 0 : (t.Turn == turn ? t.Moved : 0) + path.Cost, Turn = turn }, path);
    }

    private static MapState With(MapState s, MapToken t) => s with { Tokens = [.. s.Tokens.Select(x => x.Id == t.Id ? t : x)] };
    private static Character? CardOf(GameState game, MapToken t) => t.SeatId is { } id ? game.Seats.Find(x => x.Id == id)?.Character : null;

    /// <summary>KP 放置、移动、隐藏或移除棋子。</summary>
    private static async Task<string> MoveToken(ActionContext ctx, Args a)
    {
        var name = a.Str("token").Trim();
        if (name.Length is 0 or > 60) throw new CocException("棋子的名字应为 1–60 字");
        string to = a.Str("to", "").Trim(), text = "";
        bool force = a.Bool("force"), remove = a.Bool("remove");
        int? size = a.Has("size") ? a.Int("size", 1, 4) : null, sight = a.Has("sight") ? a.Int("sight", 0, 60) : null;
        await ctx.Update(game =>
        {
            var old = Board(game);
            var t = FindToken(old, name);
            if (remove)
            {
                if (t is null) throw new CocException($"地图上没有“{name}”");
                text = $"已移除{t.Name}的棋子";
                return [(old with { Tokens = [.. old.Tokens.Where(x => x.Id != t.Id)] }).Look().Since(old, detail: $"移除 {t.Name}")];
            }
            var s = old;
            MapPath? path = null;
            var from = t?.At;
            if (t is null)
            {
                if (to.Length == 0) throw new CocException($"地图上没有“{name}”，要放置请用 to 指明格子");
                var seat = Investigators(game).FirstOrDefault(x => x.DisplayName == name || x.Id == name);
                t = new() { Id = seat?.Id ?? TokenId(s, name), Name = seat?.DisplayName ?? name, SeatId = seat?.Id };
                s = s with { Tokens = [.. s.Tokens, t] };
            }
            t = t with { Size = (size ?? t.Side) is > 1 and var n ? n : null, Hidden = a.Has("hidden") ? t.SeatId is null && a.Bool("hidden") : t.Hidden, Sight = sight ?? t.Sight, Speed = a.Number("speed", t.Speed) };
            if (to.Length > 0)
            {
                var at = Spot(old, to);
                if (!Fits(s, new(s.Map), at, t.Side, t.Id)) throw new CocException($"{t.Name}不能放在 {at}：那里有墙、障碍或别的棋子");
                // 战斗中按规则走过去；平时或 force 时直接放下
                if (from is not null && at != from && game.Combat is not null && !force)
                {
                    var left = MapRules.Left(t, CardOf(game, t), s.Map, game.Combat);
                    (t, path) = PlanMove(game, s, t, at, false);
                    if (left < path.Cost) throw new CocException($"{t.Name}这一轮还能走 {left} 格，到 {at} 需要 {path.Cost} 格。换近一些的格子；疾跑或有特殊能力时加上 force");
                }
                else t = t with { X = at.X, Y = at.Y };
            }
            s = With(s, t).Look(path is null || t.SeatId is null ? null : t, path?.Cells);
            var cost = path is null ? "" : $"，走了 {MapRules.Length(s.Map, path.Cost)}";
            text = $"{t.Name}在 {t.At}{cost}{(t.Hidden ? "（隐藏，玩家看不到）" : "")}";
            return [s.Since(old, detail: from is null ? $"放置 {t.Name} {t.At}" : from == t.At ? $"调整 {t.Name}" : $"{t.Name} {from} → {t.At}{cost}")];
        });
        return text;
    }

    /// <summary>玩家移动自己的棋子。</summary>
    private static async Task<string> StepToken(ActionContext ctx, Args a)
    {
        var seat = FindSeat(ctx.State(), a.Str("character"));
        var (to, text) = (a.Str("to"), "");
        await ctx.Update(game =>
        {
            var old = Board(game);
            var t = old.Token(seat.Id) ?? throw new CocException("你的棋子不在这张地图上");
            if (game.Status[seat.Id].Life != LifeState.Ok) throw new CocException($"{seat.DisplayName}现在无法移动");
            if (game.Combat is { } c && c.Order[Math.Clamp(c.Turn, 0, c.Order.Count - 1)] is var now && now.SeatId != seat.Id) throw new CocException($"现在轮到 {now.Name}，还不能移动");
            var at = Cell.Parse(to);
            if (at == t.At) return [];
            if (at.X >= old.Map.Width || at.Y >= old.Map.Height || !old.IsExplored(at)) throw new CocException("那里还没有探索过");
            var left = MapRules.Left(t, CardOf(game, t), old.Map, game.Combat);
            var (moved, path) = PlanMove(game, old, t, at, true);
            // 黑暗里看不见的东西也挡得住人
            var bumped = old.Tokens.Where(x => x.Prop is { Block: not PropBlock.None }).SelectMany(x => x.Cells).ToHashSet();
            if (path.Cells.Any(c => MapGrid.Footprint(c, t.Side).Any(bumped.Contains))) throw new CocException("走不过去，中间有东西挡着");
            if (left < path.Cost) throw new CocException($"这一轮还能走 {left} 格，到 {at} 需要 {path.Cost} 格。想疾跑请告诉主持人");
            text = $"{seat.DisplayName}移动到 {at}";
            return [With(old, moved).Look(moved, path.Cells).Since(old, detail: $"{seat.DisplayName} {t.At} → {at}，走了 {MapRules.Length(old.Map, path.Cost)}")];
        });
        return text;
    }

    private static string MapArea(ActionContext ctx, Args a)
    {
        var s = Board(ctx.State());
        var length = a.Number("length", null) ?? throw new CocException("参数不正确：length 不能为空");
        var cells = s.Grid().Area(a.Str("shape", "circle"), Spot(s, a.Str("origin")), (int)Math.Floor(length / s.Map.CellSize + 1e-9), a.Has("toward") ? Spot(s, a.Str("toward")) : null).ToHashSet();
        var hit = s.Tokens.Where(t => t.Cells.Any(cells.Contains)).Select(t => t.Name + (t.Hidden ? "（隐藏）" : "")).ToList();
        return $"范围共 {cells.Count} 格，其中有：{(hit.Count > 0 ? string.Join('、', hit) : "没有棋子")}";
    }

    private static async Task<string> MapDoor(ActionContext ctx, Args a)
    {
        var (at, side, text) = (a.Str("at"), a.Choice("side", "", "n", "e", "s", "w"), "");
        await ctx.Update(game =>
        {
            var old = Board(game);
            var c = Spot(old, at);
            var (x, y, edge) = MapPlan.Edge(c, side);
            var door = old.Map.Edges.Find(e => e.X == x && e.Y == y && e.Side == edge && e.Kind == EdgeKind.Door) ?? throw new CocException($"{c} 的 {side} 边没有门");
            var next = door with { Open = a.Bool("open", door.Open), Secret = !(a.Bool("reveal") || a.Bool("open")) && door.Secret };
            text = $"{c} 的门{(next.Open ? "开着" : "关着")}{(next.Secret ? "，玩家还没发现" : "")}";
            return next == door ? [] : [(old with { Map = old.Map with { Edges = [.. old.Map.Edges.Select(e => e == door ? next : e)] } }).Look().Since(old, detail: text)];
        });
        return text;
    }

    private static async Task<string> RevealMap(ActionContext ctx, Args a)
    {
        var hide = a.Bool("hide");
        await ctx.Update(game =>
        {
            var old = Board(game);
            if (old.Map.Fog == FogMode.Off) throw new CocException("这张地图没有迷雾");
            var (p, q) = (Spot(old, a.Str("from")), Spot(old, a.Str("to", a.Str("from"))));
            bool In(Cell c) => c.X >= Math.Min(p.X, q.X) && c.X <= Math.Max(p.X, q.X) && c.Y >= Math.Min(p.Y, q.Y) && c.Y <= Math.Max(p.Y, q.Y);
            var next = (old with { Explored = CellSet.Encode(old.Map.Width, old.Map.Height, c => In(c) ? !hide : old.IsExplored(c)) }).Look();
            return next.Explored == old.Explored && next.Visible == old.Visible ? [] : [next.Since(old, detail: $"{(hide ? "遮住" : "揭开")} {p}–{q}")];
        });
        return hide ? "已遮住" : "已揭开，玩家可以看到这片区域";
    }

    private static async Task<string> SwitchMap(ActionContext ctx, Args a)
    {
        var (title, text) = (a.Str("title", "").Trim(), "");
        await ctx.Update(game =>
        {
            if (title.Length == 0)
            {
                text = "已收起地图";
                return game.ActiveMap.Length == 0 ? [] : [new MapEvent("") { Note = "收起地图" }];
            }
            var old = game.Maps.Values.LastOrDefault(m => m.Map.Id == title || m.Map.Title == title)
                ?? throw new CocException($"没有叫“{title}”的地图。已有：{(game.Maps.Count > 0 ? string.Join('、', game.Maps.Values.Select(m => m.Map.Title)) : "无")}");
            text = $"已切换到地图《{old.Map.Title}》";
            return [PlaceParty(old, game).Look().Since(old, $"展开地图《{old.Map.Title}》") with { Active = true }];
        });
        return text;
    }

    /// <summary>界面保存编辑后的地图或导入的底图。棋子站不下时留在原处。</summary>
    private static async Task<string> EditMap(ActionContext ctx, Args a)
    {
        BattleMap map;
        Dictionary<string, string>? tiles;
        try
        {
            map = MapRules.Checked(a.Raw["map"]!.Deserialize<BattleMap>(Json.Options)!);
            tiles = a.Raw["tiles"]?.Deserialize<Dictionary<string, string>>(Json.Options);
        }
        catch (Exception e) when (e is JsonException or NotSupportedException or NullReferenceException)
        {
            throw new CocException("地图数据不正确");
        }
        if (map.Id.Length == 0) map = map with { Id = NewId() };
        await ctx.Update(game =>
        {
            var old = game.Maps.GetValueOrDefault(map.Id);
            var blank = map.Fog == FogMode.Off ? "" : CellSet.Encode(map.Width, map.Height, _ => false);
            var resized = old is null || old.Map.Width != map.Width || old.Map.Height != map.Height;
            // 从“无迷雾”改成有迷雾时，已经看过的不再遮住
            var s = (old ?? new()) with { Map = map, Explored = resized ? blank : old!.Explored };
            if (s.Explored.Length == 0 && map.Fog != FogMode.Off) s = s with { Explored = CellSet.Encode(map.Width, map.Height, _ => true) };
            if (tiles is not null) s = s with { TileHead = a.Str("tile_head", ""), Tiles = tiles };
            if (resized) s = s with { Tokens = [.. s.Tokens.Where(t => t.X + t.Side <= map.Width && t.Y + t.Side <= map.Height)] };
            var show = old is null || game.ActiveMap != map.Id;
            if (show) s = PlaceParty(s, game);
            return [s.Look().Since(old, show ? $"展开地图《{map.Title}》" : null, "修改地图") with { Active = show }];
        });
        return "地图已保存";
    }
}
