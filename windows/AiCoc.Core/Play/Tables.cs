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
    /// <summary>朗读主持人和 AI 角色的话</summary>
    public bool Read { get; init; }
    /// <summary>语速，-5 到 5</summary>
    public int ReadRate { get; init; }
    /// <summary>朗读和环境声的音量，0 到 100</summary>
    public int ReadVolume { get; init; } = 80;
    public int SoundVolume { get; init; } = 40;
    /// <summary>系统语音的名字；空表示自动选中文语音。各平台写法不同，找不到时自动选</summary>
    public string ReadVoice { get; init; } = "";
    /// <summary>减弱动效：掷骰直接显示结果</summary>
    public bool Calm { get; init; }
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
    /// <summary>只说给这些座位听</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<string>? Whisper { get; init; }
    /// <summary>加入别人的房间时，是哪一个房间</summary>
    public string? Room { get; init; }
}

public sealed record TurnError(string Message, string? Model = null);
public sealed record RecapCache(int LastSeq, string Text, long CreatedAt);

/// <summary>跑团界面只认这个类型，不区分自己是房主还是加入者。</summary>
public abstract class Table : IDisposable
{
    private View? _view;
    private View? _publicView;
    private bool _publicDirty = true;
    private int _publicBaseCount = -1, _publicLastSeq = -1;
    private List<GameEvent> _publicLog = [];
    private List<GameEvent> _publicLive = [];
    private readonly MapFogTracker _publicFog = new();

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
    /// <summary>各座位的表态：说完了、让过、还要补充</summary>
    public virtual IReadOnlyDictionary<string, Stance> Stances => new Dictionary<string, Stance>();
    /// <summary>不用再等的座位：说完了或让过</summary>
    public IReadOnlyList<string> ReadySeats => [.. Stances.Where(x => x.Value != Stance.More).Select(x => x.Key)];
    public virtual IReadOnlyList<string> ReadyTargets => [];
    /// <param name="stance">空表示收回</param>
    public virtual Task SetStance(string seatId, Stance? stance) => Task.CompletedTask;
    public Task SetReady(string seatId, bool ready) => SetStance(seatId, ready ? Stance.Done : null);
    /// <summary>谁喊了“等等”；没有时为空</summary>
    public virtual string? Holder => null;
    /// <summary>喊“等等”，或者收回后继续。</summary>
    public virtual Task Hold(string seatId, bool on) => Task.CompletedTask;
    /// <summary>请主持人问问某人。不显示是谁提的。</summary>
    public virtual Task Invite(string seatId) => Task.CompletedTask;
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

    protected void Bump() => Bump(true);
    protected void Bump(bool logChanged)
    {
        if (logChanged)
        {
            _view = null;
            _publicDirty = true;
        }
        Changed?.Invoke();
    }
    protected void Notify(string text) => Notice?.Invoke(text);

    /// <summary>增量或缓存构建公开视角，避免 UI 每帧重放。</summary>
    protected View BuildPublicView(IReadOnlyList<Seat> baseSeats, IReadOnlyList<GameEvent> rawLog, bool isGuest)
    {
        var top = rawLog.Count > 0 ? rawLog[^1].Seq : 0;
        if (!_publicDirty && _publicView is not null && _publicBaseCount == rawLog.Count && _publicLastSeq == top) return _publicView;

        var canInc = _publicView is not null && rawLog.Count >= _publicBaseCount && _publicBaseCount >= 0 && top >= _publicLastSeq;
        if (canInc)
        {
            if (rawLog.Count == _publicBaseCount && top == _publicLastSeq)
            {
                _publicDirty = false;
                return _publicView!;
            }
            var addedRaw = new List<GameEvent>(rawLog.Count - _publicBaseCount);
            for (var i = _publicBaseCount; i < rawLog.Count; i++)
            {
                if (rawLog[i] is RetractEvent) { canInc = false; break; }
                addedRaw.Add(rawLog[i]);
            }
            if (canInc)
            {
                List<GameEvent> addedPub;
                if (isGuest)
                {
                    addedPub = [];
                    foreach (var e in addedRaw)
                        if (e.Vis.IsPublic) addedPub.Add(e);
                }
                else addedPub = GameLog.ForDevice(rawLog, Seat.SpectatorId, _publicLastSeq, _publicFog);
                if (addedPub.Count > 0)
                {
                    _publicLog.AddRange(addedPub);
                    _publicLive.AddRange(addedPub);
                    var pubTop = _publicLog.Count > 0 ? _publicLog[^1].Seq : 0;
                    var firstId = _publicLog.Count > 0 ? _publicLog[0].Id : null;
                    var nextState = GameLog.Advance(_publicView!.State, new ListSlice<GameEvent>(_publicLive, _publicLive.Count), addedPub, pubTop, firstId);
                    if (nextState is not null)
                    {
                        _publicBaseCount = rawLog.Count;
                        _publicLastSeq = top;
                        _publicDirty = false;
                        return _publicView = new(new ListSlice<GameEvent>(_publicLog, _publicLog.Count), nextState);
                    }
                }
                else
                {
                    _publicBaseCount = rawLog.Count;
                    _publicLastSeq = top;
                    _publicDirty = false;
                    return _publicView!;
                }
            }
        }

        List<GameEvent> full;
        if (isGuest)
        {
            full = [];
            foreach (var e in rawLog)
                if (e.Vis.IsPublic || e is RetractEvent) full.Add(e);
        }
        else
        {
            full = GameLog.ForDevice(rawLog, Seat.SpectatorId, 0, _publicFog);
        }
        _publicLog = [.. full];
        _publicLive = GameLog.Live(full);
        var pubSeats = baseSeats.Select(s => s.PublicFor(Seat.SpectatorId)).ToList();
        var state = GameLog.Replay(pubSeats, full);
        _publicBaseCount = rawLog.Count;
        _publicLastSeq = top;
        _publicDirty = false;
        return _publicView = new(new ListSlice<GameEvent>(_publicLog, _publicLog.Count), state);
    }

