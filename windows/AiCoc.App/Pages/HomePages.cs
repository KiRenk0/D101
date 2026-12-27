using System.Text.RegularExpressions;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

public sealed class HomePage : PageView
{
    public override string Title => "跑团";
    public override IEnumerable<UIElement> Actions =>
        [Ui.Btn("战役", () => Shell.Open(new CampaignsPage()), icon: Icon.BookStar24), Ui.Btn("加入房间", () => Shell.Open(new JoinPage()), icon: Icon.PeopleTeam24), Ui.Btn("新开一局", () => Shell.Open(new NewGamePage()), Look.Primary, Icon.Add24)];

    public override void Refresh()
    {
        var games = S.Store.Games();
        var camps = S.Store.Campaigns().ToDictionary(c => c.Id, c => c.Title);
        Content = Ui.Col(14,
            UpdatePanel.Banner(Refresh),
            S.Store.Profiles().Count > 0 ? null : Ui.Note(Ui.Row(Ui.Text("还没有配置 LLM 接口，AI 暂时不能参与。").Grow(200), Ui.Btn("去设置", () => Shell.Go("settings")))),
            games.Count > 0 ? null : S.Store.Characters().Count > 0 ? Ui.Empty("还没有存档。角色卡已经有了，可以新开一局。") : Ui.Empty("还没有存档。准备好角色卡，就可以新开一局。", Ui.Btn("载入示例模组和角色", () => RpgUi.Samples(Refresh))),
            Ui.List(games.Select(UIElement? (g) =>
            {
                var kp = g.Seats.Find(s => s.Id == Seat.KpId)?.Control == SeatControl.Ai ? "AI 主持" : "我主持";
                var who = string.Join('、', g.Seats.Where(s => s.Character is not null).Select(s => s.DisplayName));
                var camp = g.CampaignId is { } cid && camps.TryGetValue(cid, out var cn) ? $" · 战役：{cn}" : "";
                var item = Ui.Item(Ui.Col(2, Ui.Head(g.Title, 16), Ui.Muted($"{RpgSystem.ShortLabel(g.System)} · {kp} · {(who.Length > 0 ? who : "等待玩家")}{camp}"), Ui.Muted(DateTimeOffset.FromUnixTimeMilliseconds(g.UpdatedAt).ToLocalTime().ToString("M月d日 HH:mm"), 12)),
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

public sealed class CampaignsPage : PageView
{
    public override string Title => "战役";
    public override string Section => "play";
    public override IEnumerable<UIElement> Actions => [Ui.Btn("新建战役", () => Edit(null), Look.Primary, Icon.Add24)];

    public override void Refresh()
    {
        var list = S.Store.Campaigns();
        Content = Ui.Col(14,
            Ui.Muted("把多局跑团串成一个战役：结团时沉淀已知事实、人物关系与遗留线索，下一局开局时自动带入。"),
            list.Count == 0 ? Ui.Empty("还没有战役。点击“新建战役”，或在结团时保存到战役。") : null,
            Ui.List(list.Select(UIElement? (c) => Ui.Box(Ui.Col(8,
                Ui.Row(Ui.Head(c.Title, 16).Grow(120), Ui.Muted(RpgSystem.ShortLabel(c.System), 12)),
                Ui.Muted($"事实 {c.Facts.Count} 条 · 关系 {c.Relations.Count} 条 · 遗留线索 {c.OpenClues.Count} 条{(c.Memories is { Count: > 0 } ms ? $" · 共同回忆 {ms.Count} 条" : "")}", 13),
                c.Facts.Count > 0 ? Ui.Text(string.Join("；", c.Facts.Take(2)), 13).Story() : null,
                Ui.Row(
                    Ui.Btn("续开下一局", () => Shell.Open(new NewGamePage(c.Id)), Look.Primary, Icon.Play24),
                    Ui.Btn("编辑", () => Edit(c), icon: Icon.Edit24),
                    Ui.IconBtn(Icon.Delete24, $"删除战役{c.Title}", async () =>
                    {
                        if (!await Shell.Confirm($"删除战役“{c.Title}”？", "关联的存档不会被删除，只会解除关联。", "删除", true)) return;
                        S.Store.DeleteCampaign(c.Id);
                        Refresh();
                    })))))));
    }

    private async Task Edit(Campaign? existing)
    {
        static List<string> Lines(string raw) => [.. raw.ReplaceLineEndings("\n").Split('\n').Select(x => x.Trim()).Where(x => x.Length > 0)];
        var title = existing?.Title ?? "";
        var system = existing?.System ?? RpgUi.Last;
        var facts = string.Join('\n', existing?.Facts ?? []);
        var rels = string.Join('\n', existing?.Relations ?? []);
        var clues = string.Join('\n', existing?.OpenClues ?? []);
        await Shell.Dialog(existing is null ? "新建战役" : "编辑战役", Ui.Col(12,
            Ui.Field("战役名称", Ui.Input(title, v => title = v, "例如：江南水脉", 60)),
            existing is null ? Ui.Field("适用规则", RpgUi.Pick(system, v => system = v)) : null,
            Ui.Field("已知事实（每行一条）", Ui.Input(facts, v => facts = v, "上一局已确认的事实", 8000, true)),
            Ui.Field("人物关系（每行一条）", Ui.Input(rels, v => rels = v, "NPC 的态度、盟友或敌人", 4000, true)),
            Ui.Field("遗留线索（每行一条）", Ui.Input(clues, v => clues = v, "尚未解开的线索或悬念", 4000, true))),
            "保存", () =>
            {
                var name = title.Trim();
                if (name.Length == 0) throw new CocException("请填写战役名称");
                var now = Store.Now;
                var next = (existing ?? new Campaign { Id = Guid.NewGuid().ToString(), System = system, CreatedAt = now }) with
                {
                    Title = name.Length > 60 ? name[..60] : name,
                    Facts = Lines(facts),
                    Relations = Lines(rels),
                    OpenClues = Lines(clues),
                    UpdatedAt = now,
                };
                S.Store.Save(next, now);
                Refresh();
                return Task.CompletedTask;
            }, 600, "取消");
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
    private string _title = "", _module = "", _house = "", _model = "", _campaign = "", _lines = "", _veils = "";
    private Pace _pace = new();
    private readonly HashSet<string> _books = [];

    public NewGamePage(string? campaignId = null)
    {
        if (campaignId is { Length: > 0 } && Program.Services.Store.Campaign(campaignId) is { } c)
        {
            _system = c.System;
            _campaign = c.Id;
            FillCampaignCards(c);
        }
    }

    private void FillCampaignCards(Campaign c)
    {
        var cards = Program.Services.Store.Characters().Where(x => x.System == c.System).ToList();
        var ids = c.CharacterIds.Where(id => cards.Any(x => x.Id == id)).ToList();
        if (ids.Count == 0 || _slots.Any(s => s.Card.Length > 0)) return;
        _slots.Clear();
        for (var i = 0; i < Math.Min(8, ids.Count); i++)
            _slots.Add(new() { Id = $"p{i + 1}", Control = i == 0 && _aiKp ? SeatControl.Local : SeatControl.Ai, Name = i == 0 && _aiKp ? "我" : "", Card = ids[i] });
    }

    public override string Title => "新开一局";

    public override void Refresh()
    {
        var cards = S.Store.Characters().Where(c => c.System == _system).ToList();
        var books = S.Store.Books().Where(b => b.System is null || b.System == _system).ToList();
        var camps = S.Store.Campaigns().Where(c => c.System == _system).ToList();
        var activeCamp = camps.Find(c => c.Id == _campaign);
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
                _campaign = "";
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
                    Ui.Field("所属战役（可选）", Ui.Select(camps.Select(c => new Option(c.Id, c.Title)).Prepend(new("", "无")), _campaign, v =>
                    {
                        _campaign = v;
                        if (camps.Find(c => c.Id == v) is { } camp) FillCampaignCards(camp);
                        Refresh();
                    })),
                    Ui.Field("存档名称", Ui.Input(_title, v => _title = v, "留空则用模组名", 60)),
                    profiles.Count < 2 ? null : Ui.Field("本局模型", Ui.Select(profiles.Select(p => new Option(p.Id, p.Name)).Prepend(new("", "按设置")), _model, v => _model = v))),
                activeCamp is null ? null : Ui.Muted($"将继承《{activeCamp.Title}》：已知事实 {activeCamp.Facts.Count} 条、人物关系 {activeCamp.Relations.Count} 条、遗留线索 {activeCamp.OpenClues.Count} 条。"),
                Choose("故事书", stories),
                Ui.Field("给 AI 的额外要求", Ui.Input(_house, v => _house = v, _system == RuleSystem.Custom ? "例如：检定掷 2D6 加属性，10 以上完全成功，7–9 有代价地成功，6 以下失败。" : "例如：节奏慢一点；多描写气味；不要出现枪战。", 4000, true))),
            Ui.Panel("节奏", null, Ui.Muted("大家先说好怎么玩。开局后可以在“本局设置”里修改。"), PlayDialogs.Pacing(_pace, v => _pace = v)),
            Ui.Panel("安全边界", null, Ui.Muted("可以不填。AI 主持和 AI 队友都会遵守；开局后可以在“本局设置”里修改。"), PlayDialogs.Limits(_lines, v => _lines = v, _veils, v => _veils = v)),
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
            Id = Guid.NewGuid().ToString(), System = _system, CreatedAt = now, UpdatedAt = now, House = _house, Pace = _pace == new Pace() ? null : _pace, Lines = _lines.Trim() is { Length: > 0 } l ? l : null, Veils = _veils.Trim() is { Length: > 0 } w ? w : null, ModuleId = _module.Length > 0 ? _module : null, BookIds = [.. _books],
            CampaignId = _campaign.Length > 0 ? _campaign : null,
            Title = _title.Trim() is { Length: > 0 } t ? t : books.Find(b => b.Id == _module)?.Title ?? "未命名的故事",
            Models = _model.Length > 0 ? new() { ["kp"] = _model } : [],
            Seats =
            [
                new() { Id = Seat.KpId, Name = "KP", Control = _aiKp ? SeatControl.Ai : SeatControl.Local },
                .. chosen.Select(x => new Seat { Id = x.Slot.Id, Control = x.Slot.Control, Character = x.Character, Name = x.Slot.Name.Trim() is { Length: > 0 } n ? n : x.Slot.Control == SeatControl.Ai ? "AI" : "玩家" }),
            ],
        };
        S.Store.Save(game);
        if (game.CampaignId is { } cid && S.Store.Campaign(cid) is { } camp)
        {
            var cids = camp.CharacterIds.Concat(chosen.Select(x => x.Character?.Id).OfType<string>()).Distinct().ToList();
            S.Store.Save(camp with { CharacterIds = cids, UpdatedAt = now }, now);
        }
        Shell.Replace(new PlayPage(new HostTable(S, game.Id)));
    }
}

public sealed class JoinPage : PageView
{
    private static readonly Regex Address = new(@"^(?:ws://)?([\w.-]+)(?::([0-9]{1,5}))?/?$");

    private GuestTable? _table;
    private RoomScanner? _scanner;
    private List<DiscoveredRoom> _found = [];
    private readonly VStack _nearby = new() { Spacing = 6 };
    private UiTextBox? _addrBox, _codeBox;
    private string _card = "", _addr = "", _code = "", _name = "";
    private string _shown = "";

    public override string Title => _table?.Title is { Length: > 0 } t ? t : "加入房间";

    public JoinPage()
    {
        if (S.Store.Setting<JoinInfo>("lastRoom") is not { } last) return;
        (_addr, _code, _name) = ($"{last.Host}:{last.Port}", last.Code, last.Name);
    }

    public override void Closed()
    {
        StopScanner();
        Disconnect();
    }

    private void StartScanner()
    {
        if (_scanner is not null) return;
        _scanner = new RoomScanner(list =>
        {
            _found = list;
            RenderNearby();
        });
        RenderNearby();
    }

    private void StopScanner()
    {
        _scanner?.Dispose();
        _scanner = null;
    }

    private void RenderNearby()
    {
        _nearby.Children.Clear();
        if (_found.Count == 0)
        {
            _nearby.Children.Add(Ui.Muted("正在搜索同一局域网内的房间…"));
            return;
        }
        foreach (var r in _found)
        {
            var room = r;
            var meta = $"{RpgSystem.ShortLabel(room.System)} · {room.Host}:{room.Port} · {room.Seated} 人在玩 · {room.Open} 空位";
            _nearby.Children.Add(Ui.Item(Ui.Col(2, Ui.Text(room.Title, 14, true), Ui.Muted(meta, 12)), room.Title, () =>
            {
                _addr = $"{room.Host}:{room.Port}";
                if (_addrBox is not null) _addrBox.Text = _addr;
                _codeBox?.Focus();
                Shell.Toast("已填入房间地址，请输入房间码");
            }));
        }
    }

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

    private void Form()
    {
        _addrBox = Ui.Input(_addr, v => _addr = v, "192.168.1.5:38917");
        _codeBox = Ui.Input(_code, v => _code = v, max: 20);
        Content = Ui.Col(14,
            Ui.Panel(null, null,
                Ui.Fields(Ui.Field("房间地址", _addrBox, "房主屏幕上显示的地址"), Ui.Field("房间码", _codeBox), Ui.Field("你的称呼", Ui.Input(_name, v => _name = v, max: 40))),
                Ui.Muted("需要与房主在同一个 WiFi 或 Tailscale 网络里。"),
                Ui.Right(Ui.Btn("加入", Join, Look.Primary))),
            Ui.Panel("附近房间（局域网自动发现）", null, _nearby));
        StartScanner();
    }

    private void Join()
    {
        var m = Address.Match(Dice.Address(_addr));
        var port = m.Groups[2].Success ? int.Parse(m.Groups[2].Value) : 38917;
        if (!m.Success || port is < 1 or > 65535) throw new CocException("房间地址的格式类似 192.168.1.5:38917");
        if (_name.Trim().Length == 0 || _code.Trim().Length == 0) throw new CocException("请填写称呼和房间码");
        StopScanner();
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
            Ui.Row(Ui.Btn("旁观（不占座位）", () => t.Guest.Spectate()), Ui.Btn("离开", () =>
            {
                Disconnect();
                Refresh();
                Shell.UpdateHeader();
            })),
        ]);
    }
}
