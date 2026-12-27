using System.Text.Json.Nodes;
using System.Windows.Threading;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

/// <summary>“桌面”栏：倒计时、进度钟、随机表与牌堆、投票。</summary>
public sealed class DeskPanel : SidePanel
{
    private readonly Table _t;
    private readonly HostTable? _host;
    private readonly VStack _body = new() { Spacing = 14 };
    private string _sig = "", _timerTitle = "";
    private int _minutes = 5;
    public override UIElement View { get; }

    public DeskPanel(Table t)
    {
        (_t, _host) = (t, t as HostTable);
        View = Pad(_body);
        _body.Loaded += (_, _) => Ambient.Changed += Redraw;
        _body.Unloaded += (_, _) => Ambient.Changed -= Redraw;
    }

    private void Redraw()
    {
        _sig = "";
        if (View.IsVisible) Update(_t.View);
    }

    /// <summary>剩余时间，显示期间自己刷新。</summary>
    internal static TextBlock Left(Countdown c, double size)
    {
        var text = Ui.Num("", size, true).Name("剩余时间");
        void Show()
        {
            text.Text = c.Left > 0 ? $"{c.Left / 60}:{c.Left % 60:D2}" : "时间到";
            text.Res(TextBlock.ForegroundProperty, c.Left > 10 ? "Ink" : "Danger");
        }
        var tick = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
        tick.Tick += (_, _) => Show();
        text.Loaded += (_, _) => tick.Start();
        text.Unloaded += (_, _) => tick.Stop();
        Show();
        return text;
    }

    private Task Act(string name, JsonObject args) => _host!.Session.Act(name, args);

    public override void Update(View v)
    {
        var s = v.State;
        var sig = $"{s.LastSeq}|{_t.IsKp}|{_t.Timer?.EndsAt}|{_t.Ballots}|{string.Join(',', _t.Mine)}|{string.Join(',', _host?.Game.TableIds ?? [])}|{(s.Vote is { } o ? string.Join(',', _t.Mine.Select(m => _t.CastBy(o.VoteId, m))) : "")}";
        if (sig == _sig) return;
        _sig = sig;
        _body.Children.Clear();
        _body.With(new[] { Split(s), Vote(s), Timer(), Clocks(s), Props(s), HouseRules(s), Tables(s), Sounds() }.OfType<UIElement>());
    }

    // ---------- 分头行动 ----------

    private Border? Split(GameState s)
    {
        if (_host is null || s.Seats.Count(x => x.Character is not null) < 2) return null;
        if (s.Split is not { } split)
            return Ui.Panel("分头行动", Ui.Btn("分组", () => PlayDialogs.Split(_host), icon: Icon.PeopleSwap24), Ui.Muted("队伍分开后，各组只看得到自己这边的事。AI 主持也会自己分组和切换。"));
        return Ui.Panel("分头行动", Ui.Btn("会合", () => Act("split_party", new() { ["action"] = "join" })),
        [
            .. split.Groups.Select(g => Ui.Row(Ui.Col(1, Ui.Text(g.Title, 14, true), Ui.Muted(string.Join('、', g.Seats.Select(id => s.Seats.Find(x => x.Id == id)?.DisplayName ?? id)), 12)).Grow(100),
                g.Id == split.Focus ? Ui.Muted("镜头在这里") : Ui.Btn("切到这组", () => Act("split_party", new() { ["action"] = "focus", ["to"] = g.Id })).Name($"切到{g.Title}"))),
            Ui.Row(Ui.Btn("重新分组", () => PlayDialogs.Split(_host))),
        ]);
    }

    // ---------- 倒计时 ----------

    private Border? Timer()
    {
        if (_t.Timer is { } c) return Ui.Panel("倒计时", _host is null ? null : Ui.Btn("停止", _host.StopTimer), Ui.Col(2, Ui.Muted(c.Title), Left(c, 30)));
        if (_host is null) return null;
        return Ui.Panel("倒计时", null, Ui.Muted("现实时间，所有人都会看到。", 12), Ui.Row(
            Ui.Input(_timerTitle, x => _timerTitle = x, "名称（可以不填）", 40).Name("倒计时名称").Grow(120),
            Ui.Number(_minutes, x => _minutes = x, 1, 600, "分钟数"), Ui.Muted("分钟"),
            Ui.Btn("开始计时", () => _host.StartTimer(_timerTitle, _minutes * 60), icon: Icon.Timer24)));
    }

    // ---------- 进度钟 ----------

