using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using AiCoc.Core.Data;
using AiCoc.Core.Llm;

namespace AiCoc.Core.Engine;

/// <summary>Vision 用来读图，没有单独设置时用 KP 的模型</summary>
public enum Role { Kp, Player, Summary, Vision }

/// <param name="Private">只有 KP 能看到，如助理的回答</param>
public sealed record Draft(string SeatId, string Text, bool Private = false);
/// <summary>生成期间的当前阶段与步骤，用于等待提示。</summary>
public sealed record TurnProgress(string Phase, int Step = 0, long StartedAt = 0);

public sealed class SessionOptions
{
    public RuleSystem System { get; init; }
    public required IReadOnlyList<Seat> Seats { get; init; }
    public IReadOnlyList<GameEvent> Log { get; init; } = [];
    public required Library Library { get; init; }
    public string House { get; init; } = "";
    public Campaign? Campaign { get; init; }
    /// <summary>安全边界的说明，见 Desk.Limits</summary>
    public string Safety { get; init; } = "";
    /// <summary>写入存储，返回带序号的事件。第二个参数是发起者座位。</summary>
    public required Func<IReadOnlyList<GameEvent>, string, Task<IReadOnlyList<GameEvent>>> Append { get; init; }
    public required Func<Role, ChatRequest, Action<string>?, CancellationToken, Task<ChatResult>> Chat { get; init; }
    public required Func<Role, Limits> Limits { get; init; }
    public IGates? Gates { get; init; }
    /// <summary>把当前地图画成带坐标的图片（data: URL）。由界面提供，没有底图或做不到时返回空</summary>
    public Func<MapState, string?>? Picture { get; init; }
    public Rng? Rng { get; init; }
}

/// <summary>一局游戏的回合流程。除 DraftChanged 外，都在调用者的线程上运行。</summary>
public sealed class Session(SessionOptions o)
{
    private const int MaxSteps = 12;
    // 最后一步仍在调用工具，主持人还没有机会说明结果。
    internal bool HitCombatStepLimit { get; private set; }

    private readonly List<GameEvent> _log = [.. o.Log];
    private readonly Rng _rng = o.Rng ?? Dice.Crypto;
    private readonly SemaphoreSlim _writing = new(1);
    private Library _library = o.Library;
    private string _house = o.House, _safety = o.Safety;
    private Campaign? _campaign = o.Campaign;
    private GameState? _state;
    private CancellationTokenSource? _running;

    public event Action? Changed;
    /// <summary>正在生成的文字；null 表示清空。可能在后台线程触发。</summary>
    public event Action<Draft?>? DraftChanged;
    /// <summary>生成阶段与步数变化；null 表示清空。</summary>
    public event Action<TurnProgress?>? ProgressChanged;

    private long _turnStarted;
    public void ReportThinking(string phase = "思考中", int step = 0) => SetProgress(phase, step);
    private void SetProgress(string phase, int step = 0) => ProgressChanged?.Invoke(new(phase, step, _turnStarted));
    private static string ToolLabel(string name) => name switch
    {
        "lookup_module" => "查模组",
        "lookup_lore" => "查资料",
        "lookup_rules" => "查规则书",
        "request_check" or "opposed_check" or "npc_check" => "处理检定",
        "san_check" => "理智检定",
        "attack" => "计算攻击",
        "npc_attack" or "apply_damage" => "计算伤害",
        "roll_dice" => "掷骰",
        "combat" => "更新战斗",
        "give_clue" => "记录线索",
        "move_item" => "整理物品",
        "look_map" => "看地图",
        "draw_map" => "画地图",
        "move_token" or "map_area" or "map_door" or "reveal_map" or "switch_map" => "更新地图",
        "clock" => "推进进度钟",
        "draw_table" => "抽表",
        "set_scene" => "切换场景",
        _ => "执行工具",
    };

    public IReadOnlyList<GameEvent> Log => _log;
    public GameState State => _state ??= GameLog.Replay(o.Seats, _log.ToArray());
    public bool Busy => _running is not null;
    /// <summary>停止时连同写到一半的文字一起丢掉</summary>
    private bool _discard;

