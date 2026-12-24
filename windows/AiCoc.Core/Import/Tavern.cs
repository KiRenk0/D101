using System.Buffers.Binary;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace AiCoc.Core.Import;

public sealed record TavernCard(CardDraft Draft, List<LoreEntry> Lore);

/// <summary>酒馆（SillyTavern）角色卡：PNG 内嵌数据或 JSON。</summary>
public static class Tavern
{
    private static readonly byte[] Signature = [0x89, 0x50, 0x4e, 0x47];
    private static readonly Regex Char = new(@"\{\{char\}\}|<BOT>", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private static readonly Regex User = new(@"\{\{user\}\}|<USER>", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    public static bool IsPng(ReadOnlySpan<byte> b) => b.Length > 8 && b.StartsWith(Signature);

    /// <summary>读出 PNG 里的 chara / ccv3 文本块，优先较新的 ccv3。</summary>
    public static JsonElement ReadPng(byte[] data)
    {
        if (!IsPng(data)) throw new CocException("这不是 PNG 图片");
        string? v2 = null, v3 = null;
        for (long p = 8; p + 12 <= data.Length;)
        {
            var len = BinaryPrimitives.ReadUInt32BigEndian(data.AsSpan((int)p));
            if (p + 12 + len > data.Length) break;
            var type = Encoding.Latin1.GetString(data, (int)p + 4, 4);
            var body = data.AsSpan((int)p + 8, (int)len);
            if (type is "tEXt" or "iTXt" && body.IndexOf((byte)0) is >= 0 and var z)
            {
                var key = Encoding.Latin1.GetString(body[..z]).ToLowerInvariant();
                if (key is "chara" or "ccv3")
                {
                    var value = body[(z + 1)..];
                    // iTXt：压缩标志、压缩方式、语言\0、译名\0
                    if (type == "iTXt" && value.Length > 2)
                    {
                        if (value[0] == 1) throw new CocException("这张角色卡使用了压缩数据，暂不支持；请在酒馆里导出为 JSON");
                        value = value[2..];
                        for (var i = 0; i < 2; i++) value = value[(value.IndexOf((byte)0) + 1)..];
                    }
                    var s = Encoding.Latin1.GetString(value);
                    if (key == "ccv3") v3 = s;
                    else v2 = s;
                }
            }
            if (type == "IEND") break;
            p += 12 + len;
        }
        var raw = v3 ?? v2 ?? throw new CocException("这张图片里没有角色卡数据");
        try
        {
            return JsonDocument.Parse(Convert.FromBase64String(raw.Trim())).RootElement;
        }
        catch (Exception e) when (e is FormatException or JsonException)
        {
            throw new CocException("图片里的角色卡数据已损坏");
        }
    }

    private static JsonElement Body(JsonElement v) => v.Get("data") ?? v;

    public static bool IsCard(JsonElement v)
    {
        var c = Body(v);
        return c.Get("name") is { ValueKind: JsonValueKind.String }
            && new[] { "description", "personality", "first_mes" }.Any(k => c.TryGetProperty(k, out _));
    }

    public static TavernCard Parse(JsonElement v)
    {
        if (!IsCard(v)) throw new CocException("JSON 不是可识别的酒馆角色卡");
        var c = Body(v);
        var name = c.Get("name").Str().Trim();
        string Text(string key) => c.Get(key) is { ValueKind: JsonValueKind.String } s
            ? User.Replace(Char.Replace(s.GetString()!.Trim(), _ => name), "调查员") : "";
        var parts = new[] { ("", "description"), ("【性格】", "personality"), ("【处境】", "scenario") }
            .Select(x => (Title: x.Item1, Body: Text(x.Item2))).Where(x => x.Body.Length > 0).Select(x => x.Title + x.Body);
        var d = new CardDraft { Source = CardSource.Tavern, Name = name, Backstory = string.Join("\n\n", parts) };
        d.Warnings.Add("酒馆卡只有人设，没有 COC 数值；可以用“AI 补全数值”或手动填写");
        // 内嵌世界书为空或格式不对时，不影响导入人设
        var lore = c.Get("character_book") is { } book && Lorebook.IsLorebook(book) ? Lorebook.Parse(book) : [];
        return new(d, lore);
    }
}
