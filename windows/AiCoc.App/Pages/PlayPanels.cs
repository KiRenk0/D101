using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Windows.Threading;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Net;
using QRCoder;

namespace AiCoc.App.Pages;

/// <summary>右侧栏的一页。View 只建一次，Update 刷新内容，这样不会打断正在输入的文字。</summary>
public abstract class SidePanel
{
    public abstract UIElement View { get; }
    public abstract void Update(View v);

    protected static ScrollViewer Pad(VStack body)
    {
        body.Margin = new(14, 4, 14, 20);
        return Ui.Scroll(body);
    }
}

public sealed class SheetPanel : SidePanel
{
    private readonly Table _t;
    private readonly Action<string> _openBag;
    private readonly ContentControl _who = new() { Focusable = false };
    private readonly VStack _top = new() { Spacing = 10 }, _bottom = new() { Spacing = 8 };
    private readonly UiTextBox _search;
    private string _seat = "";

    public override UIElement View { get; }

    /// <param name="openBag">打开某个座位的背包</param>
    public SheetPanel(Table t, Action<string> openBag)
    {
        _t = t;
        _openBag = openBag;
        _search = Ui.Input("", _ => ShowSkills(_t.View), "查找技能").Name("查找技能");
        View = Pad(Ui.Col(12, _who, _top, _search, _bottom));
    }

    private List<Seat> Seats(View v)
    {
        var all = v.State.Seats.Where(s => s.Character is not null && (_t is HostTable || _t.IsKp || _t.Mine.Contains(s.Id))).ToList();
        return [.. all.OrderBy(s => _t.Mine.Contains(s.Id) ? 0 : 1)];
    }
    private Seat? Current(View v) => Seats(v) is { Count: > 0 } all ? all.Find(s => s.Id == _seat) ?? all[0] : null;

    private async Task Roll(Seat seat, string skill)
    {
        if (await Shell.Current.Confirm($"为{seat.DisplayName}进行{skill}检定？", "通常由 KP 要求检定，主动检定的结果 KP 也会看到。", "发起检定")) await _t.Check(seat.Id, skill);
    }

    private UiButton Stat(Seat seat, string label, int value, string foot)
    {
        var b = Ui.Btn("", () => Roll(seat, label)).Name($"{label} {value}");
        b.HorizontalAlignment = HorizontalAlignment.Stretch;
        b.Padding = new(4, 6, 4, 6);
        var body = Ui.Col(0, Ui.Text(label, 12), Ui.Num(value.ToString(), 17, true), Ui.Muted(foot, 11));
        foreach (TextBlock x in body.Children) x.TextAlignment = TextAlignment.Center;
        b.Content = body;
        return b;
    }

    public override void Update(View v)
    {
        _top.Children.Clear();
        var seats = Seats(v);
        if (Current(v) is not { } seat)
        {
            _top.Children.Add(Ui.Muted("没有可以查看的角色卡。"));
            _search.Visibility = Visibility.Collapsed;
            _bottom.Children.Clear();
            return;
        }
        _search.Visibility = Visibility.Visible;
        _who.Content = seats.Count < 2 ? null : Ui.Select(seats.Select(s => new Option(s.Id, s.DisplayName)), seat.Id, id =>
        {
            _seat = id;
            Update(_t.View);
        }).Name("选择角色");
        var c = seat.Character!;
        var st = v.State.Status[seat.Id];
        if (c.Rpg is not null)
        {
            RpgSheetView.Top(_top, _t, seat, st);
            if (_t is HostTable ht) _top.With(Ui.Btn("修正数值", () => PlayDialogs.CorrectStatus(ht, seat), icon: Icon.Edit24).Enabled(!_t.Busy));
            ShowSkills(v);
            return;
        }
        var d = c.Derived;
        _top.With(
            Ui.Col(0, Ui.Head(c.Name, 18), Ui.Muted(string.Join(" · ", new[] { c.Occupation, $"{c.Age} 岁" }.Where(x => x.Length > 0)))),
            new Columns { MinColumn = 74, Spacing = 6 }.With([
                Ui.StatBox("生命", Ui.Num(st.Hp.ToString(), 17, true), Ui.Muted($"/ {d.HpMax}", 11)), Ui.StatBox("理智", Ui.Num(st.San.ToString(), 17, true), Ui.Muted($"/ {c.SanMax}", 11)),
                Ui.StatBox("魔法", Ui.Num(st.Mp.ToString(), 17, true), Ui.Muted($"/ {d.MpMax}", 11)), Stat(seat, "幸运", st.Luck, "检定"),
                .. Attrs.All.Select(k => Stat(seat, Rules.Name(k), c.Attrs[k], $"{c.Attrs[k] / 2}/{c.Attrs[k] / 5}")),
            ]),
            Ui.Muted($"移动 {d.Mov}　体格 {d.Build}　伤害加值 {d.Db}{(Prompts.Flags(st).Any() ? $"\n{string.Join('、', Prompts.Flags(st))}" : "")}"));
        if (_t is HostTable h) _top.With(Ui.Btn("修正数值", () => PlayDialogs.CorrectStatus(h, seat), icon: Icon.Edit24).Enabled(!_t.Busy));
        ShowSkills(v);
    }

    /// <summary>角色页只留一行摘要，细节在“背包”栏。</summary>
    private Border BagLine(Seat seat, Status st)
    {
        var load = Backpack.Load(seat.Character!, st.Held);
        return Ui.Line(Ui.Col(0, Ui.Text("物品", 14, true), Ui.Muted($"{(st.Items.Count > 0 ? $"{st.Items.Count} 种" : "没有物品")}{(load.Over ? "，已超重" : "")}", 12)), Ui.Btn("打开背包", () => _openBag(seat.Id), icon: Icon.Backpack24));
    }

    private void ShowSkills(View v)
    {
        _bottom.Children.Clear();
        if (Current(v) is not { } seat) return;
        var c = seat.Character!;
        var st = v.State.Status[seat.Id];
        var q = _search.Text.Trim();
        if (c.Rpg is not null)
        {
            RpgSheetView.Bottom(_bottom, _t, seat, st, q, BagLine(seat, st));
            return;
        }
        var names = c.Skills.Keys.Concat(st.Skills.Keys).Concat(q.Length > 0 ? Skills.All : []).Distinct().Where(n => n.Contains(q))
            .Select(n => (Name: n, Sheet.Resolve(c, n, st).Value)).OrderByDescending(x => x.Value);
        var pins = _t.PinnedSkills(c.Id);
        foreach (var (name, value) in names)
        {
            var pinned = pins.Contains(name);
            var b = Ui.Btn("", () => Roll(seat, name), Look.Transparent).Name($"{name} {value}");
            b.HorizontalAlignment = HorizontalAlignment.Stretch;
            b.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            b.Padding = new(8, 4, 8, 4);
            b.Content = Ui.Row(Ui.Text(st.Ticked.Contains(name) ? $"{name} ✓" : name).Grow(80), Ui.Num(value.ToString(), 14, true), Ui.Muted($"{value / 2}/{value / 5}", 12));
            var pin = Ui.IconBtn(pinned ? Icon.PinOff24 : Icon.Pin24, pinned ? $"取消固定 {name}" : $"固定 {name} 到输入框上方", () => { _t.TogglePin(c.Id, name); return Task.CompletedTask; });
            pin.Name($"固定 {name}");
            _bottom.Children.Add(Ui.Row(b.Grow(120), pin));
        }
        if (q.Length > 0) return;
        _bottom.Children.Add(Ui.Muted("未列出的技能按初始值计算，搜索可以找到全部技能。✓ 表示本局成功用过，结团时可以成长。点图钉可固定到输入框上方。", 12));
        if (c.Weapons.Count > 0)
            _bottom.Children.Add(Ui.Col(4, [Ui.Text("武器", 14, true), .. c.Weapons.Select(w =>
            {
                var maxAmmo = Rules.ParseWeaponInt(w.Ammo);
                var ammoNote = maxAmmo > 0 ? $"弹药 {st.Ammo?.GetValueOrDefault(w.Name, maxAmmo) ?? maxAmmo}/{maxAmmo}" : "";
                return Ui.Col(0, Ui.Text(w.Name), Ui.Muted(string.Join(" · ", new[] { w.Skill, w.Damage, w.Range, ammoNote }.Where(x => x.Length > 0)), 12));
            })]));
        _bottom.Children.Add(BagLine(seat, st));
        if (c.Backstory.Length > 0) _bottom.Children.Add(Ui.Col(4, Ui.Text("背景", 14, true), Ui.Text(c.Backstory, 13).Story()));
    }
}

public sealed class CluesPanel : SidePanel
{
    private readonly Table _t;
    private readonly VStack _body = new() { Spacing = 10 };
    public override UIElement View { get; }

    public CluesPanel(Table t)
    {
        _t = t;
        View = Pad(_body);
    }

    public override void Update(View v)
    {
        _body.Children.Clear();
        var shared = !_t.IsKp && _t.Mine.Count > 1;
        if (_t is HostTable ht)
            _body.Children.Add(Ui.Right(Ui.Btn("发手书", () => PlayDialogs.SendHandout(ht), Look.Primary, Icon.Image24).Enabled(!_t.Busy)));
        if (v.State.Handouts.Count > 0)
        {
            _body.Children.Add(Ui.Text("手书", 14, true));
            foreach (var h in v.State.Handouts)
            {
                if (shared && !h.Vis.IsPublic)
                {
                    _body.Children.Add(Ui.Note(Ui.Muted("有一份私人手书，请在对话中由本人查看。")));
                    continue;
                }
                var img = Ui.DecodeDataUrl(h.Image) is { } bmp ? new Image { Source = bmp, MaxHeight = 160, Stretch = Stretch.Uniform, Cursor = System.Windows.Input.Cursors.Hand } : null;
                if (img is not null) img.MouseLeftButtonUp += (_, _) => _ = PlayDialogs.ViewHandout(h);
                _body.Children.Add(Ui.Note(Ui.Col(6, Ui.Head(h.Title, 15), img, h.Caption.Length > 0 ? Ui.Text(h.Caption, 13).Story() : null,
                    _t.IsKp && !h.Vis.IsPublic ? Ui.Muted("并非所有人可见", 12) : null)));
            }
        }
        if (v.State.Clues.Count > 0 && v.State.Handouts.Count > 0) _body.Children.Add(Ui.Text("线索", 14, true));
        if (v.State.Clues.Count == 0 && v.State.Handouts.Count == 0) _body.Children.Add(Ui.Muted("还没有发现线索或收到手书。"));
        foreach (var c in v.State.Clues)
            _body.Children.Add(shared && !c.Vis.IsPublic ? Ui.Note(Ui.Muted("有一条私人线索，请在对话中由本人查看。")) : Ui.Note(Ui.Col(4, Ui.Head(c.Title, 15), Ui.Text(c.Text).Story(),
                _t.IsKp && !c.Vis.IsPublic ? Ui.Muted("并非所有人可见", 12) : null)));
    }
}

/// <summary>人物与地点目录：自动从可见记录提取，可加私人备注与手动条目。</summary>
public sealed class WorldPanel : SidePanel
{
    private readonly Table _t;
    private readonly Action<string> _find;
    private readonly VStack _body = new() { Spacing = 10 };
    public override UIElement View { get; }

    public WorldPanel(Table t, Action<string> find)
    {
        _t = t;
        _find = find;
        View = Pad(_body);
    }

    public override void Update(View v)
    {
        _body.Children.Clear();
        // 共用屏幕时只列大家都知道的
        var items = WorldDirectory.Build(_t.Shared ? _t.PublicView().State : v.State, _t.WorldNotes);
        _body.Children.Add(Ui.Row(Ui.Muted("自动从可见记录整理", 12).Grow(100), Ui.Btn("添加记录", () => Edit(null, "npc"), icon: Icon.Add24)));
        if (items.Count == 0)
        {
            _body.Children.Add(Ui.Muted("还没有登场的人物或地点。"));
            return;
        }
        void Group(string label, string kind)
        {
            var list = items.Where(x => x.Kind == kind).ToList();
            if (list.Count == 0) return;
            _body.Children.Add(Ui.Text($"{label}（{list.Count}）", 14, true));
            foreach (var it in list)
            {
                var meta = it.Custom ? "手动记录" : $"{it.Summary} · 出现 {it.Count} 次";
                var btns = Ui.Row(
                    Ui.Btn("备注", () => Edit(it.Name, kind, it.Note)),
                    it.Custom ? null : Ui.Btn("查找", () => _find(it.Name)),
                    it.Custom ? Ui.IconBtn(Icon.Delete24, $"删除{it.Name}", () =>
                    {
                        var cur = _t.WorldNotes;
                        var next = kind == "npc"
                            ? cur with { Npcs = cur.Npcs.Where(p => p.Key != it.Name).ToDictionary() }
                            : cur with { Places = cur.Places.Where(p => p.Key != it.Name).ToDictionary() };
                        _t.WorldNotes = next;
                        Update(_t.View);
                        return Task.CompletedTask;
                    }) : null);
                _body.Children.Add(Ui.Box(Ui.Col(4, Ui.Head(it.Name, 15), Ui.Muted(meta, 12), it.Note.Length > 0 ? Ui.Text(it.Note, 13).Story() : null, btns), "Panel2", null, 12, 6));
            }
        }
        Group("人物", "npc");
        Group("地点", "place");
    }