    /// <param name="to">只说给这些座位听</param>
    public abstract Task Say(string seatId, Channel channel, string text, bool secret, IReadOnlyList<string>? to = null);
    /// <summary>把只有自己这边知道的一条内容告诉大家。</summary>
    public abstract Task Share(string seatId, string eventId);
    /// <summary>核对共同回忆，含义同 remember 动作</summary>
    public abstract Task Memory(string seatId, MemoryMsg m);
    /// <summary>在据点存取自己的物品。</summary>
    public abstract Task BaseItem(string seatId, BaseMsg m);
    /// <summary>休整时找一名 AI 同伴聊天，不推进剧情。</summary>
    public abstract Task Talk(string seatId, string mateId, string text);
    /// <summary>谁都可以看的内容，给摊在桌上的公共屏幕用。</summary>
    public abstract View PublicView();
    /// <summary>几个人共用这台设备，私密内容要由本人点开。</summary>
    public bool Shared => !IsKp && Mine.Count > 1;
    public abstract Task Check(string seatId, string skill, CheckExtra? extra = null);
    /// <param name="seatId">谁掷的；空表示由本机第一个座位掷</param>
    public abstract Task Roll(string expr, string? seatId = null);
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
    // ---------- 行动灵感 ----------

    /// <summary>本机可以请求行动灵感</summary>
    public abstract bool CanPonder { get; }
    /// <summary>正在为本机的座位想，不占用整桌</summary>
    public abstract bool Pondering { get; }
    /// <summary>该座位当前可用的行动灵感。局面有新变化后自动作废。</summary>
    public abstract IReadOnlyList<string> IdeasFor(string seatId);
    public abstract Task Ponder(string seatId);
    public abstract void StopPondering();
    public abstract void ClearIdeas();

    /// <summary>回答主持人的裁定。</summary>
    /// <param name="helper">想请谁帮忙，座位编号</param>
    public abstract Task AnswerRuling(string seatId, string rulingId, RulingChoice choice, string? helper = null);

    /// <summary>现实时间的倒计时；没有时为空</summary>
    public Countdown? Timer { get; private set; }
    protected void SetTimer(string title, int seconds)
    {
        Timer = seconds > 0 ? new(title, seconds, Environment.TickCount64 + seconds * 1000L) : null;
        Bump(false);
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
    private readonly Dictionary<string, Stance> _ready = [];
    private readonly HashSet<string> _invited = [];
    private string? _holder;
    /// <summary>这一轮因“等等”而停下，还没接着讲</summary>
    private bool _cut;
    /// <summary>停稳后要做什么：接着讲，或回应刚插进来的话</summary>
    private Channel? _said;
    private bool _goOn;
    /// <summary>已经结算、还没来得及告诉主持人的事</summary>
    private string _carry = "";
    private bool _working;
    private readonly Dictionary<string, int> _ballots = [];
    private string _ballotVote = "";
    private TurnProgress? _progress;
    private TurnError? _lastError;
    private Func<Task>? _retry;
    private string? _lastModel;
    private readonly Dictionary<string, CancellationTokenSource> _ponders = [];
    private readonly Dictionary<string, (int LastSeq, List<string> Items)> _ideas = [];
    /// <summary>每名加入者这次开桌已经请求了几次</summary>
    private readonly Dictionary<string, int> _asked = [];
    private readonly List<(string Role, LlmProfile Profile, TokenUsage Tokens)> _pendingUsage = [];
    private readonly MapFogTracker _viewFog = new();
    private View? _playerViewCache;
    private List<GameEvent> _playerVisRaw = [];
    private List<GameEvent> _playerVisLive = [];
    private int _playerBaseCount = -1, _playerLastSeq = -1;
    private string _playerMineKey = "";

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
        Bump(false);
    }

    public void DismissError()
    {
        _lastError = null;
        _retry = null;
        Bump(false);
    }

    public Task Retry() => _retry is { } fn ? fn() : Task.CompletedTask;

