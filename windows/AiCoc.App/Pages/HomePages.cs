using System.Text.RegularExpressions;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

public sealed class HomePage : PageView
{
    public override string Title => "跑团";
    public override IEnumerable<UIElement> Actions =>
        [Ui.Btn("加入房间", () => Shell.Open(new JoinPage()), icon: Icon.PeopleTeam24), Ui.Btn("新开一局", () => Shell.Open(new NewGamePage()), Look.Primary, Icon.Add24)];

    public override void Refresh()
    {
        var games = S.Store.Games();
        Content = Ui.Col(14,
            UpdatePanel.Banner(Refresh),
            S.Store.Profiles().Count > 0 ? null : Ui.Note(Ui.Row(Ui.Text("还没有配置 LLM 接口，AI 暂时不能参与。").Grow(200), Ui.Btn("去设置", () => Shell.Go("settings")))),
            games.Count > 0 ? null : S.Store.Characters().Count > 0 ? Ui.Empty("还没有存档。角色卡已经有了，可以新开一局。") : Ui.Empty("还没有存档。准备好角色卡，就可以新开一局。", Ui.Btn("载入示例模组和角色", () => RpgUi.Samples(Refresh))),
            Ui.List(games.Select(UIElement? (g) =>
            {
                var kp = g.Seats.Find(s => s.Id == Seat.KpId)?.Control == SeatControl.Ai ? "AI 主持" : "我主持";
                var who = string.Join('、', g.Seats.Where(s => s.Character is not null).Select(s => s.DisplayName));
                var item = Ui.Item(Ui.Col(2, Ui.Head(g.Title, 16), Ui.Muted($"{RpgSystem.ShortLabel(g.System)} · {kp} · {(who.Length > 0 ? who : "等待玩家")}"), Ui.Muted(DateTimeOffset.FromUnixTimeMilliseconds(g.UpdatedAt).ToLocalTime().ToString("M月d日 HH:mm"), 12)),
                    g.Title, () => Shell.Open(new PlayPage(new HostTable(S, g.Id))));
                return Ui.Row(item.Grow(200), Ui.IconBtn(Icon.MoreHorizontal24, $"管理{g.Title}", () => Manage(g)));
            })));
    }

    private async Task Manage(Game g)
    {
        var title = g.Title;
        var delete = false;
        Action close = () => { };
        await Shell.Dialog("管理存档", Ui.Col(14, Ui.Field("名称", Ui.Input(title, v => title = v, max: 60)), Ui.Row(
            Ui.Btn("导出这一局", async () =>
            {
                var data = await Task.Run(() => Backup.Export(S.Store, g.Id));
                if (Ui.SaveFile($"{g.Title}.zip", data)) Shell.Toast("存档已导出");
            }, icon: Icon.ArrowUpload24),
            Ui.Btn("删除存档", () =>
            {
                delete = true;
                close();
            }, icon: Icon.Delete24))), "保存", () =>
        {
            if (title.Trim().Length > 0 && title.Trim() != g.Title) S.Store.Save(g with { Title = title.Trim() }, g.UpdatedAt);
            return Task.CompletedTask;
        }, 460, opened: x => close = x);
        if (delete && await Shell.Confirm($"删除存档“{g.Title}”？", "这一局的全部记录会被删除，无法恢复。", "删除", true)) S.Store.DeleteGame(g.Id);
        Refresh();
    }
}

public sealed class NewGamePage : PageView
{
    private sealed class Slot
    {
        public required string Id { get; init; }
        public SeatControl Control { get; set; }
        public string Name { get; set; } = "";
        public string Card { get; set; } = "";
    }

    private RuleSystem _system = RpgUi.Last;
    private bool _aiKp = true;
    private readonly List<Slot> _slots = [new() { Id = "p1", Name = "我" }];
    private string _title = "", _module = "", _house = "", _model = "";
    private readonly HashSet<string> _books = [];

    public override string Title => "新开一局";

