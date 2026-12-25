using System.Text.Json;
using AiCoc.Core.Engine;
using UglyToad.PdfPig;
using UglyToad.PdfPig.DocumentLayoutAnalysis.TextExtractor;
using UglyToad.PdfPig.Exceptions;

namespace AiCoc.Core.Import;

/// <param name="Text">提取到的原文，可交给 AI 整理</param>
/// <param name="NeedsAi">识别不足，建议用 AI 整理</param>
/// <param name="Direct">由本软件导出的单张角色卡，直接进入核对页</param>
public sealed record CardImport(CardDraft Draft, string Text, List<LoreEntry> Lore, bool NeedsAi, Character? Direct = null);

/// <summary>按扩展名和内容选择读取方式。</summary>
public static class Importer
{
    public const int MaxFile = 60 * 1024 * 1024;
    public static readonly string[] CardTypes = [".xlsx", ".txt", ".md", ".st", ".json", ".png", ".pdf", ".docx"];
    public static readonly string[] BookTypes = [".txt", ".md", ".json", ".pdf", ".docx", ".png"];
    private static readonly Dictionary<string, string> Old = new() { [".xls"] = ".xlsx", [".et"] = ".xlsx", [".doc"] = ".docx", [".wps"] = ".docx" };

    private static string Ext(string name) => Path.GetExtension(name).ToLowerInvariant();

    private static void Guard(string name, byte[] data)
    {
        if (Old.TryGetValue(Ext(name), out var better)) throw new CocException($"不支持旧格式 {Ext(name)}，请先用 Office 或 WPS 另存为 {better}");
        if (data.Length > MaxFile) throw new CocException("文件超过 60 MB，请先拆分");
        if (data.Length == 0) throw new CocException("文件是空的");
    }

    private static string DocumentText(string name, byte[] data, Action<int, int>? onProgress = null)
    {
        var text = Ext(name) switch { ".pdf" => ReadPdf(data, onProgress), ".docx" => Documents.ReadDocx(data), _ => Documents.Tidy(Documents.Decode(data)) };
        return text.Length > 0 ? text : throw new CocException("文件里没有可用的文字");
    }

    private static JsonElement ReadJson(byte[] data)
    {
        try
        {
            return JsonDocument.Parse(Documents.Decode(data)).RootElement;
        }
        catch (JsonException)
        {
            throw new CocException("JSON 文件格式不正确");
        }
    }

    public static CardImport Card(string name, byte[] data)
    {
        Guard(name, data);
        if (Ext(name) is ".xlsx" or ".xlsm")
        {
            var sheets = XlsxCard.Read(data);
            var d = XlsxCard.Parse(sheets);
            return new(d, string.Join("\n\n", sheets.Select(s => s.ToText())), [], d.Attrs.Count < 8);
        }
        if (Tavern.IsPng(data) || Ext(name) == ".json")
        {
            var raw = Tavern.IsPng(data) ? Tavern.ReadPng(data) : ReadJson(data);
            if (!Tavern.IsPng(data) && CardPack.Is(raw))
            {
                var c = CardPack.Read(raw);
                return new(new() { Name = c.Name, Source = c.Source }, $"姓名：{c.Name}\n{c.Backstory}", [], false, c);
            }
            var t = Tavern.Parse(raw);
            return new(t.Draft, $"姓名：{t.Draft.Name}\n{t.Draft.Backstory}", t.Lore, true);
        }
        var text = DocumentText(name, data);
        var draft = TextCard.Parse(text);
        if (Ext(name) is ".pdf" or ".docx") draft.Source = CardSource.Document;
        return new(draft, text, [], draft.Attrs.Count < 8);
    }

    public static Book Book(string name, byte[] data, BookRole role, Action<int, int>? onProgress = null)
    {
        Guard(name, data);
        var book = new Book { Id = Guid.NewGuid().ToString(), Role = role, Title = Drafts.Cut(Path.GetFileNameWithoutExtension(name), 100), CreatedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() };
        var png = Tavern.IsPng(data);
        if (!png && Ext(name) != ".json") return book with { Text = DocumentText(name, data, onProgress) };
        var v = png ? Tavern.ReadPng(data) : ReadJson(data);
        // 规则包自带用途标记，从哪个入口导入都算规则书
        if (RulePack.Is(v)) return RulePack.Read(v, book.Title);
        if (Lorebook.IsLorebook(v))
            return book with { Kind = BookKind.Lorebook, Entries = Lorebook.Parse(v), Title = v.Get("name").Str() is { Length: > 0 } t ? Drafts.Cut(t, 100) : book.Title };
        if (!Tavern.IsCard(v)) return book with { Text = JsonSerializer.Serialize(v, new JsonSerializerOptions(Json.Options) { WriteIndented = true }) };
        var lore = Tavern.Parse(v).Lore;
        return lore.Count > 0 ? book with { Kind = BookKind.Lorebook, Entries = lore } : throw new CocException("这是酒馆角色卡，且没有内嵌世界书；请到角色卡页面导入");
    }

    private static string ReadPdf(byte[] data, Action<int, int>? onProgress)
    {
        var pages = new List<string>();
        try
        {
            using var doc = PdfDocument.Open(data);
            for (var i = 1; i <= doc.NumberOfPages; i++)
            {
                pages.Add(ContentOrderTextExtractor.GetText(doc.GetPage(i)));
                onProgress?.Invoke(i, doc.NumberOfPages);
            }
        }
        catch (PdfDocumentEncryptedException)
        {
            throw new CocException("这个 PDF 有密码保护，请先解除密码");
        }
        // 读取库对损坏文件抛出的异常类型不固定
        catch (Exception e) when (e is not (OutOfMemoryException or CocException))
        {
            throw new CocException("PDF 文件已损坏或格式不正确");
        }
        var text = Documents.JoinPdfLines(string.Join("\n\n", pages));
        return text.Count(c => !char.IsWhiteSpace(c)) >= pages.Count * 15 ? text
            : throw new CocException("这个 PDF 几乎没有可提取的文字，可能是扫描图片。目前不支持图片识字，请先用其他工具转成文字版");
    }
}
