using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using AiCoc.Core;
using AiCoc.Core.Llm;
using Xunit;

namespace AiCoc.Tests;

public class LlmTests
{
    private static readonly ToolDef[] Tools = [new("roll_dice", "掷骰", JsonDocument.Parse("""{"type":"object","properties":{"expr":{"type":"string"}},"additionalProperties":false}""").RootElement)];
    private static readonly ChatMessage[] Hello = [new UserMessage("你好")];

    private static LlmProfile Profile(ProviderKind kind, ToolMode mode = ToolMode.Native) =>
        new() { Id = "x", Kind = kind, BaseUrl = "http://mock", Model = "m1", MaxTokens = 1000, ToolMode = mode, HasKey = true };

    private static LlmClient Client(MockLlm mock)
    {
        var secrets = new MemorySecrets();
        secrets.Set("llm-x", "TESTKEY");
        return new(mock, secrets) { RetryDelay = TimeSpan.FromMilliseconds(1) };
    }

    public static TheoryData<ProviderKind> Kinds => [ProviderKind.Openai, ProviderKind.Anthropic, ProviderKind.Gemini];

    [Theory, MemberData(nameof(Kinds))]
    public async Task StreamsAndRoundTripsTools(ProviderKind kind)
    {
        var mock = new MockLlm((_, n) => n == 1
            ? new("先掷个骰子。", [("roll_dice", """{"expr":"1D6"}"""), ("roll_dice", """{"expr":"1D8"}""")], "想")
            : new("结果是四点。"));
        var client = Client(mock);
        var shown = new List<string>();
        var r1 = await client.Chat(Profile(kind), new("系统", Hello, Tools), shown.Add);
        Assert.True(shown.Count > 1);
        Assert.Equal("先掷个骰子。", string.Concat(shown));
        Assert.Equal((r1.Text, r1.Stop), ("先掷个骰子。", StopReason.Tool));
        Assert.Equal(["1D6", "1D8"], r1.ToolCalls.Select(c => (string)c.Args["expr"]!));

        ChatMessage[] next = [.. Hello, new AssistantMessage(r1.Text, r1.ToolCalls, r1.Native), .. r1.ToolCalls.Select(c => new ToolMessage(c.Id, c.Name, "4"))];
        var r2 = await client.Chat(Profile(kind), new("系统", next, Tools));
        Assert.Equal(("结果是四点。", StopReason.End, 0), (r2.Text, r2.Stop, r2.ToolCalls.Count));

        var (a, b) = (mock.Requests[0], mock.Requests[1]);
        Assert.Contains("TESTKEY", a.Headers);
        Assert.DoesNotContain("TESTKEY", a.Path + a.Body);
        Assert.DoesNotContain("temperature", a.Body);
        // 思考内容与签名必须原样带回
        Assert.Contains(kind == ProviderKind.Openai ? "\"reasoning_content\":\"想\"" : "SIG", b.Body);
        if (kind == ProviderKind.Anthropic)
        {
            var messages = b.Json["messages"]!.AsArray();
            Assert.Equal(["user", "assistant", "user"], messages.Select(m => (string)m!["role"]!));
            Assert.Equal(["tool_result", "tool_result"], messages[2]!["content"]!.AsArray().Select(m => (string)m!["type"]!));
        }
        if (kind == ProviderKind.Gemini) Assert.DoesNotContain("additionalProperties", a.Body);
    }

    [Theory, MemberData(nameof(Kinds))]
    public async Task DropsNativeContentAfterModelChange(ProviderKind kind)
    {
        var mock = new MockLlm((_, _) => new("ok"));
        var native = new NativeContent(kind, "别的模型", new JsonArray(new JsonObject { ["signature"] = "SIG" }));
        await Client(mock).Chat(Profile(kind), new("", [.. Hello, new AssistantMessage("前文", null, native), .. Hello]));
        Assert.DoesNotContain("SIG", mock.Requests[0].Body);
        Assert.Contains("前文", mock.Requests[0].Body);
    }