    private async Task Edit(string? initialName, string kind, string initialNote = "")
    {
        var name = initialName ?? "";
        var note = initialNote;
        var curKind = kind;
        await Shell.Current.Dialog(initialName is null ? "添加人物或地点" : $"备注：{initialName}", Ui.Col(12,
            initialName is null ? Ui.Field("类型", Ui.Segments([new("npc", "人物"), new("place", "地点")], curKind, k => curKind = k)) : null,
            initialName is null ? Ui.Field("名称", Ui.Input(name, v => name = v, max: 60)) : null,
            Ui.Field("备注", Ui.Input(note, v => note = v, "仅保存在本机", 1000, true))),
            "保存", () =>
            {
                var n = name.Trim();
                if (n.Length == 0) throw new CocException("请填写名称");
                var cur = _t.WorldNotes;
                if (curKind == "npc")
                {
                    var d = new Dictionary<string, string>(cur.Npcs);
                    if (note.Trim().Length == 0 && initialName is not null) d.Remove(n);
                    else d[n] = note.Trim();
                    _t.WorldNotes = cur with { Npcs = d };
                }
                else
                {
                    var d = new Dictionary<string, string>(cur.Places);
                    if (note.Trim().Length == 0 && initialName is not null) d.Remove(n);
                    else d[n] = note.Trim();
                    _t.WorldNotes = cur with { Places = d };
                }
                Update(_t.View);
                return Task.CompletedTask;
            }, 460, "取消");
    }
}

/// <summary>共同回忆：只列看得到的，可以核对、修改和删除。</summary>
public sealed class MemoryPanel : SidePanel
{
    private readonly Table _t;
    private readonly Action<string> _jump;
    private readonly VStack _body = new() { Spacing = 10 };
    public override UIElement View { get; }

    public MemoryPanel(Table t, Action<string> jump)
    {
        (_t, _jump) = (t, jump);
        View = Pad(_body);
    }

    /// <summary>以谁的身份核对：KP，或在场的本机玩家</summary>
    private string? As(MemoryEvent e) => _t.IsKp ? Seat.KpId : _t.Mine.FirstOrDefault(e.Vis.CanSee);

    public override void Update(View v)
    {
        _body.Children.Clear();
        var s = v.State;
        var me = _t.IsKp ? Seat.KpId : _t.Mine.FirstOrDefault(id => s.Seats.Find(x => x.Id == id)?.Character is not null);
        _body.Children.Add(Ui.Row(Ui.Muted("已经知道的目标、传闻，以及承诺、恩怨和大家都记得的笑话。只有在场的人知道，AI 同伴会据此说话。结团时可以存进战役。", 12).Grow(120),
            me is null ? null : Ui.Btn("记一条", () => Edit(me, null), icon: Icon.Add24)));
        // 共用屏幕时，只有一部分人知道的不直接显示
        var hidden = _t.Shared ? s.Memories.Where(e => !_t.Mine.All(e.Vis.CanSee)).ToList() : [];
        var shown = s.Memories.Except(hidden).OrderBy(e => !Memories.Journal(e.Memory.Kind)).ThenBy(e => e.Memory.Closed).ToList();
        for (var i = 0; i < shown.Count; i++)
        {
            var (e, m) = (shown[i], shown[i].Memory);
            var journal = Memories.Journal(m.Kind);
            if (i == 0 || Memories.Journal(shown[i - 1].Memory.Kind) != journal) _body.Children.Add(Ui.Text(journal ? "目标与传闻" : "共同回忆", 14, true));
            _body.Children.Add(Ui.Box(Ui.Col(4,
                Ui.Row(Ui.Text(Memories.Name(m.Kind), 13, true, m.Closed ? "Muted" : "Accent"), m.Closed ? Ui.Muted("已了结", 12) : null),
                Ui.Text(m.Text, 14).Story(), m.Due is { Length: > 0 } due ? Ui.Text($"期限：{due}", 13, color: m.Closed ? "Muted" : "Mark") : null, Ui.Muted($"在场：{string.Join('、', m.Names)}", 12),
                As(e) is not { } who ? null : Ui.Row(
                    m.EventId is { } from && s.Events.Any(x => x.Id == from) ? Ui.Btn("看原文", () => _jump(from)) : null,
                    Ui.Btn(m.Closed ? "还没完" : "了结", () => _t.Memory(who, new(m.Closed ? "reopen" : "close", m.Id))),
                    Ui.Btn("修改", () => Edit(who, m)),
                    Ui.IconBtn(Icon.Delete24, $"删掉回忆：{m.Text}", async () =>
                    {
                        if (await Shell.Current.Confirm("删掉这条回忆？", "之后谁都不会再提起它，存进战役的也会一并去掉。", "删掉", true)) await _t.Memory(who, new("remove", m.Id));
                    }))), "Panel2", null, 12, 6));
        }
        if (s.Memories.Count == 0) _body.Children.Add(Ui.Muted("还没有值得记住的事。"));
        if (s.Standings.Any(x => x.Item.Shown))
            _body.With([Ui.Text("看得出的态度", 14, true), .. s.Standings.Where(x => x.Item.Shown).Select(x => Ui.Text(Ledger.Line(x.Item), 13))]);
        if (hidden.Count > 0) _body.Children.Add(Ui.Muted($"另有 {hidden.Count} 条只有部分人知道，共用屏幕时不显示。", 12));
    }

    private async Task Edit(string who, Memory? old)
    {
        var s = _t.View.State;
        var people = Core.Engine.Actions.Investigators(s).ToList();
        var kind = old?.Kind ?? MemoryKind.Promise;
        var text = old?.Text ?? "";
        var due = old?.Due ?? "";
        var days = 0;
        var present = people.Where(p => old is null ? s.Together(who == Seat.KpId ? people[0].Id : who, p.Id) : old.Who.Contains(p.Character!.Id)).Select(p => p.Id).ToHashSet();
        await Shell.Current.Dialog(old is null ? "记一条回忆" : "修改回忆", Ui.Col(12,
        [
            Ui.Field("类型", Ui.Select(Enum.GetValues<MemoryKind>().Select(k => new Option(k.ToString(), Memories.Name(k))), kind.ToString(), v => kind = Enum.Parse<MemoryKind>(v)).Name("回忆类型")),
            Ui.Field("内容", Ui.Input(text, v => text = v, "例如：答应沈医生替他保密", Memories.MaxText, true).Name("回忆内容")),
            Ui.Field("期限（可以不填）", Ui.Input(due, v => due = v, "用故事里的时间写，例如：周五天亮前", 40).Name("期限")),
            Ui.Field("或者几天之内", Ui.Number(days, v => days = v, 0, 3650, "几天之内"), "从现在算起，过期后会提醒主持人；0 为不计时"),
            Ui.Text("当时谁在场", 14, true),
            .. people.Select(p => Ui.Check(p.DisplayName, present.Contains(p.Id), on => _ = on ? present.Add(p.Id) : present.Remove(p.Id))),
        ]), "保存", () => _t.Memory(who, new(old is null ? "add" : "edit", old?.Id, kind, text.Trim(), [.. people.Select(p => p.Id).Where(present.Contains)], due.Trim(), days > 0 ? days : null)), 460, "取消");
    }
}

/// <summary>每局一份的私人笔记，停顿后自动保存到本机。</summary>
public sealed class NotesPanel : SidePanel
{
    private readonly Table _t;
    private readonly UiTextBox _box;
    private readonly TextBlock _status;
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromMilliseconds(800) };
    private string _saved;

    public override UIElement View { get; }

    public NotesPanel(Table t)
    {
        _t = t;
        _saved = t.Notes;
        _status = Ui.Muted(_saved.Length > 0 ? "已自动保存" : "仅自己可见，不会发给模型或其他玩家", 12);
        _box = Ui.Input(_saved, _ =>
        {
            _status.Text = "正在保存…";
            _timer.Stop();
            _timer.Start();
        }, "随手记下怀疑、人名、推理或待办…", 30000, true).Name("私人笔记").Story();
        _box.MaxHeight = double.PositiveInfinity;
        _box.VerticalAlignment = VerticalAlignment.Stretch;
        _timer.Tick += (_, _) => Flush();
        var g = new Grid { Margin = new(14, 4, 14, 14) };
        g.RowDefinitions.Add(new());
        g.RowDefinitions.Add(new() { Height = GridLength.Auto });
        Grid.SetRow(_box, 0);
        Grid.SetRow(_status, 1);
        _status.Margin = new(2, 6, 0, 0);
        g.Children.Add(_box);
        g.Children.Add(_status);
        View = g;
    }

    public void Flush()
    {
        _timer.Stop();
        var cur = _box.Text;
        if (cur == _saved) return;
        _t.Notes = cur;
        _saved = cur;
        _status.Text = "已自动保存";
    }

    public override void Update(View v) { }
}

public sealed class ModulePanel : SidePanel
{
    private readonly HostTable _t;
    private readonly VStack _index = new() { Spacing = 6, Margin = new(0, 8, 0, 8) };
    private readonly UiTextBox _text, _search;
    private string _shown = "", _libSig = "";

    public override UIElement View { get; }

    public ModulePanel(HostTable t)
    {
        _t = t;
        _text = Ui.Input("", _ => { }, multiline: true).Name("模组正文").Story();
        _text.IsReadOnly = true;
        _text.MaxHeight = double.PositiveInfinity;
        _text.VerticalAlignment = VerticalAlignment.Stretch;
        _search = Ui.Input("", q => ShowSearch(q), "在模组和资料里查找").Name("查找模组");
        var g = new Grid { Margin = new(14, 4, 14, 14) };
        g.RowDefinitions.Add(new() { Height = GridLength.Auto });
        g.RowDefinitions.Add(new() { Height = GridLength.Auto });
        g.RowDefinitions.Add(new());
        foreach (var (e, row) in new (UIElement, int)[] { (_search, 0), (_index, 1), (_text, 2) })
        {
            Grid.SetRow(e, row);
            g.Children.Add(e);
        }
        View = g;
        Rebuild();
    }

    private void Rebuild()
    {
        var m = _t.Library.Module;
        var rules = _t.Library.Rules.Select(r => r.Book).ToList();
        _libSig = $"{m?.Id}|{string.Join(',', rules.Select(r => r.Id))}";
        _shown = m?.Text ?? "这一局没有模组。";
        _search.PlaceholderText = rules.Count > 0 ? "在模组、规则书和资料里查找" : "在模组和资料里查找";
        _index.Children.Clear();
        if (rules.Count > 0)
            _index.Children.Add(Ui.Field("显示", Ui.Select(rules.Select(b => new Option(b.Id, $"规则书《{b.Title}》")).Prepend(new("", "模组")), "", v =>
            {
                _shown = rules.Find(b => b.Id == v) is not { } b ? m?.Text ?? "这一局没有模组。"
                    : string.Join("\n\n", new[] { b.Sheet?.ToText() ?? "", string.Join("\n\n", Library.RuleChunks(b).Select(c => c.Heading.Length > 0 ? $"# {c.Heading}\n{c.Text}" : c.Text)) }.Where(x => x.Length > 0));
                _text.Text = _shown;
            })));
        if (m?.Index is { } x)
            foreach (var (label, items) in new[] { ("场景", x.Scenes), ("人物", x.Npcs), ("线索", x.Clues) })
                if (items.Count > 0) _index.Children.Add(Ui.LazyFold($"{label}（{items.Count}）", () => Ui.Col(6, items.Select(UIElement? (i) => Ui.Col(0, Ui.Row(Ui.Btn(i.Name, () => _search.Text = i.Name)), Ui.Muted(i.Note))))));
        ShowSearch(_search.Text);
    }

    private void ShowSearch(string q)
    {
        var on = q.Trim().Length > 0;
        _index.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        _text.Text = !on ? _shown
            : string.Join("\n\n———\n\n", new[] { _t.Library.SearchModule(q, 6), _t.Library.SearchRules(q, 4), _t.Library.SearchLore(q, 3) }.Where(x => x.Length > 0)) is { Length: > 0 } r ? r : "没有找到";
    }

    public override void Update(View v)
    {
        var sig = $"{_t.Library.Module?.Id}|{string.Join(',', _t.Library.Rules.Select(r => r.Book.Id))}";
        if (sig != _libSig) Rebuild();
    }
}

/// <summary>座位管理：换卡、添加、离场、在 AI 与真人之间切换。</summary>
public sealed class SeatsPanel : SidePanel
{
    private readonly HostTable _t;
    private readonly VStack _body = new() { Spacing = 10 };
    public override UIElement View { get; }

    public SeatsPanel(HostTable t)
    {
        _t = t;
        View = Pad(_body);
    }

