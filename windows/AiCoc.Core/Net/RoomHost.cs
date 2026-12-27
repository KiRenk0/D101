using System.Text.Json;
using AiCoc.Core.Engine;

namespace AiCoc.Core.Net;

public sealed record TokenInfo(string Name, string SeatId);

/// <summary>房间码和已入座玩家的凭证，按存档保存，重连时免审批。</summary>
public sealed record RoomSave
{
    public required string Code { get; init; }
    public Dictionary<string, TokenInfo> Tokens { get; init; } = [];
}

public sealed class RoomHostOptions
{
    public required RoomSave Save { get; init; }
    public required Action SaveChanged { get; init; }
    public required Action<string, string> Send { get; init; }
    public required Action<string> Kick { get; init; }
    public required Func<string> Title { get; init; }
    public RuleSystem System { get; init; }
    public Func<CheckExtra?>? Check { get; init; }
    /// <summary>开局时的座位；其后的变化在日志里</summary>
    public required Func<IReadOnlyList<Seat>> BaseSeats { get; init; }
    public required Func<IReadOnlyList<Seat>> Seats { get; init; }
    public required Func<IReadOnlyList<GameEvent>> Log { get; init; }
    public required Func<bool> Busy { get; init; }
    /// <summary>参数为连接编号、称呼、地址；房主同意后返回 true</summary>
    public required Func<string, string, string, Task<bool>> Approve { get; init; }
    public required Func<string, string, Character?, Task> Assign { get; init; }
    public required Func<string, GuestMsg, Task> Act { get; init; }
    public Func<IReadOnlyDictionary<string, Stance>>? Ready { get; init; }
    public Func<string, Stance?, Task>? OnReady { get; init; }
    /// <summary>新入座的人需要补发的倒计时、投票人数等，参数为座位编号</summary>
    public Func<string, IEnumerable<HostMsg>>? Desk { get; init; }
    public Action? Changed { get; init; }
}

/// <summary>房主一侧的逻辑：鉴权、入座、按可见范围分发。所有方法都在同一线程调用。</summary>
public sealed class RoomHost(RoomHostOptions o)
{
    private enum Stage { New, Waiting, Lobby, Seated }
    private sealed class Client
    {
        public required string Address { get; init; }
        public string Name { get; set; } = "";
        public Stage Stage { get; set; }
        public string Token { get; set; } = "";
        public string SeatId { get; set; } = "";
        public int Sent { get; set; }
    }
    private sealed record Gate(GateInfo Info, Action<bool> Done);

    private readonly Dictionary<string, Client> _clients = [];
    private readonly Dictionary<string, Gate> _gates = [];
    private readonly Dictionary<string, int> _wrong = [];
    private readonly MapFogTracker _fog = new();

    public int SeatedCount => _clients.Values.Count(c => c.Stage == Stage.Seated && c.SeatId != Seat.SpectatorId);
    public int SpectatorCount => _clients.Values.Count(c => c.Stage == Stage.Seated && c.SeatId == Seat.SpectatorId);
    public bool IsConnected(string clientId) => _clients.ContainsKey(clientId);
    public bool Online(string seatId) => seatId != Seat.SpectatorId && _clients.Values.Any(c => c.Stage == Stage.Seated && c.SeatId == seatId);
    public bool Taken(string seatId) => o.Save.Tokens.Values.Any(t => t.SeatId == seatId);

    private void Send(string id, HostMsg m) => o.Send(id, Json.Write(m));
    private void Deny(string id, string reason)
    {
        Send(id, new DeniedMsg(reason));
        _clients.Remove(id);
        o.Kick(id);
        o.Changed?.Invoke();
    }

    public List<OpenSeat> OpenSeats() => [.. o.Seats()
        .Where(s => s.Control == Control.Remote && s.Id != Seat.KpId && !Taken(s.Id))
        .Select(s => new OpenSeat(s.Id, s.Name, s.Character is { } c ? new(c.Name, c.Occupation) : null))];

    public void Connect(string id, string address)
    {
        if (_wrong.GetValueOrDefault(address) >= 8) o.Kick(id);
        else _clients[id] = new() { Address = address };
    }

    public void Disconnect(string id)
    {
        if (!_clients.Remove(id, out var c)) return;
        // 掉线的玩家不能卡住整桌，等待中的掷骰按默认处理
        if (c.Stage == Stage.Seated && !Online(c.SeatId))
            foreach (var g in _gates.Values.Where(g => g.Info.SeatId == c.SeatId).ToList()) g.Done(g.Info.Kind == GateKind.Roll);
        o.Changed?.Invoke();
    }