    public HostTable(Services s, string gameId)
    {
        _s = s;
        Game = s.Store.Game(gameId) ?? throw new CocException("找不到这个存档");
        Library = BuildLibrary(Game);
        // 新开的局等有了第一条记录再写，免得各设备认这一局的编号不同
        if (Game.CampaignId is { } from && s.Store.Log(gameId) is { Count: > 0 } before)
        {
            var state = GameLog.Replay(Game.Seats, before);
            if (Game.Story is { } story) state.Story = story;
            var camp = s.Store.Campaign(from);
            List<GameEvent> missing = [.. Memories.Recall(state, camp), .. Ledger.Recall(state, camp)];
            missing = [.. missing.Select(e => Party.Scoped(state, e, Seat.KpId))];
            if (missing.Count > 0) s.Store.Append(gameId, missing, Seat.KpId);
        }
        Session? created = null;
        created = new(new()
        {
            System = Game.System, Seats = Game.Seats, Log = s.Store.Log(gameId), Library = Library, House = Game.House, Safety = Game.Limits, Pace = Game.Pace, Story = Game.Story,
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
        Bump(false);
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
            Pace = updated.Pace == new Pace() ? null : updated.Pace,
            GuestIdeas = updated.GuestIdeas is { } n && n != Game.DefaultGuestIdeas ? Math.Clamp(n, 0, 999) : null,
        };
        static string? Limit(string? s) => s?.Trim() is { Length: > 0 } t ? t[..Math.Min(1000, t.Length)] : null;
        _s.Store.Save(next);
        Game = next;
        Library = BuildLibrary(next);
        Session.UpdateConfig(Library, next.House, next.CampaignId is { } cid ? _s.Store.Campaign(cid) : null, next.Limits, next.Pace);
        foreach (var seat in Session.State.Seats.Where(s => s.Control == Control.Remote)) SendIdeas(seat.Id);
        _lastError = null;
        Bump(false);
    }

    private void SetDraft(Draft? d)
    {
        // 排队期间这一轮可能已经结束
        if (d is not null && !Session.Busy) return;
        // 分头行动或私下说话时，本机看不到的不显示；共用屏幕时只要有一人不该看就不显示
        var mine = Mine;
        Draft = d?.To is { } to && !IsKp && (mine.Count == 0 || !mine.All(to.Contains)) ? null : d;
        Room?.DraftChanged(d);
        Bump(false);
    }

    public override string Title => Game.Title;
    public override RuleSystem System => Game.System;
    public override CheckExtra? DefaultCheck => System == RuleSystem.Custom && Library.Check is { } c ? new(Dice: c.Dice, Low: c.Low) : null;
    public override bool Busy => _working || Session.Busy;
    public override IReadOnlyList<GateInfo> Gates => [.. _gates.Select(g => g.Info)];
    public override IReadOnlyList<string> Mine => [.. Session.State.Seats.Where(s => s.Control == Control.Local).Select(s => s.Id)];
    public override IReadOnlyDictionary<string, Stance> Stances => _ready;
    public override string? Holder => _holder;
    /// <summary>在座的真人玩家</summary>
    private List<string> Present => [.. Actions.Investigators(Session.State)
        .Where(s => s.Control != Control.Ai && (s.Control != Control.Remote || Room?.Online(s.Id) == true))
        .Select(s => s.Id)];
    /// <summary>这一轮要等的人；分头行动时只等镜头所在的那组</summary>
    public override IReadOnlyList<string> ReadyTargets => [.. Present.Where(InFocus)];
    private bool InFocus(string seatId) => Session.State.FocusGroup is not { } g || g.Seats.Contains(seatId);

    private void ClearReady()
    {
        if (_ready.Count == 0) return;
        _ready.Clear();
        Room?.ReadyChanged(_ready);
    }

    private void PruneReady()
    {
        var valid = ReadyTargets.ToHashSet();
        var gone = _ready.Keys.Where(id => !valid.Contains(id)).ToList();
        foreach (var id in gone) _ready.Remove(id);
        if (gone.Count > 0) Room?.ReadyChanged(_ready);
        if (_holder is { } h && !valid.Contains(h)) SetHolder(null);
    }

    public override Task SetStance(string seatId, Stance? stance)
    {
        if (seatId == Seat.SpectatorId || seatId == Seat.KpId) throw new CocException("不能为该座位切换准备状态");
        var changed = _ready.TryGetValue(seatId, out var old) ? old != stance : stance is not null;
        if (stance is { } x) _ready[seatId] = x;
        else _ready.Remove(seatId);
        if (changed)
        {
            Room?.ReadyChanged(_ready);
            Bump(false);
        }
        if (AiKp && !Busy && !Session.State.Paused && _holder is null)
        {
            var targets = ReadyTargets;
            if (targets.Count >= 2 && targets.All(ReadySeats.Contains)) return Run();
        }
        return Task.CompletedTask;
    }

    // ---------- 插话 ----------

    private void SetHolder(string? seatId)
    {
        if (_holder == seatId) return;
        _holder = seatId;
        Room?.DeskChanged(new HeldMsg(seatId));
        Bump(false);
    }

    private string NameOf(string seatId) => Session.State.Seats.Find(s => s.Id == seatId)?.DisplayName ?? "";

    /// <summary>AI 主持时在下一个还没结算的动作前停下；真人主持时只是举手示意。</summary>
    public override Task Hold(string seatId, bool on)
    {
        if (on)
        {
            if (!ReadyTargets.Contains(seatId)) throw new CocException("只有在座的真人玩家可以插话");
            if (_holder is { } other && other != seatId) throw new CocException($"{NameOf(other)}已经喊了“等等”，先听完再说");
            SetHolder(seatId);
            if (AiKp && _advancing) Session.Hold();
            return Task.CompletedTask;
        }
        // KP 可以替人收回，免得有人离开后卡住
        if (_holder is null || (_holder != seatId && seatId != Seat.KpId)) return Task.CompletedTask;
        SetHolder(null);
        if (_advancing) _goOn = true;
        else if (_cut && AiKp && !Busy && !Session.State.Paused) return Run(note: GoOn);
        return Task.CompletedTask;
    }

    public override Task Invite(string seatId)
    {
        if (!ReadyTargets.Contains(seatId)) throw new CocException("只能请主持人问在座的真人玩家");
        _invited.Add(seatId);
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
            Bump(false);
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
        // 共用屏幕时只回顾大家都知道的
        var viewer = IsKp ? Seat.KpId : Mine is [var one] ? one : Seat.SpectatorId;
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

    public override bool CanPonder => true;
    public override bool Pondering => _ponders.Keys.Any(Mine.Contains);

    public override IReadOnlyList<string> IdeasFor(string seatId) =>
        _ideas.TryGetValue(seatId, out var x) && x.LastSeq == Session.State.LastSeq ? x.Items : [];

    public override void ClearIdeas()
    {
        foreach (var id in Mine) _ideas.Remove(id);
        Bump(false);
    }

    private int IdeasLeft(string seatId) => Math.Max(0, (Game.GuestIdeas ?? Game.DefaultGuestIdeas) - _asked.GetValueOrDefault(seatId));
    private IdeasMsg IdeasOf(string seatId) => new([.. IdeasFor(seatId)], _ponders.ContainsKey(seatId), IdeasLeft(seatId));
    private void SendIdeas(string seatId) => Room?.ToSeat(seatId, IdeasOf(seatId));

    /// <summary>替加入者想，用房主的接口，次数由房主限制。</summary>
    private async Task PonderFor(string seatId)
    {
        if (IdeasLeft(seatId) == 0) throw new CocException(Game.GuestIdeas == 0 ? "房主没有开放行动灵感" : "这次开桌的行动灵感次数用完了");
        _asked[seatId] = _asked.GetValueOrDefault(seatId) + 1;
        try
        {
            var work = Ponder(seatId);
            SendIdeas(seatId);
            await work;
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            // 没有得到结果，不算次数
            _asked[seatId]--;
            throw;
        }
        finally
        {
            SendIdeas(seatId);
        }
    }

    /// <summary>给真人玩家想几条可选的行动。只存在内存里，不写进记录，也不发给别人。</summary>
    public override async Task Ponder(string seatId)
    {
        if (Busy || _ponders.ContainsKey(seatId)) throw new CocException("请等这一轮结束再试");
        var state = Session.State;
        var seat = state.Seats.Find(x => x.Id == seatId);
        if (seatId == Seat.KpId || seat?.Character is null || seat.Control == Control.Ai)
            throw new CocException("只能为真人玩家的角色想点子");
        var p = _s.ProfileFor(Role.Player, Game);
        var seq = state.LastSeq;
        var req = Prompts.Ideas(state.Seats, Session.Log.ToArray(), seatId, new(p.ContextTokens, Math.Min(p.MaxTokens, p.ContextTokens / 3)), Game.System, seat.Control == Control.Local && Mine.Count > 1, IdeasFor(seatId), Game.Limits);
        using var cts = new CancellationTokenSource();
        _ponders[seatId] = cts;
        Bump(false);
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
            _ideas[seatId] = (seq, items);
        }
        catch (Exception e) when (cts.IsCancellationRequested && e is OperationCanceledException or LlmException { Kind: LlmErrorKind.Aborted })
        {
            // 用户取消或离开了这一局
        }
        finally
        {
            _ponders.Remove(seatId);
            FlushUsage();
            Bump(false);
        }
    }
    public override void StopPondering()
    {
        foreach (var id in Mine) StopPondering(id);
    }
    private void StopPondering(string seatId)
    {
        if (_ponders.TryGetValue(seatId, out var cts)) cts.Cancel();
    }

    public override async Task AnswerRuling(string seatId, string rulingId, RulingChoice choice, string? helper = null)
    {
        JsonObject Args() => new() { ["seat"] = seatId, ["ruling"] = rulingId, ["choice"] = choice.ToString(), ["helper"] = helper };
        if (Busy || !InFocus(seatId)) throw new CocException("请等镜头转回来、这一轮结束再决定");
        // 放弃后由玩家重新说要做什么；真人 KP 自己接着讲
        if (!AiKp || choice == RulingChoice.Drop) await Session.ActInTurn("answer_ruling", Args(), seatId);
        else await Run(onlyCalled: true, before: () => Session.ActInTurn("answer_ruling", Args(), seatId));
    }

    /// <summary>写一份结局回访草稿，由玩家核对后再存进战役。</summary>
    public async Task<string> WriteEnding(CancellationToken ct = default)
    {
        var p = _s.ProfileFor(Role.Summary, Game);
        // 结局会带给所有同伴，所以只用大家都看得到的，已经兑现的后果也不单独交给模型
        var res = await _s.Chat(Role.Summary, Prompts.Ending(PublicView().State, new(p.ContextTokens, Math.Min(p.MaxTokens, p.ContextTokens / 3)), Game.System), null, ct, Game);
        return res.Text.Trim();
    }

    /// <summary>战役档案会给所有同伴看，只从公开记录提取。</summary>
    public async Task<CampaignDraft> ExtractCampaignFacts(Campaign? existing, CancellationToken ct = default)
    {
        var vis = PublicView().State;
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
        Bump(false);
    }

    protected override View MakeView()
    {
        var log = Session.Log;
        var mine = Mine;
        if (mine.Contains(Seat.KpId)) return new(log, Session.State);
        var mineKey = string.Join(',', mine);
        var top = log.Count > 0 ? log[^1].Seq : 0;
        var viewer = mine.Count > 0 ? mine[0] : "viewer";
        _viewFog.Feed(log);
        if (_playerViewCache is not null && _playerMineKey == mineKey && log.Count >= _playerBaseCount && _playerBaseCount >= 0 && top >= _playerLastSeq)
        {
            if (log.Count == _playerBaseCount && top == _playerLastSeq) return _playerViewCache;
            var canInc = true;
            var added = new List<GameEvent>();
            for (var i = _playerBaseCount; i < log.Count; i++)
            {
                var ev = log[i];
                if (ev is RetractEvent) { canInc = false; break; }
                var vis = false;
                if (mine.Count == 0) vis = GameLog.IsVisible(ev, "-");
                else
                {
                    for (var m = 0; m < mine.Count; m++)
                        if (GameLog.IsVisible(ev, mine[m])) { vis = true; break; }
                }
                if (vis) added.Add(ev is CombatEvent { Combat: { } c } ce ? ce with { Combat = c.PublicFor(viewer) } : ev);
            }
            if (canInc)
            {
                var maps = _viewFog.After(_playerLastSeq);
                if (maps.Count > 0)
                {
                    added.AddRange(maps);
                    added.Sort(static (a, b) => a.Seq.CompareTo(b.Seq));
                }
                if (added.Count > 0)
                {
                    _playerVisRaw.AddRange(added);
                    _playerVisLive.AddRange(added);
                    var visTop = _playerVisRaw.Count > 0 ? _playerVisRaw[^1].Seq : 0;
                    var firstId = _playerVisRaw.Count > 0 ? _playerVisRaw[0].Id : null;
                    var nextState = GameLog.Advance(_playerViewCache.State, new ListSlice<GameEvent>(_playerVisLive, _playerVisLive.Count), added, visTop, firstId);
                    if (nextState is not null)
                    {
                        _playerBaseCount = log.Count;
                        _playerLastSeq = top;
                        return _playerViewCache = new(new ListSlice<GameEvent>(_playerVisRaw, _playerVisRaw.Count), nextState);
                    }
                }
                else
                {
                    _playerBaseCount = log.Count;
                    _playerLastSeq = top;
                    return _playerViewCache;
                }
            }
        }
        // 多名本机玩家共用屏幕：合并各自可见的事件，私密内容由界面再遮一层；敌人精确数值对玩家隐藏
        var visible = new List<GameEvent>(log.Count);
        for (var i = 0; i < log.Count; i++)
        {
            var e = log[i];
            var see = false;
            if (mine.Count == 0) see = GameLog.IsVisible(e, "-");
            else
            {
                for (var m = 0; m < mine.Count; m++)
                    if (GameLog.IsVisible(e, mine[m])) { see = true; break; }
            }
            if (see) visible.Add(e is CombatEvent { Combat: { } c } ce ? ce with { Combat = c.PublicFor(viewer) } : e);
        }
        var allMaps = _viewFog.After(0);
        if (allMaps.Count > 0)
        {
            visible.AddRange(allMaps);
            visible.Sort(static (a, b) => a.Seq.CompareTo(b.Seq));
        }
        _playerVisRaw = visible;
        var replayed = GameLog.Replay(Game.Seats, visible);
        _playerVisLive = [.. replayed.Events];
        _playerBaseCount = log.Count;
        _playerLastSeq = top;
        _playerMineKey = mineKey;
        return _playerViewCache = new(new ListSlice<GameEvent>(_playerVisRaw, _playerVisRaw.Count), replayed);
    }

    // ---------- 掷骰等待 ----------

    private async Task<bool> Gate(Seat seat, GateInfo info, CancellationToken ct)
    {
        if (seat.Control == Control.Remote) return Room is { } room ? await room.Ask(info, ct) : info.Kind == GateKind.Roll;
        if (!_s.Prefs.ManualRoll) return info.Kind == GateKind.Roll;
        var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        _gates.Add((info, tcs));
        Bump(false);
        try
        {
            return await tcs.Task.WaitAsync(ct);
        }
        finally
        {
            _gates.RemoveAll(g => g.Info.Id == info.Id);
            Bump(false);
        }
    }
    Task IGates.ConfirmRoll(Seat seat, string what, CancellationToken ct) => Gate(seat, new(Guid.NewGuid().ToString(), seat.Id, GateKind.Roll, what), ct);
    Task<bool> IGates.OfferLuck(Seat seat, CheckResult r, int cost, CancellationToken ct) =>
        Gate(seat, new(Guid.NewGuid().ToString(), seat.Id, GateKind.Luck, $"掷出 {r.Roll.Value}，差 {cost} 点", cost), ct);
    public override void Answer(string gateId, bool ok) => _gates.Find(g => g.Info.Id == gateId).Done?.TrySetResult(ok);

    // ---------- 操作 ----------

    private bool AiKp => Session.State.Seats.Find(s => s.Id == Seat.KpId)?.Control == Control.Ai;
    /// <summary>只有一名真人玩家时，发言后自动推进；多人则由大家说完再点“KP 继续”。</summary>
    private bool AutoRun => AiKp && !Busy && !Session.State.Paused && Actions.Investigators(Session.State).Count(s => s.Control != Control.Ai && InFocus(s.Id)) == 1;

    /// <summary>占用整桌直到完成，期间其他人不能推进。</summary>
    /// <param name="aside">不推进剧情，暂停时也可以用</param>
    /// <param name="keepReady">不算新的一轮，保留各人的表态</param>
    /// <param name="retry">出错后点“重试”时做什么；空表示原样再做一遍</param>
    private async Task Work(Func<Task> run, bool aside = false, bool keepReady = false, Func<Task>? retry = null)
    {
        if (Busy) throw new CocException("上一轮还在进行中");
        if (Session.State.Paused && !aside) throw new CocException("现在是暂停状态，点“继续”后再往下玩");
        if (!keepReady) ClearReady();
        _working = true;
        _lastError = null;
        _retry = null;
        _lastModel = null;
        Room?.BusyChanged(true);
        Bump(false);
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
            _retry = retry ?? (() => Work(run, aside, keepReady));
            throw;
        }
        finally
        {
            FlushUsage();
            _progress = null;
            _working = false;
            Room?.BusyChanged(false);
            Bump(false);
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

    private const string GoOn = "刚才停了一下，现在从停下的地方接着讲。不要重复已经写过的内容，已经掷出的骰子照旧算数。";
    /// <summary>正在推进剧情，可以被“等等”打断。助理答话等不算。</summary>
    private bool _advancing;
    private bool Stopped => _holder is not null || Session.Held;

    /// <summary>这一轮要提醒主持人的事：谁让过、该给谁机会。</summary>
    private string Reminders()
    {
        static string Names(IEnumerable<string> xs) => string.Join('、', xs);
        var players = ReadyTargets;
        var passed = _ready.Where(x => x.Value == Stance.Pass).Select(x => x.Key).ToHashSet();
        var ask = players.Where(p => !passed.Contains(p)).Where(p => _invited.Contains(p)
            || (players.Count > 1 && Banter.Quiet([.. Session.State.Events.OfType<MessageEvent>().Select(e => e.By)], players).Contains(p))).ToList();
        return string.Join('\n', new[]
        {
            Session.State.FocusGroup is { } here && Party.Stayed(Session.State.Events) >= 3 && Present.Any(p => !here.Seats.Contains(p))
                ? "镜头在这一组停得有点久了，把眼前这一小段收住，然后用 split_party focus 切到另一组。" : "",
            passed.Count > 0 ? $"{Names(passed.Select(NameOf))}这轮选择让过，不必追问，也不要替角色做决定。" : "",
            ask.Count > 0 ? $"找机会自然地让{Names(ask.Select(NameOf))}参与进来，例如让某个人物看向或问到对应的角色。不要催促，也不要提到有人这样要求。" : "",
        }.Where(x => x.Length > 0));
    }

    /// <summary>AI KP 推进。有人喊“等等”时中途停下，插话的人说完后接着讲。</summary>
    /// <param name="before">先结算的事，结果附在给主持人的提醒里。出错重试时不会再做一遍</param>
    private async Task Run(bool ooc = false, string note = "", bool onlyCalled = false, Func<Task<string>>? before = null)
    {
        var reminders = ooc ? "" : string.Join('\n', new[] { _carry, note, Reminders() }.Where(x => x.Length > 0));
        if (!Busy && !Session.State.Paused)
        {
            _invited.Clear();
            (_cut, _said, _goOn) = (false, null, false);
            SetHolder(null);
        }
        async Task Go()
        {
            await Work(Once, retry: Go);
            if (_said is { } said) await Interjected(said);
            else if (_goOn && _cut) await Run(note: GoOn);
        }
        async Task Once()
        {
            (_advancing, Session.Held) = (true, false);
            try
            {
                if (before is not null)
                {
                    reminders = string.Join('\n', new[] { await before(), reminders }.Where(x => x.Length > 0));
                    before = null;
                }
                // 这时被“等等”打断，结果要留到接着讲的时候说
                if (!ooc) _carry = Stopped ? reminders : "";
                if (!Stopped) await Round(ooc, reminders, onlyCalled);
            }
            finally
            {
                _advancing = false;
                _cut = Stopped;
                if (Session.Log.Count > 0) await Session.Recall();
            }
        }
        await Go();
    }

    /// <summary>插话的人说完了，主持人从插话处接着处理。</summary>
    private Task Interjected(Channel channel)
    {
        var name = _holder is { } id ? NameOf(id) : "有人";
        return Run(channel == Channel.Ooc, $"刚才讲到一半时，{name}插话了。已经写下的叙述和掷出的骰子都算数；还没写出来的打算作废，先从插话的内容接着处理。", onlyCalled: true);
    }

    /// <summary>不在战斗中时，该开口的 AI 队友。被点名的一定回应；否则按约定最多请几位，可以沉默。</summary>
    private async Task Mingle(IReadOnlyList<GameEvent> events, int lastKp, HashSet<string> spoke, bool onlyCalled)
    {
        var free = Mates.Where(m => !spoke.Contains(m.Id)).ToList();
        // 私下告诉主持人的话，队友听不到
        var said = events.OfType<MessageEvent>().Where(e => e.Seq > lastKp && e.By != Seat.KpId).ToList();
        // 私下告诉别人的话也不算
        var called = Banter.Called([.. free.Select(m => KeyValuePair.Create(m.Id, m.DisplayName))], said.Where(e => free.All(m => e.Vis.CanSee(m.Id))).Select(e => e.Text));
        foreach (var id in called)
        {
            await Session.PlayerTurn(id);
            if (Stopped) return;
        }
        if (called.Count > 0 || onlyCalled) return;
        var count = (Game.Pace ?? new()).Mates switch { PaceMates.Quiet => 0, PaceMates.Lively => 2, _ => 1 };
        foreach (var id in Banter.Waiting([.. free.Select(m => m.Id)], [.. events.OfType<MessageEvent>().Select(e => e.By)], count))
        {
            await Session.PlayerTurn(id, mayPass: true);
            if (Stopped) return;
        }
    }

    /// <summary>一轮：非战斗时先请该开口的队友说话，再由 KP 回应；战斗中严格按行动顺序。</summary>
    private async Task Round(bool ooc, string note, bool onlyCalled)
    {
        var acted = new HashSet<string>();
        if (!ooc && _s.Prefs.AutoMates)
        {
            var events = Session.State.Events;
            var lastKp = events.LastOrDefault(e => e is MessageEvent { By: Seat.KpId })?.Seq ?? 0;
            var spoke = events.Where(e => e.Seq > lastKp && e is MessageEvent).Select(e => e.By).ToHashSet();
            if (Session.State.Combat is null)
            {
                if (lastKp > 0 && spoke.Count > 0) await Mingle(events, lastKp, spoke, onlyCalled);
            }
            else if (CurrentCombatAiMate(Session.State) is { } first && !spoke.Contains(first.Id))
            {
                acted.Add(first.Id);
                await Session.PlayerTurn(first.Id);
            }
        }
        if (Stopped) return;
        if (await Session.KpTurn(ooc ? "请简短回答玩家刚才的场外问题，不要推进剧情，不要剧透。" : null, note: note)) Notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”");
        // KP 可能刚刚开战。开战前说过话的队友，轮到时仍要行动。
        if (Stopped || ooc || Session.State.Combat is null || Session.State.Rulings.Count > 0) return;
        // KP 推进后若已轮到下一名 AI 队友且尚未行动，则按顺序继续（设上限防模型忘调 combat next）
        var limit = Mates.Count;
        for (var i = 0; i < limit && _s.Prefs.AutoMates; i++)
        {
            if (CurrentCombatAiMate(Session.State) is not { } next || !acted.Add(next.Id)) break;
            await Session.PlayerTurn(next.Id);
            if (Stopped) return;
            if (await Session.KpTurn()) Notify("这段叙述因为长度上限被截断，可以在设置里调大“最大输出”");
            if (Stopped || Session.State.Rulings.Count > 0) return;
        }
        if (Session.HitCombatStepLimit) Notify("本次战斗结算已到工具调用步数上限。已完成的操作已保存，可点“KP 继续”接着结算。");
    }

    /// <summary>目前能行动的 AI 调查员</summary>
    public List<Seat> Mates => [.. AllMates.Where(x => InFocus(x.Id))];
    private List<Seat> AllMates => [.. Actions.Investigators(Session.State).Where(x => x.Control == Control.Ai && Session.State.Status[x.Id] is { Life: LifeState.Ok, Sanity: not Sanity.Permanent })];

    public override async Task Say(string seatId, Channel channel, string text, bool secret, IReadOnlyList<string>? to = null)
    {
        _lastError = null;
        _retry = null;
        await Session.Say(seatId, channel, text, secret, to);
        if (to is { Count: > 0 })
        {
            // 纸条不推进剧情；收到的 AI 队友私下回一句
            var asked = AllMates.Where(m => to.Contains(m.Id)).Take(2).ToList();
            if (asked.Count > 0 && !Busy && !Session.State.Paused)
                await Work(async () =>
                {
                    foreach (var m in asked) await Session.PlayerTurn(m.Id, replyTo: [seatId, .. to.Where(x => x != m.Id)]);
                }, keepReady: true);
            return;
        }
        if (_holder == seatId)
        {
            // 还在停下的过程中：等掷骰等收尾后再接着讲
            if (_advancing)
            {
                _said = channel;
                return;
            }
            if (_cut && AiKp && !Busy && !Session.State.Paused)
            {
                await Interjected(channel);
                return;
            }
            SetHolder(null);
        }
        // 镜头不在自己这边时，说的话先记下，等切过来再回应
        if (AutoRun && InFocus(seatId) && _holder is null) await Run(channel == Channel.Ooc);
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
    public bool CanRewrite
    {
        get
        {
            if (Busy || !AiKp) return false;
            var events = Session.State.Events;
            for (var i = events.Count - 1; i >= 0; i--)
                if (!Desk.Aside(events[i])) return events[i] is MessageEvent { By: Seat.KpId, Channel: not Channel.Ooc };
            return false;
        }
    }

    /// <summary>玩家最后一次发言。整理物品不算发言，否则“整轮重来”会找不到要重来的内容。</summary>
    private static int LastSpoken(IReadOnlyList<GameEvent> events)
    {
        for (var i = events.Count - 1; i >= 0; i--)
            if (events[i] is MessageEvent && events[i].By != Seat.KpId) return events[i].Seq;
        return 0;
    }

    /// <summary>KP 最近一轮是否包含骰子、检定、理智、状态、线索、场景或战斗变动。</summary>
    public bool TurnHasMechanics
    {
        get
        {
            var events = Session.State.Events;
            var last = LastSpoken(events);
            for (var i = events.Count - 1; i >= 0 && events[i].Seq > last; i--)
                if (events[i] is RollEvent or CheckEvent or TestEvent or SanEvent or StatusEvent or StashEvent or MapEvent or ClockEvent or DrawEvent or ClueEvent or SceneEvent or CombatEvent) return true;
            return false;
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
    public override Task Roll(string expr, string? seatId = null) => Session.Act("roll_dice", new JsonObject { ["expr"] = expr, ["label"] = "自由掷骰" }, seatId ?? (IsKp ? Seat.KpId : Mine.FirstOrDefault() ?? Seat.KpId));
    public override Task Share(string seatId, string eventId) => Session.Share(seatId, eventId);
    public override Task Memory(string seatId, MemoryMsg m) => Session.Act("remember", m.ToArgs(seatId), seatId);
    public override Task BaseItem(string seatId, BaseMsg m) => Session.Act("base", m.ToArgs(seatId), seatId);
    public override async Task Talk(string seatId, string mateId, string text)
    {
        var s = Session.State;
        if (s.Combat is not null) throw new CocException("战斗中没空聊天");
        if (Busy) throw new CocException("请等这一轮结束再聊");
        if (AllMates.Find(m => m.Id == mateId) is not { } mate) throw new CocException("只能找目前能说话的 AI 同伴聊天");
        if (!s.Together(seatId, mateId)) throw new CocException($"{mate.DisplayName}不在这里");
        await Session.Say(seatId, Channel.Say, text);
        await Work(() => Session.PlayerTurn(mateId, talk: NameOf(seatId)), keepReady: true);
    }
    public override View PublicView() => BuildPublicView(Game.Seats, Session.Log, false);
    public override async Task Push(string checkId, string how)
    {
        await Session.Push(checkId, how);
        var seat = Session.State.Events.OfType<CheckEvent>().LastOrDefault(e => e.CheckId == checkId)?.SeatId;
        if (AutoRun && (seat is null || InFocus(seat))) await Run();
    }

    public override Task Item(string seatId, ItemMsg m) => Session.Act("move_item", m.ToArgs(seatId), seatId);
    public override Task StepToken(string seatId, string to) => Session.Act("step_token", new() { ["character"] = seatId, ["to"] = to }, seatId);
    public override void Point(string at) => Point(IsKp ? "KP" : Session.State.Seats.Find(s => Mine.Contains(s.Id))?.DisplayName ?? Title, at);
    private void Point(string name, string at)
    {
        if (Session.State.Split is not null) throw new CocException("分头行动时不能在共用的地图上指位置");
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
            Session.Stop(discard: kind != SafetyKind.Pause);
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
    private List<string> Voters => Present;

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
        Bump(false);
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
            Ready = () => Stances,
            Desk = seat => [IdeasOf(seat), .. Timer is { Left: > 0 } t ? [new TimerMsg(t.Title, t.Left)] : Array.Empty<HostMsg>(), .. Ballots is { } b ? [b] : Array.Empty<HostMsg>(), .. _holder is { } h ? [new HeldMsg(h)] : Array.Empty<HostMsg>()],
            OnReady = SetStance,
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
                await SetSeat(seat with { Name = name, Character = character ?? seat.Character });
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
            case SayMsg m: return Say(seatId, m.Channel, m.Text, m.Secret, m.To);
            case CheckMsg m: return Check(seatId, m.Skill, m.Extra);
            case RollMsg m: return Roll(m.Expr, seatId);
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
            case HoldMsg m: return Hold(seatId, m.On);
            case InviteMsg m: return Invite(m.SeatId);
            case RulingMsg m: return AnswerRuling(seatId, m.RulingId, m.Choice, m.Helper);
            case MemoryMsg m: return Memory(seatId, m);
            case BaseMsg m: return BaseItem(seatId, m);
            case TalkMsg m: return Talk(seatId, m.SeatId, m.Text);
            case ShareMsg m: return Share(seatId, m.EventId);
            case PonderMsg { Off: true }:
                StopPondering(seatId);
                return Task.CompletedTask;
            case PonderMsg: return PonderFor(seatId);
            case AdvanceMsg when !InFocus(seatId) || _holder is not null: throw new CocException("请先等当前发言结束");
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

    /// <summary>入座或换卡后，补上这名角色该记得的事。</summary>
    private async Task SetSeat(Seat seat)
    {
        await Session.SetSeat(seat);
        await Session.Recall();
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
        return SetSeat(new() { Id = id, Name = label, Control = control, Character = character });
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
        return SetSeat(old with { Control = control, Name = label, Character = character });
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
        foreach (var id in _ponders.Keys.ToList()) StopPondering(id);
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
    private View? _guestViewCache;
    private List<GameEvent> _guestLive = [];
    private int _guestBaseCount = -1, _guestLastSeq = -1;
    private List<Seat>? _guestSeatsRef;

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
    public override IReadOnlyDictionary<string, Stance> Stances => Guest.Ready;
    public override string? Holder => Guest.Holder;
    public override IReadOnlyList<string> ReadyTargets => [.. View.State.Seats.Where(s => s.Id != Seat.KpId && s.Character is not null && s.Control != Control.Ai && View.State.FocusGroup?.Seats.Contains(s.Id) != false).Select(s => s.Id)];
    public override Task SetStance(string seatId, Stance? stance)
    {
        Guest.SetStance(stance);
        return Task.CompletedTask;
    }
    public override Task Hold(string seatId, bool on) => Act(new HoldMsg(on));
    public override Task Invite(string seatId) => Act(new InviteMsg(seatId));
    public override Task AnswerRuling(string seatId, string rulingId, RulingChoice choice, string? helper = null) => Act(new RulingMsg(rulingId, choice, helper));
    public override bool CanPonder => !IsSpectator && (Guest.Ideas.Left > 0 || Guest.Ideas.Pondering || Guest.Ideas.Items.Count > 0);
    public override bool Pondering => Guest.Ideas.Pondering;
    public override IReadOnlyList<string> IdeasFor(string seatId) => seatId == Guest.SeatId && Guest.IdeasSeq == View.State.LastSeq ? Guest.Ideas.Items : [];
    public override Task Ponder(string seatId) => Act(new PonderMsg());
    public override void StopPondering() => Guest.Act(new PonderMsg(true));
    public override void ClearIdeas() => Guest.DropIdeas();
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
        Bump(false);
    }
    protected override View MakeView()
    {
        var log = Guest.Log;
        var seats = Guest.Seats;
        var top = log.Count > 0 ? log[^1].Seq : 0;
        if (_guestViewCache is not null && ReferenceEquals(_guestSeatsRef, seats) && log.Count >= _guestBaseCount && _guestBaseCount >= 0 && top >= _guestLastSeq)
        {
            if (log.Count == _guestBaseCount && top == _guestLastSeq) return _guestViewCache;
            var added = new List<GameEvent>(log.Count - _guestBaseCount);
            var canInc = true;
            for (var i = _guestBaseCount; i < log.Count; i++)
            {
                if (log[i] is RetractEvent) { canInc = false; break; }
                added.Add(log[i]);
            }
            if (canInc)
            {
                _guestLive.AddRange(added);
                var next = GameLog.Advance(_guestViewCache.State, new ListSlice<GameEvent>(_guestLive, _guestLive.Count), added, top);
                if (next is not null)
                {
                    _guestBaseCount = log.Count;
                    _guestLastSeq = top;
                    return _guestViewCache = new(new ListSlice<GameEvent>(_guestLive, _guestLive.Count), next);
                }
            }
        }
        var state = GameLog.Replay(seats, log);
        _guestLive = [.. state.Events];
        _guestBaseCount = log.Count;
        _guestLastSeq = top;
        _guestSeatsRef = seats;
        return _guestViewCache = new(log, state);
    }

    private Task Act(GuestMsg m)
    {
        Guest.Act(m);
        return Task.CompletedTask;
    }
    public override Task Say(string seatId, Channel channel, string text, bool secret, IReadOnlyList<string>? to = null) => Act(new SayMsg(channel, text, secret, to is { Count: > 0 } ? [.. to] : null));
    public override Task Share(string seatId, string eventId) => Act(new ShareMsg(eventId));
    public override Task Memory(string seatId, MemoryMsg m) => Act(m);
    public override Task BaseItem(string seatId, BaseMsg m) => Act(m);
    public override Task Talk(string seatId, string mateId, string text) => Act(new TalkMsg(mateId, text));
    public override View PublicView() => BuildPublicView(Guest.Seats, Guest.Log, true);
    public override Task Check(string seatId, string skill, CheckExtra? extra = null) => Act(new CheckMsg(skill, extra));
    public override Task Roll(string expr, string? seatId = null) => Act(new RollMsg(expr));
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
