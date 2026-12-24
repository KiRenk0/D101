using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Channels;

namespace AiCoc.Core.Net;

/// <summary>
/// 局域网 WebSocket 服务。只负责收发，不理解游戏内容。
/// 直接基于 TcpListener：系统自带的 HttpListener 监听局域网地址需要管理员权限。
/// </summary>
public sealed class RoomServer : IAsyncDisposable
{
    private const int MaxClients = 16, MaxMessage = 4 * 1024 * 1024, MaxHeader = 8192;

    private sealed class Client(string id)
    {
        public string Id { get; } = id;
        public System.Threading.Channels.Channel<string> Outbox { get; } = System.Threading.Channels.Channel.CreateUnbounded<string>(new() { SingleReader = true });
        public CancellationTokenSource Cts { get; } = new();
    }

    private readonly Dictionary<string, Client> _clients = [];
    private readonly SynchronizationContext? _context = SynchronizationContext.Current;
    private readonly CancellationTokenSource _stop = new();
    private readonly TcpListener _listener;
    private readonly Task _accepting;

    // 事件都在创建者所在的线程上触发
    private readonly Action<string, string> _onConnect;
    private readonly Action<string, string> _onMessage;
    private readonly Action<string> _onDisconnect;

    public int Port { get; }

    public RoomServer(int port, Action<string, string> onConnect, Action<string, string> onMessage, Action<string> onDisconnect)
    {
        (_onConnect, _onMessage, _onDisconnect) = (onConnect, onMessage, onDisconnect);
        _listener = new(IPAddress.Any, port);
        try
        {
            _listener.Start();
        }
        catch (SocketException e)
        {
            throw new CocException(e.SocketErrorCode is SocketError.AddressAlreadyInUse or SocketError.AccessDenied ? $"端口 {port} 已被占用，请换一个" : $"无法打开房间：{e.Message}");
        }
        Port = ((IPEndPoint)_listener.LocalEndpoint).Port;
        _accepting = Task.Run(Accept);
    }

    private void Raise(Action a)
    {
        if (_context is null) a();
        else _context.Post(_ => a(), null);
    }

    public void Send(string clientId, string data)
    {
        lock (_clients)
            if (_clients.TryGetValue(clientId, out var c)) c.Outbox.Writer.TryWrite(data);
    }

    /// <summary>发完已排队的消息后断开。</summary>
    public void Kick(string clientId)
    {
        lock (_clients)
            if (_clients.TryGetValue(clientId, out var c)) c.Outbox.Writer.TryComplete();
    }