    public async Task Message(string id, string raw)
    {
        if (!_clients.TryGetValue(id, out var c)) return;
        GuestMsg m;
        try
        {
            m = Json.Read<GuestMsg>(raw);
            m.Validate();
        }
        catch (Exception e) when (e is JsonException or NotSupportedException or CocException or NullReferenceException)
        {
            if (c.Stage == Stage.New) Deny(id, "两端软件版本不一致，请都更新到最新版");
            else Send(id, new ErrorMsg(e is CocException ? e.Message : "房主无法识别这次操作"));
            return;
        }
        try
        {
            switch (m)
            {
                case JoinMsg j when c.Stage == Stage.New: await Join(id, c, j); break;
                case SitMsg s when c.Stage == Stage.Lobby: await Sit(id, c, s); break;
                case SpectateMsg when c.Stage == Stage.Lobby: Spectate(id, c); break;
                case AnswerMsg a when c.Stage == Stage.Seated:
                    if (c.SeatId == Seat.SpectatorId)
                    {
                        Send(id, new ErrorMsg("旁观者只能观看，不能操作"));
                        break;
                    }
                    if (_gates.TryGetValue(a.Id, out var g) && g.Info.SeatId == c.SeatId) g.Done(a.Ok);
                    break;
                // 安全牌人人可按，包括旁观者；“继续”留给在座的人
                case SafetyMsg s when c.Stage == Stage.Seated:
                    if (c.SeatId == Seat.SpectatorId && s.Kind == SafetyKind.Resume) Send(id, new ErrorMsg("由在座的玩家决定何时继续"));
                    else await o.Act(c.SeatId, s);
                    break;
                case ReadyMsg r when c.Stage == Stage.Seated:
                    if (c.SeatId == Seat.SpectatorId) Send(id, new ErrorMsg("旁观者只能观看，不能操作"));
                    else if (o.OnReady is { } fn) await fn(c.SeatId, r.As);
                    break;
                case SayMsg or CheckMsg or RollMsg or PushMsg or AdvanceMsg or HoldMsg or InviteMsg or RulingMsg or PonderMsg or ShareMsg or MemoryMsg or TalkMsg or BaseMsg or ItemMsg or TokenMsg or PointMsg or WallMsg or BallotMsg when c.Stage == Stage.Seated:
                    if (c.SeatId == Seat.SpectatorId) Send(id, new ErrorMsg("旁观者只能观看，不能操作"));
                    else await o.Act(c.SeatId, m);
                    break;
            }
        }
        catch (Exception e) when (e is CocException or OperationCanceledException)
        {
            if (_clients.ContainsKey(id) && e is not (Llm.LlmException { Kind: Llm.LlmErrorKind.Aborted } or OperationCanceledException)) Send(id, new ErrorMsg(e.Message));
        }
    }

    private async Task Join(string id, Client c, JoinMsg m)
    {
        if (m.Code != o.Save.Code)
        {
            _wrong[c.Address] = _wrong.GetValueOrDefault(c.Address) + 1;
            Deny(id, "房间码不正确");
            return;
        }
        c.Name = m.Name.Trim();
        if (m.Token is { } token && o.Save.Tokens.TryGetValue(token, out var known))
        {
            foreach (var other in _clients.Where(x => x.Key != id && x.Value.Token == token).Select(x => x.Key).ToList()) Deny(other, "你在另一处重新加入了");
            c.Token = token;
            Welcome(id, c, known.SeatId, m.LastSeq);
            return;
        }
        c.Stage = Stage.Waiting;
        Send(id, new WaitMsg());
        o.Changed?.Invoke();
        var ok = await o.Approve(id, c.Name, c.Address);
        if (!_clients.ContainsKey(id)) return;
        if (!ok)
        {
            Deny(id, "房主没有同意加入");
            return;
        }
        c.Stage = Stage.Lobby;
        Send(id, new LobbyMsg(o.Title(), OpenSeats(), o.System));
        o.Changed?.Invoke();
    }

    private async Task Sit(string id, Client c, SitMsg m)
    {
        if (OpenSeats().Find(s => s.Id == m.SeatId) is not { } open)
        {
            Send(id, new LobbyMsg(o.Title(), OpenSeats(), o.System));
            throw new CocException("这个座位已经有人了");
        }
        if (open.Character is null && m.Character is null) throw new CocException("请选择一张角色卡");
        var token = Guid.NewGuid().ToString();
        o.Save.Tokens[token] = new(c.Name, m.SeatId);
        try
        {
            await o.Assign(m.SeatId, c.Name, open.Character is null ? m.Character : null);
        }
        catch
        {
            o.Save.Tokens.Remove(token);
            throw;
        }
        o.SaveChanged();
        // 等待期间可能已掉线；凭证保留，对方重新加入后仍可由房主收回座位
        if (_clients.ContainsKey(id))
        {
            c.Token = token;
            Welcome(id, c, m.SeatId, 0);
        }
        foreach (var other in _clients.Where(x => x.Value.Stage == Stage.Lobby).Select(x => x.Key).ToList()) Send(other, new LobbyMsg(o.Title(), OpenSeats(), o.System));
    }