    public override void Refresh()
    {
        var cards = S.Store.Characters().Where(c => c.System == _system).ToList();
        var books = S.Store.Books().Where(b => b.System is null || b.System == _system).ToList();
        var pc = RpgSystem.PcOf(_system);
        var profiles = S.Store.Profiles();
        var stories = books.Where(b => b.Role == BookRole.Story).ToList();
        var rules = books.Where(b => b.Role == BookRole.Rules).ToList();
        VStack? Choose(string title, List<Book> of) => of.Count == 0 ? null
            : Ui.Col(6, [Ui.Text(title, 14, true), .. of.Select(b => Ui.Check(b.Title, _books.Contains(b.Id), v => _ = v ? _books.Add(b.Id) : _books.Remove(b.Id)))]);

        UIElement SlotRow(Slot s) => Ui.Box(Ui.Row(Ui.Fields(
                Ui.Field("由谁扮演", Ui.Select([new("Local", "本机玩家"), new("Ai", "AI"), new("Remote", "局域网玩家")], s.Control.ToString(), v =>
                {
                    s.Control = Enum.Parse<SeatControl>(v);
                    Refresh();
                })),
                Ui.Field("角色卡", Ui.Select(cards.Select(c => new Option(c.Id, c.Occupation.Length > 0 ? $"{c.Name}（{c.Occupation}）" : c.Name)).Prepend(new("", s.Control == SeatControl.Remote ? "由加入者自带" : "请选择")), s.Card, v => s.Card = v)),
                Ui.Field("玩家称呼", Ui.Input(s.Name, v => s.Name = v, max: 40))).Grow(300),
            _slots.Count < 2 ? null : Ui.IconBtn(Icon.Delete24, $"移除这名{pc}", () =>
            {
                _slots.Remove(s);
                Refresh();
                return Task.CompletedTask;
            })), "Panel2", null, 12, 6);

        Content = Ui.Col(16,
            Ui.Panel("规则", null, RpgUi.Pick(_system, v =>
            {
                _system = v;
                foreach (var s in _slots) s.Card = "";
                _module = "";
                _books.Clear();
                Refresh();
            }), _system != RuleSystem.Custom ? null : Ui.Muted("通用规则可以玩任何掷骰方式。选用一本规则书，或在下面“给 AI 的额外要求”里写明：检定用什么骰子、怎样算成功、受伤和恢复怎么处理。"),
                Choose("规则书", rules),
                rules.Count == 0 ? Ui.Muted("可以在“资料库 → 规则书”导入自己的规则书，再到这里选用。") : _system == RuleSystem.Custom ? null : Ui.Muted("规则书在这里作为补充，例如新的法术或房规。内置规则的掷骰计算不变；想完全按自己的书玩，请选“通用规则”。")),
            Ui.Panel("你的身份", null, Ui.Segments([new("ai", $"我当{pc}，AI 主持"), new("me", "我当 KP")], _aiKp ? "ai" : "me", v =>
            {
                _aiKp = v == "ai";
                if (_aiKp && _slots.All(s => s.Control != SeatControl.Local)) (_slots[0].Control, _slots[0].Name) = (SeatControl.Local, "我");
                if (!_aiKp)
                    foreach (var s in _slots.Where(s => s.Control == SeatControl.Local)) (s.Control, s.Name) = (SeatControl.Ai, "");
                Refresh();
            })),
            Ui.Panel(pc, Ui.Btn("添加一名", () =>
            {
                _slots.Add(new() { Id = $"p{_slots.Max(s => int.Parse(s.Id[1..])) + 1}", Control = SeatControl.Ai });
                Refresh();
            }, icon: Icon.Add24).Enabled(_slots.Count < 8),
                [
                    cards.Count > 0 ? null : Ui.Note(Ui.Row(Ui.Text($"还没有{RpgSystem.ShortLabel(_system)}的角色卡。").Grow(120), Ui.Btn("去准备", () => Shell.Go("characters")))),
                    .. _slots.Select(SlotRow),
                    Ui.Muted("多名本机玩家可以轮流使用这台电脑。局域网玩家需要在开局后打开房间，由这台电脑做房主。"),
                ]),
            Ui.Panel("故事", null,
                Ui.Fields(
                    Ui.Field("模组", Ui.Select(books.Where(b => b.Role == BookRole.Module).Select(b => new Option(b.Id, b.Title)).Prepend(new("", _aiKp ? "无，由 AI 即兴创作" : "无")), _module, v => _module = v)),
                    Ui.Field("存档名称", Ui.Input(_title, v => _title = v, "留空则用模组名", 60)),
                    profiles.Count < 2 ? null : Ui.Field("本局模型", Ui.Select(profiles.Select(p => new Option(p.Id, p.Name)).Prepend(new("", "按设置")), _model, v => _model = v))),
                Choose("故事书", stories),
                Ui.Field("给 AI 的额外要求", Ui.Input(_house, v => _house = v, _system == RuleSystem.Custom ? "例如：检定掷 2D6 加属性，10 以上完全成功，7–9 有代价地成功，6 以下失败。" : "例如：节奏慢一点；多描写气味；不要出现枪战。", 4000, true))),
            Ui.Right(Ui.Btn("开始", () => Start(cards, books), Look.Primary, Icon.Play24)));
    }

