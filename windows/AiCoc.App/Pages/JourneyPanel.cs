using System.Text.Json.Nodes;
using AiCoc.Core.Engine;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

/// <summary>“行程”栏：时间、路线图、据点和休整。真人 KP 可以改，玩家只看和存取自己的物品。</summary>
public sealed class JourneyPanel : SidePanel
{
    private readonly Table _t;
    private readonly HostTable? _host;
    private readonly VStack _body = new() { Spacing = 14 };
    private string _sig = "";
    public override UIElement View { get; }

    public JourneyPanel(Table t)
    {
        (_t, _host) = (t, t as HostTable);
        View = Pad(_body);
    }

    private HostTable? Kp => _t.IsKp ? _host : null;
    private Task Act(string name, JsonObject args) => _host!.Session.Act(name, args);

    public override void Update(View v)
    {
        var s = v.State;
        var sig = $"{s.LastSeq}|{_t.IsKp}|{string.Join(',', _t.Mine)}";
        if (sig == _sig) return;
        _sig = sig;
        _body.Children.Clear();
        if (Kp is null && s.Hours == 0 && s.Places.Count + s.Bases.Count + s.Projects.Count == 0)
        {
            _body.Children.Add(Ui.Muted("还没有需要赶路或等待的事。主持人推进时间、画出路线或你们有了落脚处之后，会显示在这里。"));
            return;
        }
        _body.With(new[] { Time(s), Region(s), Bases(s), Projects(s) }.OfType<UIElement>());
    }

    private Border Time(GameState s)
    {
        async Task Pass(int hours) => Shell.Current.Toast(await _host!.Session.Act("pass_time", new() { ["hours"] = hours }));
        return Ui.Panel("时间", null, Ui.Text(Journey.Clock(s.Hours), 18, true),
            Kp is null ? null : Ui.Row(Ui.Btn("过 1 小时", () => Pass(1)), Ui.Btn("过 4 小时", () => Pass(4)), Ui.Btn("过 1 天", () => Pass(24)), Ui.Btn("过几天", Days)));
    }

    private async Task Days()
    {
        var days = 7;
        await Shell.Current.Dialog("让时间过去", Ui.Col(12, Ui.Muted("按天计的进度钟、期限和后果会跟着推进。之后可以给每个人安排这几天做什么。"), Ui.Field("几天", Ui.Number(days, x => days = x, 1, 365, "过去几天"))), "推进", async () =>
            Shell.Current.Toast(await _host!.Session.Act("pass_time", new() { ["days"] = days })), 420, "取消");
    }

    // ---------- 路线 ----------

    private Border? Region(GameState s)
    {
        if (s.Places.Count == 0 && Kp is null) return null;
        string Name(string id) => s.Places.Find(p => p.Item.Id == id)?.Item.Name ?? "";
        return Ui.Panel("路线图", Kp is null ? null : Ui.Btn("添加地点", () => EditPlace(null), icon: Icon.Add24),
        [
            s.Places.Count == 0 ? Ui.Muted("把故事会往来的地点和路程记在这里，赶路时自动算时间、掷遭遇。") : null,
            .. s.Places.Select(p =>
            {
                var here = s.Here == p.Item.Id;
                var ways = s.Routes.Where(r => r.Item.From == p.Item.Id || r.Item.To == p.Item.Id).Select(r => r.Item).ToList();
                return Ui.Box(Ui.Col(4,
                    Ui.Row(Ui.Text(p.Item.Name, 14, true), here ? Ui.Text("大家在这里", 12, color: "Accent") : null, p.Item.Hidden ? Ui.Text("玩家不知道", 12, color: "Mark") : null),
                    p.Item.Note.Length > 0 ? Ui.Text(p.Item.Note, 13).Story() : null,
                    ways.Count > 0 ? Ui.Muted(string.Join('\n', ways.Select(r => $"→ {Name(r.From == p.Item.Id ? r.To : r.From)}　{Journey.Span(r.Hours)}，{Journey.Risk(r.Risk)}{(r.Hidden ? "（玩家不知道）" : "")}")), 12) : null,
                    Kp is null ? null : Ui.Row(
                        here || s.Here is null ? null : Ui.Btn("赶往这里", async () => Tell("赶路", await _host!.Session.Act("travel", new() { ["to"] = p.Item.Id }))).Name($"赶往{p.Item.Name}"),
                        here ? null : Ui.Btn("已在这里", () => Act("region", new() { ["action"] = "here", ["name"] = p.Item.Id })).Name($"已在{p.Item.Name}"),
                        s.Places.Count < 2 ? null : Ui.Btn("加一条路", () => EditRoute(p.Item)).Name($"从{p.Item.Name}加一条路"),
                        Ui.Btn("修改", () => EditPlace(p.Item)).Name($"修改{p.Item.Name}"),
                        here ? null : Ui.IconBtn(Icon.Delete24, $"移除{p.Item.Name}", () => Act("region", new() { ["action"] = "remove", ["name"] = p.Item.Id })))), "Panel2", null, 12, 6);
            }),
        ]);
    }