    [Theory, MemberData(nameof(Kinds))]
    public async Task JsonModeHidesToolBlocks(ProviderKind kind)
    {
        var mock = new MockLlm((_, _) => new("请稍等。\n```tool\n{\"name\":\"roll_dice\",\"arguments\":{\"expr\":\"1D6\"}}\n```"));
        var shown = "";
        var r = await Client(mock).Chat(Profile(kind, ToolMode.Json), new("s", Hello, Tools), t => shown += t);
        Assert.Equal(("请稍等。", "请稍等。", StopReason.Tool), (shown.Trim(), r.Text, r.Stop));
        Assert.Equal("1D6", (string)Assert.Single(r.ToolCalls).Args["expr"]!);
        Assert.Null(mock.Requests[0].Json["tools"]);
    }

    [Theory, MemberData(nameof(Kinds))]
    public async Task RetriesOnlyWhenSafe(ProviderKind kind)
    {
        var flaky = new MockLlm((_, n) => n < 3 ? new(Status: n == 1 ? 503 : 429) : new("好了"));
        Assert.Equal("好了", (await Client(flaky).Chat(Profile(kind), new("", Hello))).Text);

        var denied = new MockLlm((_, _) => new(Status: 401));
        var e = await Assert.ThrowsAsync<LlmException>(() => Client(denied).Chat(Profile(kind), new("", Hello)));
        Assert.Equal(LlmErrorKind.Auth, e.Kind);
        Assert.DoesNotContain("abcdefghijkl", e.Message);
        Assert.Single(denied.Requests);

        // 已显示文字后中途报错，重来会重复，所以不重试
        var broken = new MockLlm((_, _) => new("半截", MidError: true));
        e = await Assert.ThrowsAsync<LlmException>(() => Client(broken).Chat(Profile(kind), new("", Hello)));
        Assert.Equal(LlmErrorKind.Server, e.Kind);
        Assert.Single(broken.Requests);
    }

    [Theory, MemberData(nameof(Kinds))]
    public async Task CanBeStopped(ProviderKind kind)
    {
        using var cts = new CancellationTokenSource();
        var mock = new MockLlm((_, _) => new(string.Concat(Enumerable.Repeat("很长的文字", 50)), DelayMs: 1));
        var e = await Assert.ThrowsAsync<LlmException>(() => Client(mock).Chat(Profile(kind), new("", Hello), _ => cts.Cancel(), cts.Token));
        Assert.Equal(LlmErrorKind.Aborted, e.Kind);
        Assert.Single(mock.Requests);
    }

    [Fact]
    public async Task ExplainsWrongAddresses()
    {
        async Task<string> Fail(Reply r) => (await Assert.ThrowsAsync<LlmException>(() => Client(new MockLlm((_, _) => r)).Chat(Profile(ProviderKind.Openai), new("", Hello)))).Message;
        Assert.Contains("请检查接口地址", await Fail(new(Raw: "<!doctype html><html></html>")));
        Assert.Contains("跳转", await Fail(new(Raw: "", Status: 302)));
        var noKey = new LlmClient(new MockLlm((_, _) => new("x")), new MemorySecrets());
        Assert.Contains("重新填写", (await Assert.ThrowsAsync<LlmException>(() => noKey.Chat(Profile(ProviderKind.Openai), new("", Hello)))).Message);
    }

    [Fact]
    public async Task ListsModelsAndTestsTools()
    {
        var list = new MockLlm((_, _) => new(Raw: """{"data":[{"id":"b"},{"id":"a"}]}"""));
        Assert.Equal(["a", "b"], await Client(list).ListModels(Profile(ProviderKind.Openai)));
        Assert.Equal("http://mock/v1/models", list.Requests[0].Path);
        Assert.True((await Client(new MockLlm((_, _) => new(Calls: [("roll_dice", """{"expr":"1D6"}""")]))).Test(Profile(ProviderKind.Openai))).Tools);
        Assert.False((await Client(new MockLlm((_, _) => new("好的"))).Test(Profile(ProviderKind.Openai))).Tools);
        Assert.Contains(Preset.All, p => p is { Label: "DeepSeek", Kind: ProviderKind.Openai });
    }

