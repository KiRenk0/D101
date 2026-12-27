using System.Security.Cryptography;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;

namespace AiCoc.Core.Play;

[JsonConverter(typeof(CamelEnum<ThemeName>))]
public enum ThemeName { Archive, Mythos, Plain }

[JsonConverter(typeof(CamelEnum<ThemeMode>))]
public enum ThemeMode { Auto, Light, Dark }

public sealed record Prefs
{
    public ThemeName Theme { get; init; }
    public ThemeMode Mode { get; init; }
    public double Scale { get; init; } = 1;
    /// <summary>界面字体，空值跟随主题。各平台写法不同，找不到时用默认字体。</summary>
    public string UiFont { get; init; } = "";
    /// <summary>叙述、对白、线索与正文的字体，空值与界面相同</summary>
    public string TextFont { get; init; } = "";
    /// <summary>真人检定时由玩家自己点骰子</summary>
    public bool ManualRoll { get; init; } = true;
    /// <summary>AI 队友在玩家之后自动行动</summary>
    public bool AutoMates { get; init; } = true;
    /// <summary>启动时检查新版本，每天最多一次</summary>
    public bool AutoUpdate { get; init; } = true;
    /// <summary>键为 kp、player、summary</summary>
    public Dictionary<string, string> Models { get; init; } = [];
}

/// <summary>界面共用的服务：存储、密钥、模型与偏好。</summary>
public sealed class Services(Store store, ISecretStore secrets, LlmClient llm)
{
    /// <summary>把地图画成带坐标的图片，由界面提供</summary>
    public Func<MapState, string?>? DrawPicture { get; set; }
    public Store Store { get; } = store;
    public ISecretStore Secrets { get; } = secrets;
    public LlmClient Llm { get; } = llm;
    public Prefs Prefs { get; private set; } = store.Setting<Prefs>("prefs") ?? new();
    public event Action? PrefsChanged;

    public void SetPrefs(Prefs p)
    {
        Prefs = p;
        Store.SetSetting("prefs", p);
        PrefsChanged?.Invoke();
    }

    public LlmProfile ProfileFor(Role role, Game? game = null)
    {
        var key = role.ToString().ToLowerInvariant();
        var id = game?.Models.GetValueOrDefault(key) ?? Prefs.Models.GetValueOrDefault(key) ?? game?.Models.GetValueOrDefault("kp") ?? Prefs.Models.GetValueOrDefault("kp");
        return (id is null ? null : Store.Profile(id)) ?? Store.Profiles().FirstOrDefault() ?? throw new CocException("还没有配置模型。请先到“设置”里添加一个 LLM 接口");
    }

    public LlmProfile? FallbackProfile(LlmProfile primary, Game? game = null)
    {
        var id = game?.Models.GetValueOrDefault("fallback") ?? Prefs.Models.GetValueOrDefault("fallback");
        if (string.IsNullOrEmpty(id) || id == primary.Id) return null;
        return Store.Profile(id);
    }

    public Task<ChatResult> Chat(Role role, ChatRequest r, Action<string>? onText = null, CancellationToken ct = default, Game? game = null) =>
        ChatTracked(role, r, onText, null, null, null, ct, game);

    /// <summary>支持思考回调、备用接口自动切换与用量回调的请求。</summary>
    public async Task<ChatResult> ChatTracked(
        Role role, ChatRequest r, Action<string>? onText, Action? onThinking,
        Action<LlmProfile, LlmProfile, LlmException>? onFallback,
        Action<LlmProfile, TokenUsage?>? onUsed,
        CancellationToken ct = default, Game? game = null)
    {
        var primary = ProfileFor(role, game);
        var fallback = FallbackProfile(primary, game);
        var emitted = false;
        void Wrap(string t)
        {
            emitted = true;
            onText?.Invoke(t);
        }
        try
        {
            var res = await Llm.Chat(primary, r, onText is null ? null : Wrap, ct, onThinking);
            onUsed?.Invoke(primary, res.Usage);
            return res;
        }
        catch (LlmException e) when (!emitted && fallback is not null && e.Kind is LlmErrorKind.Rate or LlmErrorKind.Server or LlmErrorKind.Network)
        {
            onFallback?.Invoke(primary, fallback, e);
            var res = await Llm.Chat(fallback, r, onText, ct, onThinking);
            onUsed?.Invoke(fallback, res.Usage);
            return res;
        }
    }
}

public sealed record View(IReadOnlyList<GameEvent> Log, GameState State);

/// <summary>输入框里还没发出的内容，按存档留在本机，下次打开时放回。不进备份，也不发给别人。</summary>
public sealed record Unsent(string Text)
{
    /// <summary>发言角色</summary>
    public string Seat { get; init; } = "";
    public Channel? Mode { get; init; }
    /// <summary>KP 发言给谁看：public、kp 或座位编号</summary>
    public string To { get; init; } = "public";
    public string Npc { get; init; } = "";
    public bool Secret { get; init; }
    /// <summary>加入别人的房间时，是哪一个房间</summary>
    public string? Room { get; init; }
}

public sealed record TurnError(string Message, string? Model = null);
public sealed record RecapCache(int LastSeq, string Text, long CreatedAt);

/// <summary>跑团界面只认这个类型，不区分自己是房主还是加入者。</summary>
public abstract class Table : IDisposable
{
    private View? _view;

    public event Action? Changed;
    /// <summary>需要提示用户的消息</summary>
    public event Action<string>? Notice;

    public Draft? Draft { get; protected set; }
    public virtual TurnProgress? Progress => null;
    public virtual TurnError? LastError => null;
    public abstract IReadOnlyList<GateInfo> Gates { get; }
    public abstract string Title { get; }
    /// <summary>本机控制的座位</summary>
    public abstract IReadOnlyList<string> Mine { get; }
    public virtual bool IsSpectator => false;
    public virtual IReadOnlyList<string> ReadySeats => [];
    public virtual IReadOnlyList<string> ReadyTargets => [];
    public virtual Task SetReady(string seatId, bool ready) => Task.CompletedTask;
    public abstract bool Busy { get; }
    public virtual bool Offline => false;
    public bool IsKp => Mine.Contains(Seat.KpId);
    /// <summary>结算时用来认出这一局：第一条事件的编号。改名、导入到别的设备都不变，加入者也看得到。</summary>
    public string SettleKey => View.Log.Count > 0 ? View.Log[0].Id : "";
    public abstract RuleSystem System { get; }
    /// <summary>规则书给出的检定骰；没有时为空</summary>
    public abstract CheckExtra? DefaultCheck { get; }

    /// <summary>输入框里还没发出的内容；没有时为空</summary>
    public abstract Unsent? Unsent { get; set; }

    /// <summary>每局一份的私人笔记（不进模型提示词，不发给其他玩家）。</summary>
    public abstract string Notes { get; set; }

    /// <summary>人物与地点备注（按存档存本地设置）。</summary>
    public abstract WorldNotes WorldNotes { get; set; }

