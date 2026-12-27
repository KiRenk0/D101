using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Data;
using AiCoc.Core.Engine;
using AiCoc.Core.Llm;
using AiCoc.Core.Net;
using AiCoc.Core.Play;
using Xunit;

namespace AiCoc.Tests;

/// <summary>0.14：点名、沉默、插话、让过和开桌约定。</summary>
public class BanterTests
{
    private static Seat At(string id, string name, Control c = Control.Ai) => new() { Id = id, Name = id, Control = c, Character = Character.Create(name) };

    private static (Services S, HostTable T) Open(MockLlm mock, Pace? pace, bool manual, params Seat[] seats)
    {
        var s = new Services(new(":memory:"), new MemorySecrets(), new(mock, new MemorySecrets()) { RetryDelay = TimeSpan.Zero });
        s.Store.Save(new LlmProfile { Id = "x", BaseUrl = "http://mock", Model = "m" });
        s.SetPrefs(new() { ManualRoll = manual });
        s.Store.Save(new Game { Id = "g", Title = "雨夜诊所", Pace = pace, Seats = [new() { Id = Seat.KpId, Name = "KP", Control = Control.Ai }, .. seats] });
        return (s, new(s, "g"));
    }

    private static bool IsMate(Seen r) => r.Json["messages"]![0]!["content"]!.ToString().Contains("跑团里扮演调查员");
    private static string Last(Seen r) => r.Json["messages"]!.AsArray()[^1]!["content"]!.ToString();
    private static string[] Said(HostTable t) => [.. t.Session.State.Events.OfType<MessageEvent>().Select(e => e.Text)];

    [Fact]
    public Task OnlyTheCalledMateAnswers() => Pump.Run(async () =>
    {
        var mock = new MockLlm((r, _) => new(IsMate(r) ? r.Json["messages"]![0]!["content"]!.ToString().Contains("扮演调查员 周岚") ? "周岚应声。" : "长风应声。" : "雨还在下。"));
        var (_, t) = Open(mock, null, false, At("p1", "林默", Control.Local), At("p2", "周岚"), At("p3", "顾长风"));
        using (t)
        {
            await t.Advance();
            await t.Say("p1", Channel.Say, "长风，你去看后门。", false);
            Assert.Equal(["雨还在下。", "长风，你去看后门。", "长风应声。", "雨还在下。"], Said(t));
            Assert.DoesNotContain("可以不说话", mock.Requests.Last(IsMate).Body);
            // 私下告诉主持人的话，队友听不到，不算点名
            mock.Requests.Clear();
            await t.Say("p1", Channel.Action, "我怀疑周岚拿了账本", true);
            Assert.Contains("可以不说话", mock.Requests.Single(IsMate).Body);
        }
    });

    [Fact]
    public Task MatesMayStaySilentAndPaceDecidesHowMany() => Pump.Run(async () =>
    {
        foreach (var (pace, asked) in new[] { (PaceMates.Quiet, 0), (PaceMates.Normal, 1), (PaceMates.Lively, 2) })
        {
            var drafts = new List<string>();
            var mock = new MockLlm((r, _) => new(IsMate(r) ? "【沉默】" : "医生摇了摇头。"));
            var (_, t) = Open(mock, new() { Mates = pace, Length = PaceLength.Short }, false, At("p1", "林默", Control.Local), At("p2", "周岚"), At("p3", "顾长风"));
            using (t)
            {
                t.Changed += () => { if (t.Draft is { } d) drafts.Add(d.Text); };
                await t.Advance();
                await t.Say("p1", Channel.Say, "沈医生，账本在哪里？", false);
                Assert.Equal(asked, mock.Requests.Count(IsMate));
                Assert.Equal(["医生摇了摇头。", "沈医生，账本在哪里？", "医生摇了摇头。"], Said(t));
                Assert.DoesNotContain(drafts, d => d.Contains('沉') || d.Contains('【'));
                Assert.Contains("每次大约 50–120 字", mock.Requests[0].Body);
                Assert.Equal(pace == PaceMates.Normal ? """{"length":"short"}""" : $$"""{"length":"short","mates":"{{pace.ToString().ToLowerInvariant()}}"}""", Json.Write(t.Game.Pace));
            }
        }
    });

