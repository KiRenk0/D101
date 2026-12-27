using AiCoc.Core.Engine;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

/// <summary>背包的数据与权限。跑团时来自 Table，角色卡页直接改卡。</summary>
/// <param name="Stash">全队公共物品；角色卡页没有</param>
/// <param name="Mates">可以转交的队友</param>
/// <param name="CanAct">能否整理这个背包</param>
/// <param name="CanEdit">能否凭空增加物品、改名称和数量</param>
internal sealed record BagSource(Character Card, Status? Status, List<BagItem> Items, List<BagItem>? Stash, IReadOnlyList<Seat> Mates, bool CanAct, bool CanEdit, Func<ItemMsg, Task> Act);

/// <summary>背包界面：负重、分类、容器、武器、现金与公共物品。</summary>
internal sealed class BagView
{
    private static readonly (BagKind Kind, string Label)[] Kinds =
    [
        (BagKind.Weapon, "武器"), (BagKind.Armor, "护甲"), (BagKind.Consumable, "消耗品"), (BagKind.Tool, "工具"), (BagKind.Document, "文件"), (BagKind.Valuable, "贵重物"), (BagKind.Other, "其他"),
    ];
    public static string Label(BagKind k) => Kinds.First(x => x.Kind == k).Label;

    private readonly VStack _top = new() { Spacing = 10 }, _list = new() { Spacing = 6 };
    private readonly ContentControl _filterHost = new() { Focusable = false };
    private readonly UiTextBox _search;
    private readonly HashSet<string> _folded = [];
    private string _kind = "";
    private BagSource? _s;

    public VStack View { get; }

    public BagView()
    {
        _search = Ui.Input("", _ => ShowList(), "查找物品").Name("查找物品");
        View = Ui.Col(12, _top, _filterHost, _search, _list);
    }

    public void Update(BagSource s)
    {
        _s = s;
        _top.Children.Clear();
        var load = Backpack.Load(s.Card, s.Items);
        if (load.Weight > 0 || load.Limit is not null) _top.With(LoadBar(load));
        if (load.Over) _top.With(Ui.Text("已经超重。程序不会自动改变数值，由主持人决定影响。", 12, color: "Danger"));
        if (s.CanEdit) _top.With(Ui.Right(Ui.Btn("添加物品", Add, icon: Icon.Add24)));

        var present = s.Items.Select(x => Backpack.KindOf(s.Card.System, x)).ToHashSet();
        if (_kind.Length > 0 && !present.Contains(Enum.Parse<BagKind>(_kind))) _kind = "";
        _filterHost.Content = present.Count < 2 ? null : Ui.Segments(Kinds.Where(k => present.Contains(k.Kind)).Select(k => new Option(k.Kind.ToString(), k.Label)).Prepend(new("", "全部")), _kind, v =>
        {
            _kind = v;
            ShowList();
        });
        _search.Visibility = s.Items.Count > 6 || _search.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        ShowList();
    }

    private static UIElement LoadBar(BagLoad load)
    {
        var text = $"负重 {Backpack.Number(load.Weight)}{(load.Limit is { } max ? $" / {Backpack.Number(max)}" : "")} {load.Unit}";
        if (load.Limit is not { } limit) return Ui.Muted($"{text}（没有设置上限）", 12);
        var part = limit > 0 ? Math.Clamp(load.Weight / limit, 0, 1) : 1;
        var fill = new Grid { Opacity = 0.35 };
        fill.ColumnDefinitions.Add(new() { Width = new(part, GridUnitType.Star) });
        fill.ColumnDefinitions.Add(new() { Width = new(1 - part, GridUnitType.Star) });
        fill.Children.Add(new Border { CornerRadius = new(3) }.Res(Border.BackgroundProperty, load.Over ? "Danger" : "Accent"));
        var label = Ui.Num(text, 12);
        label.Margin = new(7, 0, 0, 0);
        var g = new Grid { Height = 22 }.Name(text);
        g.Children.Add(new Border { CornerRadius = new(3) }.Res(Border.BackgroundProperty, "Panel2"));
        g.Children.Add(fill);
        g.Children.Add(label);
        return g;
    }

