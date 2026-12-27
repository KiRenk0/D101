using System.Windows.Input;
using System.Windows.Threading;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

/// <summary>跑团界面：左侧队伍，中间对话，右侧资料与工具。</summary>
public sealed class PlayPage : PageView
{
    private const int PageSize = 150;

    private readonly Table _t;
    private readonly HostTable? _host;
    private readonly VStack _banner = new() { Spacing = 8, Margin = new(20, 0, 20, 0) };
    private readonly VStack _party = new() { Spacing = 14, Margin = new(16) };
    private readonly VStack _log = new() { Spacing = 12, MaxWidth = 800 };
    private readonly VStack _entries = new() { Spacing = 12 };
    private readonly VStack _tail = new() { Spacing = 12 };
    private readonly ScrollViewer _scroll;
    private readonly UiButton _toBottom;
    private readonly Border _searchBar;
    private readonly UiTextBox _searchInput;
    private readonly TextBlock _searchCount;
    private readonly VStack _searchResults = new() { Spacing = 4 };
    private readonly Dictionary<string, FrameworkElement> _entryMap = [];
    private string? _highlightedId;
    private int _recapDays;
    private bool _recapDismissed;
    private readonly Flow _tabs = new() { Spacing = 4, Margin = new(14, 12, 14, 8) };
    private readonly ContentControl _side = new() { Focusable = false };
    private readonly List<(string Id, string Label, SidePanel Panel)> _panels = [];
    private readonly List<string> _keys = [];
    private readonly HashSet<string> _opened = [];
    /// <summary>共用设备时现在是谁在看；空表示大家一起看</summary>
    private string _reader = "";
    private PublicWindow? _public;
    private readonly Reader _voice;
    private readonly HashSet<string> _rolled = [];
    private readonly int _opening;
    private readonly Composer _composer;
    private readonly MapPane _map;
    private readonly WallPane _wall;
    private readonly Grid _center = new();
    private readonly ContentControl _viewBar = new() { Focusable = false, Margin = new(16, 8, 16, 0) };
    private string _view = "talk", _lastMap = "";
    private bool _bar;
    private SidePanel _panel = null!;
    private string _activeTab = "";
    private bool? _wasKp;
    private TextBlock? _draftText, _waitText;
    private string? _pushing;
    private int _count = PageSize;
    private string _tailSig = "", _stateSig = "", _headSig = "", _bannerSig = "", _logSig = "", _draftFastSig = "";
    private GameState? _lastStateRef;
    private bool _stick = true, _pending, _closed, _wasBusy;
    private HashSet<string> _lastGates = [];
    private readonly DispatcherTimer _clock = new() { Interval = TimeSpan.FromSeconds(1) };

    public PlayPage(Table table)
    {
        _t = table;
        _host = table as HostTable;
        _voice = new(table);
        _opening = table.View.State.LastSeq;
        _log.Children.Add(_entries);
        _log.Children.Add(_tail);
        _scroll = Ui.Scroll(_log);
        _scroll.Padding = new(20, 12, 20, 16);
        _toBottom = Ui.Btn("回到最新", () =>
        {
            _stick = true;
            _scroll.ScrollToEnd();
            UpdateToBottom();
        }, Look.Primary, Icon.ArrowDown24);
        _toBottom.HorizontalAlignment = HorizontalAlignment.Center;
        _toBottom.VerticalAlignment = VerticalAlignment.Bottom;
        _toBottom.Margin = new(0, 0, 0, 14);
        _toBottom.Visibility = Visibility.Collapsed;
        _scroll.ScrollChanged += (_, e) =>
        {
            if (e.ExtentHeightChange == 0 && e.ViewportHeightChange == 0) _stick = _scroll.VerticalOffset >= _scroll.ScrollableHeight - 60;
            else if (_stick) _scroll.ScrollToEnd();
            UpdateToBottom();
        };
        _map = new(table);
        _wall = new(table);
        _composer = new(table, () =>
        {
            _stick = true;
            UpdateToBottom();
        });
        _searchInput = Ui.Input("", _ => UpdateSearch(), "搜索对话、线索、场景、手书…").Name("搜索记录");
        _searchCount = Ui.Muted("", 12);
        var resultScroll = Ui.Scroll(_searchResults);
        resultScroll.MaxHeight = 220;
        _searchBar = Ui.Box(Ui.Col(6,
            Ui.Row(_searchInput.Grow(180), _searchCount, Ui.IconBtn(Icon.Dismiss24, "关闭搜索", () => { ToggleSearch(false); return Task.CompletedTask; })),
            resultScroll), "Panel2", "Line", 12, 6);
        _searchBar.Visibility = Visibility.Collapsed;
        _searchBar.Margin = new(16, 8, 16, 0);
        if (_host is not null)
        {
            var prev = _host.TouchOpened();
            _recapDays = HostTable.DaysSince(prev, Store.Now);
        }

        RebuildPanels();
        Content = Layout();
        KeyDown += (_, e) =>
        {
            if (e.Key == Key.F && Keyboard.Modifiers.HasFlag(ModifierKeys.Control))
            {
                ToggleSearch(true);
                e.Handled = true;
            }
        };
        _clock.Tick += (_, _) => UpdateWaitText();
        _t.Changed += Schedule;
        _t.Notice += Notice;
    }

    private void ToggleSearch(bool? open = null)
    {
        var show = open ?? _searchBar.Visibility != Visibility.Visible;
        _searchBar.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        if (show)
        {
            UpdateSearch();
            _searchInput.Focus();
        }
    }

    private void SearchFor(string query)
    {
        _searchInput.Text = query;
        ToggleSearch(true);
    }

    private void UpdateSearch()
    {
        _searchResults.Children.Clear();
        var q = _searchInput.Text.Trim();
        if (q.Length == 0)
        {
            _searchCount.Text = "";
            return;
        }
        var v = _t.View;
        var shared = !_t.IsKp && _t.Mine.Count(x => x != Seat.KpId) > 1;
        var hits = Transcript.Search(v.State.Events, v.State.Seats, q, shared, _opened);
        _searchCount.Text = $"{hits.Count} 条";
        foreach (var h in hits.Take(40))
        {
            var hit = h;
            _searchResults.Children.Add(Ui.Item(Ui.Col(2, Ui.Muted($"{hit.Kind} · #{hit.Seq}", 11), Ui.Text(hit.Preview, 13)), hit.Preview, () => JumpTo(hit.EventId)));
        }
    }

    private void JumpTo(string eventId)
    {
        var events = _t.View.State.Events;
        var idx = events.ToList().FindIndex(e => e.Id == eventId);
        if (idx < 0) return;
        var fromBack = events.Count - idx;
        if (fromBack > _count) _count = fromBack + 50;
        _stick = false;
        _highlightedId = eventId;
        Refresh();
        if (_entryMap.TryGetValue(eventId, out var el)) el.BringIntoView();
    }

    private void UpdateWaitText()
    {
        if (_waitText is null) return;
        var p = _t.Progress;
        var started = p is { StartedAt: > 0 } ? p.StartedAt : DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        var sec = Math.Max(0, (int)((DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() - started) / 1000));
        var elapsed = $"{sec / 60}:{sec % 60:D2}";
        var step = p is { Step: > 1 } ? $"第 {p.Step} 步 · " : "";
        var phase = p?.Phase ?? "正在构思";
        _waitText.Text = $"{step}{phase} · {elapsed}";
    }

    private void UpdateToBottom() => _toBottom.Visibility = !_stick && _scroll.ScrollableHeight > 60 ? Visibility.Visible : Visibility.Collapsed;

    private void RebuildPanels()
    {
        var isKp = _t.IsKp;
        if (_wasKp == isKp && _panels.Count > 0) return;
        _wasKp = isKp;
        _panels.Clear();
        if (_host is not null && isKp) _panels.Add(("tools", "主持", new KpToolsPanel(_host)));
        _panels.Add(("sheet", "角色", new SheetPanel(_t, OpenBag)));
        _panels.Add(("bag", "背包", new BagPanel(_t)));
        _panels.Add(("desk", "桌面", new DeskPanel(_t)));
        _panels.Add(("journey", "行程", new JourneyPanel(_t)));
        _panels.Add(("clues", "线索", new CluesPanel(_t)));
        _panels.Add(("world", "人物地点", new WorldPanel(_t, SearchFor)));
        _panels.Add(("memory", "记事", new MemoryPanel(_t, JumpTo)));
        _panels.Add(("notes", "笔记", new NotesPanel(_t)));
        if (_host is not null) _panels.Add(("seats", "座位", new SeatsPanel(_host)));
        if (_host is not null && isKp)
        {
            _panels.Add(("module", "模组", new ModulePanel(_host)));
            _panels.Add(("helper", "助理", new HelperPanel(_host)));
        }
        var picked = _panels.Find(p => p.Id == _activeTab);
        if (picked.Panel is null) picked = _panels[0];
        _activeTab = picked.Id;
        _panel = picked.Panel;
        _panel.Update(_t.View);
        _side.Content = _panel.View;
        ShowTabs();
    }

    private void ShowTabs()
    {
        _tabs.Children.Clear();
        _tabs.Children.Add(Ui.Segments(_panels.Select(p => new Option(p.Id, p.Label)), _activeTab, OpenTab));
    }

