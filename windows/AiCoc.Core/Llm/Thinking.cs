using System.Globalization;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AiCoc.Core.Llm;

/// <summary>Auto：不发送任何参数，由模型自己决定</summary>
[JsonConverter(typeof(CamelEnum<ThinkingMode>))]
public enum ThinkingMode { Auto, On, Off }

/// <summary>Auto：用模型默认强度。关闭思考时强度不起作用</summary>
[JsonConverter(typeof(CamelEnum<Effort>))]
public enum Effort { Auto, Low, Medium, High, Max }

/// <param name="Fields">要并入请求的字段；Gemini 并入 generationConfig，其余并入最外层</param>
/// <param name="Note">设置无法原样生效时，给用户的说明</param>
public sealed record ThinkingPlan(JsonObject Fields, string? Note = null);

/// <summary>把思考开关和强度换成各家接口的写法。各家参数互不相同，按接口地址和模型名区分。</summary>
public static class Thinking
{
    private const string AlwaysOn = "这个模型始终会思考，无法关闭。";
    private const string SwitchOnly = "这个模型只能开关思考，强度不会生效。";
    private const string None = "这个模型没有思考功能，这里的设置不会生效。";
    private const string Unsure = "按 OpenAI 的通用写法发送，能否生效取决于服务商。";

    private static readonly string[] Labels = ["默认", "低", "中", "高", "最高"];
    private static readonly string[] Words = ["", "low", "medium", "high", "max"];

    private static Regex Rx(string s) => new(s, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private static readonly Regex Claude = Rx(@"claude-(?:[a-z]+-)?(\d{1,2})(?:[-.](\d{1,2}))?(?!\d)");
    private static readonly Regex Gemini = Rx(@"gemini-(\d+)(?:\.(\d+))?");
    private static readonly Regex Glm = Rx(@"glm-(\d+)(?:\.(\d+))?");
    private static readonly Regex Qwen = Rx(@"qwen(\d+)(?:\.(\d+))?");

    public static ThinkingPlan Plan(LlmProfile p)
    {
        var effort = p.Thinking == ThinkingMode.Off ? Effort.Auto : p.Effort;
        if (p.Thinking == ThinkingMode.Auto && effort == Effort.Auto) return new([]);
        return p.Kind switch
        {
            ProviderKind.Anthropic => ForClaude(p, effort),
            ProviderKind.Gemini => ForGemini(p, effort),
            _ => ForOpenAi(p, effort),
        };
    }

    /// <summary>主版本 × 100 + 次版本；认不出时返回 null</summary>
    private static int? Version(Regex r, string model) =>
        r.Match(model) is { Success: true } m ? int.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture) * 100 + (m.Groups[2].Success ? int.Parse(m.Groups[2].Value, CultureInfo.InvariantCulture) : 0) : null;

    /// <summary>用思考长度表示强度的接口。思考计入最大输出，至少给正文留四分之一。</summary>
    private static int Budget(LlmProfile p, Effort e) =>
        Math.Max(1024, Math.Min(e switch { Effort.Low => 1024, Effort.High => 16384, Effort.Max => 24576, _ => 4096 }, p.MaxTokens * 3 / 4));

    private static JsonObject Obj(string key, JsonNode value) => new() { [key] = value };
    private static JsonObject Type(bool on) => Obj("type", on ? "enabled" : "disabled");

    private static ThinkingPlan ForClaude(LlmProfile p, Effort e)
    {
        var version = Version(Claude, p.Model);
        if (version < 307) return new([], None);
        if (p.Thinking == ThinkingMode.Off) return new(Obj("thinking", Type(false)));
        // 4.6 起改为自适应思考，不再接受思考长度
        if (version >= 406 || (version is null && p.Model.Contains("claude", StringComparison.OrdinalIgnoreCase)))
        {
            var o = new JsonObject();
            if (p.Thinking == ThinkingMode.On) o["thinking"] = Obj("type", "adaptive");
            if (e != Effort.Auto) o["output_config"] = Obj("effort", Words[(int)e]);
            return new(o);
        }
        var think = Type(true);
        think["budget_tokens"] = Budget(p, e);
        var fields = Obj("thinking", think);
        // 思考长度必须小于最大输出
        if (p.MaxTokens < 2048) fields["max_tokens"] = 2048;
        return new(fields);
    }