    private void ShowList()
    {
        _list.Children.Clear();
        if (_s is not { } s) return;
        var q = _search.Text.Trim();
        bool Match(BagItem x) => (_kind.Length == 0 || Backpack.KindOf(s.Card.System, x).ToString() == _kind) && (q.Length == 0 || x.Name.Contains(q) || x.Note?.Contains(q) == true);
        var shown = 0;
        foreach (var x in s.Items.Where(x => x.Inside is null))
        {
            var inner = x.Container ? s.Items.Where(y => y.Inside == x.Id).ToList() : [];
            var hits = inner.Where(Match).ToList();
            if (!Match(x) && hits.Count == 0) continue;
            shown++;
            var row = Row(x, inner);
            if (!x.Container || inner.Count == 0)
            {
                _list.With(row);
                continue;
            }
            var folded = _folded.Contains(x.Id) && q.Length == 0;
            var fold = Ui.IconBtn(folded ? Icon.ChevronRight24 : Icon.ChevronDown24, $"{(folded ? "展开" : "折叠")}{x.Name}", () =>
            {
                if (!_folded.Remove(x.Id)) _folded.Add(x.Id);
                ShowList();
                return Task.CompletedTask;
            });
            _list.With(Ui.Row(fold, row.Grow(140)));
            if (folded) continue;
            foreach (var y in hits)
            {
                var child = Row(y, []);
                child.Margin = new(28, 0, 0, 0);
                _list.With(child);
            }
        }
        if (shown == 0) _list.With(Ui.Muted(s.Items.Count == 0 ? "背包是空的。" : "没有符合条件的物品。"));
        if (q.Length > 0) return;

        var c = s.Card;
        if (c.Weapons.Count > 0 && _kind is "" or "Weapon")
            _list.With(Ui.Col(4, [Ui.Text("武器与弹药", 14, true), .. c.Weapons.Select(w =>
            {
                var max = Rules.ParseWeaponInt(w.Ammo);
                var ammo = c.System == RuleSystem.Coc7 && max > 0 ? $"弹药 {s.Status?.Ammo?.GetValueOrDefault(w.Name, max) ?? max}/{max}" : "";
                return Ui.Col(0, Ui.Text(w.Name), Ui.Muted(string.Join(" · ", new[] { c.System == RuleSystem.Coc7 ? $"{w.Skill} {w.Damage}" : Prompts.WeaponLine(c, w), w.Range, ammo }.Where(t => t.Trim().Length > 0)), 12));
            })]));
        if (_kind.Length > 0) return;
        if (c.Cash.Length > 0) _list.With(Ui.Col(4, Ui.Text("现金与资产", 14, true), Ui.Text(c.Cash)));
        if (s.Stash is not { } stash) return;
        _list.With(Ui.Text("全队公共物品", 14, true));
        if (stash.Count == 0) _list.With(Ui.Muted("还没有公共物品。点开自己的物品，可以放进来给大家用。", 12));
        foreach (var x in stash.Where(x => x.Inside is null)) _list.With(StashRow(s, x, stash));
    }

    private static string Meta(RuleSystem system, BagItem x, int inner)
    {
        var w = Backpack.WeightOf(system, x) * x.Count;
        return string.Join(" · ", new[]
        {
            x.Equipped ? "装备中" : "", Backpack.KindOf(system, x) is var k && k != BagKind.Other ? Label(k) : "",
            w > 0 ? $"{Backpack.Number(w)} {Backpack.Unit(system)}" : "", x.Container ? inner > 0 ? $"内有 {inner} 种" : "空容器" : "",
        }.Where(t => t.Length > 0));
    }

    private static VStack Summary(RuleSystem system, BagItem x, int inner) =>
        Ui.Col(0, Ui.Text(Backpack.Format(x), 14, x.Equipped), Meta(system, x, inner) is { Length: > 0 } m ? Ui.Muted(m, 12) : null, x.Note is { } n ? Ui.Text(n, 12).Story() : null);

    private FrameworkElement Row(BagItem x, List<BagItem> inner)
    {
        var s = _s!;
        var body = Summary(s.Card.System, x, inner.Count);
        return s.CanAct ? Ui.Item(body, Backpack.Format(x), () => _ = Open(x)) : Ui.Box(body, "Panel2", null, 12, 6);
    }

    private static Border StashRow(BagSource s, BagItem x, List<BagItem> stash)
    {
        var inner = stash.Where(y => y.Inside == x.Id).ToList();
        var body = Ui.Col(0, Summary(s.Card.System, x, inner.Count), inner.Count > 0 ? Ui.Muted(string.Join('、', inner.Select(Backpack.Format)), 12) : null);
        return Ui.Line(body, s.CanAct ? Ui.Btn("取走", () => HowMany($"取走{x.Name}", x, n => s.Act(new("take", x.Id, n)))).Name($"取走{x.Name}") : null,
            s.CanEdit ? Ui.IconBtn(Icon.Delete24, $"移除公共物品{x.Name}", () => HowMany($"移除{x.Name}", x, n => s.Act(new("discard", x.Id, n)))) : null);
    }

    /// <summary>只有一件时直接执行，多件时先问数量。</summary>
    private static async Task HowMany(string title, BagItem x, Func<int?, Task> run)
    {
        if (x.Count == 1)
        {
            await run(null);
            return;
        }
        var n = x.Count;
        await Shell.Current.Dialog(title, Ui.Field($"数量（共 {x.Count}）", Ui.Number(n, v => n = v, 1, x.Count, "数量")), "确定", () => run(n), 360, "取消");
    }