    public override void Update(View v)
    {
        _body.Children.Clear();
        var s = _t.Session.State;
        var kp = s.Seats.Find(x => x.Id == Seat.KpId);
        var kpCtrl = kp?.Control == SeatControl.Ai ? "Ai" : "Local";
        _body.Children.Add(Ui.Panel("主持人（KP）", null,
            Ui.Segments([new("Ai", "AI 主持"), new("Local", "真人主持")], kpCtrl, val =>
            {
                _ = Ui.Attempt(() => _t.SetKpControl(Enum.Parse<SeatControl>(val)));
            }),
            Ui.Muted("切换后下一轮生效。", 12)));

        var players = s.Seats.Where(x => x.Id != Seat.KpId).ToList();
        _body.Children.Add(Ui.Row(Ui.Text($"角色座位（{players.Count}/8）", 14, true).Grow(120),
            Ui.Btn("添加座位", () => PlayDialogs.AddSeat(_t), icon: Icon.Add24).Enabled(!_t.Busy && players.Count < 8)));

        foreach (var seat in players)
        {
            var ctrlLabel = seat.Control switch { SeatControl.Ai => "AI", SeatControl.Remote => "局域网玩家", _ => "本机玩家" };
            var flags = seat.Character is not null && s.Status.TryGetValue(seat.Id, out var st) ? string.Join(" · ", Prompts.Flags(st)) : "";
            UIElement head = seat.Character is { } c
                ? Ui.Row(Ui.Avatar(c, 36), Ui.Col(2, Ui.Text(c.Name, 14, true), Ui.Muted($"{ctrlLabel} · {seat.Name}", 12), flags.Length > 0 ? Ui.Text(flags, 12, color: "Danger") : null).Grow(100))
                : Ui.Col(2, Ui.Text(seat.Name, 14, true), Ui.Muted($"{ctrlLabel} · 等待自带角色卡", 12));
            var controls = Ui.Row(
                Ui.Segments([new("Local", "本机"), new("Ai", "AI"), new("Remote", "局域网")], seat.Control.ToString(), val =>
                {
                    var next = Enum.Parse<SeatControl>(val);
                    if (next == seat.Control) return;
                    _ = Ui.Attempt(() => _t.UpdateSeat(seat.Id, next, seat.Name, seat.Character));
                }),
                Ui.Btn(seat.Character is null ? "选卡" : "换卡", () => PlayDialogs.EditSeat(_t, seat)).Enabled(!_t.Busy),
                Ui.Btn("改称呼", () => PlayDialogs.RenameSeat(_t, seat)).Enabled(!_t.Busy),
                Ui.Btn("离场", async () =>
                {
                    if (!await Shell.Current.Confirm($"让“{seat.DisplayName}”离场？", "这个座位会从当前行动队列移除，已经发生的历史记录保留。", "离场", true)) return;
                    await _t.RemoveSeat(seat.Id);
                }, Look.Danger).Enabled(!_t.Busy));
            _body.Children.Add(Ui.Box(Ui.Col(8, head, controls), "Panel2", null, 12, 6));
        }
    }
}

/// <summary>只有真人 KP 能看到的 AI 助理。</summary>
public sealed class HelperPanel : SidePanel
{
    private readonly HostTable _t;
    private readonly VStack _talk = new() { Spacing = 8 };
    private readonly UiButton _ask;
    private int _shown = -1;
    private TextBlock? _live;

    public override UIElement View { get; }

    public HelperPanel(HostTable t)
    {
        _t = t;
        var q = Ui.Input("", _ => { }, "例如：玩家要撬锁进镇公所，会遇到谁？", 2000, true).Name("向助理提问");
        q.MinHeight = 64;
        _ask = Ui.Btn("提问", async () =>
        {
            var text = q.Text;
            if (text.Trim().Length == 0) return;
            q.Text = "";
            await _t.Ask(text);
        }, Look.Primary, Icon.Sparkle24, "查阅中…");
        var bottom = Ui.Col(8, q, Ui.Right(_ask));
        bottom.Margin = new(14, 8, 14, 14);
        var d = new DockPanel();
        DockPanel.SetDock(bottom, Dock.Bottom);
        d.Children.Add(bottom);
        d.Children.Add(Pad(Ui.Col(10, Ui.Muted("只有你能看到。可以查模组、问规则，或让它帮你想 NPC 台词。"), _talk)));
        View = d;
    }

    public override void Update(View v)
    {
        var talk = v.State.Events.OfType<AssistantEvent>().ToList();
        if (talk.Count != _shown)
        {
            _shown = talk.Count;
            _live = null;
            _talk.Children.Clear();
            foreach (var e in talk) _talk.Children.Add(Ui.Box(Ui.Rich(e.Text, 14), e.Role == "user" ? "Mine" : "Panel2", null, 12, 6));
        }
        if (_t.Draft is { Private: true } draft)
        {
            if (_live is null)
            {
                _live = Ui.Rich("", 14);
                _talk.Children.Add(Ui.Box(_live, "Panel2", null, 12, 6));
            }
            Ui.SetRich(_live, draft.Text);
        }
        else if (_live is not null) _shown = -1;
    }
}

// ---------- 主持工具 ----------

/// <summary>与 AI KP 共用同一组动作，规则完全一致。</summary>
public sealed class KpToolsPanel : SidePanel
{
    private enum Kind { Seat, To, Text, Area, Num, Bool, Select, Npcs, List, Weapon, Map }
    private sealed record F(string Key, string Label, Kind Kind, string Def = "", string? Hint = null, Option[]? Options = null, bool Need = false);
    private sealed record Form(string Name, string Label, string Go, F[] Fields, string? Action = null);

    private static readonly F Who = new("investigator", "调查员", Kind.Seat), Why = new("reason", "原因（玩家可见）", Kind.Text),
        Hard = new("difficulty", "难度", Kind.Select, "regular", Options: [new("regular", "普通"), new("hard", "困难"), new("extreme", "极难")]),
        Bonus = new("bonus", "奖惩骰", Kind.Select, "0", Options: [new("0", "无"), new("1", "奖励 1"), new("2", "奖励 2"), new("-1", "惩罚 1"), new("-2", "惩罚 2")]);

    private static readonly Form RollForm = new("roll_dice", "掷骰", "掷骰", [new("expr", "骰子", Kind.Text, "1D100", Need: true), new("label", "说明", Kind.Text, "KP 掷骰"), new("hidden", "暗骰", Kind.Bool, "1")]),
        ClueForm = new("give_clue", "线索", "发放线索", [new("title", "标题", Kind.Text, Need: true), new("text", "内容", Kind.Area, Need: true), new("to", "给谁", Kind.To)]),
        SceneForm = new("set_scene", "场景", "切换场景", [new("title", "地点", Kind.Text, Need: true), new("time", "时间", Kind.Text), new("description", "描述（玩家可见）", Kind.Area)]);

    private static readonly Form AssistForm = new("assist", "配合", "记下配合", [new("helper", "谁出手", Kind.Seat), new("target", "帮谁", Kind.Seat),
        new("kind", "方式", Kind.Select, "help", Options: [new("help", "帮忙"), new("distract", "引开注意"), new("cover", "掩护")]), new("how", "怎么帮", Kind.Text, Need: true)]);

    private static readonly Form[] CocForms =
    [
        new("request_check", "检定", "要求检定", [Who, new("skill", "技能或属性", Kind.Text, "侦查", Need: true), Hard, Bonus, Why, new("hidden", "暗骰，只有我知道结果", Kind.Bool)]),
        new("attack", "角色攻击", "攻击", [Who, new("weapon", "武器", Kind.Weapon), new("target", "目标", Kind.Text, Need: true),
            new("mode", "方式", Kind.Select, "", Options: [new("", "自动"), new("single", "单发"), new("multi", "速射"), new("auto", "连发"), new("melee", "近战")]),
            new("shots", "发数", Kind.Num, Hint: "速射 2–3 或连发子弹数"), Hard, Bonus,
            new("defense", "近战防守", Kind.Select, "none", Options: [new("none", "无"), new("dodge", "闪避"), new("fightback", "反击")]),
            new("npc_value", "对手技能值", Kind.Num), new("armor", "目标护甲", Kind.Num, Hint: "已登记敌人可留空"), new("reload", "只装填弹药", Kind.Bool)]),
        new("san_check", "理智", "理智检定", [Who, new("loss", "损失（成功/失败）", Kind.Text, "0/1D3", Need: true), Why]),
        new("apply_damage", "伤害", "造成伤害", [Who, new("damage", "伤害", Kind.Text, "1D6", Need: true), new("armor", "护甲", Kind.Num, "0"), Why]),
        new("opposed_check", "对抗与近战", "判定", [Who, new("skill", "调查员技能", Kind.Text, "闪避", Need: true), new("npc", "对手", Kind.Text, Need: true), new("npc_skill", "对手技能", Kind.Text, "格斗", Need: true), new("npc_value", "对手技能值", Kind.Num, "50"),
            new("kind", "类型", Kind.Select, "melee", Options: [new("melee", "近战攻防"), new("opposed", "一般对抗")]), new("attacker", "近战攻击方", Kind.Select, "npc", Options: [new("npc", "对手"), new("investigator", "调查员")]),
            new("defense", "近战防守方式", Kind.Select, "dodge", Options: [new("dodge", "闪避"), new("fightback", "反击")]), Bonus]),
        new("npc_check", "NPC 检定", "掷骰", [new("npc", "NPC", Kind.Text, Need: true), new("skill", "技能", Kind.Text, Need: true), new("value", "技能值", Kind.Num, "50"), Hard, Bonus, new("hidden", "暗骰", Kind.Bool, "1")]),
        RollForm,
        new("update_status", "调整状态", "应用", [Who, new("hp", "生命增减", Kind.Num, Hint: "可以填负数"), new("mp", "魔法增减", Kind.Num), new("san", "理智增减", Kind.Num), new("luck", "幸运增减", Kind.Num), new("mythos", "克苏鲁神话增加", Kind.Num),
            new("add_items", "获得物品", Kind.List), new("remove_items", "失去物品", Kind.List), new("add_conditions", "添加状态", Kind.List, Hint: "可写 名称:轮数，如 中毒:3"), new("remove_conditions", "移除状态", Kind.List),
            new("heal_major_wound", "重伤痊愈", Kind.Bool), new("recover_sanity", "恢复神智", Kind.Bool), Why]),
        ClueForm, SceneForm,
        AssistForm,
        new("combat", "开始战斗", "开始战斗", [new("npcs", "敌人与敏捷 [生命] [护甲]", Kind.Npcs, Hint: "每行一个，如：食尸鬼 65 13 1")], "start"),
    ];
    // ---------- 其他规则 ----------

    private static readonly F Pc = new("character", "角色", Kind.Seat), Npc = new("npc", "对手", Kind.Text, Need: true), Hidden = new("hidden", "暗骰，只有我知道结果", Kind.Bool),
        Edge = new("advantage", "优势", Kind.Select, "0", Options: [new("0", "普通"), new("1", "优势"), new("-1", "劣势")]), Extra = new("modifier", "临时调整", Kind.Num, Hint: "可以填负数"),
        Luck = new("luck", "花费幸运", Kind.Num), Arms = new("weapon", "武器", Kind.Weapon), Dice = new("dice", "检定骰", Kind.Text, "1D20", Need: true),
        Way = new("compare", "成功条件", Kind.Select, "at_least", Options: [new("at_least", "总值不低于目标"), new("at_most", "骰子不高于数值")]);
    private static readonly F[] Change =
    [
        new("resources", "资源增减", Kind.Map, Hint: "例如：1环法术位 -1，生命骰 +1"), new("add_items", "获得物品", Kind.List), new("remove_items", "失去物品", Kind.List),
        new("add_conditions", "添加状态", Kind.List, Hint: "可写 名称:轮数，如 中毒:3"), new("remove_conditions", "移除状态", Kind.List), Why,
    ];
    private static Form Fight(string hint) => new("combat", "开始战斗", "掷先攻", [new("npcs", "敌人与先攻加值", Kind.Npcs, Hint: hint)], "start");

