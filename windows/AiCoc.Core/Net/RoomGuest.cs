using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using AiCoc.Core.Engine;

namespace AiCoc.Core.Net;

public enum GuestStatus { Connecting, Waiting, Lobby, Playing, Offline, Denied }

/// <param name="Token">上次入座时得到的凭证，用来直接回到原座位</param>
public sealed record JoinInfo(string Host, int Port, string Code, string Name, string? Token = null);

/// <summary>加入者一侧：连接、断线重连、维护本机可见的日志。在创建它的线程上运行。</summary>
public sealed class RoomGuest : IDisposable
{
    private const int MaxMessage = 32 * 1024 * 1024;
    private readonly JoinInfo _info;
    private readonly TimeSpan _retry;
    private readonly CancellationTokenSource _closed = new();
    private readonly SemaphoreSlim _sending = new(1);
    private readonly List<GameEvent> _log = [];
    private ClientWebSocket? _ws;

    public GuestStatus Status { get; private set; }
    public string Reason { get; private set; } = "";
    public string Title { get; private set; } = "";
    public RuleSystem System { get; private set; }
    public CheckExtra? DefaultCheck { get; private set; }
    public List<OpenSeat> Open { get; private set; } = [];
    public string SeatId { get; private set; } = "";
    public List<Seat> Seats { get; private set; } = [];
    public IReadOnlyList<GameEvent> Log => _log;
    public Draft? Draft { get; private set; }
    public bool Busy { get; private set; }
    public Dictionary<string, Stance> Ready { get; private set; } = [];
    /// <summary>谁喊了“等等”</summary>
    public string? Holder { get; private set; }
    public IdeasMsg Ideas { get; private set; } = new([], false, 0);
    /// <summary>收到灵感时的局面；之后有新内容就不再适用</summary>
    public int IdeasSeq { get; private set; }
    public List<GateInfo> Gates { get; } = [];
    public string? Token { get; private set; }

    public event Action? Changed;
    public event Action<string>? Failed;
    public event Action<string>? TokenReceived;
    /// <summary>倒计时：标题和剩余秒数，0 表示停止</summary>
    public event Action<string, int>? Timer;
    public BallotsMsg? Ballots { get; private set; }
    /// <summary>有人在地图上指了某个格子：名字和坐标</summary>
    public event Action<string, string>? Pointed;

    public RoomGuest(JoinInfo info, TimeSpan? retry = null)
    {
        _info = info;
        _retry = retry ?? TimeSpan.FromSeconds(1);
        Token = info.Token;
        _ = Run();
    }

