using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace AiCoc.Core.Llm;

/// <summary>增量解析 SSE，只关心 data 字段。分块可能断在任何位置。</summary>
public sealed class SseParser(Action<string> onData)
{
    private readonly StringBuilder _line = new();
    private readonly List<string> _data = [];
    private bool _afterCr;

    public void Push(ReadOnlySpan<char> chunk)
    {
        var i = 0;
        var len = chunk.Length;
        while (i < len)
        {
            if (_afterCr && chunk[i] == '\n')
            {
                _afterCr = false;
                i++;
                continue;
            }
            _afterCr = false;
            var next = chunk[i..].IndexOfAny('\r', '\n');
            if (next < 0)
            {
                _line.Append(chunk[i..]);
                return;
            }
            if (next > 0) _line.Append(chunk.Slice(i, next));
            var sep = chunk[i + next];
            _afterCr = sep == '\r';
            i += next + 1;
            EndLine();
        }
    }

    public void End()
    {
        if (_line.Length > 0) EndLine();
        EndLine();
    }

    private void EndLine()
    {
        var line = _line.ToString();
        _line.Clear();
        if (line.Length == 0)
        {
            if (_data.Count > 0) onData(string.Join('\n', _data));
            _data.Clear();
        }
        else if (line.StartsWith("data:", StringComparison.Ordinal)) _data.Add(line[(line.Length > 5 && line[5] == ' ' ? 6 : 5)..]);
    }
}

/// <summary>不支持原生工具的模型：把工具写进提示词，调用用 ```tool 代码块表达。</summary>
public static class JsonTools
{
    internal const string Open = "```tool";
    private static readonly Regex Block = new(@"```tool[^\S\n]*\n([\s\S]*?)(?:```|\z)");

    public static ChatRequest Convert(ChatRequest r)
    {
        if (r.Tools is not { Count: > 0 }) return r;
        var list = string.Join('\n', r.Tools.Select(t => $"- {t.Name}：{t.Description}\n  参数：{Json.Write(t.Parameters)}"));
        var system = $$$"""
            {{{r.System}}}

            # 工具
            需要使用工具时，在回复末尾为每次调用单独输出一个代码块，格式如下：
            {{{Open}}}
            {"name": "工具名", "arguments": {}}
            ```
            输出后立即停止，等待系统返回结果。不要编造工具结果。
            可用工具：
            {{{list}}}
            """;
        return new(system, [.. r.Messages.Select(ChatMessage (m) => m switch
        {
            ToolMessage t => new UserMessage($"[工具结果 {t.Name}]{(t.IsError ? "（出错）" : "")}\n{t.Content}"),
            AssistantMessage { ToolCalls.Count: > 0 } a => new AssistantMessage(string.Join('\n', new[] { a.Content }.Concat(a.ToolCalls!.Select(Show)).Where(x => x.Length > 0))),
            _ => m,
        })]);
    }

    private static string Show(ToolCall c) =>
        $"{Open}\n{new JsonObject { ["name"] = c.Name, ["arguments"] = c.Args.DeepClone() }.ToJsonString(Json.Options)}\n```";

    public static (string Text, List<ToolCall> Calls) Extract(string text)
    {
        var calls = new List<ToolCall>();
        var rest = Block.Replace(text, m =>
        {
            var id = $"json_{calls.Count}";
            var (v, error) = LlmJson.ParseArgs(m.Groups[1].Value);
            var name = v["name"] is JsonValue n && n.TryGetValue<string>(out var s) ? s : "";
            var args = v["arguments"];
            if (error is not null || name.Length == 0 || args is not (null or JsonObject))
                calls.Add(new(id, name.Length > 0 ? name : "unknown", [], error ?? "工具调用格式应为 {\"name\": \"...\", \"arguments\": {...}}"));
            else calls.Add(new(id, name, (args?.DeepClone() as JsonObject) ?? []));
            return "";
        });
        return (rest.Trim(), calls);
    }
}

/// <summary>流式显示时隐藏工具代码块；可能是块开头的半截文本先扣住。</summary>
public sealed class ToolBlockFilter(Action<string> output)
{
    private string _buf = "";
    private bool _inside;

    public void Push(string t)
    {
        if (t.Length == 0) return;
        // 快速直通：未在代码块内且无缓冲且不含反引号时零分配透传
        if (!_inside && _buf.Length == 0 && t.IndexOf('`') < 0)
        {
            output(t);
            return;
        }
        _buf = _buf.Length == 0 ? t : _buf + t;
        while (true)
        {
            if (_inside)
            {
                var end = _buf.IndexOf("```", StringComparison.Ordinal);
                if (end < 0)
                {
                    _buf = _buf.Length > 2 ? _buf[^2..] : _buf;
                    return;
                }
                _buf = _buf[(end + 3)..];
                _inside = false;
            }
            var start = _buf.IndexOf(JsonTools.Open, StringComparison.Ordinal);
            if (start >= 0)
            {
                Emit(_buf[..start]);
                _buf = _buf[(start + JsonTools.Open.Length)..];
                _inside = true;
                continue;
            }
            var keep = Math.Min(JsonTools.Open.Length - 1, _buf.Length);
            while (keep > 0 && !JsonTools.Open.StartsWith(_buf[^keep..], StringComparison.Ordinal)) keep--;
            Emit(_buf[..^keep]);
            _buf = _buf[^keep..];
            return;
        }
    }

    public void End()
    {
        if (!_inside) Emit(_buf);
        _buf = "";
    }

    private void Emit(string t)
    {
        if (t.Length > 0) output(t);
    }
}