    private static readonly Form[] DndForms =
    [
        new("request_check", "检定", "要求检定", [Pc, new("name", "技能、属性或豁免", Kind.Text, "察觉", Need: true), new("dc", "难度 DC", Kind.Num, "15", Need: true), Edge, Extra, Why, Hidden]),
        new("attack", "角色攻击", "攻击", [Pc, Arms, new("target", "目标", Kind.Text, Need: true), new("target_ac", "目标护甲等级", Kind.Num, "13", Hint: "已登记敌人可留空"), Edge, Extra]),
        new("npc_attack", "敌人攻击", "攻击", [Npc, new("attack", "招式", Kind.Text, "攻击"), new("to_hit", "命中加值", Kind.Num, "4", Need: true), new("damage", "伤害", Kind.Text, "1D6+2", Need: true), new("character", "目标角色", Kind.Seat), Edge]),
        new("apply_damage", "伤害", "造成伤害", [Pc, new("damage", "伤害", Kind.Text, "2D6", Need: true), new("half", "豁免成功，减半", Kind.Bool), Why]),
        new("update_status", "调整状态", "应用", [Pc, new("hp", "生命增减", Kind.Num, Hint: "治疗填正数"), new("temp_hp", "临时生命", Kind.Num), .. Change]),
        new("rest", "休息", "全队休息", [new("kind", "类型", Kind.Select, "short", Options: [new("short", "短休"), new("long", "长休")]), new("hit_dice", "每人花费生命骰", Kind.Num, "1", Hint: "只对短休有效")]),
        new("opposed_check", "对抗", "判定", [Pc, new("name", "角色的技能", Kind.Text, "运动", Need: true), Npc, new("npc_name", "对手的技能", Kind.Text, "运动", Need: true), new("npc_modifier", "对手加值", Kind.Num, "0"), Edge]),
        new("npc_check", "NPC 检定", "掷骰", [new("npc", "NPC", Kind.Text, Need: true), new("name", "技能", Kind.Text, Need: true), new("modifier", "加值", Kind.Num, "0"), new("dc", "难度 DC", Kind.Num, "15"), Edge, new("hidden", "暗骰", Kind.Bool, "1")]),
        RollForm, ClueForm, SceneForm, AssistForm, Fight("每行一个，例如：地精 +2"),
    ];
    private static readonly Form[] CpForms =
    [
        new("request_check", "检定", "要求检定", [Pc, new("name", "技能或属性", Kind.Text, "察觉", Need: true), new("dv", "难度 DV", Kind.Num, "13", Need: true), Extra, Luck, Why, Hidden]),
        new("attack", "角色攻击", "攻击", [Pc, Arms, new("target", "目标", Kind.Text, Need: true), new("dv", "射击难度 DV", Kind.Num, Hint: "按距离：近处 13–15，远处 20 以上"), new("defense_base", "目标闪避基础值", Kind.Num, Hint: "近战或目标能闪避时填，填了就不用 DV"),
            new("target_sp", "目标护甲值", Kind.Num, Hint: "已登记敌人可留空"), Luck, Extra, new("head", "瞄准头部（-8，穿透伤害翻倍）", Kind.Bool)]),
        new("npc_attack", "敌人攻击", "攻击", [Npc, new("attack", "武器", Kind.Text, "手枪"), new("base", "攻击基础值", Kind.Num, "10", Need: true), new("damage", "伤害", Kind.Text, "3D6", Need: true), new("character", "目标角色", Kind.Seat),
            new("dv", "射击难度 DV", Kind.Num, Hint: "留空则由目标闪避"), new("melee", "近战武器（护甲减半）", Kind.Bool), new("head", "瞄准头部", Kind.Bool)]),
        new("apply_damage", "伤害", "造成伤害", [Pc, new("damage", "伤害", Kind.Text, "2D6", Need: true), new("head", "命中头部", Kind.Bool), new("ignore_armor", "无视护甲", Kind.Bool), Why]),
        new("update_status", "调整状态", "应用", [Pc, new("hp", "生命增减", Kind.Num, Hint: "治疗填正数"), new("luck", "幸运增减", Kind.Num), new("repair_armor", "修好护甲", Kind.Bool), .. Change.Select(f => f.Key == "resources" ? f with { Hint = "例如：人性 -3" } : f)]),
        new("rest", "休整", "应用", [new("kind", "类型", Kind.Select, "day", Options: [new("day", "休养一天，恢复生命"), new("session", "新的一场，恢复幸运")])]),
        new("opposed_check", "对抗", "判定", [Pc, new("name", "角色的技能", Kind.Text, "隐匿", Need: true), Npc, new("npc_name", "对手的技能", Kind.Text, "察觉", Need: true), new("npc_base", "对手基础值", Kind.Num, "10"),
            new("attacker", "主动方", Kind.Select, "character", Options: [new("character", "角色"), new("npc", "对手")]), Luck]),
        new("npc_check", "NPC 检定", "掷骰", [new("npc", "NPC", Kind.Text, Need: true), new("name", "技能", Kind.Text, Need: true), new("base", "基础值", Kind.Num, "10"), new("dv", "难度 DV", Kind.Num, "13"), new("hidden", "暗骰", Kind.Bool, "1")]),
        RollForm, ClueForm, SceneForm, AssistForm, Fight("每行一个，例如：安保 +6"),
    ];
    private static readonly Form[] FreeForms =
    [
        new("request_check", "检定", "要求检定", [Pc, new("name", "技能或属性", Kind.Text, Need: true), Dice, Way, new("target", "目标值", Kind.Num, "15"), Extra, Why, Hidden]),
        new("apply_damage", "伤害", "造成伤害", [Pc, new("damage", "伤害", Kind.Text, "1D6", Need: true), new("armor", "减去护甲", Kind.Num, "0"), Why]),
        new("update_status", "调整状态", "应用", [Pc, new("hp", "生命增减", Kind.Num, Hint: "治疗填正数"), .. Change.Select(f => f.Key == "resources" ? f with { Hint = "例如：法力 -3" } : f)]),
        new("rest", "休息", "全队充分休息", []),
        new("npc_check", "NPC 检定", "掷骰", [new("npc", "NPC", Kind.Text, Need: true), new("name", "技能", Kind.Text, Need: true), new("value", "数值", Kind.Num, "0"), Dice, Way, new("target", "目标值", Kind.Num, "15"), new("hidden", "暗骰", Kind.Bool, "1")]),
        RollForm, ClueForm, SceneForm, AssistForm, Fight("每行一个，例如：守卫 +2"),
    ];

    /// <summary>有规则书时，检定骰、成功条件和目标值按书里的填好。</summary>
    private static Form[] Free(RuleSheet? s) => s is null ? FreeForms : [.. FreeForms.Select(f => f with
    {
        Fields = [.. f.Fields.Select(x => x.Key switch { "dice" => x with { Def = s.Dice }, "compare" => x with { Def = s.Low ? "at_most" : "at_least" }, "target" when s.Target is { } t => x with { Def = t.ToString() }, _ => x })],
    })];

    /// <summary>执行后保留的常用设置，其余一次性文字清空。</summary>
    private static readonly HashSet<string> Sticky = ["character", "name", "dc", "dv", "weapon", "target", "target_ac", "target_sp", "defense_base", "attack", "to_hit", "base", "npc_name", "npc_modifier", "npc_base", "dice", "compare", "hit_dice", "investigator", "skill", "difficulty", "npc", "npc_skill", "npc_value", "value", "hidden", "expr", "label", "kind", "attacker", "defense", "loss", "damage", "bonus"];
    private static readonly Regex MapPart = new(@"^(.+?)\s*([+-]?[0-9]{1,4})$");
    private static readonly Regex NpcLine = new(@"^(.+?)[\s:：,，]+([+-]?[0-9]{1,3})(?:[\s,，]+([0-9]{1,4})(?:[\s,，]+([0-9]{1,3}))?)?$");

    private readonly HostTable _t;
    private readonly Dictionary<string, string> _values = [];
    private readonly VStack _form = new() { Spacing = 10 };
    private readonly Flow _flow = new();
    private readonly ContentControl _tabsHost = new() { Focusable = false };
    private Form[] _forms;
    private Form _now;
    private string _sig = "", _libSig = "";

    private readonly TextBlock _flowTitle = Ui.Text("流程", 14, true);

    public override UIElement View { get; }

    public KpToolsPanel(HostTable t)
    {
        _t = t;
        _forms = FormsFor(t);
        _now = _forms[0];
        RebuildTabs();
        View = Pad(Ui.Col(14, _tabsHost, _form, _flowTitle, _flow));
        Build();
    }

    private static Form[] FormsFor(HostTable t) => WithRuling(t.System switch { RuleSystem.Dnd5e => DndForms, RuleSystem.Cpred => CpForms, RuleSystem.Custom => Free(t.Library.Check), _ => CocForms });

    /// <summary>裁定表单沿用检定的参数：先把打算和代价说给玩家听，照做时才掷骰。</summary>
    private static Form[] WithRuling(Form[] forms)
    {
        var check = forms[0].Fields;
        return [forms[0], new("offer_ruling", "裁定", "说给玩家听",
        [
            check[0], new("goal", "玩家想做什么", Kind.Area, Need: true), .. check[1..].Where(f => f != Why).Select(f => f.Need && f.Key is "skill" or "name" ? f with { Def = "", Need = false, Hint = "留空表示不用掷骰" } : f),
            new("risk", "能预见的代价（玩家可见）", Kind.Area), new("fail", "失败的后果（只有你看到）", Kind.Area),
        ]), .. forms[1..]];
    }
    private void RebuildTabs()
    {
        _libSig = string.Join(',', _t.Library.Rules.Select(r => r.Book.Id));
        _tabsHost.Content = Ui.Segments(_forms.Select(f => new Option(f.Name, f.Label)), _now.Name, n =>
        {
            _now = _forms.First(f => f.Name == n);
            Build();
        });
    }

    private List<Seat> People => [.. Core.Engine.Actions.Investigators(_t.Session.State)];
    private string Get(F f) => _values.GetValueOrDefault($"{_now.Name}.{f.Key}") ?? (f.Kind == Kind.Seat ? People.FirstOrDefault()?.Id ?? "" : f.Kind == Kind.Weapon ? Armory()[0] : f.Def);
    private List<string> Armory()
    {
        var whoKey = _t.System == RuleSystem.Coc7 ? "attack.investigator" : "attack.character";
        var who = _values.GetValueOrDefault(whoKey);
        return [.. (People.Find(p => p.Id == who) ?? People.FirstOrDefault())?.Character!.Weapons.Select(w => w.Name) ?? [], "徒手"];
    }