    private async Task Open(BagItem x)
    {
        var s = _s!;
        Action close = () => { };
        var n = x.Count;
        var secret = false;
        var to = s.Mates.FirstOrDefault()?.Id ?? "";
        var boxes = s.Items.Where(y => y.Container && y.Id != x.Id).ToList();
        async Task Do(ItemMsg m)
        {
            await s.Act(m);
            close();
        }
        var kind = Backpack.KindOf(s.Card.System, x);
        var boxId = x.Inside ?? "";
        await Shell.Current.Dialog(x.Name, Ui.Col(14,
            Ui.Muted(string.Join(" · ", new[] { $"共 {x.Count} 件", Meta(s.Card.System, x, s.Items.Count(y => y.Inside == x.Id)) }.Where(t => t.Length > 0))),
            x.Note is { } note ? Ui.Text(note).Story() : null,
            x.Count > 1 ? Ui.Field("数量", Ui.Number(n, v => n = v, 1, x.Count, "操作数量"), "转交、放入公共物品、丢弃和存放时使用这个数量") : null,
            Ui.Row(
                s.Stash is null ? null : Ui.Btn(kind == BagKind.Consumable ? "使用一份" : "使用", () => Do(new("use", x.Id)), Look.Primary),
                Ui.Btn(x.Equipped ? "收起" : "装备", () => Do(new(x.Equipped ? "unequip" : "equip", x.Id))),
                s.Stash is null ? null : Ui.Btn("放入公共物品", () => Do(new("stash", x.Id, n))),
                Ui.Btn("丢弃", async () =>
                {
                    if (await Shell.Current.Confirm($"丢弃 {Backpack.Format(x with { Count = n })}？", x.Container && s.Items.Any(y => y.Inside == x.Id) ? "容器里的东西也会一起丢掉。" : "", "丢弃", true)) await Do(new("drop", x.Id, n));
                }, Look.Danger)),
            s.Mates.Count == 0 ? null : Ui.Panel("转交给队友", null,
                Ui.Row(Ui.Select(s.Mates.Select(m => new Option(m.Id, m.DisplayName)), to, v => to = v).Name("转交给").Grow(120), Ui.Btn("转交", () => Do(new("give", x.Id, n, to, Secret: secret)), Look.Primary)),
                Ui.Check("只让双方知道", secret, v => secret = v)),
            x.Container || boxes.Count == 0 ? null : Ui.Panel("存放位置", null,
                Ui.Row(Ui.Select(boxes.Select(b => new Option(b.Id, b.Name)).Prepend(new("", "不放进容器")), boxId, v => boxId = v).Name("存放位置").Grow(120), Ui.Btn("移动", () => Do(new("store", x.Id, n, Container: boxId))))),
            Ui.Btn("编辑物品", async () =>
            {
                close();
                await Edit(x);
            }, icon: Icon.Edit24)), width: 480, opened: c => close = c);
    }

    private async Task Add()
    {
        var name = "";
        var n = 1;
        await Shell.Current.Dialog("添加物品", Ui.Col(12, Ui.Field("名称", Ui.Input(name, v => name = v, "例如：急救包", 200)), Ui.Field("数量", Ui.Number(n, v => n = v, 1, Backpack.MaxCount, "数量"))), "添加", async () =>
        {
            if (name.Trim().Length == 0) throw new CocException("请填写物品名称");
            await _s!.Act(new("add", name.Trim(), n > 1 ? n : null));
        }, 420, "取消");
    }

    private async Task Edit(BagItem x)
    {
        var s = _s!;
        var next = x;
        static string Show(double? v) => v is { } n ? Backpack.Number(n) : "";
        string weight = Show(x.Weight), capacity = Show(x.Capacity);
        static double? Read(string raw, string what)
        {
            var t = raw.Trim();
            if (t.Length == 0) return null;
            return double.TryParse(t, System.Globalization.CultureInfo.InvariantCulture, out var v) && v is >= 0 and <= 9999 ? v : throw new CocException($"{what}应为 0–9999 的数字");
        }
        var guess = Backpack.Known(s.Card.System, x.Name)?.Weight;
        var unit = Backpack.Unit(s.Card.System);
        await Shell.Current.Dialog($"编辑{x.Name}", Ui.Col(12,
            s.CanEdit ? Ui.Fields(Ui.Field("名称", Ui.Input(x.Name, v => next = next with { Name = v.Trim() }, max: 200)), Ui.Field("数量", Ui.Number(x.Count, v => next = next with { Count = v }, 1, Backpack.MaxCount, "数量"))) : null,
            Ui.Fields(
                Ui.Field("分类", Ui.Select(Kinds.Select(k => new Option(k.Kind.ToString(), k.Label)), Backpack.KindOf(s.Card.System, x).ToString(), v => next = next with { Kind = Enum.Parse<BagKind>(v) })),
                Ui.Field($"单件重量（{unit}）", Ui.Input(weight, v => weight = v, guess is { } g ? $"留空按 {Backpack.Number(g)} 计" : "留空不计", 8))),
            Ui.Field("说明", Ui.Input(x.Note ?? "", v => next = next with { Note = v.Trim() is { Length: > 0 } t ? t : null }, "来历、效果或剩余次数", 500, true)),
            Ui.Check("可以装别的东西（容器）", x.Container, v => next = next with { Container = v }),
            Ui.Field($"容器容量（{unit}）", Ui.Input(capacity, v => capacity = v, "留空表示不限", 8))), "保存",
            () => s.Act(new("edit", x.Id, Detail: next with { Weight = Read(weight, "重量"), Capacity = Read(capacity, "容量") })), 480, "取消");
    }
}