    private Border? Clocks(GameState s)
    {
        if (s.Clocks.Count == 0 && _host is null) return null;
        return Ui.Panel("进度钟", _host is null ? null : Ui.Btn("新建", NewClock, icon: Icon.Add24),
        [
            s.Clocks.Count > 0 ? null : Ui.Muted("用几格进度表示正在逼近的事，例如“仪式完成”“追兵赶到”。AI 主持也会自己用。"),
            .. s.Clocks.Select(e =>
            {
                var c = e.Clock;
                Task Move(int by) => Act("clock", new() { ["action"] = "advance", ["title"] = c.Id, ["by"] = by });
                return Ui.Row(new ClockFace(c) { Width = 46, Height = 46 }.Name($"{c.Title} {c.Filled}/{c.Size}"),
                    Ui.Col(1, Ui.Text(c.Title, 14, true), Ui.Muted($"{c.Filled}/{c.Size}{(c.Full ? "，已满" : "")}{(c.EachRound > 0 ? $"　每轮 +{c.EachRound}" : "")}{(c.EachScene > 0 ? $"　每换场景 +{c.EachScene}" : "")}{(c.EachDay > 0 ? $"　每天 +{c.EachDay}" : "")}{(e.Vis.IsKp ? "　仅 KP" : "")}", 12)).Grow(90),
                    _host is null ? null : Ui.IconBtn(Icon.Subtract24, $"{c.Title}退一格", () => Move(-1)),
                    _host is null ? null : Ui.IconBtn(Icon.Add24, $"{c.Title}进一格", () => Move(1)),
                    _host is null ? null : Ui.IconBtn(Icon.MoreHorizontal24, $"修改{c.Title}", () => EditClock(e)));
            }),
        ]);
    }

    private async Task NewClock()
    {
        var (title, size, each, scene, day, hidden) = ("", 6, 0, 0, 0, _t.IsKp);
        await Shell.Current.Dialog("新建进度钟", Ui.Col(12,
            Ui.Field("名称", Ui.Input("", x => title = x, "公开的钟，名称玩家也能看到", 60).Name("进度钟名称")),
            Ui.Fields(Ui.Field("格数", Ui.Number(size, x => size = x, 2, 24, "格数")), Ui.Field("战斗每轮自动推进", Ui.Number(each, x => each = x, 0, 24, "每轮推进")), Ui.Field("每换一次场景自动推进", Ui.Number(scene, x => scene = x, 0, 24, "每换场景推进")), Ui.Field("故事里每天自动推进", Ui.Number(day, x => day = x, 0, 24, "每天推进"))),
            _t.IsKp ? Ui.Check("只有 KP 能看到", hidden, x => hidden = x) : null), "新建",
            () => Act("clock", new() { ["action"] = "start", ["title"] = title, ["size"] = size, ["each_round"] = each, ["each_scene"] = scene, ["each_day"] = day, ["hidden"] = _t.IsKp && hidden }), 440, "取消");
    }

    private async Task EditClock(ClockEvent e)
    {
        var c = e.Clock;
        var (size, each, scene, day, hidden) = (c.Size, c.EachRound, c.EachScene, c.EachDay, e.Vis.IsKp);
        Action close = () => { };
        await Shell.Current.Dialog(c.Title, Ui.Col(12,
            Ui.Fields(Ui.Field("格数", Ui.Number(size, x => size = x, 2, 24, "格数")), Ui.Field("战斗每轮自动推进", Ui.Number(each, x => each = x, 0, 24, "每轮推进")), Ui.Field("每换一次场景自动推进", Ui.Number(scene, x => scene = x, 0, 24, "每换场景推进")), Ui.Field("故事里每天自动推进", Ui.Number(day, x => day = x, 0, 24, "每天推进"))),
            _t.IsKp ? Ui.Check("只有 KP 能看到", hidden, x => hidden = x) : null,
            Ui.Row(Ui.Btn("移除这个钟", async () =>
            {
                await Act("clock", new() { ["action"] = "remove", ["title"] = c.Id });
                close();
            }, Look.Danger))), "保存",
            () => Act("clock", new() { ["action"] = "edit", ["title"] = c.Id, ["size"] = size, ["each_round"] = each, ["each_scene"] = scene, ["each_day"] = day, ["hidden"] = hidden }), 440, "取消", x => close = x);
    }

    // ---------- 眼前的物件 ----------

    private Border? Props(GameState s)
    {
        // 共用屏幕时只列大家都看得到的
        var here = s.Props.Where(p => p.Prop.Place == (s.SceneNow?.Title ?? "") && (!_t.Shared || p.Vis.IsPublic)).ToList();
        if (here.Count == 0 && (_host is null || !_t.IsKp)) return null;
        return Ui.Panel("眼前的物件", _host is null || !_t.IsKp ? null : Ui.Btn("添加", () => PlayDialogs.EditProp(_host, null, onMap: false), icon: Icon.Add24).Name("添加物件"),
        [
            here.Count > 0 ? null : Ui.Muted("不用地图时，把能动手的东西记在这里，例如拉下的电闸、翻倒的推车。"),
            .. here.Select(p => Ui.Row(Ui.Text($"{p.Prop.Name}{(p.Prop.State.Length > 0 ? $"：{p.Prop.State}" : "")}{(p.Vis.IsKp ? "（玩家还没发现）" : "")}", 14).Grow(120),
                _host is null || !_t.IsKp ? null : Ui.IconBtn(Icon.Edit24, $"修改{p.Prop.Name}", () => PlayDialogs.EditProp(_host, null, onMap: false, p)),
                _host is null || !_t.IsKp ? null : Ui.IconBtn(Icon.Delete24, $"移除{p.Prop.Name}", () => Act("prop", new() { ["name"] = p.Prop.Id, ["remove"] = true })))),
        ]);
    }

