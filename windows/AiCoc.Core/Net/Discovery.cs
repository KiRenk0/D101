using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using AiCoc.Core.Engine;

namespace AiCoc.Core.Net;

public sealed record DiscoveredRoom(string Host, int Port, string Title, RuleSystem System, int Seated, int Open, long SeenAt)
{
    public string Key => $"{Host}:{Port}";
}

public sealed record BeaconInfo(string Title, RuleSystem System, int Port, int Seated, int Open);

internal sealed record BeaconPacket(
    [property: JsonPropertyName("app")] string App,
    [property: JsonPropertyName("v")] int V,
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("title")] string Title,
    [property: JsonPropertyName("system")] string System,
    [property: JsonPropertyName("port")] int Port,
    [property: JsonPropertyName("seated")] int Seated,
    [property: JsonPropertyName("open")] int Open);

public static class Discovery
{
    public const int DefaultPort = 38918;
    internal const string AppTag = "d101";

    internal static string SystemTag(RuleSystem s) => s switch
    {
        RuleSystem.Dnd5e => "dnd5e",
        RuleSystem.Cpred => "cpred",
        RuleSystem.Custom => "custom",
        _ => "coc7",
    };

    internal static RuleSystem ParseSystem(string? s) => s switch
    {
        "dnd5e" => RuleSystem.Dnd5e,
        "cpred" => RuleSystem.Cpred,
        "custom" => RuleSystem.Custom,
        _ => RuleSystem.Coc7,
    };
}

/// <summary>局域网房间广播信标。只发送标题、规则、端口和人数，绝不包含房间码。</summary>
public sealed class RoomBeacon : IDisposable
{
    private readonly Func<BeaconInfo?> _info;
    private readonly int _discoveryPort;
    private readonly TimeSpan _interval;
    private readonly string[] _extraTargets;
    private readonly string _id = Guid.NewGuid().ToString("N");
    private readonly CancellationTokenSource _stop = new();
    private readonly Task _loop;

    public RoomBeacon(Func<BeaconInfo?> info, int discoveryPort = Discovery.DefaultPort, TimeSpan? interval = null, IEnumerable<string>? extraTargets = null)
    {
        _info = info;
        _discoveryPort = discoveryPort;
        _interval = interval ?? TimeSpan.FromMilliseconds(1500);
        _extraTargets = extraTargets?.ToArray() ?? [];
        _loop = Task.Run(Run);
    }

    private async Task Run()
    {
        using var udp = new UdpClient();
        udp.EnableBroadcast = true;
        while (!_stop.IsCancellationRequested)
        {
            try
            {
                if (_info() is { Port: > 0 and < 65536 } info)
                {
                    var packet = new BeaconPacket(
                        Discovery.AppTag,
                        GuestMsg.Version,
                        _id,
                        info.Title.Length > 60 ? info.Title[..60] : info.Title,
                        Discovery.SystemTag(info.System),
                        info.Port,
                        Math.Max(0, info.Seated),
                        Math.Max(0, info.Open));
                    var bytes = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(packet, Json.Options));
                    foreach (var target in Targets())
                    {
                        try
                        {
                            await udp.SendAsync(bytes, bytes.Length, target);
                        }
                        catch (Exception e) when (e is SocketException or ObjectDisposedException or IOException)
                        {
                        }
                    }
                }
            }
            catch (Exception e) when (e is SocketException or ObjectDisposedException or IOException or InvalidOperationException)
            {
            }
            try
            {
                await Task.Delay(_interval, _stop.Token);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    private List<IPEndPoint> Targets()
    {
        var list = new List<IPEndPoint>();
        var seen = new HashSet<string>();
        void Add(IPAddress addr)
        {
            var s = addr.ToString();
            if (seen.Add(s)) list.Add(new(addr, _discoveryPort));
        }
        if (_extraTargets.Length == 0)
        {
            Add(IPAddress.Broadcast);
            try
            {
                foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    foreach (var u in ni.GetIPProperties().UnicastAddresses)
                    {
                        if (u.Address.AddressFamily != AddressFamily.InterNetwork || u.IPv4Mask is null) continue;
                        var ip = u.Address.GetAddressBytes();
                        var mask = u.IPv4Mask.GetAddressBytes();
                        if (ip is [127, ..] or [169, 254, ..]) continue;
                        var bcast = new byte[4];
                        for (var i = 0; i < 4; i++) bcast[i] = (byte)(ip[i] | ~mask[i]);
                        Add(new(bcast));
                    }
                }
            }
            catch (NetworkInformationException)
            {
            }
        }
        foreach (var raw in _extraTargets)
        {
            if (IPAddress.TryParse(raw, out var addr)) Add(addr);
        }
        return list;
    }

    public void Dispose()
    {
        _stop.Cancel();
        _stop.Dispose();
    }
}

/// <summary>局域网房间扫描器。以数据包源地址作为房主地址，过期自动移除。</summary>
public sealed class RoomScanner : IDisposable
{
    private readonly Action<List<DiscoveredRoom>> _changed;
    private readonly SynchronizationContext? _context = SynchronizationContext.Current;
    private readonly int _discoveryPort;
    private readonly long _timeoutMs;
    private readonly CancellationTokenSource _stop = new();
    private readonly Dictionary<string, DiscoveredRoom> _rooms = [];
    private UdpClient? _udp;

