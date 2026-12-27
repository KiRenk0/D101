using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>进度钟、抽表和线索墙，各规则通用。</summary>
public static partial class Actions
{
    /// <summary>其中 wall 只给界面用，不给模型看。</summary>
    private static readonly HashSet<string> DeskActions = ["clock", "draw_table", "wall"];
    private static readonly ToolDef DrawTool = Json.Read<ToolDef>(GameData.Text("tool-draw.json"));

    private static Task<string> RunDesk(ActionContext ctx, string name, Args a) => name switch
    {
        "clock" => DoClock(ctx, a), "draw_table" => DrawTable(ctx, a), _ => DoWall(ctx, a),
    };

    private static string Fraction(GameClock c) => $"{c.Filled}/{c.Size}{(c.Full ? "，已满" : "")}";

    private static async Task<string> DoClock(ActionContext ctx, Args a)
    {
        var action = a.Choice("action", "", "start", "advance", "edit", "remove");
        var title = a.Str("title").Trim();
        if (title.Length is 0 or > 60) throw new CocException("进度钟的名字应为 1–60 字");
        var text = "";
        await ctx.Update(s =>
        {
            var old = s.Clocks.Find(c => c.Clock.Id == title || c.Clock.Title == title);
            if (action == "start")
            {
                if (old is not null) throw new CocException($"已经有叫“{title}”的进度钟，用 advance 推进");
                if (s.Clocks.Count >= 30) throw new CocException("进度钟太多了，先移除用不到的");
                var made = new GameClock(NewId(), title, a.Int("size", 2, 24, 6), 0).Add(a.Int("by", 0, 24, 0)) with { EachRound = a.Int("each_round", 0, 24, 0), EachScene = a.Int("each_scene", 0, 24, 0), EachDay = a.Int("each_day", 0, 24, 0) };
                text = $"进度钟“{title}”开始，{Fraction(made)}";
                return [new ClockEvent(made) { Note = text, Vis = a.Bool("hidden") ? Visibility.Kp : Visibility.Public }];
            }
            if (old is null) throw new CocException($"没有叫“{title}”的进度钟。现有：{(s.Clocks.Count > 0 ? string.Join('、', s.Clocks.Select(c => c.Clock.Title)) : "无")}");
            var clock = old.Clock;
            if (action == "remove")
            {
                text = $"进度钟“{clock.Title}”已移除";
                return [old with { Removed = true, Note = text }];
            }
            var vis = a.Has("hidden") ? a.Bool("hidden") ? Visibility.Kp : Visibility.Public : old.Vis;
            var next = action == "advance" ? clock.Add(a.Int("by", -24, 24, 1)) : clock;
            next = next with { Size = a.Int("size", 2, 24, next.Size), EachRound = a.Int("each_round", 0, 24, next.EachRound), EachScene = a.Int("each_scene", 0, 24, next.EachScene), EachDay = a.Int("each_day", 0, 24, next.EachDay) };
            next = next.Add(0);
            text = $"“{clock.Title}”{(next.Filled == clock.Filled ? "现在" : next.Filled > clock.Filled ? "推进到" : "退回到")} {Fraction(next)}";
            if (next == clock && Desk.Same(vis, old.Vis)) return [];
            var ev = new ClockEvent(next) { Note = next.Filled == clock.Filled && vis == old.Vis ? "" : text, Vis = vis };
            // 由公开改为只给 KP：先让玩家那边的消失
            return old.Vis.IsPublic && vis.IsKp ? [old with { Removed = true, Note = "" }, ev with { Note = "" }] : [ev];
        });
        return text;
    }

    /// <summary>战斗过了一轮，推进设为自动的钟。</summary>
    private static IEnumerable<ClockEvent> TickClocks(GameState s) => s.Clocks.Where(c => c.Clock is { EachRound: > 0, Full: false }).Select(c =>
    {
        var next = c.Clock.Add(c.Clock.EachRound);
        return new ClockEvent(next) { Vis = c.Vis, Note = $"“{next.Title}”推进到 {Fraction(next)}" };
    });

    private static async Task<string> DrawTable(ActionContext ctx, Args a)
    {
        var name = a.Str("table").Trim();
        var all = ctx.Tables;
        var table = all.FirstOrDefault(t => t.Id == name || t.Title == name) ?? (all.Where(t => name.Length > 1 && (t.Title.Contains(name) || name.Contains(t.Title))).ToList() is [var one] ? one : null)
            ?? throw new CocException($"桌上没有叫“{name}”的随机表或牌堆。现有：{(all.Count > 0 ? string.Join('、', all.Select(t => t.Title)) : "无")}");
        var count = a.Int("count", 0, 10, 1);
        var vis = a.Bool("hidden") ? Visibility.Kp : Visibility.Public;
        var shuffle = a.Bool("shuffle");
        if (count == 0 && !(shuffle && table.Deck)) throw new CocException("参数不正确：count 须在 1–10 之间");
        List<DrawEvent> made = [];
        await ctx.Update(s =>
        {
            made = [];
            var drawn = Desk.Drawn(s.Events, table.Id);
            if (shuffle && table.Deck)
            {
                drawn = [];
                made.Add(new(table.Id, table.Title) { Shuffled = true, Left = table.Cards, Vis = vis });
            }
            for (var i = 0; i < count; i++)
            {
                var d = table.Draw(drawn, ctx.Rng) with { Vis = vis };
                if (d.Shuffled) drawn = [];
                drawn.Add(d.Text);
                made.Add(d);
            }
            return made;
        });
        return string.Join('\n', made.Select(Desk.Text)) + (made[^1].Left is { } left ? $"\n还剩 {left} 张" : "");
    }