/// <summary>跑团页的“背包”栏。</summary>
public sealed class BagPanel : SidePanel
{
    private readonly Table _t;
    private readonly ContentControl _who = new() { Focusable = false };
    private readonly BagView _bag = new();
    private readonly VStack _empty = new();
    private string _seat = "";

    public override UIElement View { get; }

    public BagPanel(Table t)
    {
        _t = t;
        View = Pad(Ui.Col(12, _who, _empty, _bag.View));
    }

    /// <summary>从角色页打开时指定看谁的背包。</summary>
    public void Show(string seatId) => _seat = seatId;

    public override void Update(View v)
    {
        var seats = v.State.Seats.Where(s => s.Character is not null && (_t is HostTable || _t.Mine.Contains(s.Id))).OrderBy(s => _t.Mine.Contains(s.Id) ? 0 : 1).ToList();
        var seat = seats.Find(s => s.Id == _seat) ?? seats.FirstOrDefault();
        _empty.Children.Clear();
        _bag.View.Visibility = seat is null ? Visibility.Collapsed : Visibility.Visible;
        _who.Content = seats.Count < 2 ? null : Ui.Select(seats.Select(s => new Option(s.Id, s.DisplayName)), seat!.Id, id =>
        {
            _seat = id;
            Update(_t.View);
        }).Name("选择背包");
        if (seat is null)
        {
            _empty.With(Ui.Muted("没有可以查看的背包。"));
            foreach (var x in v.State.Stash) _empty.With(Ui.Text(Backpack.Format(x)));
            return;
        }
        var st = v.State.Status[seat.Id];
        var host = _t is HostTable;
        _bag.Update(new(seat.Character!, st, st.Held, v.State.Stash, [.. v.State.Seats.Where(s => s.Character is not null && s.Id != seat.Id)], host || _t.Mine.Contains(seat.Id), host, m => _t.Item(seat.Id, m)));
    }
}

/// <summary>角色卡的背包页，改动立即保存。</summary>
public sealed class CardBagPage(string id) : PageView
{
    private readonly BagView _bag = new();

    public override string Title => "背包";
    public override string Subtitle => S.Store.Character(id)?.Name ?? "";
    public override string Section => "characters";

    public override void Refresh()
    {
        var c = S.Store.Character(id) ?? throw new CocException("这张角色卡已被删除");
        Content = Ui.Col(16, Ui.Panel("负重上限", null, Limit(c)), Ui.Panel(null, null, _bag.View));
        Show(c);
    }

    private void Show(Character c) => _bag.Update(new(c, null, c.Held, null, [], true, true, m =>
    {
        // 以存好的卡为准，避免连续操作时用到旧内容
        var next = Core.Engine.Actions.MoveOnCard(S.Store.Character(id) ?? throw new CocException("这张角色卡已被删除"), m).Validated();
        S.Store.Save(next);
        Show(next);
        return Task.CompletedTask;
    }));

    private Flow Limit(Character c)
    {
        var raw = c.CarryMax is { } v ? Backpack.Number(v) : "";
        var auto = Backpack.Load(c with { CarryMax = null }, []).Limit;
        return Ui.Row(Ui.Input(raw, x => raw = x, auto is { } a ? $"留空按力量计算：{Backpack.Number(a)}" : "留空表示不限", 8).Name("负重上限").Grow(160), Ui.Muted(Backpack.Unit(c.System)), Ui.Btn("保存上限", () =>
        {
            double? max = raw.Trim().Length == 0 ? null : double.TryParse(raw.Trim(), System.Globalization.CultureInfo.InvariantCulture, out var n) && n is >= 0 and <= 99999 ? n : throw new CocException("负重上限应为 0–99999 的数字");
            var next = (S.Store.Character(id) ?? throw new CocException("这张角色卡已被删除")) with { CarryMax = max };
            S.Store.Save(next);
            Show(next);
            Shell.Toast("已保存");
        }));
    }
}