    /// <summary>常用检定：固定在输入框上方的技能名（按角色卡保存）。</summary>
    public virtual IReadOnlyList<string> PinnedSkills(string characterId) => [];
    public virtual void TogglePin(string characterId, string skill) { }

    /// <summary>本机可见的日志与由它推出的状态</summary>
    public View View => _view ??= MakeView();
    protected abstract View MakeView();

    protected void Bump()
    {
        _view = null;
        Changed?.Invoke();
    }
    protected void Notify(string text) => Notice?.Invoke(text);

    public abstract Task Say(string seatId, Channel channel, string text, bool secret);
    public abstract Task Check(string seatId, string skill, CheckExtra? extra = null);
    public abstract Task Roll(string expr);
    public abstract Task Push(string checkId, string how);
    public abstract Task Advance();
    /// <summary>整理物品，含义同 move_item 动作。add、discard 和改名改数量只有房主能用。</summary>
    public abstract Task Item(string seatId, ItemMsg m);
    /// <summary>移动自己的棋子</summary>
    public abstract Task StepToken(string seatId, string to);
    /// <summary>在地图上指一下某个格子，只显示几秒，不写进记录</summary>
    public abstract void Point(string at);
    /// <summary>有人指了某个格子：名字和坐标</summary>
    public event Action<string, string>? Pointed;
    protected void ShowPoint(string name, string at) => Pointed?.Invoke(name, at);
    /// <summary>改动线索墙</summary>
    public abstract Task Wall(string seatId, WallMsg m);
    /// <summary>按安全牌：立刻停止生成，记录里不写是谁</summary>
    public abstract Task Safety(SafetyKind kind);
    /// <summary>投票，结束前可以改投</summary>
    public abstract Task Cast(string seatId, string voteId, int option);
    /// <summary>这次投票已投几人、共几人；没有投票时为空</summary>
    public abstract BallotsMsg? Ballots { get; }
    /// <summary>本机座位投过什么，只在本机显示</summary>
    protected Dictionary<(string Vote, string Seat), int> Own { get; } = [];
    public int? CastBy(string voteId, string seatId) => Own.TryGetValue((voteId, seatId), out var i) ? i : null;
    /// <summary>现实时间的倒计时；没有时为空</summary>
    public Countdown? Timer { get; private set; }
    protected void SetTimer(string title, int seconds)
    {
        Timer = seconds > 0 ? new(title, seconds, Environment.TickCount64 + seconds * 1000L) : null;
        Bump();
    }
    public abstract void Answer(string gateId, bool ok);
    public abstract void Dispose();
}

/// <param name="EndsAt">按本机开机时间计，不受调整系统时间影响</param>
public sealed record Countdown(string Title, int Total, long EndsAt)
{
    public int Left => (int)Math.Max(0, (EndsAt - Environment.TickCount64 + 999) / 1000);
}

/// <param name="Reply">true 为同意</param>
public sealed record JoinRequest(string ClientId, string Name, string Address, Action<bool> Reply);

public sealed class HostTable : Table, IGates
{
    private readonly Services _s;
    private readonly List<(GateInfo Info, TaskCompletionSource<bool> Done)> _gates = [];
    private readonly Dictionary<Role, Limits> _limits = [];
    private readonly SynchronizationContext? _context = SynchronizationContext.Current;
    private RoomServer? _server;
    private RoomBeacon? _beacon;
    private readonly HashSet<string> _ready = [];
    private bool _working;
    private readonly Dictionary<string, int> _ballots = [];
    private string _ballotVote = "";
    private TurnProgress? _progress;
    private TurnError? _lastError;
    private Func<Task>? _retry;
    private string? _lastModel;
    private CancellationTokenSource? _ponder;
    private (string SeatId, int LastSeq, List<string> Items)? _ideas;
    private readonly List<(string Role, LlmProfile Profile, TokenUsage Tokens)> _pendingUsage = [];

    public Game Game { get; private set; }
    public Session Session { get; }
    public Library Library { get; private set; }
    public RoomHost? Room { get; private set; }
    public RoomSave? RoomSave { get; private set; }
    public int RoomPort => _server?.Port ?? 0;
    public List<JoinRequest> Joins { get; } = [];
    public override TurnProgress? Progress => _progress;
    public override TurnError? LastError => _lastError;
    public GameUsage Usage => _s.Store.Setting<GameUsage>($"usage:{Game.Id}") ?? new();

    public void ClearUsage()
    {
        _s.Store.RemoveSetting($"usage:{Game.Id}");
        Bump();
    }

    public void DismissError()
    {
        _lastError = null;
        _retry = null;
        Bump();
    }

    public Task Retry() => _retry is { } fn ? fn() : Task.CompletedTask;

    public HostTable(Services s, string gameId)
    {
        _s = s;
        Game = s.Store.Game(gameId) ?? throw new CocException("找不到这个存档");
        Library = BuildLibrary(Game);
        Session? created = null;
        created = new(new()
        {
            System = Game.System, Seats = Game.Seats, Log = s.Store.Log(gameId), Library = Library, House = Game.House, Safety = Game.Limits,
            Campaign = Game.CampaignId is { } cid ? s.Store.Campaign(cid) : null, Gates = this,
            Append = (items, by) => Task.Run<IReadOnlyList<GameEvent>>(() => s.Store.Append(gameId, items, by)),
            Chat = (role, r, onText, ct) =>
            {
                _lastModel = s.ProfileFor(role, Game).Name;
                return s.ChatTracked(role, r, onText,
                    () => Post(() => created?.ReportThinking("思考中", _progress?.Step ?? 0)),
                    (from, to, _) =>
                    {
                        _lastModel = to.Name;
                        Post(() => Notify($"主接口“{from.Name}”暂时不可用，已自动切换到备用接口“{to.Name}”"));
                    },
                    (profile, usage) => RecordCall(role, profile, usage),
                    ct, Game);
            },
            Picture = m => s.DrawPicture?.Invoke(m),
            Limits = role => _limits.GetValueOrDefault(role) ?? new(32000, 4000),
        });
        Session = created;
        Session.Changed += () =>
        {
            Room?.Sync();
            Bump();
        };
        // 模型的流式回调在后台线程，转回界面线程
        Session.DraftChanged += d => Post(() => SetDraft(d));
        Session.ProgressChanged += p => Post(() => SetProgress(p));
    }

    private void Post(Action a)
    {
        if (_context is null || _context == SynchronizationContext.Current) a();
        else _context.Post(_ => a(), null);
    }

    private void RecordCall(Role role, LlmProfile profile, TokenUsage? usage)
    {
        _lastModel = profile.Name;
        if (usage is null || usage.Empty) return;
        lock (_pendingUsage) _pendingUsage.Add((role.ToString().ToLowerInvariant(), profile, usage));
    }