    /// <summary>赶路的结果有好几行，提示条放不下。对话框等按钮的操作结束后再开。</summary>
    private static void Tell(string title, string text) => _ = Shell.Current.Dialog(title, Ui.Text(text).Story(), width: 460);

    private async Task EditPlace(RegionPlace? old)
    {
        var (name, note, hidden) = (old?.Name ?? "", old?.Note ?? "", old?.Hidden ?? false);
        await Shell.Current.Dialog(old is null ? "添加地点" : $"修改{old.Name}", Ui.Col(12,
            Ui.Field("名字", Ui.Input(name, x => name = x, max: 40).Name("地点名")), Ui.Field("说明（玩家可见）", Ui.Input(note, x => note = x, max: 200, multiline: true).Name("地点说明")),
            Ui.Check("玩家还不知道", hidden, x => hidden = x)), "保存", () => Act("region", new() { ["action"] = "place", ["id"] = old?.Id ?? "", ["name"] = name, ["note"] = note, ["hidden"] = hidden }), 440, "取消");
    }

    private async Task EditRoute(RegionPlace from)
    {
        var s = _t.View.State;
        var others = s.Places.Where(p => p.Item.Id != from.Id).Select(p => p.Item).ToList();
        var (to, hours, risk, table, hidden) = (others[0].Id, 4, "0", "", false);
        RegionRoute? Old() => s.Routes.Find(r => (r.Item.From == from.Id && r.Item.To == to) || (r.Item.To == from.Id && r.Item.From == to))?.Item;
        (hours, risk, table, hidden) = Old() is { } r ? (r.Hours, r.Risk.ToString(), r.Table ?? "", r.Hidden) : (hours, risk, table, hidden);
        await Shell.Current.Dialog($"从{from.Name}出发的路", Ui.Col(12,
            Ui.Field("通往", Ui.Select(others.Select(p => new Option(p.Id, p.Name)), to, x => to = x).Name("通往")),
            Ui.Fields(Ui.Field("要走几小时", Ui.Number(hours, x => hours = x, 1, 1440, "路程小时")),
                Ui.Field("风险", Ui.Select(Enumerable.Range(0, 4).Select(i => new Option(i.ToString(), Journey.Risk(i))), risk, x => risk = x).Name("风险"), "每段路掷 1D6，点数不超过风险就有遭遇")),
            _host!.Library.Tables.Count == 0 ? null : Ui.Field("遭遇时抽哪张表", Ui.Select(_host.Library.Tables.Select(t => new Option(t.Title, t.Title)).Prepend(new("", "内置的遭遇类型")), table, x => table = x).Name("遭遇表")),
            Ui.Check("玩家还不知道这条路", hidden, x => hidden = x)), "保存",
            () => Act("region", new() { ["action"] = "route", ["name"] = from.Id, ["to"] = to, ["hours"] = hours, ["risk"] = int.Parse(risk), ["table"] = table, ["hidden"] = hidden }), 460, "取消");
    }

    // ---------- 据点 ----------