    private static ThinkingPlan ForGemini(LlmProfile p, Effort e)
    {
        var version = Version(Gemini, p.Model);
        if (version < 205) return new([], None);
        var pro = p.Model.Contains("pro", StringComparison.OrdinalIgnoreCase);
        var off = p.Thinking == ThinkingMode.Off;
        var note = off && pro ? "这个模型不能完全关闭思考，会用最低强度。" : null;
        // 2.5 用思考长度，3 起用档位，两者不能同时发送
        var config = version == 205
            ? Obj("thinkingBudget", off ? pro ? 128 : 0 : e == Effort.Auto ? -1 : Budget(p, e))
            : Obj("thinkingLevel", off ? pro ? "low" : "minimal" : e switch { Effort.Low => "low", Effort.Medium => "medium", _ => "high" });
        return new(Obj("thinkingConfig", config), note ?? (version != 205 && e == Effort.Max ? "没有“最高”这一档，会按“高”发送。" : null));
    }

    private static ThinkingPlan ForOpenAi(LlmProfile p, Effort e)
    {
        var uri = Uri.TryCreate(p.BaseUrl.Trim(), UriKind.Absolute, out var u) ? u : null;
        var host = uri?.Host.ToLowerInvariant() ?? "";
        var model = p.Model.ToLowerInvariant();
        var (on, off) = (p.Thinking == ThinkingMode.On, p.Thinking == ThinkingMode.Off);
        var fields = new JsonObject();
        string? note = null;

        // 服务商没有的档位取上一档，最高的一档之上则取最高档
        void Level(params Effort[] has)
        {
            if (e == Effort.Auto) return;
            var use = has.FirstOrDefault(x => x >= e, has[^1]);
            fields["reasoning_effort"] = Words[(int)use];
            if (use != e) note = $"没有“{Labels[(int)e]}”这一档，会按“{Labels[(int)use]}”发送。";
        }

        void Length()
        {
            if (e != Effort.Auto) fields["thinking_budget"] = Budget(p, e);
        }

        if (host.EndsWith("deepseek.com"))
        {
            if (on || off) fields["thinking"] = Type(on);
            Level(Effort.Low, Effort.High, Effort.Max);
        }
        else if (host.Contains("dashscope") || host.EndsWith("aliyuncs.com"))
        {
            if (on || off) fields["enable_thinking"] = on;
            // 千问 3.8 起改用档位
            if (model.StartsWith("qw") && !(Version(Qwen, model) >= 308)) Length();
            else Level(Effort.Low, Effort.Medium, Effort.High, Effort.Max);
        }
        else if (host.Contains("moonshot") || host.Contains("kimi"))
        {
            var k3 = model.Contains("k3");
            var always = k3 || model.Contains("thinking") || model.Contains("k2.7-code");
            if (off && always) note = AlwaysOn;
            else if ((on || off) && !always) fields["thinking"] = Type(on);
            if (k3) Level(Effort.Low, Effort.High, Effort.Max);
            else if (e != Effort.Auto) note = SwitchOnly;
        }
        else if (host.EndsWith("bigmodel.cn") || host.EndsWith("z.ai"))
        {
            var version = Version(Glm, model);
            if (off && version >= 503) note = AlwaysOn;
            else if (on || off) fields["thinking"] = Type(on);
            if (version >= 502) Level(Effort.Low, Effort.Medium, Effort.High, Effort.Max);
            else if (e != Effort.Auto) note = SwitchOnly;
        }
        else if (host.Contains("siliconflow"))
        {
            if (on || off) fields["enable_thinking"] = on;
            if (model.Contains("deepseek-v4") || model.Contains("glm-5")) Level(Effort.High, Effort.Max);
            else Length();
        }
        else if (host.EndsWith("volces.com"))
        {
            if (on || off) fields["thinking"] = Type(on);
            Level(Effort.Low, Effort.Medium, Effort.High);
        }
        else if (host.EndsWith("openrouter.ai"))
        {
            fields["reasoning"] = off ? Obj("effort", "none") : e == Effort.Auto ? Obj("enabled", true) : Obj("effort", Words[(int)e]);
        }
        else
        {
            var openai = host.EndsWith("openai.com");
            fields["reasoning_effort"] = off ? "none" : e == Effort.Auto ? "medium" : e == Effort.Max && openai ? "xhigh" : Words[(int)e];
            // Ollama 与 LM Studio 的默认端口，两者都支持这种写法
            if (!openai && uri?.Port is not (11434 or 1234)) note = Unsure;
        }
        return new(fields, note);
    }
}