    [Fact]
    public async Task SendsThinkingSettings()
    {
        async Task<JsonNode> Sent(LlmProfile p)
        {
            var mock = new MockLlm((_, _) => new("ok"));
            await Client(mock).Chat(p, new("", Hello));
            return mock.Requests[0].Json;
        }
        var on = new Func<ProviderKind, string, LlmProfile>((k, m) => Profile(k) with { Model = m, Temperature = 0.5, Thinking = ThinkingMode.On, Effort = Effort.Low });
        var o = await Sent(on(ProviderKind.Openai, "m1"));
        Assert.Equal(("low", 0.5), ((string)o["reasoning_effort"]!, (double)o["temperature"]!));
        var a = await Sent(on(ProviderKind.Anthropic, "claude-opus-5-6"));
        Assert.Equal(("adaptive", "low"), ((string)a["thinking"]!["type"]!, (string)a["output_config"]!["effort"]!));
        Assert.Null(a["temperature"]);
        Assert.Equal(0.5, (double)(await Sent(on(ProviderKind.Anthropic, "claude-opus-5-6") with { Thinking = ThinkingMode.Off }))["temperature"]!);
        var g = await Sent(on(ProviderKind.Gemini, "gemini-3-flash"));
        Assert.Equal("low", (string)g["generationConfig"]!["thinkingConfig"]!["thinkingLevel"]!);

        async Task<string> Refused(LlmProfile p) => (await Assert.ThrowsAsync<LlmException>(() => Client(new MockLlm((_, _) => new(Status: 400))).Chat(p, new("", Hello)))).Message;
        Assert.Contains("跟随模型", await Refused(on(ProviderKind.Openai, "m1")));
        Assert.DoesNotContain("跟随模型", await Refused(Profile(ProviderKind.Openai)));
    }

    [Fact]
    public async Task KeepsOpenRouterReasoning()
    {
        const string raw = """
            data: {"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.text","index":0,"text":"先"}]}}]}

            data: {"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.text","index":0,"text":"想","signature":"SIG"},{"type":"reasoning.encrypted","index":1,"data":"X"}]}}]}

            data: {"choices":[{"delta":{"content":"好"},"finish_reason":"stop"}]}


            """;
        var mock = new MockLlm((_, n) => n == 1 ? new(Raw: raw + "\n\n") : new("ok"));
        var client = Client(mock);
        var r = await client.Chat(Profile(ProviderKind.Openai), new("", Hello));
        await client.Chat(Profile(ProviderKind.Openai), new("", [.. Hello, new AssistantMessage(r.Text, null, r.Native), .. Hello]));
        Assert.Contains("""reasoning_details":[{"type":"reasoning.text","index":0,"text":"先想","signature":"SIG"},{"type":"reasoning.encrypted","index":1,"data":"X"}]""", mock.Requests[1].Body);
    }

    [Fact]
    public void ParsersAreChunkIndependent()
    {
        const string sse = "event: a\r\ndata: {\"x\":1}\r\n\r\n: 注释\ndata: 一\ndata:二\n\ndata: 尾";
        const string tool = "甲```js\n1\n```乙\n```tool\n{\"name\":\"a\",\"arguments\":{}}\n```丙";
        for (var size = 1; size <= Math.Max(sse.Length, tool.Length); size++)
        {
            var got = new List<string>();
            var p = new SseParser(got.Add);
            foreach (var c in sse.Chunk(size)) p.Push(c);
            p.End();
            Assert.Equal(["{\"x\":1}", "一\n二", "尾"], got);

            var shown = "";
            var f = new ToolBlockFilter(t => shown += t);
            foreach (var c in tool.Chunk(size)) f.Push(new string(c));
            f.End();
            Assert.Equal("甲```js\n1\n```乙\n丙", shown);
        }
        Assert.NotNull(JsonTools.Extract("```tool\n{坏的}\n```").Calls[0].Error);
        Assert.Equal("a", JsonTools.Extract("```tool\n{\"name\":\"a\",\"arguments\":{\"x\":1}}").Calls[0].Name);
    }