    private void OpenTab(string id)
    {
        _activeTab = id;
        _panel = _panels.Find(p => p.Id == id).Panel;
        _panel.Update(_t.View);
        _side.Content = _panel.View;
        UpdateBanner();
    }

    private void OpenBag(string seatId)
    {
        ((BagPanel)_panels.Find(p => p.Id == "bag").Panel).Show(seatId);
        OpenTab("bag");
        ShowTabs();
    }

    /// <summary>共用屏幕时，标题只写大家都知道的场景</summary>
    private Scene? Shown => _t.Shared ? _t.PublicView().State.Scene : _t.View.State.Scene;
    public override string Title => Shown?.Title ?? _t.Title;
    public override string Subtitle => Shown is { } s ? string.Join(" · ", new[] { s.Time, _t.Title }.Where(x => !string.IsNullOrEmpty(x))) : "尚未开场";
    public override bool Full => true;
    public override IEnumerable<UIElement> Actions
    {
        get
        {
            yield return Ui.Btn("搜索", () => ToggleSearch(), icon: Icon.Search24);
            if (_host is not null)
            {
                yield return Ui.Btn("上次讲到", () => PlayDialogs.Recap(_host), icon: Icon.History24);
                yield return Ui.Btn("用量", () => PlayDialogs.Usage(_host), icon: Icon.DataBarVertical24);
                yield return Ui.Btn("本局设置", () => PlayDialogs.Settings(_host), icon: Icon.Settings24);
                yield return Ui.Btn("前情摘要", () => PlayDialogs.Summary(_host), icon: Icon.DocumentText24);
                yield return Ui.Btn("幕后", () => PlayDialogs.Backstage(_host), icon: Icon.EyeOff24);
                yield return Ui.Btn(_host.Room is { } r ? (r.SpectatorCount > 0 ? $"房间 {r.SeatedCount} 人 · {r.SpectatorCount} 旁观" : $"房间 {r.SeatedCount} 人") : "开房", () => PlayDialogs.Room(_host), icon: Icon.PeopleTeam24);
            }
            yield return Ui.Btn("公共桌面", OpenPublic, icon: Icon.Tv24);
            yield return Ui.Btn("导出记录", () => PlayDialogs.Export(_t), icon: Icon.ArrowUpload24);
            yield return Ui.Btn("结团", () => PlayDialogs.End(_t), icon: Icon.Flag24);
        }
    }

    private void OpenPublic()
    {
        if (_public is null)
        {
            _public = new(_t);
            _public.Closed += (_, _) => _public = null;
            _public.Show();
        }
        _public.Activate();
    }

    public override async Task<bool> CanLeave() => _host?.Room is null || await Shell.Confirm("离开并关闭房间？", "其他玩家会断开连接，进度已经保存。");
    public override void Closed()
    {
        _closed = true;
        _public?.Close();
        Voice.Stop();
        Ambient.Stop();
        _clock.Stop();
        _composer.Save();
        _map.Closed();
        foreach (var (_, _, p) in _panels)
            if (p is NotesPanel np) np.Flush();
        _t.Changed -= Schedule;
        _t.Notice -= Notice;
        _t.Dispose();
    }

    private static void Notice(string text) => Shell.Toast(text, true);

    private Grid Layout()
    {
        var g = new Grid();
        g.RowDefinitions.Add(new() { Height = GridLength.Auto });
        g.RowDefinitions.Add(new());
        g.ColumnDefinitions.Add(new() { Width = new(2, GridUnitType.Star), MinWidth = 176, MaxWidth = 232 });
        g.ColumnDefinitions.Add(new() { Width = new(5, GridUnitType.Star), MinWidth = 300 });
        g.ColumnDefinitions.Add(new() { Width = new(3.4, GridUnitType.Star), MinWidth = 300, MaxWidth = 372 });
        void Put(UIElement e, int row, int col, int span = 1)
        {
            Grid.SetRow(e, row);
            Grid.SetColumn(e, col);
            Grid.SetColumnSpan(e, span);
            g.Children.Add(e);
        }
        Border Pane(UIElement child, Thickness line) => new Border { Child = child, BorderThickness = line }.Res(Border.BackgroundProperty, "Panel").Res(Border.BorderBrushProperty, "Line");

        var side = new DockPanel();
        DockPanel.SetDock(_tabs, Dock.Top);
        side.Children.Add(_tabs);
        side.Children.Add(_side);

        var logHost = new Grid();
        logHost.Children.Add(_scroll);
        logHost.Children.Add(_toBottom);
        _center.RowDefinitions.Add(new());
        _center.RowDefinitions.Add(new());
        Grid.SetRow(logHost, 1);
        _center.Children.Add(_map.View);
        _center.Children.Add(_wall.View);
        _center.Children.Add(logHost);

        var talk = new DockPanel();
        DockPanel.SetDock(_searchBar, Dock.Top);
        talk.Children.Add(_searchBar);
        DockPanel.SetDock(_viewBar, Dock.Top);
        talk.Children.Add(_viewBar);
        var input = Pane(_composer.View, new(0, 1, 0, 0));
        DockPanel.SetDock(input, Dock.Bottom);
        talk.Children.Add(input);
        talk.Children.Add(_center);
        SetView("talk");

        Put(_banner, 0, 0, 3);
        Put(Pane(Ui.Scroll(_party), new(0, 1, 1, 0)), 1, 0);
        Put(new Border { Child = talk, BorderThickness = new(0, 1, 0, 0) }.Res(Border.BorderBrushProperty, "Line"), 1, 1);
        Put(Pane(side, new(1, 1, 0, 0)), 1, 2);
        return g;
    }