    /// <param name="discard">不保留写到一半的文字</param>
    public void Stop(bool discard = false)
    {
        _discard |= discard;
        _running?.Cancel();
    }

    /// <summary>所有写入排队进行，保证内存与存储的顺序一致。</summary>
    private Task Emit(IReadOnlyList<GameEvent> items, string by = Seat.KpId) => Update(_ => items, by);

    /// <summary>排到时才按最新状态生成事件，中间不会插入别的写入。</summary>
    private async Task Update(Func<GameState, IReadOnlyList<GameEvent>> build, string by = Seat.KpId)
    {
        await _writing.WaitAsync();
        try
        {
            var items = build(State);
            if (items.Count == 0) return;
            _log.AddRange(await o.Append(items, by));
            _state = null;
        }
        finally
        {
            _writing.Release();
        }
        Changed?.Invoke();
    }

    private ActionContext Context(CancellationToken ct = default, string by = Seat.KpId) => new()
    {
        System = o.System, State = () => State, Emit = items => Emit(items, by), Update = build => Update(build, by), Rng = _rng, Gates = o.Gates, Ct = ct,
        LookupModule = q => _library.SearchModule(q, 5), LookupLore = q => _library.SearchLore(q, 5),
        LookupRules = q => _library.SearchRules(q, 5), Check = _library.Check, LookMap = q => LookMap(q, ct), Tables = _library.Tables,
    };

    /// <summary>开局后更换模组、故事书、规则书、战役或额外要求，下一轮起生效。</summary>
    public void UpdateConfig(Library library, string house, Campaign? campaign = null, string safety = "")
    {
        _library = library;
        _house = house;
        _safety = safety;
        _campaign = campaign;
        Changed?.Invoke();
    }

    // ---------- 真人操作 ----------

    /// <param name="secret">只让 KP 知道；自己仍能看到</param>
    public async Task Say(string seatId, Channel channel, string text, bool secret = false)
    {
        var seat = State.Seats.Find(s => s.Id == seatId) ?? throw new CocException("座位不存在");
        if (text.Trim().Length == 0) return;
        var vis = !secret ? Visibility.Public : seatId == Seat.KpId ? Visibility.Kp : Visibility.For(seatId);
        await Emit([new MessageEvent(channel, seat.DisplayName, text.Trim()) { Vis = vis }], seatId);
    }

    public Task Narrate(string text, Visibility? vis = null) =>
        text.Trim().Length == 0 ? Task.CompletedTask : Emit([new MessageEvent(Channel.Narration, "KP", text.Trim()) { Vis = vis ?? Visibility.Public }]);

    public Task Npc(string name, string text, Visibility? vis = null) =>
        text.Trim().Length == 0 ? Task.CompletedTask : Emit([new MessageEvent(Channel.Npc, name.Trim() is { Length: > 0 } n ? n : "NPC", text.Trim()) { Vis = vis ?? Visibility.Public }]);

    /// <summary>真人 KP 直接使用与 AI KP 相同的动作。</summary>
    /// <param name="by">发起者座位；玩家整理自己的物品时为他的座位</param>
    public Task<string> Act(string name, JsonObject args, string by = Seat.KpId) => Actions.Run(Context(by: by), name, args);

    public async Task<string> Push(string checkId, string how)
    {
        var e = State.Events.OfType<CheckEvent>().LastOrDefault(x => x.CheckId == checkId);
        if (e?.SeatId is { } id && how.Trim().Length > 0) await Say(id, Channel.Action, $"（孤注一掷）{how.Trim()}");
        return await Actions.Push(Context(), checkId);
    }

    /// <summary>撤回到某条之前。线索墙、投票和安全牌不随剧情撤回，按原来的发起者重新写入。</summary>
    public async Task RetractFrom(int seq)
    {
        if (Busy) throw new CocException("请先停止正在进行的生成");
        await _writing.WaitAsync();
        try
        {
            var kept = Desk.Kept(State.Events, seq);
            _log.AddRange(await o.Append([new RetractEvent(seq)], Seat.KpId));
            foreach (var e in kept) _log.AddRange(await o.Append([e], e.By));
            _state = null;
        }
        finally
        {
            _writing.Release();
        }
        Changed?.Invoke();
    }