    public override void Update(View v)
    {
        var libSig = string.Join(',', _t.Library.Rules.Select(r => r.Book.Id));
        if (_t.System == RuleSystem.Custom && libSig != _libSig)
        {
            _forms = FormsFor(_t);
            _now = Array.Find(_forms, f => f.Name == _now.Name) ?? _forms[0];
            RebuildTabs();
            Build();
        }
        var sig = string.Join(',', People.Select(p => p.Id + p.DisplayName));
        if (sig != _sig) Build();
        _sig = sig;
        _flow.Children.Clear();
        if (v.State.Combat is not null)
            _flow.With(Ui.Btn("下一位", () => _t.Session.Act("combat", new() { ["action"] = "next" })), Ui.Select([new("", "结束战斗…"), new("won", "打赢了"), new("fled", "撤离"), new("talked", "谈成了"), new("evaded", "躲过去了"), new("captured", "制服了对方"), new("none", "不说明")], "",
                v => _ = v.Length == 0 ? Task.FromResult(true) : Ui.Attempt(() => _t.Session.Act("combat", new() { ["action"] = "end", ["outcome"] = v == "none" ? "" : v }))).Name("结束战斗"));
        if (_t.System == RuleSystem.Coc7) _flow.With(Ui.Btn("新的一天", () => _t.Session.Act("new_day", [])));
        _flowTitle.Visibility = _flow.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void Build()
    {
        _form.Children.Clear();
        if (People.Count == 0)
        {
            _form.Children.Add(Ui.Muted($"还没有{RpgSystem.PcOf(_t.System)}入座。"));
            return;
        }
        var form = _now;
        var fields = new Columns { MinColumn = 150, Spacing = 10 };
        foreach (var f in form.Fields)
        {
            void Set(string v) => _values[$"{form.Name}.{f.Key}"] = v;
            if (f.Kind == Kind.Bool)
            {
                fields.Children.Add(Ui.Check(f.Label, Get(f) == "1", v => Set(v ? "1" : "0")).Wide());
                continue;
            }
            FrameworkElement input = f.Kind switch
            {
                Kind.Seat => Ui.Select(People.Select(p => new Option(p.Id, p.DisplayName)), Get(f), v =>
                {
                    Set(v);
                    if (form.Fields.All(x => x.Kind != Kind.Weapon)) return;
                    // 换人后武器列表也要换
                    _values.Remove($"{form.Name}.weapon");
                    Build();
                }),
                Kind.Weapon => Ui.Select(Armory().Distinct().Select(w => new Option(w, w)), Get(f), Set),
                Kind.To => Ui.Select(People.Select(p => new Option(p.Id, p.DisplayName)).Prepend(new("", "所有人")), Get(f), Set),
                Kind.Select => Ui.Select(f.Options!, Get(f), Set),
                _ => Ui.Input(Get(f), Set, max: 4000, multiline: f.Kind is Kind.Area or Kind.Npcs),
            };
            var field = Ui.Field(f.Label, input, f.Hint);
            fields.Children.Add(f.Kind is Kind.Area or Kind.Npcs || f == Why ? field.Wide() : field);
        }
        _form.With(fields, Ui.Right(Ui.Btn(form.Go, () => Run(form), Look.Primary, busy: "等待掷骰…")));
    }

    private async Task Run(Form form)
    {
        var args = new JsonObject();
        if (form.Action is not null) args["action"] = form.Action;
        foreach (var f in form.Fields)
        {
            var v = Get(f).Trim();
            if (f.Need && v.Length == 0) throw new CocException($"请填写{f.Label}");
            switch (f.Kind)
            {
                case Kind.Bool: args[f.Key] = v == "1"; break;
                case Kind.To: args[f.Key] = v.Length > 0 ? new JsonArray(v) : new JsonArray(); break;
                case Kind.List: args[f.Key] = new JsonArray([.. v.Split(',', '，', '、').Select(x => x.Trim()).Where(x => x.Length > 0).Select(x => (JsonNode)x)]); break;
                case Kind.Map:
                    var changes = new JsonObject();
                    foreach (var part in v.Split(',', '，', '、', '\n').Select(x => x.Trim()).Where(x => x.Length > 0))
                        changes[MapPart.Match(part) is { Success: true } p ? p.Groups[1].Value : throw new CocException($"“{part}”看不懂，写法例如：生命骰 -1")] = int.Parse(MapPart.Match(part).Groups[2].Value);
                    args[f.Key] = changes;
                    break;
                case Kind.Npcs:
                    args[f.Key] = new JsonArray([.. v.Split('\n').Select(x => x.Trim()).Where(x => x.Length > 0).Select(JsonNode (line) =>
                    {
                        var m = NpcLine.Match(line);
                        if (_t.System != RuleSystem.Coc7)
                        {
                            var obj = new JsonObject { ["name"] = m.Success ? m.Groups[1].Value : line, ["initiative"] = m.Success ? int.Parse(m.Groups[2].Value) : 0 };
                            if (m.Success && m.Groups[3].Success) obj["hp"] = int.Parse(m.Groups[3].Value);
                            if (m.Success && m.Groups[4].Success) obj[_t.System == RuleSystem.Dnd5e ? "ac" : _t.System == RuleSystem.Cpred ? "sp" : "armor"] = int.Parse(m.Groups[4].Value);
                            return obj;
                        }
                        if (!m.Success) throw new CocException($"“{line}”缺少敏捷，写法例如：食尸鬼 65 或 食尸鬼 65 13 1");
                        var npc = new JsonObject { ["name"] = m.Groups[1].Value, ["dex"] = m.Groups[2].Value };
                        if (m.Groups[3].Success) npc["hp"] = int.Parse(m.Groups[3].Value);
                        if (m.Groups[4].Success) npc["armor"] = int.Parse(m.Groups[4].Value);
                        return npc;
                    })]);
                    break;
                default:
                    if (v.Length > 0) args[f.Key] = v;
                    break;
            }
        }
        await _t.Session.Act(form.Name, args);
        foreach (var f in form.Fields.Where(f => !Sticky.Contains(f.Key))) _values.Remove($"{form.Name}.{f.Key}");
        if (_now == form) Build();
    }
}

// ---------- 对话框 ----------

internal static class PlayDialogs
{
    public static async Task Room(HostTable t)
    {
        var body = new VStack { Spacing = 14 };
        var port = 38917;
        var ip = "";
        var addresses = RoomServer.Addresses();
        var shown = "";
        void Update()
        {
            var remote = t.Session.State.Seats.Where(s => s.Control == SeatControl.Remote).ToList();
            var sig = $"{t.Room is null}|{t.Room?.SpectatorCount}|{ip}|{string.Join(',', remote.Select(s => s.DisplayName + t.Room?.Online(s.Id) + t.Room?.Taken(s.Id)))}";
            if (sig == shown) return;
            shown = sig;
            body.Children.Clear();
            if (t.Room is not { } room || t.RoomSave is not { } save)
            {
                body.With(Ui.Text("同一 WiFi 或 Tailscale 网络里的手机和电脑可以加入。"),
                    Ui.Muted("数据在网络里不加密，请只在信任的网络使用，不要映射到公网。Windows 首次询问防火墙时请选择允许。"),
                    Ui.Field("端口", Ui.Number(port, v => port = v, 1024, 65535)), Ui.Right(Ui.Btn("打开房间", () => t.OpenRoom(port), Look.Primary)));
                return;
            }
            var host = ip.Length > 0 ? ip : addresses.FirstOrDefault() ?? "127.0.0.1";
            using var data = QRCodeGenerator.GenerateQrCode(new RoomLink(host, t.RoomPort, save.Code).ToString(), QRCodeGenerator.ECCLevel.M);
            var qr = new Image { Source = Ui.Image(new PngByteQRCode(data).GetGraphic(8)), Width = 170, Height = 170 }.Name("加入房间的二维码");
            var code = Ui.Num(save.Code, 26, true).Name("房间码");
            body.With(Ui.Row(qr, Ui.Col(10,
                    addresses.Count > 1 ? Ui.Field("地址", Ui.Select(addresses.Select(a => new Option(a, $"{a}:{t.RoomPort}")), host, v =>
                    {
                        ip = v;
                        Update();
                    })) : Ui.Num(addresses.Count > 0 ? $"{host}:{t.RoomPort}" : "未找到局域网地址", 16, true),
                    Ui.Row(Ui.Text("房间码"), code),
                    room.SpectatorCount > 0 ? Ui.Muted($"旁观：{room.SpectatorCount} 人", 12) : null,
                    Ui.Muted("手机可以扫码加入，也可以在“加入房间”里手动填写。", 12)).Grow(220)),
                Ui.Text("局域网座位", 14, true));
            if (remote.Count == 0) body.Children.Add(Ui.Muted("这一局还没有留给局域网玩家的座位。"));
            foreach (var s in remote)
                body.Children.Add(Ui.Line(Ui.Text($"{s.DisplayName}　{(room.Online(s.Id) ? "在线" : room.Taken(s.Id) ? "离线" : "空位")}"), room.Taken(s.Id) ? Ui.Btn("收回", async () =>
                {
                    if (await Shell.Current.Confirm("收回这个座位？", "原来的玩家会离开，角色保留，可以由别人接手。", "收回")) room.Release(s.Id);
                }) : null));
            body.Children.Add(Ui.Row(Ui.Btn("添加空位", t.AddRemoteSeat, icon: Icon.Add24), Ui.Btn("关闭房间", t.CloseRoom, Look.Danger)));
        }
        Update();
        t.Changed += Update;
        try
        {
            await Shell.Current.Dialog("局域网房间", body);
        }
        finally
        {
            t.Changed -= Update;
        }
    }

    public static Task End(Table t)
    {
        var s = t.View.State;
        var seats = s.Seats.Where(x => x.Character is not null && (t.Mine.Contains(x.Id) || (t is HostTable && x.Control == SeatControl.Ai)));
        var coc = t.System == RuleSystem.Coc7;
        var children = new List<UIElement?>
        {
            Ui.Text(coc ? "对这一局成功用过的技能做成长检定，并把生命、理智、幸运、物品写回角色卡。" : $"把生命、资源和物品写回角色卡。{(t.System == RuleSystem.Dnd5e ? "需要升级时，请到角色卡里点“升一级”。" : "")}"),
            Ui.Muted("只合并这一局的变化，开局后在角色卡里改过的内容会保留。存档也会保留，可以继续玩；再次结算时只算新增的变化。"),
        };
        foreach (var x in seats)
        {
            var st = s.Status[x.Id];
            var (stats, result) = (Ui.Muted(""), Ui.Muted(""));
            UiButton settle = null!;
            // 关掉再打开时也从角色卡上的记录显示，不会忘记结算过
            void Show()
            {
                var now = Sheet.Settled(x.Character!, st, Program.Services.Store.Character(x.Character!.Id), t.SettleKey);
                stats.Text = !coc ? $"生命 {st.Hp}　{string.Join("　", (st.Rpg?.Resources ?? []).Select(p => $"{p.Key} {p.Value}"))}"
                    : $"生命 {st.Hp}　理智 {st.San}　幸运 {st.Luck}{(now.Pending.Count > 0 ? $"\n可成长：{string.Join('、', now.Pending)}" : "")}";
                var grown = now.Lines.Select(l => $"\n{l.Skill}：掷 {l.Roll}，{(l.After > l.Before ? $"{l.Before} → {l.After}" : "没有提升")}");
                result.Text = t.SettleKey.Length == 0 ? "这一局还没有开始。" : !now.Settled ? ""
                    : $"已写回角色卡{(coc && now.Lines.Count == 0 && now.Pending.Count == 0 ? "，没有需要成长的技能" : "")}。{string.Concat(grown)}{(now.Changed ? "\n之后又有新的变化，可以再次结算。" : "")}";
                result.Visibility = result.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
                settle.Visibility = now.Changed && t.SettleKey.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            }
            settle = Ui.Btn("结算", () =>
            {
                var store = Program.Services.Store;
                store.Save(Sheet.Settle(x.Character!, st, latest: store.Character(x.Character!.Id), game: t.SettleKey).Character);
                Show();
            }, Look.Primary);
            Show();
            children.Add(Ui.Line(Ui.Col(4, Ui.Head(x.DisplayName, 15), stats, result), settle));
        }
        if (t is HostTable host)
        {
            var store = Program.Services.Store;
            var camps = store.Campaigns().Where(c => c.System == host.System).ToList();
            var targetId = host.Game.CampaignId ?? "";
            var curCamp = camps.Find(c => c.Id == targetId);
            var newName = Ui.Input(curCamp is null ? $"{host.Title}战役" : "", _ => { }, "新建战役名称", 60);
            newName.Visibility = curCamp is null ? Visibility.Visible : Visibility.Collapsed;
            var factsBox = Ui.Input(string.Join('\n', curCamp?.Facts ?? []), _ => { }, "每行一条", 8000, true).Name("已知事实");
            var relsBox = Ui.Input(string.Join('\n', curCamp?.Relations ?? []), _ => { }, "每行一条", 4000, true).Name("人物关系");
            var cluesBox = Ui.Input(string.Join('\n', curCamp?.OpenClues ?? []), _ => { }, "每行一条", 4000, true).Name("遗留线索");
            var endBox = Ui.Input("", _ => { }, "可以自己写，也可以让 AI 起草", 6000, true).Name("结局回访");
            static List<string> Lines(string raw) => [.. raw.ReplaceLineEndings("\n").Split('\n').Select(x => x.Trim()).Where(x => x.Length > 0)];
            children.Add(Ui.Panel("战役延续（已知事实）", null,
                Ui.Muted("把本局结果沉淀到战役里，供下一局开局带入。生成后请核对并删改再保存。", 12),
                Ui.Field("保存到", Ui.Select(camps.Select(c => new Option(c.Id, c.Title)).Prepend(new("", "新建战役")), targetId, id =>
                {
                    targetId = id;
                    curCamp = camps.Find(c => c.Id == id);
                    newName.Visibility = curCamp is null ? Visibility.Visible : Visibility.Collapsed;
                    if (curCamp is not null)
                    {
                        factsBox.Text = string.Join('\n', curCamp.Facts);
                        relsBox.Text = string.Join('\n', curCamp.Relations);
                        cluesBox.Text = string.Join('\n', curCamp.OpenClues);
                    }
                })),
                newName,
                Ui.Btn("AI 提取已知事实", async () =>
                {
                    var draft = await host.ExtractCampaignFacts(curCamp);
                    factsBox.Text = string.Join('\n', draft.Facts);
                    relsBox.Text = string.Join('\n', draft.Relations);
                    cluesBox.Text = string.Join('\n', draft.OpenClues);
                }, icon: Icon.Sparkle24, busy: "提取中…"),
                Ui.Field("已知事实", factsBox),
                Ui.Field("人物关系", relsBox),
                Ui.Field("遗留线索", cluesBox),
                Ui.Field("结局回访", endBox, "回头看几次重要的选择带来了什么。请核对后再保存，下一局的主持人和同伴都会知道"),
                Ui.Btn("AI 写结局回访", async () => endBox.Text = await host.WriteEnding(), icon: Icon.Sparkle24, busy: "正在回顾…"),
                host.Session.State.Memories.Count > 0 ? Ui.Muted($"目标、传闻和共同回忆 {host.Session.State.Memories.Count} 条会一并保存，可以先在“记事”栏核对。上面几项所有同伴都知道；这些只有当时在场的人知道。", 12) : null,
                Ui.Muted("还没兑现的后果和各方态度也会带到下一局，可以在“幕后”里查看。", 12),
                Ui.Right(Ui.Btn("保存到战役", () =>
                {
                    var now = Store.Now;
                    var charIds = host.View.State.Seats.Select(x => x.Character?.Id).OfType<string>();
                    Campaign next;
                    if (curCamp is { } ex)
                    {
                        next = ex with
                        {
                            Facts = Lines(factsBox.Text),
                            Relations = Lines(relsBox.Text),
                            OpenClues = Lines(cluesBox.Text),
                            CharacterIds = [.. ex.CharacterIds.Concat(charIds).Distinct()],
                            UpdatedAt = now,
                        };
                    }
                    else
                    {
                        var title = newName.Text.Trim();
                        if (title.Length == 0) throw new CocException("请填写新战役名称");
                        next = new Campaign
                        {
                            Id = Guid.NewGuid().ToString(),
                            Title = title.Length > 60 ? title[..60] : title,
                            System = host.System,
                            Facts = Lines(factsBox.Text),
                            Relations = Lines(relsBox.Text),
                            OpenClues = Lines(cluesBox.Text),
                            CharacterIds = [.. charIds.Distinct()],
                            CreatedAt = now,
                            UpdatedAt = now,
                        };
                    }
                    next = Ledger.Save(next, host.Session.State);
                    if (endBox.Text.Trim() is { Length: > 0 } ending)
                    {
                        // 同一局再次保存时替换，不重复添加
                        var story = host.Session.State.Story ?? "";
                        next = next with { Endings = [.. (next.Endings ?? []).Where(x => x.Game != story), new(story, host.Title, ending)] };
                    }
                    store.Save(next, now);
                    host.UpdateGame(host.Game with { CampaignId = next.Id });
                    Shell.Current.Toast($"已保存到战役《{next.Title}》");
                }, Look.Primary, Icon.Save24))));
        }
        return Shell.Current.Dialog(coc ? "结团与幕后成长" : "结团", Ui.Col(12, children), width: 620);
    }