    /// <summary>中间区域：对话、地图、线索墙，或对话与地图上下并排。</summary>
    private void SetView(string view)
    {
        _view = view;
        _center.RowDefinitions[0].Height = view == "talk" ? new(0) : new(view == "both" ? 1.8 : 1, GridUnitType.Star);
        _center.RowDefinitions[1].Height = view is "map" or "wall" ? new(0) : new(1, GridUnitType.Star);
        _map.View.Visibility = view is "map" or "both" ? Visibility.Visible : Visibility.Collapsed;
        _wall.View.Visibility = view == "wall" ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateMap(View v)
    {
        var id = v.State.ActiveMap;
        // 新展开地图时自动显示；收起后回到对话
        if (id != _lastMap)
        {
            if (id.Length > 0 && _view == "talk") SetView("both");
            else if (id.Length == 0 && _host is null && _view is "map" or "both") SetView("talk");
            (_lastMap, _bar) = (id, false);
        }
        if (!_bar)
        {
            _bar = true;
            var map = id.Length > 0 || _host is not null;
            _viewBar.Content = Ui.Segments([new("talk", "对话"), .. map ? [new Option("map", "地图"), new("both", "并排")] : Array.Empty<Option>(), new("wall", "线索墙")], _view, x =>
            {
                SetView(x);
                _map.Update();
                _wall.Update();
                if (_stick) _scroll.ScrollToEnd();
            });
        }
        if (_view is "map" or "both") _map.Update();
        if (_view == "wall") _wall.Update();
    }

    // ---------- 更新 ----------

    /// <summary>流式输出时变化很频繁，合并到下一次空闲再刷新。</summary>
    private void Schedule()
    {
        if (_pending) return;
        _pending = true;
        Dispatcher.BeginInvoke(Refresh, DispatcherPriority.Background);
    }

    public override void Refresh()
    {
        _pending = false;
        if (_closed) return;
        var v = _t.View;
        // 纯流式草稿快路径：仅 Draft.Text 变化时只更新末尾草稿文本，零日志/面板/地图重算
        var draft = _t.Draft is { Private: false } d ? d : null;
        var fastSig = $"{_t.Busy}|{_t.IsKp}|{_t.Holder}|{_t.Offline}|{_t.IsSpectator}|{_reader}|{_highlightedId}|{_count}|{_pushing}|{_opened.Count}|{_t.Gates.Count}|{_t.LastError?.Message}|{_t.Progress?.Phase}|{_t.Progress?.Step}|{_t.Timer?.EndsAt}|{_t.View.State.ActiveMap}|{draft?.SeatId}|{string.Join(',', _t.Stances)}";
        if (draft is not null && _draftText is not null && ReferenceEquals(v.State, _lastStateRef) && fastSig == _draftFastSig)
        {
            Ui.SetRich(_draftText, draft.Text);
            if (_t.Busy && !_clock.IsEnabled) _clock.Start();
            return;
        }
        _lastStateRef = v.State;
        _draftFastSig = fastSig;
        _voice.Update(_t);
        var myGates = _t.Gates.Where(g => _t.Mine.Contains(g.SeatId)).Select(g => g.Id).ToHashSet();
        if ((_wasBusy && !_t.Busy) || myGates.Any(id => !_lastGates.Contains(id))) Shell.FlashIfInactive();
        _wasBusy = _t.Busy;
        _lastGates = myGates;
        if (_t.Busy) { if (!_clock.IsEnabled) _clock.Start(); }
        else _clock.Stop();
        RebuildPanels();
        UpdateBanner();
        UpdateLog(v);
        UpdateTail(v);
        UpdateMap(v);
        _composer.Update(v);
        var seatSig = string.Join(',', v.State.Seats.Select(x => $"{x.Id}:{x.DisplayName}:{x.Control}"));
        var libSig = _host is null ? "" : $"{_host.Game.ModuleId}|{string.Join(',', _host.Game.BookIds)}|{_host.Game.House.Length}";
        var sig = $"{v.Log.Count}|{_t.Busy}|{_t.IsKp}|{seatSig}|{libSig}";
        if (sig != _stateSig)
        {
            _stateSig = sig;
            UpdateParty(v.State);
            _panel.Update(v);
        }
        else if (_panel is HelperPanel or DeskPanel) _panel.Update(v);
        var head = $"{Title}|{Subtitle}|{_host?.Room?.SeatedCount}|{_host?.Room?.SpectatorCount}";
        if (head == _headSig) return;
        _headSig = head;
        if (IsLoaded) Shell.UpdateHeader();
    }

    private void UpdateBanner()
    {
        var denied = (_t as GuestTable)?.Guest is { Status: GuestStatus.Denied } g ? g.Reason : null;
        var showRecap = _host is not null && !_recapDismissed && _recapDays >= 2 && _t.View.Log.Count > 0;
        var timer = _panel is DeskPanel ? null : _t.Timer;
        var holder = _t.Holder;
        var split = _t.View.State.Split;
        var sig = $"{split?.Seq}|{_reader}|{string.Join(',', _t.Mine)}|{holder}|{_t.Busy}|{timer?.EndsAt}|{_t.View.State.Paused}|{_t.Offline}|{_t.IsSpectator}|{denied}|{showRecap}|{_recapDays}|{string.Join(',', _host?.Joins.Select(j => j.ClientId) ?? [])}";
        if (sig == _bannerSig) return;
        _bannerSig = sig;
        _banner.Children.Clear();
        if (_t.View.State.Paused)
            _banner.Children.Add(Ui.Note(Ui.Row(Ui.Text("有人按了“暂停”。先歇一会儿，准备好了再继续，不用问是谁或为什么。").Grow(200), _t.IsSpectator ? null : Ui.Btn("继续", () => _t.Safety(SafetyKind.Resume), Look.Primary))));
        if (holder is not null)
        {
            var mine = _t.Mine.Contains(holder);
            var name = _t.View.State.Seats.Find(x => x.Id == holder)?.DisplayName ?? "";
            var aiKp = _t.View.State.Seats.Find(x => x.Id == Seat.KpId)?.Control == SeatControl.Ai;
            var text = !mine ? $"{name}喊了“等等”，先听听要说什么。" : !aiKp ? "已经向 KP 示意，等你说完再继续。" : _t.Busy ? "主持人正在停下，已经开始的掷骰会先做完。你可以先说。" : "主持人停下来了，请说。发出后会从这里接着讲。";
            _banner.Children.Add(Ui.Note(Ui.Row(Ui.Text(text).Grow(200), mine || _t.IsKp ? Ui.Btn(mine ? "没事，继续" : "知道了", () => _t.Hold(mine ? holder : Seat.KpId, false)) : null)));
        }
        if (split is not null)
        {
            string Name(string id) => _t.View.State.Seats.Find(x => x.Id == id)?.DisplayName ?? id;
            var here = _t.View.State.FocusGroup;
            var mine = _t.IsKp || _t.Mine.Any(id => here?.Seats.Contains(id) == true);
            _banner.Children.Add(Ui.Note(Ui.Col(2, Ui.Text($"分头行动　{Party.Describe(split, Name)}"), Ui.Muted(mine ? $"镜头在{here?.Title}。这里发生的事另一边看不到。" : $"{here?.Title}那边正在进行。你可以先写下打算，轮到你们时主持人会回应。"))));
        }
        if (_t.Shared)
            _banner.Children.Add(Ui.Row(Ui.Muted("现在谁在看屏幕"), Ui.Select(_t.Mine.Select(id => new Option(id, _t.View.State.Seats.Find(x => x.Id == id)?.DisplayName ?? id)).Prepend(new("", "大家一起看")), _reader, id =>
            {
                _reader = id;
                _opened.Clear();
                _searchInput.Clear();
                UpdateSearch();
                Refresh();
            }).Name("现在谁在看屏幕")));
        // 倒计时在哪一栏都看得见
        if (timer is not null) _banner.Children.Add(Ui.Row(Ui.Muted(timer.Title), DeskPanel.Left(timer, 18)));
        if (_t.IsSpectator) _banner.Children.Add(Ui.Note(Ui.Text("旁观中（仅看公开内容，不能操作）")));
        if (showRecap && _host is not null)
            _banner.Children.Add(Ui.Note(Ui.Row(Ui.Text($"距离上次游玩已过 {_recapDays} 天，要看看“上次讲到”吗？").Grow(200),
                Ui.Btn("查看回顾", () => PlayDialogs.Recap(_host), Look.Primary),
                Ui.Btn("关闭", () => { _recapDismissed = true; UpdateBanner(); }))));
        if (denied is not null) _banner.Children.Add(Ui.Note(Ui.Text($"已离开房间：{denied}"), "Danger"));
        else if (_t.Offline) _banner.Children.Add(Ui.Note(Ui.Text("与房主断开了连接，正在重连…"), "Danger"));
        foreach (var j in _host?.Joins ?? [])
            _banner.Children.Add(Ui.Note(Ui.Row(Ui.Text($"{j.Name}（{j.Address}）请求加入这一局。").Grow(200), Ui.Btn("拒绝", () => j.Reply(false)), Ui.Btn("同意", () => j.Reply(true), Look.Primary))));
        _banner.Margin = _banner.Children.Count > 0 ? new(20, 0, 20, 12) : new(20, 0, 20, 0);
    }

    private void UpdateParty(GameState s)
    {
        _party.Children.Clear();
        foreach (var seat in s.Seats.Where(x => x.Character is not null))
        {
            var c = seat.Character!;
            var st = s.Status[seat.Id];
            var flags = string.Join(" · ", Prompts.Flags(st));
            _party.Children.Add(Ui.Row(Ui.Avatar(c), Ui.Col(5,
                Ui.Row(Ui.Text(c.Name, 14, true), Ui.Muted(seat.Control == SeatControl.Ai ? "AI" : seat.Name, 12)),
                Bar("生命", st.Hp, c.Derived.HpMax, "Danger"), c.Rpg is null ? Bar("理智", st.San, 99, "Accent") : null,
                c.System == RuleSystem.Cpred && c.Rpg!.Stats.TryGetValue("幸运", out var luck) ? Bar("幸运", st.Luck, luck, "Accent") : null, // 联机时看不到队友的幸运上限
                c.System == RuleSystem.Dnd5e ? Ui.Muted($"护甲等级 {c.Rpg!.Armor}{(st.Rpg?.TempHp > 0 ? $"　临时生命 {st.Rpg.TempHp}" : "")}", 12) : null,
                flags.Length > 0 ? Ui.Text(flags, 12, color: "Danger") : null,
                Talker(s, seat) is { } me ? Ui.Btn("聊聊", () => PlayDialogs.Talk(_t, me, seat)).Name($"找{seat.DisplayName}聊聊").Enabled(!_t.Busy) : null,
                // AI 主持的战斗里按顺序行动，不能插队；镜头不在这边的也先等一等
                _host is not null && seat.Control == SeatControl.Ai && (_t.IsKp || (s.Combat is null && s.Events.Count > 0 && _host.Mates.Any(m => m.Id == seat.Id)))
                    ? Ui.Btn("让他们行动", () => _host.MateTurn(seat.Id), busy: "思考中…").Enabled(!_t.Busy) : null).Grow(110)));
        }
        if (s.Combat is not { } f) return;
        _party.Children.Add(Ui.Box(Ui.Col(4, [Ui.Text($"战斗 第 {f.Round} 轮", 14, true),
            .. f.Order.Select((x, i) =>
            {
                var detail = "";
                if (x.SeatId is null)
                {
                    var parts = new List<string>();
                    if (_t.IsKp && x.Hp is { } hp && x.HpMax is { } hm) parts.Add($"生命 {hp}/{hm}");
                    if (_t.IsKp && x.Armor is { } ar)
                        parts.Add(s.Seats.Find(st => st.Character is not null)?.Character?.System switch
                        {
                            RuleSystem.Dnd5e => $"AC {ar}",
                            RuleSystem.Cpred => x.HeadArmor is { } ha && ha != ar ? $"SP {ar}/头{ha}" : $"SP {ar}",
                            _ => $"护甲 {ar}",
                        });
                    var inj = x.Hp is { } h2 && x.HpMax is { } m2 && m2 > 0 ? Rules.EnemyInjury(h2, m2) : x.Injury;
                    if (!string.IsNullOrEmpty(inj) && (_t.IsKp || inj != "未受伤")) parts.Add(inj);
                    if (x.Conditions is { Count: > 0 } cs) parts.Add(string.Join('、', cs.Select(cn => Status.FormatCondition(cn, x.ConditionRounds))));
                    if (parts.Count > 0) detail = $"　{string.Join(" · ", parts)}";
                }
                var num = x.SeatId is null && !_t.IsKp ? "" : $"　{x.Dex}";
                return Ui.Text($"{(i == f.Turn ? "▶ " : "　 ")}{x.Name}{num}{detail}", 13, i == f.Turn, i == f.Turn ? "Mark" : "Ink");
            })]), "Panel2", null, 12, 6));
    }

    /// <summary>本机谁可以找这名 AI 同伴聊天；现在不行时为空</summary>
    private Seat? Talker(GameState s, Seat mate) => mate.Control != SeatControl.Ai || s.Combat is not null || s.Events.Count == 0 ? null
        : s.Seats.Find(x => x.Id != Seat.KpId && x.Character is not null && _t.Mine.Contains(x.Id) && s.Together(x.Id, mate.Id));

    private static Grid Bar(string label, int value, int max, string color)
    {
        var part = max > 0 ? Math.Clamp((double)value / max, 0, 1) : 0;
        var fill = new Grid { Opacity = 0.35 };
        fill.ColumnDefinitions.Add(new() { Width = new(part, GridUnitType.Star) });
        fill.ColumnDefinitions.Add(new() { Width = new(1 - part, GridUnitType.Star) });
        fill.Children.Add(new Border { CornerRadius = new(3) }.Res(Border.BackgroundProperty, color));
        var text = Ui.Num($"{label} {value}/{max}", 12);
        text.Margin = new(7, 0, 0, 0);
        var g = new Grid { Height = 20 }.Name($"{label} {value}/{max}");
        g.Children.Add(new Border { CornerRadius = new(3) }.Res(Border.BackgroundProperty, "Panel2"));
        g.Children.Add(fill);
        g.Children.Add(text);
        return g;
    }

    // ---------- 对话 ----------

    private void UpdateLog(View v)
    {
        var events = v.State.Events;
        var logSig = $"{events.Count}|{(events.Count > 0 ? events[^1].Id : "")}|{_t.Busy}|{_pushing}|{_opened.Count}|{_reader}|{_t.IsKp}|{_highlightedId}|{_count}";
        if (logSig == _logSig) return;
        _logSig = logSig;
        var lucked = new HashSet<string>();
        var lastCheckId = new Dictionary<string, string>();
        var eventIds = new HashSet<string>(events.Count);
        for (var i = 0; i < events.Count; i++)
        {
            var ev = events[i];
            eventIds.Add(ev.Id);
            if (ev is CheckEvent ce)
            {
                if (ce.LuckSpent is > 0) lucked.Add(ce.CheckId);
                lastCheckId[ce.CheckId] = ce.Id;
            }
        }
        var seatNames = new Dictionary<string, string>(v.State.Seats.Count);
        for (var i = 0; i < v.State.Seats.Count; i++) seatNames[v.State.Seats[i].Id] = v.State.Seats[i].DisplayName;
        var sys = v.State.Seats.FirstOrDefault(x => x.Character is not null)?.Character!.System ?? default;
        bool Shown(GameEvent e) => e switch
        {
            SummaryEvent or AssistantEvent or SeatEvent => false,
            StatusEvent s => s.Note.Length > 0,
            StashEvent s => s.Note.Length > 0,
            MapEvent m => m.Note is not null,
            ClockEvent c => c.Note.Length > 0,
            WallEvent => false,
            // 旧事重新带进来时不逐条显示
            MemoryEvent m => !m.Removed && m.Memory.EventId is { } from && eventIds.Contains(from),
            ConsequenceEvent => false,
            StandingEvent t => t.Note.Length > 0,
            PlaceEvent or RouteEvent => false,
            TimeEvent or TravelEvent or DowntimeEvent or BaseEvent => AiCoc.Core.Data.Transcript.Plain(e, seatNames, sys).Length > 0,
            RulingNoteEvent n => n.Fail.Length > 0,
            // 花费幸运后会再记一次，只显示后一次
            CheckEvent c => c.LuckSpent is > 0 || !lucked.Contains(c.CheckId),
            _ => true,
        };
        var items = new List<GameEvent>(Math.Min(events.Count, _count + 32));
        for (var i = 0; i < events.Count; i++)
            if (Shown(events[i])) items.Add(events[i]);
        var more = items.Count > _count;
        if (more) items = items[^_count..];
        bool CanPush(CheckEvent c) => c.SeatId is { } id && id != Seat.KpId && _t.Mine.Contains(id) && !c.Final && !c.Pushed && !c.Vis.IsKp && c.SkillName != "幸运" && lastCheckId.TryGetValue(c.CheckId, out var lid) && lid == c.Id && Rules.CanPush(c.Result) && !_t.Busy;
        var next = items.Select(e => ($"{e.Id}|{(e is CheckEvent c && CanPush(c) ? _pushing == c.Id ? 2 : 1 : 0)}|{(e is RulingEvent r && v.State.Rulings.Contains(r) ? _t.Busy ? 2 : 1 : 0)}|{_opened.Contains(e.Id)}|{_reader}|{_t.IsKp}|{_highlightedId == e.Id}", Event: (GameEvent?)e)).ToList();
        if (more) next.Insert(0, ("more", null));

        // 只重建从第一处不同开始的部分
        var same = 0;
        while (same < next.Count && same < _keys.Count && next[same].Item1 == _keys[same]) same++;
        if (_keys.Count > same)
        {
            for (var i = same; i < _keys.Count; i++) _entryMap.Remove(_keys[i].Split('|')[0]);
            _entries.Children.RemoveRange(same, _keys.Count - same);
            _keys.RemoveRange(same, _keys.Count - same);
        }
        foreach (var (key, e) in next.Skip(same))
        {
            _keys.Add(key);
            if (e is null)
            {
                _entries.Children.Add(Ui.Btn("显示更早的记录", () =>
                {
                    _stick = false;
                    _count += 200;
                    Refresh();
                }));
            }
            else
            {
                var el = (FrameworkElement)Entry(e, v.State, e is CheckEvent c && CanPush(c));
                _entryMap[e.Id] = el;
                _entries.Children.Add(el);
            }
        }
    }

    private void UpdateTail(View v)
    {
        var draft = _t.Draft is { Private: false } d ? d : null;
        var gates = _t.Gates.Where(g => _t.Mine.Contains(g.SeatId)).ToList();
        var err = !_t.Busy ? _t.LastError : null;
        var prog = _t.Progress;
        var sig = $"{draft?.SeatId}|{string.Join(',', gates.Select(g => g.Id))}|{_t.Busy}|{_keys.Count == 0}|{err?.Message}|{prog?.Phase}|{prog?.Step}";
        if (sig != _tailSig)
        {
            _tailSig = sig;
            _tail.Children.Clear();
            _draftText = null;
            _waitText = null;
            if (_keys.Count == 0 && draft is null && !_t.Busy && err is null)
                _tail.Children.Add(_t.IsKp ? Ui.Empty("由你开场。可以在下方直接叙述，或用“主持”栏设置场景。") : _host is null ? Ui.Empty("等待开场。")
                    : Ui.Empty("一切就绪。", Ui.Btn("开始故事", _t.Advance, Look.Primary, Icon.Play24)));
            if (draft is not null)
            {
                _draftText = Ui.Rich("");
                var speaker = draft.SeatId == Seat.KpId ? null : v.State.Seats.Find(s => s.Id == draft.SeatId)?.DisplayName;
                _tail.Children.Add(speaker is null ? Ui.Box(_draftText) : Ui.Box(Ui.Col(2, Ui.Muted(speaker), _draftText), "Panel2", null));
            }
            foreach (var g in gates)
            {
                var name = v.State.Seats.Find(s => s.Id == g.SeatId)?.DisplayName ?? "";
                var box = Ui.Box(Ui.Col(10, Ui.Text($"{name}　{g.Text}", 15, true), Ui.Row(g.Kind == GateKind.Roll ? [Ui.Btn("掷骰", () => _t.Answer(g.Id, true), Look.Primary)]
                    : [Ui.Btn($"花费 {g.Cost} 点幸运，改为成功", () => _t.Answer(g.Id, true), Look.Primary), Ui.Btn("接受失败", () => _t.Answer(g.Id, false))])), line: "Accent");
                box.BorderThickness = new(2);
                _tail.Children.Add(box);
            }
            if (err is not null && _host is not null)
            {
                var box = Ui.Box(Ui.Col(10,
                    Ui.Text(string.IsNullOrEmpty(err.Model) ? "生成失败" : $"生成失败（{err.Model}）", 15, true, "Danger"),
                    Ui.Text(err.Message, 14),
                    Ui.Row(
                        Ui.Btn("重试", _host.Retry, Look.Primary, Icon.ArrowClockwise24),
                        Ui.Btn("换模型", () => PlayDialogs.Settings(_host), icon: Icon.Settings24),
                        Ui.Btn("忽略", _host.DismissError))), line: "Danger");
                box.BorderThickness = new(2);
                _tail.Children.Add(box);
            }
            if (_t.Busy && draft is null && gates.Count == 0)
            {
                _waitText = Ui.Muted("正在构思…");
                UpdateWaitText();
                _tail.Children.Add(Ui.Row(new Wpf.Ui.Controls.ProgressRing { IsIndeterminate = true, Width = 18, Height = 18 }, _waitText));
            }
        }
        else if (_waitText is not null) UpdateWaitText();
        if (_draftText is not null && draft is not null) Ui.SetRich(_draftText, draft.Text);
    }

    private static string Quoted(string s) => $"“{s.Trim('“', '”', '"', '「', '」')}”";

    private UIElement Entry(GameEvent ev, GameState s, bool canPush)
    {
        string Who(string id) => s.Seats.Find(x => x.Id == id)?.DisplayName ?? id;
        var only = string.Join('、', ev.Vis.Seats.Select(Who));
        // 共用屏幕时，私密内容要由本人点开
        // 每个本机角色都看得到的不用遮
        var shared = _t.Shared && !ev.Vis.IsPublic && !ev.Vis.IsKp && !_t.Mine.All(ev.Vis.CanSee) && !(_reader.Length > 0 && ev.Vis.CanSee(_reader));
        if (shared && !_opened.Contains(ev.Id))
            return Ui.Note(Ui.Row(Ui.Text($"有一条只给 {only} 的内容").Grow(160), Ui.Btn("我是本人，查看", () => Reveal(ev.Id, true))));

        UIElement body = ev switch
        {
            MessageEvent { Channel: Channel.Narration } e => Ui.Box(Ui.Rich(e.Text, 16)),
            MessageEvent { Channel: Channel.Npc } e => Ui.Note(Ui.Col(2, Ui.Muted(e.Speaker), Ui.Rich(Quoted(e.Text)))),
            MessageEvent { Channel: Channel.Ooc } e => Ui.Muted($"{e.Speaker}（场外）：{e.Text}").Story(),
            MessageEvent e => Ui.Box(Ui.Col(2, Ui.Muted(e.Speaker), Ui.Rich(e.Channel == Channel.Say ? Quoted(e.Text) : e.Text)), _t.Mine.Contains(e.By) ? "Mine" : "Panel2", null),
            RollEvent e => Small(Ui.Row(Ui.Text($"{e.Label}：{e.Result.Expr} ="), Ui.Num(e.Result.Total.ToString(), 16, true), e.Result.Groups.Any(g => g.Rolls.Length > 1) ? Ui.Muted($"[{string.Join(", ", e.Result.Groups.SelectMany(g => g.Rolls))}]") : null)),
            CheckEvent e => CheckCard(e, canPush),
            TestEvent e => Card(Ui.Col(2, Ui.Text($"{e.Name}　{e.SkillName}", 14, true), string.IsNullOrEmpty(e.Reason) ? null : Ui.Muted(e.Reason),
                    Ui.Num(string.Join("　", new[] { RpgRules.Formula(e.Result), RpgRules.Goal(e.Result) }.Where(x => x.Length > 0))), e.Result.Parts.Length > 0 ? Ui.Muted(e.Result.Parts, 12) : null),
                e.Result.Outcome == Outcome.None ? e.Result.Total.ToString() : RpgRules.Name(e.Result.Outcome), e.Result.Success || e.Result.Outcome == Outcome.None, e.Result.Outcome is Outcome.Critical or Outcome.Fumble),
            SanEvent e => Card(Ui.Col(2, Ui.Text($"{Who(e.SeatId)}　理智检定", 14, true), e.Reason.Length > 0 ? Ui.Muted(e.Reason) : null, Ui.Num($"{e.Result.Roll.Value} / {e.Result.Before}　损失 {e.Result.Loss}")),
                e.Result.Permanent ? "永久疯狂" : e.Result.Fumble ? "大失败" : e.Result.Success ? "稳住" : "动摇", e.Result.Success, e.Result.Fumble || e.Result.Permanent),
            StatusEvent e => Small(Ui.Text($"{Who(e.SeatId)}：{e.Note}", 13)),
            StashEvent e => Small(Ui.Text($"公共物品：{e.Note}", 13)),
            MapEvent e => Small(Ui.Text(e.Note ?? "", 13)),
            ClockEvent e => Small(Ui.Text(e.Note, 13)),
            DrawEvent e => Small(e.Text.Length == 0 ? Ui.Text(Desk.Text(e), 13) : Ui.Row(Ui.Muted(e.Title), Ui.Text(e.Text, 15, true), e.Roll is { } r ? Ui.Muted($"{r.Expr} = {r.Total}", 12) : Ui.Muted($"剩 {e.Left} 张{(e.Shuffled ? "，刚重新洗过" : "")}", 12))),
            SafetyEvent e => Small(Ui.Text(e.Kind switch { SafetyKind.Pause => "安全牌：暂停", SafetyKind.Resume => "继续游戏", SafetyKind.Skip => "安全牌：跳过这一段", _ => "安全牌：淡化这一段" }, 13)),
            VoteEvent e => Small(Ui.Text(Desk.Text(e), 13)),
            RulingEvent e => RulingCard(e, s),
            RulingNoteEvent e => Small(Ui.Text($"失败的后果：{e.Fail}", 13)),
            RulingAnswerEvent e => Small(Ui.Text($"{Who(e.SeatId)}{Rulings.Text(e, Who)}", 13)),
            MemoryEvent e => Small(Ui.Text($"记住了　{Memories.Line(e.Memory)}", 13)),
            TimeEvent or TravelEvent or DowntimeEvent or BaseEvent => Small(Ui.Text(AiCoc.Core.Data.Transcript.Plain(ev, s.Seats), 13)),
            PropEvent e => Small(Ui.Text(AiCoc.Core.Data.Transcript.Plain(e, s.Seats), 13)),
            BoostEvent e => Small(Ui.Text(AiCoc.Core.Data.Transcript.Plain(e, s.Seats), 13)),
            StandingEvent e => Small(Ui.Text(e.Note, 13)),
            SplitEvent e => Small(Ui.Text(e.Note, 13)),
            HouseRuleEvent e => Small(Ui.Text($"{(e.Removed ? "不再使用的桌规" : "桌规")}：{e.Text}", 13)),
            ClueEvent e => Ui.Note(Ui.Col(2, Ui.Text($"发现线索　{e.Title}", 14, true), Ui.Text(e.Text).Story())),
            HandoutEvent e => HandoutCard(e),
            SceneEvent e => SceneLine(e),
            CombatEvent e => Small(Ui.Text(!string.IsNullOrEmpty(e.Note) ? e.Note : e.Combat is { } c ? $"战斗第 {c.Round} 轮，轮到 {c.Order[c.Turn].Name}" : "战斗结束", 13)),
            _ => Small(Ui.Text("", 13)),
        };
        // 刚掷出的骰子滚几下，各设备收到时一起看到
        if (ev.Seq > _opening && ev.Vis.IsPublic && ev is RollEvent or CheckEvent { LuckSpent: null } or TestEvent && !_rolled.Contains(ev.Id))
        {
            _rolled.Add(ev.Id);
            body = DiceShow.Roll(body, ev is CheckEvent ? 100 : ev is RollEvent ro ? Math.Max(6, ro.Result.Total) : 20);
        }
        if (!ev.Vis.IsPublic && ev is not MapEvent)
            body = Ui.Col(4, body, Ui.Row(Ui.Text(ev.Vis.IsKp ? "仅 KP 可见" : $"仅 {only} 可见", 12, color: "Mark"), shared ? Ui.Btn("收起", () => Reveal(ev.Id, false)) : null));

        // 鼠标移上来时显示复制与撤回按钮
        var copyText = AiCoc.Core.Data.Transcript.Plain(ev, s.Seats);
        var actions = new Flow { Spacing = 2, VerticalAlignment = VerticalAlignment.Top, Opacity = 0.3 };
        if (copyText.Length > 0)
            actions.Children.Add(Ui.IconBtn(Icon.Copy24, "复制这条内容", () =>
            {
                Clipboard.SetText(copyText);
                Shell.Toast("已复制");
                return Task.CompletedTask;
            }));
        // 只有自己这边知道的见闻，可以决定告诉大家
        if (!_t.IsSpectator && !ev.Vis.IsPublic && ev is ClueEvent or HandoutEvent or MessageEvent { Channel: not Channel.Ooc } && _t.Mine.FirstOrDefault(id => id != Seat.KpId && ev.Vis.Seats.Contains(id)) is { } teller && !ev.Vis.IsKp && !ev.Vis.IsPublic)
            actions.Children.Add(Ui.IconBtn(Icon.Megaphone24, "告诉大家", async () =>
            {
                if (await Shell.Confirm("告诉大家？", s.Split is null ? "其他人会看到这条内容，说出去就收不回来了。" : "身边的人会看到这条内容，说出去就收不回来了。", "告诉大家")) await _t.Share(_reader.Length > 0 && ev.Vis.CanSee(_reader) ? _reader : teller, ev.Id);
            }));
        if (_host is not null)
        {
            actions.Children.Add(Ui.IconBtn(Icon.Branch24, "从这里分支", () => PlayDialogs.Branch(_host, ev)));
            var own = ev as MessageEvent is { } said && _t.Mine.Contains(said.By) ? said : null;
            actions.Children.Add(Ui.IconBtn(Icon.ArrowUndo24, "撤回到这里之前", async () =>
            {
                if (!await Shell.Confirm("撤回到这里之前？", $"这一条以及之后的所有内容都会作废，包括掷骰和伤害。{(own is null ? "" : "你的原文会放回输入框，可以改了再发。")}", "撤回", true)) return;
                await _host.Session.RetractFrom(ev.Seq);
                if (own is not null) _composer.TakeBack(own);
            }));
        }
        var g = new Grid { Background = Brushes.Transparent };
        g.ColumnDefinitions.Add(new());
        g.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        g.Children.Add(body);
        Grid.SetColumn(actions, 1);
        g.Children.Add(actions);
        g.MouseEnter += (_, _) => actions.Opacity = 1;
        g.MouseLeave += (_, _) => actions.Opacity = 0.3;
        if (_highlightedId == ev.Id)
            return new Border { Child = g, BorderThickness = new(2), CornerRadius = new(8), Padding = new(2) }.Res(Border.BorderBrushProperty, "Mark");
        return g;
    }

    private Border RulingCard(RulingEvent e, GameState s)
    {
        var name = s.Seats.Find(x => x.Id == e.SeatId)?.DisplayName ?? "";
        var open = s.Rulings.Contains(e);
        var mine = open && _t.Mine.Contains(e.SeatId);
        Task Answer(RulingChoice c, string? helper = null) => _t.AnswerRuling(e.SeatId, e.RulingId, c, helper);
        var others = Core.Engine.Actions.Investigators(s).Where(x => x.Id != e.SeatId && s.Together(e.SeatId, x.Id)).ToList();
        var box = Ui.Box(Ui.Col(6,
            Ui.Text($"{name}的打算　{e.Goal}", 14, true),
            e.Check.Length > 0 ? Ui.Text($"检定：{e.Check}", 14) : Ui.Muted("不用掷骰"),
            e.Risk.Length > 0 ? Ui.Text($"可能的代价：{e.Risk}", 14) : null,
            mine ? Ui.Row(
                Ui.Btn("照做", () => Answer(RulingChoice.Do), Look.Primary).Enabled(!_t.Busy),
                others.Count > 0 ? Ui.Btn("找人帮忙", () => PlayDialogs.Helper(others, id => Answer(RulingChoice.Help, id))).Enabled(!_t.Busy) : null,
                Ui.Btn("不做了", () => Answer(RulingChoice.Drop)).Enabled(!_t.Busy)) : null,
            mine ? Ui.Muted("也可以在下面写别的行动，直接改主意。", 12) : open ? Ui.Muted($"等待{name}决定", 12) : null,
            _host is not null && !open ? Ui.Row(Ui.Btn("记成桌规", () => PlayDialogs.HouseRule(_host, null, $"{e.Goal}：{(e.Check.Length > 0 ? e.Check : "不用掷骰")}{(e.Risk.Length > 0 ? $"，代价是{e.Risk}" : "")}"))) : null), line: open ? "Accent" : "Line");
        if (mine) box.BorderThickness = new(2);
        return box;
    }

    private static UIElement HandoutCard(HandoutEvent h)
    {
        var img = Ui.DecodeDataUrl(h.Image) is { } bmp ? new Image { Source = bmp, MaxHeight = 240, Stretch = Stretch.Uniform, Cursor = Cursors.Hand } : null;
        if (img is not null) img.MouseLeftButtonUp += (_, _) => _ = PlayDialogs.ViewHandout(h);
        return Ui.Note(Ui.Col(6,
            Ui.Row(Ui.Text($"手书　{h.Title}", 14, true).Grow(120), Ui.Btn("查看大图", () => PlayDialogs.ViewHandout(h), icon: Icon.Image24)),
            img,
            h.Caption.Length > 0 ? Ui.Text(h.Caption, 13).Story() : null));
    }

    private void Reveal(string id, bool open)
    {
        if (open) _opened.Add(id);
        else _opened.Remove(id);
        Refresh();
    }

    private static Border Small(UIElement child) => Ui.Box(child, "Panel", null, 12, 6);

    private static UIElement SceneLine(SceneEvent e)
    {
        var parts = new[] { Ui.Head(e.Title, 18), e.Time is { Length: > 0 } ? Ui.Muted(e.Time) : null, e.Description.Length > 0 ? Ui.Text(e.Description).Story() : null };
        foreach (var p in parts)
            if (p is not null) p.TextAlignment = TextAlignment.Center;
        var b = Ui.Box(Ui.Col(2, parts), "Panel", "Line", 16, 0);
        b.BorderThickness = new(0, 1, 0, 1);
        return b;
    }

    /// <param name="solid">大成功与大失败用实底，一眼能看出来</param>
    private static Border Card(UIElement body, string verdict, bool good, bool solid)
    {
        var color = good ? "Good" : "Danger";
        var t = Ui.Head(verdict, 16).Res(TextBlock.ForegroundProperty, solid ? "Panel" : color);
        var stamp = new Border { Child = t, Padding = new(10, 2, 10, 2), BorderThickness = new(2), CornerRadius = new(3), VerticalAlignment = VerticalAlignment.Center }.Res(Border.BorderBrushProperty, color);
        if (solid) stamp.Res(Border.BackgroundProperty, color);
        if (S.Prefs.Theme == ThemeName.Archive) stamp.RenderTransform = new RotateTransform(-4, 40, 14);
        return Ui.Box(Ui.Row(((FrameworkElement)body).Grow(180), stamp));
    }

    private Border CheckCard(CheckEvent e, bool canPush)
    {
        var r = e.Result;
        var notes = new List<string> { $"{r.Roll.Value} / {r.Target}" };
        if (r.Difficulty != Difficulty.Regular) notes.Add($"（{Rules.Name(r.Difficulty)}）");
        if (r.Roll.Bonus != 0) notes.Add($"　{(r.Roll.Bonus > 0 ? "奖励" : "惩罚")}骰 {string.Join('·', r.Roll.Tens.Select(t => t * 10))}");
        if (e.LuckSpent is > 0) notes.Add($"　幸运 −{e.LuckSpent}");
        UIElement? push = null;
        if (canPush && _pushing != e.Id)
            push = Ui.Btn("孤注一掷", () =>
            {
                _pushing = e.Id;
                Refresh();
            });
        else if (canPush)
        {
            var how = Ui.Input("", _ => { }, "你打算怎样豁出去？失败的后果会更严重", 500).Name("如何孤注一掷");
            push = Ui.Row(how.Grow(200), Ui.Btn("重掷", async () =>
            {
                if (how.Text.Trim().Length == 0) throw new CocException("请先写明你打算怎样豁出去");
                _pushing = null;
                await _t.Push(e.CheckId, how.Text);
            }, Look.Danger), Ui.Btn("算了", () =>
            {
                _pushing = null;
                Refresh();
            }));
        }
        var miss = !r.Success && r.Level is not (Level.Fail or Level.Fumble);
        return Card(Ui.Col(4, Ui.Text($"{e.Name}　{(e.Pushed ? "孤注一掷 " : "")}{e.SkillName}", 14, true), string.IsNullOrEmpty(e.Reason) ? null : Ui.Muted(e.Reason), Ui.Num(string.Concat(notes)), push),
            miss ? $"{Rules.Name(r.Level)}，未达难度" : Rules.Name(r.Level), r.Success, r.Level is Level.Critical or Level.Fumble);
    }
}

/// <summary>对话下方的输入区。</summary>
internal sealed class Composer
{
    private readonly Table _t;
    private readonly HostTable? _host;
    private readonly Action _onSend;
    private readonly Flow _tools = new() { Spacing = 6 };
    private readonly Flow _pins = new() { Spacing = 6 };
    private readonly Flow _ideas = new() { Spacing = 6 };
    private readonly UiTextBox _text, _npc;
    private readonly UiButton _send;
    private readonly Flow _dice;
    private string _seat = "", _mode = "", _to = "public", _sig = "";
    /// <summary>只说给这些座位听</summary>
    private List<string> _whisper = [];
    private bool _secret;
    private readonly DispatcherTimer _save = new() { Interval = TimeSpan.FromSeconds(1) };
    private Unsent? _saved;