    /// <summary>安全牌。不记发起者。</summary>
    public Task Safety(SafetyKind kind) => Update(s => kind is SafetyKind.Pause or SafetyKind.Resume && s.Paused == (kind == SafetyKind.Pause) ? [] : [new SafetyEvent(kind)], Desk.Anyone);

    /// <summary>投票的开始和结束由房主写入，票数在外面算好。</summary>
    public Task Vote(VoteEvent e) => Emit([e]);
    public Task SetSeat(Seat seat, bool removed = false) => Busy ? throw new CocException("请先停止正在进行的生成") : Emit([new SeatEvent(seat) { Removed = removed }]);

    /// <summary>房主手动修正数值，不触发伤害或昏迷检定。</summary>
    public async Task CorrectStatus(string seatId, Status target, string reason = "")
    {
        if (Busy) throw new CocException("请先停止正在进行的生成");
        var seat = Actions.FindSeat(State, seatId);
        var before = State.Status[seat.Id];
        if (Status.Diff(seat.Character!, before, target, reason) is not { } diff) return;
        await Emit([new StatusEvent(seat.Id, diff.Patch, diff.Note)]);
    }

    /// <summary>查看或修改前情摘要。强制仅 KP 可见，不会发给其他设备。</summary>
    public async Task SetSummary(string text)
    {
        if (Busy) throw new CocException("请先停止正在进行的生成");
        var trimmed = text.Trim();
        var cur = State.Summary;
        if (cur is null && trimmed.Length == 0) return;
        await Emit([new SummaryEvent(trimmed.Length == 0 ? 0 : cur?.UpToSeq ?? 0, trimmed)]);
    }

    /// <summary>发放图片手书（地图、信件、照片），可指定只给某些玩家。</summary>
    public async Task SendHandout(string title, string caption, string image, Visibility? vis = null)
    {
        if (Busy) throw new CocException("请先停止正在进行的生成");
        var t = title.Trim();
        if (t.Length is 0 or > 80) throw new CocException("请填写手书标题（1–80 字）");
        var cap = caption.Trim();
        if (cap.Length > 1000) throw new CocException("手书说明不能超过 1000 字");
        if (!image.StartsWith("data:image/", StringComparison.OrdinalIgnoreCase) || image.Length > 1_600_000)
            throw new CocException("手书图片格式不正确或体积过大");
        await Emit([new HandoutEvent(Guid.NewGuid().ToString(), t, cap, image) { Vis = vis ?? Visibility.Public }]);
    }

    // ---------- AI ----------

    private async Task<T> Turn<T>(Func<CancellationToken, Task<T>> run)
    {
        if (_running is not null) throw new CocException("上一轮还在进行中");
        _turnStarted = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        _discard = false;
        using var cts = _running = new CancellationTokenSource();
        try
        {
            return await run(cts.Token);
        }
        catch (OperationCanceledException) when (cts.IsCancellationRequested)
        {
            throw LlmException.Aborted();
        }
        finally
        {
            _running = null;
            ProgressChanged?.Invoke(null);
            DraftChanged?.Invoke(null);
            Changed?.Invoke();
        }
    }

    /// <summary>流式请求一次；中途停止时保留已经写出的文字。</summary>
    private async Task<ChatResult> Stream(Role role, ChatRequest r, string seatId, CancellationToken ct, Func<string, Task> keep, bool isPrivate = false, int step = 0)
    {
        var text = "";
        var started = false;
        try
        {
            var res = await o.Chat(role, r, t =>
            {
                if (!started)
                {
                    started = true;
                    SetProgress("正在输出", step);
                }
                text += t;
                DraftChanged?.Invoke(new(seatId, text, isPrivate));
            }, ct);
            ct.ThrowIfCancellationRequested();
            if (res.Stop == StopReason.Refusal) throw new LlmException(LlmErrorKind.Request, "模型拒绝了这次内容。可以换个描述方式，或在设置里换一个模型");
            return res;
        }
        catch when (ct.IsCancellationRequested && text.Trim().Length > 0)
        {
            if (!_discard) await keep(text.Trim());
            throw;
        }
    }