    private void FlushUsage()
    {
        List<(string Role, LlmProfile Profile, TokenUsage Tokens)> batch;
        lock (_pendingUsage)
        {
            if (_pendingUsage.Count == 0) return;
            batch = [.. _pendingUsage];
            _pendingUsage.Clear();
        }
        var u = Usage;
        var now = Store.Now;
        foreach (var group in batch.GroupBy(x => (x.Role, x.Profile.Id)))
        {
            var profile = group.First().Profile;
            var total = group.Aggregate(TokenUsage.Zero, (acc, x) => acc.Add(x.Tokens));
            u = u.Add(new(now, group.Key.Role, profile.Name, profile.Model, total, profile.EstimateCost(total), profile.PriceUnit.Length > 0 ? profile.PriceUnit : "¥"));
        }
        _s.Store.SetSetting($"usage:{Game.Id}", u);
    }

    private void SetProgress(TurnProgress? p)
    {
        if (p is not null && !Session.Busy) return;
        _progress = p;
        Bump();
    }

    private Library BuildLibrary(Game g) => new(g.ModuleId is { } m ? _s.Store.Book(m) : null, [.. g.BookIds.Select(_s.Store.Book).OfType<Book>()], [.. (g.TableIds ?? []).Select(_s.Store.Table).OfType<RandomTable>()]);

    /// <summary>开局后修改存档名称、模型、模组、故事书、规则书或额外要求，下一轮起生效。</summary>
    public void UpdateGame(Game updated)
    {
        var title = updated.Title.Trim();
        if (title.Length == 0) throw new CocException("请填写存档名称");
        var next = Game with
        {
            Title = title.Length > 60 ? title[..60] : title,
            ModuleId = updated.ModuleId,
            BookIds = [.. updated.BookIds],
            Models = new(updated.Models),
            House = updated.House,
            CampaignId = updated.CampaignId,
            TableIds = updated.TableIds is { Count: > 0 } ts ? [.. ts] : null,
            Lines = Limit(updated.Lines),
            Veils = Limit(updated.Veils),
        };
        static string? Limit(string? s) => s?.Trim() is { Length: > 0 } t ? t[..Math.Min(1000, t.Length)] : null;
        _s.Store.Save(next);
        Game = next;
        Library = BuildLibrary(next);
        Session.UpdateConfig(Library, next.House, next.CampaignId is { } cid ? _s.Store.Campaign(cid) : null, next.Limits);
        _lastError = null;
        Bump();
    }

    private void SetDraft(Draft? d)
    {
        // 排队期间这一轮可能已经结束
        if (d is not null && !Session.Busy) return;
        Draft = d;
        Room?.DraftChanged(d);
        Bump();
    }

    public override string Title => Game.Title;
    public override RuleSystem System => Game.System;
    public override CheckExtra? DefaultCheck => System == RuleSystem.Custom && Library.Check is { } c ? new(Dice: c.Dice, Low: c.Low) : null;
    public override bool Busy => _working || Session.Busy;
    public override IReadOnlyList<GateInfo> Gates => [.. _gates.Select(g => g.Info)];
    public override IReadOnlyList<string> Mine => [.. Session.State.Seats.Where(s => s.Control == Control.Local).Select(s => s.Id)];
    public override IReadOnlyList<string> ReadySeats => [.. _ready];
    public override IReadOnlyList<string> ReadyTargets => [.. Actions.Investigators(Session.State)
        .Where(s => s.Control != Control.Ai && (s.Control != Control.Remote || Room?.Online(s.Id) == true))
        .Select(s => s.Id)];

    private void ClearReady()
    {
        if (_ready.Count == 0) return;
        _ready.Clear();
        Room?.ReadyChanged([]);
    }

    private void PruneReady()
    {
        var valid = ReadyTargets.ToHashSet();
        if (_ready.RemoveWhere(id => !valid.Contains(id)) > 0) Room?.ReadyChanged(ReadySeats);
    }

    public override Task SetReady(string seatId, bool ready)
    {
        if (seatId == Seat.SpectatorId || seatId == Seat.KpId) throw new CocException("不能为该座位切换准备状态");
        var changed = ready ? _ready.Add(seatId) : _ready.Remove(seatId);
        if (changed)
        {
            Room?.ReadyChanged(ReadySeats);
            Bump();
        }
        if (AiKp && !Busy && !Session.State.Paused)
        {
            var targets = ReadyTargets;
            if (targets.Count >= 2 && targets.All(_ready.Contains)) return Run();
        }
        return Task.CompletedTask;
    }

    public override Unsent? Unsent
    {
        get => _s.Store.Setting<Unsent>($"unsent:{Game.Id}");
        set
        {
            if (value is null) _s.Store.RemoveSetting($"unsent:{Game.Id}");
            else _s.Store.SetSetting($"unsent:{Game.Id}", value);
        }
    }

    public override string Notes
    {
        get => _s.Store.Setting<string>($"notes:{Game.Id}") ?? "";
        set
        {
            if (string.IsNullOrEmpty(value)) _s.Store.RemoveSetting($"notes:{Game.Id}");
            else _s.Store.SetSetting($"notes:{Game.Id}", value);
        }
    }

    public override WorldNotes WorldNotes
    {
        get => _s.Store.Setting<WorldNotes>($"world:{Game.Id}") ?? new();
        set
        {
            if (value.Npcs.Count == 0 && value.Places.Count == 0) _s.Store.RemoveSetting($"world:{Game.Id}");
            else _s.Store.SetSetting($"world:{Game.Id}", value);
            Bump();
        }
    }

    /// <summary>记录打开时间戳，并返回上一次打开的时间戳（首次为 0）。</summary>
    public long TouchOpened()
    {
        var key = $"opened:{Game.Id}";
        var prev = _s.Store.Setting<long>(key);
        _s.Store.SetSetting(key, Store.Now);
        return prev;
    }

    public static int DaysSince(long prevMs, long nowMs) => prevMs <= 0 || nowMs <= prevMs ? 0 : (int)((nowMs - prevMs) / 86_400_000L);

    /// <summary>生成无剧透的“上次讲到”回顾（按视角与最新序号本地缓存）。</summary>
    public async Task<string> GenerateRecap(bool forceRefresh = false, CancellationToken ct = default)
    {
        var viewer = IsKp ? Seat.KpId : Mine.FirstOrDefault() ?? "viewer";
        var key = $"recap:{Game.Id}:{viewer}";
        var lastSeq = View.State.LastSeq;
        if (!forceRefresh && _s.Store.Setting<RecapCache>(key) is { } cached && cached.LastSeq == lastSeq && cached.Text.Length > 0)
            return cached.Text;
        var log = Session.Log.ToArray();
        if (_s.Store.Profiles().Count == 0)
            return Prompts.LocalRecap(Session.State.Seats, log, viewer);
        var p = _s.ProfileFor(Role.Summary, Game);
        var req = Prompts.Recap(Session.State.Seats, log, viewer, new(p.ContextTokens, Math.Min(p.MaxTokens, p.ContextTokens / 3)), Game.System);
        var res = await _s.Chat(Role.Summary, req, null, ct, Game);
        var text = res.Text.Trim();
        if (text.Length == 0) return Prompts.LocalRecap(Session.State.Seats, log, viewer);
        _s.Store.SetSetting(key, new RecapCache(lastSeq, text, Store.Now));
        return text;
    }