    public UIElement View { get; }

    public Composer(Table t, Action onSend)
    {
        (_t, _host, _onSend) = (t, t as HostTable, onSend);
        _text = Ui.Input("", _ =>
        {
            UpdateSend();
            Later();
        }, multiline: true).Name("输入内容").Story();
        _text.MinHeight = 60;
        _text.MaxHeight = 200;
        _text.PreviewKeyDown += async (_, e) =>
        {
            // 输入法选词时的回车是 ImeProcessed，不会走到这里
            if (e.Key != Key.Enter || Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) return;
            e.Handled = true;
            if (_send!.IsEnabled) await Send();
        };
        _npc = Ui.Input("", _ => Later(), "NPC 名字", 40).Name("NPC 名字");
        _npc.Width = 130;
        _send = new() { Content = "发送", Appearance = Look.Primary, VerticalAlignment = VerticalAlignment.Stretch, MinWidth = 76 };
        _send.Name("发送");
        _send.Click += async (_, _) => await Send();
        var expr = Ui.Input("1D6", _ => { }, max: 100).Name("骰子表达式");
        expr.Width = 110;
        _dice = Ui.Row([.. new[] { "1D100", "1D20", "1D10", "1D8", "1D6", "1D4", "1D3" }.Select(x => Ui.Btn(x, () => _t.Roll(x, Me(_t.View.State)?.Id))), expr, Ui.Btn("掷", () => _t.Roll(expr.Text, Me(_t.View.State)?.Id))]);
        _dice.Visibility = Visibility.Collapsed;
        _pins.Visibility = Visibility.Collapsed;
        _ideas.Visibility = Visibility.Collapsed;
        View = new Border { Child = Ui.Col(8, _pins, _ideas, _tools, _dice, Ui.Row(_text.Grow(160), _send)), Padding = new(16, 10, 16, 12) };
        _save.Tick += (_, _) => Save();
        _saved = t.Unsent;
        if (_saved is not null) Put(_saved);
    }

