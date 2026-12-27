using System.Text.Json.Nodes;
using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>能动手的物件、光、声响和互相配合。各规则通用，没有地图时也能用。</summary>
public static partial class Actions
{
    private static readonly HashSet<string> SceneActions = ["prop", "set_light", "noise", "assist"];
    private static readonly ToolDef[] SceneTools = Json.Read<ToolDef[]>(GameData.Text("tool-scene.json"));

    private static Task<string> RunScene(ActionContext ctx, string name, Args a) => name switch
    {
        "prop" => DoProp(ctx, a), "set_light" => SetLight(ctx, a), "noise" => Noise(ctx, a), _ => Assist(ctx, a),
    };

    private static async Task<string> DoProp(ActionContext ctx, Args a)
    {
        var name = Limited(a, "name", 60);
        if (name.Length == 0) throw new CocException("请写明是什么东西");
        var (remove, hidden, text) = (a.Bool("remove"), a.Bool("hidden"), "");
        await ctx.Update(game =>
        {
            // 人物拿起或放下光源
            if (game.Split is null && game.Board is { } map && map.Tokens.Find(t => t.Prop is null && (t.Id == name || t.Name == name)) is { } person)
            {
                if (!a.Has("light")) throw new CocException($"“{name}”是人物，不是物件；只能用 light 说明拿着多亮的光源");
                var held = a.Int("light", 0, 60);
                text = held > 0 ? $"{person.Name}拿着光源，照亮 {held} 格" : $"{person.Name}没有光源了";
                return [With(map, person with { Light = held > 0 ? held : null }).Look().Since(map, detail: text)];
            }
            var token = game.Split is null && game.Board is { } b ? b.Tokens.Find(t => t.Prop is not null && (t.Id == name || t.Name == name)) : null;
            if (game.Split is null && game.Board is { } old && (token is not null || a.Has("at")))
            {
                if (remove)
                {
                    if (token is null) throw new CocException($"地图上没有“{name}”");
                    text = $"{token.Name}已经不在了";
                    return [(old with { Tokens = [.. old.Tokens.Where(t => t.Id != token.Id)] }).Look().Since(old, Seen(old, token) ? text : null, $"移除 {token.Name}")];
                }
                var s = old;
                var t = token ?? new MapToken { Id = TokenId(old, name), Name = name, Prop = new() };
                var block = a.Choice("blocks", t.Prop!.Block switch { PropBlock.Move => "move", PropBlock.Sight => "sight", _ => "none" }, "none", "move", "sight") switch { "move" => PropBlock.Move, "sight" => PropBlock.Sight, _ => PropBlock.None };
                var light = a.Has("light") ? a.Int("light", 0, 60) : t.Light ?? 0;
                t = t with { Prop = new(block, Limited(a, "state", 40, t.Prop.State)), Light = light > 0 ? light : null, Hidden = a.Has("hidden") ? hidden : t.Hidden };
                var at = a.Has("at") ? Spot(old, a.Str("at")) : t.At;
                if (!Fits(s, new(s.Map), at, t.Side, t.Id, block == PropBlock.None)) throw new CocException($"{name}不能放在 {at}：那里有墙、障碍或别的棋子");
                var from = token?.At;
                t = t with { X = at.X, Y = at.Y };
                s = (token is null ? s with { Tokens = [.. s.Tokens, t] } : With(s, t)).Look();
                text = $"{t.Name}在 {at}{PropText(t)}";
                // 玩家看得见时才写进公开的记录；刚藏起来的不能把新样子说出去
                return [s.Since(old, !t.Hidden && (Seen(s, t) || (token is not null && Seen(old, token))) ? $"{t.Name}{(t.Prop!.State.Length > 0 ? $"：{t.Prop.State}" : from is not null && from != at ? "被挪动了" : "")}" : null, from is null ? $"放置 {text}" : $"{text}{(from == at ? "" : $"（原在 {from}）")}")];
            }
            var place = game.SceneNow?.Title ?? "";
            var was = game.Props.Find(p => p.Prop.Id == name || (p.Prop.Name == name && p.Prop.Place == place));
            if (remove)
            {
                text = $"{(was ?? throw new CocException($"这里没有记过“{name}”")).Prop.Name}已经不在了";
                return [was with { Removed = true }];
            }
            if (was is null && game.Props.Count >= 100) throw new CocException("记下的物件太多了，先移除用不到的");
            var made = new SceneProp(was?.Prop.Id ?? NewId(), was?.Prop.Name ?? name, place, Limited(a, "state", 40, was?.Prop.State ?? ""));
            text = $"{made.Name}{(made.State.Length > 0 ? $"：{made.State}" : "")}";
            var vis = a.Has("hidden") ? hidden ? Visibility.Kp : Visibility.Public : was?.Vis ?? Visibility.Public;
            if (made == was?.Prop && vis.IsKp == was.Vis.IsKp) return [];
            // 由看得见改为藏起来：先让玩家那边的消失
            return was is { Vis.IsKp: false } && vis.IsKp ? [was with { Removed = true }, new PropEvent(made) { Vis = vis }] : [new PropEvent(made) { Vis = vis }];
        });
        return text;
    }