    /// <summary>正在想“行动灵感”，不占用整桌，期间可以照常发言。</summary>
    public bool Pondering => _ponder is not null;

    /// <summary>该座位当前可用的行动灵感。局面有新变化后自动作废。</summary>
    public IReadOnlyList<string> IdeasFor(string seatId) =>
        _ideas is { } x && x.SeatId == seatId && x.LastSeq == Session.State.LastSeq ? x.Items : [];

    public void ClearIdeas()
    {
        _ideas = null;
        Bump();
    }

    /// <summary>给真人玩家想几条可选的行动。只存在内存里，不写进记录，也不发给别人。</summary>
    public async Task Ponder(string seatId)
    {
        if (Busy || Pondering) throw new CocException("请等这一轮结束再试");
        var state = Session.State;
        if (seatId == Seat.KpId || !Mine.Contains(seatId) || state.Seats.Find(x => x.Id == seatId)?.Character is null)
            throw new CocException("只能为本机操作的角色想点子");
        var p = _s.ProfileFor(Role.Player, Game);
        var seq = state.LastSeq;
        var req = Prompts.Ideas(state.Seats, Session.Log.ToArray(), seatId, new(p.ContextTokens, Math.Min(p.MaxTokens, p.ContextTokens / 3)), Game.System, Mine.Count > 1, IdeasFor(seatId), Game.Limits);
        using var cts = new CancellationTokenSource();
        _ponder = cts;
        Bump();
        try
        {
            var res = await _s.ChatTracked(Role.Player, req, null, null, null, (profile, usage) =>
            {
                if (usage is null || usage.Empty) return;
                lock (_pendingUsage) _pendingUsage.Add(("player", profile, usage));
            }, cts.Token, Game);
            // 想的时候局面已经变了，这一批就不再适用
            if (cts.IsCancellationRequested || Session.State.LastSeq != seq) return;
            var items = Prompts.ParseIdeas(res.Text);
            if (items.Count == 0) throw new CocException("模型没有给出可用的建议，可以再试一次");
            _ideas = (seatId, seq, items);
        }
        catch (Exception e) when (cts.IsCancellationRequested && e is OperationCanceledException or LlmException { Kind: LlmErrorKind.Aborted })
        {
            // 用户取消或离开了这一局
        }
        finally
        {
            _ponder = null;
            FlushUsage();
            Bump();
        }
    }
    public void StopPondering() => _ponder?.Cancel();

    /// <summary>从当前可见记录提取战役草稿（供用户审阅后保存）。</summary>
    public async Task<CampaignDraft> ExtractCampaignFacts(Campaign? existing, CancellationToken ct = default)
    {
        var vis = View.State;
        if (_s.Store.Profiles().Count == 0)
        {
            var clues = vis.Clues.Select(c => $"{c.Title}：{c.Text}").ToList();
            var places = WorldDirectory.Build(vis).Where(x => x.Kind == "place").Select(x => x.Name).ToList();
            var facts = places.Count > 0 ? new List<string> { $"曾到访：{string.Join('、', places)}" } : [];
            return new(existing is null ? facts : [.. existing.Facts.Concat(facts).Distinct()], [.. existing?.Relations ?? []], [.. (existing?.OpenClues ?? []).Concat(clues).Distinct()]);
        }
        var res = await _s.Chat(Role.Summary, Prompts.CampaignFacts(vis, existing, Game.System), null, ct, Game);
        return Campaign.ParseDraft(res.Text);
    }

    /// <summary>让模型把地图图片整理成格子，结果由用户核对后再保存。</summary>
    /// <param name="picture">已经叠好坐标网格的图片</param>
    public async Task<(BattleMap Map, List<string> Notes)> ReadMap(string picture, int width, int height, CancellationToken ct = default)
    {
        try
        {
            var res = await _s.ChatTracked(Role.Vision, Prompts.ReadMap(picture, width, height), null, null, null, (profile, usage) =>
            {
                if (usage is null || usage.Empty) return;
                lock (_pendingUsage) _pendingUsage.Add(("vision", profile, usage));
            }, ct, Game);
            return Prompts.ParseMap(res.Text, width, height);
        }
        catch (LlmException e) when (e.Kind is LlmErrorKind.Request)
        {
            throw new CocException($"{e.Message}\n如果这个模型不支持图片，请在“本局设置”里另选一个读图模型，或手动画墙和标注。");
        }
        finally
        {
            FlushUsage();
        }
    }

    public Game Branch(int upToSeq, string? title = null) => _s.Store.BranchGame(Game.Id, upToSeq, title);

    public override IReadOnlyList<string> PinnedSkills(string characterId) =>
        _s.Store.Setting<List<string>>($"pins:{characterId}") ?? [];

    public override void TogglePin(string characterId, string skill)
    {
        var list = new List<string>(PinnedSkills(characterId));
        if (!list.Remove(skill))
        {
            if (list.Count >= 8) list.RemoveAt(0);
            list.Add(skill);
        }
        if (list.Count == 0) _s.Store.RemoveSetting($"pins:{characterId}");
        else _s.Store.SetSetting($"pins:{characterId}", list);
        Bump();
    }

    protected override View MakeView()
    {
        var log = Session.Log.ToArray();
        var mine = Mine;
        if (mine.Contains(Seat.KpId)) return new(log, Session.State);
        // 多名本机玩家共用屏幕：合并各自可见的事件，私密内容由界面再遮一层；敌人精确数值对玩家隐藏
        var seen = mine.DefaultIfEmpty("-").SelectMany(id => GameLog.Visible(log, id)).Select(e => e.Seq).ToHashSet();
        var maps = MapFog.Party(log);
        var viewer = mine.FirstOrDefault() ?? "viewer";
        GameEvent[] visible = [.. log.Where(e => seen.Contains(e.Seq)).Select(e => e is CombatEvent { Combat: { } c } ce ? ce with { Combat = c.PublicFor(viewer) } : e).Concat(maps).OrderBy(e => e.Seq)];
        return new(visible, GameLog.Replay(Game.Seats, visible));
    }

    // ---------- 掷骰等待 ----------