    private static async Task<string> DoWall(ActionContext ctx, Args a)
    {
        var action = a.Choice("action", "", "pin", "move", "edit", "remove", "link");
        var seat = a.Str("seat");
        var secret = a.Bool("secret");
        await ctx.Update(s =>
        {
            int X(int old = 0) => a.Int("x", 0, Desk.WallWidth, old);
            int Y(int old = 0) => a.Int("y", 0, Desk.WallHeight, old);
            string Limited(string key, string old, int max)
            {
                var t = a.Str(key, old).Trim();
                return t.Length <= max ? t : throw new CocException($"最多 {max} 字");
            }
            // 看不见的卡等于不存在，不能借报错探出来
            WallEvent Card(string id) => s.Pins.Find(p => p.Pin!.Id == id && p.Vis.CanSee(seat)) ?? throw new CocException("这张卡已经不在墙上了");
            (string Title, Visibility Vis)? Source(PinKind kind, string? id) => kind switch
            {
                PinKind.Clue => s.Clues.Find(c => c.ClueId == id && c.Vis.CanSee(seat)) is { } c ? (c.Title, c.Vis) : null,
                PinKind.Handout => s.Handouts.Find(h => h.HandoutId == id && h.Vis.CanSee(seat)) is { } h ? (h.Title, h.Vis) : null,
                _ => null,
            };
            switch (action)
            {
                case "pin":
                {
                    if (s.Pins.Count >= Desk.MaxPins) throw new CocException($"墙上最多 {Desk.MaxPins} 张卡");
                    var kind = Enum.TryParse<PinKind>(a.Str("kind"), true, out var k) ? k : throw new CocException("没有这种卡片");
                    if (kind is PinKind.Clue or PinKind.Handout)
                    {
                        var id = a.Str("ref");
                        var from = Source(kind, id) ?? throw new CocException("找不到这条线索或手书");
                        // 线索刚公开时，墙上可能还有只给别人看的那张：沿用它的编号，不重复钉
                        var had = s.Pins.Find(p => p.Pin!.Ref == id && p.Pin.Kind == kind);
                        if (had?.Vis.CanSee(seat) == true) throw new CocException($"“{from.Title}”已经在墙上了");
                        return [new WallEvent { Pin = new(had?.Pin!.Id ?? NewId(), kind, from.Title, X(), Y()) { Ref = id }, Vis = from.Vis }];
                    }
                    var made = new WallPin(NewId(), kind, Limited("title", "", 80), X(), Y()) { Text = Limited("text", "", 500) };
                    if (made.Title.Length + made.Text.Length == 0) throw new CocException("请先写点内容");
                    return [new WallEvent { Pin = made, Vis = !secret ? Visibility.Public : seat == Seat.KpId ? Visibility.Kp : Visibility.For(seat) }];
                }
                case "move":
                {
                    var card = Card(a.Str("id"));
                    var pin = card.Pin! with { X = X(card.Pin!.X), Y = Y(card.Pin.Y) };
                    // 线索后来可能公开了，趁移动按最新的范围发出
                    var vis = Source(pin.Kind, pin.Ref)?.Vis ?? card.Vis;
                    return pin == card.Pin && Desk.Same(vis, card.Vis) ? [] : [new WallEvent { Pin = pin, Vis = vis }];
                }
                case "edit":
                {
                    var id = a.Str("id");
                    if (s.Links.Find(l => l.Link!.Id == id && l.Vis.CanSee(seat)) is { } link)
                        return [new WallEvent { Link = link.Link! with { Text = Limited("text", link.Link.Text, 200) }, Vis = link.Vis }];
                    var card = Card(id);
                    if (card.Pin!.Kind is PinKind.Clue or PinKind.Handout) throw new CocException("线索和手书的内容不能在墙上修改");
                    var next = card.Pin with { Title = Limited("title", card.Pin.Title, 80), Text = Limited("text", card.Pin.Text, 500) };
                    if (next.Title.Length + next.Text.Length == 0) throw new CocException("请先写点内容");
                    return next == card.Pin ? [] : [new WallEvent { Pin = next, Vis = card.Vis }];
                }
                case "remove":
                {
                    var id = a.Str("id");
                    var vis = s.Links.Find(l => l.Link!.Id == id && l.Vis.CanSee(seat))?.Vis ?? Card(id).Vis;
                    return [new WallEvent { Removed = id, Vis = vis }];
                }
                default:
                {
                    var (from, to) = (Card(a.Str("from")), Card(a.Str("to")));
                    var (x, y) = (from.Pin!.Id, to.Pin!.Id);
                    if (x == y) throw new CocException("不能和自己相连");
                    if (s.Links.Any(l => l.Vis.CanSee(seat) && ((l.Link!.From, l.Link.To) == (x, y) || (l.Link.From, l.Link.To) == (y, x)))) throw new CocException("这两张已经连好了");
                    if (s.Links.Count >= Desk.MaxPins * 2) throw new CocException("连线太多了");
                    var vis = Desk.Meet(from.Vis, to.Vis) ?? throw new CocException("这两条线索分别只给了不同的玩家，连起来会泄露给对方");
                    return [new WallEvent { Link = new(NewId(), x, y) { Text = Limited("text", "", 200) }, Vis = vis }];
                }
            }
        });
        return "";
    }
}