    private void Start(List<Character> cards, List<Book> books)
    {
        var chosen = _slots.Select(s => (Slot: s, Character: cards.Find(c => c.Id == s.Card))).ToList();
        if (chosen.Any(x => x.Slot.Control != SeatControl.Remote && x.Character is null)) throw new CocException($"请给每名{RpgSystem.PcOf(_system)}选择角色卡");
        var names = chosen.Select(x => x.Character?.Name).OfType<string>().ToList();
        if (names.Distinct().Count() != names.Count) throw new CocException("角色不能重名，请先改名或换一张卡");
        var now = Store.Now;
        var game = new Game
        {
            Id = Guid.NewGuid().ToString(), System = _system, CreatedAt = now, UpdatedAt = now, House = _house, ModuleId = _module.Length > 0 ? _module : null, BookIds = [.. _books],
            Title = _title.Trim() is { Length: > 0 } t ? t : books.Find(b => b.Id == _module)?.Title ?? "未命名的故事",
            Models = _model.Length > 0 ? new() { ["kp"] = _model } : [],
            Seats =
            [
                new() { Id = Seat.KpId, Name = "KP", Control = _aiKp ? SeatControl.Ai : SeatControl.Local },
                .. chosen.Select(x => new Seat { Id = x.Slot.Id, Control = x.Slot.Control, Character = x.Character, Name = x.Slot.Name.Trim() is { Length: > 0 } n ? n : x.Slot.Control == SeatControl.Ai ? "AI" : "玩家" }),
            ],
        };
        S.Store.Save(game);
        Shell.Replace(new PlayPage(new HostTable(S, game.Id)));
    }
}

public sealed class JoinPage : PageView
{
    private static readonly Regex Address = new(@"^(?:ws://)?([\w.-]+)(?::([0-9]{1,5}))?/?$");

    private GuestTable? _table;
    private string _card = "", _addr = "", _code = "", _name = "";
    private string _shown = "";

    public override string Title => _table?.Title is { Length: > 0 } t ? t : "加入房间";

    public JoinPage()
    {
        if (S.Store.Setting<JoinInfo>("lastRoom") is not { } last) return;
        (_addr, _code, _name) = ($"{last.Host}:{last.Port}", last.Code, last.Name);
    }

    public override void Closed() => Disconnect();
    private void Disconnect()
    {
        if (_table is not { } t) return;
        t.Changed -= Update;
        t.Notice -= Toast;
        t.Dispose();
        _table = null;
    }
    private static void Toast(string s) => Shell.Toast(s, true);

    public override void Refresh()
    {
        _shown = "";
        if (_table is null) Form();
        else Update();
    }