    // ---------- 没发出的内容 ----------

    private Unsent? Now() => _text.Text.Trim().Length == 0 ? null
        : new(_text.Text) { Seat = _seat, Mode = Enum.TryParse<Channel>(_mode, out var m) ? m : null, To = _to, Npc = _npc.Text, Secret = _secret, Whisper = _whisper.Count > 0 ? [.. _whisper] : null };
    private void Put(Unsent u)
    {
        _whisper = [.. u.Whisper ?? []];
        (_seat, _mode, _to, _secret, _npc.Text, _text.Text) = (u.Seat, u.Mode?.ToString() ?? "", u.To, u.Secret, u.Npc, u.Text);
        _sig = "";
        _text.CaretIndex = _text.Text.Length;
    }
    /// <summary>停下来一秒后再存，不必每个字都写数据库。</summary>
    private void Later()
    {
        _save.Stop();
        _save.Start();
    }
    public void Save()
    {
        _save.Stop();
        // 对方是谁由 Table 记录，这里只比较内容
        var now = Now();
        if (now == (_saved is null ? null : _saved with { Room = null })) return;
        try
        {
            _t.Unsent = now;
            _saved = now;
        }
        catch (System.Data.Common.DbException e)
        {
            Program.LogError(e);
        }
    }
    /// <summary>撤回自己的发言后，把原文和发言方式放回来。已经写了别的内容时接在后面，不丢掉；其中有一段是私密的，就都按私密处理。</summary>
    public void TakeBack(MessageEvent e)
    {
        var rest = _text.Text.Trim();
        var others = e.By == Seat.KpId || e.Vis.IsKp ? [] : e.Vis.Seats.Where(x => x != e.By).ToList();
        // 分头行动时说给自己这组听的，不算私密
        var ours = _t.View.State.GroupOf(e.By) is { } g && g.Seats.Count == e.Vis.Seats.Count && g.Seats.All(e.Vis.Seats.Contains);
        if (ours) others = [];
        var to = e.Vis.IsPublic ? rest.Length > 0 ? _to : "public" : e.Vis.Seats is [var one] ? one : "kp";
        Put(new(rest.Length > 0 ? $"{e.Text}\n{rest}" : e.Text)
        {
            Seat = e.By, Mode = e.Channel, To = e.By == Seat.KpId ? to : _to, Npc = e.Channel == Channel.Npc ? e.Speaker : _npc.Text,
            Secret = e.By == Seat.KpId ? _secret : (!e.Vis.IsPublic && !ours && e.Vis.Seats.Count == 1) || (rest.Length > 0 && _secret),
            Whisper = others.Count > 0 ? others : null,
        });
        Update(_t.View);
        _text.Focus();
    }