    // ---------- 环境声 ----------

    private static Border Sounds()
    {
        var files = Ambient.Files;
        void Remove(SoundFile f)
        {
            if (Ambient.Playing == f.Path) Ambient.Stop();
            Ambient.Save([.. Ambient.Files.Where(x => x.Path != f.Path)]);
        }
        return Ui.Panel("环境声", Ui.Btn("添加", () =>
        {
            var picked = Ui.PickFiles("选择声音文件", [".mp3", ".wav", ".wma", ".m4a"], multiple: true);
            if (picked.Length > 0) Ambient.Save([.. Ambient.Files, .. picked.Where(p => Ambient.Files.All(x => x.Path != p)).Select(p => new SoundFile(Path.GetFileNameWithoutExtension(p), p))]);
            return Task.CompletedTask;
        }, icon: Icon.Add24).Name("添加环境声"),
        [
            files.Count > 0 ? null : Ui.Muted("可以放自己的雨声、酒馆声，循环播放。只在这台电脑上响，不会发给别人。"),
            .. files.Select(f => Ui.Row(Ui.Text(f.Name, 14, Ambient.Playing == f.Path).Grow(120),
                Ambient.Playing == f.Path ? Ui.Btn("停下", Ambient.Stop).Name($"停下{f.Name}") : Ui.Btn("播放", () => Ambient.Play(f)).Name($"播放{f.Name}"),
                Ui.IconBtn(Icon.Delete24, $"移除{f.Name}", () =>
                {
                    Remove(f);
                    return Task.CompletedTask;
                }))),
        ]);
    }

    // ---------- 桌规 ----------

    private Border? HouseRules(GameState s)
    {
        if (s.HouseRules.Count == 0 && _host is null) return null;
        return Ui.Panel("桌规", _host is null ? null : Ui.Btn("添加", () => PlayDialogs.HouseRule(_host, null), icon: Icon.Add24).Name("添加桌规"),
        [
            s.HouseRules.Count > 0 ? null : Ui.Muted("临时裁定过的事可以记在这里，以后照同样的办法处理。"),
            .. s.HouseRules.Select(r => Ui.Row(Ui.Text(r.Text, 14).Grow(120),
                _host is null ? null : Ui.IconBtn(Icon.Edit24, $"修改桌规：{r.Text}", () => PlayDialogs.HouseRule(_host, r)),
                _host is null ? null : Ui.IconBtn(Icon.Delete24, $"删掉桌规：{r.Text}", () => Act("house_rule", new() { ["id"] = r.RuleId, ["remove"] = true })))),
        ]);
    }

    // ---------- 随机表与牌堆 ----------

    private Border? Tables(GameState s)
    {
        if (_host is not { } h) return null;
        var all = h.Library.Tables;
        return Ui.Panel("随机表与牌堆", Ui.Btn("放到桌上", ChooseTables, icon: Icon.Add24),
        [
            all.Count > 0 ? null : Ui.Muted("从资料库里挑几张放到桌上。结果由程序掷出，AI 主持也能抽，但不能指定结果。"),
            .. all.Select(t =>
            {
                Task Draw(bool hidden) => Act("draw_table", new() { ["table"] = t.Id, ["hidden"] = hidden });
                var left = t.Deck ? t.Left(Desk.Drawn(h.Session.State.Events, t.Id)).Count : 0;
                return Ui.Col(6, Ui.Row(Ui.Text(t.Title, 14, true), Ui.Muted(t.Deck ? $"剩 {left} / {t.Cards} 张" : t.Dice, 12)), Ui.Row(
                    Ui.Btn($"抽{(t.Deck ? "牌" : "表")}", () => Draw(false), icon: Icon.ArrowShuffle24).Name($"抽{t.Title}"),
                    _t.IsKp ? Ui.Btn("暗抽", () => Draw(true)).Name($"暗抽{t.Title}") : null,
                    t.Deck && left < t.Cards ? Ui.Btn("洗牌", () => Act("draw_table", new() { ["table"] = t.Id, ["count"] = 0, ["shuffle"] = true })).Name($"洗牌{t.Title}") : null));
            }),
        ]);
    }

