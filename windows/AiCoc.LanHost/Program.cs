using System.Collections.Concurrent;
using System.Net;
using System.Text;
using System.Text.Json;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using AiCoc.Tests;

// 真机联调用：用 Windows 核心开一个房间，并在本机提供模拟的模型接口。
// 用法：dotnet AiCoc.LanHost.dll <数据目录> [控制端口=38990] [房间端口=38917] [规则=Coc7]
//   GET  /state    房间码、座位、日志、模型接口收到的请求
//   GET  /advance  房主让 KP 推进
//   POST /act/动作名  以 KP 身份执行一个动作，正文为 JSON 参数
//                  另有 start_vote、start_timer、cast 三个只给联调用
//   GET  /close    关闭房间        GET /open  重新开房
//   GET  /backup   导出全部备份    POST /import  导入备份
//   POST /v1/chat/completions、GET /v1/models  模拟的 OpenAI 兼容接口

var dir = Path.GetFullPath(args[0]);
var control = args.Length > 1 ? int.Parse(args[1]) : 38990;
var roomPort = args.Length > 2 ? int.Parse(args[2]) : 38917;
var rules = args.Length > 3 ? Enum.Parse<RuleSystem>(args[3], true) : RuleSystem.Coc7;
Directory.CreateDirectory(dir);

var pump = new Pump();
SynchronizationContext.SetSynchronizationContext(pump);

HostTable? live = null;
var custom = rules == RuleSystem.Custom;
var sample = SampleSet.Load(custom ? RuleSystem.Coc7 : rules);
using var store = new Store(Path.Combine(dir, "host.db"));
store.InstallSamples(rules);
store.InstallTables();
store.Save(new LlmProfile { Id = "mock", Name = "模拟", BaseUrl = "http://mock/v1", Model = "mock-1" });
var secrets = new MemorySecrets();
var services = new Services(store, secrets, new LlmClient(new MockLlm((r, _) => Script(r)), secrets));
var cards = custom ? [.. new[] { "许灯", "阿树" }.Select(store.Book("sample-rules")!.Sheet!.NewCard)] : sample.Characters;
if (custom)
    foreach (var c in cards) store.Save(c);
if (store.Game("lan") is null)
    store.Save(new Game
    {
        Id = "lan", System = rules, Title = "联机测试", ModuleId = custom ? null : sample.Module.Id, BookIds = custom ? ["sample-rules"] : [], TableIds = ["sample-poker"], CreatedAt = Store.Now,
        Seats =
        [
            new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai },
            new() { Id = "p1", Name = "房主", Character = cards[0] },
            new() { Id = "p2", Name = "空位", Control = Control.Remote },
        ],
    });
using var table = new HostTable(services, "lan");
live = table;
table.OpenRoom(roomPort);
table.Changed += () =>
{
    foreach (var j in table.Joins.ToList()) j.Reply(true);
    // 房主自己的检定直接掷骰；加入者的由对方决定
    foreach (var g in table.Gates.ToList()) table.Answer(g.Id, g.Kind == GateKind.Roll);
};

var seen = new List<object>();
var http = new HttpListener();
http.Prefixes.Add($"http://127.0.0.1:{control}/");
http.Start();
Console.WriteLine($"ready control={control} room={table.RoomPort} code={table.RoomSave!.Code}");
_ = Task.Run(async () =>
{
    while (true)
    {
        var c = await http.GetContextAsync();
        _ = Task.Run(async () =>
        {
            try
            {
                await Handle(c);
            }
            catch (Exception e)
            {
                Console.WriteLine($"{c.Request.Url!.AbsolutePath}: {e.Message}");
                try
                {
                    c.Response.StatusCode = 500;
                    c.Response.Close();
                }
                catch (InvalidOperationException)
                {
                    c.Response.Abort();
                }
            }
        });
    }
});
pump.Loop();