    private Border? Bases(GameState s)
    {
        if (s.Bases.Count == 0 && Kp is null) return null;
        var me = s.Seats.Find(x => x.Id != Seat.KpId && x.Character is not null && _t.Mine.Contains(x.Id));
        return Ui.Panel("据点", Kp is null || s.Bases.Count >= 5 ? null : Ui.Btn("新建", () => EditBase(null), icon: Icon.Add24).Name("新建据点"),
        [
            s.Bases.Count > 0 ? null : Ui.Muted("有一处能回去的地方：存放物品，安置同伴，接待来客。"),
            .. s.Bases.Select(b => Ui.Box(Ui.Col(6,
                Ui.Row(Ui.Text(b.Item.Name, 14, true), s.Places.Find(p => p.Item.Id == b.Item.Place) is { } at ? Ui.Muted(at.Item.Name, 12) : null),
                b.Item.Note.Length > 0 ? Ui.Text(b.Item.Note, 13).Story() : null,
                b.Item.People.Count > 0 ? Ui.Muted($"住在这里：{string.Join('、', b.Item.People)}", 12) : null,
                b.Item.Items.Count > 0 ? Ui.Muted($"存放：{Backpack.Describe(b.Item.Items)}", 12) : Ui.Muted("还没有存放东西", 12),
                Ui.Row(me is null || _t.IsSpectator ? null : Ui.Btn("存取物品", () => Move(b.Item, me)).Name($"在{b.Item.Name}存取物品"),
                    Kp is null ? null : Ui.Btn("住客", () => Guests(b.Item)), Kp is null ? null : Ui.Btn("修改", () => EditBase(b.Item)).Name($"修改{b.Item.Name}"),
                    Kp is null ? null : Ui.IconBtn(Icon.Delete24, $"放弃{b.Item.Name}", () => Act("base", new() { ["action"] = "remove", ["name"] = b.Item.Id })))), "Panel2", null, 12, 6)),
        ]);
    }

    private async Task EditBase(HomeBase? old)
    {
        var s = _t.View.State;
        var (name, note, place) = (old?.Name ?? "", old?.Note ?? "", old?.Place ?? s.Here ?? "");
        await Shell.Current.Dialog(old is null ? "新建据点" : $"修改{old.Name}", Ui.Col(12,
            old is null ? Ui.Field("名字", Ui.Input("", x => name = x, "例如：旅店阁楼", 40).Name("据点名")) : null,
            s.Places.Count == 0 ? null : Ui.Field("在哪里", Ui.Select(s.Places.Select(p => new Option(p.Item.Id, p.Item.Name)).Prepend(new("", "不说明")), place, x => place = x).Name("据点所在地点")),
            Ui.Field("说明", Ui.Input(note, x => note = x, max: 300, multiline: true).Name("据点说明"))), "保存",
            () => Act("base", new() { ["action"] = "set", ["name"] = old?.Id ?? name, ["note"] = note, ["place"] = place }), 440, "取消");
    }

    private async Task Guests(HomeBase b)
    {
        var who = "";
        Action close = () => { };
        await Shell.Current.Dialog($"{b.Name}的住客", Ui.Col(10,
        [
            .. b.People.Select(p => Ui.Row(Ui.Text(p).Grow(120), Ui.Btn("离开", async () =>
            {
                await Act("base", new() { ["action"] = "leave", ["name"] = b.Id, ["who"] = p });
                close();
            }).Name($"{p}离开"))),
            Ui.Field("谁来住下", Ui.Input("", x => who = x, "同伴或来客的名字", 40).Name("住客名字")),
        ]), "住下", () => Act("base", new() { ["action"] = "guest", ["name"] = b.Id, ["who"] = who }), 420, "关闭", x => close = x);
    }