    [Fact]
    public Task HoldStopsBeforeTheNextActionAndKeepsRolledDice() => Pump.Run(async () =>
    {
        var kp = 0;
        var mock = new MockLlm((r, _) => ++kp switch
        {
            1 => new("你贴着墙。", [("request_check", """{"investigator":"林默","skill":"潜行"}"""), ("set_scene", """{"title":"药房","description":"门开了"}""")]),
            _ => new("门仍然关着。"),
        });
        var (_, t) = Open(mock, null, true, At("p1", "林默", Control.Local));
        using (t)
        {
            var turn = t.Advance();
            await Pump.Until(() => t.Gates.Count > 0, "等待掷骰");
            // 正在等掷骰时喊停：这一骰照常掷完，后面的开门不再发生
            await t.Hold("p1", true);
            Assert.True(t.Busy);
            await t.Say("p1", Channel.Say, "先别开门！", false);
            Assert.Equal(1, kp);
            t.Answer(t.Gates[0].Id, true);
            while (!turn.IsCompleted)
            {
                if (t.Gates.Count > 0) t.Answer(t.Gates[0].Id, t.Gates[0].Kind == GateKind.Roll);
                await Task.Delay(5);
            }
            await turn;
            Assert.Equal(["你贴着墙。", "先别开门！", "门仍然关着。"], Said(t));
            Assert.Single(t.Session.State.Events.OfType<CheckEvent>().Select(e => e.CheckId).Distinct());
            Assert.Null(t.Session.State.Scene);
            Assert.Contains("林默插话了", Last(mock.Requests[^1]));
            Assert.Null(t.Holder);
        }
    });

    [Fact]
    public Task HoldCutsNarrationThenResumes() => Pump.Run(async () =>
    {
        var kp = 0;
        var mock = new MockLlm((_, _) => ++kp == 1 ? new("你走向后门，" + string.Concat(Enumerable.Repeat("雨声很大。", 300)), DelayMs: 15) : new("接着讲。"));
        var (_, t) = Open(mock, null, false, At("p1", "林默", Control.Local), At("p2", "周岚", Control.Local));
        using (t)
        {
            var turn = t.Advance();
            await Pump.Until(() => t.Draft is { Text.Length: > 20 }, "开始叙述");
            await t.Hold("p1", true);
            await turn;
            Assert.False(t.Busy);
            Assert.Null(t.LastError);
            Assert.Equal("p1", t.Holder);
            var cut = Assert.Single(Said(t));
            Assert.StartsWith("你走向后门", cut);
            Assert.True(cut.Length < 1400);
            // 同一时间只听一个人说
            Assert.Contains("林默", (await Assert.ThrowsAsync<CocException>(() => t.Hold("p2", true))).Message);
            // 收回后从停下的地方接着讲
            await t.Hold("p1", false);
            Assert.Equal([cut, "接着讲。"], Said(t));
            Assert.Contains("从停下的地方接着讲", Last(mock.Requests[^1]));
            // 两名真人时，没喊停就只记录，不自动推进
            await t.Say("p2", Channel.Say, "我看看窗外", false);
            Assert.Equal(2, kp);
        }
    });

    [Fact]
    public Task HoldDuringRetryStillResumes() => Pump.Run(async () =>
    {
        var kp = 0;
        var mock = new MockLlm((_, _) => ++kp switch { 1 => new(Status: 400), 2 => new(string.Concat(Enumerable.Repeat("雨声很大。", 300)), DelayMs: 15), _ => new("接着讲。") });
        var (_, t) = Open(mock, null, false, At("p1", "林默", Control.Local));
        using (t)
        {
            await Assert.ThrowsAnyAsync<LlmException>(t.Advance);
            var again = t.Retry();
            await Pump.Until(() => t.Draft is { Text.Length: > 20 }, "重试后开始叙述");
            await t.Hold("p1", true);
            await t.Say("p1", Channel.Say, "等一下", false);
            await again;
            await Pump.Until(() => !t.Busy, "说完后接着讲");
            Assert.Equal("接着讲。", Said(t)[^1]);
            Assert.Contains("林默插话了", Last(mock.Requests[^1]));
        }
    });