    private async Task<bool> Gate(Seat seat, GateInfo info, CancellationToken ct)
    {
        if (seat.Control == Control.Remote) return Room is { } room ? await room.Ask(info, ct) : info.Kind == GateKind.Roll;
        if (!_s.Prefs.ManualRoll) return info.Kind == GateKind.Roll;
        var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        _gates.Add((info, tcs));
        Bump();
        try
        {
            return await tcs.Task.WaitAsync(ct);
        }
        finally
        {
            _gates.RemoveAll(g => g.Info.Id == info.Id);
            Bump();
        }
    }
    Task IGates.ConfirmRoll(Seat seat, string what, CancellationToken ct) => Gate(seat, new(Guid.NewGuid().ToString(), seat.Id, GateKind.Roll, what), ct);
    Task<bool> IGates.OfferLuck(Seat seat, CheckResult r, int cost, CancellationToken ct) =>
        Gate(seat, new(Guid.NewGuid().ToString(), seat.Id, GateKind.Luck, $"掷出 {r.Roll.Value}，差 {cost} 点", cost), ct);
    public override void Answer(string gateId, bool ok) => _gates.Find(g => g.Info.Id == gateId).Done?.TrySetResult(ok);

    // ---------- 操作 ----------

    private bool AiKp => Session.State.Seats.Find(s => s.Id == Seat.KpId)?.Control == Control.Ai;
    /// <summary>只有一名真人玩家时，发言后自动推进；多人则由大家说完再点“KP 继续”。</summary>
    private bool AutoRun => AiKp && !Busy && !Session.State.Paused && Actions.Investigators(Session.State).Count(s => s.Control != Control.Ai) == 1;

    /// <summary>占用整桌直到完成，期间其他人不能推进。</summary>
    /// <param name="aside">不推进剧情，暂停时也可以用</param>
    private async Task Work(Func<Task> run, bool aside = false)
    {
        if (Busy) throw new CocException("上一轮还在进行中");
        if (Session.State.Paused && !aside) throw new CocException("现在是暂停状态，点“继续”后再往下玩");
        ClearReady();
        _working = true;
        _lastError = null;
        _retry = null;
        _lastModel = null;
        Room?.BusyChanged(true);
        Bump();
        try
        {
            foreach (var role in Enum.GetValues<Role>())
            {
                var p = _s.ProfileFor(role, Game);
                _limits[role] = new(p.ContextTokens, Math.Min(p.MaxTokens, p.ContextTokens / 3));
            }
            await run();
        }
        catch (Exception e) when (e is not (LlmException { Kind: LlmErrorKind.Aborted } or OperationCanceledException))
        {
            _lastError = new(e.Message, _lastModel);
            _retry = () => Work(run, aside);
            throw;
        }
        finally
        {
            FlushUsage();
            _progress = null;
            _working = false;
            Room?.BusyChanged(false);
            Bump();
        }
    }

    /// <summary>当前战斗行动者若为可行动的 AI 队友，返回该座位；否则返回 null。</summary>
    public Seat? CurrentCombatAiMate(GameState s)
    {
        if (s.Combat is not { } c || c.Order.Count == 0) return null;
        var cur = c.Order[Math.Clamp(c.Turn, 0, c.Order.Count - 1)];
        if (cur.SeatId is not { } id) return null;
        return Mates.Find(m => m.Id == id);
    }

    /// <summary>AI KP 推进：非战斗时让未发言 AI 队友行动再由 KP 回应；战斗中严格按行动顺序。</summary>
    private Task Run(bool ooc = false) => Work(async () =>
    {
        if (ooc || Session.State.Combat is null)
        {
            var events = Session.State.Events;
            var lastKp = events.LastOrDefault(e => e is MessageEvent { By: Seat.KpId })?.Seq ?? 0;
            var spoke = events.Where(e => e.Seq > lastKp && e is MessageEvent).Select(e => e.By).ToHashSet();
            if (!ooc && lastKp > 0 && spoke.Count > 0 && _s.Prefs.AutoMates)
                foreach (var m in Mates.Where(m => !spoke.Contains(m.Id))) await Session.PlayerTurn(m.Id);
            if (await Session.KpTurn(ooc ? "请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" : null)) Notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”");
            return;
        }
        // 战斗中：只让当前行动者（若是 AI 队友）行动
        var acted = new HashSet<string>();
        var events0 = Session.State.Events;
        var lastKp0 = events0.LastOrDefault(e => e is MessageEvent { By: Seat.KpId })?.Seq ?? 0;
        var spoke0 = events0.Where(e => e.Seq > lastKp0 && e is MessageEvent).Select(e => e.By).ToHashSet();
        if (_s.Prefs.AutoMates && CurrentCombatAiMate(Session.State) is { } first && !spoke0.Contains(first.Id))
        {
            acted.Add(first.Id);
            await Session.PlayerTurn(first.Id);
        }
        if (await Session.KpTurn()) Notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”");
        // KP 推进后若已轮到下一名 AI 队友且尚未行动，则按顺序继续（设上限防模型忘调 combat next）
        var limit = Mates.Count;
        for (var i = 0; i < limit && _s.Prefs.AutoMates; i++)
        {
            if (CurrentCombatAiMate(Session.State) is not { } next || !acted.Add(next.Id)) break;
            await Session.PlayerTurn(next.Id);
            if (await Session.KpTurn()) Notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”");
        }
    });

    /// <summary>目前能行动的 AI 调查员</summary>
    public List<Seat> Mates => [.. Actions.Investigators(Session.State).Where(x => x.Control == Control.Ai && Session.State.Status[x.Id] is { Life: LifeState.Ok, Sanity: not Sanity.Permanent })];

    public override async Task Say(string seatId, Channel channel, string text, bool secret)
    {
        _lastError = null;
        _retry = null;
        await Session.Say(seatId, channel, text, secret);
        if (AutoRun) await Run(channel == Channel.Ooc);
    }
    public override Task Advance() => AiKp ? Run() : Work(async () =>
    {
        if (Session.State.Combat is { } c)
        {
            var cur = c.Order[Math.Clamp(c.Turn, 0, c.Order.Count - 1)];
            var mate = CurrentCombatAiMate(Session.State) ?? throw new CocException($"当前战斗轮到 {cur.Name}，不是 AI 队友的回合");
            await Session.PlayerTurn(mate.Id);
            return;
        }
        foreach (var m in Mates) await Session.PlayerTurn(m.Id);
    });
    public Task MateTurn(string seatId) => Work(() => Session.PlayerTurn(seatId));
    public Task Ask(string question) => Work(() => Session.Ask(question), true);
    public void Stop() => Session.Stop();

    /// <summary>当前末尾有连续的 KP 叙述，可以“换个说法”而不重掷骰子。</summary>
    public bool CanRewrite => !Busy && AiKp && Session.State.Events.LastOrDefault(e => !Desk.Aside(e)) is MessageEvent { By: Seat.KpId, Channel: not Channel.Ooc };

    /// <summary>玩家最后一次发言。整理物品不算发言，否则“整轮重来”会找不到要重来的内容。</summary>
    private static int LastSpoken(IReadOnlyList<GameEvent> events) => events.LastOrDefault(e => e is MessageEvent && e.By != Seat.KpId)?.Seq ?? 0;