    private void Spectate(string id, Client c)
    {
        var token = Guid.NewGuid().ToString();
        o.Save.Tokens[token] = new(c.Name, Seat.SpectatorId);
        o.SaveChanged();
        c.Token = token;
        Welcome(id, c, Seat.SpectatorId, 0);
    }

    private void Welcome(string id, Client c, string seatId, int lastSeq)
    {
        var log = o.Log();
        var top = log.Count > 0 ? log[^1].Seq : 0;
        var from = lastSeq <= top ? lastSeq : 0;
        (c.Stage, c.SeatId, c.Sent) = (Stage.Seated, seatId, top);
        var ready = o.Ready?.Invoke();
        Send(id, new WelcomeMsg(o.Title(), seatId, c.Token, [.. o.BaseSeats().Select(s => s.PublicFor(seatId))], from, GameLog.ForDevice(log, seatId, from, _fog), o.Busy(), o.System, o.Check?.Invoke(), ready is null ? null : new(ready)));
        if (seatId != Seat.SpectatorId)
            foreach (var g in _gates.Values.Where(g => g.Info.SeatId == seatId)) Send(id, new GateMsg(g.Info));
        foreach (var m in o.Desk?.Invoke(seatId) ?? []) Send(id, m);
        o.Changed?.Invoke();
    }

    /// <summary>日志有新内容时调用，把各人可见的部分发出去。</summary>
    public void Sync()
    {
        var log = o.Log();
        var top = log.Count > 0 ? log[^1].Seq : 0;
        var hasWaiting = false;
        foreach (var c in _clients.Values)
            if (c.Stage == Stage.Seated && c.Sent < top) { hasWaiting = true; break; }
        if (!hasWaiting) return;
        _fog.Feed(log);
        foreach (var (id, c) in _clients)
        {
            if (c.Stage != Stage.Seated || c.Sent >= top) continue;
            var events = GameLog.ForDevice(log, c.SeatId, c.Sent, _fog);
            c.Sent = top;
            if (events.Count > 0) Send(id, new EventsMsg(events));
        }
    }

    private void Broadcast(HostMsg m)
    {
        string? raw = null;
        foreach (var (id, c) in _clients)
        {
            if (c.Stage != Stage.Seated) continue;
            raw ??= Json.Write(m);
            o.Send(id, raw);
        }
    }
    public void DraftChanged(Draft? d)
    {
        if (d is { Private: true }) return;
        if (d?.To is not { } to) Broadcast(new DraftMsg(d));
        else
        {
            var raw = Json.Write<HostMsg>(new DraftMsg(d with { To = null }));
            foreach (var (id, c) in _clients)
                if (c.Stage == Stage.Seated && to.Contains(c.SeatId)) o.Send(id, raw);
        }
    }
    public void Point(string name, string at) => Broadcast(new PointedMsg(name, at));
    public void DeskChanged(HostMsg m) => Broadcast(m);
    public void BusyChanged(bool busy) => Broadcast(new BusyMsg(busy));
    public void ReadyChanged(IReadOnlyDictionary<string, Stance> ready) => Broadcast(new ReadyStateMsg(new(ready)));

    public void ToSeat(string seatId, HostMsg m)
    {
        foreach (var (id, c) in _clients)
            if (c.Stage == Stage.Seated && c.SeatId == seatId) Send(id, m);
    }

    /// <summary>请远程玩家确认掷骰或花费幸运；不在线时直接取默认值。</summary>
    public async Task<bool> Ask(GateInfo info, CancellationToken ct)
    {
        if (!Online(info.SeatId)) return info.Kind == GateKind.Roll;
        var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        _gates[info.Id] = new(info, ok => tcs.TrySetResult(ok));
        ToSeat(info.SeatId, new GateMsg(info));
        try
        {
            return await tcs.Task.WaitAsync(ct);
        }
        finally
        {
            _gates.Remove(info.Id);
            ToSeat(info.SeatId, new GateDoneMsg(info.Id));
        }
    }

    /// <summary>收回座位，原来的人需要重新加入。</summary>
    public void Release(string seatId)
    {
        foreach (var t in o.Save.Tokens.Where(t => t.Value.SeatId == seatId).Select(t => t.Key).ToList()) o.Save.Tokens.Remove(t);
        o.SaveChanged();
        foreach (var id in _clients.Where(x => x.Value.SeatId == seatId).Select(x => x.Key).ToList()) Deny(id, "房主收回了你的座位");
        o.Changed?.Invoke();
    }
}