    private async Task ChooseTables()
    {
        var store = Program.Services.Store;
        var all = store.Tables();
        var picked = new HashSet<string>(_host!.Game.TableIds ?? []);
        Action close = () => { };
        await Shell.Current.Dialog("放到桌上", Ui.Col(10,
        [
            Ui.Muted("放上去的随机表和牌堆，AI 主持也能抽。内容可以在“资料库 → 随机表”里编辑。"),
            all.Count > 0 ? null : Ui.Btn("载入示例", async () =>
            {
                store.InstallTables();
                close();
                await ChooseTables();
            }, icon: Icon.BookStar24),
            .. all.Select(t => Ui.Check($"{t.Title}（{(t.Deck ? $"牌堆，{t.Cards} 张" : t.Dice)}）", picked.Contains(t.Id), on => _ = on ? picked.Add(t.Id) : picked.Remove(t.Id))),
        ]), all.Count > 0 ? "确定" : null, () =>
        {
            _host.UpdateGame(_host.Game with { TableIds = [.. all.Select(t => t.Id).Where(picked.Contains)] });
            return Task.CompletedTask;
        }, 460, "取消", x => close = x);
    }

    // ---------- 投票 ----------

    private Border? Vote(GameState s)
    {
        if (s.Vote is not { } v)
            return _host is null ? null : Ui.Panel("投票", Ui.Btn("发起投票", NewVote, icon: Icon.Vote24), Ui.Muted("真人玩家各投一票，人到齐后公布票数，并告诉主持人。"));
        var b = _t.Ballots;
        var voters = s.Seats.Where(x => x.Id != Seat.KpId && _t.Mine.Contains(x.Id) && x.Character is not null).ToList();
        return Ui.Panel("投票", null,
        [
            Ui.Text(v.Title, 15, true),
            .. voters.Select(x => Ui.Col(4, voters.Count > 1 ? Ui.Muted(x.DisplayName, 12) : null, Ui.Row(v.Options.Select((o, i) =>
                Ui.Btn(o, () => _t.Cast(x.Id, v.VoteId, i), _t.CastBy(v.VoteId, x.Id) == i ? Look.Primary : Look.Secondary).Name(voters.Count > 1 ? $"{x.DisplayName}投{o}" : $"投{o}"))))),
            voters.Count > 0 ? null : Ui.Text(string.Join('、', v.Options)),
            Ui.Muted(b is null ? "等待投票" : $"已投 {b.Count}/{b.Total} 人。结束前只显示人数，可以改投。", 12),
            _host is null ? null : Ui.Row(Ui.Btn("现在公布", () => _host.EndVote()), Ui.Btn("作废", () => _host.EndVote(true))),
        ]);
    }

    private async Task NewVote()
    {
        var (title, options) = ("", "");
        await Shell.Current.Dialog("发起投票", Ui.Col(12,
            Ui.Field("要决定什么", Ui.Input("", x => title = x, "例如：现在就下地窖，还是等天亮？", 80).Name("投票内容")),
            Ui.Field("选项，每行一个", Ui.Input("", x => options = x, "现在下去\n等天亮", 400, true).Name("投票选项"))), "开始",
            () => _host!.StartVote(title, options.ReplaceLineEndings("\n").Split('\n')), 460, "取消");
    }
}

/// <summary>画成扇形的进度钟。</summary>
internal sealed class ClockFace(GameClock clock) : FrameworkElement
{
    protected override void OnRender(DrawingContext dc)
    {
        Brush Res(string key) => (Brush)Application.Current.Resources[$"Coc.{key}"];
        var r = Math.Min(ActualWidth, ActualHeight) / 2 - 1.5;
        if (r <= 0) return;
        var mid = new Point(ActualWidth / 2, ActualHeight / 2);
        Point At(double part) => new(mid.X + r * Math.Sin(part * 2 * Math.PI), mid.Y - r * Math.Cos(part * 2 * Math.PI));
        dc.DrawEllipse(Res("Panel2"), null, mid, r, r);
        var part = (double)clock.Filled / clock.Size;
        if (clock.Full) dc.DrawEllipse(Res("Danger"), null, mid, r, r);
        else if (clock.Filled > 0)
        {
            var g = new StreamGeometry();
            using (var c = g.Open())
            {
                c.BeginFigure(mid, true, true);
                c.LineTo(At(0), true, false);
                c.ArcTo(At(part), new(r, r), 0, part > 0.5, SweepDirection.Clockwise, true, false);
            }
            dc.DrawGeometry(Res("Accent"), null, g);
        }
        var pen = new Pen(Res("Panel"), 1.5);
        for (var i = 0; i < clock.Size; i++) dc.DrawLine(pen, mid, At((double)i / clock.Size));
        dc.DrawEllipse(null, new Pen(Res("Line"), 1.5), mid, r, r);
    }
}