    /// <summary>KP 最近一轮是否包含骰子、检定、理智、状态、线索、场景或战斗变动。</summary>
    public bool TurnHasMechanics
    {
        get
        {
            var events = Session.State.Events;
            var last = LastSpoken(events);
            return events.Any(e => e.Seq > last && e is RollEvent or CheckEvent or TestEvent or SanEvent or StatusEvent or StashEvent or MapEvent or ClockEvent or DrawEvent or ClueEvent or SceneEvent or CombatEvent);
        }
    }

    /// <summary>只重写末尾的 KP 叙述，保留这一轮已经掷出的骰子和状态变化。</summary>
    public async Task Rewrite()
    {
        if (Busy) throw new CocException("上一轮还在进行中");
        var events = Session.State.Events;
        // 贴便签、投票这类事不打断叙述
        var tail = events.Reverse().Where(e => !Desk.Aside(e)).TakeWhile(e => e is MessageEvent { By: Seat.KpId, Channel: not Channel.Ooc }).ToList();
        if (tail.Count == 0) throw new CocException("当前没有可以重写的叙述");
        await Session.RetractFrom(tail[^1].Seq);
        await Work(async () =>
        {
            if (await Session.KpTurn("请根据以上已经发生的结果，换一种写法重新叙述这一段。不要重复之前已经写过的段落，也不要要求新的检定、掷骰或改动数值。", allowTools: false))
                Notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”");
        });
    }

    /// <summary>丢弃 KP 最近一轮，重新生成。</summary>
    public async Task Regenerate()
    {
        if (Busy) throw new CocException("上一轮还在进行中");
        var events = Session.State.Events;
        var last = LastSpoken(events);
        if (events.FirstOrDefault(e => e.Seq > last && e is not SeatEvent && !Desk.Aside(e)) is { } first) await Session.RetractFrom(first.Seq);
        await Work(async () =>
        {
            if (await Session.KpTurn()) Notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”");
        });
    }
    public override Task Check(string seatId, string skill, CheckExtra? extra = null)
    {
        if (System == RuleSystem.Coc7) return Session.Act("request_check", new JsonObject { ["investigator"] = seatId, ["skill"] = skill, ["reason"] = "主动检定" });
        var args = new JsonObject { ["character"] = seatId, ["name"] = skill, ["reason"] = "主动检定" };
        if (extra is { Advantage: not 0 }) args["advantage"] = extra.Advantage;
        if (extra is { Luck: > 0 }) args["luck"] = extra.Luck;
        if (extra is { Dice.Length: > 0 }) (args["dice"], args["compare"]) = (extra.Dice, extra.Low ? "at_most" : "at_least");
        return Session.Act("request_check", args);
    }
    public override Task Roll(string expr) => Session.Act("roll_dice", new JsonObject { ["expr"] = expr, ["label"] = "自由掷骰" });
    public override async Task Push(string checkId, string how)
    {
        await Session.Push(checkId, how);
        if (AutoRun) await Run();
    }

    public override Task Item(string seatId, ItemMsg m) => Session.Act("move_item", m.ToArgs(seatId), seatId);
    public override Task StepToken(string seatId, string to) => Session.Act("step_token", new() { ["character"] = seatId, ["to"] = to }, seatId);
    public override void Point(string at) => Point(IsKp ? "KP" : Session.State.Seats.Find(s => Mine.Contains(s.Id))?.DisplayName ?? Title, at);
    private void Point(string name, string at)
    {
        ShowPoint(name, at);
        Room?.Point(name, at);
    }

    // ---------- 桌面工具 ----------

    public override Task Wall(string seatId, WallMsg m) => Session.Act("wall", m.ToArgs(seatId), seatId);

    public override async Task Safety(SafetyKind kind)
    {
        if (kind == SafetyKind.Resume)
        {
            await Session.Safety(kind);
            return;
        }
        while (Busy)
        {
            // 可能正好在两段生成之间，所以一直请求到真的停下
            Stop();
            await Task.Delay(30);
        }
        await Session.Safety(kind);
        // AI 主持时直接换方向，不用再有人开口
        if (kind == SafetyKind.Pause || !AiKp || Busy || Session.State.Paused) return;
        await Work(async () =>
        {
            if (await Session.KpTurn(kind == SafetyKind.Skip ? "有人按了“跳过”。不要描述被跳过的内容，直接从之后的场景接着讲。" : "有人按了“淡化”。用一两句话把当前内容带过，然后接着往下讲。"))
                Notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”");
        });
    }

    public void StartTimer(string title, int seconds)
    {
        var t = title.Trim() is { Length: > 0 } x ? x[..Math.Min(40, x.Length)] : "倒计时";
        if (seconds is < 1 or > 24 * 3600) throw new CocException("倒计时应在 1 秒到 24 小时之间");
        SetTimer(t, seconds);
        Room?.DeskChanged(new TimerMsg(t, seconds));
    }

    public void StopTimer()
    {
        SetTimer("", 0);
        Room?.DeskChanged(new TimerMsg("", 0));
    }

    /// <summary>能投票的人：真人玩家。AI 队友和旁观者不投。</summary>
    private List<string> Voters => [.. ReadyTargets];

    public override BallotsMsg? Ballots => Session.State.Vote is { } v ? new(v.VoteId, Votes(v).Count, Voters.Count) : null;

    /// <summary>重开软件后内存里没有选票，需要大家重新投。</summary>
    private Dictionary<string, int> Votes(VoteEvent v)
    {
        if (_ballotVote != v.VoteId) _ballots.Clear();
        _ballotVote = v.VoteId;
        return _ballots;
    }

    public async Task StartVote(string title, IReadOnlyList<string> options)
    {
        var (t, list) = (title.Trim(), options.Select(o => o.Trim()).Where(o => o.Length > 0).Distinct().ToList());
        if (t.Length is 0 or > 80) throw new CocException("请写明要投票决定什么（1–80 字）");
        if (list.Count is < 2 or > 8 || list.Any(o => o.Length > 40)) throw new CocException("需要 2–8 个不同的选项，每个最多 40 字");
        if (Session.State.Vote is not null) throw new CocException("上一次投票还没有结束");
        if (Voters.Count == 0) throw new CocException("没有可以投票的真人玩家");
        await Session.Vote(new(Guid.NewGuid().ToString(), t, list));
        BallotsChanged();
    }

    public override Task Cast(string seatId, string voteId, int option)
    {
        if (Session.State.Vote is not { } v || v.VoteId != voteId) throw new CocException("这次投票已经结束");
        if (!Voters.Contains(seatId)) throw new CocException("只有真人玩家可以投票");
        if (option < 0 || option >= v.Options.Count) throw new CocException("没有这个选项");
        var all = Votes(v);
        all[seatId] = option;
        if (Mine.Contains(seatId)) Own[(voteId, seatId)] = option;
        BallotsChanged();
        // 人到齐就公布，不用再点一次
        return Voters.All(all.ContainsKey) ? EndVote() : Task.CompletedTask;
    }