    private static bool Seen(MapState s, MapToken t) => !t.Hidden && t.Cells.Any(s.IsVisible);
    private static string PropText(MapToken t) => MapRules.PropText(t) is { Length: > 0 } x ? $"（{x}）" : "";

    private static async Task<string> SetLight(ActionContext ctx, Args a)
    {
        var dark = a.Bool("dark");
        await ctx.Update(game =>
        {
            if (game.Split is not null) throw new CocException("分头行动时不能改动共用的地图，请用文字描述明暗");
            var old = game.Board ?? throw new CocException("没有展开地图时，直接用文字描述明暗即可");
            return old.Map.Dark == dark ? [] : [(old with { Map = old.Map with { Dark = dark } }).Look().Since(old, dark ? "四周暗了下来" : "四周亮了起来")];
        });
        return dark ? "已经变暗：只有光源照到的地方和身边一格看得清" : "已经变亮";
    }

    /// <summary>一声响动谁听得到。只告诉主持人，由主持人决定反应。</summary>
    private static async Task<string> Noise(ActionContext ctx, Args a)
    {
        var what = Limited(a, "what", 100);
        var reach = a.Choice("loud", "normal", "quiet", "normal", "loud") switch { "quiet" => 3, "loud" => 30, _ => 10 };
        var alarm = a.Str("alarm", "").Trim();
        var state = ctx.State();
        var board = state.Split is null && a.Has("at") ? state.Board : null;
        // 坐标错误时不推进警戒钟，重试也只算一次。
        var from = board is null ? default : Spot(board, a.Str("at"));
        var told = "";
        if (alarm.Length > 0) told = $"\n{await DoClock(ctx, new(new JsonObject { ["action"] = "advance", ["title"] = alarm, ["by"] = a.Int("by", 1, 24, 1) }))}";
        if (board is not { } s) return $"{what}：没有用到地图，请按距离和遮挡判断谁听得到{told}";
        var grid = s.Grid();
        // 隔着墙的声音按两倍距离算
        var near = s.Tokens.Where(t => t.Prop is null && t.SeatId is null).Select(t => (Token: t, Far: MapGrid.Distance(from, t.At, 1, t.Side) * (t.Cells.Any(c => grid.Sees(from, c)) ? 1 : 2)))
            .Where(x => x.Far <= reach).OrderBy(x => x.Far).ToList();
        return $"{what}：{(near.Count > 0 ? $"听得到的有 {string.Join('、', near.Select(x => $"{x.Token.Name}{(x.Token.Hidden ? "（隐藏）" : "")}，距离 {MapRules.Length(s.Map, MapGrid.Distance(from, x.Token.At, 1, x.Token.Side))}"))}" : "附近没有人听得到")}{told}";
    }

    private static async Task<string> Assist(ActionContext ctx, Args a)
    {
        var (helper, target) = (FindSeat(ctx.State(), a.Str("helper")), FindSeat(ctx.State(), a.Str("target")));
        if (helper.Id == target.Id) throw new CocException("不能自己帮自己");
        var kind = a.Choice("kind", "help", "help", "distract", "cover") switch { "distract" => BoostKind.Distract, "cover" => BoostKind.Cover, _ => BoostKind.Help };
        var how = Limited(a, "how", 100);
        if (how.Length == 0) throw new CocException("请写明怎么帮");
        BoostEvent made = new(target.Id, helper.Id, kind, how);
        await ctx.Update(s =>
        {
            if (s.Status[helper.Id].Life != LifeState.Ok) throw new CocException($"{helper.DisplayName}现在帮不上忙");
            if (!s.Together(helper.Id, target.Id)) throw new CocException($"{helper.DisplayName}不在{target.DisplayName}身边");
            if (s.Boosts.TryGetValue(made.Key, out var had)) throw new CocException($"{target.DisplayName}已经有人{BoostEvent.Name(had.Kind)}了，先用掉再说");
            return [made];
        });
        return made.Text(id => FindSeat(ctx.State(), id).DisplayName, ctx.System);
    }

    /// <summary>取出可以用在这次检定上的配合。</summary>
    private static BoostEvent? BoostOf(ActionContext ctx, Seat seat, bool cover = false) =>
        ctx.State().Boosts.TryGetValue(BoostEvent.KeyOf(seat.Id, cover), out var b) ? b with { Used = true } : null;
}