    private async Task Run()
    {
        // 先让出一次，保证调用者来得及订阅事件
        await Task.Yield();
        for (var tries = 0; !_closed.IsCancellationRequested && Status != GuestStatus.Denied; tries++)
        {
            try
            {
                using var ws = _ws = new ClientWebSocket();
                // 局域网直连，不走系统代理
                ws.Options.Proxy = null;
                ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(15);
                ws.Options.KeepAliveTimeout = TimeSpan.FromSeconds(15);
                using (var limit = CancellationTokenSource.CreateLinkedTokenSource(_closed.Token))
                {
                    limit.CancelAfter(TimeSpan.FromSeconds(10));
                    await ws.ConnectAsync(new UriBuilder("ws", _info.Host, _info.Port).Uri, limit.Token);
                }
                tries = 0;
                Send(new JoinMsg(GuestMsg.Version, _info.Code, _info.Name, Token, _log.Count > 0 ? _log[^1].Seq : 0));
                while (Status != GuestStatus.Denied && await Socket.ReadText(ws, MaxMessage, _closed.Token) is { } text) Receive(Json.Read<HostMsg>(text));
            }
            catch (UriFormatException)
            {
                (Status, Reason) = (GuestStatus.Denied, "房间地址不正确");
            }
            catch (Exception e) when (e is WebSocketException or IOException or OperationCanceledException or JsonException or NotSupportedException)
            {
            }
            _ws = null;
            if (_closed.IsCancellationRequested) return;
            if (Status != GuestStatus.Denied) Status = GuestStatus.Offline;
            (Draft, Busy, Ready, Holder) = (null, false, [], null);
            Ideas = Ideas with { Pondering = false };
            Gates.Clear();
            Changed?.Invoke();
            if (Status == GuestStatus.Denied) return;
            try
            {
                await Task.Delay(TimeSpan.FromMilliseconds(Math.Min(10_000, _retry.TotalMilliseconds * Math.Pow(2, Math.Min(4, tries)))), _closed.Token);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    private void Receive(HostMsg msg)
    {
        switch (msg)
        {
            case WaitMsg: Status = GuestStatus.Waiting; break;
            case DeniedMsg m: (Status, Reason) = (GuestStatus.Denied, m.Reason); break;
            case LobbyMsg m: (Status, Title, Open, System) = (GuestStatus.Lobby, m.Title, m.Seats, m.System); break;
            case WelcomeMsg m:
                (Status, Title, SeatId, Seats, Busy, System, DefaultCheck, Ready) = (GuestStatus.Playing, m.Title, m.SeatId, m.Seats, m.Busy, m.System, m.Check, m.Ready ?? []);
                _log.RemoveAll(e => e.Seq > m.From);
                _log.AddRange(m.Events);
                if (m.Token != Token)
                {
                    Token = m.Token;
                    TokenReceived?.Invoke(m.Token);
                }
                break;
            case EventsMsg m:
                var last = _log.Count > 0 ? _log[^1].Seq : 0;
                _log.AddRange(m.Events.Where(e => e.Seq > last));
                break;
            case DraftMsg m: Draft = m.Draft; break;
            case BusyMsg m: Busy = m.Busy; break;
            case ReadyStateMsg m: Ready = m.Ready; break;
            case IdeasMsg m:
                (Ideas, IdeasSeq) = (m, _log.Count > 0 ? _log[^1].Seq : 0);
                break;
            case HeldMsg m: Holder = m.SeatId; break;
            case GateMsg m:
                Gates.RemoveAll(g => g.Id == m.Gate.Id);
                Gates.Add(m.Gate);
                break;
            case GateDoneMsg m: Gates.RemoveAll(g => g.Id == m.Id); break;
            case ErrorMsg m: Failed?.Invoke(m.Text); break;
            case TimerMsg m: Timer?.Invoke(m.Title, m.Seconds); break;
            case BallotsMsg m: Ballots = m; break;
            case PointedMsg m: Pointed?.Invoke(m.Name, m.At); break;
        }
        Changed?.Invoke();
    }

    /// <summary>掉线时操作会丢失，直接告诉用户。</summary>
    public void Act(GuestMsg m)
    {
        if (Status != GuestStatus.Playing) throw new CocException("与房主的连接已断开，正在重连");
        Send(m);
    }
    public void Sit(string seatId, Character? character) => Send(new SitMsg(seatId, character is null ? null : character with { Settled = null }));
    public void Spectate() => Send(new SpectateMsg());
    public void SetStance(Stance? stance) => Act(new ReadyMsg(stance));
    public void DropIdeas()
    {
        Ideas = Ideas with { Items = [] };
        Changed?.Invoke();
    }
    public void Answer(string id, bool ok)
    {
        Act(new AnswerMsg(id, ok));
        Gates.RemoveAll(g => g.Id == id);
        Changed?.Invoke();
    }

    private async void Send(GuestMsg m)
    {
        if (_ws is not { } ws) return;
        var data = Encoding.UTF8.GetBytes(Json.Write(m));
        await _sending.WaitAsync();
        try
        {
            if (ws.State == WebSocketState.Open) await ws.SendAsync(data, WebSocketMessageType.Text, true, _closed.Token);
        }
        catch (Exception e) when (e is WebSocketException or IOException or OperationCanceledException or ObjectDisposedException or InvalidOperationException)
        {
            // 断线由读取循环处理
        }
        finally
        {
            _sending.Release();
        }
    }

    public void Dispose()
    {
        _closed.Cancel();
        _ws?.Abort();
    }
}