    /// <param name="cancel">作废，不公布票数</param>
    public async Task EndVote(bool cancel = false)
    {
        if (Session.State.Vote is not { } v) return;
        var all = Votes(v);
        // 中途离场的人不计票
        var counts = v.Options.Select((_, i) => all.Count(x => x.Value == i && Voters.Contains(x.Key))).ToList();
        await Session.Vote(v with { Counts = cancel ? null : counts, Cancelled = cancel });
        all.Clear();
    }

    private void BallotsChanged()
    {
        if (Ballots is { } b) Room?.DeskChanged(b);
        Bump();
    }

    // ---------- 房间 ----------

    public void OpenRoom(int port, int discoveryPort = Discovery.DefaultPort, IEnumerable<string>? beaconTargets = null)
    {
        if (_server is not null) return;
        var key = $"room:{Game.Id}";
        var save = _s.Store.Setting<RoomSave>(key) ?? new RoomSave { Code = RandomNumberGenerator.GetInt32(1_000_000).ToString("D6") };
        _server = new(port, (id, address) => Room?.Connect(id, address), (id, data) => _ = Room?.Message(id, data), id => Room?.Disconnect(id));
        _s.Store.SetSetting(key, save);
        RoomSave = save;
        Room = new(new()
        {
            Save = save, SaveChanged = () => _s.Store.SetSetting(key, save),
            Send = (id, data) => _server?.Send(id, data), Kick = id => _server?.Kick(id),
            System = Game.System, Check = () => DefaultCheck, Title = () => Game.Title, BaseSeats = () => Game.Seats, Seats = () => Session.State.Seats, Log = () => Session.Log, Busy = () => Busy,
            Ready = () => ReadySeats,
            Desk = () => [.. Timer is { Left: > 0 } t ? [new TimerMsg(t.Title, t.Left)] : Array.Empty<HostMsg>(), .. Ballots is { } b ? [b] : Array.Empty<HostMsg>()],
            OnReady = SetReady,
            Approve = (id, name, address) =>
            {
                var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
                Joins.Add(new(id, name, address, ok =>
                {
                    if (!tcs.TrySetResult(ok)) return;
                    Joins.RemoveAll(j => j.ClientId == id);
                    Bump();
                }));
                Bump();
                return tcs.Task;
            },
            Assign = async (seatId, name, character) =>
            {
                var seats = Session.State.Seats;
                if (character is not null && character.System != Game.System) throw new CocException($"这一局用的是{RpgSystem.Label(Game.System)}，请换一张对应的角色卡");
                if (character is not null && seats.Any(s => s.Id != seatId && s.Character?.Name == character.Name)) throw new CocException($"已经有名叫“{character.Name}”的角色了，请换一张卡或改名");
                var seat = seats.First(s => s.Id == seatId);
                await Session.SetSeat(seat with { Name = name, Character = character ?? seat.Character });
            },
            Act = GuestAct,
            Changed = () =>
            {
                foreach (var j in Joins.Where(j => Room?.IsConnected(j.ClientId) != true).ToList()) j.Reply(false);
                PruneReady();
                Bump();
            },
        });
        _beacon = new(() => _server is null ? null : new(Game.Title, Game.System, _server.Port, Room?.SeatedCount ?? 0, Room?.OpenSeats().Count ?? 0), discoveryPort, extraTargets: beaconTargets);
        Bump();
    }

    private Task GuestAct(string seatId, GuestMsg msg)
    {
        switch (msg)
        {
            case SayMsg m: return Say(seatId, m.Channel, m.Text, m.Secret);
            case CheckMsg m: return Check(seatId, m.Skill, m.Extra);
            case RollMsg m: return Roll(m.Expr);
            case ItemMsg { Detail: { } d } m:
                var cur = Session.State.Status[seatId].Held.Find(x => x.Id == m.Item) ?? throw new CocException("这件物品已经不在背包里了");
                return Item(seatId, m with { Detail = d with { Name = cur.Name, Count = cur.Count } });
            case ItemMsg m: return Item(seatId, m);
            case TokenMsg m: return StepToken(seatId, m.To);
            case PointMsg m:
                Point(Session.State.Seats.Find(s => s.Id == seatId)?.DisplayName ?? "", m.At);
                return Task.CompletedTask;
            case WallMsg m: return Wall(seatId, m);
            // 座位编号到此为止，不再往下传
            case SafetyMsg m: return Safety(m.Kind);
            case BallotMsg m: return Cast(seatId, m.VoteId, m.Option);
            case AdvanceMsg: return AiKp ? Advance() : throw new CocException("由 KP 决定何时推进");
            case PushMsg m:
                return Session.State.Events.OfType<CheckEvent>().Any(e => e.CheckId == m.CheckId && e.SeatId == seatId && !e.Vis.IsKp)
                    ? Push(m.CheckId, m.How) : throw new CocException("只能对自己的检定孤注一掷");
            default: return Task.CompletedTask;
        }
    }

    /// <summary>生成新的座位编号，不复用曾经离场过的编号。</summary>
    private string NextSeatId()
    {
        var ids = Game.Seats.Select(s => s.Id).Concat(Session.Log.OfType<SeatEvent>().Select(e => e.Seat.Id));
        var max = ids.Select(id => id.StartsWith('p') && int.TryParse(id.AsSpan(1), out var i) ? i : 0).DefaultIfEmpty(0).Max();
        return $"p{max + 1}";
    }

    /// <summary>在 AI 主持与真人主持之间切换。</summary>
    public Task SetKpControl(Control control)
    {
        if (control == Control.Remote) throw new CocException("KP 座位不能设为局域网玩家");
        var kp = Session.State.Seats.Find(s => s.Id == Seat.KpId) ?? new Seat { Id = Seat.KpId, Name = "KP" };
        return Session.SetSeat(kp with { Control = control });
    }

    /// <summary>添加一名角色或局域网空位。</summary>
    public Task AddSeat(Control control, string name, Character? character)
    {
        var seats = Session.State.Seats;
        if (seats.Count(s => s.Id != Seat.KpId) >= 8) throw new CocException("最多只能有 8 个角色座位");
        if (control != Control.Remote && character is null) throw new CocException("请先选择角色卡");
        if (character is not null && character.System != Game.System) throw new CocException($"这一局用的是{RpgSystem.Label(Game.System)}，请换一张对应的角色卡");
        if (character is not null && seats.Any(s => s.Character?.Name == character.Name)) throw new CocException($"已经有名叫“{character.Name}”的角色了，请换一张卡或改名");
        var id = NextSeatId();
        var label = name.Trim() is { Length: > 0 } n ? n : control switch { Control.Ai => "AI", Control.Remote => $"空位 {id[1..]}", _ => "玩家" };
        return Session.SetSeat(new() { Id = id, Name = label, Control = control, Character = character });
    }