    [Fact]
    public Task StancesAndInvitesTravelOverTheNetwork() => Pump.Run(async () =>
    {
        var mock = new MockLlm((_, _) => new("好。"));
        var (_, t) = Open(mock, null, false, At("p1", "林默", Control.Local), new Seat { Id = "p2", Name = "空位", Control = Control.Remote });
        using (t)
        {
            t.OpenRoom(0);
            using var g = new RoomGuest(new("127.0.0.1", t.RoomPort, t.RoomSave!.Code, "小李"), TimeSpan.FromMilliseconds(20));
            await Pump.Until(() => t.Joins.Count > 0, "加入请求");
            t.Joins[0].Reply(true);
            await Pump.Until(() => g.Status == GuestStatus.Lobby, "大厅");
            g.Sit("p2", Character.Create("周岚"));
            await Pump.Until(() => g.Status == GuestStatus.Playing, "入座");

            // 还要补充的人没说完之前，不会自动推进
            await t.SetStance("p1", Stance.Done);
            g.SetStance(Stance.More);
            await Pump.Until(() => t.Stances.GetValueOrDefault("p2") == Stance.More, "还要补充");
            Assert.Empty(mock.Requests);
            Assert.Equal(["p1"], t.ReadySeats);
            g.SetStance(Stance.Pass);
            await Pump.Until(() => mock.Requests.Count == 1 && !t.Busy, "全员表态后推进");
            Assert.Contains("周岚这轮选择让过", Last(mock.Requests[0]));
            await Pump.Until(() => g.Ready.Count == 0, "清空表态");

            // 加入者请主持人问问别人；记录里没有这件事
            var before = t.Session.Log.Count;
            g.Act(new InviteMsg("p1"));
            g.Act(new HoldMsg(true));
            await Pump.Until(() => t.Holder == "p2" && g.Holder == "p2", "喊等等");
            Assert.Equal(before, t.Session.Log.Count);
            g.Act(new SayMsg(Channel.Say, "我有个想法"));
            await Pump.Until(() => t.Holder is null && g.Holder is null, "说完后放下");
            await t.Advance();
            Assert.Contains("让林默参与进来", Last(mock.Requests[^1]));
            await t.Advance();
            Assert.DoesNotContain("参与进来", Last(mock.Requests[^1]));
        }
    });

    [Fact]
    public Task PlayersCanStillAskOneMateToAct() => Pump.Run(async () =>
    {
        var mock = new MockLlm((r, _) => new(IsMate(r) ? "周岚推了推门。" : "好。"));
        var (_, t) = Open(mock, new() { Mates = PaceMates.Quiet }, false, At("p1", "林默", Control.Local), At("p2", "周岚"));
        using (t)
        {
            await t.Advance();
            await t.MateTurn("p2");
            // 只有这一位行动，主持人等玩家说话再继续
            Assert.Equal(["好。", "周岚推了推门。"], Said(t));
            Assert.Equal(2, mock.Requests.Count);
        }
    });

    [Fact]
    public Task CombatOrderIgnoresCalledNames() => Pump.Run(async () =>
    {
        var mock = new MockLlm((r, _) => new(IsMate(r) ? "应声。" : "刀光一闪。"));
        var (_, t) = Open(mock, null, false, At("p1", "林默", Control.Local), At("p2", "周岚"));
        using (t)
        {
            await t.Session.Act("combat", (JsonObject)JsonNode.Parse("""{"action":"start","npcs":[{"name":"护工","dex":99,"hp":9}]}""")!);
            await t.Say("p1", Channel.Say, "周岚，快躲开！", false);
            Assert.DoesNotContain(mock.Requests, IsMate);
        }
    });
}