    private static ChatRequest Extend(ChatRequest r, List<ChatMessage> added, IReadOnlyList<ToolDef> tools) => new(r.System, [.. r.Messages, .. added], tools);

    /// <summary>AI KP 推进一轮：叙述与工具调用交替，直到把行动权交回玩家。返回叙述是否被长度上限截断。</summary>
    public Task<bool> KpTurn(string? hint = null, bool allowTools = true) => Turn(async ct =>
    {
        HitCombatStepLimit = false;
        await Summarize(ct);
        var request = Prompts.Kp(State, _library, _house, o.Limits(Role.Kp), hint, o.System, _campaign, _safety);
        var tools = allowTools ? Actions.ToolsFor(o.System, _library.Rules.Count > 0, o.Picture is not null && State.Board is { Tiles.Count: > 0 }, _library.Tables.Count > 0) : [];
        var added = new List<ChatMessage>();
        bool spoke = false, truncated = false;
        for (var step = 0; step < MaxSteps; step++)
        {
            SetProgress("等待模型响应", step + 1);
            var r = await Stream(Role.Kp, Extend(request, added, tools), Seat.KpId, ct, t => Narrate(t), step: step + 1);
            if (r.Text.Trim().Length > 0)
            {
                await Narrate(r.Text);
                spoke = true;
            }
            DraftChanged?.Invoke(null);
            truncated = r.Stop == StopReason.Length;
            if (!allowTools || r.ToolCalls.Count == 0) break;
            added.Add(new AssistantMessage(r.Text, r.ToolCalls, r.Native));
            foreach (var c in r.ToolCalls)
            {
                ct.ThrowIfCancellationRequested();
                SetProgress(ToolLabel(c.Name), step + 1);
                try
                {
                    added.Add(new ToolMessage(c.Id, c.Name, c.Error is null ? await Actions.Run(Context(ct), c.Name, c.Args, fromModel: true) : throw new CocException(c.Error)));
                }
                catch (CocException e)
                {
                    added.Add(new ToolMessage(c.Id, c.Name, e.Message, true));
                }
            }
            ct.ThrowIfCancellationRequested();
            HitCombatStepLimit = step + 1 == MaxSteps && State.Combat is not null;
        }
        return spoke || HitCombatStepLimit ? truncated : throw new LlmException(LlmErrorKind.Protocol, "模型没有输出叙述内容，可以重试或换一个模型");
    });

    /// <summary>让一名 AI 调查员行动。</summary>
    public Task PlayerTurn(string seatId) => Turn(async ct =>
    {
        var seat = Actions.FindSeat(State, seatId);
        var st = State.Status[seat.Id];
        if (st.Life != LifeState.Ok || st.Sanity == Sanity.Permanent) throw new CocException($"{seat.DisplayName}目前无法行动");
        Task Save(string t) => Say(seat.Id, Channel.Action, Regex.Replace(t.Trim(), $@"^{Regex.Escape(seat.DisplayName)}\s*[:：]\s*", ""));
        SetProgress($"等待 {seat.DisplayName} 行动");
        var r = await Stream(Role.Player, Prompts.Player(o.Seats, _log, seat.Id, o.Limits(Role.Player), o.System, _campaign, _safety), seat.Id, ct, Save);
        if (r.Text.Trim().Length == 0) throw new LlmException(LlmErrorKind.Protocol, "模型没有输出内容，可以重试");
        await Save(r.Text);
        return true;
    });