    /// <summary>调整座位的控制方式、称呼或角色卡。</summary>
    public Task UpdateSeat(string seatId, Control control, string name, Character? character)
    {
        if (seatId == Seat.KpId) throw new CocException("请用 KP 切换功能修改主持方式");
        var seats = Session.State.Seats;
        var old = seats.Find(s => s.Id == seatId) ?? throw new CocException("找不到这个座位");
        if (control != Control.Remote && character is null) throw new CocException("请先选择角色卡");
        if (character is not null && character.System != Game.System) throw new CocException($"这一局用的是{RpgSystem.Label(Game.System)}，请换一张对应的角色卡");
        if (character is not null && seats.Any(s => s.Id != seatId && s.Character?.Name == character.Name)) throw new CocException($"已经有名叫“{character.Name}”的角色了，请换一张卡或改名");
        if (old.Control == Control.Remote && control != Control.Remote) Room?.Release(seatId);
        var label = name.Trim() is { Length: > 0 } n ? n : control == Control.Ai ? "AI" : old.Name;
        return Session.SetSeat(old with { Control = control, Name = label, Character = character });
    }

    /// <summary>让一个座位离场。</summary>
    public Task RemoveSeat(string seatId)
    {
        if (seatId == Seat.KpId) throw new CocException("不能移除 KP 座位");
        var old = Session.State.Seats.Find(s => s.Id == seatId) ?? throw new CocException("找不到这个座位");
        Room?.Release(seatId);
        return Session.SetSeat(old, removed: true);
    }

    /// <summary>添加一个留给局域网玩家的空位。</summary>
    public Task AddRemoteSeat() => AddSeat(Control.Remote, "", null);

    public async Task CloseRoom()
    {
        var beacon = _beacon;
        _beacon = null;
        beacon?.Dispose();
        var server = _server;
        (_server, Room, RoomSave) = (null, null, null);
        PruneReady();
        foreach (var j in Joins.ToList()) j.Reply(false);
        if (server is not null) await server.DisposeAsync();
        Bump();
    }

    public override void Dispose()
    {
        Stop();
        StopPondering();
        _beacon?.Dispose();
        _beacon = null;
        if (_server is not null) _ = CloseRoom();
    }
}

public sealed class GuestTable : Table
{
    private const string UnsentKey = "unsent:guest";
    private readonly Store _store;
    private readonly string _room;

    public RoomGuest Guest { get; }

    public GuestTable(Services s, JoinInfo info)
    {
        (_store, _room) = (s.Store, $"{info.Host}:{info.Port}/{info.Code}");
        Guest = new(info);
        Guest.Changed += () =>
        {
            Draft = Guest.Draft;
            Bump();
        };
        Guest.Failed += Notify;
        Guest.Pointed += ShowPoint;
        Guest.Timer += SetTimer;
        Guest.TokenReceived += token => s.Store.SetSetting("lastRoom", info with { Token = token });
    }

    public override string Title => Guest.Title;
    public override RuleSystem System => Guest.System;
    public override CheckExtra? DefaultCheck => Guest.DefaultCheck;
    public override bool IsSpectator => Guest.SeatId == Seat.SpectatorId;
    public override IReadOnlyList<string> Mine => IsSpectator ? [] : [Guest.SeatId];
    public override IReadOnlyList<string> ReadySeats => Guest.Ready;
    public override IReadOnlyList<string> ReadyTargets => [.. View.State.Seats.Where(s => s.Id != Seat.KpId && s.Character is not null && s.Control != Control.Ai).Select(s => s.Id)];
    public override Task SetReady(string seatId, bool ready)
    {
        Guest.SetReady(ready);
        return Task.CompletedTask;
    }
    public override bool Busy => Guest.Busy;
    public override bool Offline => Guest.Status == GuestStatus.Offline;
    public override IReadOnlyList<GateInfo> Gates => Guest.Gates;
    /// <summary>只留最近一个房间的</summary>
    public override Unsent? Unsent
    {
        get => _store.Setting<Unsent>(UnsentKey) is { } x && x.Room == _room ? x : null;
        set
        {
            if (value is null) _store.RemoveSetting(UnsentKey);
            else _store.SetSetting(UnsentKey, value with { Room = _room });
        }
    }
    public override string Notes
    {
        get => _store.Setting<string>($"notes:guest:{_room}") ?? "";
        set
        {
            if (string.IsNullOrEmpty(value)) _store.RemoveSetting($"notes:guest:{_room}");
            else _store.SetSetting($"notes:guest:{_room}", value);
        }
    }
    public override WorldNotes WorldNotes
    {
        get => _store.Setting<WorldNotes>($"world:guest:{_room}") ?? new();
        set
        {
            if (value.Npcs.Count == 0 && value.Places.Count == 0) _store.RemoveSetting($"world:guest:{_room}");
            else _store.SetSetting($"world:guest:{_room}", value);
            Bump();
        }
    }
    public override IReadOnlyList<string> PinnedSkills(string characterId) =>
        _store.Setting<List<string>>($"pins:{characterId}") ?? [];
    public override void TogglePin(string characterId, string skill)
    {
        var list = new List<string>(PinnedSkills(characterId));
        if (!list.Remove(skill))
        {
            if (list.Count >= 8) list.RemoveAt(0);
            list.Add(skill);
        }
        if (list.Count == 0) _store.RemoveSetting($"pins:{characterId}");
        else _store.SetSetting($"pins:{characterId}", list);
        Bump();
    }
    protected override View MakeView()
    {
        var log = Guest.Log.ToArray();
        return new(log, GameLog.Replay(Guest.Seats, log));
    }

    private Task Act(GuestMsg m)
    {
        Guest.Act(m);
        return Task.CompletedTask;
    }
    public override Task Say(string seatId, Channel channel, string text, bool secret) => Act(new SayMsg(channel, text, secret));
    public override Task Check(string seatId, string skill, CheckExtra? extra = null) => Act(new CheckMsg(skill, extra));
    public override Task Roll(string expr) => Act(new RollMsg(expr));
    public override Task Push(string checkId, string how) => Act(new PushMsg(checkId, how));
    public override Task Advance() => Act(new AdvanceMsg());
    public override Task Item(string seatId, ItemMsg m) => Act(m);
    public override Task StepToken(string seatId, string to) => Act(new TokenMsg(to));
    public override void Point(string at) => Guest.Act(new PointMsg(at));
    public override Task Wall(string seatId, WallMsg m) => Act(m);
    public override Task Safety(SafetyKind kind) => Act(new SafetyMsg(kind));
    public override Task Cast(string seatId, string voteId, int option)
    {
        Own[(voteId, seatId)] = option;
        return Act(new BallotMsg(voteId, option));
    }
    public override BallotsMsg? Ballots => View.State.Vote is { } v && Guest.Ballots is { } b && b.VoteId == v.VoteId ? b : null;
    public override void Answer(string gateId, bool ok) => Guest.Answer(gateId, ok);
    public override void Dispose() => Guest.Dispose();
}