async Task Handle(HttpListenerContext c)
{
    var path = c.Request.Url!.AbsolutePath;
    using var ms = new MemoryStream();
    await c.Request.InputStream.CopyToAsync(ms);
    var body = ms.ToArray();
    switch (path)
    {
        case "/v1/models":
        case "/v1/chat/completions":
        {
            var r = new Seen(path, c.Request.Headers.ToString() ?? "", Encoding.UTF8.GetString(body));
            var reply = body.Length == 0 ? new Reply(Raw: """{"data":[{"id":"mock-1"},{"id":"mock-2"}]}""") : Script(r);
            lock (seen) seen.Add(new { path, auth = c.Request.Headers["Authorization"], bytes = body.Length });
            var data = Encoding.UTF8.GetBytes(reply.Raw ?? MockLlm.Sse(path, reply));
            c.Response.ContentType = reply.Raw is null ? "text/event-stream" : "application/json";
            c.Response.SendChunked = true;
            // 慢慢吐字，才能看出界面是不是逐字显示
            foreach (var part in reply.Raw is null ? data.Chunk(90) : [data])
            {
                await c.Response.OutputStream.WriteAsync(part);
                await c.Response.OutputStream.FlushAsync();
                if (reply.Raw is null) await Task.Delay(60);
            }
            c.Response.Close();
            break;
        }
        case "/state":
            await Write(c, await pump.Call(() => Task.FromResult(JsonSerializer.SerializeToUtf8Bytes(new
            {
                code = table.RoomSave?.Code, busy = table.Busy, joins = table.Joins.Count,
                seats = table.Session.State.Seats.Select(s => new { s.Id, name = s.DisplayName, control = s.Control.ToString(), online = table.Room?.Online(s.Id) }),
                log = table.Session.Log.Select(e => JsonSerializer.SerializeToNode(e, AiCoc.Core.Json.Options)),
                requests = Requests(),
            }, new JsonSerializerOptions(AiCoc.Core.Json.Options) { WriteIndented = true }))));
            break;
        case "/advance": await Do(c, table.Advance); break;
        case var p when p.StartsWith("/act/", StringComparison.Ordinal):
            await Write(c, Encoding.UTF8.GetBytes(await pump.Call(() => Act(p[5..], (System.Text.Json.Nodes.JsonObject)System.Text.Json.Nodes.JsonNode.Parse(body)!))));
            break;
        case "/close": await Do(c, table.CloseRoom); break;
        case "/open":
            await Do(c, () =>
            {
                table.OpenRoom(roomPort);
                return Task.CompletedTask;
            });
            break;
        case "/backup": await Write(c, Backup.Export(store)); break;
        case "/import": await Write(c, JsonSerializer.SerializeToUtf8Bytes(Backup.Import(store, body), AiCoc.Core.Json.Options)); break;
        default:
            c.Response.StatusCode = 404;
            c.Response.Close();
            break;
    }
}

async Task<string> Act(string name, System.Text.Json.Nodes.JsonObject a)
{
    switch (name)
    {
        case "start_vote": await table.StartVote((string)a["title"]!, [.. a["options"]!.AsArray().Select(x => (string)x!)]); break;
        case "start_timer": table.StartTimer((string)a["title"]!, (int)a["seconds"]!); break;
        case "cast": await table.Cast((string)a["seat"]!, table.Session.State.Vote!.VoteId, (int)a["option"]!); break;
        default: return await table.Session.Act(name, a);
    }
    return "ok";
}

object[] Requests()
{
    lock (seen) return [.. seen];
}

async Task Do(HttpListenerContext c, Func<Task> act)
{
    await pump.Call(async () =>
    {
        await act();
        return 0;
    });
    await Write(c, "ok"u8.ToArray());
}

static async Task Write(HttpListenerContext c, byte[] data)
{
    c.Response.ContentLength64 = data.Length;
    await c.Response.OutputStream.WriteAsync(data);
    c.Response.Close();
}

Reply Script(Seen r)
{
    var messages = r.Json["messages"]!.AsArray();
    var system = (string)messages[0]!["content"]!;
    if (system.Contains("连接测试")) return new(Calls: [("roll_dice", """{"expr":"1D6"}""")]);
    if ((string)messages[^1]!["role"]! == "tool") return new("木板在脚下发出一声脆响，随即归于寂静。雾气从缝隙里渗上来，带着**铁锈**和海藻的味道。你听见远处有人在敲钟，一下，又一下。\n\n你要怎么做？");
    if (rules != RuleSystem.Coc7)
        return new("门在你身后合上。", [("set_scene", """{"title":"旧仓库","time":"深夜","description":"只有一盏灯亮着。"}"""), .. live!.Session.State.Seats.Where(x => x.Character is not null).Select(x => ("request_check", $$"""{"character":"{{x.DisplayName}}","name":"{{(custom ? "身手" : "察觉")}}"{{(custom ? "" : rules == RuleSystem.Dnd5e ? ",\"dc\":13" : ",\"dv\":13")}}}"""))]);
    return new("你踏上栈桥，潮水在木桩之间低声翻涌。", [("set_scene", """{"title":"白礁码头","time":"1925年10月17日 傍晚","description":"浓雾，无人迎接。"}"""), .. sample.Characters.Take(2).Select(x => ("request_check", $$"""{"investigator":"{{x.Name}}","skill":"侦查"}"""))]);
}

internal sealed class Pump : SynchronizationContext
{
    private readonly BlockingCollection<(SendOrPostCallback Run, object? State)> _queue = [];
    public override void Post(SendOrPostCallback d, object? state) => _queue.Add((d, state));

    public Task<T> Call<T>(Func<Task<T>> act)
    {
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        Post(async _ =>
        {
            try
            {
                done.SetResult(await act());
            }
            catch (Exception e)
            {
                done.SetException(e);
            }
        }, null);
        return done.Task;
    }

    public void Loop()
    {
        foreach (var (run, state) in _queue.GetConsumingEnumerable()) run(state);
    }
}