    public static async Task CorrectStatus(HostTable t, Seat seat)
    {
        var c = seat.Character!;
        var before = t.Session.State.Status[seat.Id];
        var coc = c.Rpg is null;
        var cp = c.System == RuleSystem.Cpred;
        int hp = before.Hp, mp = before.Mp, san = before.San, luck = before.Luck;
        var major = before.MajorWound;
        var life = before.Life;
        var sanity = before.Sanity;
        var conditions = string.Join('、', before.Conditions.Select(x => before.ConditionRounds is { } cr && cr.TryGetValue(x, out var r) && r > 0 ? $"{x}:{r}" : x));
        var items = string.Join('、', before.Items);
        var tempHp = before.Rpg?.TempHp ?? 0;
        var armor = cp ? RpgRules.ArmorOf(c, before) : 0;
        var headArmor = cp ? RpgRules.ArmorOf(c, before, true) : 0;
        var res = new Dictionary<string, int>(before.Rpg?.Resources ?? []);
        var reason = "";

        var fields = new Columns { MinColumn = 130, Spacing = 10 };
        fields.Children.Add(Ui.Field($"生命（上限 {c.Derived.HpMax}）", Ui.Number(hp, v => hp = v, 0, 999)));
        if (coc)
        {
            fields.Children.Add(Ui.Field($"理智（上限 {c.SanMax}）", Ui.Number(san, v => san = v, 0, 99)));
            fields.Children.Add(Ui.Field($"魔法（上限 {c.Derived.MpMax}）", Ui.Number(mp, v => mp = v, 0, 999)));
            fields.Children.Add(Ui.Field("幸运", Ui.Number(luck, v => luck = v, 0, 99)));
        }
        else if (cp)
        {
            fields.Children.Add(Ui.Field("幸运", Ui.Number(luck, v => luck = v, 0, 99)));
            fields.Children.Add(Ui.Field($"躯干护甲（上限 {c.Rpg!.Armor}）", Ui.Number(armor, v => armor = v, 0, Math.Max(0, c.Rpg.Armor))));
            fields.Children.Add(Ui.Field($"头部护甲（上限 {c.Rpg.HeadArmor}）", Ui.Number(headArmor, v => headArmor = v, 0, Math.Max(0, c.Rpg.HeadArmor))));
        }
        else if (c.System == RuleSystem.Dnd5e)
            fields.Children.Add(Ui.Field("临时生命", Ui.Number(tempHp, v => tempHp = v, 0, 999)));

        fields.Children.Add(Ui.Field("存活状态", Ui.Select([new("Ok", "正常"), new("Unconscious", "昏迷"), new("Dying", "濒死"), new("Dead", "死亡")], life.ToString(), v => life = Enum.Parse<LifeState>(v))));
        if (coc)
            fields.Children.Add(Ui.Field("神智状态", Ui.Select([new("Ok", "正常"), new("Temporary", "临时疯狂"), new("Indefinite", "不定期疯狂"), new("Permanent", "永久疯狂")], sanity.ToString(), v => sanity = Enum.Parse<Sanity>(v))));
        if (c.Rpg is { } rpg)
            foreach (var def in rpg.Resources)
            {
                var k = def.Name;
                fields.Children.Add(Ui.Field($"{k}（上限 {def.Max}）", Ui.Number(res.GetValueOrDefault(k, def.Cur), v => res[k] = v, 0, Math.Max(0, def.Max))));
            }

        var body = Ui.Col(12,
            Ui.Muted("记录里会注明这是手动修正，不会自动触发重伤或昏迷检定。"),
            fields,
            coc || cp ? Ui.Check("重伤", major, v => major = v) : null,
            Ui.Field("异常状态", Ui.Input(conditions, v => conditions = v, "用逗号分隔；限时可写 名称:轮数，如 中毒:3", 400)),
            Ui.Field("携带物品", Ui.Input(items, v => items = v, "用逗号分隔，留空为无", 1000, true)),
            Ui.Field("备注（可选）", Ui.Input(reason, v => reason = v, "例如：AI 少算了治疗", 200)));

        await Shell.Current.Dialog($"修正 {seat.DisplayName} 的数值", body, "应用修正", async () =>
        {
            static List<string> SplitList(string raw) => [.. raw.Split(',', '，', '、', '\n').Select(x => x.Trim()).Where(x => x.Length > 0)];
            var parsedConds = new List<string>();
            var parsedRounds = new Dictionary<string, int>();
            foreach (var raw in SplitList(conditions))
            {
                var (cn, cr) = Rules.ParseCondition(raw);
                if (cn.Length == 0) continue;
                if (!parsedConds.Contains(cn)) parsedConds.Add(cn);
                if (cr is > 0) parsedRounds[cn] = cr.Value;
                else if (before.ConditionRounds?.TryGetValue(cn, out var oldR) == true && !raw.Contains(':') && !raw.Contains('：') && !raw.Contains('轮')) parsedRounds[cn] = oldR;
            }
            var nextRpg = c.Rpg is { } r ? (before.Rpg ?? new()) with
            {
                TempHp = tempHp,
                ArmorLost = cp ? Math.Clamp(r.Armor - armor, 0, Math.Max(0, r.Armor)) : before.Rpg?.ArmorLost ?? 0,
                HeadArmorLost = cp ? Math.Clamp(r.HeadArmor - headArmor, 0, Math.Max(0, r.HeadArmor)) : before.Rpg?.HeadArmorLost ?? 0,
                Resources = res,
            } : null;
            var target = before with
            {
                Hp = hp, Mp = mp, San = san, Luck = luck, MajorWound = major, Life = life, Sanity = sanity,
                Conditions = parsedConds, ConditionRounds = parsedRounds.Count > 0 ? parsedRounds : null, Items = SplitList(items), Rpg = nextRpg,
            };
            await t.Session.CorrectStatus(seat.Id, target, reason);
            Shell.Current.Toast("已修正");
        }, 560, "取消");
    }

    public static async Task Settings(HostTable t)
    {
        var g = t.Game;
        var title = g.Title;
        var module = g.ModuleId ?? "";
        var campaign = g.CampaignId ?? "";
        var house = g.House;
        var (lines, veils) = (g.Lines ?? "", g.Veils ?? "");
        var pace = g.Pace ?? new();
        var guestIdeas = g.GuestIdeas ?? Core.Data.Game.DefaultGuestIdeas;
        var selected = new HashSet<string>(g.BookIds);
        var models = new Dictionary<string, string>(g.Models);
        var books = Program.Services.Store.Books().Where(b => b.System is null || b.System == g.System).ToList();
        var camps = Program.Services.Store.Campaigns().Where(c => c.System == g.System).ToList();
        var profiles = Program.Services.Store.Profiles();
        var stories = books.Where(b => b.Role == BookRole.Story).ToList();
        var rules = books.Where(b => b.Role == BookRole.Rules).ToList();
        VStack? Choose(string label, List<Book> of) => of.Count == 0 ? null
            : Ui.Col(6, [Ui.Text(label, 14, true), .. of.Select(b => Ui.Check(b.Title, selected.Contains(b.Id), v => _ = v ? selected.Add(b.Id) : selected.Remove(b.Id)))]);

        Option[] ModelOpts() => [new("", "按设置"), .. profiles.Select(p => new Option(p.Id, p.Name))];
        UIElement ModelField(string role, string label) => Ui.Field(label, Ui.Select(ModelOpts(), models.GetValueOrDefault(role, ""), v =>
        {
            if (v.Length > 0) models[role] = v;
            else models.Remove(role);
        }));

        await Shell.Current.Dialog("本局设置", Ui.Col(12,
            Ui.Muted("修改后从下一轮开始生效，不会改动已经发生的记录。"),
            Ui.Field("存档名称", Ui.Input(title, v => title = v, max: 60)),
            profiles.Count > 0 ? Ui.Fields(ModelField("kp", "KP 模型"), ModelField("player", "AI 队友模型"), ModelField("summary", "摘要模型"), ModelField("vision", "读图模型"), ModelField("fallback", "备用模型")) : null,
            Ui.Field("模组", Ui.Select(books.Where(b => b.Role == BookRole.Module).Select(b => new Option(b.Id, b.Title)).Prepend(new("", "无")), module, v => module = v)),
            Ui.Field("所属战役", Ui.Select(camps.Select(c => new Option(c.Id, c.Title)).Prepend(new("", "无")), campaign, v => campaign = v)),
            Choose("规则书", rules),
            Choose("故事书", stories),
            Ui.Field("给 AI 的额外要求", Ui.Input(house, v => house = v, max: 4000, multiline: true)),
            Ui.Text("节奏", 14, true),
            Pacing(pace, v => pace = v),
            Ui.Field("每名加入者可用几次行动灵感", Ui.Number(guestIdeas, v => guestIdeas = v, 0, 999, "加入者的行动灵感次数"), "用你的模型接口，每次开桌重新计算；0 为不开放"),
            Limits(lines, v => lines = v, veils, v => veils = v)),
            "保存", () =>
            {
                t.UpdateGame(g with { Title = title, ModuleId = module.Length > 0 ? module : null, CampaignId = campaign.Length > 0 ? campaign : null, BookIds = [.. selected], Models = models, House = house, Lines = lines, Veils = veils, Pace = pace, GuestIdeas = guestIdeas });
                Shell.Current.Toast("本局设置已保存，下一轮起生效");
                return Task.CompletedTask;
            }, 600, "取消");
    }

    /// <summary>开桌约定里的节奏，新开一局和本局设置共用。</summary>
    public static Columns Pacing(Pace pace, Action<Pace> set)
    {
        var now = pace;
        void Put(Pace p) => set(now = p);
        return Ui.Fields(
            Ui.Field("每次叙述", Ui.Select([new("Short", "短一些"), new("Normal", "适中"), new("Long", "细一些")], now.Length.ToString(), v => Put(now with { Length = Enum.Parse<PaceLength>(v) })).Name("每次叙述")),
            Ui.Field("AI 队友", Ui.Select([new("Quiet", "被叫到才开口"), new("Normal", "偶尔插一句"), new("Lively", "话多一些")], now.Mates.ToString(), v => Put(now with { Mates = Enum.Parse<PaceMates>(v) })).Name("AI 队友说话")),
            Ui.Field("主持人停顿", Ui.Select([new("Often", "多停下来问"), new("Normal", "适中"), new("Rare", "过场连着讲")], now.Stop.ToString(), v => Put(now with { Stop = Enum.Parse<PaceStop>(v) })).Name("主持人停顿")));
    }

    /// <summary>放置或修改一件能动手的东西。</summary>
    /// <param name="token">地图上已有的；为空时新建</param>
    public static async Task EditProp(HostTable t, MapToken? token, bool onMap, PropEvent? was = null)
    {
        var old = was?.Prop;
        var (name, state, at) = (token?.Name ?? old?.Name ?? "", token?.Prop?.State ?? old?.State ?? "", token?.At.ToString() ?? "");
        var block = token?.Prop?.Block switch { PropBlock.Move => "move", PropBlock.Sight => "sight", _ => "none" };
        var (light, hidden) = (token?.Light ?? 0, token?.Hidden ?? was?.Vis.IsKp ?? false);
        await Shell.Current.Dialog(token is null && old is null ? "放置物件" : name, Ui.Col(12,
            token is null && old is null ? Ui.Field("是什么", Ui.Input("", v => name = v, "例如：推车、配电箱、油灯", 60).Name("物件名")) : null,
            Ui.Field("现在的样子", Ui.Input(state, v => state = v, "例如：翻倒、拉下、点着，玩家可见", 40).Name("物件状态")),
            !onMap ? null : Ui.Fields(Ui.Field("格子", Ui.Input(at, v => at = v, "例如 C5", 4).Name("物件格子")),
                Ui.Field("挡不挡", Ui.Select([new("none", "不挡"), new("move", "挡路"), new("sight", "挡路也挡视线")], block, v => block = v).Name("挡不挡")), Ui.Field("照亮几格", Ui.Number(light, v => light = v, 0, 60, "照亮几格"))),
            Ui.Check("玩家还没发现", hidden, v => hidden = v)), "保存", () =>
        {
            var args = new JsonObject { ["name"] = token?.Id ?? old?.Id ?? name, ["state"] = state, ["hidden"] = hidden };
            if (onMap) (args["at"], args["blocks"], args["light"]) = (at, block, light);
            return t.Session.Act("prop", args);
        }, 460, "取消");
    }

