using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using AiCoc.Core.Llm;

namespace AiCoc.Tests;

public sealed record Reply(string Text = "", (string Name, string Args)[]? Calls = null, string? Thinking = null, int Status = 200, bool MidError = false, int DelayMs = 0, string? Raw = null);
public sealed record Seen(string Path, string Headers, string Body)
{
    public JsonNode Json => JsonNode.Parse(Body)!;
}

/// <summary>模拟三类接口。每次只吐 7 个字节，确保汉字和 SSE 行被切断时也能正确解析。</summary>
public sealed class MockLlm(Func<Seen, int, Reply> script) : HttpMessageHandler
{
    public List<Seen> Requests { get; } = [];

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage req, CancellationToken ct)
    {
        var body = req.Content is null ? "" : await req.Content.ReadAsStringAsync(ct);
        var seen = new Seen(req.RequestUri!.ToString(), req.Headers.ToString(), body);
        Requests.Add(seen);
        var r = script(seen, Requests.Count);
        var text = r.Raw ?? (r.Status >= 400 ? $$$"""{"error":{"message":"mock {{{r.Status}}} sk-abcdefghijklmnopqrst"}}""" : Sse(seen.Path, r));
        return new((HttpStatusCode)r.Status) { Content = new StreamContent(new Slow(Encoding.UTF8.GetBytes(text), r.DelayMs)) };
    }

    public static string Sse(string path, Reply r)
    {
        var sb = new StringBuilder();
        void Send(object d) => sb.Append("data: ").Append(JsonSerializer.Serialize(d, Core.Json.Options)).Append("\r\n\r\n");
        var pieces = r.Text.Chunk(4).Select(c => new string(c)).ToArray();
        var calls = r.Calls ?? [];
        if (path.Contains("/messages"))
        {
            var i = 0;
            Send(new { type = "message_start", message = new { } });
            if (r.Thinking is not null)
            {
                Send(new { type = "content_block_start", index = i, content_block = new { type = "thinking", thinking = "", signature = "" } });
                Send(new { type = "content_block_delta", index = i, delta = new { type = "thinking_delta", thinking = r.Thinking } });
                Send(new { type = "content_block_delta", index = i++, delta = new { type = "signature_delta", signature = "SIG" } });
            }
            Send(new { type = "content_block_start", index = i, content_block = new { type = "text", text = "" } });
            foreach (var text in pieces) Send(new { type = "content_block_delta", index = i, delta = new { type = "text_delta", text } });
            if (r.MidError) Send(new { type = "error", error = new { type = "overloaded_error", message = "忙" } });
            foreach (var (name, args) in calls)
            {
                Send(new { type = "content_block_start", index = ++i, content_block = new { type = "tool_use", id = $"c{i}", name, input = new { } } });
                foreach (var partial_json in new[] { "", args[..5], args[5..] }) Send(new { type = "content_block_delta", index = i, delta = new { type = "input_json_delta", partial_json } });
            }
            Send(new { type = "message_delta", delta = new { stop_reason = calls.Length > 0 ? "tool_use" : "end_turn" } });
        }
        else if (path.Contains("streamGenerateContent"))
        {
            void Parts(object[] parts, string? finishReason = null) => Send(new { candidates = new[] { new { content = new { role = "model", parts }, finishReason } } });
            if (r.Thinking is not null) Parts([new { text = r.Thinking, thought = true }]);
            foreach (var text in pieces) Parts([new { text }]);
            if (r.MidError) Send(new { error = new { status = "UNAVAILABLE", message = "忙" } });
            Parts([.. calls.Select(c => new { functionCall = new { name = c.Name, args = JsonNode.Parse(c.Args) }, thoughtSignature = "SIG" })], "STOP");
        }
        else
        {
            void Delta(object delta, string? finish_reason = null) => Send(new { choices = new[] { new { index = 0, delta, finish_reason } } });
            if (r.Thinking is not null) Delta(new { reasoning_content = r.Thinking });
            foreach (var content in pieces) Delta(new { content });
            if (r.MidError) Send(new { error = new { type = "server_error", message = "忙" } });
            for (var index = 0; index < calls.Length; index++)
            {
                var (name, args) = calls[index];
                Delta(new { tool_calls = new[] { new { index, id = $"c{index}", function = new { name, arguments = args[..5] } } } });
                Delta(new { tool_calls = new[] { new { index, function = new { arguments = args[5..] } } } });
            }
            Delta(new { }, calls.Length > 0 ? "tool_calls" : "stop");
            sb.Append("data: [DONE]\n\n");
        }
        return sb.ToString();
    }

    private sealed class Slow(byte[] data, int delay) : MemoryStream(data)
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
        {
            if (delay > 0) await Task.Delay(delay, ct);
            ct.ThrowIfCancellationRequested();
            return Read(buffer.Span[..Math.Min(7, buffer.Length)]);
        }
    }
}

public sealed class MemorySecrets : ISecretStore
{
    private readonly Dictionary<string, string> _d = [];
    public void Set(string id, string value) => _d[id] = value;
    public void Delete(string id) => _d.Remove(id);
    public string? Get(string id) => _d.GetValueOrDefault(id);
}