    private void Form() => Content = Ui.Panel(null, null,
        Ui.Fields(Ui.Field("房间地址", Ui.Input(_addr, v => _addr = v, "192.168.1.5:38917"), "房主屏幕上显示的地址"), Ui.Field("房间码", Ui.Input(_code, v => _code = v, max: 20)), Ui.Field("你的称呼", Ui.Input(_name, v => _name = v, max: 40))),
        Ui.Muted("需要与房主在同一个 WiFi 或 Tailscale 网络里。"),
        Ui.Right(Ui.Btn("加入", Join, Look.Primary)));

    private void Join()
    {
        var m = Address.Match(Dice.Address(_addr));
        var port = m.Groups[2].Success ? int.Parse(m.Groups[2].Value) : 38917;
        if (!m.Success || port is < 1 or > 65535) throw new CocException("房间地址的格式类似 192.168.1.5:38917");
        if (_name.Trim().Length == 0 || _code.Trim().Length == 0) throw new CocException("请填写称呼和房间码");
        var info = new JoinInfo(m.Groups[1].Value, port, Dice.Address(_code), _name.Trim());
        // 同一个房间沿用上次的身份，直接回到原座位
        if (S.Store.Setting<JoinInfo>("lastRoom") is { Token: { } token } last && (last.Host, last.Port, last.Code) == (info.Host, info.Port, info.Code)) info = info with { Token = token };
        _table = new(S, info);
        _table.Changed += Update;
        _table.Notice += Toast;
        Update();
    }

    private void Update()
    {
        if (_table is not { } t) return;
        var g = t.Guest;
        if (g.Status == GuestStatus.Playing)
        {
            t.Changed -= Update;
            t.Notice -= Toast;
            // 移交给跑团页，由它负责断开
            _table = null;
            Shell.Replace(new PlayPage(t));
            return;
        }
        var sig = $"{g.Status}{g.Reason}{Json.Write(g.Open)}";
        if (sig == _shown) return;
        _shown = sig;
        Shell.UpdateHeader();
        var back = Ui.Btn(g.Status == GuestStatus.Denied ? "返回" : "取消", () =>
        {
            Disconnect();
            Refresh();
            Shell.UpdateHeader();
        });
        Content = g.Status switch
        {
            GuestStatus.Denied => Ui.Empty(g.Reason, back),
            GuestStatus.Waiting => Ui.Empty("已连接，等待房主同意…", back),
            GuestStatus.Lobby => Lobby(t),
            GuestStatus.Offline => Ui.Empty("连不上房主，正在重试。请确认地址正确、在同一网络，且房主电脑的防火墙允许本软件。", back),
            _ => Ui.Empty("正在连接…", back),
        };
    }

    private Border Lobby(GuestTable t)
    {
        var cards = S.Store.Characters().Where(c => c.System == t.System).ToList();
        var open = t.Guest.Open;
        return Ui.Panel("选择座位", null, [
            Ui.Muted($"这一局用的规则：{RpgSystem.Label(t.System)}"),
            cards.Count > 0 || open.All(s => s.Character is not null) ? null : Ui.Muted($"你还没有{RpgSystem.ShortLabel(t.System)}的角色卡，请先到“角色卡”页准备一张。"),
            open.Count > 0 ? null : Ui.Muted("没有空座位了，请让房主添加或释放一个。"),
            open.All(s => s.Character is not null) ? null : Ui.Field("自带的角色卡", Ui.Select(cards.Select(c => new Option(c.Id, c.Name)).Prepend(new("", "请选择")), _card, v => _card = v)),
            .. open.Select(s => Ui.Line(Ui.Text(s.Character is { } c ? $"{c.Name}　{c.Occupation}" : $"{s.Name}（自带角色卡）"), Ui.Btn("坐这里", () =>
            {
                var mine = s.Character is null ? cards.Find(c => c.Id == _card) ?? throw new CocException("请先选择自带的角色卡") : null;
                t.Guest.Sit(s.Id, mine);
            }, Look.Primary))),
        ]);
    }
}