    private async Task Accept()
    {
        try
        {
            while (true)
            {
                var tcp = await _listener.AcceptTcpClientAsync(_stop.Token);
                _ = Serve(tcp);
            }
        }
        catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or SocketException)
        {
        }
    }

    private async Task Serve(TcpClient tcp)
    {
        using var _ = tcp;
        Client? client = null;
        try
        {
            tcp.NoDelay = true;
            var stream = tcp.GetStream();
            using (var limit = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token))
            {
                limit.CancelAfter(TimeSpan.FromSeconds(10));
                if (!await Handshake(stream, limit.Token)) return;
            }
            using var ws = WebSocket.CreateFromStream(stream, new WebSocketCreationOptions { IsServer = true, KeepAliveInterval = TimeSpan.FromSeconds(15), KeepAliveTimeout = TimeSpan.FromSeconds(15) });
            client = new(Guid.NewGuid().ToString());
            lock (_clients)
            {
                if (_clients.Count >= MaxClients) return;
                _clients[client.Id] = client;
            }
            using var ct = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token, client.Cts.Token);
            var address = (tcp.Client.RemoteEndPoint as IPEndPoint)?.Address.ToString() ?? "";
            Raise(() => _onConnect(client.Id, address));
            var sending = SendLoop(ws, client, ct.Token);
            await ReceiveLoop(ws, client, ct.Token);
            client.Outbox.Writer.TryComplete();
            await sending;
        }
        catch (Exception e) when (e is OperationCanceledException or IOException or WebSocketException or SocketException or ObjectDisposedException)
        {
        }
        finally
        {
            bool known;
            lock (_clients) known = client is not null && _clients.Remove(client.Id);
            if (known) Raise(() => _onDisconnect(client!.Id));
            client?.Cts.Cancel();
        }
    }

    private static async Task<bool> Handshake(NetworkStream stream, CancellationToken ct)
    {
        var buf = new byte[MaxHeader];
        var n = 0;
        // 逐字节读取，避免多读走后面的数据帧
        while (n < 4 || !buf.AsSpan(n - 4, 4).SequenceEqual("\r\n\r\n"u8))
        {
            if (n == buf.Length || await stream.ReadAsync(buf.AsMemory(n, 1), ct) == 0) return false;
            n++;
        }
        var lines = Encoding.ASCII.GetString(buf, 0, n).Split("\r\n");
        var headers = lines.Skip(1).Select(l => l.Split(':', 2)).Where(p => p.Length == 2).GroupBy(p => p[0].Trim().ToLowerInvariant()).ToDictionary(g => g.Key, g => g.First()[1].Trim());
        if (!lines[0].StartsWith("GET ", StringComparison.Ordinal) || !headers.TryGetValue("sec-websocket-key", out var key) || !headers.GetValueOrDefault("upgrade", "").Equals("websocket", StringComparison.OrdinalIgnoreCase))
        {
            await stream.WriteAsync("HTTP/1.1 426 Upgrade Required\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"u8.ToArray(), ct);
            return false;
        }
        var accept = Convert.ToBase64String(SHA1.HashData(Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
        await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n"), ct);
        return true;
    }

    private static async Task SendLoop(WebSocket ws, Client c, CancellationToken ct)
    {
        try
        {
            await foreach (var m in c.Outbox.Reader.ReadAllAsync(ct)) await ws.SendAsync(Encoding.UTF8.GetBytes(m), WebSocketMessageType.Text, true, ct);
            if (ws.State is WebSocketState.Open or WebSocketState.CloseReceived) await ws.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, null, ct);
            // 对方不配合关闭时不能一直占着连接
            c.Cts.CancelAfter(TimeSpan.FromSeconds(3));
        }
        catch (Exception e) when (e is OperationCanceledException or IOException or WebSocketException or ObjectDisposedException)
        {
            c.Cts.Cancel();
        }
    }

    private async Task ReceiveLoop(WebSocket ws, Client c, CancellationToken ct)
    {
        while (await Socket.ReadText(ws, MaxMessage, ct) is { } text) Raise(() => _onMessage(c.Id, text));
    }

    public async ValueTask DisposeAsync()
    {
        await _stop.CancelAsync();
        _listener.Stop();
        await _accepting.ConfigureAwait(false);
        _listener.Dispose();
    }

    /// <summary>本机可供加入的地址：家用网段在前，Tailscale 其次，虚拟网卡最后。</summary>
    public static List<string> Addresses()
    {
        static int Score(NetworkInterface n, byte[] a)
        {
            var name = $"{n.Name} {n.Description}";
            if (new[] { "vmware", "virtualbox", "vethernet", "wsl", "docker", "hyper-v" }.Any(x => name.Contains(x, StringComparison.OrdinalIgnoreCase))) return 3;
            return a is [192, 168, ..] ? 0 : a is [100, >= 64 and <= 127, ..] ? 1 : 2;
        }
        return [.. NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
            .SelectMany(n => n.GetIPProperties().UnicastAddresses.Where(u => u.Address.AddressFamily == AddressFamily.InterNetwork).Select(u => (u.Address, Score: Score(n, u.Address.GetAddressBytes()))))
            .Where(x => x.Address.GetAddressBytes() is not [169, 254, ..] and not [127, ..])
            .OrderBy(x => x.Score).Select(x => x.Address.ToString()).Distinct()];
    }
}

internal static class Socket
{
    /// <summary>读取一条完整的文字消息；连接关闭时返回 null。</summary>
    public static async Task<string?> ReadText(WebSocket ws, int max, CancellationToken ct)
    {
        using var ms = new MemoryStream();
        var buf = new byte[16384];
        while (true)
        {
            var r = await ws.ReceiveAsync(buf.AsMemory(), ct);
            if (r.MessageType == WebSocketMessageType.Close) return null;
            ms.Write(buf, 0, r.Count);
            if (ms.Length > max) throw new WebSocketException("消息过大");
            if (!r.EndOfMessage) continue;
            if (r.MessageType == WebSocketMessageType.Text) return Encoding.UTF8.GetString(ms.GetBuffer(), 0, (int)ms.Length);
            ms.SetLength(0);
        }
    }
}