    private Seat? Me(GameState s) => s.Seats.Find(x => x.Id == _seat && _t.Mine.Contains(x.Id)) ?? s.Seats.Find(x => _t.Mine.Contains(x.Id));
    private void UpdateSend()
    {
        if (_send is null) return;
        var me = Me(_t.View.State);
        _send.IsEnabled = me is not null && _text.Text.Trim().Length > 0 && (!_t.Busy || me.Id == Seat.KpId || _t.Holder == me.Id);
    }

    public void Update(View v)
    {
        UpdateSend();
        var s = v.State;
        var me = Me(s);
        var aiKp = s.Seats.Find(x => x.Id == Seat.KpId)?.Control == SeatControl.Ai;
        MessageEvent? last = null;
        for (var i = s.Events.Count - 1; i >= 0; i--)
            if (s.Events[i] is MessageEvent msg) { last = msg; break; }
        var mates = _host?.Mates.Count ?? 0;
        var combatAi = _host?.CurrentCombatAiMate(s);
        var pinList = me?.Character is { } mc ? _t.PinnedSkills(mc.Id) : [];
        var ideas = me is null ? [] : _t.IdeasFor(me.Id);
        var sig = $"{me?.Id}|{_t.IsSpectator}|{string.Join(',', _t.Stances)}|{_t.Holder}|{string.Join(',', _t.ReadyTargets)}|{_mode}|{string.Join(',', s.Seats.Select(x => x.Id + x.DisplayName + x.Control))}|{_t.Busy}|{last is null}|{last?.By}|{mates}|{combatAi?.Id}|{s.Combat is not null}|{_host?.CanRewrite}|{_host?.TurnHasMechanics}|{string.Join(',', pinList)}|{_t.CanPonder}|{Program.Services.Prefs.Read}|{_secret}|{string.Join(',', _whisper)}|{_t.Pondering}|{string.Join('\n', ideas)}";
        if (sig == _sig) return;
        _sig = sig;
        _pins.Children.Clear();
        if (me is { Character: { } charNow } && pinList.Count > 0)
        {
            var stNow = s.Status[me.Id];
            _pins.Children.Add(Ui.Muted("常用检定：", 12));
            foreach (var sk in pinList)
            {
                string label;
                try
                {
                    if (charNow.Rpg is null) label = $"{sk} {Sheet.Resolve(charNow, sk, stNow).Value}";
                    else
                    {
                        var rv = RpgRules.Resolve(charNow, sk, stNow);
                        label = charNow.System == RuleSystem.Dnd5e ? $"{sk} {RpgRules.Signed(rv.Modifier)}" : $"{sk} {rv.Modifier}";
                    }
                }
                catch (CocException) { label = sk; }
                _pins.Children.Add(Ui.Btn(label, () => _t.Check(me.Id, sk, _t.DefaultCheck)).Enabled(!_t.Busy));
            }
            _pins.Visibility = Visibility.Visible;
        }
        else _pins.Visibility = Visibility.Collapsed;
        ShowIdeas(ideas);
        _tools.Children.Clear();
        _text.IsEnabled = me is not null;
        if (me is null)
        {
            _tools.Children.Add(Safety());
            _tools.Children.Add(Ui.Muted(_t.IsSpectator ? "旁观中（仅看公开内容，不能操作）" : "你不在座位上，只能旁观。"));
            return;
        }
        var kp = me.Id == Seat.KpId;
        Option[] modes = kp ? [new("Narration", "叙述"), new("Npc", "NPC"), new("Ooc", "场外")] : [new("Action", "行动"), new("Say", "说话"), new("Ooc", "场外")];
        if (modes.All(m => m.Value != _mode)) _mode = modes[0].Value;
        _text.PlaceholderText = kp ? "叙述场景或扮演 NPC" : _t.Busy ? "可以先写好，等这一轮结束再发送" : $"{me.DisplayName}要做什么？（回车发送，Shift+回车换行）";

        void Add(UIElement e) => _tools.Children.Add(e);
        var mine = s.Seats.Where(x => _t.Mine.Contains(x.Id)).ToList();
        if (mine.Count > 1) Add(Ui.Select(mine.Select(x => new Option(x.Id, x.DisplayName)), me.Id, x =>
        {
            _seat = x;
            Later();
            Update(_t.View);
        }).Name("发言角色"));
        Add(Ui.Segments(modes, _mode, m =>
        {
            _mode = m;
            Later();
            Update(_t.View);
        }));
        if (kp && _mode == "Npc") Add(_npc);
        if (kp && _mode != "Ooc")
            Add(Ui.Select([new("public", "所有人"), new("kp", "仅自己备注"), .. Core.Engine.Actions.Investigators(s).Select(x => new Option(x.Id, $"只给 {x.DisplayName}"))], _to, x =>
            {
                _to = x;
                Later();
            }).Name("谁能看到"));
        if (!kp && _mode != "Ooc")
        {
            Add(Ui.Check("只让 KP 知道", _secret, x =>
            {
                _secret = x;
                if (x) _whisper = [];
                Later();
                Update(_t.View);
            }));
            var others = Core.Engine.Actions.Investigators(s).Where(x => x.Id != me.Id).ToList();
            var missing = _whisper.Any(id => others.All(x => x.Id != id));
            if (others.Count > 0 || missing)
                Add(Hint(Ui.Btn(missing ? "请重选收信人" : _whisper.Count > 0 ? $"悄悄告诉 {string.Join('、', others.Where(x => _whisper.Contains(x.Id)).Select(x => x.DisplayName))} ✓" : "递纸条", () => PlayDialogs.Whisper(others, _whisper, picked =>
                {
                    (_whisper, _secret) = ([.. picked], false);
                    Later();
                    Update(_t.View);
                }), _whisper.Count > 0 ? Look.Primary : Look.Secondary), "只说给选中的人听。KP 始终看得到"));
        }
        Add(Ui.Btn("骰子", () => { _dice.Visibility = _dice.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible; }));
        Add(Safety());
        if (!kp && _t.Holder is null && (_t.Busy ? aiKp : !aiKp))
            Add(Hint(Ui.Btn(aiKp ? "等等" : "我要插话", () => _t.Hold(me.Id, true), icon: Icon.HandRight24), aiKp ? "让主持人在下一个动作前停下，听你说完再继续。已经掷出的骰子不变" : "向 KP 示意你有话要说"));
        Add(Hint(Ui.Btn("说话输入", Dictate, icon: Icon.Mic24), "用 Windows 自带的语音输入，转成文字后先放进输入框，改好再发"));
        if (Program.Services.Prefs.Read) Add(Hint(Ui.Btn("别读了", Voice.Stop, icon: Icon.SpeakerMute24), "停下正在朗读的内容，之后的新内容照常朗读"));
        if (_t.Busy)
        {
            if (_host is not null) Add(Ui.Btn("停止", _host.Stop, Look.Danger, Icon.Stop24));
            return;
        }
        if (_t.CanPonder && !kp && me.Character is not null && last is not null && !_t.Pondering && ideas.Count == 0)
        {
            var ponder = Ui.Btn("行动灵感", () => _t.Ponder(me.Id), icon: Icon.Lightbulb24);
            ponder.ToolTip = "不知道做什么？让 AI 按你的角色知道的事给几个方向，选中后还可以修改";
            Add(ponder);
        }
        if (_host is not null && aiKp && _host.CanRewrite)
        {
            var rewrite = Ui.Btn("换个说法", _host.Rewrite, icon: Icon.Edit24);
            rewrite.ToolTip = "保留刚才的骰子和数值，只重写叙述";
            Add(rewrite);
        }
        if (_host is not null && aiKp && last?.By == Seat.KpId)
            Add(Ui.Btn("整轮重来", async () =>
            {
                if (_host.TurnHasMechanics && !await Shell.Current.Confirm("整轮重来？", "这一轮的检定、掷骰和状态变化都会作废并重新生成。如果只想改文字，请用“换个说法”。", "整轮重来", true)) return;
                await _host.Regenerate();
            }, icon: Icon.ArrowClockwise24));
        if (aiKp && (last is not null || s.Combat is not null))
        {
            var targets = _t.ReadyTargets;
            if (!kp && targets.Count >= 2)
            {
                var readySet = _t.ReadySeats.ToHashSet();
                Stance? stance = _t.Stances.TryGetValue(me.Id, out var told) ? told : null;
                var count = targets.Count(readySet.Contains);
                var waiting = s.Seats.Where(x => targets.Contains(x.Id) && !readySet.Contains(x.Id)).Select(x => x.DisplayName).ToList();
                UiButton Say(Stance v, string label, string done, string tip) =>
                    Hint(Ui.Btn(stance == v ? done : label, () => _t.SetStance(me.Id, stance == v ? null : v), stance == v ? Look.Primary : Look.Secondary), tip);
                Add(Say(Stance.Done, "我说完了", "已说完 ✓", "所有人都说完或让过后，KP 会自动继续"));
                Add(Say(Stance.Pass, "这轮让过", "已让过 ✓", "这轮不行动，主持人不会追着问你"));
                Add(Say(Stance.More, "还要补充", "等我补充 ✓", "请大家先等等你"));
                Add(Hint(Ui.Btn("请人发言", () => PlayDialogs.Invite(_t, me.Id)), "请主持人找机会问问某人，不显示是谁提的"));
                var progress = Ui.Muted($"已准备 {count}/{targets.Count}", 12);
                if (waiting.Count > 0) progress.ToolTip = $"等待：{string.Join("、", waiting)}";
                var more = s.Seats.Where(y => y.Id != me.Id && _t.Stances.GetValueOrDefault(y.Id) == Stance.More && _t.Stances.ContainsKey(y.Id)).Select(y => y.DisplayName).ToList();
                if (more.Count > 0) progress.Text += $"，{string.Join("、", more)}还要补充";
                Add(progress);
                if (_host is not null)
                {
                    var skip = Ui.Btn("KP 继续（跳过等待）", _t.Advance, icon: Icon.Play24);
                    skip.ToolTip = "不等待其余玩家，直接让 KP 继续";
                    Add(skip);
                }
            }
            else Add(Ui.Btn("KP 继续", _t.Advance, icon: Icon.Play24).Tip("不发言，直接让 KP 继续"));
        }
        if (_host is not null && kp && mates > 0)
        {
            if (s.Combat is not null)
            {
                if (combatAi is not null) Add(Ui.Btn($"AI 行动（{combatAi.DisplayName}）", _host.Advance));
            }
            else Add(Ui.Btn("AI 全体行动", _host.Advance));
        }
    }