    /// <summary>幕后：后果与口碑。玩家打开前先提示剧透。</summary>
    public static async Task Backstage(HostTable t, bool warned = false)
    {
        if (!warned && !t.IsKp && !await Shell.Current.Confirm("可能包含剧透", "这里是主持人记下的后果和各方态度，可能剧透之后的发展。确定要查看吗？", "仍要查看")) return;
        var body = new VStack { Spacing = 10 };
        // 对话框一次只能开一个：先关上这个，改完再打开
        Action close = () => { };
        async Task Edit(Func<Task> edit)
        {
            close();
            await edit();
            await Backstage(t, true);
        }
        Task Act(string name, JsonObject args) => t.Session.Act(name, args);
        void Show()
        {
            var s = t.Session.State;
            body.Children.Clear();
            body.With([Ui.Row(Ui.Text("后果", 14, true).Grow(100), Ui.Btn("添加", () => Edit(() => EditConsequence(t, null)), icon: Icon.Add24).Name("添加后果")),
                .. s.Consequences.OrderBy(e => e.Item.Done).ThenByDescending(e => Ledger.Due(s, e.Item)).Select(e => (UIElement)Ui.Box(Ui.Col(4,
                    Ledger.Due(s, e.Item) ? Ui.Text("可以兑现了", 13, true, "Mark") : e.Item.Done ? Ui.Muted("已兑现", 12) : null, Ui.Text(Ledger.Line(e.Item), 14).Story(),
                    Ui.Row(e.Item.Done ? null : Ui.Btn("已兑现", async () =>
                    {
                        await Act("consequence", new() { ["action"] = "done", ["id"] = e.Item.Id });
                        Show();
                    }), Ui.Btn("修改", () => Edit(() => EditConsequence(t, e.Item))), Ui.IconBtn(Icon.Delete24, $"取消后果：{e.Item.Effect}", async () =>
                    {
                        await Act("consequence", new() { ["action"] = "cancel", ["id"] = e.Item.Id });
                        Show();
                    }))), "Panel2", null, 12, 6))]);
            if (s.Consequences.Count == 0) body.With(Ui.Muted("还没有记下什么后果。"));
            body.With([Ui.Row(Ui.Text("各方态度", 14, true).Grow(100), Ui.Btn("改变态度", () => Edit(() => EditStanding(t, null)), icon: Icon.Add24)),
                .. s.Standings.Select(e => (UIElement)Ui.Row(Ui.Text($"{Ledger.Line(e.Item)}{(e.Item.Shown ? "" : "（玩家不知道）")}", 14).Grow(160), Ui.Btn("改变", () => Edit(() => EditStanding(t, e.Item))).Name($"改变{e.Item.Name}的态度"),
                    Ui.IconBtn(Icon.Delete24, $"删掉{e.Item.Name}的口碑", async () =>
                    {
                        await Act("standing", new() { ["who"] = e.Item.Id, ["remove"] = true });
                        Show();
                    })))]);
        }
        Show();
        await Shell.Current.Dialog("幕后", Ui.Col(12, Ui.Muted("只有 KP 知道。AI 主持会自己记，你可以改正。"), body), width: 620, opened: x => close = x);
    }

    private static async Task EditConsequence(HostTable t, Consequence? old)
    {
        var (cause, effect, knows, at) = (old?.Cause ?? "", old?.Effect ?? "", old?.Knows ?? "", old?.At ?? "");
        var when = old?.When switch { ConsequenceWhen.Scene => "scene", ConsequenceWhen.NextGame => "next_game", ConsequenceWhen.Day => "day", _ => "later" };
        var after = 0;
        await Shell.Current.Dialog(old is null ? "添加后果" : "修改后果", Ui.Col(12,
            Ui.Field("玩家做了什么", Ui.Input(cause, v => cause = v, "例如：烧掉账本", 200, true).Name("玩家做了什么")),
            Ui.Field("之后会怎样", Ui.Input(effect, v => effect = v, "例如：沈医生拒绝再给你们看诊", 300, true).Name("之后会怎样")),
            Ui.Field("谁知道这件事", Ui.Input(knows, v => knows = v, "不知道的人不会有反应", 200).Name("谁知道这件事")),
            Ui.Fields(Ui.Field("什么时候", Ui.Select([new("later", "合适的时候"), new("scene", "到某个地点时"), new("next_game", "下一局"), new("day", "过几天")], when, v => when = v).Name("什么时候")), Ui.Field("地点", Ui.Input(at, v => at = v, "选“到某个地点时”才填", 60).Name("兑现地点")), Ui.Field("从现在起过几天", Ui.Number(after, v => after = v, 0, 3650, "过几天兑现"), "选“过几天”才填"))), "保存", () => t.Session.Act("consequence", new() { ["action"] = old is null ? "add" : "edit", ["id"] = old?.Id ?? "", ["cause"] = cause, ["effect"] = effect, ["knows"] = knows, ["when"] = when, ["at"] = at, ["after_days"] = after > 0 ? after : null }), 520, "取消");
    }

    private static async Task EditStanding(HostTable t, Standing? old)
    {
        var (who, place, reason, heard, change, shown) = (old?.Name ?? "", old?.Place ?? "", "", "", "1", old?.Shown ?? false);
        await Shell.Current.Dialog(old is null ? "改变态度" : $"{old.Name}的态度", Ui.Col(12,
            old is null ? Ui.Fields(Ui.Field("人物或势力", Ui.Input(who, v => who = v, max: 60).Name("人物或势力")), Ui.Field("地点", Ui.Input(place, v => place = v, "同名势力在各地分别计算", 60).Name("所在地点"))) : null,
            Ui.Field("变化", Ui.Select([new("2", "好了很多"), new("1", "好一些"), new("-1", "差一些"), new("-2", "差了很多")], change, v => change = v).Name("态度变化")),
            Ui.Field("因为什么", Ui.Input(reason, v => reason = v, max: 200).Name("因为什么")), Ui.Field("对方怎么知道的", Ui.Input(heard, v => heard = v, "例如：亲眼看见、听护工说起", 100).Name("对方怎么知道的")),
            old?.Shown == true ? null : Ui.Check("玩家看得出来（原因也会显示）", shown, v => shown = v)), "保存", () => t.Session.Act("standing", new() { ["who"] = old?.Id ?? who, ["place"] = place, ["change"] = int.Parse(change), ["reason"] = reason, ["heard"] = heard, ["shown"] = shown }), 520, "取消");
    }

    /// <summary>找 AI 同伴聊天。</summary>
    public static async Task Talk(Table t, Seat me, Seat mate)
    {
        var text = "";
        await Shell.Current.Dialog($"和{mate.DisplayName}聊聊", Ui.Col(12,
            Ui.Muted("趁现在没事说说话。对方会按自己的性格回答，不会推进剧情。身边的人都听得到；想私下说，请用“递纸条”。"),
            Ui.Input("", v => text = v, $"{me.DisplayName}想说什么？", 2000, true).Name("想说的话")), "说出口", () =>
        {
            if (text.Trim().Length == 0) throw new CocException("先写下想说的话");
            // 对话框先关上，回答在对话里慢慢出来
            _ = Ui.Attempt(() => t.Talk(me.Id, mate.Id, text.Trim()));
            return Task.CompletedTask;
        }, 480, "取消");
    }

    /// <summary>选择纸条给谁。</summary>
    public static async Task Whisper(IReadOnlyList<Seat> others, IReadOnlyList<string> now, Action<IReadOnlyList<string>> done)
    {
        var picked = new HashSet<string>(now);
        await Shell.Current.Dialog("递纸条", Ui.Col(10, [Ui.Muted("之后发出的话只有选中的人和 KP 能看到，直到你取消选择。"),
            .. others.Select(s => Ui.Check(s.DisplayName, picked.Contains(s.Id), on => _ = on ? picked.Add(s.Id) : picked.Remove(s.Id)))]), "确定", () =>
        {
            done([.. others.Select(s => s.Id).Where(picked.Contains)]);
            return Task.CompletedTask;
        }, 420, "取消");
    }

    /// <summary>分组：给每名角色选一组。</summary>
    public static async Task Split(HostTable t)
    {
        var people = Core.Engine.Actions.Investigators(t.Session.State).ToList();
        var old = t.Session.State.Split;
        var titles = old?.Groups.Select(g => g.Title).ToList() ?? ["第一组", "第二组"];
        while (titles.Count < 4) titles.Add("");
        var of = people.Select((s, i) => (s.Id, At: old?.Groups.FindIndex(g => g.Seats.Contains(s.Id)) is >= 0 and var k ? k : i == 0 ? 0 : 1)).ToDictionary(x => x.Id, x => x.At);
        await Shell.Current.Dialog("分头行动", Ui.Col(12,
            Ui.Muted("之后各组只看得到自己这边的内容。组名所有人都能看到，不要剧透。分头时不能改动共用的地图。"),
            Ui.Fields(Enumerable.Range(0, 4).Select(i => Ui.Field($"第 {i + 1} 组的名字", Ui.Input(titles[i], v => titles[i] = v, i > 1 ? "用不到就留空" : "", 30).Name($"第 {i + 1} 组的名字")))),
            Ui.Fields(people.Select(p => Ui.Field(p.DisplayName, Ui.Select(Enumerable.Range(0, 4).Select(i => new Option(i.ToString(), $"第 {i + 1} 组")), of[p.Id].ToString(), v => of[p.Id] = int.Parse(v)).Name($"{p.DisplayName}在哪组"))))), "分组", () =>
            t.Session.Act("split_party", new()
            {
                ["action"] = "split",
                ["groups"] = new System.Text.Json.Nodes.JsonArray([.. Enumerable.Range(0, 4).Where(i => of.ContainsValue(i)).Select(i => (System.Text.Json.Nodes.JsonNode)new System.Text.Json.Nodes.JsonObject
                {
                    ["title"] = titles[i], ["members"] = new System.Text.Json.Nodes.JsonArray([.. people.Where(p => of[p.Id] == i).Select(p => (System.Text.Json.Nodes.JsonNode)p.Id)]),
                })]),
            }), 560, "取消");
    }

    /// <summary>选一个人帮忙。</summary>
    public static async Task Helper(IReadOnlyList<Seat> others, Func<string, Task> pick)
    {
        Action close = () => { };
        await Shell.Current.Dialog("请谁帮忙？", Ui.Col(10, [Ui.Muted("主持人会按规则决定能不能帮上忙，再重新说明。"),
            .. others.Select(s => Ui.Btn(s.DisplayName, async () =>
            {
                close();
                await pick(s.Id);
            }))]), width: 420, close: "取消", opened: x => close = x);
    }

    /// <summary>新增或修改一条桌规。</summary>
    public static async Task HouseRule(HostTable t, HouseRuleEvent? old, string text = "")
    {
        var now = old?.Text ?? text;
        await Shell.Current.Dialog(old is null ? "记成桌规" : "修改桌规", Ui.Col(12,
            Ui.Muted("以后遇到同类情况都照这条处理，AI 主持也会遵守。所有人都能看到，不要写进秘密。"),
            Ui.Input(now, v => now = v, "例如：推车里只能藏一个人", 300, true).Name("桌规内容")), "保存",
            () => t.Session.Act("house_rule", new() { ["id"] = old?.RuleId ?? "", ["text"] = now }), 480, "取消");
    }

    /// <summary>请主持人问问某人。只告诉主持人，不显示是谁提的。</summary>
    public static async Task Invite(Table t, string me)
    {
        Action close = () => { };
        var others = t.View.State.Seats.Where(s => s.Id != me && t.ReadyTargets.Contains(s.Id)).ToList();
        var content = Ui.Col(10, [Ui.Muted("主持人会在下一轮找机会让这个人参与进来，不会催促，也不显示是谁提的。"),
            .. others.Select(s => Ui.Btn(s.DisplayName, async () =>
            {
                await t.Invite(s.Id);
                close();
                Shell.Current.Toast("已经告诉主持人");
            }))]);
        await Shell.Current.Dialog("请主持人问问谁？", content, width: 420, close: "取消", opened: x => close = x);
    }

    /// <summary>两栏安全边界，新开一局和本局设置共用。</summary>
    public static Columns Limits(string lines, Action<string> setLines, string veils, Action<string> setVeils) => Ui.Fields(
        Ui.Field("不出现的内容", Ui.Input(lines, setLines, "例如：虐待动物、自残", 1000, true).Name("不出现的内容")),
        Ui.Field("淡化处理的内容", Ui.Input(veils, setVeils, "例如：血腥细节", 1000, true).Name("淡化处理的内容")));