    /// <summary>带着问题看一次底图。结果只交给 KP，不写进记录。</summary>
    private async Task<string> LookMap(string question, CancellationToken ct)
    {
        if (State.Board is not { Tiles.Count: > 0 } board || o.Picture?.Invoke(board) is not { } picture) throw new CocException("当前地图没有底图可看，请以地图文字说明为准");
        var r = await o.Chat(Role.Vision, Prompts.LookMap(board, picture, question), null, ct);
        return r.Text.Trim() is { Length: > 0 } t ? t : throw new CocException("读图模型没有回答，请以地图文字说明为准");
    }

    private ToolDef[] LookupTools => [.. Actions.ToolsFor(RuleSystem.Coc7, _library.Rules.Count > 0).Where(t => t.Name.StartsWith("lookup_", StringComparison.Ordinal))];

    /// <summary>真人 KP 向助理提问，只有 KP 可见。</summary>
    public Task Ask(string question) => Turn(async ct =>
    {
        var q = question.Trim();
        if (q.Length == 0) return true;
        var request = Prompts.Assistant(State, _library, _house, o.Limits(Role.Kp), q, o.System, _campaign, _safety);
        await Emit([new AssistantEvent("user", q)]);
        Task Save(string t) => Emit([new AssistantEvent("assistant", t)]);
        var added = new List<ChatMessage>();
        for (var step = 0; step < 5; step++)
        {
            SetProgress("助理思考中", step + 1);
            var r = await Stream(Role.Kp, Extend(request, added, LookupTools), Seat.KpId, ct, Save, true, step + 1);
            if (r.ToolCalls.Count == 0)
            {
                if (r.Text.Trim().Length == 0) throw new LlmException(LlmErrorKind.Protocol, "模型没有输出内容，可以重试");
                await Save(r.Text.Trim());
                return true;
            }
            added.Add(new AssistantMessage(r.Text, r.ToolCalls, r.Native));
            foreach (var c in r.ToolCalls)
            {
                SetProgress(ToolLabel(c.Name), step + 1);
                // 助理只能查资料，不能改动游戏
                var error = c.Error ?? (LookupTools.Any(t => t.Name == c.Name) ? null : "助理不能使用这个工具");
                try
                {
                    added.Add(new ToolMessage(c.Id, c.Name, error is null ? await Actions.Run(Context(ct), c.Name, c.Args) : throw new CocException(error)));
                }
                catch (CocException e)
                {
                    added.Add(new ToolMessage(c.Id, c.Name, e.Message, true));
                }
            }
        }
        throw new LlmException(LlmErrorKind.Protocol, "助理查阅次数过多仍没有答复，请换个问法");
    });

    /// <summary>对话接近上限时，把较早的部分压缩成摘要。原始记录不删除。</summary>
    private async Task Summarize(CancellationToken ct)
    {
        var s = State;
        var budget = Prompts.HistoryBudget(s, _library, _house, o.Limits(Role.Kp), o.System, _campaign, _safety);
        var pending = Prompts.Unsummarized(s);
        var sizes = pending.Select(e => Retrieval.EstimateTokens(Prompts.EventText(e, s.Seats)) + 4).ToArray();
        if (sizes.Sum() <= budget * 0.8) return;
        // 保留最近约四成预算的原文
        var keep = 0;
        var cut = pending.Count;
        while (cut > 0 && keep + sizes[cut - 1] <= budget * 0.4) keep += sizes[--cut];
        cut = Math.Min(cut, pending.Count - 1);
        // 摘要模型的窗口可能更小，分批压缩
        SetProgress("整理前情摘要");
        var limit = o.Limits(Role.Summary);
        var room = Math.Max(1500, limit.Context - limit.Output - 2500);
        for (var from = 0; from < cut;)
        {
            var to = from;
            for (var used = 0; to < cut && (to == from || used + sizes[to] <= room); to++) used += sizes[to];
            var r = await o.Chat(Role.Summary, Prompts.Summarize(State, pending[from..to], o.System), null, ct);
            if (r.Text.Trim().Length == 0 || r.Stop == StopReason.Refusal) throw new LlmException(LlmErrorKind.Protocol, "生成前情摘要失败，请重试或更换摘要模型");
            await Emit([new SummaryEvent(pending[to - 1].Seq, r.Text.Trim())]);
            from = to;
        }
    }
}