    private async Task Dictate()
    {
        const string told = "voiceNotice";
        if (!Program.Services.Store.Setting<bool>(told))
        {
            if (!await Shell.Current.Confirm("使用 Windows 语音输入", "会打开系统自带的语音输入（与按 Win+H 相同）。声音由 Windows 处理，可能会联网发送给微软；D101 只收到转好的文字，不保存录音。", "知道了，打开")) return;
            Program.Services.Store.SetSetting(told, true);
        }
        // 开口说话时先安静下来
        Voice.Stop();
        _text.Focus();
        Voice.Dictate();
    }

    /// <summary>只加提示，读屏软件读到的仍是按钮上的字。</summary>
    private static UiButton Hint(UiButton b, string text)
    {
        b.ToolTip = text;
        return b;
    }

    /// <summary>始终可以按，生成中也一样。</summary>
    private UiButton Safety()
    {
        var b = Ui.Btn("安全牌", () => PlayDialogs.Safety(_t), icon: Icon.ShieldCheckmark24);
        b.ToolTip = "内容让你不舒服时，可以暂停、淡化或跳过，不显示是谁按的";
        return b;
    }

    private void ShowIdeas(IReadOnlyList<string> ideas)
    {
        _ideas.Children.Clear();
        _ideas.Visibility = _t.Pondering || ideas.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (_ideas.Visibility != Visibility.Visible) return;
        if (_t.Pondering)
        {
            _ideas.Children.Add(Ui.Muted("正在想几个方向，你可以照常输入…", 12));
            _ideas.Children.Add(Ui.Btn("不用想了", _t.StopPondering));
            return;
        }
        _ideas.Children.Add(Ui.Muted("可以试试：", 12));
        foreach (var x in ideas)
        {
            var b = Ui.Btn(x, () => Take(x));
            b.Content = new TextBlock { Text = x, TextWrapping = TextWrapping.Wrap, MaxWidth = 420 };
            _ideas.Children.Add(b);
        }
        if (_t.Busy) return;
        if ((_t as GuestTable)?.Guest.Ideas.Left != 0)
            _ideas.Children.Add(Ui.Btn("换一批", () => Me(_t.View.State) is { } me ? _t.Ponder(me.Id) : Task.CompletedTask, icon: Icon.ArrowClockwise24));
        _ideas.Children.Add(Ui.Btn("收起", _t.ClearIdeas));
    }