    /// <summary>安全牌。按下立即生效，不问原因，也不显示是谁按的。</summary>
    public static async Task Safety(Table t)
    {
        // 不等选好哪一种，先安静下来
        Voice.Stop();
        Ambient.Stop();
        Action close = () => { };
        UIElement Row(SafetyKind kind, string hint) => Ui.Col(4, Ui.Btn(Desk.Name(kind), async () =>
        {
            close();
            await t.Safety(kind);
        }, Look.Primary), Ui.Muted(hint));
        await Shell.Current.Dialog("安全牌", Ui.Col(14,
            Ui.Muted("内容让你不舒服时随时可以按，不需要说明理由。按下后立刻停止生成，记录里不会写是谁按的。"),
            t.View.State.Paused ? null : Row(SafetyKind.Pause, "先停下来，等大家准备好再继续"),
            Row(SafetyKind.Soften, "一两句话带过这一段，不写细节"),
            Row(SafetyKind.Skip, "直接跳到之后的场景")), width: 420, close: "取消", opened: x => close = x);
    }

    public static async Task Recap(HostTable t)
    {
        var text = Ui.Rich("正在整理玩家视角的回顾…", 14);
        async Task Load(bool force)
        {
            text.Text = "正在整理玩家视角的回顾…";
            var r = await t.GenerateRecap(force);
            Ui.SetRich(text, r);
        }
        _ = Ui.Attempt(() => Load(false));
        await Shell.Current.Dialog("上次讲到", Ui.Col(12,
            Ui.Muted("仅基于玩家已亲身经历的可见记录生成，不包含 KP 摘要、模组内幕或隐藏信息。"),
            Ui.Box(text, "Panel2", null, 14, 6),
            Ui.Right(Ui.Btn("重新生成", () => Load(true), icon: Icon.ArrowClockwise24, busy: "生成中…"))), width: 580);
    }

    public static async Task SendHandout(HostTable t)
    {
        var title = "";
        var caption = "";
        var to = "public";
        var image = "";
        var preview = new Image { MaxHeight = 200, Stretch = Stretch.Uniform, Visibility = Visibility.Collapsed };
        var hint = Ui.Muted("尚未选择图片（支持 PNG / JPG / WebP / BMP，自动缩放至长边 1600px）", 12);
        await Shell.Current.Dialog("发放图片手书", Ui.Col(12,
            Ui.Row(Ui.Btn("选择图片", () =>
            {
                var files = Ui.PickFiles("选择手书图片", [".png", ".jpg", ".jpeg", ".webp", ".bmp"]);
                if (files.Length == 0) return;
                image = Ui.MakeHandout(File.ReadAllBytes(files[0]));
                preview.Source = Ui.DecodeDataUrl(image);
                preview.Visibility = Visibility.Visible;
                hint.Text = $"已选择：{Path.GetFileName(files[0])}";
                if (title.Length == 0) title = Path.GetFileNameWithoutExtension(files[0]);
            }, icon: Icon.Image24), hint.Grow(180)),
            preview,
            Ui.Field("手书标题", Ui.Input(title, v => title = v, "例如：旧收条、老水闸草图", 80)),
            Ui.Field("说明文字（可选）", Ui.Input(caption, v => caption = v, "给玩家的提示", 1000, true)),
            Ui.Field("发给谁", Ui.Select([new("public", "所有人"), new("kp", "仅自己"), .. Core.Engine.Actions.Investigators(t.Session.State).Select(x => new Option(x.Id, $"只给 {x.DisplayName}"))], to, v => to = v))),
            "发放", async () =>
            {
                if (image.Length == 0) throw new CocException("请先选择一张图片");
                var vis = to switch { "public" => Vis.Public, "kp" => Vis.Kp, _ => Vis.For(to) };
                await t.Session.SendHandout(title, caption, image, vis);
                Shell.Current.Toast("手书已发放");
            }, 540, "取消");
    }

    public static Task ViewHandout(HandoutEvent h)
    {
        var img = Ui.DecodeDataUrl(h.Image) is { } bmp ? new Image { Source = bmp, Stretch = Stretch.Uniform, MaxHeight = 640 } : null;
        return Shell.Current.Dialog(h.Title, Ui.Col(10, img, h.Caption.Length > 0 ? Ui.Text(h.Caption, 14).Story() : null), width: 760);
    }

    public static async Task Branch(HostTable t, GameEvent ev)
    {
        var name = $"{t.Title}（分支）";
        if (name.Length > 60) name = name[..60];
        Game? created = null;
        await Shell.Current.Dialog("从这里分支存档", Ui.Col(12,
            Ui.Muted($"将复制截止到第 {ev.Seq} 条记录的内容为新存档，原存档完全保留不动。"),
            Ui.Field("新存档名称", Ui.Input(name, v => name = v, max: 60))),
            "创建分支", () =>
            {
                created = t.Branch(ev.Seq, name);
                return Task.CompletedTask;
            }, 460, "取消");
        if (created is { } b && await Shell.Current.Confirm($"已创建分支“{b.Title}”", "是否立即切换到新分支继续游玩？", "立即打开"))
            Shell.Current.Replace(new PlayPage(new HostTable(Program.Services, b.Id)));
    }

    public static async Task Summary(HostTable t)
    {
        if (!t.IsKp && !await Shell.Current.Confirm("可能包含剧透", "前情摘要包含 KP 视角的信息，可能剧透模组内幕和隐藏线索。确定要查看吗？", "仍要查看")) return;
        var cur = t.Session.State.Summary;
        var text = cur?.Text ?? "";
        var box = Ui.Input(text, v => text = v, "还没有生成前情摘要，可以在这里手动编写。", 20000, true).Name("前情摘要").Story();
        box.MinHeight = 200;
        await Shell.Current.Dialog("前情摘要", Ui.Col(10,
            Ui.Muted(cur is { UpToSeq: > 0 } ? $"已压缩到第 {cur.UpToSeq} 条记录。修改后仅 KP 可见，下一轮 AI 将使用新的摘要。" : "当前还没有自动生成前情摘要，也可以手动补充。"),
            box), "保存", async () =>
        {
            await t.Session.SetSummary(text);
            Shell.Current.Toast("前情摘要已保存");
        }, 640, "关闭");
    }

    public static async Task Export(Table t)
    {
        var fmt = "md";
        var includePrivate = false;
        await Shell.Current.Dialog("导出记录", Ui.Col(12,
            Ui.Field("格式", Ui.Segments([new("md", "Markdown（.md）"), new("html", "网页（.html）")], fmt, v => fmt = v)),
            Ui.Check("包含私密内容", includePrivate, v => includePrivate = v),
            Ui.Muted("默认不包含私密内容。网页文件可直接在浏览器里打开和打印。")),
            "导出", () =>
            {
                var v = t.View;
                var ext = fmt == "html" ? "html" : "md";
                var text = fmt == "html"
                    ? AiCoc.Core.Data.Transcript.ToHtml(t.Title, t.System, v.State.Seats, v.Log, includePrivate)
                    : AiCoc.Core.Data.Transcript.ToMarkdown(t.Title, t.System, v.State.Seats, v.Log, includePrivate);
                var filter = fmt == "html" ? "网页文件|*.html" : "Markdown 文件|*.md";
                if (Ui.SaveFile($"{t.Title}.{ext}", System.Text.Encoding.UTF8.GetBytes(text), filter)) Shell.Current.Toast("记录已导出");
                return Task.CompletedTask;
            }, 460, "取消");
    }

    public static async Task AddSeat(HostTable t)
    {
        var cards = Program.Services.Store.Characters().Where(c => c.System == t.System).ToList();
        var control = SeatControl.Ai;
        var cardId = cards.FirstOrDefault()?.Id ?? "";
        var name = "";
        await Shell.Current.Dialog("添加座位", Ui.Col(12,
            Ui.Field("由谁扮演", Ui.Segments([new("Ai", "AI"), new("Local", "本机玩家"), new("Remote", "局域网玩家")], control.ToString(), v => control = Enum.Parse<SeatControl>(v))),
            Ui.Field("角色卡", Ui.Select(cards.Select(c => new Option(c.Id, c.Name)).Prepend(new("", control == SeatControl.Remote ? "由加入者自带" : "请选择")), cardId, v => cardId = v)),
            Ui.Field("玩家称呼（可选）", Ui.Input(name, v => name = v, max: 40))),
            "添加", async () => await t.AddSeat(control, name, cards.Find(c => c.Id == cardId)), 480, "取消");
    }

    public static async Task EditSeat(HostTable t, Seat seat)
    {
        var cards = Program.Services.Store.Characters().Where(c => c.System == t.System).ToList();
        var cardId = seat.Character?.Id ?? cards.FirstOrDefault()?.Id ?? "";
        await Shell.Current.Dialog($"为 {seat.DisplayName} 更换角色卡", Ui.Col(12,
            seat.Character is not null ? Ui.Muted("换卡后新角色会按新卡的初始状态入场。如需保留旧角色本局的变化，请先在“结团”里结算。") : null,
            Ui.Field("角色卡", Ui.Select(cards.Select(c => new Option(c.Id, c.Occupation.Length > 0 ? $"{c.Name}（{c.Occupation}）" : c.Name)).Prepend(new("", "请选择")), cardId, v => cardId = v))),
            "确定", async () =>
            {
                var card = cards.Find(c => c.Id == cardId) ?? throw new CocException("请先选择角色卡");
                await t.UpdateSeat(seat.Id, seat.Control, seat.Name, card);
                Shell.Current.Toast("已更换角色卡");
            }, 480, "取消");
    }

    public static async Task RenameSeat(HostTable t, Seat seat)
    {
        var name = seat.Name;
        await Shell.Current.Dialog("修改称呼", Ui.Col(12, Ui.Field("玩家称呼", Ui.Input(name, v => name = v, max: 40))),
            "保存", async () => await t.UpdateSeat(seat.Id, seat.Control, name, seat.Character), 420, "取消");
    }

    public static Task Usage(HostTable t)
    {
        var body = new VStack { Spacing = 12 };
        void Show()
        {
            body.Children.Clear();
            var u = t.Usage;
            var tot = u.TotalTokens;
            var hitRate = tot.Input > 0 ? $"{tot.CacheRead * 100.0 / tot.Input:0}%" : "—";
            body.With(
                Ui.Panel("本局累计", null,
                    new Columns { MinColumn = 105, Spacing = 8 }.With([
                        Ui.StatBox("输入 token", Ui.Num(tot.Input.ToString("N0"), 16, true)),
                        Ui.StatBox("缓存命中", Ui.Num(tot.CacheRead.ToString("N0"), 16, true), Ui.Muted($"命中率 {hitRate}", 11)),
                        Ui.StatBox("输出 token", Ui.Num(tot.Output.ToString("N0"), 16, true)),
                        Ui.StatBox("估算费用", Ui.Num(GameUsage.FormatCosts(u.TotalCosts), 15, true)),
                    ]),
                    tot.CacheWrite > 0 ? Ui.Muted($"缓存写入：{tot.CacheWrite:N0} token", 12) : null,
                    Ui.Muted("金额按接口设置中填写的每百万 token 单价估算，未填单价时只统计 token 数。", 12)));
            if (u.Turns.Count == 0) body.Children.Add(Ui.Muted("本局还没有记录到 token 用量。"));
            else
            {
                body.Children.Add(Ui.Text($"最近记录（共 {u.Turns.Count} 条）", 14, true));
                foreach (var turn in u.Turns.AsEnumerable().Reverse().Take(50))
                {
                    var role = turn.Role switch { "kp" => "KP", "player" => "队友", "summary" => "摘要", "vision" => "读图", _ => turn.Role };
                    var time = DateTimeOffset.FromUnixTimeMilliseconds(turn.Ts).ToLocalTime().ToString("HH:mm");
                    var cache = turn.Tokens.CacheRead > 0 ? $"（缓存 {turn.Tokens.CacheRead:N0}）" : "";
                    var cost = turn.Cost is { } c ? GameUsage.FormatCost(c, turn.Currency) : "—";
                    body.Children.Add(Ui.Line(
                        Ui.Col(0, Ui.Text($"{role} · {turn.ProfileName}", 13, true), Ui.Muted($"{time} · {turn.Model}", 11)),
                        Ui.Num($"入 {turn.Tokens.Input:N0}{cache}　出 {turn.Tokens.Output:N0}　{cost}", 12)));
                }
            }
            if (!tot.Empty)
                body.Children.Add(Ui.Right(Ui.Btn("清零统计", async () =>
                {
                    if (!await Shell.Current.Confirm("清零本局用量统计？", "不会影响存档进度。", "清零", true)) return;
                    t.ClearUsage();
                    Show();
                }, Look.Danger)));
        }
        Show();
        return Shell.Current.Dialog("用量统计", body, width: 620);
    }
}