    public RoomScanner(Action<List<DiscoveredRoom>> onChanged, int discoveryPort = Discovery.DefaultPort, long timeoutMs = 6000)
    {
        _changed = onChanged;
        _discoveryPort = discoveryPort;
        _timeoutMs = timeoutMs;
        try
        {
            var udp = new UdpClient();
            udp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            udp.Client.Bind(new IPEndPoint(IPAddress.Any, _discoveryPort));
            _udp = udp;
            _ = Task.Run(Listen);
            _ = Task.Run(Sweep);
        }
        catch (SocketException)
        {
            _udp?.Dispose();
            _udp = null;
        }
    }

    private void Raise(List<DiscoveredRoom> snapshot)
    {
        if (_context is null || _context == SynchronizationContext.Current) _changed(snapshot);
        else _context.Post(_ => _changed(snapshot), null);
    }

    private List<DiscoveredRoom> SnapshotLocked() => [.. _rooms.Values.OrderBy(r => r.Title).ThenBy(r => r.Host)];

    private async Task Listen()
    {
        if (_udp is not { } udp) return;
        while (!_stop.IsCancellationRequested)
        {
            try
            {
                var res = await udp.ReceiveAsync(_stop.Token);
                var text = Encoding.UTF8.GetString(res.Buffer);
                if (text.Length > 2048) continue;
                var pkt = JsonSerializer.Deserialize<BeaconPacket>(text, Json.Options);
                if (pkt is not { App: Discovery.AppTag, V: GuestMsg.Version, Port: > 0 and < 65536 } || string.IsNullOrWhiteSpace(pkt.Title)) continue;
                var addr = res.RemoteEndPoint.Address;
                if (addr.IsIPv4MappedToIPv6) addr = addr.MapToIPv4();
                var host = addr.ToString();
                var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                var room = new DiscoveredRoom(host, pkt.Port, pkt.Title.Trim().Length > 60 ? pkt.Title.Trim()[..60] : pkt.Title.Trim(), Discovery.ParseSystem(pkt.System), Math.Max(0, pkt.Seated), Math.Max(0, pkt.Open), now);
                var key = string.IsNullOrWhiteSpace(pkt.Id) ? room.Key : $"{host}:{pkt.Port}:{pkt.Id}";
                List<DiscoveredRoom>? snap = null;
                lock (_rooms)
                {
                    var had = _rooms.TryGetValue(key, out var old);
                    _rooms[key] = room;
                    if (!had || old!.Title != room.Title || old.System != room.System || old.Seated != room.Seated || old.Open != room.Open)
                        snap = SnapshotLocked();
                }
                if (snap is not null) Raise(snap);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception e) when (e is JsonException or SocketException or ObjectDisposedException or NotSupportedException)
            {
            }
        }
    }

    private async Task Sweep()
    {
        while (!_stop.IsCancellationRequested)
        {
            try
            {
                await Task.Delay(1000, _stop.Token);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            List<DiscoveredRoom>? snap = null;
            lock (_rooms)
            {
                var dead = _rooms.Where(kv => now - kv.Value.SeenAt > _timeoutMs).Select(kv => kv.Key).ToList();
                if (dead.Count > 0)
                {
                    foreach (var k in dead) _rooms.Remove(k);
                    snap = SnapshotLocked();
                }
            }
            if (snap is not null) Raise(snap);
        }
    }

    public void Dispose()
    {
        _stop.Cancel();
        _udp?.Dispose();
        _udp = null;
        _stop.Dispose();
    }
}