    /// <summary>把建议放进输入框，不直接发送。已经写了内容时接在后面。</summary>
    private void Take(string idea)
    {
        var rest = _text.Text.TrimEnd();
        _mode = "Action";
        _text.Text = rest.Length > 0 ? $"{rest}\n{idea}" : idea;
        _text.CaretIndex = _text.Text.Length;
        Later();
        Update(_t.View);
        _text.Focus();
    }

    private async Task Send()
    {
        if (Me(_t.View.State) is not { } me) return;
        var text = _text.Text.Trim();
        var mode = Enum.Parse<Channel>(_mode);
        if (me.Id != Seat.KpId && _whisper.Count > 0 && (mode == Channel.Ooc || _whisper.Any(id => id == me.Id || !_t.View.State.Seats.Any(x => x.Id == id && x.Character is not null))))
            throw new CocException("纸条不能作为场外发言公开。请切回说话或行动，重新选择收信人或取消递纸条。");
        Voice.Stop();
        _text.Text = "";
        _onSend();
        var ok = await Ui.Attempt(() =>
        {
            if (me.Id != Seat.KpId || _host is null) return _t.Say(me.Id, mode, text, _secret && mode != Channel.Ooc, mode == Channel.Ooc ? null : _whisper.ToList());
            var vis = _to switch { "public" => Vis.Public, "kp" => Vis.Kp, _ => Vis.For(_to) };
            return mode switch
            {
                Channel.Npc => _host.Session.Npc(_npc.Text, text, vis),
                Channel.Ooc => _host.Session.Say(Seat.KpId, Channel.Ooc, text),
                _ => _host.Session.Narrate(text, vis),
            };
        });
        // 没发出去就把文字还给用户；已经入库的不要重复
        if (!ok && _text.Text.Length == 0 && !_t.View.Log.TakeLast(12).Any(e => e is MessageEvent m && m.Text == text)) _text.Text = text;
    }
}