    [Fact]
    public async Task ParsesUsageAndThinkingCallbacks()
    {
        // OpenAI usage & reasoning callback
        const string oa = """
            data: {"choices":[{"delta":{"reasoning_content":"想"}}]}

            data: {"choices":[{"delta":{"content":"好"},"finish_reason":"stop"}]}

            data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":200,"prompt_tokens_details":{"cached_tokens":600}}}


            """;
        var oaThought = false;
        var oaMock = new MockLlm((_, _) => new(Raw: oa));
        var oaRes = await Client(oaMock).Chat(Profile(ProviderKind.Openai), new("sys", Hello), onThinking: () => oaThought = true);
        Assert.True(oaThought);
        Assert.Equal(new TokenUsage(1000, 200, 600), oaRes.Usage);
        Assert.True((bool)oaMock.Requests[0].Json["stream_options"]!["include_usage"]!);

        // Anthropic cache_control breakpoints + usage + thinking callback
        const string an = """
            data: {"type":"message_start","message":{"usage":{"input_tokens":100,"cache_read_input_tokens":400,"cache_creation_input_tokens":50,"output_tokens":0}}}

            data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

            data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"嗯"}}

            data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}

            data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"好"}}

            data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":80}}


            """;
        var anThought = false;
        var anMock = new MockLlm((_, _) => new(Raw: an));
        var sys = "规则正文\n\n<模组_仅KP可见>\n模组内容\n</模组_仅KP可见>";
        var msgs = new ChatMessage[] { new UserMessage("开场"), new AssistantMessage("好的"), new UserMessage("继续") };
        var anRes = await Client(anMock).Chat(Profile(ProviderKind.Anthropic), new(sys, msgs), onThinking: () => anThought = true);
        Assert.True(anThought);
        Assert.Equal(new TokenUsage(550, 80, 400, 50), anRes.Usage);
        var sysBlocks = anMock.Requests[0].Json["system"]!.AsArray();
        Assert.Equal(2, sysBlocks.Count);
        Assert.Equal("ephemeral", (string)sysBlocks[0]!["cache_control"]!["type"]!);
        Assert.Equal("ephemeral", (string)sysBlocks[1]!["cache_control"]!["type"]!);
        Assert.Equal("ephemeral", (string)anMock.Requests[0].Json["messages"]!.AsArray()[1]!["content"]!.AsArray()[0]!["cache_control"]!["type"]!);

        // Gemini usageMetadata + thought callback
        const string gm = """
            data: {"candidates":[{"content":{"parts":[{"text":"思","thought":true},{"text":"好"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":300,"candidatesTokenCount":50,"thoughtsTokenCount":30,"cachedContentTokenCount":120}}


            """;
        var gmThought = false;
        var gmRes = await Client(new MockLlm((_, _) => new(Raw: gm))).Chat(Profile(ProviderKind.Gemini), new("sys", Hello), onThinking: () => gmThought = true);
        Assert.True(gmThought);
        Assert.Equal(new TokenUsage(300, 80, 120), gmRes.Usage);

        // Pricing estimation
        var priced = Profile(ProviderKind.Openai) with { PriceInput = 2.0, PriceCache = 0.5, PriceOutput = 8.0, PriceUnit = "$" };
        var cost = priced.EstimateCost(new TokenUsage(1_000_000, 500_000, 400_000));
        // (600k * 2 + 400k * 0.5 + 500k * 8) / 1M = 1.2 + 0.2 + 4.0 = 5.4
        Assert.Equal(5.4, cost!.Value, 6);
    }
}