    private async Task Move(HomeBase b, Seat me)
    {
        var mine = _t.View.State.Status[me.Id].Held;
        Action close = () => { };
        UIElement Row(BagItem x, string action, string label) => Ui.Row(Ui.Text(Backpack.Format(x)).Grow(140), Ui.Btn(label, async () =>
        {
            await _t.BaseItem(me.Id, new(action, b.Id, x.Id.Length > 0 ? x.Id : x.Name));
            close();
        }).Name($"{label}{x.Name}"));
        await Shell.Current.Dialog($"{me.DisplayName}在{b.Name}存取物品", Ui.Col(8,
        [
            Ui.Text("身上的", 14, true), mine.Count == 0 ? Ui.Muted("没有东西") : null, .. mine.Select(x => Row(x, "store", "放下")),
            Ui.Text("存在这里的", 14, true), b.Items.Count == 0 ? Ui.Muted("没有东西") : null, .. b.Items.Select(x => Row(x, "take", "取走")),
        ]), width: 460, opened: x => close = x);
    }

    // ---------- 休整 ----------

    private Border? Projects(GameState s)
    {
        var people = Core.Engine.Actions.Investigators(s).ToList();
        var work = s.Projects.Where(p => !p.Finished).ToList();
        if (Kp is null && work.Count == 0) return null;
        return Ui.Panel("休整", null,
        [
            Kp is null ? null : Ui.Muted("先让时间过去，再安排每个人这几天做什么。同一段时间只能用一次。", 12),
            .. people.Where(_ => Kp is not null).Select(p =>
            {
                var free = Core.Engine.Actions.FreeDays(s, p.Id);
                return Ui.Row(Ui.Text(p.DisplayName, 14).Grow(80), Ui.Muted($"空闲 {free} 天", 12), Ui.Btn("安排", () => Arrange(p, free)).Name($"安排{p.DisplayName}休整").Enabled(free > 0));
            }),
            .. work.Select(p => Ui.Row(Ui.Text($"{people.Find(x => x.Character!.Id == p.Who)?.DisplayName}：{p.Name}　{p.Done}/{p.Need} 天", 13).Grow(140),
                Kp is null || people.Find(x => x.Character!.Id == p.Who) is not { } owner ? null : Ui.IconBtn(Icon.Delete24, $"不再继续{p.Name}", () => Act("downtime", new() { ["character"] = owner.Id, ["action"] = "drop", ["project"] = p.Id })))),
        ]);
    }

    private async Task Arrange(Seat who, int free)
    {
        var s = _t.View.State;
        var mine = s.Projects.Where(p => p.Who == who.Character!.Id && !p.Finished).ToList();
        var (what, days, name, need, skill) = ("rest", free, "", 30, "");
        var extra = new VStack { Spacing = 10 };
        void Show()
        {
            extra.Children.Clear();
            if (what != "new") return;
            extra.With(Ui.Field("做什么", Ui.Input(name, x => name = x, "例如：练习摄影、打听消息、修好怀表", 60).Name("休整做什么")), Ui.Field("一共要几天", Ui.Number(need, x => need = x, 1, 3650, "一共要几天")));
            if (_t.System == RuleSystem.Coc7) extra.With(Ui.Field("训练的技能（可以不填）", Ui.Input(skill, x => skill = x, "例如：技艺:摄影", 40).Name("训练的技能"), "完成后，结团时可以做一次成长检定"));
        }
        await Shell.Current.Dialog($"安排{who.DisplayName}", Ui.Col(12,
            Ui.Field("这几天", Ui.Select([new("rest", "休养"), .. mine.Select(p => new Option(p.Id, $"继续{p.Name}（{p.Done}/{p.Need} 天）")), new("new", "开始一件新的事")], what, x =>
            {
                what = x;
                Show();
            }).Name("这几天做什么")), extra, Ui.Field("用几天", Ui.Number(days, x => days = x, 1, Math.Max(1, free), "用几天"))), "确定", async () =>
        {
            var args = new JsonObject { ["character"] = who.Id, ["days"] = days, ["action"] = what == "rest" ? "rest" : "work" };
            if (what == "new") (args["project"], args["need"], args["skill"]) = (name, need, skill);
            else if (what != "rest") args["project"] = what;
            Shell.Current.Toast(await _host!.Session.Act("downtime", args));
        }, 460, "取消");
    }
}
